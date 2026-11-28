// AI NOTCH — drag to show Claude something.
//
// While the notch is open, a transparent layer covers the rest of the screen. Drag anywhere
// on it: the screen dims, the area you're framing stays bright, and when you let go that
// area is captured (with the screenshot sound) and flies into the chat box.
// A plain click still closes the notch, and scrolling passes through to the app underneath.
//
// Anywhere, any time: hold ⌥ by itself for a moment and the same layer arms itself (the cursor
// turns into a crosshair). Drag to frame something and it goes straight to the clipboard.

import AppKit
import ScreenCaptureKit
import QuartzCore

final class SnapController {
    static let shared = SnapController()

    private var window: SnapWindow?
    private var screen: NSScreen?
    private var scrollMonitor: Any?
    private var restoreWork: DispatchWorkItem?
    private(set) var isSelecting = false
    private var generation = 0          // bumps on close, so a capture still in flight is dropped

    /// off; under the open notch (shots go into the chat); or armed by holding ⌥ (shots go to the clipboard)
    private enum Mode { case off, notch, clipboard }
    private var mode: Mode = .off
    private var optionTimer: Timer?
    private var optionDownAt: CFTimeInterval?
    private var armedAt: CFTimeInterval = 0
    private var suppressedUntil: CFTimeInterval = 0

    /// A shortcut that uses ⌥ just fired: ignore ⌥ until it's been let go.
    func suppressOption() {
        suppressedUntil = CACurrentMediaTime() + 0.6
        optionDownAt = nil
        if mode == .clipboard && !isSelecting { disarm() }
    }

    /// Starts watching for "⌥ held by itself" (reads modifier state, no key logging).
    func startOptionWatch() {
        guard optionTimer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.optionTick() }
        t.tolerance = 0.01
        RunLoop.main.add(t, forMode: .common)
        optionTimer = t
    }

    private func optionTick() {
        guard mode != .notch else { optionDownAt = nil; return }
        guard RunStore.shared.optionDragShots || mode == .clipboard else { optionDownAt = nil; return }
        let mods = NSEvent.modifierFlags.intersection([.command, .option, .control, .shift, .function])
        let now = CACurrentMediaTime()
        let sinceKey = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        if mode == .clipboard {
            if isSelecting || window?.snapView.isAnimating == true { return }
            // let go of ⌥, added another modifier, or typed something (⌥-characters): not a screenshot
            if mods != [.option] || sinceKey < now - armedAt { disarm() }
            return
        }
        if mods.isEmpty { suppressedUntil = min(suppressedUntil, now) }        // ⌥ released: suppression over
        guard now >= suppressedUntil else { optionDownAt = nil; return }
        guard mods == [.option], NSEvent.pressedMouseButtons == 0 else { optionDownAt = nil; return }
        guard let since = optionDownAt else { optionDownAt = now; return }
        // typing ⌥-characters (é, ©, …) is not a screenshot
        if sinceKey < now - since + 0.3 {          // a key just before or during the hold: typing
            optionDownAt = now; return
        }
        if now - since >= 0.3 { arm() }
    }

    private func arm() {
        let m = NSEvent.mouseLocation
        guard let s = NSScreen.screens.first(where: { NSMouseInRect(m, $0.frame, false) }) ?? NSScreen.main else { return }
        mode = .clipboard
        armedAt = CACurrentMediaTime()
        screen = s
        let w = window ?? makeWindow()
        w.setFrame(s.frame, display: false)
        w.contentView?.needsLayout = true
        w.ignoresMouseEvents = false
        w.snapView.reset()
        w.orderFrontRegardless()
        NSCursor.crosshair.set()
        dlog("⌥ held → screenshot layer armed")
    }

    private func disarm() {
        guard mode == .clipboard else { return }
        mode = .off
        optionDownAt = nil
        window?.orderOut(nil)
        NSCursor.arrow.set()
    }

    /// Called when the notch opens.
    func activate(on screen: NSScreen) {
        mode = .notch
        self.screen = screen
        let w = window ?? makeWindow()
        // the menu bar strip stays usable: menus and status icons keep working while open
        var f = screen.frame
        f.size.height -= max(0, screen.frame.maxY - screen.visibleFrame.maxY, NSStatusBar.system.thickness)
        w.setFrame(f, display: false)
        w.contentView?.needsLayout = true
        w.ignoresMouseEvents = false
        w.snapView.reset()
        w.orderFrontRegardless()
        if scrollMonitor == nil {
            scrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.scrollWheel]) { [weak self] _ in
                self?.keepPassingScroll()
            }
        }
    }

    /// Called when the notch closes.
    func deactivate() {
        guard mode == .notch else { return }
        mode = .off
        generation += 1
        restoreWork?.cancel()
        if let m = scrollMonitor { NSEvent.removeMonitor(m); scrollMonitor = nil }
        if isSelecting { cancel() }
        NSCursor.arrow.set()
        guard let w = window else { return }
        if w.snapView.isAnimating { return }      // let a flying thumbnail land; it orders out itself
        // stop catching clicks at once, but take the window away after the closing animation
        // (removing a full-screen window mid-animation cost frames)
        w.ignoresMouseEvents = true
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.mode == .off, self.generation == gen else { return }
            w.orderOut(nil)
        }
    }

    /// The frame you're dragging, in global coordinates (nil when there is none).
    fileprivate func selectionMoved(_ r: NSRect?) {
        NotchController.shared.setSeeThrough(forSelection: r)
    }

    func cancel() {
        isSelecting = false
        selectionMoved(nil)
        window?.snapView.cancelSelection()
    }

    private func makeWindow() -> SnapWindow {
        let w = SnapWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)   // just under the notch
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.hidesOnDeactivate = false
        w.isMovable = false
        w.isReleasedWhenClosed = false
        let v = SnapView(frame: .zero)
        v.controller = self
        w.contentView = v
        w.snapView = v
        window = w
        return w
    }

    // MARK: scroll pass-through

    /// The layer swallows the first scroll tick; from then on it lets scrolling through
    /// until you stop for a moment.
    fileprivate func passScroll() {
        guard let w = window, !isSelecting else { return }
        w.ignoresMouseEvents = true
        keepPassingScroll()
    }

    private func keepPassingScroll() {
        guard let w = window, w.ignoresMouseEvents else { return }
        restoreWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let w = self.window, w.isVisible, self.mode != .off else { return }
            w.ignoresMouseEvents = false
        }
        restoreWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    // MARK: selection events (from the view)

    fileprivate func selectionBegan() {
        isSelecting = true
    }

    fileprivate func clicked() {
        if mode == .clipboard { disarm() } else { NotchController.shared.collapse() }
    }

    /// `rect` is in global screen coordinates (bottom-left origin).
    fileprivate func selectionEnded(_ rect: NSRect) {
        isSelecting = false
        selectionMoved(nil)
        guard let screen, rect.width >= 6, rect.height >= 6 else { window?.snapView.cancelSelection(); return }

        if mode == .clipboard { captureToClipboard(rect, on: screen); return }

        guard CGPreflightScreenCaptureAccess() else {
            window?.snapView.cancelSelection()
            QuickChat.shared.notice = "To send screenshots, allow AI NOTCH under Screen Recording in System Settings, then reopen it."
            CGRequestScreenCaptureAccess()
            NotchController.shared.focusComposer()
            return
        }

        let gen = generation
        Task { @MainActor in
            do {
                let image = try await Self.capture(rect, on: screen)
                guard gen == self.generation, NotchController.shared.isExpanded else { return }
                Self.playShutter()
                Self.copyToClipboard(image)
                let target = NotchController.shared.composerDropPoint()
                self.window?.snapView.flyAway(image: image, from: rect, to: target) {
                    QuickChat.shared.attach(image)
                    if NotchController.shared.isExpanded { NotchController.shared.focusComposer() }
                } done: { [weak self] in
                    if !NotchController.shared.isExpanded { self?.window?.orderOut(nil) }
                }
            } catch {
                guard gen == self.generation else { return }
                self.window?.snapView.cancelSelection()
                QuickChat.shared.notice = "Couldn't take the screenshot: \(error.localizedDescription)"
            }
        }
    }

    /// ⌥-drag: the shot goes to the clipboard (flash, sound, a little shrink in place), nothing else.
    private func captureToClipboard(_ rect: NSRect, on screen: NSScreen) {
        guard CGPreflightScreenCaptureAccess() else {
            window?.snapView.cancelSelection()
            CGRequestScreenCaptureAccess()
            disarm()
            return
        }
        Task { @MainActor in
            do {
                let image = try await Self.capture(rect, on: screen)
                Self.playShutter()
                Self.copyToClipboard(image)
                self.window?.snapView.flyAway(image: image, from: rect, to: NSPoint(x: rect.midX, y: rect.midY)) {
                } done: { [weak self] in
                    guard let self, self.mode == .clipboard else { return }
                    if NSEvent.modifierFlags.intersection([.command, .option, .control, .shift]) != [.option] { self.disarm() }
                    else { self.window?.snapView.reset() }      // still holding ⌥: ready for another
                }
            } catch {
                self.window?.snapView.cancelSelection()
                self.disarm()
            }
        }
    }

    // MARK: capture

    /// Captures `rect` (global coordinates) from the screen, without any of our own windows.
    static func capture(_ rect: NSRect, on screen: NSScreen) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        guard let display = content.displays.first(where: { $0.displayID == id }) ?? content.displays.first else {
            throw NSError(domain: "ClaudeRuns", code: 1, userInfo: [NSLocalizedDescriptionKey: "no display"])
        }
        let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
        let cfg = SCStreamConfiguration()
        let f = screen.frame
        cfg.sourceRect = CGRect(x: rect.minX - f.minX, y: f.maxY - rect.maxY, width: rect.width, height: rect.height)
        let scale = screen.backingScaleFactor
        cfg.width = max(1, Int(rect.width * scale))
        cfg.height = max(1, Int(rect.height * scale))
        cfg.showsCursor = false
        cfg.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
    }

    /// The shot also goes on the clipboard, like ⌃⇧⌘4.
    private static func copyToClipboard(_ image: CGImage) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))])
    }

    private static let shutter: NSSound? = {
        let base = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/"
        return NSSound(contentsOfFile: base + "Screen Capture.aif", byReference: true)
            ?? NSSound(contentsOfFile: base + "Grab.aif", byReference: true)
    }()

    private static func playShutter() {
        guard let s = shutter else { return }
        s.stop()
        s.volume = 0.6
        s.play()
    }
}

final class SnapWindow: NSPanel {
    var snapView: SnapView!
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Draws the dimmed screen with a bright, framed hole where you drag, plus the size readout.
final class SnapView: NSView {
    weak var controller: SnapController?

    private let catcher = CALayer()          // near-invisible, so the window takes the clicks
    private let dim = CAShapeLayer()
    private let frameLayer = CAShapeLayer()
    private let corners = CAShapeLayer()
    private let label = CATextLayer()
    private let labelPill = CALayer()
    private var start: NSPoint?
    private var selecting = false
    private(set) var isAnimating = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer?.masksToBounds = false
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.004).cgColor   // catches clicks even before layout

        catcher.backgroundColor = NSColor.black.withAlphaComponent(0.004).cgColor
        layer?.addSublayer(catcher)

        dim.fillRule = .evenOdd
        dim.fillColor = NSColor.black.withAlphaComponent(0.42).cgColor
        dim.opacity = 0
        layer?.addSublayer(dim)

        frameLayer.fillColor = nil
        frameLayer.strokeColor = NSColor.white.withAlphaComponent(0.85).cgColor
        frameLayer.lineWidth = 1
        frameLayer.opacity = 0
        frameLayer.shadowColor = NSColor.black.cgColor
        frameLayer.shadowOpacity = 0.35
        frameLayer.shadowRadius = 3
        frameLayer.shadowOffset = .zero
        layer?.addSublayer(frameLayer)

        corners.fillColor = nil
        corners.strokeColor = NSColor.white.cgColor
        corners.lineWidth = 3
        corners.lineCap = .round
        corners.opacity = 0
        layer?.addSublayer(corners)

        labelPill.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        labelPill.cornerRadius = 7
        labelPill.cornerCurve = .continuous
        labelPill.opacity = 0
        layer?.addSublayer(labelPill)
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        label.fontSize = 11
        label.foregroundColor = NSColor.white.withAlphaComponent(0.9).cgColor
        label.alignmentMode = .center
        labelPill.addSublayer(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { false }

    // Crosshair everywhere outside the open notch: you can drag here to take a picture.
    private var tracking: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved,
                                                      .mouseEnteredAndExited, .cursorUpdate], owner: self)
        addTrackingArea(t)
        tracking = t
    }
    override func cursorUpdate(with e: NSEvent) { NSCursor.crosshair.set() }
    override func mouseEntered(with e: NSEvent) { NSCursor.crosshair.set() }
    override func mouseMoved(with e: NSEvent) { NSCursor.crosshair.set(); NotchController.shared.hoverCheck() }
    override func mouseExited(with e: NSEvent) { NSCursor.arrow.set() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        catcher.frame = bounds
        dim.frame = bounds
        frameLayer.frame = bounds
        corners.frame = bounds
        let scale = window?.backingScaleFactor ?? 2
        [label, labelPill, frameLayer, corners, dim].forEach { $0.contentsScale = scale }
        CATransaction.commit()
    }

    func reset() {
        start = nil
        selecting = false
        CATransaction.begin(); CATransaction.setDisableActions(true)
        dim.opacity = 0; frameLayer.opacity = 0; corners.opacity = 0; labelPill.opacity = 0
        dim.path = nil
        CATransaction.commit()
    }

    // MARK: mouse

    override func mouseDown(with e: NSEvent) {
        start = convert(e.locationInWindow, from: nil)
        selecting = false
    }

    override func mouseDragged(with e: NSEvent) {
        guard let s = start else { return }
        let p = convert(e.locationInWindow, from: nil)
        if !selecting {
            guard hypot(p.x - s.x, p.y - s.y) > 5 else { return }
            selecting = true
            controller?.selectionBegan()
            appear()
        }
        NSCursor.crosshair.set()
        let r = rect(s, p)
        update(r, cursor: p)
        if let w = window {
            controller?.selectionMoved(r.offsetBy(dx: w.frame.minX, dy: w.frame.minY))
        }
    }

    override func mouseUp(with e: NSEvent) {
        defer { start = nil }
        guard let s = start else { return }
        guard selecting else { controller?.clicked(); return }
        selecting = false
        let p = convert(e.locationInWindow, from: nil)
        let r = rect(s, p)
        // hand back a global rect
        let g = NSRect(x: r.minX + (window?.frame.minX ?? 0), y: r.minY + (window?.frame.minY ?? 0),
                       width: r.width, height: r.height)
        settle(r)
        controller?.selectionEnded(g)
    }

    override func rightMouseDown(with e: NSEvent) { controller?.clicked() }
    override func scrollWheel(with e: NSEvent) { controller?.passScroll() }

    private func rect(_ a: NSPoint, _ b: NSPoint) -> NSRect {
        var r = NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        r = r.intersection(bounds)
        return r.integral
    }

    // MARK: drawing

    private func appear() {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0; fade.toValue = 1; fade.duration = 0.18
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        for l in [dim, frameLayer, corners, labelPill] as [CALayer] {
            l.add(fade, forKey: "in")
            l.opacity = 1
        }
    }

    private func update(_ r: NSRect, cursor: NSPoint) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let hole = CGPath(roundedRect: r, cornerWidth: 2, cornerHeight: 2, transform: nil)
        let p = CGMutablePath()
        p.addRect(bounds)
        p.addPath(hole)
        dim.path = p
        frameLayer.path = hole
        corners.path = cornerPath(r)

        let px = Int((r.width * (window?.backingScaleFactor ?? 2)).rounded())
        let py = Int((r.height * (window?.backingScaleFactor ?? 2)).rounded())
        label.string = "\(px) × \(py)"
        let size = CGSize(width: CGFloat(label.string.map { "\($0)" }?.count ?? 9) * 7 + 18, height: 22)
        var o = CGPoint(x: cursor.x + 14, y: cursor.y - size.height - 12)
        o.x = min(o.x, bounds.maxX - size.width - 6)
        o.y = max(o.y, bounds.minY + 6)
        labelPill.frame = CGRect(origin: o, size: size)
        label.frame = CGRect(x: 0, y: 4, width: size.width, height: 15)
        CATransaction.commit()
    }

    /// Short bright brackets at the four corners, like a camera viewfinder.
    private func cornerPath(_ r: NSRect) -> CGPath {
        let p = CGMutablePath()
        let l = min(14, r.width / 3, r.height / 3)
        guard l > 2 else { return p }
        for (c, dx, dy) in [(CGPoint(x: r.minX, y: r.minY), 1.0, 1.0), (CGPoint(x: r.maxX, y: r.minY), -1.0, 1.0),
                            (CGPoint(x: r.minX, y: r.maxY), 1.0, -1.0), (CGPoint(x: r.maxX, y: r.maxY), -1.0, -1.0)] {
            p.move(to: CGPoint(x: c.x + l * dx, y: c.y))
            p.addLine(to: c)
            p.addLine(to: CGPoint(x: c.x, y: c.y + l * dy))
        }
        return p
    }

    /// After letting go: the frame holds still for the capture, the dimming lifts.
    private func settle(_ r: NSRect) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.2)
        dim.opacity = 0
        labelPill.opacity = 0
        CATransaction.commit()
    }

    func cancelSelection() {
        selecting = false
        start = nil
        NSCursor.crosshair.set()
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.18)
        dim.opacity = 0; frameLayer.opacity = 0; corners.opacity = 0; labelPill.opacity = 0
        CATransaction.commit()
    }

    /// A white flash in the frame, then the picture shrinks and flies into the chat box.
    func flyAway(image: CGImage, from global: NSRect, to target: NSPoint?, arrived: @escaping () -> Void,
                 done: @escaping () -> Void) {
        guard let w = window else { arrived(); done(); return }
        isAnimating = true
        let r = NSRect(x: global.minX - w.frame.minX, y: global.minY - w.frame.minY, width: global.width, height: global.height)

        let shot = CALayer()
        shot.contents = image
        shot.contentsGravity = .resizeAspectFill
        shot.frame = r
        shot.cornerRadius = 3
        shot.cornerCurve = .continuous
        shot.masksToBounds = true
        shot.borderColor = NSColor.white.withAlphaComponent(0.9).cgColor
        shot.borderWidth = 1
        let holder = CALayer()                     // carries the shadow (the shot clips itself)
        holder.frame = r
        holder.shadowColor = NSColor.black.cgColor
        holder.shadowOpacity = 0.45
        holder.shadowRadius = 14
        holder.shadowOffset = CGSize(width: 0, height: -4)
        shot.frame = holder.bounds
        holder.addSublayer(shot)

        let flash = CALayer()
        flash.backgroundColor = NSColor.white.cgColor
        flash.frame = shot.bounds
        flash.opacity = 0
        shot.addSublayer(flash)

        CATransaction.begin(); CATransaction.setDisableActions(true)
        frameLayer.opacity = 0; corners.opacity = 0; dim.opacity = 0; labelPill.opacity = 0
        layer?.addSublayer(holder)
        CATransaction.commit()

        let f = CAKeyframeAnimation(keyPath: "opacity")
        f.values = [0, 0.75, 0]; f.keyTimes = [0, 0.3, 1]; f.duration = 0.2
        flash.add(f, forKey: "flash")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.21) { flash.removeFromSuperlayer() }

        // where it lands: the composer, in this view's coordinates
        let tgt: CGPoint = target.map { CGPoint(x: $0.x - w.frame.minX, y: $0.y - w.frame.minY) }
            ?? CGPoint(x: r.midX, y: bounds.maxY)
        let thumbH: CGFloat = 40
        let s = min(1, thumbH / max(r.height, 1), 64 / max(r.width, 1))
        let endSize = CGSize(width: max(r.width * s, 10), height: max(r.height * s, 10))

        let delay = 0.22
        let dur = 0.5
        let pos = CABasicAnimation(keyPath: "position")
        pos.fromValue = CGPoint(x: r.midX, y: r.midY)
        pos.toValue = tgt
        let bnd = CABasicAnimation(keyPath: "bounds.size")
        bnd.fromValue = r.size
        bnd.toValue = endSize
        let shotBnd = bnd.copy() as! CABasicAnimation
        let rad = CABasicAnimation(keyPath: "cornerRadius")
        rad.fromValue = 3; rad.toValue = 8
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 1, 0]; fade.keyTimes = [0, 0.8, 1]
        for a in [pos, bnd, fade] as [CAAnimation] {
            a.beginTime = CACurrentMediaTime() + delay
            a.duration = dur
            a.timingFunction = CAMediaTimingFunction(controlPoints: 0.5, 0, 0.15, 1)
            a.fillMode = .both
            a.isRemovedOnCompletion = false
        }
        shotBnd.beginTime = pos.beginTime; shotBnd.duration = dur
        shotBnd.timingFunction = pos.timingFunction; shotBnd.fillMode = .both; shotBnd.isRemovedOnCompletion = false
        rad.beginTime = pos.beginTime; rad.duration = dur; rad.fillMode = .both; rad.isRemovedOnCompletion = false

        holder.add(pos, forKey: "pos")
        holder.add(bnd, forKey: "size")
        holder.add(fade, forKey: "fade")
        shot.add(shotBnd, forKey: "size")
        shot.add(rad, forKey: "radius")
        // the shot is laid out by its own frame; keep it centred in the shrinking holder
        let center = CABasicAnimation(keyPath: "position")
        center.fromValue = CGPoint(x: r.width / 2, y: r.height / 2)
        center.toValue = CGPoint(x: endSize.width / 2, y: endSize.height / 2)
        center.beginTime = pos.beginTime; center.duration = dur; center.timingFunction = pos.timingFunction
        center.fillMode = .both; center.isRemovedOnCompletion = false
        shot.add(center, forKey: "center")

        DispatchQueue.main.asyncAfter(deadline: .now() + delay + dur * 0.72) { arrived() }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + dur + 0.05) { [weak self] in
            holder.removeFromSuperlayer()
            self?.isAnimating = false
            done()
        }
    }
}
