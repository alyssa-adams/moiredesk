// The Boulder Opal wallpaper on the GPU. Used by MoireDesk.app and by moiretest.

import CoreGraphics
import Foundation
import Metal

struct BoulderOpalUniforms {
    var texW: Float = 1, texH: Float = 1, scale: Float = 1, ptScale: Float = 1.5
    var seedX: Float = 0, seedY: Float = 0, geoMode: Float = 3, macroScale: Float = 0.0056
    var subScale: Float = 0.0145, rockGrainAmp: Float = 0.66, milkyAmt: Float = 0.58, milkyRim: Float = 0.22
    var poolBias: Float = -0.05, veinBoost: Float = 0.90, specMode: Float = 3, hueOffset: Float = 0.14
    var hueSpan: Float = 1.0, rollAmp: Float = 2.35, featherAmp: Float = 2.20, glintAmp: Float = 2.20
    var rockPinfire: Float = 2.0, polishOpal: Float = 0.90, lightX: Float = 0, lightY: Float = 0
    var hoverSize: Float = 0.61, hoverBright: Float = 0.0, hoverShift: Float = 0.46, lightZ: Float = 0.59
    var fireGain: Float = 0.74, polish: Float = 1.90, parallax: Float = 8.0, ambient: Float = 0.34
    var hueShift: Float = -0.40, stoneLight: Float = 1.04, pinScale: Float = 0.45, milkyScale: Float = 1.35
    var rockDark: SIMD4<Float> = .zero
    var rockMid: SIMD4<Float> = .zero
    var rockLight: SIMD4<Float> = .zero
    var rockWarm: SIMD4<Float> = .zero
    var potchDark: SIMD4<Float> = .zero
    var potchMilky: SIMD4<Float> = .zero

    init(_ s: BoulderOpalSettings, width: Int, height: Int, scale: CGFloat, lightX: Float, lightY: Float) {
        let p = s.params
        texW = Float(width)
        texH = Float(height)
        self.scale = Float(scale)
        ptScale = 1.5 / max(1, Float(scale))
        seedX = s.seedX
        seedY = s.seedY
        geoMode = Float(s.style.rawValue)
        macroScale = p.macroScale
        subScale = p.subScale
        rockGrainAmp = p.rockGrainAmp
        milkyAmt = p.milkyAmt
        milkyRim = p.milkyRim
        poolBias = s.poolBias
        veinBoost = s.veinBoost
        specMode = p.specMode
        hueOffset = p.hueOffset
        hueSpan = p.hueSpan
        rollAmp = p.rollAmp
        featherAmp = p.featherAmp
        glintAmp = p.glintAmp
        rockPinfire = p.rockPinfire
        polishOpal = p.polishOpal
        self.lightX = lightX
        self.lightY = lightY
        hoverSize = s.hoverSize
        hoverBright = s.hoverBright
        hoverShift = s.hoverShift
        lightZ = s.lightZ
        fireGain = s.fireGain
        polish = s.polish
        parallax = s.parallax
        ambient = s.ambient
        hueShift = s.hueShift
        stoneLight = s.stoneLight
        pinScale = s.pinScale
        milkyScale = s.milkyScale
        rockDark   = SIMD4(p.rockDark, 1)
        rockMid    = SIMD4(p.rockMid, 1)
        rockLight  = SIMD4(p.rockLight, 1)
        rockWarm   = SIMD4(p.rockWarm, 1)
        potchDark  = SIMD4(p.potchDark, 1)
        potchMilky = SIMD4(p.potchMilky, 1)
    }
}

/// Pre-baked static textures for one display (freed when switching back to moiré).
struct BoulderOpalCache {
    let width: Int, height: Int
    let key: BoulderOpalSettings.BakeKey
    let base: MTLTexture      // full-res .rgba8Unorm: fixed stone rgb + active flag
    let geo: MTLTexture       // full-res .rgba8Unorm: rockMask, opalDepth, bodyMix, hairlineOpal
    let spark: MTLTexture     // full-res .rgba8Unorm: micro-glitter or rock pinfire
    let l1: MTLTexture        // half-res .rgba8Unorm: rolling broadflash field
    let l2: MTLTexture        // half-res .rgba8Unorm: parallax feathered crystal field
    let nopal: MTLTexture     // half-res .rg8Unorm:   smooth opal surface normal
}

final class BoulderOpalGPU {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let bakeStonePSO: MTLRenderPipelineState
    let bakeFieldsPSO: MTLRenderPipelineState
    let showPSO: MTLRenderPipelineState

    private static var cache: [UInt64: BoulderOpalGPU] = [:]

    static func get(_ device: MTLDevice) throws -> BoulderOpalGPU {
        if let g = cache[device.registryID] { return g }
        let g = try BoulderOpalGPU(device)
        cache[device.registryID] = g
        return g
    }

    private init(_ device: MTLDevice) throws {
        self.device = device
        guard let q = device.makeCommandQueue() else { throw MoireError("no command queue") }
        queue = q
        let lib: MTLLibrary
        do { lib = try device.makeLibrary(source: boulderOpalShaderSource, options: MTLCompileOptions()) }
        catch { throw MoireError("boulder opal shader: \(error)") }
        guard let v = lib.makeFunction(name: "boulder_vertex") else { throw MoireError("no boulder_vertex") }
        func make(_ name: String, _ formats: [MTLPixelFormat]) throws -> MTLRenderPipelineState {
            guard let f = lib.makeFunction(name: name) else { throw MoireError("no \(name)") }
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = v
            d.fragmentFunction = f
            for (i, fmt) in formats.enumerated() { d.colorAttachments[i].pixelFormat = fmt }
            do { return try device.makeRenderPipelineState(descriptor: d) }
            catch { throw MoireError("\(name): \(error)") }
        }
        bakeStonePSO  = try make("boulder_bake_stone",  [.rgba8Unorm, .rgba8Unorm, .rgba8Unorm])
        bakeFieldsPSO = try make("boulder_bake_fields", [.rgba8Unorm, .rgba8Unorm, .rg8Unorm])
        showPSO       = try make("boulder_show",        [.bgra8Unorm])
    }

    private func makePrivateTex(_ fmt: MTLPixelFormat, width: Int, height: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: fmt, width: max(1, width), height: max(1, height), mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    /// Allocates and bakes all static stone + opal noise maps for a screen in one command buffer.
    func encodeBake(_ cb: MTLCommandBuffer, width: Int, height: Int, scale: CGFloat,
                    settings s: BoulderOpalSettings, reusing old: BoulderOpalCache? = nil) -> BoulderOpalCache? {
        let hw = max(1, (width + 1) / 2), hh = max(1, (height + 1) / 2)
        let base, geo, spark, l1, l2, nopal: MTLTexture
        if let old, old.width == width, old.height == height {
            base = old.base; geo = old.geo; spark = old.spark
            l1 = old.l1; l2 = old.l2; nopal = old.nopal
        } else {
            guard let tBase  = makePrivateTex(.rgba8Unorm, width: width, height: height),
                  let tGeo   = makePrivateTex(.rgba8Unorm, width: width, height: height),
                  let tSpark = makePrivateTex(.rgba8Unorm, width: width, height: height),
                  let tL1    = makePrivateTex(.rgba8Unorm, width: hw, height: hh),
                  let tL2    = makePrivateTex(.rgba8Unorm, width: hw, height: hh),
                  let tNopal = makePrivateTex(.rg8Unorm,   width: hw, height: hh)
            else { return nil }
            base = tBase; geo = tGeo; spark = tSpark; l1 = tL1; l2 = tL2; nopal = tNopal
        }

        var u = BoulderOpalUniforms(s, width: width, height: height, scale: scale, lightX: Float(width) * 0.5, lightY: Float(height) * 0.5)

        // Pass 1A: Full-res stone & fractures
        let p1 = MTLRenderPassDescriptor()
        for (i, tex) in [base, geo, spark].enumerated() {
            p1.colorAttachments[i].texture = tex
            p1.colorAttachments[i].loadAction = .dontCare
            p1.colorAttachments[i].storeAction = .store
        }
        guard let e1 = cb.makeRenderCommandEncoder(descriptor: p1) else { return nil }
        e1.setRenderPipelineState(bakeStonePSO)
        e1.setFragmentBytes(&u, length: MemoryLayout<BoulderOpalUniforms>.stride, index: 0)
        e1.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e1.endEncoding()

        // Pass 1B: Half-res smooth Bragg crystal fields
        let p2 = MTLRenderPassDescriptor()
        for (i, tex) in [l1, l2, nopal].enumerated() {
            p2.colorAttachments[i].texture = tex
            p2.colorAttachments[i].loadAction = .dontCare
            p2.colorAttachments[i].storeAction = .store
        }
        guard let e2 = cb.makeRenderCommandEncoder(descriptor: p2) else { return nil }
        e2.setRenderPipelineState(bakeFieldsPSO)
        e2.setFragmentBytes(&u, length: MemoryLayout<BoulderOpalUniforms>.stride, index: 0)
        e2.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e2.endEncoding()

        return BoulderOpalCache(width: width, height: height, key: s.bakeKey,
                                base: base, geo: geo, spark: spark, l1: l1, l2: l2, nopal: nopal)
    }

    /// Live frame pass: zero noise calls, reads pre-baked textures only.
    func encodeShow(_ cb: MTLCommandBuffer, target: MTLTexture, cache c: BoulderOpalCache,
                    scale: CGFloat, lightX: Float, lightY: Float, settings s: BoulderOpalSettings) {
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .dontCare
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        var u = BoulderOpalUniforms(s, width: c.width, height: c.height, scale: scale, lightX: lightX, lightY: lightY)
        enc.setRenderPipelineState(showPSO)
        enc.setFragmentBytes(&u, length: MemoryLayout<BoulderOpalUniforms>.stride, index: 0)
        enc.setFragmentTexture(c.base,  index: 0)
        enc.setFragmentTexture(c.geo,   index: 1)
        enc.setFragmentTexture(c.spark, index: 2)
        enc.setFragmentTexture(c.l1,    index: 3)
        enc.setFragmentTexture(c.l2,    index: 4)
        enc.setFragmentTexture(c.nopal, index: 5)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }
}
