// demo: renders the frames of the README animation offscreen, with MoireDesk's own GPU code.
// A pointer rests, glides across the desktop, rests again and glides back; the colours follow
// the same rules as in the app (the same spin, boost, follow lag and settle, simulated at 60 Hz).
// The part shown is a piece of a 1x screen at actual pixels.
//
// Usage: demo <output folder>
// Writes frame-000.png … and pointer.csv (frame, x, y in pixels of the pointer's tip).

import AppKit
import CoreGraphics
import ImageIO
import Metal
import simd
import UniformTypeIdentifiers

@main
struct Demo {
    // The part of the desktop shown: 960 × 600 points of a 1x screen, at this top-left corner
    static let w = 960, h = 600
    static let originX: Float = -1440, originY: Float = 840
    static let simHz = 60.0, outFPS = 20
    // 2 / spin seconds: the whole screen turns exactly twice, so the loop joins there
    static let seconds = 2 / MoireSettings().spin

    // The pointer's path: rest, glide through the points, rest, glide on (times in s; x, y in px)
    static let runs: [(start: Double, end: Double, points: [SIMD2<Double>])] = [
        (1.0, 3.4, [[180, 430], [420, 200], [760, 330]]),
        (4.8, 8.4, [[760, 330], [600, 500], [330, 300], [180, 430]]),
    ]

    static func main() {
        guard CommandLine.arguments.count >= 2 else { print("usage: demo <output folder>"); exit(2) }
        let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        guard let dev = MTLCreateSystemDefaultDevice() else { print("no Metal device"); exit(1) }
        let gpu: MoireGPU
        do { gpu = try MoireGPU.get(dev) } catch { print("shaders failed: \(error)"); exit(1) }

        let s = MoireSettings()
        let scale: Float = 1
        var u = MoireUniforms(s, scale: CGFloat(scale))
        u.originX = originX
        u.originY = originY
        u.texW = Float(w)
        u.texH = Float(h)
        let pal = MoireGPU.palette(s)
        let sizePx = s.spinSize * scale, reachPx = s.extent * scale

        guard let band = gpu.makeBandTexture(width: w, height: h), let frame = makeTarget(dev, w, h),
              let bgTarget = makeTarget(dev, w, h) else { print("textures failed"); exit(1) }
        var extra: MTLTexture?
        run(gpu) { cb in
            extra = gpu.makeSpinTexture(cb, width: w, height: h)
            gpu.encodeBase(cb, color: bgTarget, band: band, uniforms: u, palette: pal)   // fills `band`
        }
        guard let extra else { print("spin texture failed"); exit(1) }

        // The app's per-frame rules (MoireApp.tick), with the pointer always over the desktop
        let dt = 1 / simHz
        let steps = Int((seconds * simHz).rounded())
        let every = Int(simHz) / outFPS
        var pos = mouse(0), active = 0.0, turn = 0.0
        var csv = "frame,x,y\n"
        var n = 0
        for i in 0..<steps {
            let t = Double(i) * dt
            let m = mouse(t)
            let f = s.follow > 0 ? 1 - pow(s.follow, dt * 60) : 1
            let prev = pos
            pos += (m - pos) * f
            let speed = simd_length(pos - prev) / dt
            if speed > 5 { active += (1 - active) * (1 - exp(-dt / 0.15)) } else { active *= exp(-dt / s.settle) }
            let boost = s.spinBoost * (s.spinRest + (1 - s.spinRest) * active)
            turn = (turn + s.spin * dt).truncatingRemainder(dividingBy: 1)
            u.spinG = Float(turn)
            let show = i % every == 0
            run(gpu) { cb in
                gpu.encodeSpinStep(cb, extra: extra, cx: Float(pos.x), cy: Float(pos.y), sizePx: sizePx, reachPx: reachPx,
                                   amount: Float(boost * dt))
                if show {
                    gpu.encodeSpinShow(cb, target: frame, band: band, extra: extra, uniforms: u, palette: pal)
                    if let b = cb.makeBlitCommandEncoder() { b.synchronize(resource: frame); b.endEncoding() }
                }
            }
            if show, let img = readBack(frame) {
                save(img, to: out.appendingPathComponent(String(format: "frame-%03d.png", n)))
                csv += String(format: "%d,%.2f,%.2f\n", n, m.x, m.y)
                n += 1
            }
        }
        try? csv.write(to: out.appendingPathComponent("pointer.csv"), atomically: true, encoding: .utf8)
        print("wrote \(n) frames (\(w)×\(h), \(outFPS) fps, \(String(format: "%.2f", seconds)) s) to \(out.path)")
    }

    /// Where the pointer is at time t: resting between the runs, gliding along each run's
    /// Catmull-Rom curve with an ease in and out.
    static func mouse(_ t: Double) -> SIMD2<Double> {
        var last = runs[0].points[0]
        for r in runs {
            if t < r.start { return last }
            if t <= r.end {
                let x = (t - r.start) / (r.end - r.start)
                let e = x * x * x * (x * (x * 6 - 15) + 10)          // smootherstep
                return catmullRom(r.points, e * Double(r.points.count - 1))
            }
            last = r.points[r.points.count - 1]
        }
        return last
    }

    static func catmullRom(_ p: [SIMD2<Double>], _ u: Double) -> SIMD2<Double> {
        let i = min(p.count - 2, max(0, Int(u)))
        let f = u - Double(i)
        let p0 = p[max(0, i - 1)], p1 = p[i], p2 = p[i + 1], p3 = p[min(p.count - 1, i + 2)]
        let a = 2 * p1, b = p2 - p0, c = 2 * p0 - 5 * p1 + 4 * p2 - p3, d = -p0 + 3 * p1 - 3 * p2 + p3
        return 0.5 * (a + b * f + c * f * f + d * f * f * f)
    }

    // MARK: helpers (as in moiretest)

    static func run(_ gpu: MoireGPU, _ body: (MTLCommandBuffer) -> Void) {
        guard let cb = gpu.queue.makeCommandBuffer() else { return }
        body(cb)
        cb.commit()
        cb.waitUntilCompleted()
        if let e = cb.error { print("GPU error: \(e)"); exit(1) }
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
        return CGImage(width: t.width, height: t.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    static func save(_ img: CGImage, to url: URL) {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
    }
}
