// The moiré on the GPU. Used by MoireDesk.app and by the render test.

import CoreGraphics
import Foundation
import Metal

struct MoireUniforms {
    var originX: Float = 0, originY: Float = 0, scale: Float = 1, unit: Float = 1
    var bands: Float = 0, warp: Float = 0, sat: Float = 0, palN: Float = 2
    var palSmooth: Float = 0, palShift: Float = 0, phase: Float = 0, radius: Float = 0
    var soft: Float = 0, hover: Float = 0, cursorX: Float = 0, cursorY: Float = 0
    var offX: Float = 0, offY: Float = 0, texW: Float = 0, texH: Float = 0
    var shape: Float = 0, cWidth: Float = 1, reach: Float = 0, cSoft: Float = 0
    var edgeAA: Float = 0, pad0: Float = 0, pad1: Float = 0, pad2: Float = 0
    var style: Float = 0, lightI: Float = 0, lightX: Float = 0, lightY: Float = 0
    var oSize: Float = 1, oPlay: Float = 0, oSpread: Float = 0, oBump: Float = 0
    var oHeight: Float = 1, oSheen: Float = 0, oShine: Float = 1, oContour: Float = 0
    var gradK: Float = 1, pad3: Float = 0, pad4: Float = 0, pad5: Float = 0
    var blend: Float = 0, gap: Float = 0, contrast: Float = 1, bright: Float = 0
    var gamma: Float = 1, spinG: Float = 0, palEdge: Float = 0, pad7: Float = 0

    init() {}

    /// The settings part; the per-screen and per-frame fields are filled in by the caller.
    init(_ s: MoireSettings, scale: CGFloat) {
        self.scale = Float(scale)
        unit = s.textureScale.map { s.scale * Float($0 / Double(scale)) } ?? s.scale
        bands = s.bands
        warp = s.warp
        sat = s.sat
        palN = Float(min(8, max(1, s.palette.count)))
        palSmooth = s.palSmooth
        palShift = s.palShift
        radius = s.radius * Float(scale)
        soft = s.soft
        shape = s.shape == .circle ? 0 : 1
        cWidth = max(0.01, s.contourWidth)
        reach = s.reach * Float(scale)
        cSoft = s.contourSoft
        edgeAA = s.edgeAA
        style = s.style == .opal ? 1 : 0
        oSize = max(1, s.lightSize * Float(scale))
        oPlay = s.play
        oSpread = s.rings
        oBump = s.relief
        oHeight = max(0.01, s.lightHeight)
        oSheen = s.sheen
        oShine = max(1, s.sheenSharpness)
        oContour = s.lightFollowsBand
        gradK = unit * Float(scale) / max(1, s.bands)     // pattern unit in pixels / bands
        blend = s.blend
        gap = s.gap
        contrast = s.contrast
        bright = s.bright
        gamma = max(0.05, s.gamma)
        palEdge = s.palEdge
    }
}

/// One spin step (matches SpinStep in the shader)
struct SpinStepUniforms {
    var x0: Float = 0, y0: Float = 0, cx: Float = 0, cy: Float = 0
    var invSize: Float = 1, amount: Float = 0, w: Float = 0, h: Float = 0
}

final class MoireGPU {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let fieldPSO: MTLRenderPipelineState
    let colorPSO: MTLRenderPipelineState
    let overlayPSO: MTLRenderPipelineState
    let spinShowPSO: MTLRenderPipelineState
    let spinStepPSO: MTLComputePipelineState?      // nil if this GPU can't write textures in place

    private static var cache: [UInt64: MoireGPU] = [:]

    /// Can the shaders draw picked colours flat with a ramp between them (MoireSettings.palEdge)?
    /// false once the source has only compiled without that line.
    private(set) static var ramps = true

    static func get(_ device: MTLDevice) throws -> MoireGPU {
        if let g = cache[device.registryID] { return g }
        let g = try MoireGPU(device)
        cache[device.registryID] = g
        return g
    }

    private init(_ device: MTLDevice) throws {
        self.device = device
        guard let q = device.makeCommandQueue() else { throw MoireError("no command queue") }
        queue = q
        let lib: MTLLibrary
        do { lib = try device.makeLibrary(source: moireShaderSource, options: MTLCompileOptions()) }
        catch let first {
            // Without its newest line (see MoireShaders.swift) the source is the one that has always compiled
            let plain = moireShaderSource.split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.contains("[palEdge]") }.joined(separator: "\n")
            do { lib = try device.makeLibrary(source: plain, options: MTLCompileOptions()) }
            catch { throw MoireError("shader: \(first)") }
            MoireGPU.ramps = false
            NSLog("MoireDesk: the shaders compile only without the picked colours' ramp: \(first)")
        }
        guard let v = lib.makeFunction(name: "moire_vertex") else { throw MoireError("no moire_vertex") }
        func make(_ name: String, _ formats: [MTLPixelFormat]) throws -> MTLRenderPipelineState {
            guard let f = lib.makeFunction(name: name) else { throw MoireError("no \(name)") }
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = v
            d.fragmentFunction = f
            for (i, fmt) in formats.enumerated() { d.colorAttachments[i].pixelFormat = fmt }
            do { return try device.makeRenderPipelineState(descriptor: d) } catch { throw MoireError("\(name): \(error)") }
        }
        fieldPSO = try make("moire_field", [.r32Float])
        colorPSO = try make("moire_color", [.bgra8Unorm])
        overlayPSO = try make("moire_overlay", [.bgra8Unorm])
        spinShowPSO = try make("moire_spin_show", [.bgra8Unorm])
        if device.readWriteTextureSupport != .tierNone, let k = lib.makeFunction(name: "moire_spin_step") {
            do { spinStepPSO = try device.makeComputePipelineState(function: k) } catch { throw MoireError("moire_spin_step: \(error)") }
        } else {
            spinStepPSO = nil
        }
    }

    /// Palette as 8 RGBA floats for the shader.
    static func palette(_ s: MoireSettings) -> [SIMD4<Float>] {
        var p = [SIMD4<Float>](repeating: SIMD4(0, 0, 0, 1), count: 8)
        for (i, c) in s.palette.prefix(8).enumerated() {
            p[i] = SIMD4(Float((c >> 16) & 255) / 255, Float((c >> 8) & 255) / 255, Float(c & 255) / 255, 1)
        }
        return p
    }

    /// The same colours in OKLab (L, a, b), for the even-lightness and colour-wheel blends.
    static func lab(_ p: [SIMD4<Float>]) -> [SIMD4<Float>] {
        p.map { c in
            func lin(_ x: Float) -> Float { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
            let r = lin(c.x), g = lin(c.y), b = lin(c.z)
            let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
            let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
            let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
            return SIMD4(0.2104542553 * l + 0.7936177850 * m - 0.0040720059 * s,
                         1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                         0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s, 1)
        }
    }

    func makeBandTexture(width: Int, height: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    /// Each pixel's band value into `band`, then the still background from it into `color` (.bgra8Unorm).
    func encodeBase(_ cb: MTLCommandBuffer, color: MTLTexture, band: MTLTexture, uniforms: MoireUniforms, palette: [SIMD4<Float>]) {
        var u = uniforms
        var p = palette
        let fp = MTLRenderPassDescriptor()
        fp.colorAttachments[0].texture = band
        fp.colorAttachments[0].loadAction = .dontCare
        fp.colorAttachments[0].storeAction = .store
        guard let fe = cb.makeRenderCommandEncoder(descriptor: fp) else { return }
        fe.setRenderPipelineState(fieldPSO)
        fe.setFragmentBytes(&u, length: MemoryLayout<MoireUniforms>.stride, index: 0)
        fe.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        fe.endEncoding()

        let cp = MTLRenderPassDescriptor()
        cp.colorAttachments[0].texture = color
        cp.colorAttachments[0].loadAction = .dontCare
        cp.colorAttachments[0].storeAction = .store
        guard let ce = cb.makeRenderCommandEncoder(descriptor: cp) else { return }
        ce.setRenderPipelineState(colorPSO)
        ce.setFragmentBytes(&u, length: MemoryLayout<MoireUniforms>.stride, index: 0)
        ce.setFragmentBytes(&p, length: MemoryLayout<SIMD4<Float>>.stride * 8, index: 1)
        var l = MoireGPU.lab(palette)
        ce.setFragmentBytes(&l, length: MemoryLayout<SIMD4<Float>>.stride * 8, index: 2)
        ce.setFragmentTexture(band, index: 0)
        ce.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        ce.endEncoding()
    }

    /// The shifted area around the cursor into `target` (premultiplied alpha).
    func encodeOverlay(_ cb: MTLCommandBuffer, target: MTLTexture, band: MTLTexture, uniforms: MoireUniforms, palette: [SIMD4<Float>]) {
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .dontCare
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        var u = uniforms
        var p = palette
        enc.setRenderPipelineState(overlayPSO)
        enc.setFragmentBytes(&u, length: MemoryLayout<MoireUniforms>.stride, index: 0)
        enc.setFragmentBytes(&p, length: MemoryLayout<SIMD4<Float>>.stride * 8, index: 1)
        var l = MoireGPU.lab(palette)
        enc.setFragmentBytes(&l, length: MemoryLayout<SIMD4<Float>>.stride * 8, index: 2)
        enc.setFragmentTexture(band, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }

    // MARK: spin

    /// Each pixel's extra turn (cycles, 0...1), all zero to start.
    func makeSpinTexture(_ cb: MTLCommandBuffer, width: Int, height: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead, .shaderWrite]
        d.storageMode = .private
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = t
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        rp.colorAttachments[0].storeAction = .store
        cb.makeRenderCommandEncoder(descriptor: rp)?.endEncoding()
        return t
    }

    /// Adds `amount` cycles at the cursor (cx, cy in screen pixels, top-left origin), falling off
    /// as exp(-3 (d/sizePx)²), over the square of half-side `reachPx` around it.
    func encodeSpinStep(_ cb: MTLCommandBuffer, extra: MTLTexture, cx: Float, cy: Float, sizePx: Float, reachPx: Float, amount: Float) {
        guard let pso = spinStepPSO, amount > 0 else { return }
        let x0 = max(0, Int((cx - reachPx).rounded(.down))), y0 = max(0, Int((cy - reachPx).rounded(.down)))
        let x1 = min(extra.width, Int((cx + reachPx).rounded(.up))), y1 = min(extra.height, Int((cy + reachPx).rounded(.up)))
        guard x1 > x0, y1 > y0, let enc = cb.makeComputeCommandEncoder() else { return }
        var s = SpinStepUniforms(x0: Float(x0), y0: Float(y0), cx: cx, cy: cy, invSize: 1 / max(1, sizePx), amount: amount,
                                 w: Float(x1 - x0), h: Float(y1 - y0))
        enc.setComputePipelineState(pso)
        enc.setTexture(extra, index: 0)
        enc.setBytes(&s, length: MemoryLayout<SpinStepUniforms>.stride, index: 0)
        let tg = MTLSize(width: 16, height: 16, depth: 1)
        enc.dispatchThreadgroups(MTLSize(width: (x1 - x0 + 15) / 16, height: (y1 - y0 + 15) / 16, depth: 1), threadsPerThreadgroup: tg)
        enc.endEncoding()
    }

    /// The whole screen with its colours turned: uniforms.spinG + each pixel's extra turn.
    func encodeSpinShow(_ cb: MTLCommandBuffer, target: MTLTexture, band: MTLTexture, extra: MTLTexture, uniforms: MoireUniforms, palette: [SIMD4<Float>]) {
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .dontCare
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        var u = uniforms
        var p = palette
        var l = MoireGPU.lab(palette)
        enc.setRenderPipelineState(spinShowPSO)
        enc.setFragmentBytes(&u, length: MemoryLayout<MoireUniforms>.stride, index: 0)
        enc.setFragmentBytes(&p, length: MemoryLayout<SIMD4<Float>>.stride * 8, index: 1)
        enc.setFragmentBytes(&l, length: MemoryLayout<SIMD4<Float>>.stride * 8, index: 2)
        enc.setFragmentTexture(band, index: 0)
        enc.setFragmentTexture(extra, index: 1)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }
}

struct MoireError: Error, CustomStringConvertible {
    let description: String
    init(_ s: String) { description = s }
}
