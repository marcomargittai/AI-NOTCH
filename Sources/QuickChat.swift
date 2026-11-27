// Claude Runs — quick chat: talk to Claude Code from the notch without opening a window.
//
// Runs the Claude Code CLI headless (`claude -p --output-format stream-json`) in the
// chosen project folder and streams the answer back. Follow-ups use `--resume`.

import AppKit
import Combine

struct ChatItem: Identifiable, Equatable {
    enum Kind { case user, assistant, error, note }
    let id = UUID()
    var kind: Kind
    var text: String
}

final class QuickChat: ObservableObject {
    static let shared = QuickChat()

    @Published private(set) var items: [ChatItem] = []
    @Published private(set) var isRunning = false
    @Published private(set) var status: String?          // "Reading Header.tsx…"
    @Published var draft = ""
    @Published var folder: String {
        didSet {
            UserDefaults.standard.set(folder, forKey: "quickChatFolder")
            if oldValue != folder && !suppressReset { newChat() }   // a conversation belongs to one folder
        }
    }
    private(set) var sessionId: String?

    /// The chat this conversation continues from (nil = a fresh chat in `folder`).
    /// Its context is branched with --fork-session, so the original chat is never touched.
    @Published private(set) var target: Run?

    private var process: Process?
    private var buffer = Data()
    private var stderrTail = ""
    private var gotResult = false
    private static var loginPath: String?

    init() {
        folder = UserDefaults.standard.string(forKey: "quickChatFolder")
            ?? FileManager.default.homeDirectoryForCurrentUser.path
        Self.captureLoginPath()
    }

    var folderName: String {
        let n = (folder as NSString).lastPathComponent
        return folder == FileManager.default.homeDirectoryForCurrentUser.path ? "Home" : n
    }

    var hasConversation: Bool { !items.isEmpty }

    /// Talk to an existing chat: the next message continues from its full context.
    func select(_ run: Run) {
        guard target?.id != run.id else { return }
        stop()
        items = []
        sessionId = nil
        status = nil
        target = run
        if !run.cwd.isEmpty { suppressReset = true; folder = run.cwd; suppressReset = false }
    }

    /// Back to a fresh chat in the current folder.
    func clearTarget() {
        guard target != nil else { return }
        newChat()
    }

    private var suppressReset = false

    /// Set when you deliberately start a new chat (⌘N or the menu); until the panel opens
    /// again, it stays a new chat instead of jumping back to your last chat.
    private(set) var explicitNew = false

    func startNewChat(in folder: String? = nil) {
        newChat()
        if let f = folder { suppressReset = true; self.folder = f; suppressReset = false }
        explicitNew = true
    }

    /// When the panel opens with nothing going on here, aim at the chat you last messaged.
    func applyDefaultTarget(_ latest: Run?) {
        defer { explicitNew = false }
        guard !hasConversation, !isRunning, !explicitNew, let r = latest else { return }
        select(r)
    }

    // MARK: CLI discovery

    /// The Claude Code CLI: the copy bundled with the Claude app (newest version),
    /// else a standalone install.
    static func cliURL() -> URL? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let base = home.appendingPathComponent("Library/Application Support/Claude/claude-code")
        var candidates: [(version: [Int], url: URL)] = []
        for v in (try? fm.contentsOfDirectory(atPath: base.path)) ?? [] {
            let vdir = base.appendingPathComponent(v)
            for h in (try? fm.contentsOfDirectory(atPath: vdir.path)) ?? [] {
                let exe = vdir.appendingPathComponent(h).appendingPathComponent("claude.app/Contents/MacOS/claude")
                if fm.isExecutableFile(atPath: exe.path) {
                    candidates.append((v.split(separator: ".").compactMap { Int($0) }, exe))
                }
            }
        }
        if let best = candidates.max(by: { $0.version.lexicographicallyPrecedes($1.version) }) { return best.url }
        for p in [".local/bin/claude", ".claude/local/claude"] {
            let u = home.appendingPathComponent(p)
            if fm.isExecutableFile(atPath: u.path) { return u }
        }
        for p in ["/opt/homebrew/bin/claude", "/usr/local/bin/claude"] where fm.isExecutableFile(atPath: p) {
            return URL(fileURLWithPath: p)
        }
        return nil
    }

    /// Your shell's PATH, so hooks and tools (node, git, …) behave like in a terminal.
    private static func captureLoginPath() {
        DispatchQueue.global(qos: .utility).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
            p.arguments = ["-lc", "printf %s \"$PATH\""]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            if let s = String(data: data, encoding: .utf8), !s.isEmpty {
                DispatchQueue.main.async { loginPath = s }
            }
        }
    }

    // MARK: actions

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isRunning else { return }
        guard let cli = Self.cliURL() else {
            items.append(ChatItem(kind: .error, text: "Couldn't find Claude Code. Install the Claude app or the Claude Code CLI."))
            return
        }
        draft = ""
        if items.isEmpty, let t = target {
            items.append(ChatItem(kind: .note, text: "Continuing from “\(t.headline)”. The original chat stays as it is."))
        }
        items.append(ChatItem(kind: .user, text: text))
        status = "Thinking…"
        isRunning = true
        gotResult = false
        stderrTail = ""
        buffer = Data()

        var args = ["-p", text, "--output-format", "stream-json", "--verbose",
                    "--include-partial-messages", "--permission-mode", "auto"]
        if let sid = sessionId {
            args += ["--resume", sid]
        } else if let t = target {
            args += ["--resume", t.id, "--fork-session"]     // branch off that chat's context
        }

        let p = Process()
        p.executableURL = cli
        p.arguments = args
        p.currentDirectoryURL = URL(fileURLWithPath: folder, isDirectory: true)
        var env = ProcessInfo.processInfo.environment
        if let path = Self.loginPath { env["PATH"] = path }
        else { env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin" }
        for k in env.keys where k.hasPrefix("CLAUDE_CODE_") || k == "CLAUDECODE" { env[k] = nil }
        p.environment = env

        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            DispatchQueue.main.async { self?.ingest(d) }
        }
        err.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard !d.isEmpty, let s = String(data: d, encoding: .utf8) else { return }
            DispatchQueue.main.async { guard let self else { return }; self.stderrTail = String((self.stderrTail + s).suffix(600)) }
        }
        p.terminationHandler = { [weak self] proc in
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async { self?.finished(code: proc.terminationStatus, reason: proc.terminationReason) }
        }
        do {
            try p.run()
            process = p
        } catch {
            isRunning = false
            status = nil
            items.append(ChatItem(kind: .error, text: "Couldn't start Claude Code: \(error.localizedDescription)"))
        }
    }

    func stop() {
        guard let p = process, p.isRunning else { return }
        p.interrupt()      // SIGINT, like pressing Esc
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if p.isRunning { p.terminate() } }
    }

    func newChat() {
        stop()
        items = []
        sessionId = nil
        status = nil
        target = nil
    }

    /// Hands the conversation to a full terminal session (same context, via --resume).
    func continueInTerminal() {
        guard let sid = sessionId, let cli = Self.cliURL() else { return }
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/menubar")
        let url = dir.appendingPathComponent("continue-\(sid.prefix(8)).command")
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let script = "#!/bin/zsh -l\ncd \(q(folder))\nexec \(q(cli.path)) --resume \(q(sid))\n"
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            NSWorkspace.shared.open(url)
        } catch {
            items.append(ChatItem(kind: .error, text: "Couldn't open Terminal: \(error.localizedDescription)"))
        }
    }

    // MARK: stream parsing

    private func ingest(_ d: Data) {
        buffer.append(d)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            guard !line.isEmpty,
                  let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            handle(o)
        }
    }

    private func handle(_ o: [String: Any]) {
        switch o["type"] as? String {
        case "system":
            if o["subtype"] as? String == "init", let sid = o["session_id"] as? String { sessionId = sid }

        case "stream_event":
            guard let e = o["event"] as? [String: Any] else { return }
            switch e["type"] as? String {
            case "content_block_start":
                let block = e["content_block"] as? [String: Any]
                if block?["type"] as? String == "tool_use" {
                    status = Self.toolLabel(block?["name"] as? String ?? "", input: nil)
                } else if block?["type"] as? String == "text" {
                    if items.last?.kind != .assistant { items.append(ChatItem(kind: .assistant, text: "")) }
                }
            case "content_block_delta":
                if let delta = e["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                   let t = delta["text"] as? String {
                    if items.last?.kind != .assistant { items.append(ChatItem(kind: .assistant, text: "")) }
                    items[items.count - 1].text += t
                    status = nil
                }
            default: break
            }

        case "assistant":
            // full message (after streaming): use it for a better tool label with the file name
            let content = ((o["message"] as? [String: Any])?["content"] as? [[String: Any]]) ?? []
            if let tool = content.last(where: { $0["type"] as? String == "tool_use" }) {
                status = Self.toolLabel(tool["name"] as? String ?? "", input: tool["input"] as? [String: Any])
            }

        case "user":
            status = "Thinking…"      // a tool finished; Claude is deciding what's next

        case "result":
            gotResult = true
            if o["is_error"] as? Bool == true {
                let msg = (o["result"] as? String) ?? (o["subtype"] as? String) ?? "Something went wrong."
                items.append(ChatItem(kind: .error, text: msg))
            } else if items.last?.kind != .assistant, let r = o["result"] as? String, !r.isEmpty {
                items.append(ChatItem(kind: .assistant, text: r))
            }
            if let sid = o["session_id"] as? String { sessionId = sid }

        default: break
        }
    }

    private func finished(code: Int32, reason: Process.TerminationReason) {
        isRunning = false
        status = nil
        process = nil
        if !gotResult && code != 0 && reason == .exit {
            let msg = stderrTail.split(separator: "\n").last.map(String.init) ?? "Claude Code exited (\(code))."
            items.append(ChatItem(kind: .error, text: msg))
        }
        // drop an empty assistant bubble (e.g. stopped before any text)
        if let last = items.last, last.kind == .assistant, last.text.isEmpty { items.removeLast() }
    }

    static func toolLabel(_ name: String, input: [String: Any]?) -> String {
        let file = (input?["file_path"] as? String).map { ($0 as NSString).lastPathComponent }
        switch name {
        case "Read": return "Reading \(file ?? "a file")…"
        case "Edit", "MultiEdit": return "Editing \(file ?? "a file")…"
        case "Write": return "Writing \(file ?? "a file")…"
        case "Bash": return (input?["description"] as? String).map { "\($0)…" } ?? "Running a command…"
        case "Grep", "Glob": return "Searching the project…"
        case "WebFetch", "WebSearch": return "Looking on the web…"
        case "Task", "Agent": return "Asking a helper…"
        case "TodoWrite": return "Planning…"
        default:
            if name.hasPrefix("mcp__") { return "Using \(name.split(separator: "_").dropFirst(2).first ?? "a tool")…" }
            return name.isEmpty ? "Working…" : "\(name)…"
        }
    }
}
