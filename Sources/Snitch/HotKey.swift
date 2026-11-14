import AppKit
import Carbon.HIToolbox

/// A keyboard shortcut: a virtual key code plus Carbon modifier flags.
struct KeyCombo: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32

    static let defaultCapture = KeyCombo(keyCode: 23, modifiers: UInt32(cmdKey | shiftKey)) // ⇧⌘5
    static let defaultTimed = KeyCombo(keyCode: 22, modifiers: UInt32(cmdKey | shiftKey))   // ⇧⌘6

    static func carbonFlags(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var out = 0
        if flags.contains(.command) { out |= cmdKey }
        if flags.contains(.shift) { out |= shiftKey }
        if flags.contains(.option) { out |= optionKey }
        if flags.contains(.control) { out |= controlKey }
        return UInt32(out)
    }

    var cocoaFlags: NSEvent.ModifierFlags {
        var out: NSEvent.ModifierFlags = []
        if modifiers & UInt32(cmdKey) != 0 { out.insert(.command) }
        if modifiers & UInt32(shiftKey) != 0 { out.insert(.shift) }
        if modifiers & UInt32(optionKey) != 0 { out.insert(.option) }
        if modifiers & UInt32(controlKey) != 0 { out.insert(.control) }
        return out
    }

    var keyName: String { Self.keyNames[keyCode] ?? "Key \(keyCode)" }

    var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + keyName
    }

    static let functionKeys: Set<UInt32> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113]

    static let keyNames: [UInt32: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B",
        12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4",
        22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O",
        32: "U", 33: "[", 34: "I", 35: "P", 36: "↩", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";",
        42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥", 49: "Space", 50: "`",
        51: "⌫", 53: "⎋", 122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7",
        100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15",
        123: "←", 124: "→", 125: "↓", 126: "↑",
    ]
}

/// System-wide shortcuts through Carbon hot keys. These need no privacy
/// permission and cost nothing while idle.
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    private var handlers: [UInt32: () -> Void] = [:]
    private var combos: [UInt32: KeyCombo] = [:]
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var installed = false

    /// While true (e.g. when recording a new shortcut) nothing fires.
    var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            if isPaused { refs.keys.forEach(release) } else { combos.forEach { activate(id: $0.key, combo: $0.value) } }
        }
    }

    func register(id: UInt32, combo: KeyCombo?, handler: @escaping () -> Void) {
        installIfNeeded()
        release(id)
        combos[id] = combo
        handlers[id] = handler
        if let combo, !isPaused { activate(id: id, combo: combo) }
    }

    fileprivate func fire(_ id: UInt32) {
        guard !isPaused else { return }
        handlers[id]?()
    }

    private func activate(id: UInt32, combo: KeyCombo) {
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x534E_4954), id: id) // 'SNIT'
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref {
            refs[id] = ref
        } else {
            NSLog("Snitch: could not register shortcut %@ (status %d)", combo.display, status)
        }
    }

    private func release(_ id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
    }

    private func installIfNeeded() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            HotKeyCenter.shared.fire(hotKeyID.id)
            return noErr
        }, 1, &spec, nil, nil)
    }
}
