// Settings → General (start at login, never sleep, dropbox limits, refresh
// speed, logs) and
// Settings → Shortcuts (a key recorder + on/off for every capture action).
import AppKit
import SwiftUI

struct GeneralSettings: View {
    @StateObject private var model = PrefsModel()
    @State private var autoStart = AutoStart.isOn
    @State private var autoStartError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Card(title: "Startup") {
                Row(label: "Start at login", help: "Starts the companion when you log in, and again if it ever crashes.") {
                    Toggle("", isOn: Binding(get: { autoStart }, set: { on in
                        autoStartError = AutoStart.set(on)
                        autoStart = AutoStart.isOn
                    })).labelsHidden()
                }
                if let error = autoStartError {
                    Text("ERROR: \(error)").font(.system(size: 11)).foregroundColor(.red)
                }
            }
            Card(title: "Never sleep") {
                Row(label: "Keep the Mac awake while LLM-Docker works",
                    help: "Only while a session is busy; the screen may still turn off. A closed MacBook lid still sleeps.") {
                    Toggle("", isOn: model.bind({ Prefs.neverSleep }, {
                        Prefs.neverSleep = $0
                        Awake.shared.update(Sessions.shared.sessions)
                    })).labelsHidden()
                }
                Row(label: "Count as idle after", help: "Esc stops Claude without telling anyone: a busy chat that hasn't changed for this long counts as idle.") {
                    NumberStepper(value: model.bind({ Prefs.idleAfterMinutes }, { Prefs.idleAfterMinutes = $0 }), range: 3...60, unit: " min")
                }
                Text(Awake.shared.holding ? "◆ keeping awake now — busy: \(Awake.shared.reason)" : "◇ nothing busy right now")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Awake.shared.holding ? Look.orange : Look.grey)
            }
            Card(title: "Dropbox") {
                Row(label: "Keep the newest", help: "Older screenshots, recordings and dropped files go to the Trash.") {
                    NumberStepper(value: model.bind({ Prefs.dropboxKeep }, { Prefs.dropboxKeep = $0 }), range: 10...1000, step: 10, unit: "")
                }
                Row(label: "At most", help: "Recordings are big: past this, the oldest go to the Trash too.") {
                    NumberStepper(value: model.bind({ Prefs.dropboxMaxGB }, { Prefs.dropboxMaxGB = $0 }), range: 1...50, unit: " GB")
                }
            }
            Card(title: "Refresh") {
                Row(label: "While the menu is open", help: "Sessions, Docker and Builder API numbers.") {
                    NumberStepper(value: model.bind({ Prefs.refreshOpen }, { Prefs.refreshOpen = $0 }), range: 1...30, unit: " s")
                }
                Row(label: "In the background", help: "Health checks and never sleep.") {
                    NumberStepper(value: model.bind({ Prefs.refreshIdle }, { Prefs.refreshIdle = $0 }), range: 10...300, step: 5, unit: " s")
                }
            }
            Card(title: "Logs") {
                Row(label: "Companion log", help: Bundle.main.object(forInfoDictionaryKey: "LLMDockerLogFile") as? String) {
                    Button("Open logs") {
                        guard let log = Bundle.main.object(forInfoDictionaryKey: "LLMDockerLogFile") as? String else { return }
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: log)])
                    }
                }
            }
        }
    }
}

struct ShortcutSettings: View {
    @State private var bindings: [HotkeyAction: HotkeyBinding] = Self.load()
    @State private var recording: HotkeyAction?
    @State private var monitor: Any?
    @State private var failed = Hotkeys.shared.failed

    var body: some View {
        Card(title: "Capture shortcuts", note: "work from any app") {
            ForEach(HotkeyAction.allCases, id: \.self) { action in
                row(action)
                if action != HotkeyAction.allCases.last { Divider().opacity(0.3) }
            }
        }
        Text("Click a shortcut, then press the new keys (⌘, ⌃ or ⌥ plus a letter, number or F-key). Esc cancels.")
            .font(.system(size: 11)).foregroundColor(Look.grey)
    }

    private func row(_ action: HotkeyAction) -> some View {
        let binding = bindings[action]
        return Row(label: action.title) {
            HStack(spacing: 10) {
                if failed.contains(action) { Badge(text: "taken by another app", color: .red) }
                if binding?.clashesWithMacOS == true { Badge(text: "macOS uses this", color: Look.orange) }
                if let dup = duplicate(of: action) { Badge(text: "same as \(dup.title)", color: Look.orange) }
                Button {
                    recording == action ? stopRecording() : startRecording(action)
                } label: {
                    Text(recording == action ? "press keys…" : (binding?.label ?? "none"))
                        .font(Look.mono)
                        .foregroundColor(recording == action ? Look.orange : (binding == nil ? Look.grey : Look.cyan))
                        .frame(minWidth: 96)
                }
                Toggle("", isOn: Binding(get: { binding?.enabled ?? false }, set: { on in
                    guard var b = bindings[action] else { return }
                    b.enabled = on
                    save(action, b)
                })).labelsHidden().disabled(binding == nil)
            }
        }
    }

    private func duplicate(of action: HotkeyAction) -> HotkeyAction? {
        guard let b = bindings[action] else { return nil }
        return HotkeyAction.allCases.first { other in
            other != action && bindings[other].map { $0.keyCode == b.keyCode && $0.modifiers == b.modifiers } == true
        }
    }

    private func startRecording(_ action: HotkeyAction) {
        stopRecording()
        recording = action
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Esc
                stopRecording()
                return nil
            }
            let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
            guard !mods.intersection([.command, .control, .option]).isEmpty,
                  HotkeyBinding.isKnown(event.keyCode) else {
                NSSound.beep()
                return nil
            }
            save(action, HotkeyBinding(keyCode: UInt32(event.keyCode), modifiers: HotkeyBinding.carbonModifiers(mods), enabled: true))
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        recording = nil
    }

    private func save(_ action: HotkeyAction, _ binding: HotkeyBinding) {
        Prefs.setHotkey(action, binding)
        bindings[action] = binding
        Hotkeys.shared.reload()
        failed = Hotkeys.shared.failed
    }

    private static func load() -> [HotkeyAction: HotkeyBinding] {
        var out: [HotkeyAction: HotkeyBinding] = [:]
        for action in HotkeyAction.allCases { out[action] = Prefs.hotkey(action) }
        return out
    }
}
