// Hotkeys — global shortcuts via Carbon RegisterEventHotKey (needs no
// Accessibility permission). One handler for the whole app; each action has
// its own hotkey id, so a key press only runs its own action. Which keys are
// on lives in Prefs and is changed in Settings → Shortcuts.
import AppKit
import Carbon

enum HotkeyAction: String, CaseIterable, Codable {
    case region, window, full, clipboard, record, recordArea, recordWindow

    var title: String {
        switch self {
        case .region: return "Take screenshot"
        case .window: return "Screenshot a window"
        case .full: return "Screenshot whole screen"
        case .clipboard: return "Save clipboard image"
        case .record: return "Record whole screen"
        case .recordArea: return "Record an area"
        case .recordWindow: return "Record a window"
        }
    }

    /// SF Symbol for the menu.
    var icon: String {
        switch self {
        case .region: return "camera.viewfinder"
        case .window: return "macwindow"
        case .full: return "display"
        case .clipboard: return "doc.on.clipboard"
        case .record: return Recorder.shared.isRecording ? "stop.circle" : "record.circle"
        case .recordArea: return "rectangle.dashed"
        case .recordWindow: return "macwindow.badge.plus"
        }
    }

    var isRecording: Bool { [.record, .recordArea, .recordWindow].contains(self) }

    var id: UInt32 { UInt32(Self.allCases.firstIndex(of: self) ?? 0) + 1 }

    func run() {
        switch self {
        case .region: Capture.shared.take(.region)
        case .window: Capture.shared.take(.window)
        case .full: Capture.shared.take(.full)
        case .clipboard: Clipboard.saveImage()
        case .record: Recorder.shared.toggle(.screen)
        case .recordArea: Recorder.shared.toggle(.area)
        case .recordWindow: Recorder.shared.toggle(.window)
        }
    }
}

/// One shortcut: Carbon key code + Carbon modifier flags.
struct HotkeyBinding: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
    var enabled: Bool

    static let regionDefault = HotkeyBinding(keyCode: UInt32(kVK_ANSI_1), modifiers: UInt32(cmdKey | shiftKey), enabled: true)

    /// "⌘⇧1" for menus and Settings.
    var label: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + Self.keyName(keyCode)
    }

    /// Menu key equivalent (the menu shows it; Carbon does the real work).
    var menuKey: (String, NSEvent.ModifierFlags) {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        return (Self.keyName(keyCode).lowercased(), flags)
    }

    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        return m
    }

    private static let names: [Int: String] = [
        kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4",
        kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E",
        kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J",
        kVK_ANSI_K: "K", kVK_ANSI_L: "L", kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O",
        kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
        kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X", kVK_ANSI_Y: "Y",
        kVK_ANSI_Z: "Z", kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
        kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11",
        kVK_F12: "F12", kVK_Space: "Space",
    ]

    static func keyName(_ code: UInt32) -> String { names[Int(code)] ?? "#\(code)" }
    static func isKnown(_ code: UInt16) -> Bool { names[Int(code)] != nil }

    /// macOS's own screenshot shortcuts — Settings warns before taking them.
    var clashesWithMacOS: Bool {
        modifiers == UInt32(cmdKey | shiftKey) && [kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6].contains(Int(keyCode))
    }
}

final class Hotkeys {
    static let shared = Hotkeys()
    private var refs: [HotkeyAction: EventHotKeyRef] = [:]
    private var handlerRef: EventHandlerRef?
    /// Actions macOS refused to register (taken by another app).
    private(set) var failed: Set<HotkeyAction> = []

    private init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            let got = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                        nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard got == noErr, let action = HotkeyAction.allCases.first(where: { $0.id == hotKeyID.id }) else { return noErr }
            DispatchQueue.main.async { action.run() }
            return noErr
        }, 1, &spec, nil, &handlerRef)
        if status != noErr {
            Log.error("hotkey", "InstallEventHandler failed (\(status))")
        }
    }

    /// Registers every enabled shortcut from Prefs (after Settings saves too).
    func reload() {
        for ref in refs.values { UnregisterEventHotKey(ref) }
        refs = [:]
        failed = []
        for action in HotkeyAction.allCases {
            guard let binding = Prefs.hotkey(action), binding.enabled else { continue }
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: OSType(0x4C4C_4D44), id: action.id) // "LLMD"
            let status = RegisterEventHotKey(binding.keyCode, binding.modifiers, id, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref = ref {
                refs[action] = ref
                Log.info("hotkey", "\(action.rawValue): \(binding.label)")
            } else {
                failed.insert(action)
                Log.error("hotkey", "\(action.rawValue): \(binding.label) refused (\(status)) — another app may own it")
            }
        }
    }
}
