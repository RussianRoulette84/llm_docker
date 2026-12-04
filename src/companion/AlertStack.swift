// AlertStack — the scrolling column of cards inside the alert panel.
//   • top bar (2+ cards): app icon · N alerts · Clear all; drag it up = clear all
//   • cards of one project fold into the newest one ("+2" chip spreads them)
//   • cards slide in from the right and leave to the right
//   • pointer anywhere over the stack pauses every countdown
// Reports its height (panel size) and each card's frame (trackpad swipes).
import AppKit
import SwiftUI

/// Height of the cards, reported to the panel so it can size itself.
struct StackHeight: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Where each card (and the top bar, key "header") sits in the panel.
struct CardFrames: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    func reportFrame(_ key: String) -> some View {
        background(GeometryReader { geo in
            Color.clear.preference(key: CardFrames.self, value: [key: geo.frame(in: .named(AlertStack.space))])
        })
    }
}

struct AlertStack: View {
    static let space = "alertPanel"
    static let slide = AnyTransition.move(edge: .trailing).combined(with: .opacity)

    @ObservedObject var store: AlertStore
    let onHeight: (CGFloat) -> Void
    let onFrames: ([String: CGRect]) -> Void

    struct Row: Identifiable {
        let item: AlertItem
        /// Cards hidden under this one (folded project).
        let folded: Int
        /// First card of a spread-out project: offers "Fold".
        let foldable: Bool
        var id: UUID { item.id }
    }

    private var rows: [Row] {
        var out: [Row] = []
        var seen: Set<String> = []
        for item in store.cards {
            let same = store.cards.filter { $0.project == item.project }.count
            let first = !seen.contains(item.project)
            seen.insert(item.project)
            if same > 1 && !store.unfolded.contains(item.project) {
                if first { out.append(Row(item: item, folded: same - 1, foldable: false)) }
            } else {
                out.append(Row(item: item, folded: 0, foldable: first && same > 1))
            }
        }
        return out
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(spacing: 8) {
                if store.cards.count > 1 {
                    header
                        .reportFrame("header")
                        .transition(.opacity)
                }
                ForEach(rows) { row in
                    AlertCard(item: row.item, store: store, folded: row.folded,
                              foldable: row.foldable, showIcon: store.cards.count == 1)
                        .reportFrame(row.item.id.uuidString)
                        .transition(Self.slide)
                }
            }
            .padding(10)
            .background(GeometryReader { geo in
                Color.clear.preference(key: StackHeight.self, value: geo.size.height)
            })
        }
        .frame(width: AlertPanel.width)
        .coordinateSpace(name: Self.space)
        .onHover { store.setHovering($0) }
        .onPreferenceChange(StackHeight.self, perform: onHeight)
        .onPreferenceChange(CardFrames.self, perform: onFrames)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 22, height: 22)
            Text("\(store.cards.count) alerts")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundColor(Theme.sub)
            Spacer()
            Button(action: store.clearAll) {
                Text("Clear all")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Theme.calm)
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 10)
        .padding(.trailing, 14)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Theme.navyBottom)
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Theme.calm.opacity(0.25), lineWidth: 1)))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 10).onEnded { drag in
            if drag.translation.height < -30 { store.clearAll() }
        })
    }
}
