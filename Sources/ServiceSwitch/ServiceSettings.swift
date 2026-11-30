import ServiceManagement
import SwiftUI

enum SettingsPage: Hashable, Identifiable {
    case overview, about, add, service(UUID)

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

    func show(_ page: SettingsPage, services: Services) {
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 430),
                                  styleMask: [.titled, .closable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = "ServiceSwitch Settings"
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: SettingsView(
                navigation: navigation, services: services
            ))
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        if page != .overview { navigation.sheet = page }
    }
}

private struct SettingsView: View {
    @ObservedObject var navigation: SettingsNavigation
    @ObservedObject var services: Services

    var body: some View {
        Form {
            Section {
                if services.entries.isEmpty {
                    Text("No services yet").foregroundStyle(.secondary)
                }
                ForEach(services.entries) { service in
                    serviceRow(service)
                }
            } header: {
                HStack {
                    Text("Services")
                    Spacer()
                    Button {
                        navigation.sheet = .add
                    } label: {
                        Label("Add Service", systemImage: "plus")
                    }
                }
            }

            Section("Menu Bar") {
                Toggle("Show service status in menu bar icon", isOn: $services.showsMenuBarStatus)
                    .toggleStyle(.switch)
            }

            Section("Login") {
                LaunchAtLoginControl()
            }

            Button("About ServiceSwitch") { navigation.sheet = .about }
                .buttonStyle(.link)

            if let error = services.storageError {
                Text(error).foregroundStyle(.red)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 550, minHeight: 340)
        .sheet(item: $navigation.sheet) { page in
            switch page {
            case .about:
                VStack(spacing: 0) {
                    AboutSettings()
                    Button("Done", action: dismissSheet)
                        .keyboardShortcut(.defaultAction)
                        .padding(.bottom)
                }
                .frame(width: 380, height: 485)
            case .add:
                editor(nil)
            case .service(let id):
                if let service = services.entries.first(where: { $0.id == id }) {
                    editor(service)
                }
            case .overview:
                EmptyView()
            }
        }
    }

    private func serviceRow(_ service: Service) -> some View {
        HStack(spacing: 12) {
            if services.entries.count > 1 {
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(.secondary)
                    .padding(4)
                    .help("Drag to reorder")
                    .draggable(service.id.uuidString)
                    .accessibilityHidden(true)
            }
            Group {
                if let symbol = service.menuIcon?.symbol {
                    Label(service.name, systemImage: symbol)
                } else {
                    Text(service.name)
                }
            }
                .frame(maxWidth: .infinity, alignment: .leading)
            Toggle("Start on launch", isOn: Binding(
                get: { services.entries.first { $0.id == service.id }?.startsAtLogin == true },
                set: { services.setStartsAtLogin($0, for: service.id) }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .help("Start \(service.name) when ServiceSwitch opens")
            Button("Edit") { navigation.sheet = .service(service.id) }
                .accessibilityLabel("Edit \(service.name)")
        }
        .dropDestination(for: String.self) { items, _ in
            guard let item = items.first, let id = UUID(uuidString: item),
                  let source = services.entries.firstIndex(where: { $0.id == id }),
                  let target = services.entries.firstIndex(where: { $0.id == service.id }),
                  source != target else { return false }
            services.move(from: IndexSet(integer: source), to: source < target ? target + 1 : target)
            return true
        }
        .contextMenu {
            Button("Move Up") { move(service, by: -1) }
                .disabled(services.entries.first?.id == service.id)
            Button("Move Down") { move(service, by: 1) }
                .disabled(services.entries.last?.id == service.id)
        }
    }

    private func move(_ service: Service, by direction: Int) {
        guard let index = services.entries.firstIndex(where: { $0.id == service.id }),
              services.entries.indices.contains(index + direction) else { return }
        services.move(from: IndexSet(integer: index), to: direction < 0 ? index - 1 : index + 2)
    }

    private func editor(_ service: Service?) -> some View {
        ServiceEditor(service: service ?? Service(), existing: service != nil, services: services,
                      saved: { _ in dismissSheet() }, close: dismissSheet)
            .frame(width: 540, height: 470)
    }

    private func dismissSheet() {
        navigation.sheet = nil
    }
}

private struct AboutSettings: View {
    private let companyURL = URL(string: "https://highgravityconsulting.com")!
    private let supportURL = URL(string: "https://www.paypal.com/ncp/payment/5M2SYCTCURXCU")!

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                if let logoURL = Bundle.main.url(forResource: "hgc-logo", withExtension: "png"),
                   let logo = NSImage(contentsOf: logoURL) {
                    Image(nsImage: logo)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 104, height: 104)
                        .accessibilityHidden(true)
                }
                Text("ServiceSwitch").font(.title.bold())
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    Text("Version \(version)").foregroundStyle(.secondary)
                }
                Link("High Gravity Consulting", destination: companyURL)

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
            .frame(maxWidth: .infinity)
            .padding(20)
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
            .toggleStyle(.switch)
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
    @State private var templateID: String?
    @State private var templateDrafts: [String?: Service] = [:]
    @State private var templateValues: [String: [String: String]] = [:]
    let existing: Bool
    @ObservedObject var services: Services
    let saved: (Service) -> Void
    let close: () -> Void

    var body: some View {
        Form {
            Section(existing ? "Service Settings" : "Add Service") {
                TextField("Name", text: $service.name, prompt: Text("Development tunnel"))
                Picker("Menu bar icon", selection: Binding(
                    get: { service.menuIcon ?? ServiceIcon.none },
                    set: { service.menuIcon = $0 == .none ? nil : $0 }
                )) {
                    ForEach(ServiceIcon.allCases, id: \.self) { icon in
                        if let symbol = icon.symbol {
                            Label(icon.label, systemImage: symbol).tag(icon)
                        } else {
                            Text(icon.label).tag(icon)
                        }
                    }
                }
                if !existing {
                    Picker("Template", selection: Binding(get: { templateID }, set: selectTemplate)) {
                        Text("Custom Command").tag(nil as String?)
                        Divider()
                        ForEach(ServiceTemplate.library) { template in
                            Text(template.name).tag(Optional(template.id))
                        }
                    }
                    .pickerStyle(.menu)
                }
            }
            Section("Configuration") {
                configuration
            }
            if existing && services.state(service).isActive {
                Text("Command changes apply the next time you start this service.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error = services.storageError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack {
                if existing {
                    Menu("Actions") {
                        Button("Open Log") { NSWorkspace.shared.open(services.log(service)) }
                            .disabled(!FileManager.default.fileExists(atPath: services.log(service).path))
                        Button("Remove Service", role: .destructive) {
                            if services.remove(service) { close() }
                        }
                        .disabled(services.state(service).isActive)
                    }
                    .fixedSize()
                }
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button(existing ? "Save" : "Add Service") {
                    var updated = service
                    updated.name = trimmed(updated.name)
                    updated.command = commandToSave
                    updated.directory = trimmed(updated.directory)
                    updated.authCommand = trimmed(updated.authCommand)
                    updated.authCheck = trimmed(updated.authCheck)
                    if services.save(updated) { saved(updated) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmed(service.name).isEmpty || commandToSave.isEmpty)
            }
        }
        .formStyle(.grouped)
    }

    private var configuration: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let guidance = selectedTemplate?.guidance {
                Text(guidance).font(.callout).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Working folder").font(.callout)
                HStack {
                    TextField("Working folder", text: $service.directory, prompt: Text(folderPrompt))
                        .labelsHidden()
                    Button("Browse…", action: chooseDirectory)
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
                VStack(alignment: .leading, spacing: 4) {
                    Text("Command Preview").font(.callout)
                    Text(commandToSave.isEmpty ? "Fill in the required fields and use ports from 1 to 65535." : commandToSave)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if template.id == "aws", let login = template.awsLogin(values: currentValues) {
                    Button("Use AWS SSO Browser Sign-in") {
                        service.authCommand = login
                        service.signInMode = .browser
                    }
                }
            } else {
                field("Command", "Enter a command", text: $service.command)
            }
            Toggle("Start when ServiceSwitch opens", isOn: Binding(
                get: { service.startsAtLogin == true },
                set: { service.startsAtLogin = $0 }
            ))
            .toggleStyle(.switch)
            Divider()
            field("Sign-in command (optional)", "my-cli login", text: $service.authCommand)
            if !trimmed(service.authCommand).isEmpty {
                Picker("Sign in using", selection: Binding(
                    get: { service.signInMode ?? .terminal },
                    set: { service.signInMode = $0 }
                )) {
                    Text("Terminal").tag(SignInMode.terminal)
                    Text("Browser").tag(SignInMode.browser)
                }
                if service.signInMode == .browser {
                    Text("Use the CLI’s login command that opens a browser and waits for sign-in to finish. It can use Safari if Safari is your default browser or the CLI selects it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                field("Sign-in check (optional)", "my-cli auth status", text: $service.authCheck)
            }
        }
    }

    private var selectedTemplate: ServiceTemplate? {
        ServiceTemplate.library.first { $0.id == templateID }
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
            return "Home folder"
        }
        return "Project folder (defaults to home)"
    }

    private func selectTemplate(_ id: String?) {
        guard id != templateID else { return }
        templateDrafts[templateID] = service
        templateID = id
        var configuration = templateDrafts[id] ?? Service()
        configuration.id = service.id
        configuration.name = service.name
        configuration.menuIcon = service.menuIcon
        service = configuration
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose Folder"
        panel.directoryURL = URL(fileURLWithPath: service.workingDirectory, isDirectory: true)
        guard let window = NSApp.keyWindow else { return }
        panel.beginSheetModal(for: window) { response in
            if response == .OK, let folder = panel.url {
                service.directory = folder.path
            }
        }
    }

    private func field(_ label: String, _ placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.callout)
            TextField(label, text: text, prompt: Text(placeholder)).labelsHidden()
        }
    }

    private func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
