// Draws the Thoth app icon (1024px PNG) with CoreGraphics: a lapis-blue rounded square,
// a gold speech bubble, and a simple geometric crescent-and-reed glyph inside it.
// Usage: swift make-icon.swift out.png
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: cs, components: [r/255, g/255, b/255, a])! }

// macOS icon grid: 824px rounded square centred in 1024, with a soft drop shadow.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0, 0, 0, 0.35))
ctx.addPath(tilePath); ctx.setFillColor(rgb(20, 40, 110)); ctx.fillPath()
ctx.restoreGState()

// Lapis gradient.
ctx.saveGState(); ctx.addPath(tilePath); ctx.clip()
let lapis = CGGradient(colorsSpace: cs, colors: [rgb(38, 72, 170), rgb(18, 34, 98)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(lapis, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
// Faint gold flecks, like lapis lazuli.
let flecks: [(CGFloat, CGFloat, CGFloat)] = [(230, 760, 7), (790, 820, 5), (840, 300, 6), (180, 260, 5), (700, 180, 4), (300, 860, 4), (880, 600, 4)]
for (x, y, r) in flecks { ctx.setFillColor(rgb(246, 204, 110, 0.9)); ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)) }
ctx.restoreGState()

// Gold speech bubble.
let bubble = CGMutablePath()
bubble.addRoundedRect(in: CGRect(x: 230, y: 330, width: 564, height: 400), cornerWidth: 150, cornerHeight: 150)
bubble.move(to: CGPoint(x: 330, y: 360))
bubble.addLine(to: CGPoint(x: 270, y: 240))
bubble.addLine(to: CGPoint(x: 440, y: 340))
bubble.closeSubpath()
let gold = CGGradient(colorsSpace: cs, colors: [rgb(250, 214, 120), rgb(206, 150, 48)] as CFArray, locations: [0, 1])!
ctx.saveGState(); ctx.addPath(bubble); ctx.clip()
ctx.drawLinearGradient(gold, start: CGPoint(x: 512, y: 730), end: CGPoint(x: 512, y: 240), options: [])
ctx.restoreGState()

// Glyph in lapis on the bubble: Thoth's emblem, a full-moon disk resting in an upturned crescent.
ctx.setFillColor(rgb(24, 46, 124))
let cx: CGFloat = 512, cy: CGFloat = 520
// Crescent: the outer circle minus a "bite" circle shifted upward, so the horns point up.
let outer = CGRect(x: cx - 125, y: cy - 165, width: 250, height: 250)
let bite = CGRect(x: cx - 125, y: cy - 108, width: 250, height: 250)
ctx.saveGState()
ctx.addEllipse(in: outer); ctx.clip()
let cut = CGMutablePath(); cut.addRect(outer); cut.addEllipse(in: bite)
ctx.addPath(cut); ctx.fillPath(using: .evenOdd)
ctx.restoreGState()
// Disk resting in the crescent.
ctx.fillEllipse(in: CGRect(x: cx - 62, y: cy - 30, width: 124, height: 124))

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
