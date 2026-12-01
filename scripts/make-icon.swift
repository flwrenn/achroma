// Draws Achroma's app icon: the window's glowing orb on its warm dark base, in the macOS icon shape.
// Usage: swift scripts/make-icon.swift <out.png> [size]
import AppKit

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    FileHandle.standardError.write("usage: make-icon.swift <out.png> [size]\n".data(using: .utf8)!)
    exit(2)
}
let side = arguments.count > 2 ? Int(arguments[2]) ?? 1024 : 1024
let scale = CGFloat(side) / 1024

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

let space = CGColorSpace(name: CGColorSpace.sRGB)!
guard
    let context = CGContext(
        data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )
else { exit(1) }
context.scaleBy(x: scale, y: scale)

func radial(_ colors: [CGColor], _ locations: [CGFloat], center: CGPoint, radius: CGFloat, startCenter: CGPoint? = nil)
{
    let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations)!
    context.drawRadialGradient(
        gradient, startCenter: startCenter ?? center, startRadius: 0, endCenter: center, endRadius: radius,
        options: [.drawsAfterEndLocation]
    )
}

// Apple's icon grid: an 824 pt body inset 100 pt on a 1024 canvas.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

// Drop shadow under the body, as macOS icons have.
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0x000000, 0.45))
context.addPath(bodyPath)
context.setFillColor(rgb(0x17130F))
context.fillPath()
context.restoreGState()

context.saveGState()
context.addPath(bodyPath)
context.clip()

// Base: the window's #17130F, a touch lighter at the top.
let base = CGGradient(colorsSpace: space, colors: [rgb(0x221B15), rgb(0x110E0B)] as CFArray, locations: [0, 1])!
context.drawLinearGradient(base, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

let orbCenter = CGPoint(x: 512, y: 530)
let orbRadius: CGFloat = 196

// Room glow behind the orb.
radial([rgb(0xF29A3A, 0.42), rgb(0xF29A3A, 0.14), rgb(0xF29A3A, 0)], [0, 0.45, 1], center: orbCenter, radius: 430)

// Orb bloom.
context.saveGState()
context.setShadow(offset: .zero, blur: 90, color: rgb(0xF5A04A, 0.85))
context.addEllipse(
    in: CGRect(x: orbCenter.x - orbRadius, y: orbCenter.y - orbRadius, width: orbRadius * 2, height: orbRadius * 2))
context.setFillColor(rgb(0xE88B37))
context.fillPath()
context.restoreGState()

// Orb body: a warm sphere lit from the upper left, as in the app.
context.saveGState()
context.addEllipse(
    in: CGRect(x: orbCenter.x - orbRadius, y: orbCenter.y - orbRadius, width: orbRadius * 2, height: orbRadius * 2))
context.clip()
radial(
    [rgb(0xFFF6EA), rgb(0xF9C27F), rgb(0xEC9443), rgb(0xC9692A)],
    [0, 0.28, 0.66, 1],
    center: orbCenter, radius: orbRadius * 1.08,
    startCenter: CGPoint(x: orbCenter.x - 62, y: orbCenter.y + 70)
)
context.restoreGState()

// A faint rim keeps the body crisp against a dark Dock.
context.restoreGState()
context.addPath(bodyPath)
context.setStrokeColor(rgb(0xFFFFFF, 0.07))
context.setLineWidth(3)
context.strokePath()

guard let image = context.makeImage(),
    let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
else { exit(1) }
try png.write(to: URL(fileURLWithPath: arguments[1]))
