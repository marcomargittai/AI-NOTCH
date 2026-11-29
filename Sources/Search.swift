// Notcha — ⌘K: find a chat by name and talk to it, without opening Claude.
//
// Searches every chat the Claude app knows (not archived), plus the ones the notch is tracking.
// Like Claude's own ⌘K: empty shows the most recent chats; typing matches every word you type
// against the chat's name and project, best matches first (whole name, start of the name, start
// of a word, anywhere), recent first among equals. ↑↓ to move, ↩ to pick, esc to go back.

import SwiftUI

struct ChatHit: Identifiable, Equatable {
    let id: String              // Claude Code session id (what --resume takes)
    let hostId: String
    let title: String
    let cwd: String
    let at: Double              // last activity / last looked at (seconds since 1970)

    var headline: String { title.isEmpty ? "Untitled chat" : title }
    var project: String {
        if cwd.isEmpty || cwd.contains("/scratch-workspaces/") { return "No folder" }
        return (cwd as NSString).lastPathComponent
    }
}

final class ChatSearch: ObservableObject {
    static let shared = ChatSearch()

    @Published private(set) var isOpen = false
    @Published var query = "" { didSet { if query != oldValue { refilter() } } }
    @Published private(set) var results: [ChatHit] = []
    @Published var selected = 0

    private var all: [ChatHit] = []

    func open() {
        all = Self.collect()
        query = ""
        refilter()
        withAnimation(.easeOut(duration: 0.16)) { isOpen = true }
    }

    func close(refocus: Bool = true) {
        guard isOpen else { return }
        withAnimation(.easeOut(duration: 0.12)) { isOpen = false }
        if refocus { NotchController.shared.focusComposer() }
    }

    func toggle() { isOpen ? close() : open() }

    func move(_ d: Int) {
        guard !results.isEmpty else { return }
        selected = min(max(selected + d, 0), results.count - 1)
    }

    func pickSelected() {
        guard results.indices.contains(selected) else { return }
        pick(results[selected])
    }

    func pick(_ h: ChatHit) {
        let store = RunStore.shared
        var run = store.runs[h.id] ?? Run(id: h.id)
        if run.cwd.isEmpty { run.cwd = h.cwd }
        if run.title.isEmpty { run.title = h.title }
        if run.hostSession.isEmpty { run.hostSession = h.hostId }
        if run.startedAt == .distantPast { run.startedAt = Date(timeIntervalSince1970: h.at) }
        let chat = QuickChat.shared
        if chat.isRunning { return }                        // a reply is still coming in
        withAnimation(.spring(duration: 0.25)) { chat.choose(run) }
        store.markSeen(run)
        close(refocus: false)
        // show the chat: from the panel, open the big chat on it
        let n = NotchController.shared
        if n.currentMode == .expanded { n.openFull() } else { n.focusComposer() }
    }

    // MARK: finding

    /// Claude app chats plus tracked Claude Code chats, one entry per session, newest first.
    private static func collect() -> [ChatHit] {
        var byId: [String: ChatHit] = [:]
        for c in ClaudeAppSessions.allChats() {
            byId[c.cliId] = ChatHit(id: c.cliId, hostId: c.hostId, title: c.title, cwd: c.cwd, at: c.at)
        }
        for r in RunStore.shared.recentChats {
            let at = RunStore.lastTouched(r)
            if let old = byId[r.id] {
                byId[r.id] = ChatHit(id: r.id, hostId: old.hostId, title: old.title.isEmpty ? r.title : old.title,
                                     cwd: old.cwd.isEmpty ? r.cwd : old.cwd, at: max(old.at, at))
            } else {
                byId[r.id] = ChatHit(id: r.id, hostId: r.hostSession, title: r.title, cwd: r.cwd, at: at)
            }
        }
        return byId.values.sorted { $0.at > $1.at }
    }

    private func refilter() {
        let q = Self.fold(query).trimmingCharacters(in: .whitespaces)
        if q.isEmpty {
            results = Array(all.prefix(40))
        } else {
            let words = q.split(separator: " ").map(String.init)
            var scored: [(ChatHit, Int)] = []
            for h in all {
                if let s = Self.score(h, query: q, words: words) { scored.append((h, s)) }
            }
            if scored.isEmpty {                              // nothing word-by-word: letters in order ("nchsrch")
                let letters = q.replacingOccurrences(of: " ", with: "")
                for h in all where Self.inOrder(letters, in: Self.fold(h.headline)) { scored.append((h, 0)) }
            }
            results = scored.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.at > $1.0.at }.prefix(40).map(\.0)
        }
        selected = 0
    }

    private static func score(_ h: ChatHit, query q: String, words: [String]) -> Int? {
        let title = fold(h.headline), project = fold(h.project)
        var total = 0
        for w in words {
            if title.hasPrefix(w) { total += 30 }
            else if title.range(of: " " + w) != nil { total += 20 }
            else if title.contains(w) { total += 10 }
            else if project.contains(w) { total += 5 }
            else { return nil }                              // every word has to be somewhere
        }
        if title == q { total += 100 } else if title.hasPrefix(q) { total += 40 } else if title.contains(q) { total += 15 }
        return total
    }

    private static func inOrder(_ needle: String, in hay: String) -> Bool {
        var i = hay.startIndex
        for c in needle {
            guard let f = hay[i...].firstIndex(of: c) else { return false }
            i = hay.index(after: f)
        }
        return true
    }

    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "\n", with: " ")
    }
}

// MARK: - The view

struct ChatSearchView: View {
    @ObservedObject var search = ChatSearch.shared
    @ObservedObject var chat = QuickChat.shared
    @ObservedObject var store = RunStore.shared
    var maxRows = 7
    @FocusState private var focused: Bool
    @State private var hovered: String?

    private let rowHeight: CGFloat = 40

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.45))
                TextField("", text: $search.query, prompt: Text("Search chats").foregroundColor(.white.opacity(0.3)))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.white)
                    .focused($focused)
                Text("esc").font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.25))
            }
            .padding(.horizontal, 12)
            .frame(height: 38)

            Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)

            if search.results.isEmpty {
                Text(search.query.isEmpty ? "No chats yet" : "No chats match “\(search.query)”")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.35))
                    .frame(maxWidth: .infinity).frame(height: 56)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(search.results.enumerated()), id: \.element.id) { i, h in
                                row(h, index: i).id(h.id)
                            }
                        }
                        .padding(6)
                    }
                    .frame(height: CGFloat(min(search.results.count, maxRows)) * (rowHeight + 2) + 10)
                    .onChange(of: search.selected) { _, i in
                        guard search.results.indices.contains(i) else { return }
                        proxy.scrollTo(search.results[i].id)
                    }
                    .onChange(of: search.query) { _, _ in
                        if let f = search.results.first { proxy.scrollTo(f.id, anchor: .top) }
                    }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 1))
        .onAppear { DispatchQueue.main.async { focused = true } }
    }

    private func row(_ h: ChatHit, index i: Int) -> some View {
        let isSel = i == search.selected
        let live = store.runs[h.id]
        return HStack(spacing: 10) {
            ZStack {
                if live?.state == .running { RunningIndicator(size: 12) }
                else if live?.needsYou == true {
                    Image(systemName: "ellipsis.bubble.fill").font(.system(size: 10)).foregroundStyle(Color(nsColor: .needsYou))
                } else {
                    Image(systemName: "bubble.left").font(.system(size: 10)).foregroundStyle(.white.opacity(0.35))
                }
            }
            .frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(h.headline).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                Text("\(h.project) · \(Self.ago(h.at))").font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.4))
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            if chat.target?.id == h.id {
                Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white.opacity(0.5))
            } else if isSel {
                Text("↩").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.4))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: rowHeight)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(Color.white.opacity(isSel ? 0.1 : (hovered == h.id ? 0.05 : 0))))
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hovered = h.id } else if hovered == h.id { hovered = nil }
        }
        .onTapGesture { search.pick(h) }
    }

    static func ago(_ t: Double) -> String {
        let s = Date().timeIntervalSince1970 - t
        if t <= 0 { return "earlier" }
        if s < 60 { return "just now" }
        if s < 3600 { return "\(Int(s / 60)) min ago" }
        if s < 86400 { return "\(Int(s / 3600)) h ago" }
        if s < 7 * 86400 { let d = Int(s / 86400); return d == 1 ? "yesterday" : "\(d) days ago" }
        let f = DateFormatter(); f.dateFormat = "d MMM"
        return f.string(from: Date(timeIntervalSince1970: t))
    }
}
