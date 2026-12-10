// Companion tests — built and run by ../check.sh (Builder API job swift-check)
// together with every app file except main.swift. Usage: companion-tests <tests dir>
//   • ConfFile: saving touches only the lines that changed
//   • TabColors: the same colors cld-status paints (tab_colors.txt sample,
//     kept in step with cld-status by scripts/ci/check-tab-colors.sh)
//   • Restore: the command each saved tab is reopened with
import Foundation

var failures = 0

func check(_ ok: Bool, _ what: String) {
    print(ok ? "  ✓ \(what)" : "  ✗ \(what)")
    if !ok { failures += 1 }
}

func lines(_ url: URL) -> [String] {
    ((try? String(contentsOf: url, encoding: .utf8)) ?? "").components(separatedBy: "\n")
}

/// Indexes of the lines that differ between two versions of a file.
func changed(_ a: [String], _ b: [String]) -> [Int] {
    (0..<max(a.count, b.count)).filter { i in (i < a.count ? a[i] : nil) != (i < b.count ? b[i] : nil) }
}

// MARK: ConfFile

func testConfFile() throws {
    print("◆ config file writer")
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("companion-tests-\(getpid())")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent("llm-docker.conf")
    let sample = """
    # =====================================
    # Section
    # =====================================
    # Memory for each container.
    MEM_LIMIT=6g
    # Projects and their colors.
    TAB_COLORS="slav-ai=#d32f2f llm-docker=#9ccc2d"
    QUOTED='single'

    # trailing comment
    DEBUG=false
    """
    try sample.write(to: url, atomically: true, encoding: .utf8)
    let original = lines(url)
    let conf = try ConfFile(url: url)

    check(conf.value("MEM_LIMIT") == "6g" && conf.value("QUOTED") == "single", "reads plain and quoted values")
    check(conf.entries["MEM_LIMIT"]?.help == "Memory for each container.", "help text is the comment above, not the ruler")

    check(try conf.save(["MEM_LIMIT": "6g"]) == 0 && lines(url) == original, "an unchanged value writes nothing")

    try conf.save(["MEM_LIMIT": "8g"])
    var now = lines(url)
    check(changed(original, now) == [4] && now[4] == "MEM_LIMIT=8g", "one value → only its line changes")

    try conf.save(["TAB_COLORS": "slav-ai=#ff0000 webleads=#8b5a2b"])
    let before = now
    now = lines(url)
    check(changed(before, now) == [6] && now[6] == "TAB_COLORS=\"slav-ai=#ff0000 webleads=#8b5a2b\"",
          "a quoted value stays quoted, nothing else moves")

    try conf.save(["NEW_KEY": "x y"])
    let grown = lines(url)
    check(Array(grown.prefix(now.count - 1)) == Array(now.prefix(now.count - 1)) && grown.contains("NEW_KEY=\"x y\""),
          "a new key is added at the end, the rest untouched")

    try (lines(url).joined(separator: "\n") + "\n# edited elsewhere").write(to: url, atomically: true, encoding: .utf8)
    var refused = false
    do {
        try conf.save(["DEBUG": "true"])
    } catch ConfFile.Problem.changedOnDisk {
        refused = true
    }
    check(refused && !lines(url).contains("DEBUG=true"), "a file changed by someone else is never overwritten")
}

// MARK: TabColors

func testTabColors(_ dir: URL) {
    print("◆ tab colors match cld-status")
    let sample = dir.appendingPathComponent("tab_colors.txt")
    var compared = 0
    var wrong: [String] = []
    for line in lines(sample) where !line.hasPrefix("#") && !line.isEmpty {
        let f = line.split(separator: " ").map(String.init)
        guard f.count == 4, let window = Int(f[2]) else {
            wrong.append("unreadable line: \(line)")
            continue
        }
        let base: TabColors.RGB? = f[0] == "auto" ? TabColors.automatic(f[1]) : TabColors.RGB(hex: f[1])
        let got = base.map { TabColors.shade($0, window: window).hex } ?? "?"
        compared += 1
        if got != f[3] { wrong.append("\(f[0]) \(f[1]) window \(window): app \(got), terminal \(f[3])") }
    }
    check(compared > 0, "sample file has \(compared) colors")
    check(wrong.isEmpty, wrong.isEmpty ? "every color and window shade matches" : wrong.joined(separator: "; "))
    let parsed = TabColors.parse("slav-ai=#d32f2f bad=#12 llm-docker=#9ccc2d")
    check(parsed.count == 2 && parsed["slav-ai"]?.hex == "#d32f2f", "TAB_COLORS parsing skips bad entries")
    check(TabColors.parse(TabColors.format(parsed)) == parsed, "TAB_COLORS writes back the same")
}

// MARK: Restore

func testRestore() {
    print("◆ restore commands")
    func tab(_ tool: String, _ chat: String?, _ panels: Bool) -> RestoreTab {
        RestoreTab(tool: tool, project: "demo", dir: "/Users/x/Projects/demo", chat: chat, panels: panels)
    }
    check(Restore.command(tab("cld", "8c9a8832-07e8-4863-8859-3774bdecfb90", true)) == "cld -c 8c9a8832-07e8-4863-8859-3774bdecfb90 -a",
          "a chat with side panels")
    check(Restore.command(tab("ocd", "ses_ABC123def", false)) == "ocd -c ses_ABC123def", "an OpenCode chat without panels")
    check(Restore.command(tab("cld", nil, false)) == "cld -c", "unknown chat → the last chat")
    check(Restore.command(tab("cld", "x; rm -rf ~", true)) == "cld -c -a", "an odd chat id never reaches the shell")
}

func testMessages() {
    print("◆ project messages")
    let raw = "hi\u{1B}[31mred\r\nline2\u{202E}evil\u{200B}\tok\u{07}"
    check(Messages.clean(raw) == "hi[31mred\nline2evil\tok", "escapes and hidden characters are removed")
    let line = #"{"id":"0123456789abcdef","thread":"00000000000000aa","from":"alpha","from_session":"claude-alpha-1","to":"beta","text":"do X\u001b[2J","ts":0,"files":["/root/.llm-docker/dropbox/a.png"]}"#
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    guard let req = try? decoder.decode(MessageRequest.self, from: Data(line.utf8)) else {
        check(false, "a request line decodes")
        return
    }
    let pasted = Messages.pasteText(req)
    check(pasted.hasPrefix("📨 Message from alpha") && pasted.hasSuffix("do X[2J"), "pasted text names the sender, nothing hidden")
    check(pasted.contains("/msg reply 0123456789abcdef") && pasted.contains("thread 00000000000000aa"), "pasted text says how to answer")
    check(pasted.contains("Attached: /root/.llm-docker/dropbox/a.png"), "attached files are listed")
    check(req.fromSession == "claude-alpha-1" && !req.toAll, "sender tab decoded")
    check(MessageGrant.label(minutes: 15) == "15 min" && MessageGrant.label(minutes: 240) == "4 h", "duration labels")
}

guard CommandLine.arguments.count > 1 else {
    print("usage: companion-tests <tests dir>")
    exit(2)
}
do {
    try testConfFile()
} catch {
    check(false, "config file test crashed: \(error)")
}
testTabColors(URL(fileURLWithPath: CommandLine.arguments[1]))
testRestore()
testMessages()
print(failures == 0 ? "◆ all companion tests passed" : "◆ \(failures) companion test(s) failed")
exit(failures == 0 ? 0 : 1)
