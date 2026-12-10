// MessagePanel — the "project A wants to message project B" popup: who sends,
// who gets it, which tab (when B has several), the message itself (6 rows,
// scrollable), how long a yes lasts, Decline / Allow. Floats over everything
// on every Space, never steals typing (it only becomes key when clicked), no
// keyboard shortcut answers it. Unanswered → declined after
// Messages.answerWithin. A message to every project lists them all and can
// only be allowed once.
import AppKit
import SwiftUI

/// Key only when clicked: the dropdowns need a key window, typing elsewhere doesn't move here.
final class MessageNSPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class MessagePanel {
    static let width: CGFloat = 600

    private let panel: MessageNSPanel
    private var done = false
    private let onAnswer: ((tab: Session?, grant: MessageGrant)?) -> Void

    init(request: MessageRequest, tabs: [Session], preselect: Session?, fanout: [String],
         onAnswer: @escaping ((tab: Session?, grant: MessageGrant)?) -> Void) {
        self.onAnswer = onAnswer
        panel = MessageNSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 300),
                               styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        let host = FirstClickHost(rootView: MessagePrompt(request: request, tabs: tabs, preselect: preselect,
                                                          fanout: fanout) { [weak self] answer in
            self?.close(answer)
        })
        panel.contentView = host
        let size = host.fittingSize
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let area = screen.visibleFrame
            panel.setFrame(NSRect(x: area.midX - Self.width / 2, y: area.maxY - size.height - 90,
                                  width: Self.width, height: size.height), display: true)
        }
        panel.orderFrontRegardless()
        let left = Messages.answerWithin - (Date().timeIntervalSince1970 - request.ts)
        DispatchQueue.main.asyncAfter(deadline: .now() + max(1, left)) { [weak self] in self?.close(nil) }
    }

    private func close(_ answer: (tab: Session?, grant: MessageGrant)?) {
        guard !done else { return }
        done = true
        panel.orderOut(nil)
        onAnswer(answer)
    }
}

private enum Choice: Hashable {
    case once, timed, untilQuit, always
}

struct MessagePrompt: View {
    let request: MessageRequest
    let tabs: [Session]
    let fanout: [String]
    let remembered: String?
    let onAnswer: ((tab: Session?, grant: MessageGrant)?) -> Void
    @State private var tab: Int

    init(request: MessageRequest, tabs: [Session], preselect: Session?, fanout: [String],
         onAnswer: @escaping ((tab: Session?, grant: MessageGrant)?) -> Void) {
        self.request = request
        self.tabs = tabs
        self.fanout = fanout
        self.onAnswer = onAnswer
        // Messages.defaultTab: the tab the sender named, else the pair's, else the latest.
        let index = tabs.firstIndex { $0.container == preselect?.container } ?? 0
        _tab = State(initialValue: index)
        remembered = request.session == nil && index < tabs.count
            && tabs[index].state?.chat_id == Prefs.messageTabs[request.pair] ? tabs[index].container : nil
    }
    @State private var choice: Choice = .once
    @State private var minutes = 15

    private static let accent = Theme.calm
    private static let rowHeight: CGFloat = 16
    private let colors = TabColors.configured()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            route
            if tabs.count > 1 { tabPicker }
            message
            HStack(spacing: 10) {
                if request.toAll {
                    Text("Once — a message to everyone always asks")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.dim)
                } else {
                    choices
                }
                Spacer(minLength: 8)
                Button("Decline") { onAnswer(nil) }
                    .buttonStyle(PromptButton(filled: false))
                Button(request.toAll ? "Send to \(fanout.count)" : "Allow") {
                    onAnswer((tabs.isEmpty ? nil : tabs[min(tab, tabs.count - 1)], request.toAll ? .once : grant))
                }
                .buttonStyle(PromptButton(filled: true))
                .disabled(request.toAll ? fanout.isEmpty : tabs.isEmpty)
            }
        }
        .padding(18)
        .frame(width: MessagePanel.width)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(LinearGradient(colors: [Theme.navyTop, Theme.navyBottom], startPoint: .top, endPoint: .bottom))
        )
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Self.accent.opacity(0.55), lineWidth: 1))
    }

    private var grant: MessageGrant {
        switch choice {
        case .once: return .once
        case .timed: return .minutes(minutes)
        case .untilQuit: return .untilQuit
        case .always: return .always
        }
    }

    // A ⋯⋯ ✉ ⋯⋯ B
    private var route: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                project(request.from)
                dots
                Image(systemName: "envelope.fill").foregroundColor(Self.accent)
                dots
                if request.toAll {
                    Text("every project").font(.system(size: 14, weight: .semibold)).foregroundColor(Theme.text).fixedSize()
                } else {
                    project(request.to)
                }
            }
            if request.toAll {
                HStack(spacing: 12) {
                    ForEach(fanout, id: \.self) { project($0) }
                }
            }
            Text(summary)
                .font(.system(size: 11))
                .foregroundColor(Theme.dim)
        }
    }

    private var summary: String {
        var parts = ["wants to send a message — \(request.text.count) characters"]
        if let files = request.files, !files.isEmpty {
            parts.append("\(files.count) file\(files.count == 1 ? "" : "s") attached: "
                         + files.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))
        }
        if request.replyTo != nil { parts.append("an answer to your earlier message") }
        return parts.joined(separator: " · ")
    }

    private var dots: some View {
        Line()
            .stroke(Self.accent.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [2, 4]))
            .frame(height: 2)
    }

    private func project(_ name: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(Color(TabColors.color(for: name, in: colors).color)).frame(width: 9, height: 9)
            Text(name)
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .foregroundColor(Theme.text)
        }
        .fixedSize()
    }

    private var tabPicker: some View {
        HStack(spacing: 8) {
            Text("Deliver to").font(.system(size: 12)).foregroundColor(Theme.sub)
            Picker("", selection: $tab) {
                ForEach(tabs.indices, id: \.self) { i in
                    Text(tabLabel(tabs[i], first: i == 0)).tag(i)
                }
            }
            .labelsHidden()
            .frame(width: 460)
        }
    }

    private func tabLabel(_ s: Session, first: Bool) -> String {
        let title = Messages.title(s)
        let named = s.container == request.session ? " · picked by sender"
            : s.container == remembered ? " · remembered" : (first ? " · used last" : "")
        return (title.isEmpty ? s.container : "\(title) — \(s.container)") + " · \(s.busy ? "busy" : "idle")" + named
    }

    private var message: some View {
        ScrollView {
            Text(Messages.clean(request.text))
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(Theme.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
        .frame(height: Self.rowHeight * 6 + 20)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.35)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Self.accent.opacity(0.25), lineWidth: 1))
    }

    // Once · ⏱ 15 min ▾ · Until quit · Always
    private var choices: some View {
        HStack(spacing: 2) {
            segment("Once", .once)
            Menu {
                ForEach(MessageGrant.durations, id: \.self) { m in
                    Button(MessageGrant.label(minutes: m)) {
                        minutes = m
                        choice = .timed
                    }
                }
            } label: {
                Text("⏱ \(MessageGrant.label(minutes: minutes)) ▾")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(choice == .timed ? Theme.text : Theme.sub)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(segmentBackground(choice == .timed))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .simultaneousGesture(TapGesture().onEnded { choice = .timed })
            segment("Until quit", .untilQuit)
            segment("Always", .always)
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.3)))
    }

    private func segment(_ label: String, _ value: Choice) -> some View {
        Button { choice = value } label: {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(choice == value ? Theme.text : Theme.sub)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(segmentBackground(choice == value))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func segmentBackground(_ on: Bool) -> some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(on ? Self.accent.opacity(0.22) : Color.clear)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(on ? Self.accent.opacity(0.8) : Color.clear, lineWidth: 1))
    }
}

/// A straight horizontal line across the middle of its frame.
private struct Line: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return p
    }
}

private struct PromptButton: ButtonStyle {
    let filled: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(filled ? Theme.text : Theme.sub)
            .padding(.horizontal, filled ? 22 : 14)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(filled ? Theme.calm.opacity(configuration.isPressed ? 0.45 : 0.3) : Color.clear)
            )
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.calm.opacity(filled ? 0.9 : 0.35), lineWidth: 1))
            .contentShape(Rectangle())
    }
}
