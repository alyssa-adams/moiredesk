// meltdemo: renders the screensaver's melt of a made-up desktop to PNG frames, for the README's
// animation (docs/melt.gif). No real screen is captured: the desktop below is drawn here
// (wallpaper, menu bar, three windows and a dock, all invented), and the screensaver's own
// renderer melts it.
//
//   ./build.sh meltdemo            builds this and renders build/melt-frames (seed 23, 30 s)
//   tools/make_melt_gif.sh         turns those frames into docs/melt.gif (needs ffmpeg)
//
//   meltdemo <out dir> [seed] [seconds] [every]
//     frames:   <out>/frames/f0000.png ... (one per `every` melt steps at 30 steps/s, 720 x 450)
//     preview:  <out>/seeds.png (six other seeds at 10 s, to pick a nicer waterfall layout)

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

@main
enum MeltDemo {
    static let W = 1440, H = 900          // the made-up screen, in pixels (16:10)
    static let outW = 720                 // frame width written to disk

    static func main() {
        let args = CommandLine.arguments
        guard args.count >= 2 else { print("usage: meltdemo <out dir> [seed] [seconds] [every]"); exit(1) }
        let out = URL(fileURLWithPath: args[1])
        let seed = args.count > 2 ? Float(args[2]) ?? 7 : 7
        let seconds = args.count > 3 ? Double(args[3]) ?? 20 : 20
        let every = args.count > 4 ? Int(args[4]) ?? 3 : 3
        let frames = out.appendingPathComponent("frames")
        try? FileManager.default.removeItem(at: frames)
        try? FileManager.default.createDirectory(at: frames, withIntermediateDirectories: true)

        let desktop = fakeDesktop()
        save(desktop, to: out.appendingPathComponent("desktop.png"))
        guard let device = MTLCopyAllDevices().first(where: { !$0.isLowPower }) ?? MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { print("no Metal device (desktop.png written)"); exit(1) }
        print("GPU: \(device.name)")
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let settings = MeltSettings()
        func renderer(_ s: Float) -> MeltRenderer {
            do {
                return try MeltRenderer(device: device, queue: queue, image: desktop, space: space,
                                        origW: W, origH: H, simW: W, simH: H, settings: settings, seed: s)
            } catch { print("renderer: \(error)"); exit(1) }
        }
        guard let target = makeTarget(device) else { print("no target texture"); exit(1) }

        // The frames
        let r = renderer(seed)
        let steps = Int(seconds * 30)
        var n = 0
        for i in 0...steps {
            guard let cb = queue.makeCommandBuffer() else { exit(1) }
            if i > 0 { r.encodeStep(cb, dt: 1.0 / 30) }
            let keep = i % every == 0
            if keep { encodeShow(r, cb, target) }
            cb.commit()
            cb.waitUntilCompleted()
            if keep, let img = readBack(target) {
                save(img, to: frames.appendingPathComponent(String(format: "f%04d.png", n)), width: outW)
                n += 1
            }
        }
        print("wrote \(n) frames of seed \(Int(seed)) (\(seconds) s of melt) to \(frames.path)")

        // Six other seeds at 10 s, side by side
        let seeds: [Float] = [11, 23, 42, 77, 101, 314]
        let tw = 480, th = 300
        guard let sheet = CGContext(data: nil, width: tw * 3, height: th * 2, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(1) }
        sheet.interpolationQuality = .high
        for (k, s) in seeds.enumerated() {
            let r = renderer(s)
            for _ in 0..<300 {
                guard let cb = queue.makeCommandBuffer() else { exit(1) }
                r.encodeStep(cb, dt: 1.0 / 30)
                cb.commit()
            }
            guard let cb = queue.makeCommandBuffer() else { exit(1) }
            encodeShow(r, cb, target)
            cb.commit()
            cb.waitUntilCompleted()
            if let img = readBack(target) {
                sheet.draw(img, in: CGRect(x: (k % 3) * tw, y: (1 - k / 3) * th, width: tw, height: th))
            }
        }
        if let img = sheet.makeImage() { save(img, to: out.appendingPathComponent("seeds.png")) }
        print("seeds \(seeds.map { Int($0) }) at 10 s: \(out.appendingPathComponent("seeds.png").path)")
    }

    // MARK: the made-up desktop

    static func fakeDesktop() -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(H))          // top-left origin, like a screen
        ctx.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        func col(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                    blue: CGFloat(hex & 255) / 255, alpha: a)
        }
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect { NSRect(x: x, y: y, width: w, height: h) }
        func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ font: NSFont, _ c: NSColor) {
            (s as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor: c])
        }

        // Wallpaper: a soft gradient with three colour blobs
        NSGradient(colors: [col(0x16286b), col(0x3b7ddd), col(0xf3a65c)], atLocations: [0, 0.55, 1],
                   colorSpace: .sRGB)!.draw(in: rect(0, 0, CGFloat(W), CGFloat(H)), angle: -35)
        for (x, y, r, c) in [(260.0, 700.0, 330.0, 0xff4fa3), (1220.0, 180.0, 300.0, 0x2fe0c4), (900.0, 820.0, 260.0, 0xffd34f)] as [(CGFloat, CGFloat, CGFloat, UInt32)] {
            NSGradient(colors: [col(c, 0.75), col(c, 0)])!.draw(fromCenter: NSPoint(x: x, y: y), radius: 0,
                                                                 toCenter: NSPoint(x: x, y: y), radius: r, options: [])
        }

        // Menu bar
        col(0xffffff, 0.72).setFill()
        rect(0, 0, CGFloat(W), 26).fill()
        text("Melt", 18, 4, .boldSystemFont(ofSize: 13), col(0x111111))
        text("File      Edit      View      Window      Help", 70, 4, .systemFont(ofSize: 13), col(0x111111))
        text("Mon 9:41", CGFloat(W) - 82, 4, .systemFont(ofSize: 13), col(0x111111))

        // A window: shadow, rounded body, title bar with the three buttons
        func window(_ f: NSRect, body: NSColor, bar: NSColor, title: String, ink: NSColor) {
            NSGraphicsContext.saveGraphicsState()
            let sh = NSShadow()
            sh.shadowColor = col(0x000000, 0.45); sh.shadowBlurRadius = 30; sh.shadowOffset = NSSize(width: 0, height: 12)
            sh.set()
            body.setFill()
            NSBezierPath(roundedRect: f, xRadius: 12, yRadius: 12).fill()
            NSGraphicsContext.restoreGraphicsState()
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: f, xRadius: 12, yRadius: 12).addClip()
            bar.setFill()
            rect(f.minX, f.minY, f.width, 30).fill()
            NSGraphicsContext.restoreGraphicsState()
            for (i, c) in [0xff5f57, 0xfebc2e, 0x28c840].enumerated() {
                col(UInt32(c)).setFill()
                NSBezierPath(ovalIn: rect(f.minX + 14 + CGFloat(i) * 20, f.minY + 9, 12, 12)).fill()
            }
            let font = NSFont.boldSystemFont(ofSize: 13)
            let w = (title as NSString).size(withAttributes: [.font: font]).width
            text(title, f.midX - w / 2, f.minY + 7, font, ink)
        }

        // A notes window
        let notes = rect(80, 70, 560, 430)
        window(notes, body: col(0xfdfdf8), bar: col(0xecebe4), title: "Notes", ink: col(0x444444))
        text("Things to try", notes.minX + 28, notes.minY + 50, .boldSystemFont(ofSize: 24), col(0x1d1d1f))
        let bullets = ["Melt a screen full of colour", "Tune the waterfalls on the tuning page",
                       "Leave it running overnight", "Watch the rainbow behind the screen"]
        for (i, b) in bullets.enumerated() {
            text("•  " + b, notes.minX + 30, notes.minY + 100 + CGFloat(i) * 34, .systemFont(ofSize: 17), col(0x2b2b2e))
        }
        let filler = "Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore magna aliqua."
        let para = NSMutableParagraphStyle(); para.lineSpacing = 5
        (filler as NSString).draw(in: rect(notes.minX + 30, notes.minY + 250, notes.width - 60, 160),
                                  withAttributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: col(0x6e6e73),
                                                   .paragraphStyle: para])

        // A photo window: a sunset
        let photo = rect(960, 80, 400, 330)
        window(photo, body: col(0x2a2a2e), bar: col(0x3a3a3f), title: "sunset.jpg", ink: col(0xdddddd))
        let pic = rect(photo.minX + 10, photo.minY + 40, photo.width - 20, photo.height - 50)
        NSGradient(colors: [col(0x3a1c71), col(0xd76d77), col(0xffaf7b)])!.draw(in: pic, angle: -90)
        col(0xfff1a8).setFill()
        NSBezierPath(ovalIn: rect(pic.midX - 50, pic.minY + 120, 100, 100)).fill()
        let hills = NSBezierPath()
        hills.move(to: NSPoint(x: pic.minX, y: pic.maxY))
        for (dx, dy) in [(0.0, 190.0), (70.0, 150.0), (150.0, 200.0), (230.0, 140.0), (300.0, 185.0), (380.0, 160.0)] as [(CGFloat, CGFloat)] {
            hills.line(to: NSPoint(x: pic.minX + dx, y: pic.minY + dy))
        }
        hills.line(to: NSPoint(x: pic.maxX, y: pic.maxY))
        hills.close()
        col(0x241a3d).setFill()
        hills.fill()

        // A terminal
        let term = rect(500, 380, 700, 360)
        window(term, body: col(0x1e1f24), bar: col(0x2d2e34), title: "Terminal", ink: col(0xcccccc))
        let mono = NSFont.monospacedSystemFont(ofSize: 15, weight: .regular)
        let lines: [(String, UInt32)] = [
            ("$ ./build.sh install", 0xffffff),
            ("compiling for x86_64 (this can take a few minutes)...", 0x9be59b),
            ("compiling for arm64 (this can take a few minutes)...", 0x9be59b),
            ("built build/MoireDesk.app (x86_64 arm64)", 0x9be59b),
            ("installed ~/Applications/MoireDesk.app", 0x9be59b),
            ("look for the hexagon icon in the menu bar", 0x9be59b),
            ("$ ", 0xffffff),
        ]
        for (i, (s, c)) in lines.enumerated() {
            text(s, term.minX + 20, term.minY + 48 + CGFloat(i) * 26, mono, col(c))
        }
        col(0xdddddd).setFill()
        rect(term.minX + 40, term.minY + 48 + CGFloat(lines.count - 1) * 26 + 2, 9, 18).fill()

        // A dock with plain coloured icons
        let icons: [(UInt32, UInt32)] = [(0x4facfe, 0x00f2fe), (0xf093fb, 0xf5576c), (0x43e97b, 0x38f9d7), (0xfa709a, 0xfee140),
                                         (0x30cfd0, 0x330867), (0xa18cd1, 0xfbc2eb), (0xff9a44, 0xfc6076), (0x667eea, 0x764ba2)]
        let size: CGFloat = 52, gap: CGFloat = 12
        let dockW = CGFloat(icons.count) * (size + gap) + gap
        let dock = rect((CGFloat(W) - dockW) / 2, CGFloat(H) - size - 26, dockW, size + 16)
        col(0xffffff, 0.35).setFill()
        NSBezierPath(roundedRect: dock, xRadius: 18, yRadius: 18).fill()
        for (i, (a, b)) in icons.enumerated() {
            let f = rect(dock.minX + gap + CGFloat(i) * (size + gap), dock.minY + 8, size, size)
            NSGradient(colors: [col(a), col(b)])!.draw(in: NSBezierPath(roundedRect: f, xRadius: 12, yRadius: 12), angle: -60)
        }

        NSGraphicsContext.current = nil
        return ctx.makeImage()!
    }

    // MARK: GPU and files

    static func encodeShow(_ r: MeltRenderer, _ cb: MTLCommandBuffer, _ t: MTLTexture) {
        r.encodeShow(cb, into: t)
        if let b = cb.makeBlitCommandEncoder() { b.synchronize(resource: t); b.endEncoding() }
    }

    static func makeTarget(_ dev: MTLDevice) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: W, height: H, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .managed
        return dev.makeTexture(descriptor: d)
    }

    static func readBack(_ t: MTLTexture) -> CGImage? {
        let row = t.width * 4
        var bytes = [UInt8](repeating: 0, count: row * t.height)
        bytes.withUnsafeMutableBytes { t.getBytes($0.baseAddress!, bytesPerRow: row, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0) }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: t.width, height: t.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    static func save(_ img: CGImage, to url: URL, width: Int? = nil) {
        var out = img
        if let w = width, img.width > w {
            let h = img.height * w / img.width
            if let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.interpolationQuality = .high
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
                if let s = ctx.makeImage() { out = s }
            }
        }
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, out, nil)
        CGImageDestinationFinalize(dest)
    }
}
