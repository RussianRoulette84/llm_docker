// SettingsWindow — one Settings window (menu → Settings…, ⌘,), dark and
// ywizz-styled: a tree of sections down the left (◆ = open, ◇ = others),
// purple accent, cyan / orange highlights. Sections live in Settings*.swift.
import AppKit
import SwiftUI

final class SettingsWindow: NSObject, NSWindowDelegate {
    static let shared = SettingsWindow()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 600),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
            w.title = "LLM Docker — Settings"
            w.titlebarAppearsTransparent = true
            w.appearance = NSAppearance(named: .darkAqua)
            w.backgroundColor = NSColor(Look.bg)
            w.minSize = NSSize(width: 720, height: 480)
            w.contentView = NSHostingView(rootView: SettingsRoot())
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            window = w
        }
        // A menu bar app is never "active" by itself: without this the
        // window would open behind everything else.
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        // Drop the view so the next open re-reads every file fresh.
        window = nil
    }
}

enum Look {
    static let bg = Color(red: 0.06, green: 0.06, blue: 0.08)
    static let panel = Color(red: 0.10, green: 0.10, blue: 0.13)
    static let purple = Color(red: 0.84, green: 0.53, blue: 1)   // ywizz 177
    static let lilac = Color(red: 0.69, green: 0.69, blue: 1)    // ywizz 147
    static let cyan = Color(red: 0, green: 0.84, blue: 1)        // ywizz 45
    static let orange = Color(red: 1, green: 0.53, blue: 0)      // ywizz 208
    static let grey = Color(white: 0.55)
    static let mono = Font.system(size: 12, design: .monospaced)
}

enum SettingsSection: String, CaseIterable, Identifiable {
    case general = "General"
    case shortcuts = "Shortcuts"
    case tabColors = "Tab colors"
    case alerts = "Alerts"
    case messages = "Messages"
    case conf = "llm-docker.conf"

    var id: String { rawValue }
}

/// Bindings straight to Prefs; any change redraws the open section.
final class PrefsModel: ObservableObject {
    func bind<T>(_ get: @escaping () -> T, _ set: @escaping (T) -> Void) -> Binding<T> {
        Binding(get: get, set: { [weak self] value in
            set(value)
            self?.objectWillChange.send()
        })
    }

    /// Runs a Prefs change from a button and redraws.
    func change(_ work: () -> Void) {
        work()
        objectWillChange.send()
    }
}

struct SettingsRoot: View {
    @State private var section: SettingsSection = .general

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Look.purple.opacity(0.25)).frame(width: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(section.rawValue.uppercased())
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundColor(Look.purple)
                    content
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Look.bg)
        .preferredColorScheme(.dark)
        .toggleStyle(.switch)
        .tint(Look.purple)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("◆ LLM DOCKER")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundColor(Look.purple)
                .padding(.bottom, 6)
            Text("│").font(Look.mono).foregroundColor(Look.purple.opacity(0.6))
            ForEach(SettingsSection.allCases) { item in
                Button { section = item } label: {
                    HStack(spacing: 6) {
                        Text(item == SettingsSection.allCases.last ? "└" : "├")
                            .foregroundColor(Look.purple.opacity(0.6))
                        Text(item == section ? "◆" : "◇")
                            .foregroundColor(item == section ? Look.orange : Look.purple)
                        Text(item.rawValue)
                            .foregroundColor(item == section ? .white : Look.grey)
                    }
                    .font(Look.mono)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.top, 34)
        .frame(width: 190, alignment: .leading)
        .background(Look.panel)
    }

    @ViewBuilder private var content: some View {
        switch section {
        case .general: GeneralSettings()
        case .shortcuts: ShortcutSettings()
        case .tabColors: TabColorSettings()
        case .alerts: AlertSettings()
        case .messages: MessageSettings()
        case .conf: ConfSettings()
        }
    }
}

/// A titled box that groups rows.
struct Card<Content: View>: View {
    let title: String
    var note: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("◇ \(title)").font(.system(size: 12, weight: .semibold, design: .monospaced)).foregroundColor(Look.lilac)
                if let note = note { Text(note).font(.system(size: 11)).foregroundColor(Look.grey) }
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Look.panel))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Look.purple.opacity(0.22), lineWidth: 1))
    }
}

/// Label + help on the left, the control on the right.
struct Row<Control: View>: View {
    let label: String
    var help: String?
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.system(size: 12, weight: .medium))
                if let help = help, !help.isEmpty {
                    Text(help).font(.system(size: 10.5)).foregroundColor(Look.grey).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            control()
        }
    }
}

/// A small pill: "next start", "image rebuild", "taken".
struct Badge: View {
    let text: String
    var color: Color = Look.cyan

    var body: some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
            .foregroundColor(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .overlay(Capsule().stroke(color.opacity(0.5), lineWidth: 1))
    }
}

/// Number field with − / + buttons and a unit.
struct NumberStepper: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    var unit: String = ""

    var body: some View {
        HStack(spacing: 6) {
            Stepper("", value: $value, in: range, step: step).labelsHidden()
            Text("\(Int(value))\(unit)").font(Look.mono).frame(minWidth: 54, alignment: .trailing)
        }
    }
}
