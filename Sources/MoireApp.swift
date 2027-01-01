// MoireDesk: an interactive moiré wallpaper. A menu-bar app with no Dock icon.
//
// One borderless, click-through window per screen sits just above the system wallpaper and
// below the desktop icons, on every Space. Each window holds two Metal layers:
//   - the background, drawn once (and again after display changes or wake);
//   - a small square around the cursor, redrawn only while the colours are shifting.
// Nothing runs while the cursor is still and the colours have settled, or while the cursor is
// over an app window: the frame loop pauses and waits for the next mouse move. The frame loop is
// timed by the screen the cursor is on, so frames line up with that screen's refresh.
//
// Spin style (the default): the whole screen's colours turn all the time, so
// the background layer is redrawn every frame and the square is not used. Frame rate: 60 while
// the cursor moves over the desktop, 30 while it rests there, 15 while it is over app windows.
// Nothing is drawn while the screens sleep or are locked, the screensaver runs, or a screen is
// fully covered.
//
// The app is also the screensaver (Screensaver.swift): the screen melts, starting from the live
// screen. The wallpaper stands still from the moment the melt takes its picture of the screen
// until the melt is over (suspend reason "melt").
//
// Colours: two ready-made schemes, and "Custom": the colours picked in the Colours window
// (ColoursWindow.swift), which also holds the colours behind the screensaver's melting picture.
// Kept in UserDefaults: colours (colour | blackAndWhite | custom), customColours, customEdges.

import AppKit
import Metal
import QuartzCore
import ServiceManagement

// MARK: - One screen

final class DeskScreen {
    let screen: NSScreen
    let displayID: CGDirectDisplayID
    let frame: CGRect               // global points
    let scale: CGFloat
    let pixelW: Int, pixelH: Int
    let window: NSWindow
    private let gpu: MoireGPU
    private let background = CAMetalLayer()
    private let overlay = CAMetalLayer()
    private let side: Int           // overlay square, pixels
    private var band: MTLTexture?
    private var extra: MTLTexture?          // spin: each pixel's own extra turn
    private var boulderGPU: BoulderOpalGPU?
    private var boulderCache: BoulderOpalCache?
    private var overlayShown = false
    private var everVisible = false

    init(screen: NSScreen, settings: MoireSettings, gpuFor: (CGDirectDisplayID) throws -> MoireGPU) throws {
        self.screen = screen
        frame = screen.frame
        scale = screen.backingScaleFactor
        pixelW = Int((frame.width * scale).rounded())
        pixelH = Int((frame.height * scale).rounded())
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        displayID = id
        gpu = try gpuFor(id)
        side = Int((CGFloat(settings.extent) * scale).rounded(.up)) * 2 + 4

        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.setFrame(frame, display: false)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        window.ignoresMouseEvents = true
        window.isOpaque = true
        window.hasShadow = false
        window.backgroundColor = .black
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none

        let root = CALayer()
        root.backgroundColor = CGColor(gray: 0, alpha: 1)
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.layer = root                       // layer-hosting: we own the layer tree
        view.wantsLayer = true
        window.contentView = view

        for l in [background, overlay] {
            l.device = gpu.device
            l.pixelFormat = .bgra8Unorm
            l.framebufferOnly = true
            l.contentsScale = scale
            l.magnificationFilter = .nearest    // 1:1 pixels; the moiré depends on it
            l.minificationFilter = .nearest
            l.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            l.actions = ["position": NSNull(), "bounds": NSNull(), "frame": NSNull(), "hidden": NSNull(), "contents": NSNull()]
        }
        background.isOpaque = true
        background.frame = root.bounds
        background.drawableSize = CGSize(width: pixelW, height: pixelH)
        background.maximumDrawableCount = 3     // spin redraws it every frame
        overlay.isOpaque = false
        overlay.presentsWithTransaction = true      // keep its position and content in step
        overlay.drawableSize = CGSize(width: side, height: side)
        overlay.maximumDrawableCount = 3
        overlay.isHidden = true
        root.addSublayer(background)
        root.addSublayer(overlay)

        window.orderFrontRegardless()
    }

    private func uniforms(_ s: MoireSettings) -> MoireUniforms {
        var u = MoireUniforms(s, scale: scale)
        u.originX = Float(frame.minX)
        u.originY = Float(frame.maxY)
        u.texW = Float(pixelW)
        u.texH = Float(pixelH)
        return u
    }

    /// Draws the still background once and keeps each pixel's band value for the overlay.
    /// Spin: also makes the extra-turn texture (kept when only the colours change).
    func drawBackground(_ s: MoireSettings) {
        guard let band = gpu.makeBandTexture(width: pixelW, height: pixelH),
              let drawable = background.nextDrawable(),
              let cb = gpu.queue.makeCommandBuffer() else { NSLog("MoireDesk: background setup failed"); return }
        self.band = band
        if s.style == .spin && extra == nil {
            extra = gpu.makeSpinTexture(cb, width: pixelW, height: pixelH)
            if gpu.spinStepPSO == nil { NSLog("MoireDesk: this GPU can't write textures in place; the cursor won't speed up the spin") }
        }
        gpu.encodeBase(cb, color: drawable.texture, band: band, uniforms: uniforms(s), palette: MoireGPU.palette(s))
        cb.present(drawable)
        cb.commit()
    }

    /// Is any of this screen's desktop visible? (Until the window has once reported itself
    /// visible, assume it is, in case macOS never reports it for a desktop-level window.)
    var isShown: Bool {
        let v = window.occlusionState.contains(.visible)
        if v { everVisible = true }
        return v || !everVisible
    }

    /// Spin: adds `amount` cycles of extra turn around the cursor (if it reaches this screen),
    /// then redraws the whole screen with the whole-screen turn `turn` (cycles).
    func drawSpin(turn: Double, cursor p: CGPoint, amount: Double, settings s: MoireSettings) {
        if band == nil || extra == nil { drawBackground(s) }
        guard let band, let extra, let drawable = background.nextDrawable(), let cb = gpu.queue.makeCommandBuffer() else { return }
        if amount > 0, touches(p, radius: CGFloat(s.extent)) {
            gpu.encodeSpinStep(cb, extra: extra, cx: Float((p.x - frame.minX) * scale), cy: Float((frame.maxY - p.y) * scale),
                               sizePx: s.spinSize * Float(scale), reachPx: s.extent * Float(scale), amount: Float(amount))
        }
        var u = uniforms(s)
        u.spinG = Float(turn)
        gpu.encodeSpinShow(cb, target: drawable.texture, band: band, extra: extra, uniforms: u, palette: MoireGPU.palette(s))
        cb.present(drawable)
        cb.commit()
    }

    /// Boulder Opal: pre-bakes static stone & opal noise maps once (or when geometry/style changes),
    /// then runs the zero-noise live hover pass with the cursor as the opal light source.
    func drawBoulderOpal(cursor p: CGPoint, settings s: BoulderOpalSettings) {
        let bgpu: BoulderOpalGPU
        if let existing = boulderGPU {
            bgpu = existing
        } else {
            do { bgpu = try BoulderOpalGPU.get(gpu.device); boulderGPU = bgpu }
            catch { NSLog("MoireDesk: boulder opal setup failed: \(error)"); return }
        }
        guard let drawable = background.nextDrawable(), let cb = bgpu.queue.makeCommandBuffer() else { return }
        let cache: BoulderOpalCache
        if let c = boulderCache, c.width == pixelW, c.height == pixelH, c.key == s.bakeKey {
            cache = c
        } else if let baked = bgpu.encodeBake(cb, width: pixelW, height: pixelH, scale: scale, settings: s, reusing: boulderCache) {
            boulderCache = baked
            cache = baked
        } else {
            NSLog("MoireDesk: boulder opal bake failed")
            return
        }
        let lx = Float((p.x - frame.minX) * scale)
        let ly = Float((frame.maxY - p.y) * scale)
        bgpu.encodeShow(cb, target: drawable.texture, cache: cache, scale: scale, lightX: lx, lightY: ly, settings: s)
        cb.present(drawable)
        cb.commit()
    }

    /// Frees the pre-baked Boulder Opal textures when switching back to a moiré scheme.
    func releaseBoulderOpal() {
        boulderCache = nil
    }

    /// Does the area around the cursor reach into this screen?
    func touches(_ p: CGPoint, radius: CGFloat) -> Bool {
        frame.insetBy(dx: -radius, dy: -radius).contains(p)
    }

    func drawOverlay(cursor p: CGPoint, phase: Double, hover: Double, light: CGPoint, lightI: Double, settings s: MoireSettings) {
        guard let band else { return }
        let cx = (p.x - frame.minX) * scale
        let cy = (frame.maxY - p.y) * scale
        let offX = Int(cx.rounded(.down)) - side / 2
        let offY = Int(cy.rounded(.down)) - side / 2
        guard let drawable = overlay.nextDrawable(), let cb = gpu.queue.makeCommandBuffer() else { return }
        var u = uniforms(s)
        u.phase = Float(phase)
        u.hover = Float(hover)
        u.cursorX = Float(cx)
        u.cursorY = Float(cy)
        u.offX = Float(offX)
        u.offY = Float(offY)
        u.lightX = Float((light.x - frame.minX) * scale)
        u.lightY = Float((frame.maxY - light.y) * scale)
        u.lightI = Float(lightI)
        gpu.encodeOverlay(cb, target: drawable.texture, band: band, uniforms: u, palette: MoireGPU.palette(s))
        cb.commit()
        cb.waitUntilScheduled()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        overlay.frame = CGRect(x: CGFloat(offX) / scale, y: CGFloat(pixelH - offY - side) / scale,
                               width: CGFloat(side) / scale, height: CGFloat(side) / scale)
        overlay.isHidden = false
        drawable.present()
        CATransaction.commit()
        overlayShown = true
    }

    func hideOverlay() {
        guard overlayShown else { return }
        overlayShown = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        overlay.isHidden = true
        CATransaction.commit()
    }

    func close() {
        window.orderOut(nil)
        window.close()
    }
}

// MARK: - The app

@main
final class MoireApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private static var instance: MoireApp?

    static func main() {
        let app = NSApplication.shared
        let delegate = MoireApp()
        instance = delegate
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    private var settings = MoireSettings()
    private var screens: [DeskScreen] = []
    private var link: CADisplayLink?
    private var linkDisplay: CGDirectDisplayID = 0     // the screen whose refresh times the frames
    private var statusItem: NSStatusItem?
    private var pauseItem: NSMenuItem?
    private var colourItems: [(MoireSettings.Colours, NSMenuItem)] = []
    private var colours: MoireSettings.Colours = .colour
    private var customColours: [UInt32] = []       // picked in the Colours window (fewer than 2: none yet)
    private var customEdges = 0.3                  // 0 sharp ... 1 soft
    private var coloursWindow: ColoursWindow?
    private var boulderSettings = BoulderOpalSettings.load()
    private var boulderWindow: BoulderOpalWindow?
    private var boulderDirty = false
    private var loginItem: NSMenuItem?
    private var saverItem: NSMenuItem?
    private var saverStatusItem: NSMenuItem?
    private var saverStartItem: NSMenuItem?
    private var saverPermissionItem: NSMenuItem?
    private var saverIdleItem: NSMenuItem?              // "Start When Idle", with the times below it
    private var saverIdleItems: [NSMenuItem] = []
    private var monitor: Any?
    private var poll: Timer?
    private var rebuildPending = false
    private var userPaused = false
    private var suspendReasons = Set<String>()     // sleep, lock, saver, session: draw nothing

    // Cursor state, in global points (y up)
    private var pos = CGPoint.zero
    private var hasPos = false
    private var active = 0.0        // 1 right after the cursor moves, settles back to 0
    private var hover = 0.0         // circle fade in and out
    private var phase = 0.0         // colour shift inside the circle, in palette cycles
    private var light = 0.0         // opal light strength: rises over lightRise, fades with active
    private var turn = 0.0          // spin: the whole screen's turn, in palette cycles
    private var lastTick: CFTimeInterval = 0
    private var lastMouse = CGPoint(x: -99999, y: -99999)
    private var layerOf: [Int: Int] = [:]   // window number -> window layer
    private var layerCacheAt: CFTimeInterval = 0

    func applicationDidFinishLaunching(_ n: Notification) {
        let d = UserDefaults.standard
        if let saved = d.array(forKey: "customColours") as? [Int], saved.count >= 2 {
            customColours = saved.prefix(8).map { UInt32(truncatingIfNeeded: $0) & 0xffffff }
            customEdges = min(1, max(0, d.object(forKey: "customEdges") as? Double ?? 0.3))
        }
        if let saved = d.string(forKey: "colours"), let c = MoireSettings.Colours(rawValue: saved) {
            colours = c
        }
        if colours == .custom, customColours.count < 2 { colours = .colour }
        applyColours()
        buildMenu()
        rebuild()
        if colours == .custom, !MoireGPU.ramps {       // known only now that the shaders are compiled
            applyColours()
            redraw()
        }

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let wc = NSWorkspace.shared.notificationCenter
        wc.addObserver(self, selector: #selector(screensChanged), name: NSWorkspace.didWakeNotification, object: nil)
        wc.addObserver(self, selector: #selector(screensChanged), name: NSWorkspace.screensDidWakeNotification, object: nil)

        // Draw nothing while the screens sleep or are locked, the screensaver runs, or another
        // user's session is active
        func on(_ c: NotificationCenter, _ name: String, _ reason: String, _ suspend: Bool) {
            c.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in self?.suspend(reason, suspend) }
        }
        on(wc, NSWorkspace.screensDidSleepNotification.rawValue, "sleep", true)
        on(wc, NSWorkspace.screensDidWakeNotification.rawValue, "sleep", false)
        on(wc, NSWorkspace.sessionDidResignActiveNotification.rawValue, "session", true)
        on(wc, NSWorkspace.sessionDidBecomeActiveNotification.rawValue, "session", false)
        let dc = DistributedNotificationCenter.default()
        on(dc, "com.apple.screenIsLocked", "lock", true)
        on(dc, "com.apple.screenIsUnlocked", "lock", false)
        on(dc, "com.apple.screensaver.didstart", "saver", true)
        on(dc, "com.apple.screensaver.willstop", "saver", false)
        on(dc, "com.apple.screensaver.didstop", "saver", false)

        // Wake the frame loop on mouse moves anywhere (no permission needed for mouse events);
        // a slow poll backs it up in case the monitor is not delivered.
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]) { [weak self] _ in
            self?.wake()
            Screensaver.shared.pointerAt(NSEvent.mouseLocation)      // its hot corner
        }
        poll = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.wake()
            Screensaver.shared.pointerAt(NSEvent.mouseLocation)
        }
        poll?.tolerance = 0.2

        // The screensaver: while it takes its picture and melts it, the wallpaper stands still
        Screensaver.shared.freezeWallpaper = { [weak self] on in self?.suspend("melt", on) }
        Screensaver.shared.start()
    }

    func applicationWillTerminate(_ n: Notification) {
        Screensaver.shared.appWillQuit()
    }

    // MARK: screens

    @objc private func screensChanged() {
        guard !rebuildPending else { return }
        rebuildPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            self?.rebuildPending = false
            self?.rebuild()
        }
    }

    private func rebuild() {
        screens.forEach { $0.close() }
        screens = []
        if colours == .boulderOpal && !hasPos { pos = NSEvent.mouseLocation; hasPos = true }
        for s in NSScreen.screens {
            do {
                let d = try DeskScreen(screen: s, settings: settings) { id in
                    // The GPU that drives this display, so no other GPU is woken up
                    guard let dev = CGDirectDisplayCopyCurrentMetalDevice(id)
                            ?? MTLCopyAllDevices().first(where: { $0.isLowPower }) ?? MTLCopyAllDevices().first
                    else { throw MoireError("no Metal device") }
                    return try MoireGPU.get(dev)
                }
                if colours == .boulderOpal {
                    d.drawBoulderOpal(cursor: pos, settings: boulderSettings)
                } else {
                    d.drawBackground(settings)
                }
                screens.append(d)
            } catch {
                NSLog("MoireDesk: screen setup failed: \(error)")
            }
        }
        layerOf = [:]
        link?.invalidate()          // the screens may have changed
        link = nil
        linkDisplay = 0
        timeFrames(for: NSEvent.mouseLocation)
        wake()
    }

    /// Times the frame loop by the refresh of the screen the cursor is on.
    private func timeFrames(for p: CGPoint) {
        guard let d = screens.first(where: { $0.frame.contains(p) }) ?? screens.first else { return }
        if link != nil && d.displayID == linkDisplay { return }
        let wasPaused = link?.isPaused ?? true
        link?.invalidate()
        let l = d.screen.displayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        l.isPaused = wasPaused
        link = l
        linkDisplay = d.displayID
    }

    // MARK: frame loop

    private func suspend(_ reason: String, _ on: Bool) {
        if on {
            suspendReasons.insert(reason)
            link?.isPaused = true
        } else if suspendReasons.remove(reason) != nil {
            wake()
        }
    }

    private func wake() {
        guard !userPaused else { return }
        let m = NSEvent.mouseLocation
        timeFrames(for: m)
        guard let link else { return }
        if colours == .boulderOpal {
            // Boulder Opal: responds whenever the pointer moves (even over app windows), and pauses
            // completely at 0% GPU once the smoothed light catches up.
            let moved = m != lastMouse
            if moved { lastMouse = m; suspendReasons.remove("saver") }
            guard suspendReasons.isEmpty else { return }
            if link.isPaused, moved || boulderDirty {
                lastTick = CACurrentMediaTime() - 1.0 / 60
                link.isPaused = false
            }
            return
        }
        if settings.style == .spin {
            // Spin never settles: keep the loop running unless something above says not to
            if m != lastMouse { lastMouse = m; suspendReasons.remove("saver") }   // any mouse move ends the screensaver
            guard suspendReasons.isEmpty, link.isPaused else { return }
            lastTick = CACurrentMediaTime() - 1.0 / 60
            link.isPaused = false
            return
        }
        guard suspendReasons.isEmpty else { return }
        let moved = m != lastMouse
        lastMouse = m
        guard link.isPaused, moved || hover > 0.002 else { return }
        if !overDesktop(m) && hover < 0.002 { return }       // over an app window: nothing to show
        let now = CACurrentMediaTime()
        if lastTick > 0 { active *= exp(-(now - lastTick) / settings.settle); light = min(light, active) }   // time spent paused
        lastTick = now - 1.0 / 60
        link.isPaused = false
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        let dt = min(0.1, max(0.001, now - lastTick))
        lastTick = now
        let s = settings
        let m = NSEvent.mouseLocation
        lastMouse = m
        if !hasPos { pos = m; hasPos = true }

        if colours == .boulderOpal {
            let fB = 1 - pow(0.08, dt * 60)
            let prevB = pos
            pos.x += (m.x - pos.x) * fB
            pos.y += (m.y - pos.y) * fB
            let speedB = hypot(pos.x - prevB.x, pos.y - prevB.y) / dt
            let rem = hypot(m.x - pos.x, m.y - pos.y)
            let moving = rem > 0.12 || speedB > 2.0
            if moving || boulderDirty {
                let desk = overDesktop(m)
                var shown = 0
                for d in screens where d.isShown {
                    d.drawBoulderOpal(cursor: pos, settings: boulderSettings)
                    shown += 1
                }
                if shown > 0 { boulderDirty = false }
                let fps: Float = shown == 0 ? 10 : (desk ? 60 : 30)
                if l.preferredFrameRateRange.preferred != fps {
                    l.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 60, preferred: fps)
                }
                timeFrames(for: m)
                if !moving && !boulderDirty {
                    pos = m
                    l.isPaused = true
                }
            } else {
                pos = m
                l.isPaused = true
            }
            return
        }

        let f = s.follow > 0 ? 1 - pow(s.follow, dt * 60) : 1
        let prev = pos
        pos.x += (m.x - pos.x) * f
        pos.y += (m.y - pos.y) * f
        let speed = hypot(pos.x - prev.x, pos.y - prev.y) / dt        // points per second
        if speed > 5 { active += (1 - active) * (1 - exp(-dt / 0.15)) } else { active *= exp(-dt / s.settle) }

        let desk = overDesktop(m)
        let target = desk ? 1.0 : 0.0
        hover += (target - hover) * (1 - exp(-dt / 0.12))
        if abs(hover - target) < 0.002 { hover = target }
        if s.style == .spin {
            // Extra turn at the cursor (cycles/s): full while it moves over the desktop, fading with
            // `settle` to spinRest once it rests, none over app windows
            let boost = s.spinBoost * hover * (s.spinRest + (1 - s.spinRest) * active)
            turn = (turn + s.spin * dt).truncatingRemainder(dividingBy: 1)
            var shown = 0
            for d in screens where d.isShown {
                d.drawSpin(turn: turn, cursor: pos, amount: boost * dt, settings: s)
                shown += 1
            }
            let following = hypot(m.x - pos.x, m.y - pos.y) > 0.05 || speed > 5
            let fps: Float = shown == 0 ? 10 : !desk ? s.spinFPSWindows : following ? s.spinFPSMoving : s.spinFPSDesk
            if l.preferredFrameRateRange.preferred != fps {
                l.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 60, preferred: fps)
            }
            timeFrames(for: m)
            return
        }

        let v = s.restFlow + (s.flow - s.restFlow) * active          // cycles per second
        if desk { phase = (phase + v * dt).truncatingRemainder(dividingBy: 1) }
        if active > light { light += (active - light) * (1 - exp(-dt / max(0.02, s.lightRise))) } else { light = active }
        let opal = s.style == .opal
        let wob = 2 * Double.pi * phase
        let lightAt = CGPoint(x: pos.x + CGFloat(s.shimmer) * CGFloat(cos(wob)), y: pos.y + CGFloat(s.shimmer) * CGFloat(sin(wob)))

        let r = CGFloat(s.extent)
        for d in screens {
            if hover > 0, !(opal && light * hover < 0.004), d.touches(pos, radius: r) {
                d.drawOverlay(cursor: pos, phase: phase, hover: hover, light: lightAt, lightI: light * hover, settings: s)
            } else {
                d.hideOverlay()
            }
        }

        // Pause when nothing will change, otherwise pick a frame rate for what is changing
        let following = hypot(m.x - pos.x, m.y - pos.y) > 0.05 || speed > 5
        // (opal: until the light has faded, at 2% of full strength; it is hidden below 0.4%)
        let still = opal ? light < 0.02 : v < s.stopBelow
        if !following && hover == target && (still || !desk) {
            if still { active = 0; light = 0; screens.forEach { $0.hideOverlay() } }
            l.isPaused = true
            return
        }
        let fps: Float = following ? 60 : (v > 0.4 ? 30 : 20)
        if l.preferredFrameRateRange.preferred != fps {
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 60, preferred: fps)
        }
        timeFrames(for: m)          // moved to another screen: follow its refresh from the next frame
    }

    /// Is the cursor over bare desktop (no app window, Dock or menu bar under it)?
    private func overDesktop(_ p: CGPoint) -> Bool {
        let n = NSWindow.windowNumber(at: p, belowWindowWithWindowNumber: 0)
        if n <= 0 || screens.contains(where: { $0.window.windowNumber == n }) { return true }
        let now = CACurrentMediaTime()
        if now - layerCacheAt > 30 { layerOf = [:]; layerCacheAt = now }
        if let l = layerOf[n] { return l < 0 }
        let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(n)) as? [[String: Any]]
        let layer = info?.first?[kCGWindowLayer as String] as? Int ?? 0
        layerOf[n] = layer
        return layer < 0            // desktop, desktop icons; app windows are at 0 and above
    }

    // MARK: menu

    private func buildMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "circle.hexagongrid", accessibilityDescription: "MoireDesk")
        let menu = NSMenu()
        menu.delegate = self
        let p = NSMenuItem(title: "Pause", action: #selector(togglePause), keyEquivalent: "")
        p.target = self
        let l = NSMenuItem(title: "Start at Login", action: #selector(toggleLogin), keyEquivalent: "")
        l.target = self
        let q = NSMenuItem(title: "Quit MoireDesk", action: #selector(quit), keyEquivalent: "q")
        q.target = self
        for (c, title) in [(MoireSettings.Colours.colour, "Colour"), (.blackAndWhite, "Black & White"), (.boulderOpal, "Boulder Opal"), (.custom, "Custom")] {
            let it = NSMenuItem(title: title, action: #selector(pickColours(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = c.rawValue
            menu.addItem(it)
            colourItems.append((c, it))
        }
        let ce = NSMenuItem(title: "Colours…", action: #selector(openColours), keyEquivalent: "")
        ce.target = self
        menu.addItem(ce)
        let bo = NSMenuItem(title: "Boulder Opal Settings…", action: #selector(openBoulderOpal), keyEquivalent: "")
        bo.target = self
        menu.addItem(bo)
        menu.addItem(.separator())
        // The screensaver
        let ss = NSMenuItem(title: "Start Screensaver Now", action: #selector(startSaver), keyEquivalent: "")
        ss.target = self
        let so = NSMenuItem(title: "Screensaver", action: #selector(toggleSaver), keyEquivalent: "")
        so.target = self
        let st = NSMenuItem(title: "", action: nil, keyEquivalent: "")       // what starts it, or what it is waiting for
        st.isEnabled = false
        let sp = NSMenuItem(title: "Allow Screen Recording…", action: #selector(allowRecording), keyEquivalent: "")
        sp.target = self
        // After how long without a key or the mouse it starts by itself
        let si = NSMenuItem(title: "Start When Idle", action: nil, keyEquivalent: "")
        let times = NSMenu(title: si.title)
        for (title, seconds) in Screensaver.idleChoices {
            if seconds == 0 { times.addItem(.separator()) }                   // Never, apart from the times
            let it = NSMenuItem(title: title, action: #selector(pickIdle(_:)), keyEquivalent: "")
            it.target = self
            it.tag = Int(seconds)
            times.addItem(it)
            saverIdleItems.append(it)
        }
        si.submenu = times
        saverIdleItem = si
        menu.addItem(ss)
        menu.addItem(so)
        menu.addItem(si)
        menu.addItem(st)
        menu.addItem(sp)
        menu.addItem(.separator())
        menu.addItem(p)
        menu.addItem(l)
        menu.addItem(.separator())
        menu.addItem(q)
        item.menu = menu
        statusItem = item
        pauseItem = p
        loginItem = l
        saverStartItem = ss
        saverItem = so
        saverStatusItem = st
        saverPermissionItem = sp
    }

    func menuWillOpen(_ menu: NSMenu) {
        pauseItem?.state = userPaused ? .on : .off
        for (c, it) in colourItems {
            it.state = c == colours ? .on : .off
            if c == .custom { it.isHidden = customColours.count < 2 }      // nothing picked yet
        }
        loginItem?.state = SMAppService.mainApp.status == .enabled ? .on : .off
        let saver = Screensaver.shared
        saverItem?.state = saver.isOn ? .on : .off
        saverStatusItem?.title = saver.statusLine
        saverStartItem?.isHidden = !saver.isOn || saver.needsPermission
        saverPermissionItem?.isHidden = !saver.needsPermission
        saverIdleItem?.isHidden = !saver.isOn
        let idle = Int(saver.idleChoice)
        for it in saverIdleItems { it.state = it.tag == idle ? .on : .off }
    }

    @objc private func pickIdle(_ sender: NSMenuItem) { Screensaver.shared.idleChoice = Double(sender.tag) }
    @objc private func startSaver() { Screensaver.shared.startFromMenu() }
    @objc private func toggleSaver() { Screensaver.shared.isOn.toggle() }
    @objc private func allowRecording() { Screensaver.shared.askForPermission() }

    // MARK: colours

    @objc private func pickColours(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let c = MoireSettings.Colours(rawValue: raw), c != colours else { return }
        choose(c)
    }

    /// Changes the wallpaper's colour scheme (from the menu or the Colours window)
    private func choose(_ c: MoireSettings.Colours) {
        if c == .custom, customColours.count < 2 { return }
        let wasBoulder = colours == .boulderOpal
        colours = c
        UserDefaults.standard.set(c.rawValue, forKey: "colours")
        if wasBoulder && c != .boulderOpal {
            screens.forEach { $0.releaseBoulderOpal() }
        }
        if c == .boulderOpal {
            if !hasPos { pos = NSEvent.mouseLocation; hasPos = true }
            screens.forEach { $0.hideOverlay() }
            boulderDirty = true
        }
        applyColours()
        redraw()
        wake()
        if let w = coloursWindow {
            let (shown, edges) = shownWallpaper
            w.setWallpaper(shown, edges: edges)
        }
    }

    /// Puts the chosen scheme into the settings
    private func applyColours() {
        if colours == .custom {
            settings.pick(customColours, edges: Float(customEdges), ramps: MoireGPU.ramps)
        } else {
            settings.apply(colours)
        }
    }

    /// Shows the wallpaper in the colours as they are now
    private func redraw() {
        if colours == .boulderOpal {
            boulderDirty = true
            if !suspendReasons.contains("melt") {
                if !hasPos { pos = NSEvent.mouseLocation; hasPos = true }
                for d in screens where d.isShown { d.drawBoulderOpal(cursor: pos, settings: boulderSettings) }
                boulderDirty = false
            }
            return
        }
        guard settings.style == .spin else {
            screens.forEach { $0.drawBackground(settings) }     // the area around the cursor follows on its next frame
            return
        }
        // Spin draws every frame from the settings, so the next frame has the new colours. While
        // the frames stand still, draw one here; but never under the screensaver's hand-over.
        if link?.isPaused ?? true, !suspendReasons.contains("melt") {
            screens.forEach { $0.drawSpin(turn: turn, cursor: pos, amount: 0, settings: settings) }
        }
    }

    /// The wallpaper's colours as the Colours window shows them: the picked ones, or a ready-made
    /// scheme's colours as they look on the screen, with the edges setting that comes nearest
    private var shownWallpaper: ([UInt32], Double) {
        switch colours {
        case .custom: return (customColours, customEdges)
        case .colour: return (settings.shownPalette, 0.3)
        case .blackAndWhite: return (settings.shownPalette, 0)
        case .boulderOpal: return (settings.shownPalette, 0.3)
        }
    }

    /// The screensaver's colours as swatches: the picked ones, or its own rainbow as the main
    /// screen shows it
    private func saverSwatches() -> [NSColor] {
        if let picked = Screensaver.shared.colours { return picked.map { NSColor(wide: $0) } }
        let screen = NSScreen.main?.colorSpace
        let space = screen.flatMap { $0.colorSpaceModel == .rgb ? $0 : nil } ?? .sRGB
        return MeltSettings().rainbow.map {
            NSColor(colorSpace: space, components: [CGFloat($0.x), CGFloat($0.y), CGFloat($0.z), 1], count: 4)
        }
    }

    @objc private func openBoulderOpal() {
        let w = boulderWindow ?? makeBoulderOpalWindow()
        boulderWindow = w
        w.set(boulderSettings)
        w.show()
    }

    private func makeBoulderOpalWindow() -> BoulderOpalWindow {
        editKeys()
        let w = BoulderOpalWindow()
        w.onChange = { [weak self] updated, _ in
            guard let self else { return }
            self.boulderSettings = updated
            updated.save()
            if self.colours != .boulderOpal {
                self.choose(.boulderOpal)
            } else {
                self.redraw()
            }
        }
        return w
    }

    @objc private func openColours() {
        let w = coloursWindow ?? makeColoursWindow()
        coloursWindow = w
        let (shown, edges) = shownWallpaper
        w.setWallpaper(shown, edges: edges)
        w.setSaver(saverSwatches())
        w.show()                // (its Preview button is set as it comes to the front)
    }

    private func makeColoursWindow() -> ColoursWindow {
        editKeys()
        let w = ColoursWindow()
        w.onWallpaper = { [weak self] picked, edges in
            guard let self, picked.count >= 2 else { return }
            self.customColours = Array(picked.prefix(8))
            self.customEdges = min(1, max(0, edges))
            self.colours = .custom
            let d = UserDefaults.standard
            d.set(self.customColours.map { Int($0) }, forKey: "customColours")
            d.set(self.customEdges, forKey: "customEdges")
            d.set(MoireSettings.Colours.custom.rawValue, forKey: "colours")
            self.applyColours()
            self.redraw()
        }
        w.onPreset = { [weak self] c in self?.choose(c) }
        w.onSaver = { [weak self] picked in
            Screensaver.shared.colours = picked
            if picked == nil, let self { self.coloursWindow?.setSaver(self.saverSwatches()) }     // back to its own
        }
        w.onPreview = { Screensaver.shared.preview() }
        w.onFront = { [weak w] in
            let no = Screensaver.shared.whyNotNow
            w?.setPreview(no == nil, why: no.map { "Not now: \($0)" } ?? "")
        }
        return w
    }

    /// The app shows no menu bar, but the keys of one still work in its windows. Without these,
    /// a colour code could not be pasted into the colour picker.
    private func editKeys() {
        guard NSApp.mainMenu == nil else { return }
        func menu(_ title: String, _ items: [(String, Selector, String)]) -> NSMenuItem {
            let m = NSMenu(title: title)
            for (name, action, key) in items { m.addItem(withTitle: name, action: action, keyEquivalent: key) }
            let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            it.submenu = m
            return it
        }
        let main = NSMenu()
        main.addItem(menu("MoireDesk", []))
        main.addItem(menu("File", [("Close Window", #selector(NSWindow.performClose(_:)), "w")]))
        main.addItem(menu("Edit", [("Undo", Selector(("undo:")), "z"), ("Redo", Selector(("redo:")), "Z"),
                                   ("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
                                   ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")]))
        NSApp.mainMenu = main
    }

    @objc private func togglePause() {
        userPaused.toggle()
        if userPaused {
            link?.isPaused = true
            hover = 0
            screens.forEach { $0.hideOverlay() }
        } else {
            wake()
        }
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            let a = NSAlert()
            a.messageText = "Couldn't change Start at Login"
            a.informativeText = "\(error.localizedDescription)\n\nYou can add MoireDesk by hand in System Settings → General → Login Items."
            NSApp.activate(ignoringOtherApps: true)
            a.runModal()
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
