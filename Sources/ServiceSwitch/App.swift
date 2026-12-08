import AppKit
import Carbon
import Combine

#if SERVICESWITCH_SPARKLE
import Sparkle

@MainActor
enum ServiceSwitchUpdates {
    static let controller: SPUStandardUpdaterController? = {
        guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              URL(string: feed)?.scheme == "https",
              let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: key)?.count == 32 else { return nil }
        return SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }()
}
#endif

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let notifications = ServiceNotifications()
    private(set) lazy var services = Services(reportIncident: notifications.post)
    private let settings = ServiceSettingsWindows()
    private let menu = NSMenu()
    private var statusItem: NSStatusItem?
    private var statusObservation: AnyCancellable?
    private var serviceStateObservation: AnyCancellable?
    private var hotKeyObservation: AnyCancellable?
    private lazy var serviceHotKeys = ServiceHotKeys { [weak self] id in
        guard let self, services.serviceShortcutsEnabled else { return }
        activateService(id)
    }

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
        hotKeyObservation = services.$entries
            .combineLatest(services.$serviceShortcutsEnabled, services.$serviceShortcutBase)
            .sink { [weak self] _, _, _ in
                Task { @MainActor in self?.refreshHotKeys() }
            }
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(keyboardLayoutChanged),
            name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil
        )
        notifications.openCommandResult = { [weak self] id in
            guard let self else { return }
            settings.showResult(id, services: services)
        }
        notifications.install()
        if services.entries.contains(where: { $0.startsAtLogin == true }) {
            notifications.prepare()
        }
        services.startConfiguredServices()
        services.resumeCloudSync()
        #if SERVICESWITCH_SPARKLE
        _ = ServiceSwitchUpdates.controller
        #endif
    }

    private func updateStatusIcon(_ icon: MenuBarIcon, health: MenuBarHealth?) {
        guard let button = statusItem?.button else { return }
        let glyph = (icon == .standard ? NSImage(named: "MenuBarIcon") : nil)
            ?? NSImage(systemSymbolName: icon.systemSymbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        let indicator: (color: NSColor, symbol: String)?
        switch health {
        case nil, .idle: indicator = nil
        case .healthy: indicator = (NSColor(srgbRed: 0.39, green: 0.88, blue: 0.59, alpha: 1), "checkmark")
        case .attention: indicator = (NSColor(srgbRed: 1, green: 0.82, blue: 0.37, alpha: 1), "exclamationmark")
        case .failed: indicator = (NSColor(srgbRed: 1, green: 0.46, blue: 0.44, alpha: 1), "xmark")
        }
        if let glyph, let indicator {
            let badge = NSImage(systemSymbolName: indicator.symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 8, weight: .bold)
                    .applying(.init(paletteColors: [.black])))
            button.image = NSImage(size: NSSize(width: 30, height: 20), flipped: false) { bounds in
                indicator.color.setFill()
                NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
                let scale = min(17 / glyph.size.width, 17 / glyph.size.height)
                let size = NSSize(width: glyph.size.width * scale, height: glyph.size.height * scale)
                glyph.draw(in: NSRect(x: 10 - size.width / 2, y: bounds.midY - size.height / 2,
                                      width: size.width, height: size.height))
                if let badge {
                    badge.draw(at: NSPoint(x: 23 - badge.size.width / 2, y: bounds.midY - badge.size.height / 2),
                               from: .zero, operation: .sourceOver, fraction: 1)
                }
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
        hotKeyObservation?.cancel()
        serviceHotKeys.stop()
        DistributedNotificationCenter.default().removeObserver(self)
        services.terminate()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let visibleServices = services.entries.filter { $0.showsInMenuBar != false && ServiceSwitchEdition.supports($0) }
        let persistent = visibleServices.filter { !$0.isOnDemand }
        let commands = visibleServices.filter(\.isOnDemand)
        if visibleServices.isEmpty {
            let empty = NSMenuItem(title: L10n.text("No Services"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            if !persistent.isEmpty && !commands.isEmpty { addMenuHeading("Persistent Services") }
            for service in persistent {
                let toggle = makeItem(service.name, action: #selector(toggleService(_:)))
                toggle.representedObject = service.id
                toggle.view = MenuServiceRow(name: service.name, direction: menu.userInterfaceLayoutDirection) { [weak self, weak toggle] in
                    guard let self, let toggle else { return }
                    self.menu.cancelTracking()
                    self.toggleService(toggle)
                }
                updateServiceRow(toggle, name: service.name, state: services.state(service))
                menu.addItem(toggle)
            }
        }

        if !commands.isEmpty {
            if !persistent.isEmpty { menu.addItem(.separator()) }
            addMenuHeading("Run-on-demand Commands")
            for command in commands {
                let running = services.commandIsRunning(command)
                let title = L10n.format(running ? "%@ — Running… (View Output)" : "Run %@", L10n.isolate(command.name))
                let item = makeItem(title, action: #selector(toggleService(_:)))
                item.representedObject = command.id
                item.image = NSImage(systemSymbolName: running ? "text.alignleft" : "play.fill", accessibilityDescription: nil)
                menu.addItem(item)
            }
            if let latest = services.lastVisibleCommand {
                let item = makeItem(L10n.text("Last Result…"), action: #selector(openCommandResult(_:)))
                item.representedObject = latest.id
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())
        let actions = [
            (L10n.text("Add Service…"), "plus", "n", #selector(addService)),
            (L10n.text("Settings…"), "gearshape", ",", #selector(openSettings)),
            (ServiceSwitchEdition.isLite ? L10n.text("Quit ServiceSwitch Lite") : L10n.text("Quit ServiceSwitch"), "power", "q", #selector(quit))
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

    private func addMenuHeading(_ title: String) {
        let item = NSMenuItem(title: L10n.text(title), action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
    }

    @objc private func openCommandResult(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { settings.showResult(id, services: services) }
    }

    private func refreshServiceRows(_ states: [UUID: ServiceState]) {
        for item in menu.items where item.view != nil && item.action == #selector(toggleService(_:)) {
            guard let id = item.representedObject as? UUID,
                  let service = services.entries.first(where: { $0.id == id }) else { continue }
            updateServiceRow(item, name: service.name, state: states[id] ?? .off)
        }
    }

    private func updateServiceRow(_ item: NSMenuItem, name: String, state: ServiceState) {
        let control = state.control
        let displayName = L10n.isolate(name)
        item.title = displayName
        item.isEnabled = control.action != nil
        item.toolTip = control.action.map { L10n.format("%@ (%@)", $0, state.label) } ?? state.label
        let accessibilityStatus = L10n.format("%@ (%@)", displayName, state.label)
        item.setAccessibilityLabel(control.action.map { "\(accessibilityStatus) · \($0)" } ?? accessibilityStatus)

        (item.view as? MenuServiceRow)?.update(state: state, label: item.accessibilityLabel() ?? displayName,
                                               tooltip: item.toolTip ?? state.label)
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        for row in menu.items.compactMap({ $0.view as? MenuServiceRow }) {
            row.isHighlighted = item?.view === row
        }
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
        guard let id = sender.representedObject as? UUID else { return }
        activateService(id)
    }

    @objc private func keyboardLayoutChanged() { refreshHotKeys(force: true) }

    private func refreshHotKeys(force: Bool = false) {
        let assignments = services.serviceShortcutsEnabled
            ? ServiceShortcutBase.assignments(for: services.entries) : [:]
        let unavailable = serviceHotKeys.update(base: services.serviceShortcutBase, assignments: assignments, force: force)
        if unavailable != services.unavailableShortcutKeys { services.unavailableShortcutKeys = unavailable }
    }

    private func activateService(_ id: UUID) {
        guard let service = services.entries.first(where: { $0.id == id }) else { return }
        if service.isOnDemand {
            if services.commandIsRunning(service) { settings.showResult(id, services: services) }
            else { services.runCommand(service) }
            return
        }
        guard services.state(service) != .stopping else { return }
        if !services.state(service).isActive { notifications.prepare() }
        services.toggle(service)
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
private final class MenuServiceRow: NSView {
    private let title: NSTextField
    private let power = NSButton()
    private let direction: NSUserInterfaceLayoutDirection
    private let toggle: () -> Void
    private var state: ServiceState?

    var isHighlighted = false {
        didSet {
            title.textColor = isHighlighted ? .alternateSelectedControlTextColor : .labelColor
            needsDisplay = true
        }
    }

    init(name: String, direction: NSUserInterfaceLayoutDirection, toggle: @escaping () -> Void) {
        self.title = NSTextField(labelWithString: L10n.isolate(name))
        self.direction = direction
        self.toggle = toggle
        title.font = .menuFont(ofSize: 0)
        let width = min(max(title.intrinsicContentSize.width + 78, 190), 420)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 38))
        autoresizingMask = [.width]
        title.lineBreakMode = .byTruncatingTail
        title.alignment = direction == .rightToLeft ? .right : .left
        title.setAccessibilityElement(false)
        power.isBordered = false
        power.imagePosition = .imageOnly
        power.imageScaling = .scaleNone
        power.target = self
        power.action = #selector(activate)
        power.setAccessibilityElement(true)
        power.setAccessibilityRole(.button)
        addSubview(title)
        addSubview(power)
        positionControls()
    }

    required init?(coder: NSCoder) { nil }

    func update(state: ServiceState, label: String, tooltip: String) {
        if self.state != state {
            self.state = state
            renderPowerImage()
        }
        power.isEnabled = state.control.action != nil
        power.toolTip = tooltip
        power.setAccessibilityLabel(label)
        power.setAccessibilityValue(state.label)
        toolTip = tooltip
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        renderPowerImage()
    }

    private func renderPowerImage() {
        guard let state else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        power.image = ServicePowerGlyph.menuImage(
            state: state, dark: dark, rightToLeft: direction == .rightToLeft)
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        positionControls()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard isHighlighted else { return }
        NSColor.selectedContentBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 6, yRadius: 6).fill()
    }

    override func mouseUp(with event: NSEvent) {
        if power.isEnabled && bounds.contains(convert(event.locationInWindow, from: nil)) { toggle() }
    }

    private func positionControls() {
        let rtl = direction == .rightToLeft
        power.frame = NSRect(x: rtl ? 8 : bounds.width - 54, y: -1, width: 46, height: 40)
        let height = title.intrinsicContentSize.height
        title.frame = NSRect(x: rtl ? 62 : 12, y: (bounds.height - height) / 2,
                            width: max(0, bounds.width - 74), height: height)
    }

    @objc private func activate() { toggle() }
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
