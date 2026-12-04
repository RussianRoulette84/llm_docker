// DropTarget — drop files or folders on the menu bar icon: they are copied into
// the dropbox as drop_<time>_<name>, and their container paths go to the
// clipboard. The icon lights up while something is dragged over it.
// The status item's own window takes the drag and hands it to this object
// (its delegate), so clicks on the icon work exactly as before.
// Only the contents are copied, never the extended attributes: macOS guards
// some of them (com.apple.macl on Desktop files), and copying those fails
// with "couldn't be copied". Files kept only in iCloud (Desktop & Documents
// in iCloud) are downloaded first: without that, macOS refuses to read them
// ("Resource deadlock avoided").
import AppKit
import Darwin

final class DropTarget: NSObject, NSWindowDelegate, NSDraggingDestination {
    private weak var button: NSStatusBarButton?

    init(button: NSStatusBarButton) {
        self.button = button
        super.init()
        guard let window = button.window else {
            Log.error("drop", "menu bar icon has no window — drag & drop is off")
            return
        }
        window.registerForDraggedTypes([.fileURL])
        window.delegate = self
    }

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !Self.files(sender).isEmpty else { return [] }
        button?.highlight(true)
        return .copy
    }

    func draggingExited(_ sender: NSDraggingInfo?) {
        button?.highlight(false)
    }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        button?.highlight(false)
        let files = Self.files(sender)
        guard !files.isEmpty, Dropbox.ensureFolder() else { return false }
        Self.allowCloudDownloads()
        let stamp = Dropbox.stamp()
        var saved: [URL] = []
        for file in files {
            let dest = Dropbox.newURL(prefix: "drop_", ext: "", stamp: stamp,
                                      suffix: "_\(Dropbox.safeName(file.lastPathComponent))")
            let flags = copyfile_flags_t(COPYFILE_DATA | COPYFILE_RECURSIVE)
            if copyfile(file.path, dest.path, nil, flags) == 0 {
                saved.append(dest)
            } else {
                let reason = String(cString: strerror(errno))
                Log.error("drop", "cannot copy \(file.path): \(reason)"
                          + (errno == EPERM ? " — macOS blocks the companion from that folder; allow it in System Settings → Privacy & Security → Files and Folders" : ""))
            }
        }
        guard !saved.isEmpty else {
            Dropbox.notify("Nothing copied", "The dropped files could not be copied — see the companion log.")
            return false
        }
        Dropbox.copyPaths(saved)
        Log.info("drop", "copied \(saved.map(\.lastPathComponent).joined(separator: ", ")), paths copied")
        let what = saved.count == 1 ? "1 file" : "\(saved.count) files"
        Dropbox.notify("\(what) in the dropbox", "Path\(saved.count == 1 ? "" : "s") copied — paste into Claude.")
        Dropbox.prune()
        return true
    }

    /// Lets this thread read files that are only in iCloud (macOS fetches them).
    private static func allowCloudDownloads() {
        if setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
                          IOPOL_MATERIALIZE_DATALESS_FILES_ON) != 0 {
            Log.error("drop", "cannot allow iCloud downloads: \(String(cString: strerror(errno)))")
        }
    }

    private static func files(_ info: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
    }
}
