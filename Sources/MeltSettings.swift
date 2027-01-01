// The screensaver's look: the screen melts. The values come from the melt playground's "Copy
// settings" (tuned for a dark screen).
//
// Lengths and speeds are in playground pixels: pixels of a 3584 x 2240 screenshot. They are
// scaled by each display's height, so the melt looks the same on every monitor.

struct MeltSettings {
    static let referenceHeight: Float = 2240

    // Timing
    var delay: Float = 0            // still before melting (s)
    var buildUp: Float = 1          // ramp-up time (s)

    // Waterfalls (new places every run)
    var wfSpacing: Float = 550
    var wfCover: Float = 0.27
    var wfEdge: Float = 0.5
    var wfStagger: Float = 0
    var brightPow: Float = 0.5
    var dripVar: Float = 0.4

    // Liquid
    var gravity: Float = 605
    var maxSpeed: Float = 115
    var drag: Float = 8.8
    var wobble: Float = 0.05
    var smooth: Float = 1

    // Tiny-pixel TV static (independent of grain sparkles)
    var tvStatic: Float = 0.24
    var tvPixel: Float = 3
    var tvSpeed: Float = 22

    // Background static & sparkling frost grains
    var stTone: Float = 1
    var stContrast: Float = 0
    var stGrain: Float = 340
    var stCrackle: Float = 20
    var stCrackleSharp: Float = 1
    var stSparkle: Float = 0.78
    var stSparkleSpeed: Float = 0.25

    // Sunlit crystal suncatcher reflections
    var sunDensity: Float = 0.72
    var sunStrength: Float = 1.1
    var sunSize: Float = 0.55
    var sunSoft: Float = 1.75
    var sunElong: Float = 0.8
    var sunStar: Float = 0.45
    var sunStarSize: Float = 0.8
    var sunDrift: Float = 0.75
    var sunWhite: Float = 0.3

    // The rainbow colours behind (live static + suncatcher reflections revealed as the screen falls away)
    var bhSpeed: Float = 0.245
    var bhSpread: Float = 1.57
    var bhSat: Float = 1
    var bhBright: Float = 0.73
    // Picked colours for it: 1...8, walked in a loop, as values of the colour space the melt is
    // drawn in, and shown as they are. nil = its own rainbow, softened by bhSat.
    var behind: [SIMD4<Float>]? = nil

    /// The rainbow's six colours as it shows them: red, yellow, green, cyan, blue and magenta,
    /// softened by bhSat. (As picked colours, these six give the rainbow itself.)
    var rainbow: [SIMD4<Float>] {
        let pure: [SIMD3<Float>] = [SIMD3(1, 0, 0), SIMD3(1, 1, 0), SIMD3(0, 1, 0), SIMD3(0, 1, 1), SIMD3(0, 0, 1), SIMD3(1, 0, 1)]
        return pure.map { c in
            let grey = SIMD3<Float>(repeating: 0.299 * c.x + 0.587 * c.y + 0.114 * c.z)
            let s = (grey + (c - grey) * bhSat) * bhBright
            return SIMD4(s.x, s.y, s.z, 1)
        }
    }

    // Colour of the whole melt (0 = screenshot keeps its exact live-screen colours)
    var hue: Float = 0
    var hueSpeed: Float = 0.49
    var hueScale: Float = 0.2
    var chroma: Float = 0

    // Performance
    var fps: Double = 30            // frames per second while melting
    var restAfter: Double = 600     // seconds at full speed, then rest
    var restFPS: Double = 20        // frames per second when resting; each frame moves the same
                                    // amount, so the melt also slows to restFPS / fps of its speed
}
