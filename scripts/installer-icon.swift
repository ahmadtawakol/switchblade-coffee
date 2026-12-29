// Render a complete macOS .iconset without fonts, asset downloads or a display.
// xcrun swift scripts/installer-icon.swift build/Coffee.iconset
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: installer-icon.swift <output.iconset>\n", stderr)
    exit(64)
}
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    let rgb = [16,8,0].map { CGFloat((hex >> $0) & 255) / 255 }
    return CGColor(colorSpace: space, components: rgb + [alpha])!
}

func surface(_ size: Int) -> CGContext {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                        bytesPerRow: size * 4, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))
    return ctx
}

func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

func path(_ draw: (CGMutablePath) -> Void) -> CGPath {
    let p = CGMutablePath()
    draw(p)
    p.closeSubpath()
    return p
}

func oval(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGPath {
    CGPath(ellipseIn: CGRect(x: x, y: y, width: w, height: h), transform: nil)
}

// Continuous corners easing into the straight edges of the macOS tile.
let tile = path { p in
    p.move(to: pt(624,100))
    for i in 0..<4 {
        let t = CGAffineTransform(translationX: 512,y: 512)
            .rotated(by: CGFloat(i) * .pi / 2).translatedBy(x: -512,y: -512)
        p.addCurve(to: pt(802,117), control1: pt(715,100), control2: pt(760,100), transform:t)
        p.addCurve(to: pt(907,222), control1: pt(851,137), control2: pt(887,173), transform:t)
        p.addCurve(to: pt(924,400), control1: pt(924,264), control2: pt(924,309), transform:t)
        p.addLine(to: pt(924,624), transform:t)
    }
}

func render(_ size: Int) -> CGImage {
    let small = size <= 32
    let n = max(size, 256)
    let scale = CGFloat(n) / 1024
    let c = surface(n)
    c.translateBy(x: 0, y: CGFloat(n))
    c.scaleBy(x: scale, y: -scale)
    func fill(_ p: CGPath, _ ink: CGColor) {
        c.addPath(p)
        c.setFillColor(ink)
        c.fillPath(using: .evenOdd)
    }
    func shade(_ p: CGPath, _ from: CGPoint, _ to: CGPoint, _ colors: [Int]) {
        c.saveGState()
        c.addPath(p)
        c.clip(using: .evenOdd)
        let gradient = CGGradient(colorsSpace: space, colors: colors.map { color($0) } as CFArray, locations: nil)!
        c.drawLinearGradient(gradient, start: from, end: to, options: [.drawsBeforeStartLocation,.drawsAfterEndLocation])
        c.restoreGState()
    }
    func shadow(_ p: CGPath, dy: CGFloat, blur: CGFloat, opacity: CGFloat) {
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0,height: -dy*scale), blur: blur*scale, color: color(0x0E0401,opacity))
        fill(p, color(0x241210))
        c.restoreGState()
    }

    shadow(tile, dy: 16, blur: 28, opacity: 0.33)
    shade(tile, pt(360,100), pt(615,933), [0x583223,0x381C17,0x201113,0x180F11])
    c.saveGState()
    c.addPath(tile)
    c.clip()
    let glow = CGGradient(colorsSpace: space, colors: [color(0xFFA54B,0.24),color(0xFF7B16,0)] as CFArray, locations:nil)!
    c.drawRadialGradient(glow, startCenter: pt(430,580), startRadius: 0,
                         endCenter: pt(430,580), endRadius: 425, options: [])
    c.addPath(tile)
    c.setStrokeColor(color(0xFFDCAD,0.23))
    c.setLineWidth(6)
    c.strokePath()
    c.restoreGState()

    let handle = path { p in
        p.move(to: pt(628,436))
        p.addCurve(to: pt(801,546), control1: pt(744,394), control2: pt(807,441))
        p.addCurve(to: pt(602,721), control1: pt(796,646), control2: pt(711,723))
        p.closeSubpath()
        p.move(to: pt(636,505))
        p.addCurve(to: pt(739,548), control1: pt(702,474), control2: pt(745,478))
        p.addCurve(to: pt(621,650), control1: pt(735,602), control2: pt(684,647))
    }
    let cup = path { p in
        p.move(to: pt(239,433))
        p.addCurve(to: pt(666,433), control1: pt(239,340), control2: pt(666,340))
        p.addLine(to: pt(643,665))
        p.addCurve(to: pt(452,794), control1: pt(633,761), control2: pt(574,794))
        p.addCurve(to: pt(262,665), control1: pt(330,794), control2: pt(272,761))
    }
    shadow(handle, dy: 18,blur: 22,opacity: 0.50)
    shade(handle, pt(721,421), pt(645,722), [0xFFE3A0,0xFFBB44,0xE3801B,0x9F4413])
    shadow(cup, dy: 24,blur: 30,opacity: 0.6)
    shade(cup, pt(418,409), pt(486,805), [0xFFE6A5,0xFFCD61,0xFFAC25,0xF98C0B,0xCE5412])

    if !small {
        // A narrow reflection following the curve of the glaze.
        let glint = path { p in
            p.move(to: pt(269,491))
            p.addQuadCurve(to: pt(305,505), control: pt(287,501))
            p.addLine(to: pt(317,671))
            p.addQuadCurve(to: pt(343,734), control: pt(320,714))
            p.addQuadCurve(to: pt(284,652), control: pt(292,711))
        }
        fill(glint, color(0xFFF6C8,0.32))
    }

    // A single dark aperture keeps the rim readable down to 16 pixels.
    let rim = oval(239,363,427,142)
    shade(rim, pt(423,362), pt(434,495), [0xFFFFD6,0xFFEBB1,0xFFE389])
    let opening = small ? oval(269,396,367,78) : oval(269,387,367,91)
    shade(opening, pt(450,386), pt(450,482), [0x843610,0x401C0F,0x1E0F0B])
    if !small {
        c.saveGState()
        c.addPath(opening)
        c.clip()
        shade(oval(279,418,347,80), pt(438,418), pt(455,480), [0x30120C,0x542313])
        c.restoreGState()
    }

    // Each curl tapers at both ends. Fewer, heavier shapes at small sizes.
    func steam(_ x: CGFloat, _ top: CGFloat, _ height: CGFloat, _ width: CGFloat) {
        let w = width, h = height
        let curl = path { p in
            p.move(to: pt(x+0.31*w,top))
            p.addCurve(to: pt(x+0.27*w,top+0.50*h), control1: pt(x-0.05*w,top+0.23*h), control2: pt(x+0.01*w,top+0.29*h))
            p.addCurve(to: pt(x-0.17*w,top+h), control1: pt(x+0.51*w,top+0.71*h), control2: pt(x+0.36*w,top+0.9*h))
            p.addCurve(to: pt(x-0.28*w,top+0.54*h), control1: pt(x+0.04*w,top+0.79*h), control2: pt(x-0.06*w,top+0.72*h))
            p.addCurve(to: pt(x+0.31*w,top), control1: pt(x-0.65*w,top+0.25*h), control2: pt(x-0.22*w,top+0.08*h))
        }
        shade(curl, pt(x,top), pt(x,top+height), [0xFFF7C5,0xFFC858,0xFF9820])
    }
    if small {
        steam(382,202,143,122)
        steam(524,180,165,122)
    } else {
        steam(343,215,126,84)
        steam(452,170,159,98)
        steam(561,215,126,84)
    }

    let image = c.makeImage()!
    if n == size { return image }
    let reduced = surface(size)
    reduced.interpolationQuality = .high
    reduced.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
    return reduced.makeImage()!
}

for points in [16,32,128,256,512] {
    for factor in [1,2] {
        let filename = "icon_\(points)x\(points)\(factor == 2 ? "@2x" : "").png"
        let url = directory.appendingPathComponent(filename)
        guard let out = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(out, render(points * factor), nil)
        guard CGImageDestinationFinalize(out) else { throw CocoaError(.fileWriteUnknown) }
    }
}
