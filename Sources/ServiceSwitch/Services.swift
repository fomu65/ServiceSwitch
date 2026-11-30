import AppKit
import Foundation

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
    var authCommand = ""
    var authCheck = ""
    var signInMode: SignInMode?
    var startsAtLogin: Bool?
    var showsInMenuBar: Bool?
    var usesKeychainSecret: Bool?

    static func requiresExplicitServingFolder(_ command: String) -> Bool {
        command.range(of: #"^python3 -m http\.server [0-9]+ --bind 127\.0\.0\.1$"#, options: .regularExpression) != nil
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

    var control: (symbol: String, tint: NSColor, action: String?) {
        switch self {
        case .off: return ("circle", .systemGray, L10n.text("Start"))
        case .running: return ("checkmark.circle.fill", .systemGreen, L10n.text("Stop"))
        case .failed: return ("exclamationmark.circle.fill", .systemRed, L10n.text("Retry"))
        case .signInRequired: return ("exclamationmark.circle.fill", .systemOrange, L10n.text("Start"))
        case .stopping: return ("clock.fill", .systemOrange, nil)
        case .starting, .checking, .authenticating, .browserSignIn:
            return ("clock.fill", .systemOrange, L10n.text("Cancel"))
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
        let expected = entries.compactMap { states[$0.id] }.filter { $0 != .off && $0 != .stopping }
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

enum ServiceIncident: Equatable {
    case startupFailure(String)
    case unexpectedExit(String)
}

@MainActor
final class Services: ObservableObject {
    @Published private(set) var entries: [Service] = []
    @Published private(set) var states: [UUID: ServiceState] = [:]
    @Published var storageError: String?
    @Published var showsMenuBarStatus: Bool {
        didSet { preferences.set(showsMenuBarStatus, forKey: Self.menuBarStatusKey) }
    }

    @Published var menuBarIcon: MenuBarIcon {
        didSet { preferences.set(menuBarIcon.storedValue, forKey: Self.menuBarIconKey) }
    }

    private static let menuBarIconKey = "menuBarIcon"
    private static let menuBarStatusKey = "showsMenuBarStatus"
    private let preferences: UserDefaults
    private let folder: URL
    private let reportIncident: (Service, ServiceIncident) -> Void
    private var jobs: [UUID: Task<Void, Never>] = [:]
    private var groups: [UUID: pid_t] = [:]
    private var stopDeadlines: [UUID: Date] = [:]
    private var loadFailed = false

    init(folder: URL = URL.applicationSupportDirectory.appending(path: "ServiceSwitch", directoryHint: .isDirectory),
         preferences: UserDefaults = .standard,
         reportIncident: @escaping (Service, ServiceIncident) -> Void = { _, _ in }) {
        self.folder = folder
        self.preferences = preferences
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
            }
        } catch {
            loadFailed = true
            storageError = error.localizedDescription
        }
    }

    func save(_ service: Service) -> Bool {
        var updated = entries
        if let index = updated.firstIndex(where: { $0.id == service.id }) {
            updated[index] = service
        } else {
            updated.append(service)
        }
        return persist(updated)
    }

    func saveEditor(_ service: Service, secret: String) -> Bool {
        guard !loadFailed else { return false }
        let hadCredential = entries.first { $0.id == service.id }?.usesKeychainSecret == true
        do {
            let replacesCredential = service.usesKeychainSecret == true && !secret.isEmpty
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
            if hadCredential && service.usesKeychainSecret != true {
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
        if service.usesKeychainSecret == true {
            do { try ServiceKeychain.remove(service.id) }
            catch { storageError = error.localizedDescription }
        }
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
            entries = updated
            storageError = nil
            return true
        } catch {
            storageError = error.localizedDescription
            return false
        }
    }

    func state(_ service: Service) -> ServiceState { states[service.id] ?? .off }

    func log(_ service: Service) -> URL { folder.appending(path: "\(service.id).log") }

    func toggle(_ service: Service) {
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
        for service in entries where service.startsAtLogin == true && jobs[service.id] == nil {
            start(service, automatic: true)
        }
    }

    func terminate() {
        jobs.values.forEach { $0.cancel() }
        groups.values.forEach { kill(-$0, SIGKILL) }
    }

    private func run(_ service: Service, automatic: Bool, allowsInteractiveSignIn: Bool) async {
        let id = service.id
        defer {
            jobs[id] = nil
            stopDeadlines[id] = nil
        }
        do {
            let secret = service.usesKeychainSecret == true ? try ServiceKeychain.get(id) : nil
            try await prepare(service, secret: secret, allowsInteractiveSignIn: allowsInteractiveSignIn)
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
        var sample = draft
        sample.id = UUID()
        let id = sample.id
        defer {
            states[id] = nil
            stopDeadlines[id] = nil
            let url = log(sample)
            if Launcher.isOwnedRegularFile(url) { try? FileManager.default.removeItem(at: url) }
        }
        let secret: String?
        if draft.usesKeychainSecret == true {
            secret = input.isEmpty ? try ServiceKeychain.get(draft.id) : input
        } else {
            secret = nil
        }
        phase(sample.authCommand.isEmpty ? .starting : .checking)
        try await prepare(sample, secret: secret, testPhase: phase, output: output)
        phase(.running)
        let status = try await execute(sample.command, service: sample, secret: secret, sampleDuration: .seconds(3), output: output)
        try Task.checkCancellation()
        if let status { throw SignInError(message: exitMessage(status)) }
    }

    private func exitMessage(_ status: Int32) -> String {
        if status & 0x7f == 0 {
            return L10n.format("Exited with code %d", status >> 8)
        }
        return L10n.format("Stopped by signal %d", status & 0x7f)
    }

    func checkConfiguration(_ service: Service) throws {
        if Service.requiresExplicitServingFolder(service.command),
           service.directory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw SignInError(message: L10n.text("Choose a working folder for the Python file server."))
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: service.workingDirectory, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: L10n.text("Working directory unavailable")])
        }

    }

    private func prepare(_ service: Service, secret: String?, allowsInteractiveSignIn: Bool = true,
                         testPhase: ((ServiceState) -> Void)? = nil,
                         output: ((String) -> Void)? = nil) async throws {
        let id = service.id
        try Task.checkCancellation()
        try checkConfiguration(service)
        if !service.authCommand.isEmpty {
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
                         showRunning: Bool = false, sampleDuration: Duration?,
                         output: ((String) -> Void)? = nil) async throws -> Int32? {
        try Task.checkCancellation()
        let id = service.id
        let capture = output.map { _ in Launcher.OutputCapture() }
        let pid = try Launcher.start(command: command, directory: service.workingDirectory,
                                     log: log(service), secret: secret, capture: capture)
        groups[id] = pid
        if showRunning { states[id] = .running }
        defer { groups[id] = nil }

        // Check the group before reaping its leader so its ID cannot be reused during cleanup.
        var info = siginfo_t()
        let sampleDeadline = sampleDuration.map { ContinuousClock.now.advanced(by: $0) }
        var observedSample = false
        while true {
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
