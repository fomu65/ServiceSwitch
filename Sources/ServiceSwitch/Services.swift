import AppKit
import CloudKit
import Foundation
import Security

enum ServiceShortcutBase: String, CaseIterable {
    case controlShift, commandOptionControl, commandOptionShift, commandControlShift, commandOption, commandControl

    static let keys = "1234567890abcdefghijklmnopqrstuvwxyz".map(String.init)

    var title: String {
        switch self {
        case .controlShift: L10n.text("Control + Shift")
        case .commandOptionControl: L10n.text("Control + Option + Command")
        case .commandOptionShift: L10n.text("Option + Shift + Command")
        case .commandControlShift: L10n.text("Control + Shift + Command")
        case .commandOption: L10n.text("Option + Command")
        case .commandControl: L10n.text("Control + Command")
        }
    }

    static func assignments(for services: [Service]) -> [String: UUID] {
        let supported = services.filter(ServiceSwitchEdition.supports)
        let eligible = supported.filter { !$0.isOnDemand } + supported.filter(\.isOnDemand)
        var assigned: [String: UUID] = [:]
        var automatic: [Service] = []
        for service in eligible {
            if let key = service.shortcutKey, keys.contains(key), assigned[key] == nil {
                assigned[key] = service.id
            } else {
                automatic.append(service)
            }
        }
        for (service, key) in zip(automatic, keys.filter({ assigned[$0] == nil })) {
            assigned[key] = service.id
        }
        return assigned
    }
}

enum ServiceSwitchEdition {
    #if SERVICESWITCH_LITE
    static let isLite = true
    static let name = "ServiceSwitch Lite"
    #else
    static let isLite = false
    static let name = "ServiceSwitch"
    #endif

    static func supports(_ service: Service) -> Bool {
        !isLite || (!service.isOnDemand && (Service.staticFileServerPort(service.command) != nil || LiteSSHTunnel(command: service.command) != nil))
    }

    static var unavailableMessage: String {
        L10n.text("This service type is available in the direct-download edition of ServiceSwitch.")
    }
}

struct LiteSSHTunnel {
    let host: String
    let local: UInt16
    let destination: String
    let remote: UInt16
    let sshPort: UInt16

    init?(command: String) {
        let parts = command.split(separator: " ")
        let hostCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_")
        func validHost(_ value: Substring) -> Bool {
            !value.isEmpty && !value.hasPrefix("-") && value.unicodeScalars.allSatisfy(hostCharacters.contains)
        }
        guard parts.count == 6, parts[0] == "serviceswitch-ssh-local",
              parts[1].split(separator: "@", omittingEmptySubsequences: false).count == 2,
              parts[1].split(separator: "@", omittingEmptySubsequences: false).allSatisfy(validHost),
              validHost(parts[3]), let local = UInt16(parts[2]), local > 0,
              let remote = UInt16(parts[4]), remote > 0,
              let sshPort = UInt16(parts[5]), sshPort > 0 else { return nil }
        self.host = String(parts[1])
        self.local = local
        self.destination = String(parts[3])
        self.remote = remote
        self.sshPort = sshPort
    }

    var fields: [String: String] {
        ["host": host, "local": String(local), "destination": destination,
         "remote": String(remote), "ssh-port": String(sshPort)]
    }

    func arguments(key: URL, knownHosts: URL) -> [String] {
        ["-F", "/dev/null", "-N", "-S", "none", "-p", String(sshPort),
         "-o", "BatchMode=yes", "-o", "IdentitiesOnly=yes", "-o", "IdentityAgent=none",
         "-o", "StrictHostKeyChecking=yes", "-o", "GlobalKnownHostsFile=/dev/null",
         "-o", "UserKnownHostsFile=" + Launcher.quote(knownHosts.path),
         "-o", "ExitOnForwardFailure=yes", "-o", "ServerAliveInterval=30",
         "-i", key.path, "-L", "127.0.0.1:\(local):\(destination):\(remote)", "--", host]
    }
}

struct PortableService: Codable, Equatable {
    let id: UUID
    let name: String
    let command: String
    let showsInMenuBar: Bool?
    let runsOnDemand: Bool?

    init(_ service: Service) {
        id = service.id
        name = service.name
        command = service.command
        showsInMenuBar = service.showsInMenuBar
        runsOnDemand = service.runsOnDemand
    }

    func applied(to existing: Service?) -> Service {
        var service = existing ?? Service(id: id, startsAtLogin: false)
        if service.command != command || service.isOnDemand != (runsOnDemand == true) {
            service.startsAtLogin = false
            service.usesKeychainSecret = false
            service.authCommand = ""
            service.authCheck = ""
            service.signInMode = nil
            service.sshIdentityBookmark = nil
            service.sshKnownHostsBookmark = nil
        }
        service.name = name
        service.command = command
        service.showsInMenuBar = showsInMenuBar
        service.runsOnDemand = runsOnDemand
        return service
    }
}

struct ServiceImport {
    let services: [PortableService]
    let skipped: Int
}

struct CloudService: Codable, Equatable {
    let definition: PortableService?
    let position: Int
}


// The baseline stores the visible local order. Cloud positions belong to the
// shared list and can have gaps where an edition hides a service.
enum CloudServiceMerge {
    static func orderedIDs(_ services: [String: CloudService]) -> [String] {
        services.keys.sorted { first, second in
            let a = services[first]?.position ?? 0
            let b = services[second]?.position ?? 0
            return a == b ? first < second : a < b
        }
    }

    static func updates(local: [String: CloudService], baseline: [String: CloudService],
                        remote: [String: CloudService],
                        supports: (PortableService) -> Bool) -> [String: CloudService] {
        var updates: [String: CloudService] = [:]
        var appendPosition = remote.values.filter { $0.definition != nil }.map(\.position).max() ?? -1
        for id in orderedIDs(local).filter({ remote[$0] == nil }) {
            if appendPosition < Int.max { appendPosition += 1 }
            updates[id] = CloudService(definition: local[id]?.definition, position: appendPosition)
        }
        for id in Set(local.keys).union(baseline.keys) {
            guard let shared = remote[id] else { continue }
            if let definition = shared.definition, !supports(definition) { continue }
            guard let previous = baseline[id], local[id]?.definition != previous.definition else { continue }
            let update = CloudService(definition: local[id]?.definition, position: shared.position)
            if update != shared { updates[id] = update }
        }

        let common = Set(local.keys.filter { id in
            guard baseline[id]?.definition != nil, let definition = remote[id]?.definition else { return false }
            return supports(definition)
        })
        let added = Set(updates.keys.filter { remote[$0] == nil })
        let adjustable = common.union(added)
        let desired = orderedIDs(local).filter(adjustable.contains)
        let sharedOrder = orderedIDs(remote.merging(updates) { shared, _ in shared })
            .filter(adjustable.contains)
        if !added.isEmpty || desired.filter(common.contains) != orderedIDs(baseline).filter(common.contains) {
            let slots = sharedOrder.compactMap { (remote[$0] ?? updates[$0])?.position }
            for (id, position) in zip(desired, slots) {
                guard let record = updates[id] ?? remote[id] else { continue }
                let update = CloudService(definition: record.definition, position: position)
                if update != remote[id] { updates[id] = update }
            }
        }
        return updates
    }
}

enum SignInMode: String, Codable {
    case terminal, browser
}

enum MenuBarIcon: Equatable {
    case standard
    case symbol(String)

    init(storedValue: String?) {
        let legacySymbols = [
            "server": "server.rack", "network": "network", "database": "cylinder",
            "tunnel": "lock.shield", "container": "shippingbox", "web": "globe",
            "code": "chevron.left.forwardslash.chevron.right"
        ]
        guard let storedValue else { self = .standard; return }
        let name = storedValue.hasPrefix("symbol:") ? String(storedValue.dropFirst(7)) : legacySymbols[storedValue]
        if let name, NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil {
            self = .symbol(name)
        } else {
            self = .standard
        }
    }

    var storedValue: String {
        switch self {
        case .standard: return "terminal"
        case .symbol(let name): return "symbol:\(name)"
        }
    }

    var systemSymbol: String {
        switch self {
        case .standard: return "terminal"
        case .symbol(let name): return name
        }
    }
}

struct Service: Identifiable, Codable, Equatable {
    var id = UUID()
    var name = ""
    var command = ""
    var directory = ""
    var directoryBookmark: Data?
    var sshIdentityBookmark: Data?
    var sshKnownHostsBookmark: Data?
    var authCommand = ""
    var authCheck = ""
    var signInMode: SignInMode?
    var startsAtLogin: Bool?
    var showsInMenuBar: Bool?
    var shortcutKey: String?
    var runsOnDemand: Bool?

    var isOnDemand: Bool { runsOnDemand == true }
    var usesKeychainSecret: Bool?

    @MainActor
    mutating func authorizeWorkingFolder(_ folder: URL) throws {
        guard Services.isSandboxed else {
            directory = folder.path
            directoryBookmark = nil
            return
        }
        let bookmark = try folder.bookmarkData(options: [.withSecurityScope],
                                               includingResourceValuesForKeys: nil, relativeTo: nil)
        directory = folder.path
        directoryBookmark = bookmark
    }

    static func staticFileServerPort(_ command: String) -> UInt16? {
        let parts = command.split(separator: " ")
        let port: Substring
        if parts.count == 2, parts[0] == "serviceswitch-static-server" {
            port = parts[1]
        } else if parts.count == 6, Array(parts.prefix(3)) == ["python3", "-m", "http.server"],
                  Array(parts.suffix(2)) == ["--bind", "127.0.0.1"] {
            port = parts[3]
        } else {
            return nil
        }
        guard let number = UInt16(port), number > 0 else { return nil }
        return number
    }

    static func requiresExplicitServingFolder(_ command: String) -> Bool {
        staticFileServerPort(command) != nil
    }

    var workingDirectory: String {
        directory.isEmpty ? FileManager.default.homeDirectoryForCurrentUser.path : NSString(string: directory).expandingTildeInPath
    }
}

enum ServiceState: Equatable {
    case off, starting, checking, authenticating, browserSignIn, signInRequired, running, stopping
    case failed(String)

    var isActive: Bool {
        switch self {
        case .starting, .checking, .authenticating, .browserSignIn, .running, .stopping: return true
        case .off, .failed, .signInRequired: return false
        }
    }

    var control: (tint: NSColor, action: String?) {
        switch self {
        case .off: return (.systemGray, L10n.text("Start"))
        case .running: return (.systemGreen, L10n.text("Stop"))
        case .failed: return (.systemRed, L10n.text("Retry"))
        case .signInRequired: return (.systemOrange, L10n.text("Start"))
        case .stopping: return (.systemOrange, nil)
        case .starting, .checking, .authenticating, .browserSignIn:
            return (.systemOrange, L10n.text("Cancel"))
        }
    }

    var label: String {
        switch self {
        case .off: return L10n.text("Off")
        case .starting: return L10n.text("Starting")
        case .checking: return L10n.text("Checking sign-in")
        case .authenticating: return L10n.text("Sign in in Terminal")
        case .browserSignIn: return L10n.text("Sign in in your browser")
        case .signInRequired: return L10n.text("Sign-in Required")
        case .running: return L10n.text("Running")
        case .stopping: return L10n.text("Stopping")
        case .failed(let message): return message
        }
    }
}

enum MenuBarHealth: Equatable {
    case idle, healthy, attention, failed

    init(entries: [Service], states: [UUID: ServiceState]) {
        let expected = entries.filter { !$0.isOnDemand }.compactMap { states[$0.id] }.filter { $0 != .off && $0 != .stopping }
        let running = expected.filter { $0 == .running }.count
        if expected.isEmpty {
            self = .idle
        } else if running == expected.count {
            self = .healthy
        } else if expected.allSatisfy({ if case .failed = $0 { return true }; return false }) {
            self = .failed
        } else {
            self = .attention
        }
    }

    var description: String {
        switch self {
        case .idle: return L10n.text("No active services")
        case .healthy: return L10n.text("All active services running")
        case .attention: return L10n.text("Services need attention")
        case .failed: return L10n.text("No services running")
        }
    }
}

struct CommandResult: Codable, Equatable {
    enum Outcome: String, Codable {
        case succeeded, failed, cancelled

        var label: String {
            switch self {
            case .succeeded: L10n.text("Succeeded")
            case .failed: L10n.text("Failed")
            case .cancelled: L10n.text("Cancelled")
            }
        }
    }

    var started: Date = Date()
    var finished: Date?
    var outcome: Outcome?
    var detail: String?
    var output = ""
}

enum ServiceIncident: Equatable {
    case commandCompleted(CommandResult.Outcome)
    case startupFailure(String)
    case unexpectedExit(String)
}

@MainActor
final class Services: ObservableObject {
    @Published private(set) var entries: [Service] = []
    @Published private(set) var states: [UUID: ServiceState] = [:]
    @Published var storageError: String?
    @Published private(set) var commandResults: [UUID: CommandResult] = [:]
    @Published var serviceShortcutsEnabled: Bool {
        didSet { preferences.set(serviceShortcutsEnabled, forKey: "serviceShortcutsEnabled") }
    }
    @Published var serviceShortcutBase: ServiceShortcutBase {
        didSet { preferences.set(serviceShortcutBase.rawValue, forKey: "serviceShortcutBase") }
    }
    @Published var unavailableShortcutKeys: [String] = []
    @Published var showsMenuBarStatus: Bool {
        didSet { preferences.set(showsMenuBarStatus, forKey: Self.menuBarStatusKey) }
    }

    @Published var menuBarIcon: MenuBarIcon {
        didSet { preferences.set(menuBarIcon.storedValue, forKey: Self.menuBarIconKey) }
    }

    @Published private(set) var cloudSyncEnabled = false
    @Published private(set) var cloudSyncRunning = false
    @Published private(set) var cloudSyncStatus: String?
    private var cloudSyncTask: Task<Void, Never>?
    private var cloudSyncGeneration = UUID()
    private static let cloudEnabledKey = "cloudServiceSyncEnabled"
    private static let cloudBaselineKey = "cloudServiceSyncBaseline"
    private static let cloudAccountKey = "cloudServiceSyncAccount"
    private static let cloudContainer = "iCloud.hgc.serviceswitch.app"
    private static let portableFileLimit = 2_097_152

    static var cloudSyncAvailable: Bool {
        guard let task = SecTaskCreateFromSelf(nil),
              let ids = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-container-identifiers" as CFString, nil) as? [String],
              let services = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-services" as CFString, nil) as? [String]
        else { return false }
        return ids.contains(cloudContainer) && services.contains("CloudKit")
    }

    private static let menuBarIconKey = "menuBarIcon"
    private static let menuBarStatusKey = "showsMenuBarStatus"
    private let preferences: UserDefaults
    private let folder: URL
    private let reportIncident: (Service, ServiceIncident) -> Void
    private var jobs: [UUID: Task<Void, Never>] = [:]
    private var groups: [UUID: pid_t] = [:]
    private var sshStaging: [UUID: URL] = [:]
    private var stopDeadlines: [UUID: Date] = [:]
    private var loadFailed = false

    init(folder: URL = URL.applicationSupportDirectory.appending(path: "ServiceSwitch", directoryHint: .isDirectory),
         preferences: UserDefaults = .standard,
         reportIncident: @escaping (Service, ServiceIncident) -> Void = { _, _ in }) {
        self.folder = folder
        self.preferences = preferences
        serviceShortcutsEnabled = preferences.bool(forKey: "serviceShortcutsEnabled")
        serviceShortcutBase = preferences.string(forKey: "serviceShortcutBase")
            .flatMap(ServiceShortcutBase.init(rawValue:)) ?? .controlShift
        showsMenuBarStatus = preferences.object(forKey: Self.menuBarStatusKey) as? Bool ?? true
        menuBarIcon = MenuBarIcon(storedValue: preferences.string(forKey: Self.menuBarIconKey))
        self.reportIncident = reportIncident
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let folderFD = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard folderFD >= 0 else { throw CocoaError(.fileReadNoPermission) }
            defer { close(folderFD) }
            var info = stat()
            guard fstat(folderFD, &info) == 0, info.st_uid == geteuid(), fchmod(folderFD, 0o700) == 0 else {
                throw CocoaError(.fileReadNoPermission)
            }
            let file = folder.appending(path: "services.json")
            if FileManager.default.fileExists(atPath: file.path) {
                guard Launcher.isOwnedRegularFile(file) else { throw CocoaError(.fileReadNoPermission) }
                entries = try JSONDecoder().decode([Service].self, from: Data(contentsOf: file))
                for service in entries where service.isOnDemand && ServiceSwitchEdition.supports(service) {
                    let url = commandResultURL(service.id)
                    guard Launcher.isOwnedRegularFile(url),
                          let handle = try? FileHandle(forReadingFrom: url) else { continue }
                    defer { try? handle.close() }
                    if let data = try? handle.read(upToCount: 128 * 1024),
                       let result = try? JSONDecoder().decode(CommandResult.self, from: data),
                       result.outcome != nil {
                        commandResults[service.id] = result
                    }
                }
            }
        } catch {
            loadFailed = true
            storageError = error.localizedDescription
        }
    }

    func resumeCloudSync() {
        guard Self.cloudSyncAvailable, preferences.bool(forKey: Self.cloudEnabledKey), !loadFailed else { return }
        cloudSyncEnabled = true
        cloudSyncTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.syncServices()
                do { try await Task.sleep(for: .seconds(45)) }
                catch { return }
            }
        }
    }

    func setCloudSyncEnabled(_ enabled: Bool) {
        guard Self.cloudSyncAvailable else { return }
        preferences.set(enabled, forKey: Self.cloudEnabledKey)
        cloudSyncGeneration = UUID()
        cloudSyncTask?.cancel()
        cloudSyncTask = nil
        cloudSyncEnabled = false
        cloudSyncStatus = nil
        if enabled {
            resumeCloudSync()
        } else {
            preferences.removeObject(forKey: Self.cloudBaselineKey)
            preferences.removeObject(forKey: Self.cloudAccountKey)
        }
    }

    private func cloudSnapshot() -> [String: CloudService] {
        var snapshot: [String: CloudService] = [:]
        for (position, service) in entries.enumerated() where ServiceSwitchEdition.supports(service) {
            snapshot[service.id.uuidString] = CloudService(definition: PortableService(service), position: position)
        }
        return snapshot
    }

    func syncServices() async {
        guard cloudSyncEnabled, !cloudSyncRunning, !loadFailed else { return }
        cloudSyncRunning = true
        let generation = cloudSyncGeneration
        defer { cloudSyncRunning = false }
        do {
            let container = CKContainer(identifier: Self.cloudContainer)
            guard try await container.accountStatus() == .available else {
                throw SignInError(message: L10n.text("Sign in to iCloud to sync services."))
            }
            let account = try await container.userRecordID().recordName
            if let previous = preferences.string(forKey: Self.cloudAccountKey), previous != account {
                throw SignInError(message: L10n.text("The iCloud account changed. Turn sync off and review your services before enabling it for this account."))
            }
            try Task.checkCancellation()
            guard cloudSyncEnabled, generation == cloudSyncGeneration else { return }
            preferences.set(account, forKey: Self.cloudAccountKey)

            func verifyAccount() async throws {
                guard try await container.userRecordID().recordName == account else {
                    throw SignInError(message: L10n.text("The iCloud account changed. Turn sync off and review your services before enabling it for this account."))
                }
                try Task.checkCancellation()
            }

            let database = container.privateCloudDatabase
            let zone = CKRecordZone(zoneName: "ServiceSwitchServices")
            do { _ = try await database.recordZone(for: zone.zoneID) }
            catch let error as CKError where error.code == .zoneNotFound {
                try await verifyAccount()
                guard cloudSyncEnabled, generation == cloudSyncGeneration else { return }
                _ = try await database.save(zone)
            }
            var records: [String: CKRecord] = [:]
            var token: CKServerChangeToken?
            var more = true
            while more {
                try Task.checkCancellation()
                let changes = try await database.recordZoneChanges(inZoneWith: zone.zoneID, since: token)
                for (key, result) in changes.modificationResultsByID {
                    let record = try result.get().record
                    if record.recordType == "ServiceDefinition" { records[key.recordName] = record }
                }
                for deletion in changes.deletions { records[deletion.recordID.recordName] = nil }
                token = changes.changeToken
                more = changes.moreComing
            }

            let decoder = JSONDecoder()
            let encoder = JSONEncoder()
            let baseline = preferences.data(forKey: Self.cloudBaselineKey)
                .flatMap { try? decoder.decode([String: CloudService].self, from: $0) } ?? [:]
            let local = cloudSnapshot()
            let remote = try records.mapValues { record -> CloudService in
                guard let payload = record["payload"] as? Data else { throw CocoaError(.fileReadCorruptFile) }
                let value = try decoder.decode(CloudService.self, from: payload)
                if let id = value.definition?.id, id.uuidString != record.recordID.recordName {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return value
            }
            var merged = remote
            var writes: [CKRecord] = []
            let updates = CloudServiceMerge.updates(local: local, baseline: baseline, remote: remote) {
                ServiceSwitchEdition.supports($0.applied(to: nil))
            }
            for (id, value) in updates {
                let record = records[id] ?? CKRecord(recordType: "ServiceDefinition",
                    recordID: CKRecord.ID(recordName: id, zoneID: zone.zoneID))
                record["payload"] = try encoder.encode(value) as CKRecordValue
                writes.append(record)
                merged[id] = value
            }
            for offset in stride(from: 0, to: writes.count, by: 100) {
                try await verifyAccount()
                guard cloudSyncEnabled, generation == cloudSyncGeneration else { return }
                let batch = Array(writes[offset..<min(offset + 100, writes.count)])
                let result = try await database.modifyRecords(saving: batch, deleting: [])
                for saved in result.saveResults.values { _ = try saved.get() }
            }
            try await verifyAccount()
            guard cloudSyncEnabled, generation == cloudSyncGeneration else { return }

            var deferredIDs = Set<String>()
            let current = cloudSnapshot()
            let previousEntries = Dictionary(entries.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
            var next = entries.filter {
                !ServiceSwitchEdition.supports($0) && merged[$0.id.uuidString] == nil
            }
            let candidates = merged.merging(current) { shared, _ in shared }
            for id in CloudServiceMerge.orderedIDs(candidates) {
                let existing = previousEntries[id]
                if current[id] != local[id] || (existing.map { jobs[$0.id] != nil } ?? false) {
                    if let existing { next.append(existing) }
                    // Preserve newer local edits and retry incoming active-service changes later.
                    deferredIDs.insert(id)
                    continue
                }
                if let definition = merged[id]?.definition {
                    let service = definition.applied(to: existing)
                    if ServiceSwitchEdition.supports(service) { next.append(service) }
                } else if remote[id] == nil, let existing {
                    next.append(existing)
                }
            }
            if next != entries, !persist(next) {
                throw SignInError(message: storageError ?? L10n.text("Could not save synced services."))
            }
            var applied = merged.filter { _, record in record.definition == nil }
            applied.merge(cloudSnapshot()) { _, current in current }
            for id in deferredIDs { applied[id] = local[id] ?? baseline[id] }
            preferences.set(try encoder.encode(applied), forKey: Self.cloudBaselineKey)
            cloudSyncStatus = L10n.text("Services synced to iCloud.")
        } catch {
            if !Task.isCancelled, cloudSyncEnabled, generation == cloudSyncGeneration { cloudSyncStatus = error.localizedDescription }
        }
    }

    func exportServices(to url: URL) {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(entries.map(PortableService.init))
            guard data.count <= Self.portableFileLimit else {
                throw SignInError(message: L10n.text("This service configuration exceeds the 2 MB transfer limit."))
            }
            try data.write(to: url, options: .atomic)
            storageError = nil
        } catch {
            storageError = error.localizedDescription
        }
    }

    func readServicesImport(from url: URL) throws -> ServiceImport {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let limit = Self.portableFileLimit
        guard let data = try file.read(upToCount: limit + 1), data.count <= limit else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let decoded = try JSONDecoder().decode([PortableService].self, from: data)
        guard Set(decoded.map(\.id)).count == decoded.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let supported = decoded.filter { ServiceSwitchEdition.supports($0.applied(to: nil)) }
        return ServiceImport(services: supported, skipped: decoded.count - supported.count)
    }

    func runningImportCount(_ selection: ServiceImport) -> Int {
        selection.services.filter { jobs[$0.id] != nil }.count
    }

    func importServices(_ selection: ServiceImport) {
        var updated = entries
        var skipped = selection.skipped
        for definition in selection.services {
            if let index = updated.firstIndex(where: { $0.id == definition.id }) {
                guard jobs[definition.id] == nil else {
                    skipped += 1
                    continue
                }
                updated[index] = definition.applied(to: updated[index])
            } else {
                updated.append(definition.applied(to: nil))
            }
        }
        if persist(updated), skipped != 0 {
            storageError = L10n.text("Some services were skipped because they are running or unavailable in this edition.")
        }
    }

    func save(_ service: Service) -> Bool {
        guard ServiceSwitchEdition.supports(service) else {
            storageError = ServiceSwitchEdition.unavailableMessage
            return false
        }
        var updated = entries
        if let index = updated.firstIndex(where: { $0.id == service.id }) {
            updated[index] = service
        } else {
            updated.append(service)
        }
        return persist(updated)
    }

    func shortcutKeyIsReserved(_ key: String, excluding id: UUID) -> Bool {
        entries.contains { $0.id != id && $0.shortcutKey == key && ServiceSwitchEdition.supports($0) }
    }

    func saveEditor(_ service: Service, secret: String, passedLiveTest: Bool = false) -> Bool {
        guard !loadFailed else { return false }
        guard ServiceSwitchEdition.supports(service) else {
            storageError = ServiceSwitchEdition.unavailableMessage
            return false
        }
        let previousService = entries.first { $0.id == service.id }
        if let key = service.shortcutKey, key != previousService?.shortcutKey,
           shortcutKeyIsReserved(key, excluding: service.id) {
            storageError = L10n.text("That shortcut key is already assigned to another service.")
            return false
        }
        let hadCredential = previousService?.usesKeychainSecret == true
        do {
            let replacesCredential = !ServiceSwitchEdition.isLite && service.usesKeychainSecret == true && !secret.isEmpty
            let previous = replacesCredential ? try ServiceKeychain.getIfPresent(service.id) : nil
            if replacesCredential { try ServiceKeychain.set(secret, for: service.id) }
            guard save(service) else {
                if replacesCredential {
                    do {
                        if let previous { try ServiceKeychain.set(previous, for: service.id) }
                        else { try ServiceKeychain.remove(service.id) }
                    } catch {
                        storageError = L10n.text("Save failed and the previous Keychain state could not be restored.")
                    }
                }
                return false
            }
            if jobs[service.id] == nil, case .failed = state(service),
               passedLiveTest || replacesCredential || previousService != service {
                states[service.id] = .off
            }
            if !ServiceSwitchEdition.isLite && hadCredential && service.usesKeychainSecret != true {
                do { try ServiceKeychain.remove(service.id) }
                catch { storageError = error.localizedDescription }
            }
            return true
        } catch {
            storageError = error.localizedDescription
            return false
        }
    }

    func remove(_ service: Service) -> Bool {
        guard jobs[service.id] == nil else { return false }
        guard persist(entries.filter { $0.id != service.id }) else { return false }
        if !ServiceSwitchEdition.isLite && service.usesKeychainSecret == true {
            do { try ServiceKeychain.remove(service.id) }
            catch { storageError = error.localizedDescription }
        }
        commandResults[service.id] = nil
        let resultURL = commandResultURL(service.id)
        if Launcher.isOwnedRegularFile(resultURL) { try? FileManager.default.removeItem(at: resultURL) }
        let url = log(service)
        if Launcher.isOwnedRegularFile(url) { try? FileManager.default.removeItem(at: url) }
        return true
    }

    func move(from offsets: IndexSet, to destination: Int) {
        guard !offsets.isEmpty, offsets.allSatisfy(entries.indices.contains),
              (0...entries.count).contains(destination) else { return }
        let moved = offsets.map { entries[$0] }
        var updated = entries.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
        let insertion = destination - offsets.count(in: 0..<destination)
        updated.insert(contentsOf: moved, at: insertion)
        if updated != entries { _ = persist(updated) }
    }

    private func persist(_ updated: [Service]) -> Bool {
        guard !loadFailed else { return false }
        do {
            try JSONEncoder().encode(updated).write(to: folder.appending(path: "services.json"), options: .atomic)
            let oldCommands = Dictionary(entries.map { ($0.id, $0.command) }, uniquingKeysWith: { first, _ in first })
            entries = updated
            for service in updated where oldCommands[service.id] != service.command && jobs[service.id] == nil {
                if case .failed = states[service.id] { states[service.id] = .off }
            }
            storageError = nil
            return true
        } catch {
            storageError = error.localizedDescription
            return false
        }
    }

    func state(_ service: Service) -> ServiceState { states[service.id] ?? .off }

    func log(_ service: Service) -> URL { folder.appending(path: "\(service.id).log") }

    var lastVisibleCommand: Service? {
        entries.filter {
            $0.isOnDemand && $0.showsInMenuBar != false && commandResults[$0.id]?.finished != nil
        }.max { (commandResults[$0.id]?.finished ?? .distantPast) < (commandResults[$1.id]?.finished ?? .distantPast) }
    }

    func commandIsRunning(_ service: Service) -> Bool {
        service.isOnDemand && jobs[service.id] != nil
    }

    func runCommand(_ service: Service) {
        guard service.isOnDemand, ServiceSwitchEdition.supports(service), !loadFailed,
              entries.contains(service), jobs[service.id] == nil else { return }
        commandResults[service.id] = CommandResult()
        states[service.id] = .starting
        jobs[service.id] = Task { await finishCommand(service) }
    }

    func cancelCommand(_ service: Service) {
        if commandIsRunning(service) { requestStop(service.id) }
    }

    private func commandResultURL(_ id: UUID) -> URL {
        folder.appending(path: "\(id).command-result.json")
    }

    private func finishCommand(_ service: Service) async {
        let id = service.id
        var outcome: CommandResult.Outcome
        var detail: String?
        do {
            let (resolved, scope) = try resolveWorkingFolder(for: service)
            defer { scope?.stopAccessingSecurityScopedResource() }
            let secret = service.usesKeychainSecret == true ? try ServiceKeychain.get(id) : nil
            try await prepare(resolved, secret: secret, output: { text in
                self.commandResults[id]?.output = text
            })
            let status = try await execute(resolved.command, service: resolved, secret: secret,
                                           showRunning: true, sampleDuration: nil, streamsOutput: true) { text in
                self.commandResults[id]?.output = text
            } ?? 0
            try Task.checkCancellation()
            outcome = status == 0 ? .succeeded : .failed
            if status != 0 { detail = exitMessage(status) }
        } catch {
            outcome = Task.isCancelled || error is CancellationError ? .cancelled : .failed
            if outcome == .failed { detail = error.localizedDescription }
        }
        var result = commandResults[id] ?? CommandResult()
        result.finished = Date()
        result.outcome = outcome
        result.detail = detail
        jobs[id] = nil
        stopDeadlines[id] = nil
        states[id] = nil
        commandResults[id] = result
        do {
            try JSONEncoder().encode(result).write(to: commandResultURL(id), options: .atomic)
        } catch {
            storageError = error.localizedDescription
        }
        if outcome != .cancelled { reportIncident(service, .commandCompleted(outcome)) }
    }

    func toggle(_ service: Service) {
        guard !service.isOnDemand else { runCommand(service); return }
        if jobs[service.id] != nil {
            requestStop(service.id)
        } else {
            start(service, automatic: false)
        }
    }

    private func requestStop(_ id: UUID) {
        guard let job = jobs[id] else {
            states[id] = .off
            return
        }
        guard states[id] != .stopping else { return }
        states[id] = .stopping
        stopDeadlines[id] = Date().addingTimeInterval(2)
        if let pid = groups[id] { kill(-pid, SIGTERM) }
        job.cancel()
    }

    func stopFromShortcut(_ service: Service) async throws -> ServiceState {
        try Task.checkCancellation()
        requestStop(service.id)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while state(service) == .stopping, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        return state(service)
    }

    func startFromShortcut(_ service: Service) async throws -> ServiceState {
        try Task.checkCancellation()
        if jobs[service.id] == nil {
            start(service, automatic: false, allowsInteractiveSignIn: false)
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while [.starting, .checking].contains(state(service)), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        return state(service)
    }

    private func start(_ service: Service, automatic: Bool, allowsInteractiveSignIn: Bool = true) {
        states[service.id] = service.authCommand.isEmpty ? .starting : .checking
        jobs[service.id] = Task {
            await run(service, automatic: automatic, allowsInteractiveSignIn: allowsInteractiveSignIn)
        }
    }

    func startConfiguredServices() {
        for service in entries where !service.isOnDemand && service.startsAtLogin == true && jobs[service.id] == nil
            && ServiceSwitchEdition.supports(service) {
            start(service, automatic: true)
        }
    }

    func terminate() {
        jobs.values.forEach { $0.cancel() }
        groups.values.forEach { kill(-$0, SIGKILL) }
        for directory in sshStaging.values { try? FileManager.default.removeItem(at: directory) }
    }

    private func run(_ service: Service, automatic: Bool, allowsInteractiveSignIn: Bool) async {
        let id = service.id
        defer {
            jobs[id] = nil
            stopDeadlines[id] = nil
        }
        do {
            let (service, scope) = try resolveWorkingFolder(for: service)
            defer { scope?.stopAccessingSecurityScopedResource() }
            let secret = !ServiceSwitchEdition.isLite && service.usesKeychainSecret == true ? try ServiceKeychain.get(id) : nil
            try await prepare(service, secret: secret, allowsInteractiveSignIn: allowsInteractiveSignIn)
            if let port = Service.staticFileServerPort(service.command) {
                try await runStaticServer(service, port: port, ready: { self.states[id] = .running })
                try Task.checkCancellation()
                throw SignInError(message: L10n.text("The static file server stopped unexpectedly."))
            }
            let status = try await execute(service.command, service: service, secret: secret, showRunning: true)
            try Task.checkCancellation()
            let message = exitMessage(status)
            states[id] = .failed(message)
            reportIncident(service, .unexpectedExit(message))
        } catch is InteractiveSignInRequired {
            states[id] = .signInRequired
        } catch {
            if Task.isCancelled || error is CancellationError {
                states[id] = .off
                return
            }
            let wasRunning = states[id] == .running
            let message = error.localizedDescription
            states[id] = .failed(message)
            if wasRunning {
                reportIncident(service, .unexpectedExit(message))
            } else if automatic {
                reportIncident(service, .startupFailure(message))
            }
        }
    }

    // A draft gets its own process group and log, even when editing a saved service.
    func test(_ draft: Service, secret input: String,
              phase: @escaping (ServiceState) -> Void = { _ in },
              output: @escaping (String) -> Void = { _ in }) async throws {
        guard !loadFailed else { throw CocoaError(.fileReadNoPermission) }
        let (resolved, scope) = try resolveWorkingFolder(for: draft)
        defer { scope?.stopAccessingSecurityScopedResource() }
        var sample = resolved
        sample.id = UUID()
        let id = sample.id
        defer {
            states[id] = nil
            stopDeadlines[id] = nil
            let url = log(sample)
            if Launcher.isOwnedRegularFile(url) { try? FileManager.default.removeItem(at: url) }
        }
        let secret: String?
        if !ServiceSwitchEdition.isLite && draft.usesKeychainSecret == true {
            secret = input.isEmpty ? try ServiceKeychain.get(draft.id) : input
        } else {
            secret = nil
        }
        phase(sample.authCommand.isEmpty ? .starting : .checking)
        try await prepare(sample, secret: secret, testPhase: phase, output: output)
        if !sample.isOnDemand, let port = Service.staticFileServerPort(sample.command) {
            try await runStaticServer(sample, port: port, sample: true, ready: { phase(.running) })
            return
        }
        phase(.running)
        let status = try await execute(sample.command, service: sample, secret: secret, sampleDuration: sample.isOnDemand ? nil : .seconds(3), output: output)
        try Task.checkCancellation()
        if let status, !sample.isOnDemand || status != 0 { throw SignInError(message: exitMessage(status)) }
    }

    private func runStaticServer(_ service: Service, port: UInt16, sample: Bool = false,
                                 ready: () -> Void) async throws {
        try Task.checkCancellation()
        let server = try StaticFileServer(directory: service.workingDirectory, port: port)
        var events = server.start().makeAsyncIterator()
        defer { server.stop() }
        guard try await events.next() != nil else { throw CancellationError() }
        ready()
        if sample {
            try await Task.sleep(for: .seconds(3))
        } else {
            _ = try await events.next()
        }
    }

    private func exitMessage(_ status: Int32) -> String {
        if status & 0x7f == 0 {
            let code = status >> 8
            if Self.isSandboxed && (code == 126 || code == 127) {
                return L10n.format("Exited with code %d. Check the log for a missing command or an executable blocked by App Sandbox.", code)
            }
            return L10n.format("Exited with code %d", code)
        }
        return L10n.format("Stopped by signal %d", status & 0x7f)
    }

    static let isSandboxed: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(task, "com.apple.security.app-sandbox" as CFString, nil) as? Bool == true
    }()

    func requiresWorkingFolderAuthorization(_ service: Service) -> Bool {
        guard Self.isSandboxed, service.directoryBookmark == nil,
              !service.directory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let container = URL.applicationSupportDirectory
            .deletingLastPathComponent().deletingLastPathComponent()
            .resolvingSymlinksInPath().standardizedFileURL.path
        let folder = URL(fileURLWithPath: service.workingDirectory, isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL.path
        return folder != container && !folder.hasPrefix(container + "/")
    }

    func checkConfiguration(_ service: Service) throws {
        let (_, scope) = try resolveWorkingFolder(for: service)
        scope?.stopAccessingSecurityScopedResource()
    }

    private func resolveWorkingFolder(for service: Service) throws -> (Service, URL?) {
        guard ServiceSwitchEdition.supports(service) else {
            throw SignInError(message: ServiceSwitchEdition.unavailableMessage)
        }
        if Service.requiresExplicitServingFolder(service.command),
           service.directory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw SignInError(message: L10n.text("Choose a working folder for the Python file server."))
        }

        guard !requiresWorkingFolderAuthorization(service) else {
            throw SignInError(message: L10n.text("Authorize the working folder in Settings before starting this service."))
        }

        var resolved = service
        var scope: URL?
        if Self.isSandboxed, let bookmark = service.directoryBookmark {
            var stale = false
            guard let folder = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI],
                                        relativeTo: nil, bookmarkDataIsStale: &stale),
                  !stale, folder.startAccessingSecurityScopedResource() else {
                throw SignInError(message: L10n.text("Working folder access expired. Choose the folder again in Settings."))
            }
            scope = folder
            resolved.directory = folder.path
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.workingDirectory, isDirectory: &isDirectory),
              isDirectory.boolValue,
              FileManager.default.isReadableFile(atPath: resolved.workingDirectory) else {
            scope?.stopAccessingSecurityScopedResource()
            throw SignInError(message: L10n.text("Working folder unavailable. Choose it again in Settings."))
        }
        return (resolved, scope)
    }

    private func prepare(_ service: Service, secret: String?, allowsInteractiveSignIn: Bool = true,
                         testPhase: ((ServiceState) -> Void)? = nil,
                         output: ((String) -> Void)? = nil) async throws {
        let id = service.id
        try Task.checkCancellation()
        if !ServiceSwitchEdition.isLite && !service.authCommand.isEmpty {
            var needsAuth = true
            if !service.authCheck.isEmpty {
                let status = try await execute(service.authCheck, service: service, secret: secret, output: output)
                needsAuth = status != 0
            }
            try Task.checkCancellation()
            if needsAuth {
                guard allowsInteractiveSignIn else { throw InteractiveSignInRequired() }
                if service.signInMode == .browser {
                    states[id] = .browserSignIn
                    testPhase?(.browserSignIn)
                    let status = try await execute(service.authCommand, service: service, secret: secret, output: output)
                    try Task.checkCancellation()
                    guard status == 0 else {
                        throw SignInError(message: testPhase != nil ? L10n.text("Browser sign-in failed.") : L10n.text("Browser sign-in failed. Check the service log."))
                    }
                } else {
                    states[id] = .authenticating
                    testPhase?(.authenticating)
                    try await authenticate(service)
                }
            }
        }

        try Task.checkCancellation()
    }

    private func execute(_ command: String, service: Service, secret: String?, showRunning: Bool = false,
                         output: ((String) -> Void)? = nil) async throws -> Int32 {
        let result = try await execute(command, service: service, secret: secret, showRunning: showRunning, sampleDuration: nil, output: output)
        return result ?? 0
    }

    private func execute(_ command: String, service: Service, secret: String?,
                         showRunning: Bool = false, sampleDuration: Duration?, streamsOutput: Bool = false,
                         output: ((String) -> Void)? = nil) async throws -> Int32? {
        try Task.checkCancellation()
        let id = service.id
        let capture = output.map { _ in Launcher.OutputCapture(limit: streamsOutput ? 16_384 : 12_288) }
        defer {
            if let staged = sshStaging.removeValue(forKey: id) {
                try? FileManager.default.removeItem(at: staged)
            }
        }
        let pid: pid_t
        if let tunnel = LiteSSHTunnel(command: command), command == service.command {
            let staging = FileManager.default.temporaryDirectory
                .appending(path: "ServiceSwitch-ssh-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            sshStaging[id] = staging
            let key = staging.appending(path: "identity")
            let hosts = staging.appending(path: "known_hosts")
            try stageSSHFile(service.sshIdentityBookmark, to: key)
            try stageSSHFile(service.sshKnownHostsBookmark, to: hosts)
            pid = try Launcher.startSSH(arguments: tunnel.arguments(key: key, knownHosts: hosts),
                                        log: log(service), capture: capture)
        } else {
            guard !ServiceSwitchEdition.isLite else {
                throw SignInError(message: ServiceSwitchEdition.unavailableMessage)
            }
            pid = try Launcher.start(command: command, directory: service.workingDirectory,
                                     log: log(service), secret: secret, capture: capture)
        }
        groups[id] = pid
        if showRunning { states[id] = .running }
        defer { groups[id] = nil }

        // Check the group before reaping its leader so its ID cannot be reused during cleanup.
        var info = siginfo_t()
        let sampleDeadline = sampleDuration.map { ContinuousClock.now.advanced(by: $0) }
        var observedSample = false
        var lastOutput = ""
        while true {
            if streamsOutput, let capture, let output {
                let text = capture.text
                if text != lastOutput {
                    lastOutput = text
                    output(text)
                }
            }
            if let deadline = stopDeadlines[id], Date() >= deadline {
                kill(-pid, SIGKILL)
            }
            let result = waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT)
            if result == 0, info.si_pid != 0 { break }
            if result == -1, errno != EINTR { try Launcher.check(errno) }
            if stopDeadlines[id] == nil {
                if let sampleDeadline, ContinuousClock.now >= sampleDeadline {
                    observedSample = true
                }
                if observedSample || Task.isCancelled {
                    stopDeadlines[id] = Date().addingTimeInterval(2)
                    kill(-pid, SIGTERM)
                }
            }
            await pause()
        }
        if let deadline = stopDeadlines[id] {
            while Date() < deadline, groupHasChildren(pid) { await pause() }
        }
        kill(-pid, SIGKILL)
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 {
            if errno != EINTR { try Launcher.check(errno) }
        }
        groups[id] = nil
        if let output, let capture {
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(350))
            while !capture.isComplete, ContinuousClock.now < deadline { await pause() }
            let text = capture.text
            if !text.isEmpty { output(text) }
        }
        return observedSample ? nil : status
    }

    private func stageSSHFile(_ bookmark: Data?, to destination: URL) throws {
        let error = SignInError(message: L10n.text("Select the SSH private key and known hosts file again in Settings."))
        guard let bookmark else { throw error }
        var stale = false
        guard let source = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI],
                                    relativeTo: nil, bookmarkDataIsStale: &stale),
              !stale, source.startAccessingSecurityScopedResource() else { throw error }
        defer { source.stopAccessingSecurityScopedResource() }
        let descriptor = open(source.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw error }
        let input = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? input.close() }
        var info = stat()
        let limit = 1_048_576
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let data = try input.read(upToCount: limit + 1), !data.isEmpty, data.count <= limit else { throw error }
        let outputFD = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard outputFD >= 0 else { throw error }
        let output = FileHandle(fileDescriptor: outputFD, closeOnDealloc: true)
        defer { try? output.close() }
        try output.write(contentsOf: data)
    }

    private func groupHasChildren(_ pid: pid_t) -> Bool {
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PGRP, pid]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0 else { return true }
        // The kernel may reserve room for extra entries in the sizing call.
        var processes = [kinfo_proc](repeating: kinfo_proc(), count: max(1, size / MemoryLayout<kinfo_proc>.stride))
        let result = processes.withUnsafeMutableBytes { buffer in
            sysctl(&mib, UInt32(mib.count), buffer.baseAddress, &size, nil, 0)
        }
        return result != 0 || size > MemoryLayout<kinfo_proc>.stride
    }

    private func pause() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(150)) {
                continuation.resume()
            }
        }
    }

    private func authenticate(_ service: Service) async throws {
        let directory = folder.appending(path: "signin-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let script = directory.appending(path: "Sign In.command")
        let result = directory.appending(path: "result")
        let temporaryResult = directory.appending(path: "result.tmp")
        let content = """
        #!/bin/zsh -l
        report_status() {
            print -r -- "$1" > \(Launcher.quote(temporaryResult.path)) &&
                /bin/mv -f -- \(Launcher.quote(temporaryResult.path)) \(Launcher.quote(result.path))
        }
        trap 'report_status 130; exit 130' HUP INT TERM
        [[ -d \(Launcher.quote(directory.path)) ]] || exit 130
        cd -- \(Launcher.quote(service.workingDirectory)) || { report_status 1; exit 1; }
        (eval \(Launcher.quote(service.authCommand)))
        exit_code=$?
        report_status "$exit_code"
        exit "$exit_code"
        """
        try Data(content.utf8).write(to: script)
        try Launcher.check(chmod(script.path, 0o700) == 0 ? 0 : errno)
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            throw SignInError(message: L10n.text("Terminal is unavailable"))
        }
        let configuration = NSWorkspace.OpenConfiguration()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: configuration) { _, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(300))
        while !Task.isCancelled {
            if let value = try? String(contentsOf: result, encoding: .utf8),
               let code = Int(value.trimmingCharacters(in: .whitespacesAndNewlines)) {
                if code != 0 { throw SignInError(message: L10n.format("Sign-in exited with code %ld", code)) }
                return
            }
            if ContinuousClock.now >= deadline {
                throw SignInError(message: L10n.text("Stopped waiting for Terminal sign-in. Press Control-C in Terminal to end the sign-in command."))
            }
            await pause()
        }
        throw CancellationError()
    }
}

private struct InteractiveSignInRequired: Error {}

private struct SignInError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
