// MoireDesk's screensaver: the screen melts, starting from the live screen with no black and no
// jump.
//
// Why it is in the app and not a macOS screensaver module: macOS starts every screensaver with
// an animation of its own (the desktop shrinks and fades through black), and it shows black
// until the module's view exists. A module cannot cover that. So MoireDesk shows the melt
// itself, a moment before macOS's screensaver is due:
//   1. the wallpaper stands still, and a picture of every screen is taken;
//   2. a borderless window over each screen shows that same picture, pixel for pixel what was
//      there a moment ago, on every screen in one step;
//   3. the picture melts.
// While it shows, MoireDesk holds a "display in use" power assertion, as a film player does,
// so macOS's own screensaver does not start on top. It ends at the first key, click, scroll or
// mouse movement. If macOS is set to ask for the password after its screensaver begins,
// MoireDesk locks the screen as the melt ends, before the desktop shows.
//
// Starts:
//   - idle time, chosen in the menu ("Start When Idle": after 1 minute to 1 hour, or Never).
//     Until something is chosen there, macOS's own setting is followed (System Settings > Lock
//     Screen > Start Screen Saver when inactive). Where macOS's own screensaver is due before
//     the menu's time, the melt comes `lead` seconds ahead of it, so that it is the melt that
//     starts and not macOS's screensaver. With Never in the menu MoireDesk starts nothing by
//     itself (macOS's own screensaver, if it has a time, comes as macOS has it);
//   - the hot corner, lower left by default (the corner must be free in System Settings >
//     Desktop & Dock > Hot Corners, or macOS's action would run as well);
//   - the menu;
//   - "Preview" in the Colours window. A preview is started by the person at the Mac, so
//     ending it does not lock the screen, unless it has run for as long as the idle time: from
//     then on the screensaver would have come, and locked, by itself.
//
// The colours behind the melting picture are the melt's own rainbow, or the ones picked in the
// Colours window (kept as `saverColours`).
//
// It needs Screen Recording permission, for the picture of the screen. Without it MoireDesk
// does nothing here and macOS's own screensaver starts as before.
//
// Safety: the windows cover every screen and swallow input, so they must never outstay the
// user. A watchdog thread looks for input by itself. If the main thread has not taken the
// windows down a second and a half later, the watchdog locks the screen if that is due,
// removes the windows through the window server, and restarts the app.
//
// Settings without a menu item (defaults write io.github.alyssa-adams.moiredesk <key> <value>):
//   saverCorner  bl | br | tl | tr | none     the hot corner (bl)
//   saverIdle    seconds                      the menu's "Start When Idle" (0 = Never); any number of seconds can be written here
//   saverLock    system | never               lock as the melt ends when macOS asks for the password (system)
//   saverTrace   true | false                 log a check of each start; holds the still picture 0.6 s longer (false)
// The log: ~/Library/Logs/MoireDesk/screensaver.log

import AppKit
import IOKit.pwr_mgt
import Metal
import QuartzCore
import SystemConfiguration

// MARK: - Log

enum SaverLog {
    static let url: URL = {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let d = base.appendingPathComponent("Logs/MoireDesk", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("screensaver.log")
    }()
    private static let lock = NSLock()
    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    static func write(_ s: String) {
        lock.lock(); defer { lock.unlock() }
        append(s)
    }

    /// For the watchdog: never waits for the log, because the thread that holds it may be the
    /// one that is stuck. The line is lost if the log is busy.
    static func writeIfFree(_ s: String) {
        guard lock.try() else { return }
        defer { lock.unlock() }
        append(s)
    }

    /// Call with the lock held
    private static func append(_ s: String) {
        let data = Data("\(stamp.string(from: Date())) pid=\(getpid()) \(s)\n".utf8)
        // Keep the log small: start over past 256 KB
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        if size < 256 * 1024, let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(data)
            try? h.close()
        } else {
            try? data.write(to: url)
        }
    }
}

// MARK: - What the system knows and does

/// System calls and settings. The ones that are not in the SDK are looked up by name, and each
/// is optional: the screensaver works without it, less well (see where it is used).
private enum Sys {
    private static func lib(_ path: String) -> UnsafeMutableRawPointer? { dlopen(path, RTLD_LAZY) }
    private static func fn<T>(_ lib: UnsafeMutableRawPointer?, _ name: String, as: T.Type) -> T? {
        guard let lib, let s = dlsym(lib, name) else { return nil }
        return unsafeBitCast(s, to: T.self)
    }
    private static let cg = lib("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
    private static let skylight = lib("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/Current/SkyLight")
    private static let login = lib("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login")

    private typealias WindowImageFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> UnsafeMutableRawPointer?
    private typealias IntFn = @convention(c) () -> Int32
    private typealias SetPropertyFn = @convention(c) (Int32, Int32, CFString, CFBoolean) -> Int32
    private typealias OrderFn = @convention(c) (Int32, UInt32, Int32, UInt32) -> Int32

    private static let windowImage = fn(cg, "CGWindowListCreateImage", as: WindowImageFn.self)   // gone from the SDK, still there
    private static let cursorVisible = fn(cg, "CGCursorIsVisible", as: IntFn.self)
    private static let connection = fn(skylight, "SLSMainConnectionID", as: IntFn.self)
    private static let setProperty = fn(skylight, "SLSSetConnectionProperty", as: SetPropertyFn.self)
    private static let order = fn(skylight, "SLSOrderWindow", as: OrderFn.self)
    private static let lockNow = fn(login, "SACLockScreenImmediate", as: IntFn.self)

    /// The rectangle (global display points, top-left origin) exactly as the window server
    /// shows it, at full resolution, without the pointer. Any thread; it asks the window server.
    static func screenImage(_ rect: CGRect) -> CGImage? {
        guard let f = windowImage, let p = f(rect, 1 /* what is on screen */, 0, 1 << 3 /* best resolution */) else { return nil }
        return Unmanaged<CGImage>.fromOpaque(p).takeRetainedValue()
    }

    static var mayRecordScreen: Bool { CGPreflightScreenCaptureAccess() }
    static func askToRecordScreen() { _ = CGRequestScreenCaptureAccess() }

    /// Seconds since the last key, click or mouse movement, by anyone
    static var idleSeconds: Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }
    static func sinceLast(_ t: CGEventType) -> Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: t)
    }

    /// Seconds of idle after which macOS starts its own screensaver; 0 = never
    static var macSaverIdle: Double {
        let app = "com.apple.screensaver" as CFString
        CFPreferencesSynchronize(app, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        if let n = CFPreferencesCopyValue("idleTime" as CFString, app, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost) as? NSNumber {
            return n.doubleValue
        }
        return 1200         // never changed: macOS's default, 20 minutes
    }

    /// What macOS itself does in a corner ("bl", "br", "tl", "tr"): 0 or 1 = nothing
    static func macCornerAction(_ corner: String) -> Int {
        let app = "com.apple.dock" as CFString
        CFPreferencesAppSynchronize(app)
        return (CFPreferencesCopyAppValue("wvous-\(corner)-corner" as CFString, app) as? NSNumber)?.intValue ?? 0
    }

    /// Minutes of idle after which macOS turns the display off; 0 = never, nil = not known
    static var displaySleepMinutes: Int? {
        guard let d = SCDynamicStoreCopyValue(nil, "State:/IOKit/PowerManagement/CurrentSettings" as CFString) as? [String: Any] else { return nil }
        return (d["Display Sleep Timer"] as? NSNumber)?.intValue
    }

    /// Is something keeping the display awake (a film, a call)? Then macOS does not start its
    /// screensaver when the idle time is up, and neither does MoireDesk.
    static var displayHeldAwake: Bool {
        var out: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsStatus(&out) == kIOReturnSuccess,
              let d = out?.takeRetainedValue() as? [String: Any] else { return false }
        return ["PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion"].contains { ((d[$0] as? NSNumber)?.intValue ?? 0) > 0 }
    }

    /// Tells macOS the display is in use, which keeps its screensaver (and display sleep) away.
    /// 0 = it did not work.
    static func holdDisplay() -> IOPMAssertionID {
        var id: IOPMAssertionID = 0
        let r = IOPMAssertionCreateWithName("PreventUserIdleDisplaySleep" as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                            "MoireDesk's screensaver is showing" as CFString, &id)
        return r == kIOReturnSuccess ? id : 0
    }

    /// macOS's "require password after screen saver begins or display is turned off": seconds
    /// (0 = immediately), nil = never. It asks sysadminctl, which takes a moment: not on the
    /// main thread. Anything not understood counts as immediately.
    static func readLockDelay() -> (seconds: Double?, note: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/sysadminctl")
        p.arguments = ["-screenLock", "status"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (0, "not known (sysadminctl did not run): taken as immediately") }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if p.isRunning { p.terminate() } }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).lowercased()
        if text.contains("screenlock is off") { return (nil, "never") }
        if text.contains("immediate") { return (0, "immediately") }
        if let r = text.range(of: "delay is "), let n = Double(text[r.upperBound...].prefix(while: { $0.isNumber || $0 == "." })) {
            return (n, "after \(Int(n)) s")
        }
        return (0, "not understood: taken as immediately")
    }

    /// Is the lock screen up? (The session's own record; the "screenIsLocked" notification is
    /// the other source.)
    static var screenIsLocked: Bool {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (d["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
    }

    /// Asks macOS to lock the screen now. nil = this macOS has no such call. Any thread.
    static func lockScreen() -> Int32? { lockNow.map { $0() } }

    /// Lets this app hide the pointer although it is not the frontmost app
    static func allowPointerControl() -> Bool {
        guard let connection, let setProperty else { return false }
        let c = connection()
        return setProperty(c, c, "SetsCursorInBackground" as CFString, kCFBooleanTrue) == 0
    }
    static var pointerIsVisible: Bool? { cursorVisible.map { $0() != 0 } }

    /// Takes windows of this app off the screen through the window server. Any thread: for the
    /// watchdog, when the main thread is stuck.
    static func orderOut(_ windows: [CGWindowID]) {
        guard let connection, let order else { return }
        let c = connection()
        for w in windows { _ = order(c, w, 0, 0) }
    }
}

// MARK: - The window over one screen

private final class SaverPanel: NSPanel {
    override var canBecomeKey: Bool { true }       // keys end the melt and go no further
    override var canBecomeMain: Bool { false }
}

private final class SaverView: NSView {
    let metalLayer = CAMetalLayer()
    var onInput: ((String) -> Void)?
    var onMove: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func makeBackingLayer() -> CALayer { metalLayer }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func keyDown(with event: NSEvent) { onInput?("a key") }
    override func keyUp(with event: NSEvent) {}
    override func flagsChanged(with event: NSEvent) { onInput?("a key") }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { onInput?("a key"); return true }
    override func mouseDown(with event: NSEvent) { onInput?("a click") }
    override func rightMouseDown(with event: NSEvent) { onInput?("a click") }
    override func otherMouseDown(with event: NSEvent) { onInput?("a click") }
    override func scrollWheel(with event: NSEvent) { onInput?("scrolling") }
    override func mouseMoved(with event: NSEvent) { onMove?() }
    override func mouseDragged(with event: NSEvent) { onMove?() }

    // In case the pointer could not be hidden outright (see Screensaver.hidePointer)
    private static let noPointer = NSCursor(image: NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in true },
                                            hotSpot: .zero)
    override func resetCursorRects() { addCursorRect(bounds, cursor: SaverView.noPointer) }
}

/// One screen, as the main thread saw it when the melt began
private struct Target {
    let displayID: CGDirectDisplayID
    let frame: CGRect           // global points, y up (AppKit)
    let bounds: CGRect          // global points, y down (CoreGraphics)
    let scale: CGFloat
    let outW, outH, simW, simH: Int

    init(_ s: NSScreen) {
        displayID = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        frame = s.frame
        bounds = CGDisplayBounds(displayID)
        scale = s.backingScaleFactor
        outW = Int((frame.width * scale).rounded())
        outH = Int((frame.height * scale).rounded())
        let div = max(1, Int(scale.rounded()))      // the melt itself runs at point resolution
        simW = max(16, outW / div)
        simH = max(16, outH / div)
    }
}

/// A screen's picture and its melt, ready to show
private struct Prepared {
    let target: Target
    let image: CGImage
    let space: CGColorSpace
    let renderer: MeltRenderer
    let exact: Bool             // the picture has the screen's own pixel size
}

private final class SaverScreen: NSObject {
    let p: Prepared
    let panel: SaverPanel
    let view: SaverView
    private let settings: MeltSettings
    private var link: CADisplayLink?
    private let inFlight = DispatchSemaphore(value: 1)
    private var first: CAMetalDrawable?
    private var shownAt: CFTimeInterval = 0
    private var holdStill: Double = 0
    private var lastFrameAt: CFTimeInterval = 0
    private var rate: Double = 0
    private var solid = false
    private(set) var drawn = 0, busy = 0, noDrawable = 0

    var windowID: CGWindowID { CGWindowID(max(0, panel.windowNumber)) }

    /// Makes the window: in front of everything, and see-through until presentFirst.
    init?(_ p: Prepared, settings: MeltSettings) {
        self.p = p
        self.settings = settings
        let t = p.target
        let w = SaverPanel(contentRect: t.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.isOpaque = false                          // see-through until the picture is in
        w.backgroundColor = .clear
        w.hasShadow = false
        w.animationBehavior = .none
        w.isExcludedFromWindowsMenu = true
        w.hidesOnDeactivate = false                 // this app is never the active one
        w.becomesKeyOnlyIfNeeded = false
        w.acceptsMouseMovedEvents = true
        w.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        let v = SaverView(frame: NSRect(origin: .zero, size: t.frame.size))
        w.contentView = v
        w.setFrame(t.frame, display: false)
        let layer = v.metalLayer
        layer.opacity = 0
        layer.device = p.renderer.device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.isOpaque = true
        layer.maximumDrawableCount = 3
        layer.drawableSize = CGSize(width: t.outW, height: t.outH)
        layer.colorspace = p.space                  // the picture's own: no colour is changed on the way to the screen
        panel = w
        view = v
        super.init()
        w.orderFrontRegardless()
        guard w.windowNumber > 0 else { w.orderOut(nil); return nil }
    }

    /// Draws the still picture into the first frame, not yet shown
    func drawFirst() -> Bool {
        let layer = view.metalLayer
        layer.presentsWithTransaction = true
        guard let d = layer.nextDrawable(), let cb = p.renderer.queue.makeCommandBuffer() else { return false }
        p.renderer.encodeShow(cb, into: d.texture)
        cb.commit()
        cb.waitUntilScheduled()
        first = d
        return true
    }

    /// Shows the first frame. Call inside one transaction for every screen, so that they all
    /// change over in the same step.
    func presentFirst() {
        view.metalLayer.opacity = 1
        first?.present()
        first = nil
    }

    func start(at now: CFTimeInterval, holdStill: Double) {
        view.metalLayer.presentsWithTransaction = false
        shownAt = now
        self.holdStill = holdStill
        lastFrameAt = now
        let l = view.displayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
        pace(settings.fps)
    }

    private func pace(_ fps: Double) {
        guard fps != rate, let link else { return }
        rate = fps
        link.preferredFrameRateRange = CAFrameRateRange(minimum: Float(fps), maximum: Float(fps), preferred: Float(fps))
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        let age = now - shownAt
        guard age >= holdStill else { return }
        let fps = age > settings.restAfter ? settings.restFPS : settings.fps
        pace(fps)
        guard now - lastFrameAt >= 1 / fps - 0.006 else { return }
        guard inFlight.wait(timeout: .now()) == .success else { busy += 1; return }
        guard let d = view.metalLayer.nextDrawable(), let cb = p.renderer.queue.makeCommandBuffer() else {
            noDrawable += 1
            inFlight.signal()
            return
        }
        lastFrameAt = now
        drawn += 1
        p.renderer.encodeStep(cb, dt: Float(1 / settings.fps))      // the same step per frame; resting just slows it
        p.renderer.encodeShow(cb, into: d.texture)
        cb.present(d)
        let sem = inFlight
        cb.addCompletedHandler { _ in sem.signal() }
        cb.commit()
        if !solid, age > 1.5 {
            // Nothing shows through any more: say so, and whatever is underneath can stop drawing
            solid = true
            panel.backgroundColor = .black
            panel.isOpaque = true
        }
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    func close() {
        stop()
        panel.orderOut(nil)
        panel.close()
    }
}

// MARK: - The watchdog

/// Looks for the user's input from a thread of its own, and takes the windows down itself if
/// the main thread does not.
private final class Watch {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "moiredesk.saver.watchdog", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var shownAt: CFTimeInterval = 0
    private var countFrom: CFTimeInterval = 0       // keys, clicks and scrolling after this moment are input
    private var moveGrace: Double = 0.4
    private var moveLimit: CGFloat = 6
    private var windows: [CGWindowID] = []
    private var assertion: IOPMAssertionID = 0
    private var lockDelay: Double?                  // nil: never lock
    private var base: CGPoint?
    private var askedAt: CFTimeInterval?            // input seen; the main thread was told
    private var endingAt: CFTimeInterval?           // the main thread began to end the melt
    private var forced = false
    var onInput: ((String, CFTimeInterval) -> Void)?    // what, and when it happened; called on the main thread

    private static let inputs: [(CGEventType, String)] = [
        (.keyDown, "a key"), (.flagsChanged, "a key"), (.leftMouseDown, "a click"), (.rightMouseDown, "a click"),
        (.otherMouseDown, "a click"), (.scrollWheel, "scrolling"),
    ]

    /// countFrom: the last look before the windows went up; keys, clicks and scrolling after it
    /// count. base: where the pointer was then, to measure its movement from; nil = from where
    /// it is once `moveGrace` is over.
    func arm(shownAt: CFTimeInterval, countFrom: CFTimeInterval, base: CGPoint?, windows: [CGWindowID],
             assertion: IOPMAssertionID, lockDelay: Double?, moveGrace: Double, moveLimit: CGFloat) {
        lock.lock()
        self.shownAt = shownAt
        self.countFrom = countFrom
        self.windows = windows
        self.assertion = assertion
        self.lockDelay = lockDelay
        self.moveGrace = moveGrace
        self.moveLimit = moveLimit
        self.base = base
        askedAt = nil
        endingAt = nil
        forced = false
        lock.unlock()
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(deadline: .now() + 0.05, repeating: .milliseconds(40), leeway: .milliseconds(5))
        t.setEventHandler { [weak self] in self?.tick() }
        timer?.cancel()
        timer = t
        t.resume()
    }

    /// The main thread has begun to end the melt (it may wait for the lock screen before the windows go)
    func ending(_ now: CFTimeInterval) {
        lock.lock()
        endingAt = now
        lock.unlock()
    }

    func disarm() {
        timer?.cancel()
        timer = nil
        lock.lock()
        windows = []
        endingAt = nil
        askedAt = nil
        lock.unlock()
    }

    private func tick() {
        lock.lock()
        let shownAt = self.shownAt, from = countFrom, asked = askedAt, ending = endingAt, base = self.base
        let grace = moveGrace, limit = moveLimit, up = !windows.isEmpty
        lock.unlock()
        guard up else { return }
        let now = CACurrentMediaTime()
        if let e = ending {
            if now - e > 7 { force("the windows were still up 7 s after the melt was told to end") }
            return
        }
        if let a = asked {
            if now - a > 1.5 { force("the main thread did not answer for 1.5 s") }
            return
        }
        let since = now - shownAt
        var what: String?
        var at = now                    // when it happened: the earliest of them
        for (type, name) in Watch.inputs {
            let ago = Sys.sinceLast(type)
            if ago < now - from, what == nil || now - ago < at {
                what = name
                at = now - ago
            }
        }
        if what == nil, since >= grace, let p = CGEvent(source: nil)?.location {
            if let b = base {
                let d = hypot(p.x - b.x, p.y - b.y)
                if d > limit { what = String(format: "the mouse moved %.0f pt", d) }
            } else {
                lock.lock(); self.base = p; lock.unlock()
            }
        }
        guard let what else { return }
        lock.lock(); askedAt = now; lock.unlock()
        let tell = onInput
        DispatchQueue.main.async { tell?(what, at) }
    }

    private func force(_ why: String) {
        lock.lock()
        if forced { lock.unlock(); return }
        forced = true
        let windows = self.windows, assertion = self.assertion
        let lockDue = lockDelay.map { CACurrentMediaTime() - shownAt >= $0 } ?? false
        lock.unlock()
        SaverLog.writeIfFree("WATCHDOG: \(why); taking the windows down from here" + (lockDue ? ", after locking the screen" : ""))
        if lockDue, !Sys.screenIsLocked {
            _ = Sys.lockScreen()
            for _ in 0..<30 where !Sys.screenIsLocked { usleep(50_000) }
        }
        Sys.orderOut(windows)
        CGDisplayShowCursor(CGMainDisplayID())
        if assertion != 0 { IOPMAssertionRelease(assertion) }
        // The app is not well: start a fresh copy and leave
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-n", Bundle.main.bundlePath]
        try? p.run()
        usleep(300_000)
        SaverLog.writeIfFree("WATCHDOG: started a fresh copy of the app; this one ends")
        _exit(1)
    }
}

// MARK: - The screensaver

final class Screensaver: NSObject {
    static let shared = Screensaver()

    enum Why: String { case idle = "idle time", corner = "the hot corner", menu = "the menu", preview = "the Colours window" }
    private enum Phase: String { case off, preparing, showing, ending }

    /// Set by the app: the wallpaper's frames stop (true) or go on (false)
    var freezeWallpaper: ((Bool) -> Void)?

    /// The melt begins this long before macOS's own screensaver is due. The picture takes about
    /// half a second; the rest is room to spare.
    private let lead = 2.5
    private let moveLimit: CGFloat = 6              // pt: a mouse movement beyond this ends the melt

    private let defaults = UserDefaults.standard
    private var phase = Phase.off
    private var token = 0                           // one per attempt, so that a late answer to an old one is dropped
    private var why = Why.idle
    private var beganAt: CFTimeInterval = 0
    private var idleAtBegin: Double = 0
    private var shownAt: CFTimeInterval = 0
    private var screens: [SaverScreen] = []
    private var assertion: IOPMAssertionID = 0
    private var activity: NSObjectProtocol?
    private var idleTimer: DispatchSourceTimer?
    private var beat: Timer?
    private let watch = Watch()
    private let work = DispatchQueue(label: "moiredesk.saver.work", qos: .userInteractive, attributes: .concurrent)
    private var queues: [UInt64: MTLCommandQueue] = [:]
    private var pointerHidden = false
    private var moveBase: CGPoint?
    private var macSaverRunning = false
    private var lockedFlag = false
    private var asleep = false
    private var sessionActive = true
    private var cornerArmed = false                 // armed once the pointer has been seen away from the corner
    private var cornerHit = CGPoint(x: -99999, y: -99999)
    private var cornerTakenLogged = false
    private var lockDelay: Double? = 0              // s after the start from which ending locks; nil = never
    private var lockNote = ""
    private var lockAskedAt: CFTimeInterval = 0
    private var lockResult: Int32?
    private var lockFallback = false
    private var lastBlocker = ""
    private var failures = 0                        // attempts in a row that did not get as far as showing
    private var hereAt = CACurrentMediaTime()       // someone was at the Mac without a key or the mouse saying so (see idleNow)
    private var readyAt: CFTimeInterval = 0         // the last look before the windows went up
    private var pointerAtReady = CGPoint.zero       // where the pointer was then (AppKit's coordinates)
    private var cgPointerAtReady: CGPoint?          // the same for the watchdog (top-left origin)
    private var lockedAt: CFTimeInterval = 0
    private var lockCheckedAt: CFTimeInterval = 0
    private var onTop = 0                           // times macOS's own screensaver started over the melt

    // MARK: settings

    var isOn: Bool {
        get { defaults.object(forKey: "saverOn") as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: "saverOn")
            log(newValue ? "switched on" : "switched off")
            if !newValue, phase == .preparing { abort("switched off") }
            if newValue, !Sys.mayRecordScreen { Sys.askToRecordScreen() }
            scheduleIdle()
        }
    }
    private var corner: String { defaults.string(forKey: "saverCorner") ?? "bl" }
    private var trace: Bool { defaults.object(forKey: "saverTrace") as? Bool ?? false }
    private var neverLock: Bool { defaults.string(forKey: "saverLock") == "never" }

    /// Picked colours for the colour screen behind the melting picture (each red, green and blue
    /// in extended sRGB, see MeltColours), or nil for the melt's own rainbow
    var colours: [[Double]]? {
        get {
            guard let a = defaults.array(forKey: "saverColours") as? [[Double]] else { return nil }
            let ok = a.filter { $0.count == 3 && $0.allSatisfy { $0.isFinite } }
            return ok.isEmpty ? nil : Array(ok.prefix(8))
        }
        set {
            let had = colours != nil
            if let c = newValue, !c.isEmpty {
                defaults.set(Array(c.prefix(8)), forKey: "saverColours")
                if !had { warmUp() }        // their GPU code, ahead of the next start
            } else {
                defaults.removeObject(forKey: "saverColours")
            }
        }
    }

    /// Seconds since anyone was at the Mac. macOS counts keys and the mouse; an unlock by Touch
    /// ID or a wake by the lid are neither, so those are counted here (`hereAt`).
    private var idleNow: Double { min(Sys.idleSeconds, CACurrentMediaTime() - hereAt) }

    /// The pointer may move this long after the melt goes up without ending it: after a start
    /// by hand the hand is still on the mouse. After an idle start no hand is on it.
    private var moveGrace: Double { why == .idle ? 0 : why == .corner ? 0.4 : 1.0 }

    /// Seconds after the melt went up from which ending it locks the screen; nil = never.
    /// A preview counts from when the screensaver would have come by itself.
    private var lockAfter: Double? {
        guard !neverLock, let d = lockDelay else { return nil }
        guard why == .preview else { return d }
        let idle = idleLimit.seconds
        return idle > 0 ? d + idle : nil
    }

    /// The idle times the menu offers, in seconds; 0 = never
    static let idleChoices: [(title: String, seconds: Double)] = [
        ("After 1 Minute", 60), ("After 5 Minutes", 300), ("After 10 Minutes", 600),
        ("After 30 Minutes", 1800), ("After 1 Hour", 3600), ("Never", 0),
    ]

    /// The idle time chosen in the menu, in seconds (0 = never); nil = nothing chosen yet
    private var ownIdle: Double? {
        guard defaults.object(forKey: "saverIdle") != nil else { return nil }
        let s = defaults.double(forKey: "saverIdle")
        return s.isFinite ? max(0, s) : 0
    }

    /// For the menu: the idle time the screensaver is set to start after (0 = never). Until one
    /// is chosen it is macOS's own setting.
    var idleChoice: Double {
        get { ownIdle ?? Sys.macSaverIdle }
        set {
            defaults.set(max(0, newValue), forKey: "saverIdle")
            log("idle start, as chosen in the menu: " + idleNote)
            lastBlocker = ""
            failures = 0
            scheduleIdle()
        }
    }

    /// Seconds of idle after which the melt is due (0 = no idle start), and whether macOS's own
    /// screensaver is due then too (so the melt must come first and keep it away)
    private var idleLimit: (seconds: Double, macToo: Bool) {
        let mac = Sys.macSaverIdle
        guard let own = ownIdle else { return (mac, mac > 0) }      // nothing chosen in the menu yet: macOS's own time
        if own <= 0 { return (0, false) }                               // Never
        if mac > 0, mac - lead <= own { return (mac, true) }            // macOS's own screensaver is due first: the melt comes just ahead of it
        return (own, false)
    }

    /// The idle start in words, for the log
    private var idleNote: String {
        let mac = Sys.macSaverIdle
        let macs = mac > 0 ? "after \(Screensaver.span(mac))" : "Never"
        let (s, macToo) = idleLimit
        guard let own = ownIdle else {
            return s > 0 ? String(format: "after %@ (macOS's own setting, nothing is chosen in the menu; the melt begins %.1f s ahead)", Screensaver.span(s), lead)
                         : "none (macOS's screensaver is set to Never, and nothing is chosen in the menu)"
        }
        if own <= 0 { return "none (Never in the menu; macOS's own screensaver: \(macs))" }
        if macToo {
            return String(format: "after %@ (the menu says %@, but macOS's own screensaver is due after %@: the melt begins %.1f s ahead of it)",
                          Screensaver.span(s), Screensaver.span(own), Screensaver.span(mac), lead)
        }
        return "after \(Screensaver.span(s)) (the menu; macOS's own screensaver: \(macs))"
    }

    var needsPermission: Bool { isOn && !Sys.mayRecordScreen }

    /// For the menu
    var statusLine: String {
        if !isOn { return "Screensaver is off" }
        if !Sys.mayRecordScreen { return "Screensaver needs Screen Recording permission" }
        var parts: [String] = []
        let (s, macToo) = idleLimit
        let mac = Sys.macSaverIdle
        if s > 0 {
            // macOS's own screensaver is due before the menu's time: the melt comes then
            let early = macToo && (ownIdle ?? s) > s
            parts.append("after \(Screensaver.span(s)) idle" + (early ? " (macOS's own setting is shorter)" : ""))
        }
        let c = corner
        if c != "none" {
            parts.append(Sys.macCornerAction(c) > 1 ? "\(Screensaver.cornerName(c)) corner in use by macOS"
                                                    : "in the \(Screensaver.cornerName(c)) corner")
        }
        return "Starts " + (parts.isEmpty ? "from this menu only" : parts.joined(separator: ", "))
            + (s == 0 && mac > 0 ? "; macOS's own screensaver after \(Screensaver.span(mac))" : "")
            + (onTop > 0 ? " (macOS's own started on top \(onTop)x)" : "")
    }

    private static func span(_ s: Double) -> String {
        if s >= 3600, s.truncatingRemainder(dividingBy: 3600) == 0 { return "\(Int(s / 3600)) h" }
        if s >= 60, s.truncatingRemainder(dividingBy: 60) == 0 { return "\(Int(s / 60)) min" }
        return "\(Int(s)) s"
    }

    private static func cornerName(_ c: String) -> String {
        ["bl": "lower-left", "br": "lower-right", "tl": "upper-left", "tr": "upper-right"][c] ?? c
    }

    private func log(_ s: String) { SaverLog.write(s) }

    // MARK: start-up

    /// Call once, when the app has launched
    func start() {
        func on(_ c: NotificationCenter, _ name: String, _ f: @escaping (Screensaver) -> Void) {
            c.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                if let self { f(self) }
            }
        }
        let dc = DistributedNotificationCenter.default()
        on(dc, "com.apple.screensaver.didstart") { $0.macSaver(true) }
        on(dc, "com.apple.screensaver.didstop") { $0.macSaver(false) }
        on(dc, "com.apple.screenIsLocked") { $0.locked(true) }
        on(dc, "com.apple.screenIsUnlocked") { $0.locked(false) }
        let wc = NSWorkspace.shared.notificationCenter
        on(wc, NSWorkspace.screensDidSleepNotification.rawValue) { $0.away("the screens went to sleep", asleep: true) }
        on(wc, NSWorkspace.screensDidWakeNotification.rawValue) { $0.asleep = false; $0.here() }
        on(wc, NSWorkspace.willSleepNotification.rawValue) { $0.away("the Mac is going to sleep", asleep: true) }
        on(wc, NSWorkspace.didWakeNotification.rawValue) { $0.asleep = false; $0.here() }
        on(wc, NSWorkspace.sessionDidResignActiveNotification.rawValue) { $0.sessionActive = false; $0.away("another user's session took over", asleep: false) }
        on(wc, NSWorkspace.sessionDidBecomeActiveNotification.rawValue) { $0.sessionActive = true; $0.here() }
        on(.default, NSApplication.didChangeScreenParametersNotification.rawValue) { $0.screensChanged() }

        watch.onInput = { [weak self] what, at in self?.input(what + ", seen by the watchdog", at: at) }

        let t = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        t.setEventHandler { [weak self] in self?.idleCheck() }
        idleTimer = t
        t.schedule(deadline: .now() + 1)
        t.resume()

        let c = corner
        let action = c == "none" ? 0 : Sys.macCornerAction(c)
        log("MoireDesk's screensaver: " + (isOn ? "on" : "OFF")
            + "; idle start " + idleNote
            + "; hot corner " + (c == "none" ? "none" : Screensaver.cornerName(c) + (action > 1 ? ", NOT used: macOS has action \(action) there" : ", free"))
            + "; screen recording " + (Sys.mayRecordScreen ? "allowed" : "NOT allowed: the screensaver stays off")
            + "; display sleep " + (Sys.displaySleepMinutes.map { $0 == 0 ? "never" : "after \($0) min" } ?? "not known"))
        refreshLockDelay()
        if isOn, !Sys.mayRecordScreen { Sys.askToRecordScreen() }      // macOS asks once, then lists the app in System Settings
        warmUp()
    }

    /// Compiles the melt's GPU code ahead of the first start (it takes a moment the first time)
    private func warmUp() {
        let devices = NSScreen.screens.compactMap { gpu(Target($0).displayID)?.0 }
        let picked = colours != nil
        work.async {
            for d in devices {
                let t0 = CACurrentMediaTime()
                do {
                    _ = try MeltPipelines.get(d)
                    let own = picked ? try MeltPipelines.get(d, picked: true).picked : true
                    let ms = (CACurrentMediaTime() - t0) * 1000
                    if !own {
                        SaverLog.write("THE GPU CODE FOR PICKED COLOURS DID NOT COMPILE on \(d.name), so the melt keeps its own colours: \(MeltPipelines.pickedProblem ?? "?")")
                    } else if ms >= 2 {         // made just now, not found ready
                        SaverLog.write(String(format: "GPU code ready on %@ (%.0f ms)%@", d.name, ms, picked ? ", with the picked colours" : ""))
                    }
                } catch {
                    SaverLog.write("THE MELT'S GPU CODE DID NOT COMPILE on \(d.name): \(error)")
                }
            }
        }
    }

    private func gpu(_ d: CGDirectDisplayID) -> (MTLDevice, MTLCommandQueue)? {
        // The GPU that drives this display, so that no other GPU is woken up
        guard let dev = CGDirectDisplayCopyCurrentMetalDevice(d)
                ?? MTLCopyAllDevices().first(where: { $0.isLowPower }) ?? MTLCopyAllDevices().first else { return nil }
        if let q = queues[dev.registryID] { return (dev, q) }
        guard let q = dev.makeCommandQueue() else { return nil }
        queues[dev.registryID] = q
        return (dev, q)
    }

    private func refreshLockDelay() {
        DispatchQueue.global(qos: .utility).async {
            let (s, note) = Sys.readLockDelay()
            DispatchQueue.main.async { [self] in
                if note != lockNote {
                    log("macOS asks for the password after the screensaver begins: \(note)"
                        + (s == nil || neverLock ? "; the melt ends without locking" : "; the melt locks the screen as it ends"))
                }
                lockDelay = s
                lockNote = note
            }
        }
    }

    func askForPermission() {
        Sys.askToRecordScreen()
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(u)
        }
    }

    // MARK: what macOS is doing

    private func macSaver(_ running: Bool) {
        macSaverRunning = running
        if running {
            if phase == .preparing { abort("macOS's own screensaver started") }
            if phase == .showing {
                onTop += 1
                log(String(format: "macOS's OWN SCREENSAVER STARTED ON TOP, %.1f s after the melt went up (idle %.1f s): the display assertion did not keep it away",
                           CACurrentMediaTime() - shownAt, Sys.idleSeconds))
                end("macOS's own screensaver started", lockIfDue: false)
            }
        } else {
            scheduleIdle(1)
        }
    }

    private func locked(_ on: Bool) {
        lockedFlag = on
        if on {
            lockedAt = CACurrentMediaTime()
            if phase == .preparing { abort("the screen was locked") }
            if phase == .showing { end("the screen was locked", lockIfDue: false) }
        } else {
            macSaverRunning = false
            here()
        }
    }

    /// Is the lock screen up? macOS's notification says so first, the session's own record a
    /// moment later. A missed "unlocked" is put right by that record, once someone is at the Mac.
    private var isLocked: Bool {
        if Sys.screenIsLocked { return true }
        if lockedFlag, CACurrentMediaTime() - lockedAt > 3, Sys.idleSeconds < 5 {
            lockedFlag = false
            log("the screen is not locked any more (macOS did not say so)")
            here()
        }
        return lockedFlag
    }

    /// Someone is at the Mac without a key or the mouse saying so (an unlock, a wake, the session
    /// coming back): the idle time counts from here
    private func here() {
        hereAt = CACurrentMediaTime()
        scheduleIdle()
    }

    private func away(_ what: String, asleep: Bool) {
        if asleep { self.asleep = true }
        if phase == .preparing { abort(what) }
        // Asleep: the lock is due as at any other end (macOS counts its own delay from the sleep,
        // not from when the melt began). Another user's session: macOS asks for the password on
        // the way back in any case.
        if phase == .showing { end(what, lockIfDue: asleep) }
    }

    private func screensChanged() {
        if phase == .preparing { abort("the screens changed") }
        if phase == .showing { end("the screens changed") }
        warmUp()
    }

    func appWillQuit() {
        if phase == .preparing { abort("the app is quitting") }
        guard phase == .showing || phase == .ending else { return }
        watch.disarm()              // or it would take the wait below for a stuck app, and start a new one
        // The lock screen first, as at any other end. A short wait for it: the app is on its way out.
        let asked = phase == .ending || lockDue(CACurrentMediaTime() - shownAt)
        if phase == .showing, asked { _ = Sys.lockScreen() }
        if asked, !neverLock {
            for _ in 0..<30 where !Sys.screenIsLocked { usleep(50_000) }
        }
        screens.forEach { $0.close() }
        screens = []
        showPointer()
        releaseDisplay()
    }

    // MARK: the starts

    /// Why the melt can't start now, or nil
    private func blocker(_ why: Why) -> String? {
        if !isOn { return "the screensaver is switched off" }
        if phase != .off { return "it is already \(phase.rawValue)" }
        if !Sys.mayRecordScreen { return "no Screen Recording permission (System Settings > Privacy & Security > Screen & System Audio Recording)" }
        if macSaverRunning { return "macOS's own screensaver is running" }
        if isLocked { return "the screen is locked" }
        if asleep || !sessionActive { return "the screens are asleep, or another user's session is active" }
        if why == .idle {
            if Sys.displayHeldAwake { return "something is keeping the display awake (a film, a call), so macOS would not start its screensaver either" }
            if let m = Sys.displaySleepMinutes, m > 0, Sys.idleSeconds >= Double(m) * 60 - 1 { return "the display is due to sleep" }
        }
        return nil
    }

    private func scheduleIdle(_ after: Double? = nil) {
        guard let t = idleTimer else { return }
        var wait = after ?? 60
        if after == nil {
            let (limit, macToo) = idleLimit
            if isOn, limit > 0 {
                wait = min(max(limit - (macToo ? lead : 0) - idleNow, 0.05), 3600) + 0.02
            }
        }
        t.schedule(deadline: .now() + wait, leeway: .milliseconds(wait > 5 ? 200 : 10))
    }

    private func idleCheck() {
        let (limit, macToo) = idleLimit
        guard isOn, limit > 0 else { scheduleIdle(); return }
        if phase != .off { scheduleIdle(5); return }
        let idle = idleNow
        if idle < 5, !isLocked { macSaverRunning = false }          // someone is here (in case macOS's "didstop" was missed)
        guard idle >= limit - (macToo ? lead : 0) - 0.05 else {
            lastBlocker = ""
            failures = 0
            scheduleIdle()
            return
        }
        if let b = blocker(.idle) {
            if b != lastBlocker {
                lastBlocker = b
                log(String(format: "idle %.1f s: not starting: %@", idle, b))
            }
            scheduleIdle(2)
            return
        }
        if failures >= 2 {
            // Two attempts in a row came to nothing: this idle spell is left to macOS's own
            // screensaver (which nothing of ours keeps away now)
            let b = "two attempts in a row came to nothing, so this idle spell is left to macOS's own screensaver"
            if b != lastBlocker {
                lastBlocker = b
                log(String(format: "idle %.1f s: not starting: %@", idle, b))
            }
            scheduleIdle(60)
            return
        }
        lastBlocker = ""
        begin(.idle)
        scheduleIdle(5)
    }

    /// From the app's mouse monitor and its half-second poll
    func pointerAt(_ p: CGPoint) {
        if lockedFlag, CACurrentMediaTime() - lockCheckedAt > 1 {      // a missed "unlocked" (see isLocked)
            lockCheckedAt = CACurrentMediaTime()
            _ = isLocked
        }
        guard phase == .off, isOn else { return }
        if inCorner(p) {
            guard cornerArmed, NSEvent.pressedMouseButtons == 0 else { return }
            cornerArmed = false
            cornerHit = p
            let c = corner, action = Sys.macCornerAction(c)
            if action > 1 {
                if !cornerTakenLogged {
                    cornerTakenLogged = true
                    log("the \(Screensaver.cornerName(c)) hot corner is NOT used: macOS has an action of its own there (\(action)). Set it to \"-\" in System Settings > Desktop & Dock > Hot Corners")
                }
                return
            }
            begin(.corner)
        } else if !cornerArmed, hypot(p.x - cornerHit.x, p.y - cornerHit.y) > 12 {
            cornerArmed = true
        }
    }

    /// Is the pointer in the hot corner of the screen it is on? A corner through which the
    /// pointer can go on to another screen does not count.
    private func inCorner(_ p: CGPoint) -> Bool {
        let c = corner
        guard c != "none" else { return false }
        let left = c.hasSuffix("l"), low = c.hasPrefix("b")
        let all = NSScreen.screens
        for s in all {
            let f = s.frame
            let x = left ? f.minX : f.maxX, y = low ? f.minY : f.maxY
            guard f.insetBy(dx: -1, dy: -1).contains(p), abs(p.x - x) <= 2.5, abs(p.y - y) <= 2.5 else { continue }
            let dx: CGFloat = left ? -4 : 4, dy: CGFloat = low ? -4 : 4
            let beyond = [CGPoint(x: x + dx, y: y - dy), CGPoint(x: x - dx, y: y + dy), CGPoint(x: x + dx, y: y + dy)]
            if beyond.contains(where: { q in all.contains { $0 !== s && $0.frame.contains(q) } }) { continue }
            return true
        }
        return false
    }

    func startFromMenu() {
        // The menu is still fading out: wait for it, or it would be in the picture
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [self] in begin(.menu) }
    }

    /// From the Colours window's "Preview" (see `lockAfter`: ending a preview does not lock)
    func preview() {
        // The button is still drawn pressed: wait for it
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [self] in begin(.preview) }
    }

    /// Why the melt can't be started by hand right now, or nil
    var whyNotNow: String? { blocker(.preview) }

    // MARK: the melt begins

    private final class Box {
        private let lock = NSLock()
        private var items: [Prepared] = []
        private var notes: [String] = []
        func add(_ p: Prepared?, _ note: String) {
            lock.lock()
            if let p { items.append(p) }
            notes.append(note)
            lock.unlock()
        }
        var all: ([Prepared], [String]) {
            lock.lock(); defer { lock.unlock() }
            return (items, notes)
        }
    }

    private func begin(_ why: Why) {
        if let b = blocker(why) {
            if why != .idle { log("\(why.rawValue): not starting: \(b)") }
            return
        }
        let targets = NSScreen.screens.map { Target($0) }.filter { CGDisplayIsAsleep($0.displayID) == 0 }
        var gpus: [CGDirectDisplayID: (MTLDevice, MTLCommandQueue)] = [:]
        for t in targets { gpus[t.displayID] = gpu(t.displayID) }
        guard !targets.isEmpty, gpus.count == targets.count else {
            log("\(why.rawValue): not starting: no screen is awake, or a screen has no GPU")
            failures += 1
            return
        }
        phase = .preparing
        token += 1
        let tk = token
        self.why = why
        beganAt = CACurrentMediaTime()
        idleAtBegin = Sys.idleSeconds
        freezeWallpaper?(true)                     // nothing of ours moves under the hand-over
        holdDisplay()
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                             reason: "The screensaver is showing")
        }
        refreshLockDelay()
        log(String(format: "begin (%@): idle %.1f s, %d screen%@; the wallpaper stands still%@", why.rawValue, idleAtBegin,
                   targets.count, targets.count == 1 ? "" : "s", assertion != 0 ? "; display held awake" : ""))
        let settings = MeltSettings()
        let picked = colours
        let box = Box()
        let group = DispatchGroup()
        // The wallpaper's last frame is on its way to the screen: three frames for it to get there
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [self] in
            guard phase == .preparing, token == tk else { return }
            for t in targets {
                guard let (device, queue) = gpus[t.displayID] else { continue }
                group.enter()
                work.async {
                    let (p, note) = Screensaver.prepare(t, device: device, queue: queue, settings: settings, colours: picked)
                    box.add(p, note)
                    group.leave()
                }
            }
            group.notify(queue: .main) { [self] in
                let (items, notes) = box.all
                ready(tk, items, notes)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [self] in
            if phase == .preparing, token == tk { abort("the pictures took more than 3 s") }
        }
    }

    /// A screen's picture and its melt. Any thread.
    private static func prepare(_ t: Target, device: MTLDevice, queue: MTLCommandQueue, settings: MeltSettings,
                                colours: [[Double]]?) -> (Prepared?, String) {
        let t0 = CACurrentMediaTime()
        guard let img = Sys.screenImage(t.bounds) else { return (nil, "display \(t.displayID): NO PICTURE of the screen") }
        let t1 = CACurrentMediaTime()
        let space = MeltRenderer.space(for: img)
        var settings = settings
        if let colours { settings.behind = MeltColours.values(colours, in: space) }     // as this display shows them
        do {
            let r = try MeltRenderer(device: device, queue: queue, image: img, space: space,
                                     origW: t.outW, origH: t.outH, simW: t.simW, simH: t.simH,
                                     settings: settings, seed: Float(Int.random(in: 0..<100_000)))
            let exact = img.width == t.outW && img.height == t.outH
            let behind = colours == nil ? "" : r.showsPicked ? "; \(colours?.count ?? 0) picked colour(s) behind"
                : "; THE PICKED COLOURS ARE NOT SHOWN, the melt keeps its own (\(MeltPipelines.pickedProblem ?? "?"))"
            let note = String(format: "display %u: picture %dx%d in %.0f ms%@, melt ready in %.0f ms on %@ (%@)%@",
                              t.displayID, img.width, img.height, (t1 - t0) * 1000,
                              exact ? "" : " (the screen is \(t.outW)x\(t.outH): NOT pixel for pixel)",
                              (CACurrentMediaTime() - t1) * 1000, device.name, (space.name as String?) ?? "a colour space without a name",
                              behind)
            return (Prepared(target: t, image: img, space: space, renderer: r, exact: exact), note)
        } catch {
            return (nil, "display \(t.displayID): THE MELT COULD NOT BE MADE: \(error)")
        }
    }

    private func ready(_ tk: Int, _ items: [Prepared], _ notes: [String]) {
        guard phase == .preparing, token == tk else { return }      // given up meanwhile
        notes.sorted().forEach(log)
        let now = CACurrentMediaTime()
        // The last look before the windows go up: what happens from here on is the watchdog's to see
        readyAt = now
        pointerAtReady = NSEvent.mouseLocation
        cgPointerAtReady = CGEvent(source: nil)?.location
        // Is it still wanted?
        switch why {
        case .idle:
            let idle = Sys.idleSeconds
            if idle < idleAtBegin + (now - beganAt) - 0.3 { abort(String(format: "activity again (idle %.1f s)", idle), failed: false); return }
        case .corner:
            if !inCorner(NSEvent.mouseLocation) || NSEvent.pressedMouseButtons != 0 { abort("the pointer left the corner", failed: false); return }
        case .menu, .preview:
            break
        }
        guard !items.isEmpty else { abort("no screen has a picture"); return }
        show(items)
    }

    private func show(_ items: [Prepared]) {
        let t0 = CACurrentMediaTime()
        let settings = MeltSettings()
        var made: [SaverScreen] = []
        for p in items.sorted(by: { $0.target.displayID < $1.target.displayID }) {
            guard let s = SaverScreen(p, settings: settings) else {
                log("display \(p.target.displayID): no window")
                continue
            }
            guard s.drawFirst() else {
                log("display \(p.target.displayID): the first frame could not be drawn")
                s.close()
                continue
            }
            s.view.onInput = { [weak self] what in self?.input(what + ", delivered to the melt", at: CACurrentMediaTime()) }
            s.view.onMove = { [weak self] in self?.pointerMoved() }
            made.append(s)
        }
        guard !made.isEmpty else { abort("no window could be made"); return }

        // Every screen changes over in one step
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        made.forEach { $0.presentFirst() }
        CATransaction.commit()
        CATransaction.flush()

        let now = CACurrentMediaTime()
        screens = made
        phase = .showing
        shownAt = now
        failures = 0
        // The pointer's movement is measured from where it rests once the hand has settled. After
        // an idle start no hand is on it: from where it was at the last look.
        moveBase = why == .idle ? pointerAtReady : nil
        let hold = trace ? 0.6 : 0
        made.forEach { $0.start(at: now, holdStill: hold) }

        // Keys go to the melt from here on, not to the app in front (which stays in front)
        let m = NSEvent.mouseLocation
        let keyed = made.first(where: { $0.p.target.frame.contains(m) }) ?? made[0]
        keyed.panel.makeKey()
        keyed.panel.makeFirstResponder(keyed.view)
        hidePointer()

        watch.arm(shownAt: now, countFrom: readyAt, base: why == .idle ? cgPointerAtReady : nil,
                  windows: made.map { $0.windowID }, assertion: assertion,
                  lockDelay: lockAfter, moveGrace: moveGrace, moveLimit: moveLimit)
        beat?.invalidate()
        beat = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.look() }

        log(String(format: "SHOWING on %d screen%@, %.2f s after the begin (windows and first frames: %.0f ms); idle %.1f s; keys come to the melt: %@",
                   made.count, made.count == 1 ? "" : "s", now - beganAt, (now - t0) * 1000, Sys.idleSeconds,
                   keyed.panel.isKeyWindow ? "yes" : "NO (a key press will also reach the app in front)"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
            guard phase == .showing else { return }
            log("pointer hidden: " + (Sys.pointerIsVisible.map { $0 ? "NO, it still shows" : "yes" } ?? "not known"))
        }
        if trace { check(made, shown: now, hold: hold) }
    }

    /// Does the screen, with the melt's windows up and the picture still, show what it showed
    /// before? Looks at five small patches of each screen while the still is held, and compares
    /// them with the same patches of the picture taken before the windows went up.
    private func check(_ made: [SaverScreen], shown: CFTimeInterval, hold: Double) {
        let items = made.map { ($0.p.target, $0.p.image, $0.p.exact) }
        work.asyncAfter(deadline: .now() + 0.1) {
            for (t, img, exact) in items {
                guard exact else {
                    SaverLog.write("check display \(t.displayID): skipped, the picture is not the screen's size")
                    continue
                }
                let n = 32, step = max(1, Int(t.scale.rounded()))
                let from = CACurrentMediaTime() - shown
                var parts: [String] = []
                var worstOfAll = 0
                for (name, fx, fy) in [("middle", 0.5, 0.5), ("upper left", 0.25, 0.25), ("upper right", 0.75, 0.25),
                                       ("lower left", 0.25, 0.75), ("lower right", 0.75, 0.75)] {
                    let px = (Int(Double(t.outW) * fx) - n / 2) / step * step, py = (Int(Double(t.outH) * fy) - n / 2) / step * step
                    let rect = CGRect(x: t.bounds.minX + CGFloat(px) / t.scale, y: t.bounds.minY + CGFloat(py) / t.scale,
                                      width: CGFloat(n) / t.scale, height: CGFloat(n) / t.scale)
                    guard let nowImg = Sys.screenImage(rect), nowImg.width == n, nowImg.height == n, let a = Screensaver.bytes(nowImg, n),
                          let before = img.cropping(to: CGRect(x: px, y: py, width: n, height: n)), let b = Screensaver.bytes(before, n) else {
                        parts.append("\(name) ?")
                        continue
                    }
                    var worst = 0, sum = 0
                    for i in 0..<(n * n * 4) where i % 4 != 3 {
                        let d = abs(Int(a[i]) - Int(b[i]))
                        worst = max(worst, d)
                        sum += d
                    }
                    worstOfAll = max(worstOfAll, worst)
                    parts.append(String(format: "%@ %d (mean %.2f)", name, worst, Double(sum) / Double(n * n * 3)))
                }
                let to = CACurrentMediaTime() - shown
                SaverLog.write(String(format: "check display %u: the screen with the melt's window up against the picture taken before, largest difference of 255 in five patches: %@. %@ (looked %.2f to %.2f s after it went up; the still is held %.1f s; picture brightness %.2f)",
                                      t.displayID, parts.joined(separator: ", "),
                                      to > hold ? "LATE: the melt had begun, so differences mean nothing" : worstOfAll <= 1 ? "SAME" : "DIFFERENT",
                                      from, to, hold, Screensaver.brightness(img)))
            }
        }
    }

    /// RGB bytes of an image drawn at n x n, in its own colour space
    private static func bytes(_ img: CGImage, _ n: Int) -> [UInt8]? {
        var px = [UInt8](repeating: 0, count: n * n * 4)
        let space = (img.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }) ?? CGColorSpaceCreateDeviceRGB()
        let ok: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = img.width == n && img.height == n ? .none : .low
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        return ok ? px : nil
    }

    /// Mean brightness of a picture, 0...1
    private static func brightness(_ img: CGImage) -> Double {
        let n = 32
        guard let px = bytes(img, n) else { return -1 }
        var sum = 0
        for i in 0..<(n * n) { sum += 299 * Int(px[i * 4]) + 587 * Int(px[i * 4 + 1]) + 114 * Int(px[i * 4 + 2]) }
        return Double(sum) / Double(n * n * 1000 * 255)
    }

    private func holdDisplay() {
        // Only where macOS's own screensaver would come: with it set to Never, nothing needs
        // keeping away, and the display may sleep on macOS's own clock
        guard assertion == 0, Sys.macSaverIdle > 0 else { return }
        assertion = Sys.holdDisplay()
        if assertion == 0 { log("the display assertion was refused: macOS's own screensaver may start on top") }
    }

    private func releaseDisplay() {
        if assertion != 0 { IOPMAssertionRelease(assertion) }
        assertion = 0
    }

    private func hidePointer() {
        guard !pointerHidden else { return }
        if !Sys.allowPointerControl() { log("no leave to hide the pointer from the background: it may stay visible") }
        CGDisplayHideCursor(CGMainDisplayID())
        pointerHidden = true
    }

    private func showPointer() {
        guard pointerHidden else { return }
        CGDisplayShowCursor(CGMainDisplayID())
        pointerHidden = false
    }

    // MARK: the melt ends

    /// A preparation that is given up: nothing was shown
    private func abort(_ reason: String, failed: Bool = true) {
        guard phase == .preparing else { return }
        phase = .off
        token += 1
        if failed { failures += 1 }
        releaseDisplay()
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        freezeWallpaper?(false)
        log(String(format: "given up %.2f s after the begin: %@", CACurrentMediaTime() - beganAt, reason))
        scheduleIdle(1)
    }

    /// at: when it happened
    private func input(_ what: String, at: CFTimeInterval) {
        guard phase == .showing else { return }
        // Until the picture has been up for a tenth of a second (nobody reacts faster), input is
        // from someone who had not seen the melt begin: they were still at the Mac. The melt
        // ends as if it had not begun, without the lock.
        let early = at < shownAt + 0.1
        end(early ? what + ", as the melt went up" : what, lockIfDue: !early)
    }

    private func pointerMoved() {
        guard phase == .showing else { return }
        let now = CACurrentMediaTime()
        guard now - shownAt >= moveGrace else { return }
        let p = NSEvent.mouseLocation
        guard let b = moveBase else { moveBase = p; return }
        let d = hypot(p.x - b.x, p.y - b.y)
        if d > moveLimit { input(String(format: "the mouse moved %.0f pt", d), at: now) }
    }

    /// Four times a second while the melt shows
    private func look() {
        guard phase == .showing else { return }
        pointerMoved()
        guard phase == .showing else { return }
        if isLocked { end("the screen is locked", lockIfDue: false); return }
        if assertion != 0, let m = Sys.displaySleepMinutes, m > 0, Sys.idleSeconds >= Double(m) * 60 {
            // The display's own sleep time has come. Let go of it: macOS takes over from here.
            end("the display is due to sleep")
        }
    }

    private func lockDue(_ ran: Double) -> Bool {
        guard let d = lockAfter else { return false }
        return ran >= d && !isLocked
    }

    private func end(_ reason: String, lockIfDue: Bool = true) {
        guard phase == .showing else { return }
        phase = .ending
        let now = CACurrentMediaTime()
        let ran = now - shownAt
        watch.ending(now)
        beat?.invalidate()
        beat = nil
        screens.forEach { $0.stop() }
        let lock = lockIfDue && lockDue(ran)
        log(String(format: "END after %.1f s: %@%@", ran, reason, lock ? "; locking the screen first" : ""))
        if lock { lockThenClose() } else { close() }
    }

    /// Asks macOS for the lock screen, and takes the windows away once it is up, so that the
    /// desktop never shows unlocked.
    private func lockThenClose() {
        lockAskedAt = CACurrentMediaTime()
        lockFallback = false
        lockResult = Sys.lockScreen()
        if lockResult == nil { log("this macOS has no SACLockScreenImmediate") }
        pollLock()
    }

    private func pollLock() {
        guard phase == .ending else { return }
        let waited = CACurrentMediaTime() - lockAskedAt
        if isLocked {
            log(String(format: "locked %.2f s after asking; the windows go under the lock screen", waited))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [self] in close() }
            return
        }
        if macSaverRunning {
            log("macOS's own screensaver is up; the windows go")
            close()
            return
        }
        if waited > 1.5, !lockFallback {
            lockFallback = true
            log("THE SCREEN DID NOT LOCK within 1.5 s (SACLockScreenImmediate gave \(lockResult.map { String($0) } ?? "nothing")); starting macOS's own screensaver, which locks")
            releaseDisplay()            // or macOS's screensaver would be kept away
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app"),
                                               configuration: NSWorkspace.OpenConfiguration())
        }
        if waited > 5 {
            log("NOT LOCKED after 5 s; the windows go")
            close()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [self] in pollLock() }
    }

    private func close() {
        guard phase == .ending else { return }
        let frames = screens.map { "display \($0.p.target.displayID): \($0.drawn) frames, \($0.busy) skipped (GPU busy), \($0.noDrawable) without a drawable" }
        screens.forEach { $0.close() }
        screens = []
        showPointer()
        releaseDisplay()
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        watch.disarm()
        phase = .off
        freezeWallpaper?(false)
        log("windows off; " + frames.joined(separator: "; "))
        scheduleIdle(1)
    }
}
