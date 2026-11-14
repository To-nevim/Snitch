// Draws the Snitch app icon and writes Resources/AppIcon.icns.
// Run from the repo root:  swift scripts/make-icon.swift
import AppKit

func drawIcon(size: Int) -> CGImage {
    let s = CGFloat(size)
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: s / 1024, y: s / 1024)

    // Standard macOS icon shape: 824pt rounded square on a 1024pt canvas.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: CGColor(gray: 0, alpha: 0.3))
    ctx.addPath(shape)
    ctx.setFillColor(CGColor(srgbRed: 0.1, green: 0.05, blue: 0.2, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    let colors = [
        CGColor(srgbRed: 1.0, green: 0.36, blue: 0.42, alpha: 1),
        CGColor(srgbRed: 1.0, green: 0.18, blue: 0.47, alpha: 1),
        CGColor(srgbRed: 0.42, green: 0.14, blue: 0.72, alpha: 1),
    ]
    let gradient = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: [0, 0.45, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 200, y: 924), end: CGPoint(x: 824, y: 100), options: [])
    let glow = CGGradient(colorsSpace: nil, colors: [CGColor(gray: 1, alpha: 0.28), CGColor(gray: 1, alpha: 0)] as CFArray,
                          locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 330, y: 820), startRadius: 0,
                           endCenter: CGPoint(x: 330, y: 820), endRadius: 520, options: [])
    ctx.restoreGState()

    // Viewfinder corners.
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
    ctx.setLineWidth(58)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 18, color: CGColor(gray: 0, alpha: 0.25))
    let frame = body.insetBy(dx: 190, dy: 190)
    let arm: CGFloat = 118, radius: CGFloat = 56
    for (corner, dx, dy) in [(CGPoint(x: frame.minX, y: frame.minY), 1.0, 1.0), (CGPoint(x: frame.maxX, y: frame.minY), -1.0, 1.0),
                             (CGPoint(x: frame.minX, y: frame.maxY), 1.0, -1.0), (CGPoint(x: frame.maxX, y: frame.maxY), -1.0, -1.0)] {
        ctx.move(to: CGPoint(x: corner.x + arm * dx, y: corner.y))
        ctx.addArc(tangent1End: corner, tangent2End: CGPoint(x: corner.x, y: corner.y + arm * dy), radius: radius)
        ctx.addLine(to: CGPoint(x: corner.x, y: corner.y + arm * dy))
    }
    ctx.strokePath()

    // The eye in the middle: Snitch is watching.
    let centre = CGPoint(x: body.midX, y: body.midY)
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: centre.x - 92, y: centre.y - 92, width: 184, height: 184))
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    ctx.setFillColor(CGColor(srgbRed: 0.36, green: 0.1, blue: 0.5, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: centre.x - 44, y: centre.y - 44, width: 88, height: 88))
    ctx.setFillColor(CGColor(gray: 1, alpha: 0.95))
    ctx.fillEllipse(in: CGRect(x: centre.x + 4, y: centre.y + 6, width: 28, height: 28))

    return ctx.makeImage()!
}

let fm = FileManager.default
let iconset = URL(fileURLWithPath: "Resources/AppIcon.iconset")
try? fm.removeItem(at: iconset)
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)

for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let image = drawIcon(size: points * scale)
    let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
    let rep = NSBitmapImageRep(cgImage: image)
    try rep.representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
}

let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"]
try task.run()
task.waitUntilExit()
try? fm.removeItem(at: iconset)
print(task.terminationStatus == 0 ? "wrote Resources/AppIcon.icns" : "iconutil failed")
