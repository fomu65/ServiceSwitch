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
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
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
        let label = health.map { "ServiceSwitch: \($0.description)" } ?? "ServiceSwitch"
        button.toolTip = label
        button.setAccessibilityLabel(label)
    }

    func applicationWillTerminate(_ notification: Notification) {
        services.terminate()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        if services.entries.isEmpty {
            let empty = NSMenuItem(title: "No Services", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            let configure = NSMenu()
            for service in services.entries {
                let state = services.state(service)
                let title: String
                switch state {
                case .off, .running:
                    title = service.name
                case .failed:
                    title = "\(service.name) (Failed)"
                default:
                    title = "\(service.name) (\(state.label))"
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
            let settingsItem = NSMenuItem(title: "Configure Service", action: nil, keyEquivalent: "")
            settingsItem.submenu = configure
            menu.addItem(settingsItem)
        }

        menu.addItem(.separator())
        menu.addItem(makeActionRow())
    }

    private func makeActionRow() -> NSMenuItem {
        let item = NSMenuItem()
        let row = NSView(frame: NSRect(x: 0, y: 0, width: 150, height: 36))
        let buttons = NSStackView(views: [
            actionButton("plus", label: "Add Service…", action: #selector(addService)),
            actionButton("gearshape", label: "Settings…", action: #selector(openSettings)),
            actionButton("power", label: "Quit ServiceSwitch", action: #selector(quit))
        ])
        buttons.orientation = .horizontal
        buttons.distribution = .fillEqually
        buttons.spacing = 8
        buttons.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(buttons)
        NSLayoutConstraint.activate([
            buttons.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 12),
            buttons.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -12),
            buttons.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            buttons.heightAnchor.constraint(equalToConstant: 26)
        ])
        item.view = row
        return item
    }

    private func actionButton(_ symbol: String, label: String, action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            ?? NSImage(size: NSSize(width: 16, height: 16))
        let button = NSButton(image: image, target: self, action: action)
        button.bezelStyle = .texturedRounded
        button.toolTip = label
        button.setAccessibilityLabel(label)
        return button
    }

    private func makeItem(_ title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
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
