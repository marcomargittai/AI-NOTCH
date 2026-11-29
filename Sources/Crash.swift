// Notcha — staying up, and hearing about it when it didn't.
//
// Watchdog: the app runs as a launchd job with KeepAlive on failure, so a crash restarts it
// within a couple of seconds, while quitting it from the menu (a clean exit) keeps it quit.
// CrashReporter: on the next start, the newest crash report from macOS is summarised and the
// panel offers to open a pre-filled GitHub issue. Nothing is sent unless you click Report.

import AppKit

// MARK: - Watchdog

enum Watchdog {
    static let label = "com.marco.ainotch"
    private static var uid: String { String(getuid()) }
    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    /// Started by launchd (then a crash gets us restarted).
    static var underLaunchd: Bool { ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == label }

    /// Debug runs and test switches run the app directly, without the watchdog.
    private static var skip: Bool {
        let env = ProcessInfo.processInfo.environment
        let args = CommandLine.arguments
        return env["NOTCHA_DEBUG"] != nil || env["AI_NOTCH_DEBUG"] != nil || env["CLAUDE_RUNS_DEBUG"] != nil
            || args.contains("--no-watchdog") || args.contains("--demo-alert") || args.contains("--open")
            || args.contains(where: { $0.hasPrefix("--simulate-notch") })
    }

    /// Opened normally (Finder, login, `open`): hand over to launchd and return true, meaning
    /// this copy should quit because the supervised one is starting.
    static func handOff() -> Bool {
        guard !skip, !underLaunchd, let exe = Bundle.main.executablePath else { return false }
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [exe],
            "RunAtLoad": false,                              // starting at login stays the login item's job
            "KeepAlive": ["SuccessfulExit": false],          // restart after a crash, not after Quit
            "ThrottleInterval": 2,
            "ProcessType": "Interactive",
            "LimitLoadToSessionType": "Aqua",
        ]
        do {
            try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: plistURL)
        } catch { return false }
        launchctl(["bootout", "gui/\(uid)/\(label)"])
        guard launchctl(["bootstrap", "gui/\(uid)", plistURL.path]) == 0 else { return false }
        return launchctl(["kickstart", "gui/\(uid)/\(label)"]) == 0
    }

    /// Crashing again and again right after starting: stop the restart loop (a clean exit
    /// tells launchd to leave it). Returns true if this copy should quit.
    /// The previous run ended without a clean quit (a crash, or a kill).
    private(set) static var crashedLastTime = false

    static func inCrashLoop() -> Bool {
        let d = UserDefaults.standard
        crashedLastTime = d.object(forKey: "cleanExit") as? Bool == false
        d.set(false, forKey: "cleanExit")                    // set back to true when quitting normally
        guard underLaunchd, crashedLastTime else { d.removeObject(forKey: "crashRestarts"); return false }
        let now = Date().timeIntervalSince1970
        var restarts = (d.array(forKey: "crashRestarts") as? [Double] ?? []).filter { now - $0 < 90 }
        restarts.append(now)
        d.set(restarts, forKey: "crashRestarts")
        return restarts.count >= 4                            // 4 crashes in 90 s: give up until next open
    }

    static func markCleanExit() { UserDefaults.standard.set(true, forKey: "cleanExit") }

    @discardableResult
    private static func launchctl(_ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }
}

// MARK: - Crash reports

final class CrashReporter: ObservableObject {
    static let shared = CrashReporter()
    static let repo = "https://github.com/marcomargittai/Notcha"

    /// The crash to offer reporting for (nil = nothing new).
    @Published private(set) var pending: URL?

    private let seenKey = "crashReportsSeenUntil"
    private var reportsDir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
    }

    /// Looks for a crash report newer than the last one we told you about.
    func check() {
        let d = UserDefaults.standard
        guard let seen = d.object(forKey: seenKey) as? Date else {
            d.set(Date(), forKey: seenKey)                    // first run: older crashes aren't news
            return
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: reportsDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let ours = files.filter {
            let n = $0.lastPathComponent
            return (n.hasPrefix("Notcha-") || n.hasPrefix("AINotch-") || n.hasPrefix("ClaudeRuns-")) && n.hasSuffix(".ips")
        }
        func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
        guard let newest = ours.max(by: { date($0) < date($1) }), date(newest) > seen else { return }
        pending = newest
    }

    func dismiss() {
        pending = nil
        UserDefaults.standard.set(Date(), forKey: seenKey)
    }

    /// Opens a pre-filled GitHub issue with the crash summary (no personal data, no file paths).
    func report() {
        guard let u = pending else { return }
        let (title, body) = Self.summary(of: u)
        var c = URLComponents(string: Self.repo + "/issues/new")!
        c.queryItems = [URLQueryItem(name: "title", value: title), URLQueryItem(name: "body", value: body),
                        URLQueryItem(name: "labels", value: "crash")]
        if let url = c.url { NSWorkspace.shared.open(url) }
        dismiss()
    }

    /// Title and markdown body from a macOS .ips crash report: what went wrong and where.
    static func summary(of url: URL) -> (String, String) {
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let nl = text.firstIndex(of: "\n"),
              let header = try? JSONSerialization.jsonObject(with: Data(text[..<nl].utf8)) as? [String: Any],
              let body = try? JSONSerialization.jsonObject(with: Data(text[text.index(after: nl)...].utf8)) as? [String: Any]
        else { return ("Crash", "Notcha crashed, but the report couldn't be read.") }

        let version = header["app_version"] as? String ?? "?"
        let os = header["os_version"] as? String ?? "?"
        let exc = body["exception"] as? [String: Any]
        let kind = [exc?["type"] as? String, exc?["signal"] as? String].compactMap { $0 }.joined(separator: " / ")
        // abort messages, e.g. "Could not cast value of type …"
        let asi = (body["asi"] as? [String: [String]])?.values.flatMap { $0 }
            .map { $0.replacingOccurrences(of: NSHomeDirectory(), with: "~") } ?? []

        let images = (body["usedImages"] as? [[String: Any]]) ?? []
        let threads = (body["threads"] as? [[String: Any]]) ?? []
        let crashed = threads.first { $0["triggered"] as? Bool == true }
        let frames = (crashed?["frames"] as? [[String: Any]]) ?? []
        var lines: [String] = []
        var culprit: String?
        for f in frames.prefix(24) {
            let img = (f["imageIndex"] as? Int).flatMap { $0 < images.count ? images[$0]["name"] as? String : nil } ?? "?"
            let sym = (f["symbol"] as? String) ?? "?"
            lines.append("\(img)  \(sym)")
            if culprit == nil, img == "Notcha" || img == "AINotch" || img == "SwiftUI" || img == "AppKit",
               !sym.hasPrefix("swift::"), !sym.contains("fatalError") {
                culprit = String(sym.prefix(90))
            }
        }
        let title = "Crash: \(kind.isEmpty ? "unknown" : kind)\(culprit.map { " in \($0)" } ?? "")"
        var md = """
        Notcha crashed and restarted.

        - Version: \(version)
        - macOS: \(os)
        - Exception: \(kind.isEmpty ? "?" : kind)

        """
        if !asi.isEmpty { md += "\n**Message**\n```\n\(asi.prefix(4).joined(separator: "\n"))\n```\n" }
        md += "\n**Crashed thread**\n```\n\(lines.joined(separator: "\n"))\n```\n"
        md += "\n_What were you doing when it happened? (optional)_\n"
        if md.count > 6000 { md = String(md.prefix(6000)) + "\n…\n```" }
        return (title, md)
    }
}

// MARK: - Debug hooks (only with `defaults write com.marco.clauderuns debugHooks -bool true`)

/// Lets a developer drive the notch from the shell and measure its animation frames:
///   notifyutil-style distributed notifications: com.marco.ainotch.debug.{toggle,full,crash}
/// Frame log: ~/.claude/menubar/frames.log (one line per open/close: frames, slow frames, worst).
enum DebugHooks {
    static var on: Bool { UserDefaults.standard.bool(forKey: "debugHooks") }

    static func install() {
        guard on else { return }
        let c = DistributedNotificationCenter.default()
        c.addObserver(forName: .init("com.marco.ainotch.debug.toggle"), object: nil, queue: .main) { _ in
            NotchController.shared.toggle()
        }
        c.addObserver(forName: .init("com.marco.ainotch.debug.full"), object: nil, queue: .main) { _ in
            NotchController.shared.debugToggleFull()
        }
        c.addObserver(forName: .init("com.marco.ainotch.debug.crash"), object: nil, queue: .main) { _ in
            let a: [Int] = []
            _ = a[Int(Date().timeIntervalSince1970) % 2 + 1]     // a real crash, for testing the reporter
        }
    }
}

/// Measures frame pacing for a moment after each transition (debug hooks only).
final class FrameMeter: NSObject {
    static let shared = FrameMeter()
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var until: CFTimeInterval = 0
    private var label = ""
    private var deltas: [Double] = []
    private var stamps: [Double] = []      // ms since start, per frame
    private var start: CFTimeInterval = 0
    private var marks: [String] = []

    /// Note how long a step took (shown next to the frame log line).
    func mark(_ what: String, _ ms: Double) { if DebugHooks.on, ms > 1 { marks.append(String(format: "%@ %.0fms", what, ms)) } }

    func measure(_ what: String, on view: NSView?, seconds: Double = 0.7) {
        guard DebugHooks.on, let view else { return }
        finish()
        label = what
        deltas = []
        stamps = []
        start = CACurrentMediaTime()
        last = 0
        until = CACurrentMediaTime() + seconds
        let l = view.displayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = l.timestamp
        if last > 0 { deltas.append((now - last) * 1000); stamps.append((now - start) * 1000) }
        last = now
        if CACurrentMediaTime() > until { finish() }
    }

    private func finish() {
        guard let l = link else { return }
        l.invalidate(); link = nil
        guard !deltas.isEmpty else { return }
        let expected = deltas.sorted()[deltas.count / 4]          // the display's normal frame time
        let slow = deltas.filter { $0 > expected * 1.5 }
        let at = zip(deltas, stamps).filter { $0.0 > expected * 1.5 }.map { String(format: "%.0f@%.0f", $0.0, $0.1) }
        let line = String(format: "%@  frames %d  slow %d  worst %.1f ms  normal %.1f ms  [%@]  %@\n",
                          label, deltas.count, slow.count, deltas.max() ?? 0, expected,
                          at.joined(separator: " "), marks.joined(separator: ", "))
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/menubar/frames.log")
        marks = []
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { try? line.write(to: url, atomically: true, encoding: .utf8) }
    }
}
