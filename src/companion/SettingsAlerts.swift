// Settings → Alerts: sounds, how long cards stay, reminders, which kinds of
// alert show at all, the warning thresholds, and muted projects.
import AppKit
import SwiftUI

struct AlertSettings: View {
    @StateObject private var model = PrefsModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Card(title: "Sounds") {
                soundRow("When it finished", { Prefs.soundCalm }, { Prefs.soundCalm = $0 })
                soundRow("When it needs you", { Prefs.soundUrgent }, { Prefs.soundUrgent = $0 })
            }
            Card(title: "Cards") {
                Row(label: "A calm card stays up", help: "\"Finished\" and other cards that don't need you.") {
                    NumberStepper(value: model.bind({ Prefs.autoHide }, { Prefs.autoHide = $0 }), range: 3...60, unit: " s")
                }
                Row(label: "Remind me after", help: "An unseen \"needs you\" plays its sound again (0 = never).") {
                    NumberStepper(value: model.bind({ Prefs.renudgeMinutes }, { Prefs.renudgeMinutes = $0 }), range: 0...30, unit: " min")
                }
                Row(label: "Snooze for") {
                    NumberStepper(value: model.bind({ Prefs.snoozeMinutes }, { Prefs.snoozeMinutes = $0 }), range: 1...120, step: 5, unit: " min")
                }
                Row(label: "Countdown line", help: "The thin line that shows when a card hides.") {
                    Toggle("", isOn: model.bind({ Prefs.showCountdown }, { Prefs.showCountdown = $0 })).labelsHidden()
                }
                Row(label: "Skip when I'm on that tab", help: "No card for a session whose iTerm tab is already in front.") {
                    Toggle("", isOn: model.bind({ Prefs.skipFrontTab }, { Prefs.skipFrontTab = $0 })).labelsHidden()
                }
            }
            Card(title: "Which alerts show") {
                ForEach(AlertItem.switchableKinds, id: \.0) { kind, label in
                    Row(label: label) {
                        HStack(spacing: 8) {
                            if AlertItem.urgentKinds.contains(kind) { Badge(text: "urgent", color: Look.orange) }
                            Toggle("", isOn: model.bind({ !Prefs.disabledKinds.contains(kind) }, { on in
                                var off = Prefs.disabledKinds
                                if on { off.remove(kind) } else { off.insert(kind) }
                                Prefs.disabledKinds = off
                            })).labelsHidden()
                        }
                    }
                }
            }
            Card(title: "Warn me when") {
                Row(label: "A session uses this much of its memory cap") {
                    NumberStepper(value: model.bind({ Prefs.memThreshold }, { Prefs.memThreshold = $0 }), range: 1...100, step: 5, unit: " %")
                }
                Row(label: "Docker as a whole uses this much memory", help: "All containers, against what Docker Desktop has.") {
                    NumberStepper(value: model.bind({ Prefs.dockerMemThreshold }, { Prefs.dockerMemThreshold = $0 }), range: 1...100, step: 5, unit: " %")
                }
                Row(label: "Docker's disk is this full") {
                    NumberStepper(value: model.bind({ Prefs.diskThreshold }, { Prefs.diskThreshold = $0 }), range: 1...100, step: 5, unit: " %")
                }
                Row(label: "The current-session usage limit passes", help: "The menu bar icon blinks red.") {
                    NumberStepper(value: model.bind({ Prefs.usageThreshold }, { Prefs.usageThreshold = $0 }), range: 1...100, step: 5, unit: " %")
                }
            }
            Card(title: "Muted") {
                if let until = Prefs.muteUntil {
                    Row(label: "All alerts muted until \(MenuController.cet("HH:mm", until.timeIntervalSince1970))") {
                        Button("Unmute") { model.change { Prefs.muteUntil = nil } }
                    }
                }
                ForEach(Prefs.mutedProjects.keys.sorted(), id: \.self) { project in
                    Row(label: project) {
                        Button("Unmute") { model.change { Prefs.muteProject(project, until: nil) } }
                    }
                }
                if Prefs.muteUntil == nil && Prefs.mutedProjects.isEmpty {
                    Text("Nothing muted.").font(.system(size: 11)).foregroundColor(Look.grey)
                }
            }
            Button("Send a test alert") {
                AlertStore.shared.show(AlertItem(kind: "finished", project: "llm-docker", tool: "test", title: "Test alert",
                                                 message: "This is how a **finished** task looks.", body: "",
                                                 session: "", date: Date()))
            }
        }
    }

    private func soundRow(_ label: String, _ get: @escaping () -> String, _ set: @escaping (String) -> Void) -> some View {
        Row(label: label) {
            HStack(spacing: 8) {
                Picker("", selection: model.bind(get, set)) {
                    ForEach(Prefs.sounds, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden().frame(width: 140)
                Button("▶") { Prefs.play(get()) }.buttonStyle(.plain).foregroundColor(Look.cyan)
            }
        }
    }
}
