// MoireDesk's look. The values come from the playground's "Copy settings"
// (playground/index.html); the README lists which playground key is which setting here.
// Lengths are in points, so the pattern has the same size on both monitors.

struct MoireSettings {
    // Background
    var scale: Float = 590          // pattern size (pt)
    var bands: Float = 164          // band density
    var warp: Float = 3             // swirliness
    var palSmooth: Float = 0.88     // 0 = hard bands
    var palShift: Float = 0
    var palette: [UInt32] = [0xff0000, 0xffff00, 0x00ff00, 0x00ffff, 0x1a00ce, 0xff3df8]   // up to 8 colours, in a loop

    // Colour (applied to every style, in this order: blend, gap, gamma, contrast, brightness, saturation)
    var blend: Float = 0            // blend between colours: 0 straight sRGB (like CSS), 1 OKLab, 2 OKLCh (round the wheel)
    var gap: Float = 0              // dark halfway between two colours (0...1)
    var gamma: Float = 0.9          // mid-tones (above 1 = lighter)
    var contrast: Float = 3         // round mid-grey
    var bright: Float = 0.32        // added after contrast
    var sat: Float = 0.84           // saturation (0...2)
    // The moiré comes from how the bands fall on the pixel grid, so it depends on pixels per point.
    // Tuned on the Retina screen (2 px per pt); on a 1x screen the same pattern in points has twice
    // the bands per pixel and turns to grey noise. With this set, every screen gets the pattern
    // per pixel of a 2x screen (larger on a 1x screen). nil = same size in points everywhere.
    var textureScale: Double? = 2

    // Wide stripes get a 1-pixel smooth edge instead of a hard pixel step (in pixels; 0 = hard).
    // Fine stripes (under ~2 px) always keep hard pixels, because their aliasing is the moiré.
    var edgeAA: Float = 0.45        // (no effect while palSmooth = 1)

    // Around the cursor: which area the colours shift in
    enum Shape { case circle, contours }
    var shape: Shape = .contours
    //   circle
    var radius: Float = 217         // pt
    var soft: Float = 0.01          // edge softness
    //   contours: the bands of the pattern near the cursor's own band, so the area follows the
    //   pattern's shapes. It reaches along the bands up to `reach`, and across them up to
    //   `contourWidth` bands each side of the cursor's band (narrowing towards the far end).
    var contourWidth: Float = 10    // bands
    var reach: Float = 170          // pt
    var contourSoft: Float = 0.01   // edge softness
    var flow: Double = 0.36         // colour shift speed while moving (cycles/s)
    var settle: Double = 8.6        // seconds for the shift to slow down after the cursor stops
    var restFlow: Double = 0        // shift speed once settled (> 0 keeps drawing under a still cursor)
    var follow: Double = 0.09       // follow lag

    // How the cursor changes the colours
    enum Style { case shift, opal, spin }
    var style: Style = .spin
    //   shift: the colours inside the area above (circle or contours) shift by a flowing phase
    //   opal: the pattern is read as a relief lit by a light at the cursor. Colours shift with
    //   the angle between each spot's slope and the light, and a sheen follows the ridges. The
    //   light brightens over `lightRise` while the cursor moves and fades with `settle`.
    //   spin: the colours of the whole screen turn slowly, and faster near the cursor (below).
    var lightSize: Float = 40       // pt, radius
    var lightRise: Double = 0.19    // s
    var play: Float = 1.2           // play of colour (cycles at the steepest angle)
    var rings: Float = 2.14         // rainbow rings around the light (cycles at the rim)
    var relief: Float = 0.83        // surface relief
    var lightHeight: Float = 0.6    // light height (in light sizes); low = grazing light
    var sheen: Float = 0.29
    var sheenSharpness: Float = 6
    var shimmer: Float = 44         // pt: the light circles this much while the colours flow
    var lightFollowsBand: Float = 0.41 // 0...1: the light keeps to the cursor's band (width = contourWidth)

    // Spin: the whole screen turns through the colours at `spin`. Near the cursor (over bare
    // desktop) each spot turns faster by up to `spinBoost`, falling off as exp(-3 (d/spinSize)²),
    // so there is no edge. A spot keeps the extra turn it got ("catches up: never" in the
    // playground): its colour is the whole-screen turn plus its own extra turn. The extra turn
    // stays at full strength for `settle` after the cursor stops, then fades to `spinRest`.
    var spin: Double = 0.22         // cycles/s, whole screen
    var spinBoost: Double = 1.35    // extra cycles/s at the cursor
    var spinSize: Float = 240       // pt: the boost is 5% at this distance
    var spinRest: Double = 0.01     // part of the boost kept while the cursor rests

    /// The two colour schemes in the menu bar menu. The pattern, cursor and spin stay the same.
    /// (Raw values are saved in UserDefaults; an old "rainbow" falls back to the default, .colour.)
    enum Colours: String { case colour, blackAndWhite }
    mutating func apply(_ c: Colours) {
        switch c {
        case .colour:           // the default colours and grading
            palette = [0xff0000, 0xffff00, 0x00ff00, 0x00ffff, 0x1a00ce, 0xff3df8]
            palSmooth = 0.88; palShift = 0
            blend = 0; gap = 0; gamma = 0.9; contrast = 3; bright = 0.32; sat = 0.84
        case .blackAndWhite:    // hard black and white bands, no grading
            palette = [0x000000, 0xffffff]
            palSmooth = 0; palShift = 0.28
            blend = 0; gap = 0; gamma = 1; contrast = 1; bright = 0; sat = 0
        }
    }

    /// How far from the cursor anything can change (pt)
    var extent: Float {
        switch style {
        case .opal: return lightSize + shimmer
        case .spin: return spinSize * 2       // exp(-12): nothing left beyond this
        case .shift: return shape == .circle ? radius : reach
        }
    }

    // Performance
    var stopBelow: Double = 0.03    // shift speed (cycles/s) under which it counts as still
    // Spin redraws every screen on every frame: full rate while the cursor moves, less while it
    // rests on the desktop, least while it is over app windows.
    // Nothing is drawn while the screens sleep or are locked, the screensaver runs, or a screen
    // is fully covered.
    var spinFPSMoving: Float = 60
    var spinFPSDesk: Float = 30
    var spinFPSWindows: Float = 15
}
