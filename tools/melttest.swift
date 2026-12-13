// melttest: checks the screensaver's GPU code offscreen, on every GPU in this Mac.
//   - compiles the melt's shaders, and their second version, which walks picked colours behind
//     the melting picture (any compile error is printed in full)
//   - the first frame must be the picture itself, pixel for pixel: that is what lets the
//     screensaver begin on the live screen without a jump
//   - melts a made-up desktop for 20 s, once with the rainbow behind and once with picked
//     colours, saves pictures, and times every frame on the GPU
// Usage: melttest <output folder> [screenshot.png]

import AppKit
import CoreGraphics
import ImageIO
import Metal
import UniformTypeIdentifiers

@main
struct MeltTest {
    static var lines: [String] = []
    static func say(_ s: String) { print(s); lines.append(s) }
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    static func main() {
        let args = CommandLine.arguments
        guard args.count >= 2 else { print("usage: melttest <output folder> [screenshot.png]"); exit(2) }
        let out = URL(fileURLWithPath: args[1], isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let shot: CGImage? = args.count >= 3 ? loadImage(args[2]) : nil
        if args.count >= 3 && shot == nil { say("could not read \(args[2]); using the made-up desktop") }

        let devices = MTLCopyAllDevices()
        say("GPUs: " + devices.map { "\($0.name)\($0.isLowPower ? " (low power)" : "")" }.joined(separator: ", "))
        if devices.isEmpty { say("no Metal device") }
        // A Retina screen (the melt is simulated at half its size, as in the app) and a 1x screen
        let screens: [(label: String, w: Int, h: Int, scale: Int)] = [("retina", 3584, 2240, 2), ("1x", 1920, 1080, 1)]
        for dev in devices {
            say("\n=== \(dev.name) ===")
            guard compile(dev) else { continue }
            for sc in screens {
                let img = shot ?? fakeDesktop(sc.w, sc.h)
                let name = "\(slug(dev.name))-\(sc.label)"
                melt(dev, img, sc.w, sc.h, div: sc.scale, picked: false, name: name, out: out)
                melt(dev, img, sc.w, sc.h, div: sc.scale, picked: true, name: name, out: out)
            }
        }
        try? lines.joined(separator: "\n").write(to: out.appendingPathComponent("melt-report.txt"), atomically: true, encoding: .utf8)
        print("\nwrote \(out.path)/melt-report.txt")
    }

    /// Both versions of the melt's shaders. false = the melt can't run on this GPU.
    static func compile(_ dev: MTLDevice) -> Bool {
        do { _ = try MeltPipelines.get(dev) } catch {
            say("melt shaders: FAILED \(error)")
            return false
        }
        say("melt shaders: compiled")
        if let p = try? MeltPipelines.get(dev, picked: true), p.picked {
            say("melt shaders for picked colours: compiled")
        } else {
            say("melt shaders for picked colours: FAILED, so the melt would keep its rainbow: \(MeltPipelines.pickedProblem ?? "?")")
        }
        return true
    }

    static func melt(_ dev: MTLDevice, _ image: CGImage, _ w: Int, _ h: Int, div: Int, picked: Bool, name: String, out: URL) {
        guard let queue = dev.makeCommandQueue() else { return }
        let label = picked ? "melt with picked colours, \(name)" : "melt \(name)"
        var settings = MeltSettings()
        if picked {     // orange, yellow, teal and violet
            settings.behind = MeltColours.values([[1, 0.42, 0.21], [1, 0.82, 0.25], [0.15, 0.68, 0.68], [0.36, 0.25, 0.83]], in: sRGB)
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        let r: MeltRenderer
        do {
            r = try MeltRenderer(device: dev, queue: queue, image: image, space: sRGB,
                                 origW: w, origH: h, simW: w / div, simH: h / div, settings: settings, seed: 4242)
        } catch {
            say("\(label): FAILED \(error)")
            return
        }
        if picked, !r.showsPicked {
            say("\(label): skipped, the shaders for picked colours are not there")
            return
        }
        say(String(format: "%@: setup %.0f ms, simulation %dx%d, screen %dx%d",
                   label, (CFAbsoluteTimeGetCurrent() - t0) * 1000, w / div, h / div, w, h))
        guard let target = makeTarget(dev, w, h) else { return }
        let fps = 30.0
        let snaps: [Double] = picked ? [8, 20] : [0, 3, 8, 20]
        var next = 0
        var times: [Double] = []
        for i in 0...Int(snaps.last! * fps) {
            guard let cb = queue.makeCommandBuffer() else { return }
            if i > 0 { r.encodeStep(cb, dt: Float(1 / fps)) }
            r.encodeShow(cb, into: target)
            let snap = next < snaps.count && Double(i) / fps >= snaps[next] - 1e-6
            if snap || i == 0, let b = cb.makeBlitCommandEncoder() { b.synchronize(resource: target); b.endEncoding() }
            cb.commit()
            cb.waitUntilCompleted()
            if let e = cb.error { say("\(label): GPU error \(e)"); return }
            if i > 0 { times.append(cb.gpuEndTime - cb.gpuStartTime) }
            if i == 0 { firstFrame(target, image, w, h, label) }
            if snap {
                let t = Int(snaps[next])
                let file = "melt-\(picked ? "picked-" : "")\(name)-t\(String(format: "%03d", t))"
                if let img = readBack(target) {
                    save(img, maxWidth: 1792, to: out.appendingPathComponent(file + ".png"))
                    if t == 20, !picked {   // a 1:1 crop, to check that unmelted text stays sharp
                        let crop = img.cropping(to: CGRect(x: w / 16, y: h / 10, width: min(1400, w / 2), height: min(900, h / 2)))
                        if let crop { save(crop, maxWidth: 4000, to: out.appendingPathComponent(file + "-crop1to1.png")) }
                    }
                }
                next += 1
            }
        }
        say("\(label): GPU time per frame (step + show) \(stats(times)); at 30 frames a second a frame may take 33 ms")
    }

    /// The first frame, before any step, against the picture as it was handed to the melt.
    /// The app shows this frame over the live screen, so it has to be the same picture.
    static func firstFrame(_ target: MTLTexture, _ image: CGImage, _ w: Int, _ h: Int, _ label: String) {
        guard let want = bgra(image, w, h) else { say("\(label): first frame not checked (no bitmap)"); return }
        let row = w * 4
        var got = [UInt8](repeating: 0, count: row * h)
        got.withUnsafeMutableBytes { target.getBytes($0.baseAddress!, bytesPerRow: row, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0) }
        var differ = 0, far = 0, worst = 0, atEdge = 0
        for i in stride(from: 0, to: got.count, by: 4) {
            let d = max(abs(Int(got[i]) - Int(want[i])), abs(Int(got[i + 1]) - Int(want[i + 1])), abs(Int(got[i + 2]) - Int(want[i + 2])))
            guard d > 0 else { continue }
            differ += 1
            if d > 1 { far += 1 }
            worst = max(worst, d)
            let x = (i / 4) % w, y = (i / 4) / w
            if x < 2 || y < 2 || x >= w - 2 || y >= h - 2 { atEdge += 1 }
        }
        say("\(label): first frame against the picture: \(differ) of \(w * h) pixels differ (want 0)"
            + (differ > 0 ? ", largest difference \(worst) of 255, \(far) by more than 1, \(atEdge) within 2 pixels of the edge" : ""))
    }

    // MARK: helpers

    /// The picture as MeltRenderer.upload hands it to the GPU: BGRA bytes, w x h, in sRGB
    static func bgra(_ image: CGImage, _ w: Int, _ h: Int) -> [UInt8]? {
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ok: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: sRGB,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? px : nil
    }

    /// A GPU's name as part of a file name: "Intel(R) UHD Graphics 630" gives "intel-r-uhd-graphics-630"
    static func slug(_ s: String) -> String {
        s.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).joined(separator: "-")
    }

    static func stats(_ t: [Double]) -> String {
        guard !t.isEmpty else { return "n/a" }
        let s = t.sorted()
        let ms = { (x: Double) in String(format: "%.2f ms", x * 1000) }
        return "median \(ms(s[s.count / 2])), 95% \(ms(s[min(s.count - 1, s.count * 95 / 100)])), max \(ms(s.last!))"
    }

    static func makeTarget(_ dev: MTLDevice, _ w: Int, _ h: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .managed
        return dev.makeTexture(descriptor: d)
    }

    static func readBack(_ t: MTLTexture) -> CGImage? {
        let row = t.width * 4
        var bytes = [UInt8](repeating: 0, count: row * t.height)
        bytes.withUnsafeMutableBytes { t.getBytes($0.baseAddress!, bytesPerRow: row, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0) }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: t.width, height: t.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row, space: sRGB,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    static func save(_ img: CGImage, maxWidth: Int, to url: URL) {
        var out = img
        if img.width > maxWidth {
            let w = maxWidth, h = img.height * maxWidth / img.width
            if let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.interpolationQuality = .high
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
                if let s = ctx.makeImage() { out = s }
            }
        }
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, out, nil)
        CGImageDestinationFinalize(dest)
    }

    static func loadImage(_ path: String) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// A made-up desktop: a gradient, a menu bar, two windows of text and two shapes. Nothing
    /// real is captured.
    static func fakeDesktop(_ W: Int, _ H: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(H))
        ctx.scaleBy(x: 1, y: -1)                    // top-left origin
        let k = CGFloat(W) / 3584
        func col(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
            CGColor(colorSpace: sRGB, components: [CGFloat((hex >> 16) & 255) / 255, CGFloat((hex >> 8) & 255) / 255, CGFloat(hex & 255) / 255, a])!
        }
        let g = CGGradient(colorsSpace: sRGB, colors: [col(0x1b4fc4), col(0x5aa9f5), col(0xf4b37c)] as CFArray, locations: [0, 0.55, 1])!
        ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: W, y: H), options: [])
        ctx.setFillColor(col(0xf5f5fa, 0.82))
        ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(W), height: 48 * k))

        let ns = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ns
        func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ c: CGColor, mono: Bool = false, bold: Bool = false) {
            let font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: .regular) : NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
            (s as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor: NSColor(cgColor: c)!])
        }
        text("Finder     File     Edit     View     Go     Window     Help", 40 * k, 8 * k, 26 * k, col(0x111111), bold: true)
        let words = "the melt starts from a still of the screen and slowly drips colour waves light".split(separator: " ")
        var seed: UInt64 = 7
        func r() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(seed >> 33) / CGFloat(1 << 31) }
        func win(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ bg: UInt32, _ ink: UInt32, _ title: String) {
            let rect = CGRect(x: x * k, y: y * k, width: w * k, height: h * k)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 20 * k), blur: 60 * k, color: col(0, 0.45))
            ctx.setFillColor(col(bg))
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 24 * k, cornerHeight: 24 * k, transform: nil))
            ctx.fillPath()
            ctx.restoreGState()
            for (i, c) in [0xff5f57, 0xfebc2e, 0x28c840].enumerated() {
                ctx.setFillColor(col(UInt32(c)))
                ctx.fillEllipse(in: CGRect(x: (x + 27 + CGFloat(i) * 40) * k, y: (y + 23) * k, width: 26 * k, height: 26 * k))
            }
            text(title, (x + 180) * k, (y + 18) * k, 28 * k, col(ink), bold: true)
            var ly = y + 110
            while ly < y + h - 50 {
                var line = ""
                while CGFloat(line.count) < (w - 120) / 17 { line += words[Int(r() * CGFloat(words.count)) % words.count] + " " }
                text(String(line.prefix(Int((w - 120) / 16))), (x + 50) * k, ly * k, 26 * k, col(ink, 0.55 + 0.45 * r()), mono: true)
                ly += 44
            }
        }
        win(180, 160, 1650, 1250, 0xfbfbfd, 0x222222, "Notes")
        win(1520, 460, 1820, 1350, 0x1d1f24, 0xd7f7c2, "Terminal")
        NSGraphicsContext.restoreGraphicsState()
        ctx.setFillColor(col(0xff7a2f))
        ctx.fillEllipse(in: CGRect(x: 460 * k, y: 1420 * k, width: 600 * k, height: 600 * k))
        ctx.setFillColor(col(0xffe14d))
        ctx.fill(CGRect(x: 260 * k, y: 1600 * k, width: 360 * k, height: 360 * k))
        return ctx.makeImage()!
    }
}
