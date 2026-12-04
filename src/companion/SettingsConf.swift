// Settings → llm-docker.conf: every option as a switch, number or text field,
// grouped, with the file's own comment as help and a badge saying when the
// change takes effect. Save writes only the changed lines. After a change to
// a tool pack, "Rebuild image" opens a tab running `cld --build`.
import AppKit
import SwiftUI

final class ConfModel: ObservableObject {
    @Published var values: [String: String] = [:]
    @Published var error: String?
    @Published var savedNote: String?
    @Published var needsRebuild = false
    private(set) var file: ConfFile?
    private var original: [String: String] = [:]

    init() { load() }

    func load() {
        do {
            let conf = try ConfFile()
            file = conf
            original = conf.entries.mapValues(\.value)
            values = original
            error = nil
        } catch {
            file = nil
            self.error = error.localizedDescription
        }
        savedNote = nil
    }

    var changed: [String: String] { values.filter { original[$0.key] != $0.value } }

    var invalid: Bool {
        ConfSchema.groups.flatMap(\.fields).contains { field in
            values[field.key].map { ConfSchema.problem(field.kind, $0) != nil } ?? false
        }
    }

    func help(_ key: String) -> String { file?.entries[key]?.help ?? "" }

    func save() {
        guard let file = file else { return }
        let changes = changed
        guard !changes.isEmpty else { return }
        do {
            try file.save(changes)
            let fields = ConfSchema.groups.flatMap(\.fields)
            if changes.keys.contains(where: { key in fields.first { $0.key == key }?.applies == .rebuild }) {
                needsRebuild = true
            }
            original = file.entries.mapValues(\.value)
            values = original
            error = nil
            savedNote = "Saved \(changes.count) change\(changes.count == 1 ? "" : "s")."
        } catch {
            self.error = error.localizedDescription
        }
    }

    func binding(_ key: String) -> Binding<String> {
        Binding(get: { self.values[key] ?? "" }, set: {
            self.values[key] = $0
            self.savedNote = nil
        })
    }
}

struct ConfSettings: View {
    @StateObject private var model = ConfModel()
    @State private var confirmRebuild = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            toolbar
            if let file = model.file {
                Text(file.url.path).font(.system(size: 10.5, design: .monospaced)).foregroundColor(Look.grey)
                ForEach(ConfSchema.groups, id: \.title) { group in
                    let present = group.fields.filter { model.file?.entries[$0.key] != nil }
                    if !present.isEmpty {
                        Card(title: group.title) {
                            ForEach(present, id: \.key) { field in fieldRow(field) }
                        }
                    }
                }
                let others = file.order.filter { !ConfSchema.known.contains($0) }
                if !others.isEmpty {
                    Card(title: "Other") {
                        ForEach(others, id: \.self) { key in
                            fieldRow(ConfField(key: key, label: key, kind: .text, applies: .nextStart))
                        }
                    }
                }
                toolbar
            }
        }
        .alert("Rebuild the image now?", isPresented: $confirmRebuild) {
            Button("Rebuild") { rebuild() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Opens a new iTerm tab running cld --build. It takes a few minutes; running sessions keep going.")
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Button("Save") { model.save() }
                .disabled(model.changed.isEmpty || model.invalid).keyboardShortcut("s")
            Button("Revert") { model.load() }.disabled(model.changed.isEmpty)
            if model.needsRebuild {
                Button("Rebuild image") { confirmRebuild = true }.foregroundColor(Look.orange)
            }
            if !model.changed.isEmpty { Badge(text: "\(model.changed.count) unsaved", color: Look.orange) }
            if let note = model.savedNote { Text("◆ \(note)").font(.system(size: 11)).foregroundColor(Look.cyan) }
            if let error = model.error {
                Text("ERROR: \(error)").font(.system(size: 11)).foregroundColor(.red)
                Button("Reload") { model.load() }
            }
        }
    }

    private func fieldRow(_ field: ConfField) -> some View {
        let value = model.values[field.key] ?? ""
        let problem = ConfSchema.problem(field.kind, value)
        return Row(label: field.label, help: model.help(field.key)) {
            HStack(spacing: 8) {
                if let problem = problem { Text(problem).font(.system(size: 10.5)).foregroundColor(.red) }
                Badge(text: field.applies.rawValue, color: field.applies == .rebuild ? Look.orange : Look.cyan)
                control(field, problem: problem != nil)
            }
        }
    }

    @ViewBuilder private func control(_ field: ConfField, problem: Bool) -> some View {
        let text = model.binding(field.key)
        switch field.kind {
        case .toggle:
            Toggle("", isOn: Binding(get: { text.wrappedValue.lowercased() == "true" },
                                     set: { text.wrappedValue = $0 ? "true" : "false" })).labelsHidden()
        case .toggle01:
            Toggle("", isOn: Binding(get: { text.wrappedValue == "1" },
                                     set: { text.wrappedValue = $0 ? "1" : "0" })).labelsHidden()
        case .choice(let options):
            Picker("", selection: text) { ForEach(options, id: \.self) { Text($0).tag($0) } }
                .labelsHidden().frame(width: 150)
        case .readOnly:
            Text(text.wrappedValue.isEmpty ? "—" : text.wrappedValue)
                .font(.system(size: 10.5, design: .monospaced)).foregroundColor(Look.grey)
                .lineLimit(1).truncationMode(.middle).frame(maxWidth: 220)
        case .path:
            HStack(spacing: 6) {
                textField(text, width: 220, problem: problem)
                Button("Choose…") { choose(text) }
            }
        case .number, .size:
            textField(text, width: 90, problem: problem)
        case .text:
            textField(text, width: 220, problem: problem)
        }
    }

    private func textField(_ text: Binding<String>, width: CGFloat, problem: Bool) -> some View {
        TextField("", text: text)
            .textFieldStyle(.roundedBorder)
            .font(Look.mono)
            .frame(width: width)
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(problem ? Color.red : Color.clear, lineWidth: 1.5))
    }

    private func choose(_ text: Binding<String>) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { text.wrappedValue = url.path }
    }

    private func rebuild() {
        guard let src = Prefs.srcDir else { return }
        // cld --build runs from any folder; the repo itself is a safe place to start it.
        ITerm.newTab(dir: (src as NSString).deletingLastPathComponent, command: "cld --build")
        model.needsRebuild = false
    }
}
