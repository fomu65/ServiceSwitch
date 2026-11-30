import AppKit
import Combine

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let notifications = ServiceNotifications()
    private lazy var services = Services(reportIncident: notifications.post)
    private let settings = ServiceSettingsWindows()
    private let menu = NSMenu()
    private var statusItem: NSStatusItem?
    private var statusObservation: AnyCancellable?

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.mainMenu = makeMainMenu()
        withExtendedLifetime(delegate) { app.run() }
    }

    private static func makeMainMenu() -> NSMenu {
        // AppKit uses the main menu to route editing shortcuts to the focused field,
        // even though an accessory app does not display its main menu.
        let mainMenu = NSMenu()
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: L10n.text("Edit"))
        editMenu.addItem(withTitle: L10n.text("Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L10n.text("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L10n.text("Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: L10n.text("Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)
        return mainMenu
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.userInterfaceLayoutDirection = L10n.isRightToLeft ? .rightToLeft : .leftToRight
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        statusItem = item
        statusObservation = services.$entries
            .combineLatest(services.$states, services.$showsMenuBarStatus, services.$menuBarIcon)
            .map { entries, states, showsStatus, icon in
                (icon, showsStatus ? MenuBarHealth(entries: entries, states: states) : nil)
            }
            .removeDuplicates(by: { $0.0 == $1.0 && $0.1 == $1.1 })
            .sink { [weak self] icon, health in self?.updateStatusIcon(icon, health: health) }
        notifications.install()
        if services.entries.contains(where: { $0.startsAtLogin == true }) {
            notifications.prepare()
        }
        services.startConfiguredServices()
    }

    private func updateStatusIcon(_ icon: MenuBarIcon, health: MenuBarHealth?) {
        guard let button = statusItem?.button else { return }
        let glyph = (icon == .standard ? NSImage(named: "MenuBarIcon") : nil)
            ?? NSImage(systemSymbolName: icon.systemSymbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        let color: NSColor?
        switch health {
        case nil, .idle: color = nil
        case .healthy: color = NSColor(srgbRed: 0.39, green: 0.88, blue: 0.59, alpha: 1)
        case .attention: color = NSColor(srgbRed: 1, green: 0.82, blue: 0.37, alpha: 1)
        case .failed: color = NSColor(srgbRed: 1, green: 0.46, blue: 0.44, alpha: 1)
        }
        if let glyph, let color {
            button.image = NSImage(size: NSSize(width: 24, height: 20), flipped: false) { bounds in
                color.setFill()
                NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
                let scale = min(18 / glyph.size.width, 18 / glyph.size.height)
                let size = NSSize(width: glyph.size.width * scale, height: glyph.size.height * scale)
                glyph.draw(in: NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                                      width: size.width, height: size.height))
                return true
            }
        } else {
            glyph?.isTemplate = true
            button.image = glyph
        }
        let label = health.map { L10n.format("ServiceSwitch: %@", $0.description) } ?? "ServiceSwitch"
        button.toolTip = label
        button.setAccessibilityLabel(label)
    }

    func applicationWillTerminate(_ notification: Notification) {
        services.terminate()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        if services.entries.isEmpty {
            let empty = NSMenuItem(title: L10n.text("No Services"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            let configure = NSMenu()
            configure.userInterfaceLayoutDirection = menu.userInterfaceLayoutDirection
            for service in services.entries {
                let state = services.state(service)
                let title: String
                switch state {
                case .off, .running:
                    title = service.name
                case .authenticating:
                    title = L10n.format("%@ (Sign in in Terminal; select to stop waiting)", L10n.isolate(service.name))
                case .failed:
                    title = L10n.format("%@ (Failed)", L10n.isolate(service.name))
                default:
                    title = L10n.format("%@ (%@)", L10n.isolate(service.name), state.label)
                }

                let toggle = makeItem(title, action: #selector(toggleService(_:)))
                toggle.representedObject = service.id
                toggle.state = state.isActive ? .on : .off
                toggle.isEnabled = state != .stopping
                toggle.toolTip = state.label
                menu.addItem(toggle)

                let edit = makeItem(service.name, action: #selector(editService(_:)))
                edit.representedObject = service.id
                configure.addItem(edit)
            }
            menu.addItem(.separator())
            let settingsItem = NSMenuItem(title: L10n.text("Configure Service"), action: nil, keyEquivalent: "")
            settingsItem.submenu = configure
            menu.addItem(settingsItem)
        }

        menu.addItem(.separator())
        let actions = NSMenu(title: L10n.text("Actions"))
        actions.userInterfaceLayoutDirection = menu.userInterfaceLayoutDirection
        actions.addItem(makeItem(L10n.text("Add Service…"), action: #selector(addService), symbol: "plus", key: "n"))
        actions.addItem(makeItem(L10n.text("Settings…"), action: #selector(openSettings), symbol: "gearshape", key: ","))
        actions.addItem(makeItem(L10n.text("Quit ServiceSwitch"), action: #selector(quit), symbol: "power", key: "q"))

        let actionsItem = NSMenuItem(title: actions.title, action: nil, keyEquivalent: "")
        actionsItem.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        actionsItem.image?.isTemplate = true
        actionsItem.submenu = actions
        menu.addItem(actionsItem)
    }

    private func makeItem(_ title: String, action: Selector, symbol: String? = nil, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        if let symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.image?.isTemplate = true
        }
        return item
    }

    @objc private func toggleService(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let service = services.entries.first(where: { $0.id == id }),
              services.state(service) != .stopping else { return }
        if !services.state(service).isActive { notifications.prepare() }
        services.toggle(service)
    }

    @objc private func editService(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        settings.show(.service(id), services: services)
    }

    @objc private func addService() {
        menu.cancelTracking()
        settings.show(.add, services: services)
    }

    @objc private func openSettings() {
        menu.cancelTracking()
        settings.show(.overview, services: services)
    }

    @objc private func quit() {
        menu.cancelTracking()
        NSApp.terminate(nil)
    }
}
