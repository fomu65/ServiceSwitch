import AppIntents
import AppKit

struct SavedServiceEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Saved Service"
    static let defaultQuery = SavedServiceQuery()

    let id: UUID
    let name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

struct SavedServiceQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [SavedServiceEntity] {
        let entries = try serviceStore().entries.filter { !$0.isOnDemand && ServiceSwitchEdition.supports($0) }
        return identifiers.compactMap { id in
            entries.first(where: { $0.id == id }).map { SavedServiceEntity(id: $0.id, name: $0.name) }
        }
    }

    @MainActor
    func entities(matching string: String) async throws -> [SavedServiceEntity] {
        let entries = try serviceStore().entries.filter { !$0.isOnDemand && ServiceSwitchEdition.supports($0) }
        return entries.filter { string.isEmpty || $0.name.localizedStandardContains(string) }
            .map { SavedServiceEntity(id: $0.id, name: $0.name) }
    }

    @MainActor
    func suggestedEntities() async throws -> [SavedServiceEntity] {
        try await entities(matching: "")
    }
}

enum ShortcutServiceStatus: String, AppEnum {
    case off, starting, signInRequired, running, stopping, failed

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Service Status"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .off: "Off", .starting: "Starting", .signInRequired: "Sign-in Required",
        .running: "Running", .stopping: "Stopping", .failed: "Failed"
    ]

    init(_ state: ServiceState) {
        switch state {
        case .off: self = .off
        case .starting, .checking: self = .starting
        case .signInRequired, .authenticating, .browserSignIn: self = .signInRequired
        case .running: self = .running
        case .stopping: self = .stopping
        case .failed: self = .failed
        }
    }
}

struct StartServiceIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Service"
    static let description = IntentDescription("Start a saved service and return its status.")
    @Parameter(title: "Service") var service: SavedServiceEntity
    static var parameterSummary: some ParameterSummary { Summary("Start \(\.$service)") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<ShortcutServiceStatus> {
        let store = try serviceStore()
        let entry = try savedService(service.id, in: store)
        return .result(value: ShortcutServiceStatus(try await store.startFromShortcut(entry)))
    }
}

struct StopServiceIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Service"
    static let description = IntentDescription("Stop a saved service and return its status.")
    @Parameter(title: "Service") var service: SavedServiceEntity
    static var parameterSummary: some ParameterSummary { Summary("Stop \(\.$service)") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<ShortcutServiceStatus> {
        let store = try serviceStore()
        let entry = try savedService(service.id, in: store)
        return .result(value: ShortcutServiceStatus(try await store.stopFromShortcut(entry)))
    }
}

struct RestartServiceIntent: AppIntent {
    static let title: LocalizedStringResource = "Restart Service"
    static let description = IntentDescription("Wait for a saved service to stop, then start it and return its status.")
    @Parameter(title: "Service") var service: SavedServiceEntity
    static var parameterSummary: some ParameterSummary { Summary("Restart \(\.$service)") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<ShortcutServiceStatus> {
        let store = try serviceStore()
        let entry = try savedService(service.id, in: store)
        let stopped = try await store.stopFromShortcut(entry)
        guard stopped == .off else { return .result(value: ShortcutServiceStatus(stopped)) }
        let current = try savedService(service.id, in: store)
        return .result(value: ShortcutServiceStatus(try await store.startFromShortcut(current)))
    }
}

struct GetServiceStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Service Status"
    static let description = IntentDescription("Get the current status of a saved service. Running means the command process is alive.")
    @Parameter(title: "Service") var service: SavedServiceEntity
    static var parameterSummary: some ParameterSummary { Summary("Get status of \(\.$service)") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<ShortcutServiceStatus> {
        let store = try serviceStore()
        let entry = try savedService(service.id, in: store)
        return .result(value: ShortcutServiceStatus(store.state(entry)))
    }
}

struct ServiceSwitchShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartServiceIntent(), phrases: ["Start a service with \(.applicationName)"],
                    shortTitle: "Start Service", systemImageName: "play.circle")
        AppShortcut(intent: StopServiceIntent(), phrases: ["Stop a service with \(.applicationName)"],
                    shortTitle: "Stop Service", systemImageName: "stop.circle")
        AppShortcut(intent: RestartServiceIntent(), phrases: ["Restart a service with \(.applicationName)"],
                    shortTitle: "Restart Service", systemImageName: "arrow.clockwise")
        AppShortcut(intent: GetServiceStatusIntent(), phrases: ["Get service status with \(.applicationName)"],
                    shortTitle: "Get Service Status", systemImageName: "info.circle")
    }
}

@MainActor
private func serviceStore() throws -> Services {
    guard let delegate = NSApplication.shared.delegate as? AppDelegate else {
        throw ShortcutServiceError(message: L10n.text("ServiceSwitch is unavailable."))
    }
    return delegate.services
}

@MainActor
private func savedService(_ id: UUID, in store: Services) throws -> Service {
    guard let service = store.entries.first(where: { $0.id == id }) else {
        throw ShortcutServiceError(message: L10n.text("This saved service is no longer available."))
    }
    guard !service.isOnDemand, ServiceSwitchEdition.supports(service) else {
        throw ShortcutServiceError(message: ServiceSwitchEdition.unavailableMessage)
    }
    return service
}

private struct ShortcutServiceError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
