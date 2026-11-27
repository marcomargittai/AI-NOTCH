// Claude Runs — the notch: one black shape that morphs between
//   hidden   → tucked inside the notch
//   compact  → a small wing on the right: ring with the running count, red dot for finished
//   alert    → grows down briefly: "✓ <chat> finished"
//   expanded → grows into the panel: your chats + an "Ask Claude…" box
//
// All sizes come from the screen's real notch (or a virtual one on Macs without a notch),
// so every MacBook shape uses the same code path.

import SwiftUI
import AppKit
import Combine
import Carbon

// MARK: - Geometry

struct NotchGeometry: Equatable {
    var screen: NSRect        // full screen frame (global)
    var notch: NSRect         // the notch (global, flush with the top); width 0 when there is none
    var hasNotch: Bool
    var fullScreen = false    // a full-screen app: the strip around the notch is solid black

    /// Test switch: `defaults write com.marco.clauderuns simulateNotch none|small|large`
    /// or launch with `--simulate-notch=none|small|large`.
    static var simulated: String? {
        if let a = CommandLine.arguments.first(where: { $0.hasPrefix("--simulate-notch=") }) {
            return String(a.dropFirst("--simulate-notch=".count))
        }
        return UserDefaults.standard.string(forKey: "simulateNotch")
    }

    static func current() -> NotchGeometry? {
        let sim = simulated
        if sim == nil || sim == "real",
           let s = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 && $0.auxiliaryTopLeftArea != nil }),
           let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            let f = s.frame
            // widths don't depend on the coordinate system the areas are reported in
            let left = f.minX + l.width, right = f.maxX - r.width
            let h = s.safeAreaInsets.top
            return NotchGeometry(screen: f, notch: NSRect(x: left, y: f.maxY - h, width: right - left, height: h),
                                 hasNotch: true, fullScreen: FullScreenSpaces.isFullScreen(s))
        }
        guard let s = NSScreen.main ?? NSScreen.screens.first else { return nil }
        let f = s.frame
        switch sim {
        case "small":
            return NotchGeometry(screen: f, notch: NSRect(x: f.midX - 80, y: f.maxY - 32, width: 160, height: 32), hasNotch: true)
        case "large":
            return NotchGeometry(screen: f, notch: NSRect(x: f.midX - 120, y: f.maxY - 38, width: 240, height: 38), hasNotch: true)
        default:
            // no notch: a virtual one in the middle of the menu bar
            let h = max(NSStatusBar.system.thickness, f.maxY - s.visibleFrame.maxY, 24)
            return NotchGeometry(screen: f, notch: NSRect(x: f.midX, y: f.maxY - h, width: 0, height: h), hasNotch: false)
        }
    }
}

// MARK: - Shape

/// Flush with the top edge, rounded at the bottom, with small inverted "ears" that blend
/// it into what's above. `earY` moves the ears down: in a full-screen app the black strip
/// around the notch is part of the background, so the panel should flow out of that strip
/// (ears at its bottom edge) rather than out of the screen edge.
struct NotchShape: Shape {
    var bottomRadius: CGFloat
    var earRadius: CGFloat
    var earY: CGFloat = 0

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat> {
        get { AnimatablePair(AnimatablePair(bottomRadius, earRadius), earY) }
        set { bottomRadius = newValue.first.first; earRadius = newValue.first.second; earY = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        let y0 = r.minY + max(0, min(earY, r.height / 2))
        let e = max(0, min(earRadius, r.width / 4, (r.maxY - y0) / 2))
        let b = max(0, min(bottomRadius, r.maxY - y0 - e, (r.width - 2 * e) / 2))
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX, y: y0))
        p.addQuadCurve(to: CGPoint(x: r.minX + e, y: y0 + e), control: CGPoint(x: r.minX + e, y: y0))
        p.addLine(to: CGPoint(x: r.minX + e, y: r.maxY - b))
        p.addQuadCurve(to: CGPoint(x: r.minX + e + b, y: r.maxY), control: CGPoint(x: r.minX + e, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - e - b, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - e, y: r.maxY - b), control: CGPoint(x: r.maxX - e, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - e, y: y0 + e))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: y0), control: CGPoint(x: r.maxX - e, y: y0))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Model

struct AlertInfo: Equatable {
    var run: Run
    var kind: AlertKind
    static func == (a: AlertInfo, b: AlertInfo) -> Bool { a.run.id == b.run.id && a.kind == b.kind }
}

enum NotchMode: Equatable { case hidden, compact, alert(AlertInfo), expanded }

final class NotchModel: ObservableObject {
    @Published var mode: NotchMode = .hidden
    @Published var canvas: CGSize = .zero          // window size
    @Published var shape: CGRect = .zero           // animated shape, window coords (top-left origin)
    @Published var content: CGRect = .zero         // where the content for the current mode lays out
    @Published var bottomRadius: CGFloat = 8
    @Published var earRadius: CGFloat = 0
    @Published var earY: CGFloat = 0
    @Published var geo: NotchGeometry?
    @Published var panelHeight: CGFloat = 120      // measured height of the expanded panel
    @Published var focusToken = 0                  // bump to focus the composer
    @Published var contentShown = false
}

// MARK: - Window

/// Clicks work on the very first try, even while another app is in front
/// (by default the first click on an inactive window is swallowed).
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    /// macOS would push the window below the menu bar; it belongs on top of it.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

// MARK: - Controller

final class NotchController {
    static let shared = NotchController()

    let model = NotchModel()
    private let store = RunStore.shared
    private let chat = QuickChat.shared
    private var panel: NotchPanel?
    private var canvasRect: NSRect = .zero          // window frame (global)
    private var shapeGlobal: NSRect = .zero         // current shape target (global)
    private var generation = 0
    private var bag = Set<AnyCancellable>()
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var alertQueue: [AlertInfo] = []
    private var alertWork: DispatchWorkItem?
    private var hoveringAlert = false

    var isExpanded: Bool { state == .expanded }

    // sizes
    private let panelWidth: CGFloat = 480
    private let alertWidth: CGFloat = 380
    private let alertBody: CGFloat = 54
    /// Motion vocabulary. Growing is quick with a hint of overshoot (it feels alive),
    /// shrinking is decisive with no bounce, content comes into focus a beat after the shape.
    private enum Motion {
        static let grow = Animation.spring(response: 0.34, dampingFraction: 0.76)
        static let shrink = Animation.spring(response: 0.28, dampingFraction: 0.96)
        static let resize = Animation.spring(response: 0.3, dampingFraction: 0.9)
        static let breathe = Animation.spring(response: 0.3, dampingFraction: 0.7)
        static let contentIn = Animation.spring(response: 0.3, dampingFraction: 0.92)
        static let contentOut = Animation.easeIn(duration: 0.08)
        static let contentDelayGrow = 0.07
        static let contentOutDuration = 0.08
        static let contentDelayShrink = 0.14
    }

    /// The mode we're heading to (the view's `model.mode` can lag behind while content fades out).
    private var state: NotchMode = .hidden
    private var modeGeneration = 0

    func start() {
        store.onAlert = { [weak self] run, kind in self?.showAlert(AlertInfo(run: run, kind: kind)) }
        store.isPanelOpen = { [weak self] in self?.isExpanded == true }
        store.onOpenQuickChat = { [weak self] in self?.expand() }

        Publishers.Merge(store.objectWillChange.map { _ in () }, chat.objectWillChange.map { _ in () })
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.refresh() } }
            .store(in: &bag)
        model.$panelHeight.removeDuplicates()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.panelHeightChanged() } }
            .store(in: &bag)
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.screenChanged()
        }
        if let g = NotchGeometry.current() {
            model.geo = g
            if !wantsCompact { goHidden(g) }
        }
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        refresh()
    }

    // MARK: rects (global)

    private func wingWidth() -> CGFloat {
        let running = !store.running.isEmpty || chat.isRunning
        let unseen = store.unseenCount > 0
        var w: CGFloat = 12
        if running { w += 18 }
        if running && unseen { w += 8 }
        if unseen { w += 12 }
        return w + 12
    }

    private func compactRect(_ g: NotchGeometry) -> NSRect {
        let ear: CGFloat = 4
        if g.hasNotch {
            return NSRect(x: g.notch.minX - ear, y: g.notch.minY,
                          width: g.notch.width + wingWidth() + ear * 2, height: g.notch.height)
        }
        let w = wingWidth() + 8
        return NSRect(x: g.notch.midX - w / 2 - ear, y: g.notch.minY, width: w + ear * 2, height: g.notch.height)
    }

    private func hiddenRect(_ g: NotchGeometry) -> NSRect {
        NSRect(x: g.notch.midX - g.notch.width / 2, y: g.notch.minY, width: g.notch.width, height: g.notch.height)
    }

    private func alertRect(_ g: NotchGeometry) -> NSRect {
        let w = max(alertWidth, g.notch.width + 160) + 16
        let h = g.notch.height + alertBody
        return clamp(NSRect(x: g.notch.midX - w / 2, y: g.notch.maxY - h, width: w, height: h), g)
    }

    /// Where the panel's ears sit: under the black strip in full screen, else at the top edge.
    private func stripEarY(_ g: NotchGeometry) -> CGFloat { g.hasNotch && g.fullScreen ? g.notch.height : 0 }

    private func expandedWidth(_ g: NotchGeometry) -> CGFloat { max(panelWidth, g.notch.width + 220) + 16 }

    private func expandedRect(_ g: NotchGeometry) -> NSRect {
        let w = expandedWidth(g)
        let h = min(model.panelHeight, maxPanelHeight(g))
        return clamp(NSRect(x: g.notch.midX - w / 2, y: g.notch.maxY - h, width: w, height: h), g)
    }

    private func maxPanelHeight(_ g: NotchGeometry) -> CGFloat { min(640, g.screen.height * 0.8) }

    /// The window while expanded: the panel plus room below it to catch "click outside".
    private func bigCanvas(_ g: NotchGeometry) -> NSRect {
        let w = expandedWidth(g) + 40
        let h = maxPanelHeight(g) + 20
        return clamp(NSRect(x: g.notch.midX - w / 2, y: g.notch.maxY - h, width: w, height: h), g)
    }

    private func clamp(_ r: NSRect, _ g: NotchGeometry) -> NSRect {
        var r = r
        r.origin.x = min(max(r.minX, g.screen.minX), g.screen.maxX - r.width)
        return r
    }

    private func local(_ r: NSRect) -> CGRect {
        CGRect(x: r.minX - canvasRect.minX, y: canvasRect.maxY - r.maxY, width: r.width, height: r.height)
    }

    // MARK: state

    private var wantsCompact: Bool { !store.running.isEmpty || store.unseenCount > 0 || chat.isRunning }

    func refresh() {
        guard let g = NotchGeometry.current() else { return }
        if model.geo != g { model.geo = g }
        switch state {
        case .expanded, .alert: return
        case .hidden: if wantsCompact { goCompact(g) }
        case .compact:
            if !wantsCompact { goHidden(g) }
            else if compactRect(g) != shapeGlobal { goCompact(g) }   // wing width changed
        }
    }

    private func screenChanged() {
        guard let g = NotchGeometry.current() else { return }
        model.geo = g
        // re-place without animation
        generation += 1
        switch state {
        case .hidden: place(canvas: idleCanvas(g), shape: hiddenRect(g), animated: false)
        case .compact: place(canvas: compactRect(g), shape: compactRect(g), animated: false)
        case .alert: place(canvas: alertRect(g), shape: alertRect(g), animated: false)
        case .expanded: place(canvas: bigCanvas(g), shape: expandedRect(g), animated: false)
        }
    }

    private func goCompact(_ g: NotchGeometry) {
        go(.compact, to: compactRect(g), finalCanvas: compactRect(g), bottom: 10, ear: 4)
    }

    /// Idle: the window stays as an invisible stand-in for the notch (black on the black
    /// hardware notch), so clicking the notch opens the panel. Without a notch it is a
    /// transparent hit area in the middle of the menu bar.
    private func idleCanvas(_ g: NotchGeometry) -> NSRect {
        g.hasNotch ? g.notch : NSRect(x: g.notch.midX - 70, y: g.notch.minY, width: 140, height: g.notch.height)
    }

    private func goHidden(_ g: NotchGeometry) {
        peeking = false
        go(.hidden, to: hiddenRect(g), finalCanvas: idleCanvas(g), bottom: 8, ear: 0)
    }

    private var peeking = false

    /// Hovering the idle notch: it "breathes" a little to show it can be clicked.
    func peek(_ on: Bool) {
        guard state == .hidden, on != peeking, let g = NotchGeometry.current() else { return }
        peeking = on
        let base = hiddenRect(g)
        let grown = g.hasNotch ? base.insetBy(dx: -6, dy: 0).offsetBy(dx: 0, dy: -4).union(base)
                               : NSRect(x: base.midX - 22, y: base.maxY - 6, width: 44, height: 6)
        if on {
            morph(to: grown, finalCanvas: idleCanvas(g).union(grown), bottom: 10, ear: 3, animation: Motion.breathe)
        } else {
            morph(to: base, finalCanvas: idleCanvas(g), bottom: 8, ear: 0, animation: Motion.breathe)
        }
    }

    func expand() {
        guard let g = NotchGeometry.current() else { return }
        alertWork?.cancel()
        alertQueue.removeAll()
        model.geo = g
        guard state != .expanded else { focusComposer(); return }
        go(.expanded, to: expandedRect(g), finalCanvas: bigCanvas(g), bottom: 22, ear: 12, earY: stripEarY(g))
        panel?.makeKey()
        model.focusToken += 1
        installDismissMonitors()
        for r in store.finished where r.isQuickChat { store.markSeen(r) }
    }

    func collapse() {
        guard state == .expanded, let g = NotchGeometry.current() else { return }
        removeDismissMonitors()
        panel?.resignKey()
        if wantsCompact { goCompact(g) } else { goHidden(g) }
    }

    func toggle() { isExpanded ? collapse() : expand() }

    func focusComposer() {
        panel?.makeKey()
        model.focusToken += 1
    }

    private func panelHeightChanged() {
        guard state == .expanded, let g = NotchGeometry.current() else { return }
        go(.expanded, to: expandedRect(g), finalCanvas: bigCanvas(g), bottom: 22, ear: 12, earY: stripEarY(g))
    }

    /// Click on the red dot: go straight to the oldest finished chat you haven't seen.
    func jumpToNextFinished() {
        guard let next = store.finished.last else { return }   // `finished` is newest first
        store.open(next)
    }

    // MARK: alerts

    func showAlert(_ a: AlertInfo) {
        guard state != .expanded else { return }          // the open panel already shows it
        if case .alert = state { alertQueue.append(a); return }
        presentAlert(a)
    }

    private func presentAlert(_ a: AlertInfo) {
        guard let g = NotchGeometry.current() else { return }
        go(.alert(a), to: alertRect(g), finalCanvas: alertRect(g), bottom: 18, ear: 10, earY: stripEarY(g))
        scheduleAlertEnd(after: a.kind == .waiting ? 7 : 4.5)
    }

    private func scheduleAlertEnd(after s: TimeInterval) {
        alertWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, !self.hoveringAlert else { return }
            self.endAlert()
        }
        alertWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: w)
    }

    func alertHover(_ h: Bool) {
        hoveringAlert = h
        if h { alertWork?.cancel() } else { scheduleAlertEnd(after: 2) }
    }

    func endAlert() {
        guard case .alert = state else { return }
        hoveringAlert = false
        if !alertQueue.isEmpty { presentAlert(alertQueue.removeFirst()); return }
        guard let g = NotchGeometry.current() else { return }
        if wantsCompact { goCompact(g) } else { goHidden(g) }
    }

    func alertTapped(_ a: AlertInfo) {
        alertQueue.removeAll()
        endAlert()
        store.open(a.run)
    }

    // MARK: morphing

    private func ensurePanel() -> NotchPanel {
        if let p = panel { return p }
        let p = NotchPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        p.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isMovable = false
        p.becomesKeyOnlyIfNeeded = false
        p.contentView = FirstClickHostingView(rootView: NotchRootView(model: model).environment(\.colorScheme, .dark))
        panel = p
        return p
    }

    private func setCanvas(_ r: NSRect) {
        canvasRect = r
        model.canvas = r.size
        ensurePanel().setFrame(r, display: true)
    }

    private func place(canvas: NSRect, shape: NSRect, animated: Bool) {
        setCanvas(canvas)
        shapeGlobal = shape
        model.shape = local(shape)
        model.content = local(shape)
        ensurePanel().orderFrontRegardless()
    }

    /// Animate the shape to `target`. The window first grows to fit both the old and the
    /// new shape, and shrinks to `finalCanvas` once the animation is over.
    /// The choreographer: every change of mode goes through here.
    ///   growing  → content hides instantly, the shape springs open, content comes into focus right after
    ///   shrinking → content fades out first, then the shape tucks away without bounce
    ///   same mode → only the shape adjusts (e.g. the panel gets taller)
    private func go(_ mode: NotchMode, to target: NSRect, finalCanvas: NSRect?, bottom: CGFloat, ear: CGFloat,
                    earY: CGFloat = 0, completion: (() -> Void)? = nil) {
        if mode == state && mode == model.mode {
            morph(to: target, finalCanvas: finalCanvas, bottom: bottom, ear: ear, earY: earY,
                  animation: Motion.resize, completion: completion)
            return
        }
        state = mode
        modeGeneration += 1
        let gen = modeGeneration
        let from = shapeGlobal
        let growing = from == .zero || target.width * target.height > from.width * from.height + 1

        if growing || model.mode == .hidden {
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { model.contentShown = false; model.mode = mode }
            morph(to: target, finalCanvas: finalCanvas, bottom: bottom, ear: ear, earY: earY,
                  animation: Motion.grow, completion: completion)
            DispatchQueue.main.asyncAfter(deadline: .now() + Motion.contentDelayGrow) { [weak self] in
                guard let self, self.modeGeneration == gen else { return }
                withAnimation(Motion.contentIn) { self.model.contentShown = true }
            }
        } else {
            withAnimation(Motion.contentOut) { model.contentShown = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + Motion.contentOutDuration) { [weak self] in
                guard let self, self.modeGeneration == gen else { return }
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { self.model.mode = mode }
                self.morph(to: target, finalCanvas: finalCanvas, bottom: bottom, ear: ear, earY: earY,
                           animation: Motion.shrink, completion: completion)
                DispatchQueue.main.asyncAfter(deadline: .now() + Motion.contentDelayShrink) { [weak self] in
                    guard let self, self.modeGeneration == gen else { return }
                    withAnimation(Motion.contentIn) { self.model.contentShown = true }
                }
            }
        }
    }

    private func morph(to target: NSRect, finalCanvas: NSRect?, bottom: CGFloat, ear: CGFloat, earY: CGFloat = 0,
                       animation: Animation, completion: (() -> Void)? = nil) {
        let p = ensurePanel()
        let wasVisible = p.isVisible
        var from = shapeGlobal
        if !wasVisible || from == .zero, let g = model.geo { from = hiddenRect(g) }

        let union = canvasRect.union(from).union(target).union(finalCanvas ?? target)
        let needed = wasVisible ? union : from.union(target).union(finalCanvas ?? target)
        if needed != canvasRect {
            setCanvas(needed)
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) {
                model.shape = local(from)
            }
        }
        if !wasVisible { p.orderFrontRegardless() }

        shapeGlobal = target
        model.content = local(target)
        withAnimation(animation) {
            model.shape = local(target)
            model.bottomRadius = bottom
            model.earRadius = ear
            model.earY = earY
        }

        generation += 1
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, self.generation == gen else { return }
            if let fc = finalCanvas, fc != self.canvasRect {
                self.setCanvas(fc)
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) {
                    self.model.shape = self.local(target)
                    self.model.content = self.local(target)
                }
            }
            completion?()
        }
    }

    // MARK: dismissal

    private func installDismissMonitors() {
        removeDismissMonitors()
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            self?.collapse()
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { [weak self] e in
            if e.keyCode == 53 { self?.collapse(); return nil }                         // Esc
            if e.modifierFlags.contains(.command), e.charactersIgnoringModifiers == "n" {  // ⌘N
                self?.chat.newChat(); self?.model.focusToken += 1; return nil
            }
            return e
        }) { monitors.append(m) }
        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier != ownBundleID { self?.collapse() }
        })
        observers.append(nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.collapse()
        })
    }

    private func removeDismissMonitors() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
    }
}

// MARK: - Root view

struct NotchRootView: View {
    @ObservedObject var model: NotchModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            if model.mode == .hidden {
                // idle: clicking the notch (or the middle of the menu bar) opens the panel
                Color.black.opacity(0.02)
                    .contentShape(Rectangle())
                    .onTapGesture { NotchController.shared.expand() }
                    .onHover { NotchController.shared.peek($0) }
                    .help("Claude · ⌃⌥Space")
            }
            if model.mode == .expanded {
                // empty area around the open panel: a click here closes it
                Color.black.opacity(0.02)
                    .contentShape(Rectangle())
                    .onTapGesture { NotchController.shared.collapse() }
            }

            NotchShape(bottomRadius: model.bottomRadius, earRadius: model.earRadius, earY: model.earY)
                .fill(Color.black)
                .frame(width: model.shape.width, height: model.shape.height)
                .offset(x: model.shape.minX, y: model.shape.minY)

            content
                .frame(width: model.content.width, height: model.content.height, alignment: .top)
                .opacity(model.contentShown ? 1 : 0)
                .blur(radius: model.contentShown ? 0 : 5)
                .scaleEffect(model.contentShown ? 1 : 0.96, anchor: .top)
                .mask(alignment: .topLeading) {
                    NotchShape(bottomRadius: model.bottomRadius, earRadius: model.earRadius, earY: model.earY)
                        .frame(width: model.shape.width, height: model.shape.height)
                        .offset(x: model.shape.minX - model.content.minX, y: model.shape.minY - model.content.minY)
                }
                .offset(x: model.content.minX, y: model.content.minY)
        }
        .frame(width: model.canvas.width, height: model.canvas.height, alignment: .topLeading)
    }

    @ViewBuilder private var content: some View {
        if let g = model.geo {
            switch model.mode {
            case .hidden:
                Color.clear
            case .compact:
                CompactView(geo: g, earInset: 4)
            case .alert(let a):
                AlertView(alert: a, geo: g)
            case .expanded:
                PanelView(model: model, geo: g)
            }
        }
    }
}

// MARK: - Compact wing

struct CompactView: View {
    @ObservedObject var store = RunStore.shared
    @ObservedObject var chat = QuickChat.shared
    let geo: NotchGeometry
    let earInset: CGFloat
    @State private var hover = false

    var body: some View {
        let running = store.running.count + (chat.isRunning && !store.running.contains { $0.isQuickChat } ? 1 : 0)
        HStack(spacing: 0) {
            if geo.hasNotch { Color.clear.frame(width: earInset + geo.notch.width) }
            HStack(spacing: 8) {
                if running > 0 {
                    RingCount(count: running, waiting: store.isWaiting)
                        .contentShape(Rectangle())
                        .onTapGesture { NotchController.shared.expand() }
                        .help("Show your chats")
                }
                if store.unseenCount > 0 {
                    Circle().fill(Color(nsColor: .systemRed))
                        .frame(width: 8, height: 8)
                        .frame(width: 20, height: 22)
                        .contentShape(Rectangle())
                        .onTapGesture { NotchController.shared.jumpToNextFinished() }
                        .help(store.unseenCount == 1 ? "Open the finished chat" : "Open the next finished chat")
                }
            }
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { NotchController.shared.expand() }
        .brightness(hover ? 0.12 : 0)
        .onHover { hover = $0 }
        .animation(.spring(duration: 0.3), value: running)
        .animation(.spring(duration: 0.3), value: store.unseenCount)
    }
}

/// Spinning ring with the number of running chats inside.
struct RingCount: View {
    let count: Int
    var waiting = false
    @State private var spin = false

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.18), lineWidth: 1.6)
            Circle().trim(from: 0, to: 0.3)
                .stroke(waiting ? Color.pink : Color.white, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                .rotationEffect(.degrees(spin ? 360 : 0))
                .animation(.linear(duration: 1.1).repeatForever(autoreverses: false), value: spin)
            Text("\(count)")
                .font(.system(size: count > 9 ? 8 : 9.5, weight: .bold).monospacedDigit())
                .foregroundStyle(waiting ? Color.pink : Color.white)
                .contentTransition(.numericText())
        }
        .frame(width: 18, height: 18)
        .onAppear { spin = true }
    }
}

/// Small spinner without a number (rows, status lines).
struct SpinnerRing: View {
    var color: Color = .white
    var size: CGFloat = 12
    @State private var spin = false
    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.2), lineWidth: 1.5)
            Circle().trim(from: 0, to: 0.3)
                .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .rotationEffect(.degrees(spin ? 360 : 0))
                .animation(.linear(duration: 1).repeatForever(autoreverses: false), value: spin)
        }
        .frame(width: size, height: size)
        .onAppear { spin = true }
    }
}

// MARK: - Alert

struct AlertView: View {
    let alert: AlertInfo
    let geo: NotchGeometry

    var body: some View {
        let r = alert.run
        VStack(spacing: 0) {
            Color.clear.frame(height: geo.notch.height)
            HStack(spacing: 11) {
                ZStack {
                    Circle().fill(tint.gradient).frame(width: 28, height: 28)
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(r.headline)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text("\(r.subline) · \(verb)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if alert.kind == .finished {
                    Text(formatDuration(r.duration))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.4))
                }
            }
            .padding(.horizontal, 20)
            .frame(maxHeight: .infinity)
        }
        .contentShape(Rectangle())
        .onTapGesture { NotchController.shared.alertTapped(alert) }
        .onHover { NotchController.shared.alertHover($0) }
    }

    private var tint: Color {
        switch alert.kind { case .finished: return .green; case .waiting: return .pink; case .failed: return .red }
    }
    private var icon: String {
        switch alert.kind { case .finished: return "checkmark"; case .waiting: return "hand.raised.fill"; case .failed: return "exclamationmark" }
    }
    private var verb: String {
        switch alert.kind {
        case .finished: return alert.run.isQuickChat ? "answered" : "finished"
        case .waiting: return "needs your OK"
        case .failed: return "stopped with an error"
        }
    }
}

// MARK: - Expanded panel

private struct PanelHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct PanelView: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var store = RunStore.shared
    @ObservedObject var chat = QuickChat.shared
    let geo: NotchGeometry
    @State private var hooksInstalled = HookInstaller.isInstalled
    @State private var setupError: String?

    private var otherRuns: [Run] { (store.running + store.finished).filter { !$0.isQuickChat } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            topBand
            if !hooksInstalled { setupBanner }
            if !otherRuns.isEmpty { RunsList(runs: otherRuns) }
            if chat.hasConversation { ConversationView() }
            Composer(model: model)
            if otherRuns.isEmpty && !chat.hasConversation {
                Text("Click the notch or press ⌃⌥Space anytime · ⌘N new chat · Esc to close")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.3))
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { p in Color.clear.preference(key: PanelHeightKey.self, value: p.size.height) })
        .onPreferenceChange(PanelHeightKey.self) { h in
            if h > 0, abs(model.panelHeight - h) > 0.5 { model.panelHeight = h }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// The row level with the notch / menu bar: clicking it closes the panel again
    /// (the same spot that opened it). The menu sits at the right.
    private var topBand: some View {
        HStack(spacing: 0) {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { NotchController.shared.collapse() }
            SettingsMenu(hooksInstalled: $hooksInstalled)
        }
        .frame(height: geo.notch.height)
        .padding(.horizontal, -16)          // reach the panel's edges
        .padding(.trailing, 12)
    }

    private var setupBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "bolt.horizontal.circle.fill").font(.system(size: 16)).foregroundStyle(.white.opacity(0.8))
            VStack(alignment: .leading, spacing: 1) {
                Text("Connect to Claude Code").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                Text(setupError ?? "Adds small hooks so your chats show up here.")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5)).lineLimit(2)
            }
            Spacer()
            Button("Connect") {
                do { try HookInstaller.install(); hooksInstalled = HookInstaller.isInstalled }
                catch { setupError = error.localizedDescription }
            }
            .buttonStyle(PillButtonStyle())
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.07)))
    }
}

struct PillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.black)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(Capsule().fill(Color.white.opacity(configuration.isPressed ? 0.7 : 0.92)))
    }
}

struct SettingsMenu: View {
    @ObservedObject var store = RunStore.shared
    @Binding var hooksInstalled: Bool
    @State private var login = LoginItem.isOn

    var body: some View {
        Menu {
            Toggle("Sound", isOn: $store.soundEnabled)
            Toggle("Open at Login", isOn: Binding(get: { login }, set: { LoginItem.set($0); login = LoginItem.isOn }))
            Divider()
            Text("Open with ⌃⌥Space")
            if !hooksInstalled {
                Button("Connect to Claude Code") { try? HookInstaller.install(); hooksInstalled = HookInstaller.isInstalled }
            }
            Divider()
            Button("Quit Claude Runs") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
                .frame(width: 26, height: 20)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .onAppear { login = LoginItem.isOn }
    }
}

// MARK: runs

struct RunsList: View {
    let runs: [Run]
    var body: some View {
        VStack(spacing: 2) {
            ForEach(runs.prefix(5)) { RunRow(run: $0) }
            if runs.count > 5 {
                Text("+\(runs.count - 5) more")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.4))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 36)
            }
        }
    }
}

struct RunRow: View {
    let run: Run
    @ObservedObject var chat = QuickChat.shared
    @State private var hover = false

    private var selected: Bool { chat.target?.id == run.id }

    var body: some View {
        HStack(spacing: 6) {
            Button {
                NotchController.shared.collapse()
                RunStore.shared.open(run)
            } label: {
                HStack(spacing: 11) {
                    indicator.frame(width: 18, height: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(run.headline).font(.system(size: 13, weight: .medium)).foregroundStyle(.white).lineLimit(1)
                        Text(run.subline).font(.system(size: 11)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(trailing)
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.4))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open this chat")

            // talk to this chat from the box below
            Button {
                withAnimation(.spring(duration: 0.25)) {
                    if selected { chat.clearTarget() } else { chat.select(run) }
                }
                NotchController.shared.focusComposer()
            } label: {
                ZStack {
                    Circle().fill(Color.white.opacity(selected ? 0.95 : (hover ? 0.12 : 0.0)))
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(selected ? Color.black : Color.white.opacity(hover ? 0.75 : 0.3))
                }
                .frame(width: 24, height: 24)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(selected ? "Stop replying to this chat" : "Reply to this chat from here")
        }
        .padding(.leading, 8).padding(.trailing, 4).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.white.opacity(selected ? 0.1 : (hover ? 0.06 : 0))))
        .onHover { hover = $0 }
    }

    private var trailing: String {
        switch run.state {
        case .finished: return run.finishedAt.map(formatAgo) ?? ""
        case .waiting: return "needs you"
        default: return formatDuration(run.duration)
        }
    }

    @ViewBuilder private var indicator: some View {
        switch run.state {
        case .running: SpinnerRing(size: 13)
        case .waiting: Image(systemName: "hand.raised.fill").font(.system(size: 12)).foregroundStyle(.pink)
        default:
            if run.failed {
                Image(systemName: "exclamationmark.circle.fill").font(.system(size: 14)).foregroundStyle(.red)
            } else if run.seen {
                Image(systemName: "checkmark").font(.system(size: 10.5, weight: .bold)).foregroundStyle(.white.opacity(0.35))
            } else {
                Circle().fill(Color(nsColor: .systemRed)).frame(width: 8, height: 8)
            }
        }
    }
}

// MARK: conversation

struct ConversationView: View {
    @ObservedObject var chat = QuickChat.shared
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(chat.items) { item in bubble(item) }
                        if let s = chat.status {
                            HStack(spacing: 7) {
                                SpinnerRing(size: 11)
                                Text(s).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.5))
                            }
                            .id("status")
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .background(GeometryReader { p in
                        Color.clear.onAppear { contentHeight = p.size.height }
                            .onChange(of: p.size.height) { _, h in contentHeight = h }
                    })
                }
                .frame(height: min(max(contentHeight, 20), 300))
                .onChange(of: chat.items) { _, _ in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end") } }
                .onChange(of: chat.status) { _, _ in proxy.scrollTo("end") }
            }
            HStack(spacing: 14) {
                Button("New chat") { chat.newChat() }
                if chat.sessionId != nil && !chat.isRunning {
                    Button("Continue in Terminal") { chat.continueInTerminal() }
                }
                Spacer()
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.white.opacity(0.45))
        }
    }

    @ViewBuilder private func bubble(_ item: ChatItem) -> some View {
        switch item.kind {
        case .user:
            HStack {
                Spacer(minLength: 60)
                Text(item.text)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.1)))
                    .textSelection(.enabled)
            }
        case .assistant:
            Text(Self.markdown(item.text))
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.92))
                .lineSpacing(2)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .note:
            Text(item.text)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.4))
                .frame(maxWidth: .infinity, alignment: .leading)
        case .error:
            Text(item.text)
                .font(.system(size: 12))
                .foregroundStyle(Color(nsColor: .systemRed).opacity(0.9))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    static func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
    }
}

// MARK: composer

struct Composer: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var chat = QuickChat.shared
    @ObservedObject var store = RunStore.shared
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            context
            HStack(alignment: .center, spacing: 8) {
                TextField(placeholder, text: $chat.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.white)
                    .lineLimit(1...6)
                    .focused($focused)
                    .onSubmit { chat.send() }
                sendButton
            }
            .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 6)
            .frame(minHeight: 38)
            .background(RoundedRectangle(cornerRadius: 19, style: .continuous).fill(Color.white.opacity(0.09)))
        }
        .onChange(of: model.focusToken) { _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { focused = true }
        }
        .onAppear {
            if chat.folder == FileManager.default.homeDirectoryForCurrentUser.path, let f = store.recentFolders.first {
                chat.folder = f
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { focused = true }
        }
    }

    /// One quiet line that says where the message goes.
    @ViewBuilder private var context: some View {
        HStack(spacing: 4) {
            if let t = chat.target {
                Image(systemName: "arrowshape.turn.up.left.fill").font(.system(size: 8.5))
                Text("Replying to")
                Text(t.headline).fontWeight(.semibold).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                Spacer(minLength: 4)
                Button { withAnimation(.spring(duration: 0.25)) { chat.clearTarget() } } label: {
                    Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold))
                        .frame(width: 16, height: 16).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("New chat instead")
            } else {
                Text(chat.hasConversation ? "Chat in" : "New chat in")
                FolderMenu()
                Spacer(minLength: 4)
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.white.opacity(0.45))
        .padding(.horizontal, 6)
    }

    private var placeholder: String {
        if chat.hasConversation { return "Reply…" }
        return chat.target != nil ? "Message this chat…" : "Ask Claude…"
    }

    @ViewBuilder private var sendButton: some View {
        let empty = chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        Button {
            chat.isRunning ? chat.stop() : chat.send()
        } label: {
            ZStack {
                Circle().fill(Color.white.opacity(chat.isRunning || !empty ? 0.95 : 0.12))
                Image(systemName: chat.isRunning ? "stop.fill" : "arrow.up")
                    .font(.system(size: chat.isRunning ? 9 : 12, weight: .bold))
                    .foregroundStyle(chat.isRunning || !empty ? Color.black : Color.white.opacity(0.4))
            }
            .frame(width: 26, height: 26)
        }
        .buttonStyle(.plain)
        .disabled(!chat.isRunning && empty)
        .help(chat.isRunning ? "Stop" : "Send (Return)")
    }
}

/// The project a new chat works in, as an inline word you can click.
struct FolderMenu: View {
    @ObservedObject var chat = QuickChat.shared
    @ObservedObject var store = RunStore.shared

    var body: some View {
        Menu {
            let folders = ([chat.folder] + store.recentFolders).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            ForEach(folders.prefix(8), id: \.self) { f in
                Button { chat.folder = f } label: {
                    if f == chat.folder { Label((f as NSString).lastPathComponent, systemImage: "checkmark") }
                    else { Text((f as NSString).lastPathComponent) }
                }
            }
            Divider()
            Button("Choose Folder…") { chooseFolder() }
        } label: {
            HStack(spacing: 2) {
                Text(chat.folderName).fontWeight(.semibold).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(chat.isRunning)
        .help("Which project Claude works in")
    }

    private func chooseFolder() {
        NSApp.activate()
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.prompt = "Use Folder"
        p.directoryURL = URL(fileURLWithPath: chat.folder)
        if p.runModal() == .OK, let u = p.url { chat.folder = u.path }
        NotchController.shared.expand()
    }
}

// MARK: - Full-screen detection

/// Asks the Window Server whether a display currently shows a full-screen Space (type 4).
/// Looked up at runtime, so a missing symbol simply reads as "not full screen".
enum FullScreenSpaces {
    private typealias MainConn = @convention(c) () -> Int32
    private typealias CopySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private static let handle = dlopen(nil, RTLD_NOW)
    private static let conn: MainConn? = dlsym(handle, "CGSMainConnectionID").map { unsafeBitCast($0, to: MainConn.self) }
    private static let copy: CopySpaces? = dlsym(handle, "CGSCopyManagedDisplaySpaces").map { unsafeBitCast($0, to: CopySpaces.self) }

    static func isFullScreen(_ screen: NSScreen) -> Bool {
        guard let conn, let copy, let arr = copy(conn())?.takeRetainedValue() as? [[String: Any]] else { return false }
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) ?? 0
        let uuid = CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
        for d in arr {
            guard let cur = d["Current Space"] as? [String: Any], (cur["type"] as? Int) == 4,
                  let did = d["Display Identifier"] as? String else { continue }
            if did == uuid || (did == "Main" && CGDisplayIsMain(id) != 0) { return true }
        }
        return false
    }
}

// MARK: - Global shortcut (⌃⌥Space)

final class HotKey {
    private var ref: EventHotKeyRef?
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var installed = false

    init(id: UInt32, keyCode: UInt32, modifiers: UInt32, handler: @escaping () -> Void) {
        Self.handlers[id] = handler
        Self.installHandler()
        let hk = EventHotKeyID(signature: OSType(0x434C_5255), id: id)   // 'CLRU'
        RegisterEventHotKey(keyCode, modifiers, hk, GetApplicationEventTarget(), 0, &ref)
    }

    private static func installHandler() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            DispatchQueue.main.async { HotKey.handlers[hk.id]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var hotKey: HotKey?

    func applicationDidFinishLaunching(_ n: Notification) {
        // one instance: a newly launched copy replaces an older one
        let me = ProcessInfo.processInfo.processIdentifier
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: ownBundleID)
        where app.processIdentifier != me {
            app.terminate()
        }

        RunStore.shared.start()
        NotchController.shared.start()
        hotKey = HotKey(id: 1, keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey)) {
            NotchController.shared.toggle()
        }
        // keep the installed hook script in step with the app's bundled copy
        if HookInstaller.isInstalled, let bundled = Bundle.main.url(forResource: "hook", withExtension: "sh"),
           let a = try? Data(contentsOf: bundled), let b = try? Data(contentsOf: HookInstaller.hookURL), a != b {
            try? HookInstaller.install()
        }
        if !HookInstaller.isInstalled || CommandLine.arguments.contains("--open") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { NotchController.shared.expand() }
        }
    }
}

@main
struct ClaudeRunsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene {
        Settings { EmptyView() }
    }
}

func dlog(_ s: String) {
    if ProcessInfo.processInfo.environment["CLAUDE_RUNS_DEBUG"] != nil { FileHandle.standardError.write(("[runs] " + s + "\n").data(using: .utf8)!) }
}
