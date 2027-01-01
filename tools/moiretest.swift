// moiretest: checks MoireDesk's GPU code offscreen, on every GPU in this Mac.
//   - compiles the shaders (any compile error is printed in full)
//   - spin, with no turn at all, must give exactly the still background, pixel for pixel
//   - times a whole-screen spin frame, alone and with the cursor's extra-turn step
//   - checks the extra turn the step adds at the cursor and far from it
//   - saves PNGs after 4 s of a moving cursor: the full screen and a 1:1 crop
//   - draws four picked colours (the Colours window's "Custom" scheme) and counts the pixels
//     that show one of them exactly
// Usage: moiretest <output folder>

import AppKit
import CoreGraphics
import ImageIO
import Metal
import UniformTypeIdentifiers

@main
struct MoireTest {
    static var lines: [String] = []
    static func say(_ s: String) { print(s); lines.append(s) }

    static func main() {
        let args = CommandLine.arguments
        guard args.count >= 2 else { print("usage: moiretest <output folder>"); exit(2) }
        let out = URL(fileURLWithPath: args[1], isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let devices = MTLCopyAllDevices()
        say("GPUs: " + devices.map { "\($0.name)\($0.isLowPower ? " (low power)" : "")" }.joined(separator: ", "))
        let screens: [(label: String, w: Int, h: Int, scale: Int, originX: CGFloat)] = [
            ("builtin", 3584, 2240, 2, 0), ("external", 1920, 1080, 1, -1920),
        ]
        for dev in devices {
            let gpu = dev.isLowPower ? "intel" : "amd"
            say("\n=== \(dev.name) ===")
            for sc in screens {
                test(dev, sc.w, sc.h, scale: sc.scale, originX: sc.originX, name: "\(gpu)-\(sc.label)", out: out)
                testBoulderOpal(dev, sc.w, sc.h, scale: sc.scale, name: "\(gpu)-\(sc.label)", out: out)
            }
        }
        try? lines.joined(separator: "\n").write(to: out.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
        print("\nwrote \(out.path)/report.txt")
    }

    static func test(_ dev: MTLDevice, _ w: Int, _ h: Int, scale: Int, originX: CGFloat, name: String, out: URL) {
        let s = MoireSettings()
        let gpu: MoireGPU
        do { gpu = try MoireGPU.get(dev) } catch { say("moire \(name): FAILED \(error)"); return }
        say("moire \(name): shaders compiled; in-place spin step \(gpu.spinStepPSO == nil ? "NOT available" : "available") (read-write tier \(dev.readWriteTextureSupport.rawValue))")
        say("moire \(name): picked colours as flat bands with a ramp between them: "
            + (MoireGPU.ramps ? "available" : "NOT available (that shader line did not compile, so Edges mixes a sharp line with a soft blend)"))
        guard let band = gpu.makeBandTexture(width: w, height: h), let bg = makeTarget(dev, w, h), let frame = makeTarget(dev, w, h) else { return }
        let pal = MoireGPU.palette(s)
        var u = MoireUniforms(s, scale: CGFloat(scale))
        u.originX = Float(originX)
        u.originY = Float(h / scale)
        u.texW = Float(w)
        u.texH = Float(h)

        func run(_ label: String, _ body: (MTLCommandBuffer) -> Void) -> Double? {
            guard let cb = gpu.queue.makeCommandBuffer() else { return nil }
            body(cb)
            cb.commit()
            cb.waitUntilCompleted()
            if let e = cb.error { say("moire \(name): GPU error in \(label): \(e)"); return nil }
            return cb.gpuEndTime - cb.gpuStartTime
        }
        func sync(_ cb: MTLCommandBuffer, _ t: MTLTexture) {
            if let b = cb.makeBlitCommandEncoder() { b.synchronize(resource: t); b.endEncoding() }
        }

        var extra: MTLTexture?
        guard let tBase = run("background", { cb in
            extra = gpu.makeSpinTexture(cb, width: w, height: h)
            gpu.encodeBase(cb, color: bg, band: band, uniforms: u, palette: pal)
            sync(cb, bg)
        }), let extra else { return }
        say(String(format: "moire %@: background (drawn once) %.1f ms GPU", name, tBase * 1000))

        // 1. With no turn, spin gives the still background exactly
        u.spinG = 0
        _ = run("spin show") { cb in gpu.encodeSpinShow(cb, target: frame, band: band, extra: extra, uniforms: u, palette: pal); sync(cb, frame) }
        if let a = readBack(bg), let b = readBack(frame) {
            let pa = rgba(a), pb = rgba(b)
            var bad = 0
            for i in stride(from: 0, to: pa.count, by: 4) where pa[i] != pb[i] || pa[i + 1] != pb[i + 1] || pa[i + 2] != pb[i + 2] { bad += 1 }
            say("moire \(name): spin with no turn vs still background: \(bad) of \(w * h) pixels differ (want 0)")
        }

        // 2. Timing: whole-screen frames, alone and with the cursor step
        let cx = Float(w) * 0.5 + 0.5, cy = Float(h) * 0.5 + 0.5          // exactly a pixel centre
        let sizePx = s.spinSize * Float(scale), reachPx = s.extent * Float(scale)
        var tShow: [Double] = [], tBoth: [Double] = []
        for i in 0..<90 {
            u.spinG = Float(i) * 0.003
            if let t = run("timing", { cb in gpu.encodeSpinShow(cb, target: frame, band: band, extra: extra, uniforms: u, palette: pal) }) { tShow.append(t) }
        }
        for i in 0..<90 {
            u.spinG = Float(i) * 0.003
            if let t = run("timing", { cb in
                gpu.encodeSpinStep(cb, extra: extra, cx: cx, cy: cy, sizePx: sizePx, reachPx: reachPx, amount: 1e-9)
                gpu.encodeSpinShow(cb, target: frame, band: band, extra: extra, uniforms: u, palette: pal)
            }) { tBoth.append(t) }
        }
        say("moire \(name): GPU time per spin frame, whole screen \(stats(tShow)); with the cursor step \(stats(tBoth))")
        say(String(format: "moire %@: GPU busy at 60 / 30 / 15 fps: %.0f%% / %.0f%% / %.0f%% (median, step included at 60)", name,
                   median(tBoth) * 60 * 100, median(tShow) * 30 * 100, median(tShow) * 15 * 100))

        // 3. The step: 10 steps of 0.03 cycles add 0.3 at the cursor, nothing beyond the reach
        var e2: MTLTexture?
        _ = run("step") { cb in
            e2 = gpu.makeSpinTexture(cb, width: w, height: h)
            if let e2 { for _ in 0..<10 { gpu.encodeSpinStep(cb, extra: e2, cx: cx, cy: cy, sizePx: sizePx, reachPx: reachPx, amount: 0.03) } }
        }
        if let e2 {
            let at = readFloat(dev, e2, Int(cx), Int(cy))
            let half = readFloat(dev, e2, Int(cx + sizePx * 0.5), Int(cy))
            let far = readFloat(dev, e2, min(w - 1, Int(cx + reachPx + 3)), Int(cy))
            let wantHalf = 0.3 * exp(-3 * pow((Float(Int(cx + sizePx * 0.5)) + 0.5 - cx) / sizePx, 2))
            say(String(format: "moire %@: extra turn after 10 steps: at the cursor %.5f (want 0.30000), half a size away %.5f (want %.5f), beyond the reach %.5f (want 0)",
                       name, at ?? -1, half ?? -1, wantHalf, far ?? -1))
        }

        // 4. Pictures: 4 s at 60 fps of a cursor moving in a figure of eight, at full boost
        guard let e3 = { () -> MTLTexture? in var t: MTLTexture?; _ = run("clear") { cb in t = gpu.makeSpinTexture(cb, width: w, height: h) }; return t }() else { return }
        var turn = 0.0
        var last = (Float(0), Float(0))
        for i in 0..<240 {
            let t = Double(i) / 60
            let px = Float(w) * (0.5 + 0.25 * Float(sin(t * 0.9))), py = Float(h) * (0.5 + 0.18 * Float(sin(t * 1.8)))
            last = (px, py)
            turn = (turn + s.spin / 60).truncatingRemainder(dividingBy: 1)
            u.spinG = Float(turn)
            _ = run("path") { cb in
                gpu.encodeSpinStep(cb, extra: e3, cx: px, cy: py, sizePx: sizePx, reachPx: reachPx, amount: Float(s.spinBoost / 60))
                if i == 239 { gpu.encodeSpinShow(cb, target: frame, band: band, extra: e3, uniforms: u, palette: pal); sync(cb, frame) }
            }
        }
        if let img = readBack(frame) {
            save(img, maxWidth: w > 2000 ? w / 2 : w, to: out.appendingPathComponent("spin-\(name)-full.png"))
            let cw = min(1400, w), ch = min(1000, h)
            let x = max(0, min(w - cw, Int(last.0) - cw / 2)), y = max(0, min(h - ch, Int(last.1) - ch / 2))
            if let crop = img.cropping(to: CGRect(x: x, y: y, width: cw, height: ch)) {
                save(crop, maxWidth: 4000, to: out.appendingPathComponent("spin-\(name)-cursor-crop1to1.png"))
            }
        }

        // 5. Picked colours (the Colours window): four pastels, shown as picked, each flat with a
        //    ramp to the next. The default scheme would turn them white.
        let picked: [UInt32] = [0xf7c8d0, 0xbfe3f0, 0xfff1b5, 0xc9e9c4]
        var s2 = s
        s2.pick(picked, edges: 0.3, ramps: MoireGPU.ramps)
        var u2 = MoireUniforms(s2, scale: CGFloat(scale))
        u2.originX = u.originX; u2.originY = u.originY; u2.texW = u.texW; u2.texH = u.texH
        _ = run("picked colours") { cb in
            gpu.encodeBase(cb, color: frame, band: band, uniforms: u2, palette: MoireGPU.palette(s2))
            sync(cb, frame)
        }
        if let img = readBack(frame) {
            let px = rgba(img)
            var exact = 0
            for i in stride(from: 0, to: px.count, by: 4) {
                let c = UInt32(px[i]) << 16 | UInt32(px[i + 1]) << 8 | UInt32(px[i + 2])
                if picked.contains(c) { exact += 1 }
            }
            say(String(format: "moire %@: picked colours: %.0f%% of the pixels show one of the four exactly (the rest are on the ramps between two)",
                       name, Double(exact) * 100 / Double(w * h)))
            let cw = min(1400, w), ch = min(1000, h)
            if let crop = img.cropping(to: CGRect(x: (w - cw) / 2, y: (h - ch) / 2, width: cw, height: ch)) {
                save(crop, maxWidth: 4000, to: out.appendingPathComponent("picked-\(name)-crop1to1.png"))
            }
        }
    }

    static func testBoulderOpal(_ dev: MTLDevice, _ w: Int, _ h: Int, scale: Int, name: String, out: URL) {
        let s = BoulderOpalSettings()
        let bgpu: BoulderOpalGPU
        do { bgpu = try BoulderOpalGPU.get(dev) } catch { say("boulder \(name): FAILED \(error)"); return }
        guard let target = makeTarget(dev, w, h), let target2 = makeTarget(dev, w, h) else { return }

        func run(_ label: String, _ body: (MTLCommandBuffer) -> Void) -> Double? {
            guard let cb = bgpu.queue.makeCommandBuffer() else { return nil }
            body(cb)
            cb.commit()
            cb.waitUntilCompleted()
            if let e = cb.error { say("boulder \(name): GPU error in \(label): \(e)"); return nil }
            return cb.gpuEndTime - cb.gpuStartTime
        }
        func sync(_ cb: MTLCommandBuffer, _ t: MTLTexture) {
            if let b = cb.makeBlitCommandEncoder() { b.synchronize(resource: t); b.endEncoding() }
        }

        // 1. One-time pre-bake of static stone + crystal fields
        var cache: BoulderOpalCache?
        guard let tBake = run("bake", { cb in
            cache = bgpu.encodeBake(cb, width: w, height: h, scale: CGFloat(scale), settings: s)
        }), let cache else { say("boulder \(name): bake failed"); return }
        say(String(format: "boulder %@: pre-bake (once) %.1f ms GPU", name, tBake * 1000))

        // 2. Live hover timing across 90 cursor positions
        var tShow: [Double] = []
        for i in 0..<90 {
            let a = Double(i) / 90.0 * Double.pi * 2
            let lx = Float(w) * (0.5 + 0.3 * Float(cos(a)))
            let ly = Float(h) * (0.5 + 0.25 * Float(sin(a)))
            if let t = run("show", { cb in
                bgpu.encodeShow(cb, target: target, cache: cache, scale: CGFloat(scale), lightX: lx, lightY: ly, settings: s)
            }) { tShow.append(t) }
        }
        say("boulder \(name): GPU time per hover frame, whole screen \(stats(tShow))")
        say(String(format: "boulder %@: GPU busy at 60 / 30 / 0 (idle) fps: %.0f%% / %.0f%% / 0%% (median)",
                   name, median(tShow) * 60 * 100, median(tShow) * 30 * 100))

        // 3. Verify opal-only hover: move light from left to right; plain stone stays identical while opal shifts
        _ = run("left")  { cb in bgpu.encodeShow(cb, target: target,  cache: cache, scale: CGFloat(scale), lightX: Float(w) * 0.25, lightY: Float(h) * 0.5, settings: s); sync(cb, target) }
        _ = run("right") { cb in bgpu.encodeShow(cb, target: target2, cache: cache, scale: CGFloat(scale), lightX: Float(w) * 0.75, lightY: Float(h) * 0.5, settings: s); sync(cb, target2) }
        if let a = readBack(target), let b = readBack(target2) {
            let pa = rgba(a), pb = rgba(b)
            var changed = 0
            for i in stride(from: 0, to: pa.count, by: 4) where pa[i] != pb[i] || pa[i + 1] != pb[i + 1] || pa[i + 2] != pb[i + 2] {
                changed += 1
            }
            let pct = Double(changed) * 100.0 / Double(w * h)
            say(String(format: "boulder %@: light left vs right: %.1f%% of pixels changed (opal/veins/pinfire shimmer; %.1f%% plain rock unchanged)",
                       name, pct, 100.0 - pct))
            save(a, maxWidth: w > 2000 ? w / 2 : w, to: out.appendingPathComponent("boulder-\(name)-full.png"))
            let cw = min(1400, w), ch = min(875, h)
            if let crop = a.cropping(to: CGRect(x: (w - cw) / 2, y: (h - ch) / 2, width: cw, height: ch)) {
                save(crop, maxWidth: 4000, to: out.appendingPathComponent("boulder-\(name)-crop1to1.png"))
            }
        }
    }

    // MARK: helpers

    static func median(_ t: [Double]) -> Double { t.isEmpty ? 0 : t.sorted()[t.count / 2] }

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

    /// One texel of a private r32Float texture, copied out through a shared buffer.
    static func readFloat(_ dev: MTLDevice, _ t: MTLTexture, _ x: Int, _ y: Int) -> Float? {
        guard let buf = dev.makeBuffer(length: 4, options: .storageModeShared),
              let q = dev.makeCommandQueue(), let cb = q.makeCommandBuffer(), let b = cb.makeBlitCommandEncoder() else { return nil }
        b.copy(from: t, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: x, y: y, z: 0), sourceSize: MTLSize(width: 1, height: 1, depth: 1),
               to: buf, destinationOffset: 0, destinationBytesPerRow: 4, destinationBytesPerImage: 4)
        b.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return buf.contents().load(as: Float.self)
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

    static func rgba(_ img: CGImage) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: img.width * img.height * 4)
        px.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ctx?.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        }
        return px
    }

    static func save(_ img: CGImage, maxWidth: Int, to url: URL) {
        var out = img
        if img.width > maxWidth {
            let w = maxWidth, h = img.height * maxWidth / img.width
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
