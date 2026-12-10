// Settings → Messages: which project may message which without asking, and
// for how long. Remove a permission and the next message asks again.
import AppKit
import SwiftUI

struct MessageSettings: View {
    @StateObject private var model = PrefsModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Card(title: "Allowed without asking") {
                let grants = Messages.shared.activeGrants
                ForEach(grants, id: \.pair) { grant in
                    Row(label: grant.pair, help: grant.label) {
                        Button("Remove") { model.change { Messages.shared.revoke(grant.pair) } }
                    }
                }
                if grants.isEmpty {
                    Text("None — every message asks first.").font(.system(size: 11)).foregroundColor(Look.grey)
                }
            }
            Card(title: "Latest messages") {
                let recent = Messages.shared.recent
                ForEach(recent, id: \.id) { r in
                    Row(label: "\(MenuController.cet("dd.MM HH:mm", r.at))  \(r.from) → \(r.to == "*" ? "everyone" : r.to)",
                        help: r.preview) {
                        Text(r.status).font(.system(size: 11)).foregroundColor(Look.grey)
                    }
                }
                if recent.isEmpty {
                    Text("No messages yet.").font(.system(size: 11)).foregroundColor(Look.grey)
                }
            }
            Text("A project's Claude sends with /msg; you answer in the popup. An answer goes back to the tab that asked and asks on its own. A permission also remembers the tab you picked.")
                .font(.system(size: 11))
                .foregroundColor(Look.grey)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
