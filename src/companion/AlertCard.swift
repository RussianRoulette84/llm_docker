// AlertCard — one alert: dark navy glass, thin accent edge (blue = calm,
// amber = it needs you), small app icon when it's the only card, project in
// monospace, title, message (never cut), time, a countdown line when it hides
// by itself. Click = jump to the tab · drag right = dismiss · right-click =
// menu · bottom row: a kind's own button (Start Docker…) · Snooze (urgent) · Mute project · More.
import AppKit
import SwiftUI

enum Theme {
    static let calm = Color(red: 0.31, green: 0.64, blue: 1.0)
    static let urgent = Color(red: 1.0, green: 0.64, blue: 0.29)
    static let text = Color(white: 0.94)
    static let sub = Color(red: 0.70, green: 0.76, blue: 0.86)
    static let dim = Color(red: 0.47, green: 0.53, blue: 0.64)
    static let navyTop = Color(red: 0.05, green: 0.09, blue: 0.17).opacity(0.88)
    static let navyBottom = Color(red: 0.03, green: 0.06, blue: 0.12).opacity(0.92)

    /// **bold**, `code` and links; line breaks kept.
    static func markdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

struct AlertCard: View {
    let item: AlertItem
    @ObservedObject var store: AlertStore
    let folded: Int
    let foldable: Bool
    let showIcon: Bool
    @State private var hover = false

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private var accent: Color { item.urgent ? Theme.urgent : Theme.calm }
    private var expanded: Bool { store.expanded.contains(item.id) }
    private var nudged: Bool { store.nudged == item.id }
    private var swipe: CGFloat { store.swipeX[item.id] ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            header
            Text(item.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Theme.text)
            if !item.message.isEmpty {
                Text(Theme.markdown(item.message))
                    .font(.system(size: 12))
                    .foregroundColor(Theme.sub)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if expanded {
                Rectangle()
                    .fill(accent.opacity(0.25))
                    .frame(height: 1)
                    .padding(.vertical, 4)
                Text(Theme.markdown(item.body))
                    .font(.system(size: 12))
                    .foregroundColor(Theme.text.opacity(0.9))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            actions
        }
        .padding(.top, 11)
        .padding(.bottom, 9)
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background)
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(accent)
                .frame(width: 3)
                .padding(.vertical, 12)
                .padding(.leading, 5)
        }
        .overlay(alignment: .bottom) {
            if Prefs.showCountdown, let countdown = store.timers.countdowns[item.id] {
                CountdownLine(countdown: countdown, paused: store.timers.paused, color: accent)
            }
        }
        .background(alignment: .bottom) { peeks }
        .padding(.bottom, folded > 0 ? 10 : 0)
        .scaleEffect(nudged ? 1.03 : 1)
        .offset(x: swipe)
        .opacity(1 - Double(min(swipe, 300)) / 400)
        .contentShape(Rectangle())
        .onTapGesture { store.open(item) }
        .gesture(drag)
        .contextMenu { menu }
        .onHover { hover = $0 }
    }

    private var header: some View {
        HStack(spacing: 6) {
            if showIcon {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 19, height: 19)
            }
            Text(item.project.isEmpty ? "llm-docker" : item.project)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(accent)
            if item.count > 1 {
                Text("×\(item.count)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundColor(Theme.dim)
            }
            if folded > 0 {
                chip("+\(folded)")
            } else if foldable {
                chip("Fold")
            }
            Spacer(minLength: 4)
            if hover {
                Button { store.dismiss(item) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(Theme.sub)
                        .frame(width: 16, height: 16)
                        .background(Circle().fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
            } else {
                Text(Self.clock.string(from: item.date))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(Theme.dim)
            }
        }
        .frame(height: 19)
    }

    private func chip(_ title: String) -> some View {
        Button { store.toggleFold(item.project) } label: {
            Text(title)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundColor(accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Capsule().stroke(accent.opacity(0.45), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var actions: some View {
        HStack(spacing: 14) {
            Spacer()
            if let button = AlertActions.button(for: item.kind) {
                action(button.title) { button.run() }
            }
            if item.urgent {
                action("Snooze \(Int(Prefs.snoozeMinutes))m") { store.snooze(item) }
            }
            if !item.isNote && !item.project.isEmpty {
                action("Mute project") { store.muteProject(item) }
            }
            if !item.body.isEmpty {
                action(expanded ? "Less" : "More") { store.toggleMore(item) }
            }
        }
        .padding(.top, 4)
    }

    private func action(_ title: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(accent.opacity(0.9))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var menu: some View {
        Button("Open tab") { store.open(item) }
        Button("Copy message") { copy(item.message) }
        if !item.body.isEmpty {
            Button("Copy whole reply") { copy(item.body) }
        }
        if item.urgent {
            Button("Snooze \(Int(Prefs.snoozeMinutes)) min") { store.snooze(item) }
        }
        Button("Mute \(item.project.isEmpty ? "this project" : item.project) for 1 hour") { store.muteProject(item) }
        Divider()
        Button("Dismiss") { store.dismiss(item) }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { drag in
                guard abs(drag.translation.width) > abs(drag.translation.height) else { return }
                store.swipeX[item.id] = max(0, drag.translation.width)
            }
            .onEnded { drag in
                Swipe.finish(store, item, distance: drag.translation.width,
                             flung: drag.predictedEndTranslation.width > 220)
            }
    }

    /// Edges of the cards folded underneath.
    @ViewBuilder private var peeks: some View {
        if folded > 0 {
            ZStack(alignment: .bottom) {
                if folded > 1 {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Theme.navyBottom.opacity(0.6))
                        .frame(height: 20)
                        .padding(.horizontal, 16)
                        .offset(y: 10)
                }
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Theme.navyTop.opacity(0.8))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(accent.opacity(0.2), lineWidth: 1))
                    .frame(height: 20)
                    .padding(.horizontal, 8)
                    .offset(y: 5)
            }
        }
    }

    private var background: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return ZStack {
            Glass()
            LinearGradient(colors: [Theme.navyTop, Theme.navyBottom], startPoint: .top, endPoint: .bottom)
        }
        .clipShape(shape)
        .overlay(shape.stroke(accent.opacity(hover || nudged ? 0.6 : 0.3), lineWidth: 1))
        .shadow(color: nudged ? accent.opacity(0.55) : .black.opacity(0.45), radius: nudged ? 14 : 8, x: 0, y: 3)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Thin line along the card bottom that shrinks until the card hides.
struct CountdownLine: View {
    let countdown: Countdown
    let paused: Bool
    let color: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: paused)) { context in
            GeometryReader { geo in
                Capsule()
                    .fill(color.opacity(0.65))
                    .frame(width: geo.size.width * countdown.fraction(at: context.date), height: 2)
            }
        }
        .frame(height: 2)
        .padding(.horizontal, 14)
        .padding(.bottom, 3)
    }
}

/// macOS blur behind the card (the "glass").
struct Glass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
