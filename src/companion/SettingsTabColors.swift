// Settings → Tab colors: every known project with its color well and the 5
// window shades. Saving writes TAB_COLORS into llm-docker.conf (cld/ocd read
// it at the next start). "Automatic" removes a project from the list, so it
// gets the color picked from its name again.
import AppKit
import SwiftUI

final class TabColorModel: ObservableObject {
    @Published var colors: [String: TabColors.RGB] = [:]
    @Published var projects: [String] = []
    @Published var error: String?
    @Published var saved = false
    private var original: [String: TabColors.RGB] = [:]

    init() { load() }

    func load() {
        do {
            let conf = try ConfFile()
            original = TabColors.parse(conf.value("TAB_COLORS") ?? "")
            error = nil
        } catch {
            original = [:]
            self.error = error.localizedDescription
        }
        colors = original
        let configured = Projects.configured().map(\.name)
        let recent = Projects.recent(skip: Set(configured)).map(\.name)
        projects = Array(NSOrderedSet(array: configured + Array(colors.keys).sorted() + recent)) as? [String] ?? []
        saved = false
    }

    var dirty: Bool { colors != original }

    func add(_ raw: String) {
        let name = raw.trimmingCharacters(in: .whitespaces)
        guard name.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil else {
            error = "Project names are letters, digits, dot, dash and underscore only."
            return
        }
        error = nil
        if !projects.contains(name) { projects.insert(name, at: 0) }
        if colors[name] == nil { colors[name] = TabColors.automatic(name) }
    }

    func save() {
        do {
            let conf = try ConfFile()
            try conf.save(["TAB_COLORS": TabColors.format(colors)])
            original = colors
            error = nil
            saved = true
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct TabColorSettings: View {
    @StateObject private var model = TabColorModel()
    @State private var newName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Card(title: "Project colors", note: "window 1 · 2 · 3 · 4 · 5") {
                ForEach(model.projects, id: \.self) { name in
                    row(name)
                }
                HStack {
                    TextField("add a project folder name", text: $newName)
                        .textFieldStyle(.roundedBorder).frame(width: 240)
                        .onSubmit { addProject() }
                    Button("Add") { addProject() }.disabled(newName.isEmpty)
                }
                .padding(.top, 4)
            }
            HStack(spacing: 12) {
                Button("Save") { model.save() }.disabled(!model.dirty).keyboardShortcut("s")
                Button("Revert") { model.load() }.disabled(!model.dirty)
                if model.saved { Text("◆ saved — new cld/ocd tabs use it").font(.system(size: 11)).foregroundColor(Look.cyan) }
                if let error = model.error { Text("ERROR: \(error)").font(.system(size: 11)).foregroundColor(.red) }
            }
            Text("A project without its own color gets one picked from its name, the same every time.")
                .font(.system(size: 11)).foregroundColor(Look.grey)
        }
    }

    private func addProject() {
        model.add(newName)
        newName = ""
    }

    private func row(_ name: String) -> some View {
        let own = model.colors[name]
        let base = own ?? TabColors.automatic(name)
        return HStack(spacing: 10) {
            Text(name).font(Look.mono).frame(width: 170, alignment: .leading)
            ColorPicker("", selection: Binding(get: { Color(base.color) }, set: { picked in
                model.colors[name] = TabColors.RGB(NSColor(picked))
                model.saved = false
            }), supportsOpacity: false).labelsHidden()
            HStack(spacing: 4) {
                ForEach(1...5, id: \.self) { window in
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color(TabColors.shade(base, window: window).color))
                        .frame(width: 26, height: 14)
                }
            }
            Text(own?.hex ?? "auto").font(.system(size: 10.5, design: .monospaced)).foregroundColor(own == nil ? Look.grey : Look.cyan)
                .frame(width: 64, alignment: .leading)
            Spacer()
            if own != nil {
                Button("Automatic") {
                    model.colors.removeValue(forKey: name)
                    model.saved = false
                }
                .buttonStyle(.plain).font(.system(size: 11)).foregroundColor(Look.purple)
            }
        }
    }
}
