import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers
#if SERVICESWITCH_SPARKLE
import Sparkle
#endif

private let supportContactURL = URL(string: "https://highgravityconsulting.com/#contact")!

enum SettingsPage: Hashable, Identifiable {
    case overview, about, help, add, addCommand, service(UUID)

    var id: Self { self }
}

@MainActor
private final class SettingsNavigation: ObservableObject {
    @Published var sheet: SettingsPage?
}

@MainActor
final class ServiceSettingsWindows {
    private let navigation = SettingsNavigation()
    private var window: NSWindow?
    private var resultWindow: NSWindow?

    func showResult(_ id: UUID, services: Services) {
        guard let command = services.entries.first(where: { $0.id == id && $0.isOnDemand }),
              services.commandResults[id] != nil else { return }
        if resultWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 380),
                                  styleMask: [.titled, .closable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = L10n.text("Command Result")
            window.isReleasedWhenClosed = false
            window.center()
            resultWindow = window
        }
        resultWindow?.contentViewController = NSHostingController(rootView: CommandResultView(
            command: command, services: services
        ).environment(\.layoutDirection, L10n.isRightToLeft ? .rightToLeft : .leftToRight))
        NSApp.activate(ignoringOtherApps: true)
        resultWindow?.makeKeyAndOrderFront(nil)
    }

    func show(_ page: SettingsPage, services: Services) {
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 430),
                                  styleMask: [.titled, .closable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = L10n.text(ServiceSwitchEdition.isLite ? "ServiceSwitch Lite Settings" : "ServiceSwitch Settings")
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: SettingsView(
                navigation: navigation, services: services,
                showResult: { [weak self] in self?.showResult($0, services: services) },
                fitHeight: { [weak self] in self?.fitHeight($0) }
            ).environment(\.layoutDirection, L10n.isRightToLeft ? .rightToLeft : .leftToRight))
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        if page != .overview { navigation.sheet = page }
    }

    private func fitHeight(_ height: CGFloat) {
        guard let window, let screen = window.screen ?? NSScreen.main, height.isFinite else { return }
        let visible = screen.visibleFrame.insetBy(dx: 0, dy: 16)
        let frame = window.frame
        let content = window.contentRect(forFrameRect: frame)
        let ideal = ceil(height) + frame.height - content.height
        let target = min(ideal, visible.height)
        guard target > frame.height else { return }

        var resized = frame
        resized.size.height = target
        resized.origin.y = max(visible.minY, min(frame.maxY, visible.maxY) - target)
        window.setFrame(resized, display: true)
    }

}

private struct CommandResultView: View {
    let command: Service
    @ObservedObject var services: Services
    @State private var showsCapturedOutput = false

    var body: some View {
        if let result = services.commandResults[command.id] {
            let lines = result.output.split(separator: "\n", omittingEmptySubsequences: false)
            let visibleOutput = showsCapturedOutput ? result.output : lines.suffix(50).joined(separator: "\n")
            VStack(alignment: .leading, spacing: 12) {
                Text(command.name).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                HStack {
                    if let outcome = result.outcome, let finished = result.finished {
                        Label(outcome.label, systemImage: outcome == .succeeded ? "checkmark.circle" :
                                outcome == .failed ? "exclamationmark.circle" : "xmark.circle")
                        Text(finished.timeIntervalSince(result.started),
                             format: .number.precision(.fractionLength(1))) + Text(" seconds")
                    } else {
                        ProgressView().controlSize(.small)
                        Text(verbatim: services.state(command).label)
                    }
                }
                if let detail = result.detail { Text(verbatim: detail).foregroundStyle(.secondary) }
                ScrollView {
                    Text(visibleOutput.isEmpty ? L10n.text("No output yet.") : visibleOutput)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .environment(\.layoutDirection, .leftToRight)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("Command output")
                HStack {
                    Button("Copy Output") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(visibleOutput, forType: .string)
                    }
                    .disabled(visibleOutput.isEmpty)
                    if lines.count > 50 {
                        Button(showsCapturedOutput ? L10n.text("Show Last 50 Lines") : L10n.text("Show Captured Output")) {
                            showsCapturedOutput.toggle()
                        }
                    }
                    Spacer()
                    if result.outcome == nil {
                        Button("Cancel") { services.cancelCommand(command) }
                            .disabled(services.state(command) == .stopping)
                    } else {
                        Button("Run Again") {
                            if let latest = services.entries.first(where: { $0.id == command.id }) { services.runCommand(latest) }
                        }
                        .disabled(!services.entries.contains { $0.id == command.id })
                    }
                }
            }
            .padding(18)
            .frame(minWidth: 460, minHeight: 270)
        } else {
            Text("No command result is available.").padding()
        }
    }
}

private struct TrailingSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label.accessibilityHidden(true)
            Spacer(minLength: 12)
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .labelsHidden()
                .toggleStyle(.switch)
        }
    }
}

private struct SettingsHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct ServiceRowFrames: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]

    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { _, newest in newest }
    }
}

private struct SettingsView: View {
    @Environment(\.layoutDirection) private var layoutDirection
    @ObservedObject var navigation: SettingsNavigation
    @ObservedObject var services: Services

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var draggedService: UUID?
    @State private var rowFrames: [UUID: CGRect] = [:]
    @State private var dragStartFrames: [UUID: CGRect] = [:]
    @State private var dragDestination: Int?

    private var displayedServices: [Service] {
        var entries = services.entries.filter { !$0.isOnDemand }
        if let draggedService, let dragDestination,
           let source = entries.firstIndex(where: { $0.id == draggedService }),
           entries.indices.contains(dragDestination) {
            let entry = entries.remove(at: source)
            entries.insert(entry, at: dragDestination)
        }
        return entries
    }

    @State private var pendingImport: ServiceImport?
    @State private var confirmsImport = false
    @State private var confirmsCloudSync = false

    let showResult: (UUID) -> Void
    let fitHeight: (CGFloat) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(ServiceSwitchEdition.isLite ? L10n.text("Services") : L10n.text("Persistent Services"))
                        .font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Menu("Transfer") {
                        Button("Import Services…", action: chooseServicesFile)
                        Button("Export Services…", action: exportServices)
                            .disabled(services.entries.isEmpty)
                    }
                    Button {
                        navigation.sheet = .add
                    } label: {
                        Label("Add Service", systemImage: "plus")
                    }
                }
                GroupBox {
                    VStack(spacing: 8) {
                        if displayedServices.isEmpty {
                            HStack {
                                Text("No services yet")
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                        }
                        ForEach(displayedServices) { service in
                            VStack(spacing: 8) {
                                if service.id != displayedServices.first?.id { Divider() }
                                serviceRow(service)
                            }
                            .background {
                                GeometryReader { proxy in
                                    Color.clear.preference(key: ServiceRowFrames.self,
                                                           value: [service.id: proxy.frame(in: .global)])
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .onPreferenceChange(ServiceRowFrames.self) { rowFrames = $0 }
                    .onChange(of: draggedService) { id in
                        if id == nil {
                            dragStartFrames = [:]
                            dragDestination = nil
                        }
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: displayedServices.map(\.id))
                }

                if !ServiceSwitchEdition.isLite {
                    HStack {
                        Text("Run-on-demand Commands").font(.headline).accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button { navigation.sheet = .addCommand } label: {
                            Label("Add Command", systemImage: "plus")
                        }
                    }
                    GroupBox {
                        VStack(spacing: 8) {
                            let commands = services.entries.filter(\.isOnDemand)
                            if commands.isEmpty {
                                Text("No commands yet").foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            ForEach(commands) { command in
                                if command.id != commands.first?.id { Divider() }
                                commandRow(command)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }

                settingsGroup("Menu Bar") {
                    MenuBarIconPicker(selection: $services.menuBarIcon)
                    Divider()
                    Toggle("Show service status in menu bar icon", isOn: $services.showsMenuBarStatus)
                        .toggleStyle(TrailingSwitchStyle())
                }

                if Services.cloudSyncAvailable {
                    settingsGroup("iCloud") {
                        Toggle("Sync services across Macs", isOn: Binding(
                            get: { services.cloudSyncEnabled },
                            set: { enabled in
                                if enabled { confirmsCloudSync = true }
                                else { services.setCloudSyncEnabled(false) }
                            }
                        ))
                        .toggleStyle(TrailingSwitchStyle())
                        if services.cloudSyncEnabled {
                            HStack {
                                if let status = services.cloudSyncStatus {
                                    Text(verbatim: status).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Sync Now") { Task { await services.syncServices() } }
                                    .disabled(services.cloudSyncRunning)
                            }
                        }
                    }
                }
                settingsGroup("Keyboard Shortcuts") {
                    Toggle("Enable service shortcuts", isOn: $services.serviceShortcutsEnabled)
                        .toggleStyle(TrailingSwitchStyle())
                    Divider()
                    HStack {
                        Text("Shortcut base")
                        Spacer()
                        Picker("Shortcut base", selection: $services.serviceShortcutBase) {
                            ForEach(ServiceShortcutBase.allCases, id: \.self) { base in
                                Text(verbatim: base.title).tag(base)
                            }
                        }
                        .labelsHidden()
                        .accessibilityLabel("Shortcut base")
                        .fixedSize()
                    }
                    Text("Press the shortcut base and a service’s key together. Automatic keys follow the service order, from 1 through 0, then A through Z.")
                        .font(.caption).foregroundStyle(.secondary)
                    if !services.unavailableShortcutKeys.isEmpty {
                        let keys = services.unavailableShortcutKeys.map { $0.uppercased() }.joined(separator: ", ")
                        Text("Unavailable shortcuts: \(keys). Try a different base or key.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                #if SERVICESWITCH_SPARKLE
                settingsGroup("Software Update") {
                    if let controller = ServiceSwitchUpdates.controller {
                        SoftwareUpdateControls(controller: controller)
                    } else {
                        Text("This build has no update feed configured.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                #endif

                settingsGroup("Login") {
                    LaunchAtLoginControl()
                }

                aboutRow
                Button { navigation.sheet = .help } label: {
                    Label("ServiceSwitch Help", systemImage: "questionmark.circle")
                }

                if let error = services.storageError {
                    Text(error).foregroundStyle(.red)
                }
            }
            .padding(24)
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(key: SettingsHeightKey.self, value: proxy.size.height)
                }
            }
        }
        .confirmationDialog("Sync Services with iCloud?", isPresented: $confirmsCloudSync, titleVisibility: .visible) {
            Button("Enable iCloud Sync") { services.setCloudSyncEnabled(true) }
        } message: {
            Text("Service definitions and command text will be stored in your private iCloud account. Remove any passwords or tokens embedded in commands before enabling sync.")
        }
        .alert("Import Services?", isPresented: $confirmsImport, presenting: pendingImport) { selection in
            Button("Import") { services.importServices(selection); pendingImport = nil }
                .disabled(selection.services.count == services.runningImportCount(selection))
            Button("Cancel", role: .cancel) { pendingImport = nil }
        } message: { selection in
            let ids = Set(services.entries.map(\.id))
            let running = services.runningImportCount(selection)
            let updates = selection.services.filter { ids.contains($0.id) }.count - running
            Text(verbatim: L10n.format("Add %d, update %d, skip %d running or unsupported. Import only configurations you trust.",
                                      selection.services.count - updates - running, updates, selection.skipped + running))
        }
        .onPreferenceChange(SettingsHeightKey.self, perform: fitHeight)
        .frame(minWidth: 550, minHeight: 340)
        .sheet(item: $navigation.sheet) { page in
            Group {
                switch page {
                case .about:
                    VStack(spacing: 0) {
                        AboutSettings(showHelp: { navigation.sheet = .help })
                        Button("Done", action: dismissSheet)
                            .keyboardShortcut(.defaultAction)
                            .padding(.bottom)
                    }
                    .frame(width: 380)
                    .fixedSize(horizontal: false, vertical: true)
                case .help:
                    ServiceHelpView(close: dismissSheet)
                        .frame(width: 500, height: 440)
                case .add:
                    editor(nil)
                case .addCommand:
                    editor(nil, onDemand: true)
                case .service(let id):
                    if let service = services.entries.first(where: { $0.id == id }) {
                        editor(service)
                    }
                case .overview:
                    EmptyView()
                }
            }
            .environment(\.layoutDirection, layoutDirection)
        }
    }

    private var aboutRow: some View {
        Button {
            navigation.sheet = .about
        } label: {
            GroupBox {
                HStack(spacing: 12) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath))
                        .resizable()
                        .scaledToFit()
                        .frame(width: 40, height: 40)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("About ServiceSwitch").font(.headline)
                        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                            Text("Version \(version)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 12)
                    Image(systemName: "chevron.forward")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, 4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func settingsGroup<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            GroupBox {
                VStack(alignment: .leading, spacing: 8, content: content)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func chooseServicesFile() {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.message = L10n.text("Choose a ServiceSwitch configuration you trust. New services and changed commands have Start on launch turned off.")
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                pendingImport = try services.readServicesImport(from: url)
                confirmsImport = true
            } catch {
                services.storageError = error.localizedDescription
            }
        }
    }

    private func exportServices() {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "ServiceSwitch-services.json"
        panel.message = L10n.text("Exported commands are readable text. Remove any passwords or tokens embedded in commands before sharing this file.")
        panel.beginSheetModal(for: window) { response in
            if response == .OK, let url = panel.url { services.exportServices(to: url) }
        }
    }

    private func commandRow(_ command: Service) -> some View {
        let running = services.commandIsRunning(command)
        let result = services.commandResults[command.id]
        let state = running ? services.state(command).label : result?.outcome?.label
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(command.name)
                if let state { Text(verbatim: state).font(.caption).foregroundStyle(.secondary) }
                if services.serviceShortcutsEnabled,
                   let key = ServiceShortcutBase.assignments(for: services.entries).first(where: { $0.value == command.id })?.key,
                   !services.unavailableShortcutKeys.contains(key) {
                    Text(verbatim: "\(services.serviceShortcutBase.title) + \(key.uppercased())")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if result != nil {
                Button(running ? L10n.text("View Output") : L10n.text("View Result")) { showResult(command.id) }
            }
            Button { navigation.sheet = .service(command.id) } label: {
                Label("Edit", systemImage: "square.and.pencil").labelStyle(.iconOnly)
            }
            .accessibilityLabel("Edit \(command.name)")
            Button { services.runCommand(command) } label: { Label("Run", systemImage: "play.fill") }
                .disabled(running)
                .accessibilityLabel("Run \(command.name)")
        }
        .contextMenu {
            Button("Move Up") { move(command, by: -1) }
            Button("Move Down") { move(command, by: 1) }
        }
        .accessibilityAction(named: Text("Move Up")) { move(command, by: -1) }
        .accessibilityAction(named: Text("Move Down")) { move(command, by: 1) }
    }

    private func serviceRow(_ service: Service) -> some View {
        let state = services.state(service)
        let indicator = state.control
        let action = indicator.action ?? state.label
        let shortcutKey = services.serviceShortcutsEnabled
            ? ServiceShortcutBase.assignments(for: services.entries).first { $0.value == service.id }?.key
            : nil
        let summary = [
            !ServiceSwitchEdition.supports(service) ? L10n.text("Requires the direct-download edition") : nil,
            services.requiresWorkingFolderAuthorization(service) ? L10n.text("Working folder needs authorization") : nil,
            service.showsInMenuBar == false ? L10n.text("Hidden from menu bar") : nil,
            service.startsAtLogin == true ? L10n.text("Start on launch") : nil,
            shortcutKey.flatMap { key in
                services.unavailableShortcutKeys.contains(key) ? nil : "\(services.serviceShortcutBase.title) + \(key.uppercased())"
            }
        ].compactMap { $0 }.joined(separator: " · ")
        return HStack(spacing: 12) {
            if displayedServices.count > 1 {
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(.secondary)
                    .padding(4)
                    .help("Drag to reorder")
                    .contentShape(Rectangle())
                    .gesture(reorderGesture(for: service))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(service.name)
                if !summary.isEmpty {
                    Text(verbatim: summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                navigation.sheet = .service(service.id)
            } label: {
                Label("Edit", systemImage: "square.and.pencil")
                    .labelStyle(.iconOnly)
            }
            .accessibilityLabel("Edit \(service.name)")
            .accessibilityInputLabels([Text("Edit \(service.name)")])
            .accessibilityValue(Text(verbatim: state.label))
            .help("Edit")
            Button {
                services.toggle(service)
            } label: {
                ServicePowerGlyph(state: state)
            }
            .buttonStyle(.plain)
            .help(Text(verbatim: L10n.format("%@ (%@)", action, state.label)))
            .accessibilityValue(Text(verbatim: state.label))
            .accessibilityLabel(Text(verbatim: L10n.format("%@ (%@)", action, L10n.isolate(service.name))))
            .accessibilityInputLabels([Text(verbatim: L10n.format("%@ %@", action, L10n.isolate(service.name)))])
            .disabled(indicator.action == nil || !ServiceSwitchEdition.supports(service))
        }
        .background {
            if draggedService == service.id {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.accentColor.opacity(0.12))
            }
        }
        .accessibilityAction(named: Text("Move Up")) { move(service, by: -1) }
        .accessibilityAction(named: Text("Move Down")) { move(service, by: 1) }
        .contextMenu {
            Button("Move Up") { move(service, by: -1) }
                .disabled(displayedServices.first?.id == service.id)
            Button("Move Down") { move(service, by: 1) }
                .disabled(displayedServices.last?.id == service.id)
        }
    }

    private func reorderGesture(for service: Service) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .updating($draggedService) { _, id, _ in id = service.id }
            .onChanged { drag in
                if dragStartFrames.isEmpty { dragStartFrames = rowFrames }
                guard let start = dragStartFrames[service.id] else { return }
                let center = start.midY + drag.translation.height
                dragDestination = services.entries.filter { !$0.isOnDemand }.filter { entry in
                    guard entry.id != service.id, let frame = dragStartFrames[entry.id] else { return false }
                    return frame.midY < center
                }.count
            }
            .onEnded { _ in
                let persistent = services.entries.filter { !$0.isOnDemand }
                guard let target = dragDestination, persistent.indices.contains(target) else { return }
                move(service, relativeTo: persistent[target])
            }
    }

    private func move(_ service: Service, by direction: Int) {
        let peers = services.entries.filter { $0.isOnDemand == service.isOnDemand }
        guard let index = peers.firstIndex(where: { $0.id == service.id }),
              peers.indices.contains(index + direction) else { return }
        move(service, relativeTo: peers[index + direction])
    }

    private func move(_ service: Service, relativeTo target: Service) {
        guard let source = services.entries.firstIndex(where: { $0.id == service.id }),
              let destination = services.entries.firstIndex(where: { $0.id == target.id }),
              source != destination else { return }
        services.move(from: IndexSet(integer: source), to: destination > source ? destination + 1 : destination)
    }

    private func editor(_ service: Service?, onDemand: Bool = false) -> some View {
        ServiceEditor(service: service ?? Service(runsOnDemand: onDemand ? true : nil),
                      existing: service != nil, services: services,
                      saved: { _ in dismissSheet() }, close: dismissSheet)
            .frame(width: 540, height: 470)
    }

    private func dismissSheet() {
        navigation.sheet = nil
    }
}

#if SERVICESWITCH_SPARKLE
@MainActor
private struct SoftwareUpdateControls: View {
    let controller: SPUStandardUpdaterController
    @State private var canCheck = false
    @State private var installsAutomatically = false

    var body: some View {
        Toggle("Install updates automatically", isOn: Binding(
            get: { installsAutomatically },
            set: { controller.updater.automaticallyDownloadsUpdates = $0 }
        ))
        .toggleStyle(TrailingSwitchStyle())
        .onReceive(controller.updater.publisher(for: \.automaticallyDownloadsUpdates)) {
            installsAutomatically = $0
        }
        Divider()
        HStack {
            Spacer()
            Button("Check for Updates…") { controller.checkForUpdates(nil) }
                .disabled(!canCheck)
        }
        .onReceive(controller.updater.publisher(for: \.canCheckForUpdates)) { canCheck = $0 }
    }
}
#endif

private struct AboutSettings: View {
    let showHelp: () -> Void
    private let companyURL = URL(string: "https://highgravityconsulting.com")!
    private let supportURL = URL(string: "https://www.paypal.com/ncp/payment/5M2SYCTCURXCU")!

    var body: some View {
        VStack(spacing: 10) {
            if let logoURL = Bundle.main.url(forResource: "hgc-logo", withExtension: "png"),
               let logo = NSImage(contentsOf: logoURL) {
                Image(nsImage: logo)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 104, height: 104)
                    .accessibilityHidden(true)
            }
            Text(verbatim: ServiceSwitchEdition.name).font(.title.bold())
            if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                Text("Version \(version)").foregroundStyle(.secondary)
            }
            HStack(spacing: 16) {
                Link("High Gravity Consulting", destination: companyURL)
                Button("ServiceSwitch Help", action: showHelp).buttonStyle(.link)
            }

            #if SERVICESWITCH_SPARKLE
            Link("Sparkle Update Framework", destination: URL(string: "https://sparkle-project.org/")!)
            #endif

            if !ServiceSwitchEdition.isLite {
                Divider().padding(.vertical, 4)
                Link("Support ServiceSwitch with PayPal", destination: supportURL)
                if let qrURL = Bundle.main.url(forResource: "support-qrcode", withExtension: "png"),
                   let qrCode = NSImage(contentsOf: qrURL) {
                    Image(nsImage: qrCode)
                        .resizable()
                        .interpolation(.none)
                        .scaledToFit()
                        .frame(width: 180)
                        .accessibilityLabel("QR code for the PayPal support link")
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(20)
    }
}

private struct ServiceHelpView: View {
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("ServiceSwitch Help").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if ServiceSwitchEdition.isLite {
                        topic("Add a service",
                              "Choose Add Service, select a folder, and save. Use the power button to start or stop serving the folder.")
                    } else {
                        topic("Add a service",
                              "Choose Add Service in the menu or Settings. Pick a template or enter a command. Click the service in the menu to start or stop it.")
                    }
                    topic("Start at login",
                          "Enable Start on launch for the services you want and Open ServiceSwitch at login for the app.")
                    if !ServiceSwitchEdition.isLite {
                        topic("Sign in",
                              "Use the CLI’s sign-in command and, if available, a sign-in check. For Terminal sign-in, press Control-C in Terminal to stop the sign-in command.")
                    }
                    topic("Troubleshoot",
                          "In Settings, choose Edit, then Actions and Open Log. Check the working folder, CLI path, and whether the required port is already in use.")
                    Link("Contact High Gravity Consulting", destination: supportContactURL)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Done", action: close).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
    }

    private func topic(_ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Text(detail)
        }
    }
}

private struct LaunchAtLoginControl: View {
    @State private var status = SMAppService.mainApp.status
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Open ServiceSwitch at login", isOn: Binding(
                get: { status == .enabled || status == .requiresApproval },
                set: update
            ))
            .toggleStyle(TrailingSwitchStyle())
            if status == .requiresApproval {
                Button("Open Login Items Settings") { SMAppService.openSystemSettingsLoginItems() }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .onAppear { status = SMAppService.mainApp.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = SMAppService.mainApp.status
        }
    }

    private func update(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        status = SMAppService.mainApp.status
    }
}

private struct ServiceEditor: View {
    @State var service: Service
    @State private var keychainSecret = ""
    @State private var folderError: String?
    @State private var testTask: Task<Void, Never>?
    @State private var testMessage: String?
    @State private var testPassed = false
    @State private var testedDraft: Service?
    @State private var testPhase: ServiceState = .starting
    @State private var testOutput = ""
    @State private var showsTestOutput = false
    @State private var showsServiceLog = false
    @State private var serviceLog = ""
    @State private var confirmsLiveTest = false
    @State private var confirmsRemoval = false
    @State private var showsSetupAssistant = false
    @State private var templateID: String?
    @State private var templateDrafts: [String?: Service] = [:]
    @State private var templateValues: [String: [String: String]] = [:]
    let existing: Bool
    @ObservedObject var services: Services
    let saved: (Service) -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(L10n.text(service.isOnDemand ? (existing ? "Command Settings" : "Add Command") : (existing ? "Service Settings" : "Add Service"))) {
                    TextField("Name", text: $service.name, prompt: Text("Development tunnel"))
                    if !existing && !service.isOnDemand {
                        Picker("Template", selection: Binding(get: { templateID }, set: selectTemplate)) {
                            if !ServiceSwitchEdition.isLite {
                                Text("Custom Command").tag(nil as String?)
                                Divider()
                            }
                            ForEach(ServiceTemplate.available) { template in
                                Text(template.name).tag(Optional(template.id))
                            }
                        }
                        .pickerStyle(.menu)
                        if #available(macOS 26.0, *) {
                            Button("Add with Apple Intelligence") { showsSetupAssistant = true }
                                .popover(isPresented: $showsSetupAssistant) {
                                    ServiceSetupAssistant { suggestion in
                                        selectTemplate(suggestion.template.id)
                                        templateValues[suggestion.template.id, default: [:]].merge(suggestion.values) { _, proposed in proposed }
                                        showsSetupAssistant = false
                                    }
                                    .environment(\.layoutDirection, L10n.isRightToLeft ? .rightToLeft : .leftToRight)
                                }
                        }
                    }
                }
                .disabled(testTask != nil)
                Section("Configuration") {
                    configuration
                }
                .disabled(testTask != nil)
                Section("Availability") {
                    Picker("Shortcut key", selection: $service.shortcutKey) {
                        Text("Automatic").tag(nil as String?)
                        ForEach(ServiceShortcutBase.keys, id: \.self) { key in
                            Text(verbatim: key.uppercased())
                                .tag(Optional(key))
                                .disabled(key != service.shortcutKey && services.shortcutKeyIsReserved(key, excluding: service.id))
                        }
                    }
                    Toggle("Show in menu bar", isOn: Binding(
                        get: { service.showsInMenuBar != false },
                        set: { service.showsInMenuBar = $0 }
                    ))
                    .toggleStyle(TrailingSwitchStyle())
                    if !service.isOnDemand {
                        Toggle("Start on launch", isOn: Binding(
                            get: { service.startsAtLogin == true },
                            set: { service.startsAtLogin = $0 }
                        ))
                        .toggleStyle(TrailingSwitchStyle())
                    }
                }
                .disabled(testTask != nil)
                if existing && services.state(service).isActive {
                    Text("Command changes apply the next time you start this service.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                if let testMessage {
                    Label(testMessage, systemImage: testPassed ? "checkmark.circle" : "exclamationmark.circle")
                        .foregroundStyle(testPassed ? Color.secondary : Color.red)
                }
                if testTask != nil {
                    Text(verbatim: testPhase == .running ? L10n.text("Checking startup…") : testPhase.label)
                        .foregroundStyle(.secondary)
                    if testPhase == .authenticating {
                        Text("To end the sign-in command, press Control-C in Terminal.")
                            .font(.caption)
                    }
                }
                if !testOutput.isEmpty {
                    Button("View Test Output") { showsTestOutput = true }
                        .popover(isPresented: $showsTestOutput) {
                            ScrollView {
                                Text(verbatim: testOutput)
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(12)
                            }
                            .frame(width: 450, height: 220)
                        }
                }
                if let validationMessage {
                    Text(validationMessage).font(.callout).foregroundStyle(.secondary)
                }
                if let error = services.storageError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                HStack {
                    if existing {
                        Menu("Actions") {
                            if let savedService = services.entries.first(where: { $0.id == service.id }),
                               savedService.showsInMenuBar == false, ServiceSwitchEdition.supports(savedService) {
                                let state = services.state(savedService)
                                Button(L10n.text(state.isActive ? "Stop" : "Start")) { services.toggle(savedService) }
                                    .disabled(state == .stopping)
                            }
                            Button("Open Log", action: showServiceLog)
                                .disabled(!canShowServiceLog)
                            Button("Remove Service", role: .destructive) {
                                confirmsRemoval = true
                            }
                            .disabled(services.state(service).isActive)
                        }
                        .fixedSize()
                        .disabled(testTask != nil)
                        .popover(isPresented: $showsServiceLog) {
                            ScrollView {
                                Text(verbatim: serviceLog)
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(12)
                            }
                            .frame(width: 450, height: 220)
                        }
                    }
                    Spacer()
                    if let testTask {
                        ProgressView().controlSize(.small).accessibilityLabel("Testing…")
                        Button(testPhase == .authenticating ? L10n.text("Stop Waiting") : L10n.text("Stop Test")) {
                            testTask.cancel()
                        }
                    } else {
                        Menu("Test") {
                            Button("Check Configuration") { checkDraft() }
                            Button("Run Live Test…") {
                                if validationMessage != nil { checkDraft() }
                                else { confirmsLiveTest = true }
                            }
                        }
                        .fixedSize()
                    }
                    Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                    Button(existing ? L10n.text("Save") : L10n.text(service.isOnDemand ? "Add Command" : "Add Service")) {
                        let updated = draft
                        if services.saveEditor(updated, secret: keychainSecret, passedLiveTest: testedDraft == updated) { saved(updated) }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(validationMessage != nil || testTask != nil)
                }
            }
            .padding(16)
        }
        .alert("Remove Service", isPresented: $confirmsRemoval) {
            Button("Remove Service", role: .destructive) {
                if services.remove(service) { close() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(verbatim: service.name)
        }
        .confirmationDialog("Run Live Test?", isPresented: $confirmsLiveTest, titleVisibility: .visible) {
            Button("Run Live Test") { startTest() }
        } message: {
            Text("This runs the draft’s real sign-in and service commands with its configured credentials and working folder. Changes made by those commands can persist after the test. For tools such as Docker Compose, use a disposable project.")
        }
        .onChange(of: draft) { _ in clearTestResult() }
        .onChange(of: keychainSecret) { _ in clearTestResult() }
        .onAppear {
            if existing, templateID == nil, let port = Service.staticFileServerPort(service.command) {
                templateID = "static"
                templateValues["static"] = ["local": String(port)]
            } else if existing, templateID == nil, let tunnel = LiteSSHTunnel(command: service.command) {
                templateID = "ssh-local"
                templateValues["ssh-local"] = tunnel.fields
            } else if !existing && ServiceSwitchEdition.isLite && templateID == nil {
                templateID = "static"
            }
        }
        .onDisappear { testTask?.cancel() }
    }

    private var draft: Service {
        var updated = service
        if updated.isOnDemand { updated.startsAtLogin = false }
        updated.name = trimmed(updated.name)
        updated.command = commandToSave
        updated.directory = trimmed(updated.directory)
        updated.authCommand = trimmed(updated.authCommand)
        updated.authCheck = trimmed(updated.authCheck)
        return updated
    }

    private var canShowServiceLog: Bool {
        if case .failed = services.state(service) { return true }
        return Launcher.isOwnedRegularFile(services.log(service))
    }

    private func showServiceLog() {
        var lines: [String] = []
        if case .failed(let reason) = services.state(service) { lines.append(reason) }
        let url = services.log(service)
        if Launcher.isOwnedRegularFile(url), let file = try? FileHandle(forReadingFrom: url) {
            defer { try? file.close() }
            let limit = 32_768
            if let end = try? file.seekToEnd(),
               (try? file.seek(toOffset: end > limit ? end - UInt64(limit) : 0)) != nil,
               let data = try? file.read(upToCount: limit), !data.isEmpty {
                lines.append(String(decoding: data, as: UTF8.self))
            }
        }
        serviceLog = lines.isEmpty ? L10n.text("No log output is available.") : lines.joined(separator: "\n\n")
        showsServiceLog = true
    }

    private func clearTestResult() {
        testedDraft = nil
        testMessage = nil
        testOutput = ""
    }

    private func checkDraft() {
        clearTestResult()
        if let validationMessage {
            testPassed = false
            testMessage = validationMessage
            return
        }
        do {
            try services.checkConfiguration(draft)
            testPassed = true
            testMessage = L10n.text("Configuration checked. No commands were run.")
        } catch {
            testPassed = false
            testMessage = error.localizedDescription
        }
    }

    private func startTest() {
        guard validationMessage == nil else {
            checkDraft()
            return
        }
        let sample = draft
        let secret = keychainSecret
        clearTestResult()
        testPhase = .starting
        testTask = Task { @MainActor in
            defer { testTask = nil }
            do {
                try await services.test(sample, secret: secret, phase: { testPhase = $0 }, output: { output in
                    if !testOutput.isEmpty { testOutput += "\n\n" }
                    testOutput += output
                })
                testedDraft = sample
                testPassed = true
                if sample.isOnDemand {
                    testMessage = L10n.text("Test passed. The command completed successfully.")
                } else if Service.staticFileServerPort(sample.command) == nil {
                    testMessage = L10n.text("Startup check passed. The command stayed running for 3 seconds.")
                } else {
                    testMessage = L10n.text("Startup check passed. The test server stopped. Save the service, then use its power button to start it.")
                }
            } catch {
                if Task.isCancelled { return }
                testPassed = false
                testMessage = L10n.format("Test failed: %@", error.localizedDescription)
            }
        }
    }

    private var validationMessage: String? {
        if trimmed(service.name).isEmpty { return L10n.text("Enter a service name.") }
        if commandToSave.isEmpty {
            if let selectedTemplate {
                return selectedTemplate.validationMessage(values: currentValues) ?? L10n.text("Check the template configuration.")
            }
            return L10n.text("Enter a command.")
        }
        if Service.requiresExplicitServingFolder(commandToSave), trimmed(service.directory).isEmpty {
            return L10n.text("Choose a working folder for the Python file server.")
        }
        if LiteSSHTunnel(command: commandToSave) != nil,
           service.sshIdentityBookmark == nil || service.sshKnownHostsBookmark == nil {
            return L10n.text("Choose an SSH private key and a verified known hosts file.")
        }
        if !ServiceSwitchEdition.supports(draft) { return ServiceSwitchEdition.unavailableMessage }
        if services.requiresWorkingFolderAuthorization(draft) {
            return L10n.text("Authorize the working folder before saving or testing.")
        }
        if !ServiceSwitchEdition.isLite && service.usesKeychainSecret == true {
            if keychainSecret.isEmpty && !hadKeychainSecret { return L10n.text("Enter a credential to save in Keychain.") }
            if keychainSecret.utf8.count > 4096 || keychainSecret.utf8.contains(0) {
                return L10n.text("Use a credential of at most 4,096 bytes with no null characters.")
            }
        }
        return nil
    }

    private var hadKeychainSecret: Bool {
        services.entries.first { $0.id == service.id }?.usesKeychainSecret == true
    }

    private var configuration: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let guidance = selectedTemplate?.guidance {
                Text(guidance).font(.callout).foregroundStyle(.secondary)
            }
            if Services.isSandboxed, Service.staticFileServerPort(commandToSave) == nil,
               selectedTemplate?.id != "static" {
                if ["ssh-local", "ssh-config"].contains(selectedTemplate?.id ?? "") {
                    Text("SSH uses the macOS client. The client needs access to its config, keys, and known hosts inside App Sandbox.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("This service runs an external command. App Sandbox may block the executable, its files, or its helper tools.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Working folder").font(.callout)
                HStack {
                    TextField("Working folder", text: Binding(
                        get: { service.directory },
                        set: { path in
                            if path != service.directory { service.directoryBookmark = nil }
                            service.directory = path
                            folderError = nil
                        }
                    ), prompt: Text(folderPrompt))
                        .labelsHidden()
                        .environment(\.layoutDirection, .leftToRight)
                    Button(services.requiresWorkingFolderAuthorization(draft)
                           ? L10n.text("Authorize Folder…") : L10n.text("Browse…"), action: chooseDirectory)
                        .accessibilityLabel("Browse for working folder")
                }
                if let folderError {
                    Text(verbatim: folderError).font(.caption).foregroundStyle(.red)
                } else if services.requiresWorkingFolderAuthorization(draft) {
                    Text("Select this folder in the picker to grant access.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if service.directoryBookmark != nil {
                    Text("Folder authorized").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let template = selectedTemplate {
                ForEach(template.fields) { parameter in
                    let value = Binding(
                        get: { templateValues[template.id]?[parameter.id] ?? parameter.initial },
                        set: { templateValues[template.id, default: [:]][parameter.id] = $0 }
                    )
                    if parameter.choices.isEmpty {
                        field(parameter.label, parameter.placeholder, text: value)
                    } else {
                        Picker(parameter.label, selection: value) {
                            ForEach(parameter.choices, id: \.self) { Text($0).tag($0) }
                        }
                    }
                }
                if ServiceSwitchEdition.isLite && template.id == "ssh-local" {
                    HStack {
                        Button("Choose SSH Key…") { chooseSSHFile(\.sshIdentityBookmark) }
                        if service.sshIdentityBookmark != nil { Image(systemName: "checkmark.circle").accessibilityLabel("SSH key selected") }
                    }
                    HStack {
                        Button("Choose Known Hosts…") { chooseSSHFile(\.sshKnownHostsBookmark) }
                        if service.sshKnownHostsBookmark != nil { Image(systemName: "checkmark.circle").accessibilityLabel("Known hosts selected") }
                    }
                    Text("Use a key that works without a passphrase prompt and a known hosts file that already contains the verified host key.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(template.id == "static" || (ServiceSwitchEdition.isLite && template.id == "ssh-local")
                         ? "Local address" : "Command Preview").font(.callout)
                    if let port = Service.staticFileServerPort(commandToSave) {
                        Text(verbatim: "http://127.0.0.1:\(port)/")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    } else if let tunnel = LiteSSHTunnel(command: commandToSave) {
                        Text(verbatim: "127.0.0.1:\(tunnel.local)")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    } else if commandToSave.isEmpty {
                        Text("Fill in the required fields and use ports from 1 to 65535.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(commandToSave)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .environment(\.layoutDirection, .leftToRight)
                    }
                }
                if template.id == "aws", let login = template.awsLogin(values: currentValues) {
                    Button("Use AWS SSO Browser Sign-in") {
                        service.authCommand = login
                        service.signInMode = .browser
                    }
                }
            } else if ServiceSwitchEdition.isLite {
                Text(verbatim: ServiceSwitchEdition.unavailableMessage).foregroundStyle(.secondary)
            } else {
                field(L10n.text("Command"), L10n.text("Enter a command"), text: $service.command)
            }
            Toggle("Start when ServiceSwitch opens", isOn: Binding(
                get: { service.startsAtLogin == true },
                set: { service.startsAtLogin = $0 }
            ))
            .toggleStyle(TrailingSwitchStyle())
            if !ServiceSwitchEdition.isLite {
                Divider()
                Toggle("Use a Keychain credential", isOn: Binding(
                    get: { service.usesKeychainSecret == true },
                    set: { service.usesKeychainSecret = $0 }
                ))
                .toggleStyle(TrailingSwitchStyle())
                if service.usesKeychainSecret == true {
                    SecureField(hadKeychainSecret ? L10n.text("Replace credential (optional)") : L10n.text("Credential"), text: $keychainSecret)
                    Text("Service and Browser sign-in commands can read SERVICESWITCH_SECRET from their environment. For Terminal sign-in, use the tool’s own sign-in prompt.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("Keep passwords and tokens out of command text. Use Keychain or your CLI’s sign-in.")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                field(L10n.text("Sign-in command (optional)"), "my-cli login", text: $service.authCommand)
                if !trimmed(service.authCommand).isEmpty {
                    Picker("Sign in using", selection: Binding(
                        get: { service.signInMode ?? .terminal },
                        set: { service.signInMode = $0 }
                    )) {
                        Text("Terminal").tag(SignInMode.terminal)
                        Text("Browser").tag(SignInMode.browser)
                    }
                    if service.signInMode != .browser {
                        Text("Stopping the service stops waiting for Terminal sign-in. To stop the sign-in command itself, press Control-C in Terminal.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if service.signInMode == .browser {
                        Text("Use the CLI’s login command that opens a browser and waits for sign-in to finish. It can use Safari if Safari is your default browser or the CLI selects it.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    field(L10n.text("Sign-in check (optional)"), "my-cli auth status", text: $service.authCheck)
                }
            }
        }
    }

    private var selectedTemplate: ServiceTemplate? {
        guard !service.isOnDemand else { return nil }
        return ServiceTemplate.library.first { $0.id == templateID }
    }

    private var currentValues: [String: String] {
        guard let template = selectedTemplate else { return [:] }
        return Dictionary(uniqueKeysWithValues: template.fields.map { parameter in
            (parameter.id, trimmed(templateValues[template.id]?[parameter.id] ?? parameter.initial))
        })
    }

    private var commandToSave: String {
        guard let template = selectedTemplate else { return trimmed(service.command) }
        return template.command(values: currentValues) ?? ""
    }

    private var folderPrompt: String {
        guard selectedTemplate?.usesProjectFolder == true else {
            return L10n.text("Home folder")
        }
        return L10n.text("Project folder (defaults to home)")
    }

    private func selectTemplate(_ id: String?) {
        guard id != templateID else { return }
        templateDrafts[templateID] = service
        templateID = id
        var configuration = templateDrafts[id] ?? Service()
        configuration.id = service.id
        configuration.name = service.name
        configuration.usesKeychainSecret = service.usesKeychainSecret
        configuration.showsInMenuBar = service.showsInMenuBar
        configuration.startsAtLogin = service.startsAtLogin
        configuration.shortcutKey = service.shortcutKey
        service = configuration
        folderError = nil
    }

    private func chooseSSHFile(_ field: WritableKeyPath<Service, Data?>) {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                service[keyPath: field] = try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                                              includingResourceValuesForKeys: nil, relativeTo: nil)
                folderError = nil
            } catch {
                folderError = L10n.text("SSH file access couldn't be saved. Choose the file again.")
            }
        }
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.text("Choose Folder")
        panel.directoryURL = URL(fileURLWithPath: service.workingDirectory, isDirectory: true)
        guard let window = NSApp.keyWindow else { return }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let folder = panel.url else { return }
            do {
                try service.authorizeWorkingFolder(folder)
                folderError = nil
            } catch {
                folderError = L10n.text("Folder access couldn't be saved. Choose the folder again.")
            }
        }
    }

    private func field(_ label: String, _ placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.callout)
            TextField(label, text: text, prompt: Text(placeholder))
                .labelsHidden()
                .environment(\.layoutDirection, .leftToRight)
        }
    }

    private func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct ServicePowerGlyph: View {
    let state: ServiceState
    @Environment(\.colorSchemeContrast) private var contrast
    var menuHighContrast = false

    @MainActor
    static func menuImage(state: ServiceState, dark: Bool, rightToLeft: Bool) -> NSImage? {
        let renderer = ImageRenderer(content: ServicePowerGlyph(state: state)
            .padding(7)
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight))
        renderer.scale = 2
        return renderer.nsImage
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        let tint = Color(nsColor: state.control.tint)
        let running = state == .running
        let transitioning = state.isActive && !running
        let highContrast = menuHighContrast || contrast == .increased
        let fill = running ? Color(red: 0.09, green: 0.46, blue: 0.28) : Color.clear

        return Image(systemName: "power")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(running ? Color.white : highContrast ? Color.primary : tint)
            .frame(width: 32, height: 26)
            .background(fill, in: shape)
            .overlay {
                if !running {
                    shape.strokeBorder(highContrast ? Color.primary : state == .off ? Color.secondary.opacity(0.55) : tint,
                                       style: StrokeStyle(lineWidth: highContrast ? 2 : 1, dash: transitioning ? [3, 2] : []))
                }
            }
            .overlay(alignment: .topTrailing) {
                if case .failed = state {
                    Text("!")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 13, height: 13)
                        .background(Color(red: 0.72, green: 0.15, blue: 0.18), in: Circle())
                        .alignmentGuide(.top) { $0[VerticalAlignment.center] }
                        .alignmentGuide(.trailing) { $0[HorizontalAlignment.center] }
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
    }
}
