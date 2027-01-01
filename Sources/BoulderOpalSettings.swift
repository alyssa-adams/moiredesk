// Settings for the Boulder Opal wallpaper (fractured ironstone + Bragg-diffraction opal
// illuminated by a live cursor light source). Defaults match the tuned Ochre Fire Matrix preset.
// Persisted as JSON in UserDefaults under "boulderOpalSettings".

import Foundation

struct BoulderOpalSettings: Codable, Equatable {
    enum Style: Int, CaseIterable, Codable {
        case lightningIronstone = 0
        case brecciaBlueEmerald = 1
        case spiderwebCobalt = 2
        case ochreFireMatrix = 3

        var title: String {
            switch self {
            case .lightningIronstone: return "1. Lightning Ironstone"
            case .brecciaBlueEmerald: return "2. Breccia Blue-Emerald"
            case .spiderwebCobalt:    return "3. Spiderweb Cobalt"
            case .ochreFireMatrix:    return "4. Ochre Fire Matrix"
            }
        }

        var shortTitle: String {
            switch self {
            case .lightningIronstone: return "Lightning"
            case .brecciaBlueEmerald: return "Breccia"
            case .spiderwebCobalt:    return "Spiderweb"
            case .ochreFireMatrix:    return "Ochre Matrix"
            }
        }

        static func fromLabel(_ s: String) -> Style? {
            if let exact = allCases.first(where: { $0.title.caseInsensitiveCompare(s) == .orderedSame }) { return exact }
            let low = s.lowercased()
            if low.contains("lightning") || low.hasPrefix("1") { return .lightningIronstone }
            if low.contains("breccia")   || low.hasPrefix("2") { return .brecciaBlueEmerald }
            if low.contains("spiderweb") || low.hasPrefix("3") { return .spiderwebCobalt }
            if low.contains("ochre")     || low.hasPrefix("4") { return .ochreFireMatrix }
            return nil
        }
    }

    // Style & layout (changing these re-bakes the static stone textures once, ~15–25 ms)
    var style: Style = .ochreFireMatrix
    var poolBias: Float = -0.05       // -0.12 ... 0.18
    var veinBoost: Float = 0.90       // 0 ... 1.8
    var seedX: Float = 0
    var seedY: Float = 0

    // Live cursor hover light (opal only — instant 0 ms uniforms)
    var hoverSize: Float = 0.61       // 0.05 ... 0.70 (fraction of screen width)
    var hoverBright: Float = 0.00     // 0 ... 1.0 (0 = pure angle/color shimmer)
    var hoverShift: Float = 0.46      // 0 ... 1.0 (how strongly cursor tilts opal light)
    var lightZ: Float = 0.59          // 0.08 ... 0.95 (light height)

    // Opal fire & optics (instant 0 ms uniforms)
    var fireGain: Float = 0.74        // 0.40 ... 1.80
    var polish: Float = 1.90          // 0 ... 2.0
    var parallax: Float = 8.0         // 0 ... 32
    var ambient: Float = 0.34         // 0 ... 0.80
    var hueShift: Float = -0.40       // -0.50 ... 0.50

    // Stone & matrix mix (instant 0 ms uniforms)
    var stoneLight: Float = 1.04      // 0.35 ... 1.35 (fixed stone illumination)
    var pinScale: Float = 0.45        // 0 ... 2.0 (matrix pinfire sparks)
    var milkyScale: Float = 1.35      // 0 ... 1.60 (milky vs dark potch)

    /// Only these fields require re-baking the static stone + opal noise textures.
    struct BakeKey: Equatable {
        let style: Style
        let poolBias: Float
        let veinBoost: Float
        let seedX: Float
        let seedY: Float
    }

    var bakeKey: BakeKey {
        BakeKey(style: style, poolBias: poolBias, veinBoost: veinBoost, seedX: seedX, seedY: seedY)
    }

    /// Style-specific rock, fracture and fire parameters matching playground/boulder-opal.html.
    struct StyleParams {
        let rockDark: SIMD3<Float>
        let rockMid: SIMD3<Float>
        let rockLight: SIMD3<Float>
        let rockWarm: SIMD3<Float>
        let rockGrainAmp: Float
        let macroScale: Float
        let subScale: Float
        let potchDark: SIMD3<Float>
        let potchMilky: SIMD3<Float>
        let milkyAmt: Float
        let milkyRim: Float
        let specMode: Float
        let hueOffset: Float
        let hueSpan: Float
        let rollAmp: Float
        let featherAmp: Float
        let glintAmp: Float
        let rockPinfire: Float
        let polishOpal: Float
    }

    var params: StyleParams {
        switch style {
        case .lightningIronstone:
            return StyleParams(
                rockDark: SIMD3(0.11, 0.068, 0.042), rockMid: SIMD3(0.29, 0.19, 0.115),
                rockLight: SIMD3(0.46, 0.32, 0.20), rockWarm: SIMD3(0.38, 0.23, 0.12),
                rockGrainAmp: 0.54, macroScale: 0.0052, subScale: 0.0135,
                potchDark: SIMD3(0.012, 0.032, 0.10), potchMilky: SIMD3(0.09, 0.20, 0.34),
                milkyAmt: 0.22, milkyRim: 0.05, specMode: 0, hueOffset: 0.12, hueSpan: 0.92,
                rollAmp: 2.40, featherAmp: 2.15, glintAmp: 2.00, rockPinfire: 0.0, polishOpal: 0.95
            )
        case .brecciaBlueEmerald:
            return StyleParams(
                rockDark: SIMD3(0.11, 0.068, 0.038), rockMid: SIMD3(0.30, 0.20, 0.105),
                rockLight: SIMD3(0.48, 0.34, 0.19), rockWarm: SIMD3(0.40, 0.26, 0.12),
                rockGrainAmp: 0.65, macroScale: 0.0068, subScale: 0.0175,
                potchDark: SIMD3(0.025, 0.08, 0.20), potchMilky: SIMD3(0.38, 0.64, 0.74),
                milkyAmt: 0.62, milkyRim: 0.34, specMode: 1, hueOffset: 0.10, hueSpan: 0.88,
                rollAmp: 2.35, featherAmp: 2.20, glintAmp: 2.00, rockPinfire: 0.0, polishOpal: 0.85
            )
        case .spiderwebCobalt:
            return StyleParams(
                rockDark: SIMD3(0.10, 0.072, 0.055), rockMid: SIMD3(0.26, 0.19, 0.14),
                rockLight: SIMD3(0.42, 0.33, 0.25), rockWarm: SIMD3(0.34, 0.24, 0.14),
                rockGrainAmp: 0.60, macroScale: 0.0072, subScale: 0.0195,
                potchDark: SIMD3(0.018, 0.048, 0.18), potchMilky: SIMD3(0.14, 0.32, 0.56),
                milkyAmt: 0.32, milkyRim: 0.12, specMode: 2, hueOffset: 0.02, hueSpan: 0.82,
                rollAmp: 2.50, featherAmp: 2.25, glintAmp: 2.10, rockPinfire: 0.0, polishOpal: 0.95
            )
        case .ochreFireMatrix:
            return StyleParams(
                rockDark: SIMD3(0.14, 0.08, 0.032), rockMid: SIMD3(0.40, 0.26, 0.095),
                rockLight: SIMD3(0.62, 0.44, 0.17), rockWarm: SIMD3(0.58, 0.37, 0.085),
                rockGrainAmp: 0.66, macroScale: 0.0056, subScale: 0.0145,
                potchDark: SIMD3(0.035, 0.07, 0.20), potchMilky: SIMD3(0.44, 0.62, 0.80),
                milkyAmt: 0.58, milkyRim: 0.22, specMode: 3, hueOffset: 0.14, hueSpan: 1.00,
                rollAmp: 2.35, featherAmp: 2.20, glintAmp: 2.20, rockPinfire: 2.00, polishOpal: 0.90
            )
        }
    }

    // MARK: Persistence & Playground JSON interop

    private static let defaultsKey = "boulderOpalSettings"

    static func load() -> BoulderOpalSettings {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let s = try? JSONDecoder().decode(BoulderOpalSettings.self, from: data) else {
            return BoulderOpalSettings()
        }
        return s.clamped()
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }

    func clamped() -> BoulderOpalSettings {
        var s = self
        func c(_ x: Float, _ lo: Float, _ hi: Float) -> Float { x.isFinite ? min(hi, max(lo, x)) : lo }
        s.hoverSize   = c(s.hoverSize, 0.05, 0.70)
        s.hoverBright = c(s.hoverBright, 0.0, 1.0)
        s.hoverShift  = c(s.hoverShift, 0.0, 1.0)
        s.lightZ      = c(s.lightZ, 0.08, 0.95)
        s.fireGain    = c(s.fireGain, 0.40, 1.80)
        s.polish      = c(s.polish, 0.0, 2.0)
        s.parallax    = c(s.parallax, 0.0, 32.0)
        s.ambient     = c(s.ambient, 0.0, 0.80)
        s.hueShift    = c(s.hueShift, -0.50, 0.50)
        s.stoneLight  = c(s.stoneLight, 0.35, 1.35)
        s.poolBias    = c(s.poolBias, -0.12, 0.18)
        s.veinBoost   = c(s.veinBoost, 0.0, 1.80)
        s.pinScale    = c(s.pinScale, 0.0, 2.0)
        s.milkyScale  = c(s.milkyScale, 0.0, 1.60)
        if !s.seedX.isFinite { s.seedX = 0 }
        if !s.seedY.isFinite { s.seedY = 0 }
        return s
    }

    /// Exports JSON matching playground/boulder-opal.html's "Copy settings" format.
    func exportJSON() -> String {
        func r(_ x: Float) -> Double { (Double(x) * 1000).rounded() / 1000 }
        let dict: [String: Any] = [
            "style": style.title,
            "hoverSize": r(hoverSize),
            "hoverBright": r(hoverBright),
            "hoverShift": r(hoverShift),
            "lightZ": r(lightZ),
            "fireGain": r(fireGain),
            "polish": r(polish),
            "parallax": r(parallax),
            "ambient": r(ambient),
            "hueShift": r(hueShift),
            "stoneLight": r(stoneLight),
            "poolBias": r(poolBias),
            "veinBoost": r(veinBoost),
            "pinScale": r(pinScale),
            "milkyScale": r(milkyScale),
            "seed": [Int(seedX.rounded()), Int(seedY.rounded())],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8) else { return "{}" }
        return str
    }

    /// Imports JSON from playground/boulder-opal.html or Copy JSON. Returns nil if invalid JSON.
    static func importJSON(_ text: String, base: BoulderOpalSettings = BoulderOpalSettings()) -> BoulderOpalSettings? {
        guard let data = text.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var s = base
        func num(_ key: String) -> Float? { (obj[key] as? NSNumber)?.floatValue }
        if let st = obj["style"] as? String, let parsed = Style.fromLabel(st) { s.style = parsed }
        else if let idx = (obj["style"] as? NSNumber)?.intValue, let parsed = Style(rawValue: idx) { s.style = parsed }
        if let v = num("hoverSize")   { s.hoverSize = v }
        if let v = num("hoverBright") { s.hoverBright = v }
        if let v = num("hoverShift")  { s.hoverShift = v }
        if let v = num("lightZ")      { s.lightZ = v }
        if let v = num("fireGain")    { s.fireGain = v }
        if let v = num("polish")      { s.polish = v }
        if let v = num("parallax")    { s.parallax = v }
        if let v = num("ambient")     { s.ambient = v }
        if let v = num("hueShift")    { s.hueShift = v }
        if let v = num("stoneLight")  { s.stoneLight = v }
        if let v = num("poolBias")    { s.poolBias = v }
        if let v = num("veinBoost")   { s.veinBoost = v }
        if let v = num("pinScale")    { s.pinScale = v }
        if let v = num("milkyScale")  { s.milkyScale = v }
        if let seed = obj["seed"] as? [NSNumber], seed.count >= 2 {
            s.seedX = seed[0].floatValue
            s.seedY = seed[1].floatValue
        }
        return s.clamped()
    }
}
