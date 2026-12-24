// Draws the app icon: swift App/icon.swift <folder>.iconset, then iconutil -c icns.
// Run by hand when the design changes; App/AppIcon.icns is kept in the repository.
import AppKit
typealias C = CGContext
func rgb(_ h: Int, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: CGFloat(h >> 16 & 255)/255, green: CGFloat(h >> 8 & 255)/255, blue: CGFloat(h & 255)/255, alpha: a) }
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rr(_ r: CGRect, _ k: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil) }
func shadow(_ c: C, _ y: CGFloat, _ b: CGFloat, _ a: CGFloat) {
    let s = hypot(c.ctm.a, c.ctm.b)
    c.setShadow(offset: CGSize(width: 0, height: -y * s), blur: b * s, color: rgb(0, a))
}
// 1024 grid, 824 plate, origin at the bottom left
func plate(_ c: C, _ top: Int, _ bottom: Int, _ draw: () -> Void) {
    let p = rr(CGRect(x: 100, y: 100, width: 824, height: 824), 186)
    c.saveGState(); shadow(c, 10, 22, 0.3); c.addPath(p); c.setFillColor(rgb(bottom)); c.fillPath(); c.restoreGState()
    c.saveGState(); c.addPath(p); c.clip()
    c.drawLinearGradient(CGGradient(colorsSpace: space, colors: [rgb(top), rgb(bottom)] as CFArray, locations: [0, 1])!, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    draw(); c.restoreGState()
}
func sheet(_ c: C, _ r: CGRect, angle: CGFloat, _ color: Int, _ inside: () -> Void = {}) {
    c.saveGState(); c.translateBy(x: r.midX, y: r.midY); c.rotate(by: angle * .pi / 180); c.translateBy(x: -r.midX, y: -r.midY)
    c.saveGState(); shadow(c, 10, 26, 0.32); c.addPath(rr(r, 26)); c.setFillColor(rgb(color)); c.fillPath(); c.restoreGState()
    inside(); c.restoreGState()
}
func stroke(_ c: C, _ w: CGFloat, _ color: Int, _ pts: [CGPoint]) {
    c.setLineWidth(w); c.setLineCap(.round); c.setLineJoin(.round); c.setStrokeColor(rgb(color)); c.addLines(between: pts); c.strokePath()
}
func feynman(_ c: C, _ x: CGFloat, _ y: CGFloat, _ s: CGFloat, _ line: Int, _ wave: Int) {
    func p(_ a: CGFloat, _ b: CGFloat) -> CGPoint { CGPoint(x: x + a * s, y: y + b * s) }
    stroke(c, 0.105 * s, line, [p(-1, 0.72), p(-0.46, 0), p(-1, -0.72)])
    stroke(c, 0.105 * s, line, [p(1, 0.72), p(0.46, 0), p(1, -0.72)])
    stroke(c, 0.095 * s, wave, (0...90).map { let t = CGFloat($0)/90; return p(-0.46 + 0.92 * t, 0.15 * sin(t * 6 * .pi)) })
    c.setFillColor(rgb(line)); for a in [-0.46, 0.46] as [CGFloat] { c.fillEllipse(in: CGRect(x: x + a*s - 0.1*s, y: y - 0.1*s, width: 0.2*s, height: 0.2*s)) }
}
func bar(_ c: C, _ r: CGRect, _ color: Int) { c.addPath(rr(r, r.height/2)); c.setFillColor(rgb(color)); c.fillPath() }

func icon(_ c: C) { plate(c, 0x3E7BD6, 0x173A7E) {
    let r = CGRect(x: 292, y: 212, width: 440, height: 580)
    sheet(c, r, angle: 11, 0xA9C4EE); sheet(c, r, angle: 4, 0xD6E3F8)
    sheet(c, r, angle: -4, 0xFFFFFF) {
        bar(c, CGRect(x: 346, y: 700, width: 332, height: 34), 0x24427A)
        feynman(c, 512, 530, 158, 0x24427A, 0xE4572E)
        for (i, w) in [332, 332, 210].enumerated() { bar(c, CGRect(x: 346, y: 340 - CGFloat(i) * 46, width: CGFloat(w), height: 20), 0xB4C0D4) }
    } } }

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for (points, scale) in [16, 32, 128, 256, 512].flatMap({ p in [(p, 1), (p, 2)] }) {
    let n = points * scale
    let c = C(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: CGFloat(n) / 1024, y: CGFloat(n) / 1024)
    icon(c)
    let name = "icon_\(points)x\(points)" + (scale == 2 ? "@2x" : "") + ".png"
    try NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: folder.appending(path: name))
}
