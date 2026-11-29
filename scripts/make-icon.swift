// Draws the Notcha app icon (1024×1024 PNG): a white notch shape on black, dot grid, faint scanlines.
// Usage: swift scripts/make-icon.swift out.png
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let S: CGFloat = 1024
let cs = CGColorSpaceCreateDeviceRGB()
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.translateBy(x: 0, y: S); ctx.scaleBy(x: 1, y: -1)          // y down, like the drawing

// macOS icon grid: an 824 pt rounded square centred in 1024
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.addPath(bodyPath); ctx.clip()
let bg = CGGradient(colorsSpace: cs, colors: [CGColor(gray: 0.07, alpha: 1), CGColor(gray: 0.0, alpha: 1)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])

// the design, drawn in a 630-unit square mapped onto the body
let k = body.width / 630
func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: body.minX + x * k, y: body.minY + y * k) }

// dot grid
for gx in stride(from: 24.0, through: 610.0, by: 116.5) {
    for gy in stride(from: 15.0, through: 610.0, by: 116.5) {
        let p = P(gx, gy)
        ctx.setFillColor(CGColor(red: 0.75, green: 0.8, blue: 0.95, alpha: 0.28))
        ctx.fillEllipse(in: CGRect(x: p.x - 2.6, y: p.y - 2.6, width: 5.2, height: 5.2))
    }
}

// the shape: two ears and the notch body, joined with soft fillets
let r: CGFloat = 24, f: CGFloat = 22
let top: CGFloat = 190, earBottom: CGFloat = 309, bodyTop: CGFloat = 302, bottom: CGFloat = 420
let L0: CGFloat = 84, L1: CGFloat = 200, R0: CGFloat = 430, R1: CGFloat = 546
let s = CGMutablePath()
s.move(to: P(L0 + r, top))
s.addLine(to: P(L1 - r, top)); s.addQuadCurve(to: P(L1, top + r), control: P(L1, top))
s.addLine(to: P(L1, bodyTop - f)); s.addQuadCurve(to: P(L1 + f, bodyTop), control: P(L1, bodyTop))
s.addLine(to: P(R0 - f, bodyTop)); s.addQuadCurve(to: P(R0, bodyTop - f), control: P(R0, bodyTop))
s.addLine(to: P(R0, top + r)); s.addQuadCurve(to: P(R0 + r, top), control: P(R0, top))
s.addLine(to: P(R1 - r, top)); s.addQuadCurve(to: P(R1, top + r), control: P(R1, top))
s.addLine(to: P(R1, earBottom - r)); s.addQuadCurve(to: P(R1 - r, earBottom), control: P(R1, earBottom))
s.addLine(to: P(R0 + f, earBottom)); s.addQuadCurve(to: P(R0, earBottom + f), control: P(R0, earBottom))
s.addLine(to: P(R0, bottom - r)); s.addQuadCurve(to: P(R0 - r, bottom), control: P(R0, bottom))
s.addLine(to: P(L1 + r, bottom)); s.addQuadCurve(to: P(L1, bottom - r), control: P(L1, bottom))
s.addLine(to: P(L1, earBottom + f)); s.addQuadCurve(to: P(L1 - f, earBottom), control: P(L1, earBottom))
s.addLine(to: P(L0 + r, earBottom)); s.addQuadCurve(to: P(L0, earBottom - r), control: P(L0, earBottom))
s.addLine(to: P(L0, top + r)); s.addQuadCurve(to: P(L0 + r, top), control: P(L0, top))
s.closeSubpath()

// soft glow, then the white fill
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 40, color: CGColor(red: 0.75, green: 0.85, blue: 1, alpha: 0.25))
ctx.addPath(s); ctx.setFillColor(CGColor(red: 0.95, green: 0.96, blue: 0.98, alpha: 1)); ctx.fillPath()
ctx.restoreGState()
// scanlines inside the shape (the screen-photo look)
ctx.saveGState()
ctx.addPath(s); ctx.clip()
let g = CGGradient(colorsSpace: cs, colors: [CGColor(gray: 1, alpha: 1), CGColor(red: 0.88, green: 0.9, blue: 0.94, alpha: 1)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(g, start: P(0, top), end: P(0, bottom), options: [])
ctx.setFillColor(CGColor(gray: 0.55, alpha: 0.07))
var y = body.minY
while y < body.maxY { ctx.fill(CGRect(x: body.minX, y: y, width: body.width, height: 2)); y += 5 }
ctx.restoreGState()
// a hairline of colour fringe on the edge, like the photo
ctx.addPath(s); ctx.setStrokeColor(CGColor(red: 0.7, green: 0.8, blue: 1, alpha: 0.35)); ctx.setLineWidth(2); ctx.strokePath()
ctx.restoreGState()

// thin rim on the rounded square
ctx.addPath(bodyPath); ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.08)); ctx.setLineWidth(2); ctx.strokePath()

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
