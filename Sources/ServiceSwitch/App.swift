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
    private var serviceStateObservation: AnyCancellable?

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
        serviceStateObservation = services.$states.sink { [weak self] states in
            self?.refreshServiceRows(states)
        }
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
            let remove = NSMenu()
            remove.userInterfaceLayoutDirection = menu.userInterfaceLayoutDirection
            remove.autoenablesItems = false
            for service in services.entries {
                let toggle = makeItem(service.name, action: #selector(toggleService(_:)))
                toggle.representedObject = service.id
                updateServiceRow(toggle, name: service.name, state: services.state(service))
                menu.addItem(toggle)

                let edit = makeItem(service.name, action: #selector(editService(_:)))
                edit.representedObject = service.id
                configure.addItem(edit)

                let deletion = makeItem(service.name, action: #selector(removeService(_:)))
                deletion.representedObject = service.id
                deletion.isEnabled = !services.state(service).isActive
                remove.addItem(deletion)
            }
            menu.addItem(.separator())
            let settingsItem = NSMenuItem(title: L10n.text("Configure Service"), action: nil, keyEquivalent: "")
            settingsItem.submenu = configure
            menu.addItem(settingsItem)
            let removeItem = NSMenuItem(title: L10n.text("Remove Service"), action: nil, keyEquivalent: "")
            removeItem.submenu = remove
            menu.addItem(removeItem)
        }

        menu.addItem(.separator())
        let actions = [
            (L10n.text("Add Service…"), "plus", "n", #selector(addService)),
            (L10n.text("Settings…"), "gearshape", ",", #selector(openSettings)),
            (L10n.text("Quit ServiceSwitch"), "power", "q", #selector(quit))
        ]
        let buttons = actions.map { title, symbol, key, action in
            let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage(),
                                  target: self, action: action)
            button.bezelStyle = .rounded
            button.imagePosition = .imageOnly
            button.toolTip = title
            button.setAccessibilityElement(true)
            button.setAccessibilityRole(.button)
            button.setAccessibilityLabel(title)
            button.setAccessibilityHelp("⌘" + key.uppercased())

            let shortcut = makeItem(title, action: action, key: key)
            shortcut.isHidden = true
            shortcut.allowsKeyEquivalentWhenHidden = true
            menu.addItem(shortcut)
            return button
        }

        let footer = MenuActionRow(buttons: buttons, direction: menu.userInterfaceLayoutDirection)
        let item = makeItem(L10n.text("Actions"), action: #selector(activateMenuAction(_:)))
        item.view = footer
        menu.addItem(item)
    }

    private func refreshServiceRows(_ states: [UUID: ServiceState]) {
        for item in menu.items.flatMap({ [$0] + ($0.submenu?.items ?? []) }) {
            guard let id = item.representedObject as? UUID,
                  let service = services.entries.first(where: { $0.id == id }) else { continue }
            let state = states[id] ?? .off
            switch item.action {
            case #selector(toggleService(_:)): updateServiceRow(item, name: service.name, state: state)
            case #selector(removeService(_:)): item.isEnabled = !state.isActive
            default: break
            }
        }
    }

    private func updateServiceRow(_ item: NSMenuItem, name: String, state: ServiceState) {
        let color: NSColor
        let status: String
        let action: String?
        switch state {
        case .off:
            (color, status, action) = (.systemGray, state.label, L10n.text("Start"))
        case .running:
            (color, status, action) = (.systemGreen, state.label, L10n.text("Stop"))
        case .failed:
            (color, status, action) = (.systemRed, L10n.text("Failed"), L10n.text("Retry"))
        case .stopping:
            (color, status, action) = (.systemOrange, state.label, nil)
        case .starting, .checking, .authenticating, .browserSignIn:
            (color, status, action) = (.systemOrange, state.label, L10n.text("Cancel"))
        }

        let title = L10n.format("%@ (%@)", L10n.isolate(name), status)
        item.title = action.map { "\(title) · \($0)" } ?? title
        item.isEnabled = action != nil
        item.toolTip = state.label
        item.image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { bounds in
            color.setFill()
            NSBezierPath(ovalIn: bounds.insetBy(dx: 2, dy: 2)).fill()
            return true
        }
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        for row in menu.items.compactMap({ $0.view as? MenuActionRow }) {
            row.setHighlighted(item?.view === row)
        }
    }

    @objc private func activateMenuAction(_ sender: NSMenuItem) {
        (sender.view as? MenuActionRow)?.activateSelection()
    }

    private func makeItem(_ title: String, action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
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

    @objc private func removeService(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let service = services.entries.first(where: { $0.id == id }),
              !services.state(service).isActive else { return }
        settings.confirmRemoval(of: service, services: services)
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

@MainActor
private final class MenuActionRow: NSView {
    private let buttons: [NSButton]
    private let direction: NSUserInterfaceLayoutDirection
    private var selection: Int?

    init(buttons: [NSButton], direction: NSUserInterfaceLayoutDirection) {
        self.buttons = buttons
        self.direction = direction
        super.init(frame: NSRect(x: 0, y: 0, width: 150, height: 44))
        autoresizingMask = [.width]
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.text("Actions"))
        setAccessibilityChildren(buttons)
        for button in buttons { addSubview(button) }
        positionButtons()
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        positionButtons()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        positionButtons()
        if window == nil { setHighlighted(false) }
    }

    private func positionButtons() {
        let spacing: CGFloat = 6
        let width: CGFloat = 40
        let height: CGFloat = 32
        let start = (bounds.width - CGFloat(buttons.count) * width - CGFloat(buttons.count - 1) * spacing) / 2
        let visualOrder = direction == .rightToLeft ? Array(buttons.reversed()) : buttons
        for (index, button) in visualOrder.enumerated() {
            button.frame = NSRect(x: start + CGFloat(index) * (width + spacing), y: (bounds.height - height) / 2,
                                  width: width, height: height)
        }
    }

    func setHighlighted(_ highlighted: Bool) {
        if highlighted {
            select(selection ?? 0)
            window?.makeFirstResponder(self)
        } else {
            select(nil)
        }
    }

    private func select(_ index: Int?) {
        selection = index
        for (offset, button) in buttons.enumerated() {
            button.contentTintColor = offset == index ? .controlAccentColor : .labelColor
            button.layer?.borderWidth = offset == index ? 2 : 0
        }
        if let index {
            let button = buttons[index]
            button.wantsLayer = true
            button.layer?.cornerRadius = 7
            button.layer?.borderColor = NSColor.controlAccentColor.cgColor
            button.layer?.borderWidth = 2
        }
    }

    func activateSelection() {
        buttons[selection ?? 0].performClick(nil)
    }

    override func keyDown(with event: NSEvent) {
        guard let selection, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        switch event.specialKey {
        case .leftArrow, .rightArrow:
            let movesForward = (event.specialKey == .rightArrow) == (direction == .leftToRight)
            let next = selection + (movesForward ? 1 : -1)
            if buttons.indices.contains(next) { select(next) }
        case .carriageReturn, .enter:
            activateSelection()
        default:
            if event.characters == " " { activateSelection() }
            else { super.keyDown(with: event) }
        }
    }
}
