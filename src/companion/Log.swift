// One-format logging: "2026-12-03 17:16:30,656 INFO companion.part: message".
// Appends to the file named by Info.plist key LLMDockerLogFile (build.sh sets it
// to llm-docker's logs/companion.log), so the log works however macOS launched
// the app (login item, Finder, or "Quit & Reopen" after a permission prompt).
import Foundation

enum Log {
    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss,SSS"
        return f
    }()

    private static let file: FileHandle? = openLogFile()

    static func info(_ part: String, _ message: String) { write("INFO", part, message) }
    static func warning(_ part: String, _ message: String) { write("WARNING", part, "⚠️ WARNING: \(message)") }
    static func error(_ part: String, _ message: String) { write("ERROR", part, "‼️ ERROR: \(message)") }

    private static func write(_ level: String, _ part: String, _ message: String) {
        let data = Data("\(stamp.string(from: Date())) \(level) companion.\(part): \(message)\n".utf8)
        FileHandle.standardError.write(data)
        file?.write(data)
    }

    private static func openLogFile() -> FileHandle? {
        guard let path = Bundle.main.object(forInfoDictionaryKey: "LLMDockerLogFile") as? String else {
            FileHandle.standardError.write(Data("‼️ ERROR: Info.plist has no LLMDockerLogFile — rebuild with build.sh\n".utf8))
            return nil
        }
        let fm = FileManager.default
        do {
            try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        } catch {
            FileHandle.standardError.write(Data("‼️ ERROR: cannot create log folder for \(path): \(error.localizedDescription)\n".utf8))
            return nil
        }
        if !fm.fileExists(atPath: path) {
            fm.createFile(atPath: path, contents: nil)
        }
        guard let handle = FileHandle(forWritingAtPath: path) else {
            FileHandle.standardError.write(Data("‼️ ERROR: cannot open log file \(path)\n".utf8))
            return nil
        }
        handle.seekToEndOfFile()
        return handle
    }
}
