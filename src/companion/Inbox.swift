// Inbox — follows a JSON-lines file like `tail -f` and hands every new line
// on: ~/.llm-docker/alerts/alerts.jsonl, and messages/requests.jsonl. Writers (container hooks, launcher, Builder API) only ever
// append one whole line per write. Lines from before the app started are skipped.
import Foundation

final class Inbox {
    static let maxBytes: UInt64 = 1_000_000

    static let alerts = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".llm-docker/alerts/alerts.jsonl")

    let url: URL
    private let tag: String
    private let onLine: (Data) -> Void
    private var offset: UInt64 = 0
    private var partial = Data()
    private var timer: Timer?

    init(url: URL = Inbox.alerts, tag: String = "alerts", onLine: @escaping (Data) -> Void) {
        self.url = url
        self.tag = tag
        self.onLine = onLine
    }

    func start() {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
        } catch {
            Log.error(tag, "cannot create \(url.deletingLastPathComponent().path): \(error.localizedDescription)")
        }
        offset = size()
        Log.info(tag, "inbox starts at byte \(offset)")
        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in self?.poll() }
        Log.info(tag, "following \(url.path)")
    }

    private func size() -> UInt64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let n = attrs[.size] as? NSNumber else { return 0 }
        return n.uint64Value
    }

    private func poll() {
        let end = size()
        if end < offset {
            offset = 0
            partial.removeAll()
        }
        guard end > offset else {
            emptyIfBig()
            return
        }
        do {
            let fh = try FileHandle(forReadingFrom: url)
            defer { try? fh.close() }
            try fh.seek(toOffset: offset)
            let data = try fh.read(upToCount: Int(end - offset)) ?? Data()
            offset += UInt64(data.count)
            partial.append(data)
        } catch {
            Log.error(tag, "cannot read inbox: \(error.localizedDescription)")
            return
        }
        while let nl = partial.firstIndex(of: 0x0A) {
            let line = Data(partial[partial.startIndex..<nl])
            partial = Data(partial[partial.index(after: nl)...])
            if !line.isEmpty { onLine(line) }
        }
        emptyIfBig()
    }

    /// Past 1 MB, with everything read, start the file over.
    private func emptyIfBig() {
        guard offset >= Self.maxBytes, partial.isEmpty, size() == offset else { return }
        do {
            let fh = try FileHandle(forWritingTo: url)
            try fh.truncate(atOffset: 0)
            try fh.close()
            offset = 0
            Log.info(tag, "inbox passed 1 MB — emptied it")
        } catch {
            Log.error(tag, "cannot empty inbox: \(error.localizedDescription)")
        }
    }
}
