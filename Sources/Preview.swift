// AI NOTCH — look at a screenshot big, and draw on it.
//
// Click a thumbnail in the chat box: the screen dims and the picture opens in the middle,
// with a close button and a pencil beside it. The pencil brings up a small drawing bar
// (pen, box, text, colour, line width, Save, ✕), the same idea as in the Claude app.
// Save burns the drawing into the picture that goes to Claude.

import SwiftUI
import AppKit

// MARK: - Window

/// The viewer's own hosting view: clicks work first time, and nothing else (the notch's
/// missed-click and thumbnail-cursor logic must not run here).
final class PlainFirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class PreviewController {
    static let shared = PreviewController()
    private var window: PreviewWindow?
    private(set) var isOpen = false
    private var generation = 0
    private var keyMonitor: Any?
    /// Set by the open viewer: what Esc, ⌘Z and ⌘⇧Z do.
    var onEscape: (() -> Void)?
    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?
    var onScroll: ((CGFloat, CGFloat) -> Bool)?     // two-finger pan while zoomed in
    var onResetZoom: (() -> Void)?
    private var scrollMonitor: Any?

    func show(_ a: Attachment) {
        guard let img = NSImage(contentsOf: a.url) else { NSWorkspace.shared.open(a.url); return }
        let screen = NotchController.shared.screen ?? NSScreen.main ?? NSScreen.screens[0]
        let w = window ?? makeWindow()
        w.setFrame(screen.frame, display: false)
        let model = PreviewModel(attachment: a, image: img)
        w.contentView = PlainFirstClickHostingView(rootView: PreviewView(model: model).environment(\.colorScheme, .dark))
        generation += 1
        isOpen = true
        w.alphaValue = 1
        w.orderFrontRegardless()
        w.makeKey()
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, self.isOpen else { return e }
                if e.keyCode == 53 { self.onEscape?(); return nil }
                if e.modifierFlags.contains(.command), e.charactersIgnoringModifiers?.lowercased() == "z" {
                    if e.modifierFlags.contains(.shift) { self.onRedo?() } else { self.onUndo?() }
                    return nil
                }
                if e.modifierFlags.contains(.command), e.charactersIgnoringModifiers == "0" { self.onResetZoom?(); return nil }
                return e
            }
        }
        if scrollMonitor == nil {
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
                guard let self, self.isOpen, let f = self.onScroll else { return e }
                return f(e.scrollingDeltaX, e.scrollingDeltaY) ? nil : e
            }
        }
    }

    func close() {
        guard isOpen, let w = window else { return }
        isOpen = false
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
        if let m = scrollMonitor { NSEvent.removeMonitor(m); scrollMonitor = nil }
        onEscape = nil; onUndo = nil; onRedo = nil; onScroll = nil; onResetZoom = nil
        let gen = generation
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = 0.16
            w.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.generation == gen else { return }   // reopened meanwhile: leave it
            w.orderOut(nil)
            w.alphaValue = 1
            w.contentView = nil
            NSCursor.arrow.set()                    // don't leave the pen / crosshair behind
            // back to the chat box, but only if the notch is still open (never a hidden panel)
            if NotchController.shared.isExpanded { NotchController.shared.focusComposer() }
        })
    }

    private func makeWindow() -> PreviewWindow {
        let w = PreviewWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)    // above the notch
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.hidesOnDeactivate = false
        w.isReleasedWhenClosed = false
        window = w
        return w
    }
}

final class PreviewWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

// MARK: - Model

enum DrawTool { case pen, box, text }

struct Mark: Identifiable {
    enum Kind { case pen([CGPoint]), box(CGPoint, CGPoint), text(CGPoint, String) }
    let id = UUID()
    var kind: Kind
    var color: Color
    var width: CGFloat          // as a share of the picture's width, so it scales on save
}

final class PreviewModel: ObservableObject {
    let attachment: Attachment
    @Published var image: NSImage
    @Published var editing = true               // drawing is on as soon as the viewer opens
    @Published var tool: DrawTool = .pen
    @Published var color: Color = PreviewModel.palette[0]
    @Published var weight = 1                // 0 thin, 1 medium, 2 thick
    @Published var marks: [Mark] = []
    @Published var live: Mark?
    @Published var typing: (at: CGPoint, text: String)?
    @Published var appeared = false
    @Published var confirmDiscard = false
    @Published var zoom: CGFloat = 1            // pinch to zoom (1…6)
    @Published var zoomAnchor: UnitPoint = .center
    @Published var pan: CGSize = .zero
    var zoomAtPinchStart: CGFloat = 1
    @Published private(set) var undoStack: [[Mark]] = []
    @Published private(set) var redoStack: [[Mark]] = []
    var current: Attachment

    /// Every change to the drawing goes through here, so it can be undone and redone.
    func apply(_ new: [Mark]) {
        undoStack.append(marks)
        redoStack.removeAll()
        marks = new
    }
    func undo() { guard let last = undoStack.popLast() else { return }; redoStack.append(marks); marks = last }
    func redo() { guard let next = redoStack.popLast() else { return }; undoStack.append(marks); marks = next }
    var hasUnsaved: Bool { !marks.isEmpty || !(typing?.text.trimmingCharacters(in: .whitespaces).isEmpty ?? true) }

    static let palette: [Color] = [
        Color(red: 0.85, green: 0.47, blue: 0.34),   // Claude's warm orange
        Color(red: 1.0, green: 0.27, blue: 0.27),
        Color(red: 1.0, green: 0.8, blue: 0.2),
        Color(red: 0.2, green: 0.78, blue: 0.35),
        Color(red: 0.25, green: 0.55, blue: 1.0),
        .white, .black,
    ]
    static let weights: [CGFloat] = [0.003, 0.006, 0.012]

    init(attachment: Attachment, image: NSImage) {
        self.attachment = attachment
        self.current = attachment
        self.image = image
    }

    var pixelSize: CGSize {
        if let r = image.representations.first, r.pixelsWide > 0 { return CGSize(width: r.pixelsWide, height: r.pixelsHigh) }
        return image.size
    }
}

// MARK: - View

struct PreviewView: View {
    @ObservedObject var model: PreviewModel
    @FocusState private var textFocus: Bool

    var body: some View {
        GeometryReader { box in
            let fit = fitted(in: box.size)
            ZStack {
                Color.black.opacity(model.appeared ? 0.62 : 0)
                    .contentShape(Rectangle())
                    .onTapGesture { requestClose() }

                VStack(spacing: 16) {
                    ZStack(alignment: .topLeading) {
                        Image(nsImage: model.image)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: fit.width, height: fit.height)
                        MarksCanvas(marks: model.marks + (model.live.map { [$0] } ?? []), size: fit)
                            .frame(width: fit.width, height: fit.height)
                            .allowsHitTesting(false)
                        if model.editing { drawingLayer(fit) }
                        if let t = model.typing { textField(t, fit) }
                    }
                    .frame(width: fit.width, height: fit.height)
                    // zoomed as one piece, so drawing stays exactly under the pen
                    .scaleEffect(model.zoom, anchor: model.zoomAnchor)
                    .offset(model.pan)
                    .frame(width: fit.width, height: fit.height)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .contentShape(Rectangle())
                    .simultaneousGesture(MagnifyGesture()
                        .onChanged { v in
                            if model.zoom <= 1.001 { model.zoomAnchor = v.startAnchor }
                            model.zoom = min(6, max(1, model.zoomAtPinchStart * v.magnification))
                        }
                        .onEnded { _ in
                            model.zoomAtPinchStart = model.zoom
                            if model.zoom < 1.03 { resetZoom() }
                        })
                    .onAppear {
                        PreviewController.shared.onScroll = { dx, dy in
                            guard model.zoom > 1.01 else { return false }
                            // keep at least part of the picture in view
                            let lx = fit.width * (model.zoom - 1) / 2 + 40, ly = fit.height * (model.zoom - 1) / 2 + 40
                            model.pan = CGSize(width: min(lx, max(-lx, model.pan.width + dx)),
                                               height: min(ly, max(-ly, model.pan.height + dy)))
                            return true
                        }
                        PreviewController.shared.onResetZoom = { resetZoom() }
                    }
                    .shadow(color: .black.opacity(0.5), radius: 30, y: 10)

                    toolbar
                }
                .scaleEffect(model.appeared ? 1 : 0.94)
                .opacity(model.appeared ? 1 : 0)

                if model.confirmDiscard { discardPrompt.transition(.scale(scale: 0.96).combined(with: .opacity)) }
            }
            .frame(width: box.size.width, height: box.size.height)
        }
        .ignoresSafeArea()
        .onAppear { withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { model.appeared = true } }
        .onExitCommand { escape() }
        .onAppear {
            PreviewController.shared.onEscape = escape
            PreviewController.shared.onUndo = undo
            PreviewController.shared.onRedo = { model.redo() }
        }
        .animation(.spring(response: 0.25, dampingFraction: 0.85), value: model.confirmDiscard)
    }

    /// Fit the picture into about 80% of the screen, never larger than its real size.
    private func fitted(in s: CGSize) -> CGSize {
        let p = model.pixelSize
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let natural = CGSize(width: p.width / scale, height: p.height / scale)
        let maxW = s.width * 0.78, maxH = s.height * (model.editing ? 0.7 : 0.76)
        // fill the space, but don't blow small shots up more than 1.6×
        let f = min(maxW / max(natural.width, 1), maxH / max(natural.height, 1), 1.6)
        return CGSize(width: natural.width * f, height: natural.height * f)
    }

    // MARK: drawing

    private func drawingLayer(_ fit: CGSize) -> some View {
        Color.black.opacity(0.001)
            .frame(width: fit.width, height: fit.height)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active: (model.tool == .text ? NSCursor.iBeam : model.tool == .box ? NSCursor.crosshair : NSCursor.pen).set()
                case .ended: NSCursor.arrow.set()
                }
            }
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { g in drag(g, fit) }
                .onEnded { g in dragEnded(g, fit) })
    }

    private func norm(_ p: CGPoint, _ fit: CGSize) -> CGPoint {
        CGPoint(x: min(max(p.x / fit.width, 0), 1), y: min(max(p.y / fit.height, 0), 1))
    }

    private var strokeWidth: CGFloat { PreviewModel.weights[model.weight] }

    private func drag(_ g: DragGesture.Value, _ fit: CGSize) {
        let p = norm(g.location, fit)
        switch model.tool {
        case .pen:
            if case .pen(var pts)? = model.live?.kind { pts.append(p); model.live?.kind = .pen(pts) }
            else { commitText(); model.live = Mark(kind: .pen([norm(g.startLocation, fit), p]), color: model.color, width: strokeWidth) }
        case .box:
            if model.live == nil { commitText() }
            model.live = Mark(kind: .box(norm(g.startLocation, fit), p), color: model.color, width: strokeWidth)
        case .text: break
        }
    }

    private func dragEnded(_ g: DragGesture.Value, _ fit: CGSize) {
        switch model.tool {
        case .pen, .box:
            if let m = model.live { model.apply(model.marks + [m]) }
            model.live = nil
        case .text:
            commitText()
            model.typing = (norm(g.location, fit), "")
            DispatchQueue.main.async { textFocus = true }
        }
    }

    private func textField(_ t: (at: CGPoint, text: String), _ fit: CGSize) -> some View {
        TextField("Type…", text: Binding(get: { model.typing?.text ?? "" }, set: { model.typing?.text = $0 }))
            .textFieldStyle(.plain)
            .font(.system(size: textSize(fit), weight: .semibold))
            .foregroundStyle(model.color)
            .frame(width: max(120, fit.width - t.at.x * fit.width - 8), alignment: .leading)
            .focused($textFocus)
            .onSubmit { commitText() }
            .offset(x: t.at.x * fit.width, y: t.at.y * fit.height - textSize(fit) * 0.6)
    }

    private func textSize(_ fit: CGSize) -> CGFloat { max(12, fit.width * (0.018 + strokeWidth * 1.5)) }

    private func commitText() {
        guard let t = model.typing else { return }
        model.typing = nil
        let s = t.text.trimmingCharacters(in: .whitespaces)
        if !s.isEmpty { model.apply(model.marks + [Mark(kind: .text(t.at, s), color: model.color, width: strokeWidth)]) }
    }

    // MARK: toolbar

    private var toolbar: some View {
        HStack(spacing: 6) {
            toolButton(.pen, "pencil", "Pen")
            toolButton(.box, "square", "Box")
            toolButton(.text, "textformat", "Text")
            Menu {
                ForEach(Array(PreviewModel.palette.enumerated()), id: \.offset) { _, c in
                    Button { model.color = c } label: { Label(" ", systemImage: "circle.fill").foregroundStyle(c) }
                }
            } label: {
                Circle().fill(model.color).frame(width: 20, height: 20)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .modifier(ToolbarHover())
            .help("Ink color")
            Button { model.weight = (model.weight + 1) % 3 } label: {
                Capsule().fill(Color.white.opacity(0.9))
                    .frame(width: 20, height: [2.0, 4.0, 7.0][model.weight])
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())                 // the whole button, not just the line
            }
            .buttonStyle(.plain).modifier(ToolbarHover()).help("Line width")
            if !model.undoStack.isEmpty || !model.redoStack.isEmpty {
                plainIcon("arrow.uturn.backward", "Undo (⌘Z)", enabled: !model.undoStack.isEmpty) { undo() }
                plainIcon("arrow.uturn.forward", "Redo (⌘⇧Z)", enabled: !model.redoStack.isEmpty) { model.redo() }
                plainIcon("trash", "Clear the drawing", enabled: !model.marks.isEmpty) {
                    model.typing = nil
                    model.apply([])
                }
            }
            Button("Save") { save() }
                .buttonStyle(.plain)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(model.marks.isEmpty ? .white.opacity(0.35) : .white)
                .padding(.horizontal, 14).frame(height: 34)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(model.marks.isEmpty ? 0.06 : 0.14)))
                .disabled(model.marks.isEmpty && model.typing == nil)
                .help("Save the drawing onto the picture")
            plainIcon("xmark", "Close", enabled: true) { requestClose() }
        }
        .animation(.spring(response: 0.25, dampingFraction: 0.85), value: model.undoStack.isEmpty && model.redoStack.isEmpty)
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(white: 0.13)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.4), radius: 16, y: 6)
    }

    private func plainIcon(_ symbol: String, _ help: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(enabled ? 0.85 : 0.3))
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled)
        .modifier(ToolbarHover())
        .help(help)
        .transition(.scale(scale: 0.6).combined(with: .opacity))
    }

    /// "Discard your annotations?" — shown when closing with unsaved marks.
    private var discardPrompt: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Discard your annotations?").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
            Text("You have unsaved marks on this image. Discarding removes them.")
                .font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Spacer()
                Button("Keep editing") { model.confirmDiscard = false }
                    .buttonStyle(.plain)
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                    .padding(.horizontal, 12).frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.14)))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 1.5))
                Button("Discard") { model.confirmDiscard = false; PreviewController.shared.close() }
                    .buttonStyle(.plain)
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(Color(red: 1, green: 0.45, blue: 0.45))
                    .padding(.horizontal, 12).frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.red.opacity(0.16)))
            }
            .padding(.top, 10)
        }
        .padding(18)
        .frame(width: 360)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(white: 0.17)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.5), radius: 24, y: 8)
    }

    private func toolButton(_ t: DrawTool, _ symbol: String, _ help: String) -> some View {
        Button { commitText(); model.tool = t } label: {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(model.tool == t ? Color(red: 0.45, green: 0.65, blue: 1) : .white.opacity(0.85))
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(model.tool == t ? Color(red: 0.3, green: 0.45, blue: 0.9).opacity(0.22) : .clear))
        }
        .buttonStyle(.plain)
        .modifier(ToolbarHover())
        .help(help)
    }

    // MARK: actions

    private func escape() {
        if model.confirmDiscard { model.confirmDiscard = false; return }
        if model.typing != nil { model.typing = nil; return }
        requestClose()
    }

    /// Closing with unsaved marks asks first.
    private func requestClose() {
        if model.confirmDiscard { return }
        if model.hasUnsaved { model.confirmDiscard = true } else { PreviewController.shared.close() }
    }

    private func resetZoom() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
            model.zoom = 1; model.pan = .zero; model.zoomAnchor = .center
        }
        model.zoomAtPinchStart = 1
    }

    private func undo() {
        if model.typing != nil { model.typing = nil } else { model.undo() }
    }

    /// Draws the marks into the picture at full resolution and puts it back in the chat box.
    private func save() {
        commitText()
        guard !model.marks.isEmpty else { PreviewController.shared.close(); return }
        let px = model.pixelSize
        let r = ImageRenderer(content:
            ZStack(alignment: .topLeading) {
                Image(nsImage: model.image).resizable().frame(width: px.width, height: px.height)
                MarksCanvas(marks: model.marks, size: px).frame(width: px.width, height: px.height)
            }
            .frame(width: px.width, height: px.height)
            .environment(\.colorScheme, .dark))
        r.scale = 1
        guard let cg = r.cgImage,
              let a = QuickChat.shared.replaceAttachment(model.current, with: cg),
              let img = NSImage(contentsOf: a.url) else { return }
        model.current = a
        model.image = img
        model.marks = []
        PreviewController.shared.close()            // saved: back to the chat box
    }
}

/// A soft grey rounded background under a toolbar button while the cursor is over it.
private struct ToolbarHover: ViewModifier {
    @State private var hover = false
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(hover ? 0.1 : 0)))
            .animation(.easeOut(duration: 0.12), value: hover)
            .onHover { hover = $0 }
    }
}

/// The drawing itself, in coordinates relative to the picture (0…1), so it looks the same
/// on screen and in the saved full-size picture.
struct MarksCanvas: View {
    let marks: [Mark]
    let size: CGSize

    var body: some View {
        Canvas { ctx, _ in
            for m in marks {
                let lw = max(1, m.width * size.width)
                func pt(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * size.width, y: p.y * size.height) }
                switch m.kind {
                case .pen(let pts):
                    guard let f = pts.first else { continue }
                    var path = Path()
                    path.move(to: pt(f))
                    if pts.count == 1 { path.addLine(to: pt(f)) }
                    // smooth: curve through the midpoints
                    for i in 1..<max(1, pts.count) {
                        let a = pt(pts[i - 1]), b = pt(pts[i])
                        path.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a)
                    }
                    if let l = pts.last { path.addLine(to: pt(l)) }
                    ctx.stroke(path, with: .color(m.color), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))
                case .box(let a, let b):
                    let r = CGRect(x: min(a.x, b.x) * size.width, y: min(a.y, b.y) * size.height,
                                   width: abs(a.x - b.x) * size.width, height: abs(a.y - b.y) * size.height)
                    ctx.stroke(Path(roundedRect: r, cornerRadius: lw * 1.2), with: .color(m.color),
                               style: StrokeStyle(lineWidth: lw, lineJoin: .round))
                case .text(let p, let s):
                    let fs = max(12, size.width * (0.018 + m.width * 1.5))
                    let t = Text(s).font(.system(size: fs, weight: .semibold)).foregroundColor(m.color)
                    ctx.draw(t, at: CGPoint(x: p.x * size.width, y: p.y * size.height), anchor: .leading)
                }
            }
        }
    }
}

// MARK: - Zoom cursor

extension NSCursor {
    /// Apple's own zoom-in cursor (a magnifier with a plus), from the system's cursor files.
    static let zoomIn: NSCursor = system("zoomin") ?? symbolCursor("plus.magnifyingglass", hot: CGPoint(x: 0.4, y: 0.4))

    /// The crosshair macOS itself uses for ⌘⇧4 screenshots.
    static let screenshot: NSCursor = system("screenshotselection") ?? .crosshair

    /// Loads one of macOS's built-in cursors (HIServices ships them as PDF + hotspot).
    private static func system(_ name: String) -> NSCursor? {
        let dir = "/System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks/HIServices.framework/Versions/A/Resources/cursors/\(name)/"
        guard let img = NSImage(contentsOfFile: dir + "cursor.pdf"), img.size.width > 0 else { return nil }
        let info = NSDictionary(contentsOfFile: dir + "info.plist")
        let hx = (info?["hotx"] as? NSNumber).map { CGFloat($0.doubleValue) } ?? img.size.width / 2
        let hy = (info?["hoty"] as? NSNumber).map { CGFloat($0.doubleValue) } ?? img.size.height / 2
        return NSCursor(image: img, hotSpot: NSPoint(x: hx, y: hy))
    }

    /// A pen for drawing, tip at the bottom left.
    static let pen: NSCursor = symbolCursor("pencil", hot: CGPoint(x: 0.08, y: 0.92))

    /// An SF Symbol as a cursor: black glyph with a white outline, with room so nothing is cut off.
    private static func symbolCursor(_ name: String, hot: CGPoint) -> NSCursor {
        let pt: CGFloat = 16
        func glyph(_ color: NSColor, _ weight: NSFont.Weight) -> NSImage? {
            NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: pt, weight: weight)
                    .applying(.init(paletteColors: [color])))
        }
        guard let black = glyph(.black, .semibold), let white = glyph(.white, .black) else { return .crosshair }
        let pad: CGFloat = 3
        let size = NSSize(width: ceil(black.size.width) + pad * 2, height: ceil(black.size.height) + pad * 2)
        let img = NSImage(size: size, flipped: false) { _ in
            let r = NSRect(x: pad, y: pad, width: black.size.width, height: black.size.height)
            for (dx, dy) in [(-1.0, 0.0), (1, 0), (0, -1), (0, 1), (-0.7, -0.7), (0.7, 0.7), (-0.7, 0.7), (0.7, -0.7)] {
                white.draw(in: r.offsetBy(dx: dx, dy: dy))
            }
            black.draw(in: r)
            return true
        }
        return NSCursor(image: img, hotSpot: NSPoint(x: size.width * hot.x, y: size.height * hot.y))
    }
}
