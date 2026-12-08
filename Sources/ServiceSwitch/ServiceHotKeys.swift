import Carbon
import Foundation

@MainActor
final class ServiceHotKeys {
    private var handler: EventHandlerRef?
    private var registrations: [UInt32: (ref: EventHotKeyRef, service: UUID)] = [:]
    private var pressed: Set<UInt32> = []
    private var nextID: UInt32 = 0
    private var activeBase: ServiceShortcutBase?
    private var activeAssignments: [String: UUID] = [:]
    private var unavailableKeys: [String] = []
    private let activate: (UUID) -> Void
    private static let signature: OSType = 0x53765377 // SvSw

    init(activate: @escaping (UUID) -> Void) {
        self.activate = activate
    }

    func update(base: ServiceShortcutBase, assignments: [String: UUID], force: Bool = false) -> [String] {
        guard force || activeBase != base || activeAssignments != assignments else { return unavailableKeys }
        clear()
        activeBase = base
        activeAssignments = assignments
        guard !assignments.isEmpty else { return [] }

        if handler == nil {
            var events = [UInt32(kEventHotKeyPressed), UInt32(kEventHotKeyReleased)].map {
                EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: $0)
            }
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var key = EventHotKeyID()
                guard GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                        EventParamType(typeEventHotKeyID), nil,
                                        MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr else {
                    return OSStatus(eventNotHandledErr)
                }
                let signature = key.signature
                let id = key.id
                let isPress = GetEventKind(event) == UInt32(kEventHotKeyPressed)
                // Carbon delivers application-target events on the app's main event loop.
                return MainActor.assumeIsolated {
                    guard signature == ServiceHotKeys.signature else { return OSStatus(eventNotHandledErr) }
                    Unmanaged<ServiceHotKeys>.fromOpaque(context).takeUnretainedValue().handle(id, isPress: isPress)
                    return noErr
                }
            }, events.count, &events, Unmanaged.passUnretained(self).toOpaque(), &handler)
            guard status == noErr else {
                unavailableKeys = assignments.keys.sorted()
                return unavailableKeys
            }
        }

        let keyCodes = Self.keyCodes()
        for (key, service) in assignments.sorted(by: { $0.key < $1.key }) {
            nextID &+= 1
            let id = nextID
            var ref: EventHotKeyRef?
            if let code = keyCodes[key],
               RegisterEventHotKey(code, base.carbonModifiers, EventHotKeyID(signature: Self.signature, id: id),
                                   GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref) == noErr,
               let ref {
                registrations[id] = (ref, service)
            } else {
                unavailableKeys.append(key)
            }
        }
        return unavailableKeys
    }

    private func handle(_ id: UInt32, isPress: Bool) {
        if isPress {
            if let registration = registrations[id], pressed.insert(id).inserted { activate(registration.service) }
        } else {
            pressed.remove(id)
        }
    }

    private func clear() {
        for registration in registrations.values { UnregisterEventHotKey(registration.ref) }
        registrations.removeAll()
        pressed.removeAll()
        unavailableKeys.removeAll()
    }

    func stop() {
        clear()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
        activeBase = nil
        activeAssignments.removeAll()
    }

    private static func keyCodes() -> [String: UInt32] {
        let source = TISCopyCurrentKeyboardLayoutInputSource().takeRetainedValue()
        guard let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return [:] }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return [:] }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var codes: [String: UInt32] = [:]
        // Prefer the unshifted letter or digit, then look at shifted legends on layouts like AZERTY.
        for modifiers in [UInt32(0), UInt32(shiftKey >> 8)] {
            for code in UInt16(0)..<50 {
                var state: UInt32 = 0
                var length = 0
                var output = [UniChar](repeating: 0, count: 4)
                guard UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), modifiers, UInt32(LMGetKbdType()),
                                     OptionBits(kUCKeyTranslateNoDeadKeysMask), &state,
                                     output.count, &length, &output) == noErr, length == 1 else { continue }
                let key = String(decoding: output.prefix(length), as: UTF16.self).lowercased()
                if ServiceShortcutBase.keys.contains(key), codes[key] == nil { codes[key] = UInt32(code) }
            }
        }
        return codes
    }
}

private extension ServiceShortcutBase {
    var carbonModifiers: UInt32 {
        switch self {
        case .controlShift: UInt32(controlKey | shiftKey)
        case .commandOptionControl: UInt32(cmdKey | optionKey | controlKey)
        case .commandOptionShift: UInt32(cmdKey | optionKey | shiftKey)
        case .commandControlShift: UInt32(cmdKey | controlKey | shiftKey)
        case .commandOption: UInt32(cmdKey | optionKey)
        case .commandControl: UInt32(cmdKey | controlKey)
        }
    }
}
