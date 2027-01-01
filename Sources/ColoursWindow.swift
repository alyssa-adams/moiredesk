// The Colours window: the wallpaper's colours, and the colours behind the screensaver's melting
// picture. One row of swatches each. Click a swatch for the colour picker; + adds a colour next
// to the swatch whose picker is open (or at the end); − takes that swatch away (or the last one).
// The wallpaper follows every change at once. The window only shows and reports: what the
// colours do, and where they are kept, is the app's business (MoireApp.swift).

import AppKit

extension NSColor {
    /// 0xRRGGBB, in sRGB
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                  blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    /// The colour as 0xRRGGBB in sRGB (colours outside sRGB are brought to its edge)
    var hex: UInt32 {
        guard let c = usingColorSpace(.sRGB) else { return 0 }
        func byte(_ v: CGFloat) -> UInt32 { UInt32((min(1, max(0, v)) * 255).rounded()) }
        return byte(c.redComponent) << 16 | byte(c.greenComponent) << 8 | byte(c.blueComponent)
    }

    /// Red, green and blue in extended sRGB: sRGB's own values inside its range, and beyond
    /// 0...1 for the stronger colours a wide-gamut screen can show (see MeltColours)
    convenience init(wide v: [Double]) {
        let k = (0..<3).map { CGFloat($0 < v.count && v[$0].isFinite ? v[$0] : 0) } + [1]
        self.init(colorSpace: .extendedSRGB, components: k, count: 4)
    }

    var wide: [Double] {
        guard let c = usingColorSpace(.extendedSRGB) else { return [0, 0, 0] }
        return [Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent)]
    }
}

/// A row of colour swatches with + and −
final class SwatchRow: NSStackView {
    /// Called with the row's colours after every change made in the row
    var onChange: (([NSColor]) -> Void)?

    private let least: Int, most: Int
    private var wells: [NSColorWell] = []
    private let plus = NSButton(title: "+", target: nil, action: nil)
    private let minus = NSButton(title: "−", target: nil, action: nil)

    init(least: Int, most: Int) {
        self.least = least
        self.most = most
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 6
        plus.action = #selector(addColour)
        plus.toolTip = "Add a colour"
        minus.action = #selector(removeColour)
        minus.toolTip = "Remove the selected colour, or the last one"
        for b in [plus, minus] {
            b.bezelStyle = .rounded
            b.target = self
            b.widthAnchor.constraint(equalToConstant: 36).isActive = true
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var colours: [NSColor] { wells.map { $0.color } }

    /// Shows these colours. Does not call onChange.
    func set(_ colours: [NSColor]) {
        wells.forEach { $0.deactivate() }
        for v in arrangedSubviews {
            removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        wells = colours.prefix(most).map { c in
            let w = NSColorWell(frame: NSRect(x: 0, y: 0, width: 44, height: 26))
            w.color = c
            w.supportsAlpha = false
            w.target = self
            w.action = #selector(picked(_:))
            w.widthAnchor.constraint(equalToConstant: 44).isActive = true
            w.heightAnchor.constraint(equalToConstant: 26).isActive = true
            return w
        }
        wells.forEach { addArrangedSubview($0) }
        addArrangedSubview(plus)
        addArrangedSubview(minus)
        if let last = wells.last { setCustomSpacing(14, after: last) }
        plus.isEnabled = wells.count < most
        minus.isEnabled = wells.count > least
    }

    /// The swatch whose picker is open
    private var selected: Int? { wells.firstIndex(where: { $0.isActive }) }

    @objc private func picked(_ w: NSColorWell) {
        onChange?(colours)
    }

    @objc private func addColour() {
        guard wells.count < most, !wells.isEmpty else { return }
        // A copy of its neighbour, so nothing changes on the desktop until a colour is picked for it
        let at = selected ?? wells.count - 1
        var c = colours
        c.insert(c[at], at: at + 1)
        set(c)
        wells[at + 1].activate(true)        // opens the picker on the new swatch
        onChange?(colours)
    }

    @objc private func removeColour() {
        guard wells.count > least else { return }
        let open = selected
        let at = open ?? wells.count - 1
        var c = colours
        c.remove(at: at)
        set(c)
        if open != nil { wells[min(at, wells.count - 1)].activate(true) }      // the picker stays open, on the next swatch
        onChange?(colours)
    }
}

final class ColoursWindow: NSObject, NSWindowDelegate {
    /// The wallpaper's colours or edges were changed here (colours as picked; edges 0 sharp ... 1 soft)
    var onWallpaper: (([UInt32], Double) -> Void)?
    /// One of the two ready-made schemes was asked for
    var onPreset: ((MoireSettings.Colours) -> Void)?
    /// The screensaver's colours were changed here (each red, green, blue in extended sRGB);
    /// nil = back to its own
    var onSaver: (([[Double]]?) -> Void)?
    /// "Preview" was pressed
    var onPreview: (() -> Void)?
    /// The window came to the front (what it shows may want a fresh look)
    var onFront: (() -> Void)?

    private(set) var window: NSWindow?
    private let wallRow = SwatchRow(least: 2, most: 8)
    private let saverRow = SwatchRow(least: 1, most: 8)
    private let edges = NSSlider(value: 0.3, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let preview = NSButton(title: "Preview", target: nil, action: nil)

    /// What the wallpaper shows now
    func setWallpaper(_ colours: [UInt32], edges e: Double) {
        wallRow.set(colours.map { NSColor(hex: $0) })
        edges.doubleValue = e
    }

    /// The screensaver's colours now
    func setSaver(_ colours: [NSColor]) {
        saverRow.set(colours)
    }

    /// Can the screensaver be shown right now? If not, `why` says what is missing.
    func setPreview(_ on: Bool, why: String) {
        preview.isEnabled = on
        preview.toolTip = on ? "Shows the screensaver now. Any key or mouse movement ends it." : why
    }

    func show() {
        if window == nil { build() }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func build() {
        func heading(_ s: String) -> NSTextField {
            let t = NSTextField(labelWithString: s)
            t.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
            return t
        }
        func small(_ s: String) -> NSTextField {
            let t = NSTextField(labelWithString: s)
            t.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            t.textColor = .secondaryLabelColor
            return t
        }
        func button(_ title: String, _ action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.bezelStyle = .rounded
            return b
        }
        func across(_ views: [NSView]) -> NSStackView {
            let s = NSStackView(views: views)
            s.orientation = .horizontal
            s.alignment = .centerY
            s.spacing = 8
            return s
        }

        edges.target = self
        edges.action = #selector(edgesMoved)
        edges.isContinuous = true
        edges.toolTip = "How the wallpaper's colours meet: a sharp line, or a soft blend"
        edges.widthAnchor.constraint(equalToConstant: 240).isActive = true
        preview.bezelStyle = .rounded
        preview.target = self
        preview.action = #selector(previewNow)
        wallRow.onChange = { [weak self] c in
            guard let self else { return }
            self.onWallpaper?(c.map { $0.hex }, self.edges.doubleValue)
        }
        saverRow.onChange = { [weak self] c in self?.onSaver?(c.map { $0.wide }) }

        let width: CGFloat = 520, inset: CGFloat = 20
        let line = NSBox()
        line.boxType = .separator
        let about = NSTextField(wrappingLabelWithString:
            "The colours behind the melting picture. They follow one another slowly.")
        about.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        about.textColor = .secondaryLabelColor
        about.preferredMaxLayoutWidth = width - 2 * inset

        let wallButtons = across([button("Default Colours", #selector(wallDefault)),
                                  button("Black & White", #selector(wallBlackWhite)),
                                  button("Boulder Opal", #selector(wallBoulderOpal))])
        let stack = NSStackView(views: [
            heading("Wallpaper"),
            wallRow,
            across([NSTextField(labelWithString: "Edges"), small("sharp"), edges, small("soft")]),
            wallButtons,
            line,
            heading("Screensaver"),
            about,
            saverRow,
            across([button("Default Colours", #selector(saverDefault)), preview]),
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 18, left: inset, bottom: 18, right: inset)
        stack.setCustomSpacing(16, after: wallButtons)
        stack.setCustomSpacing(16, after: line)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: width),
            line.widthAnchor.constraint(equalToConstant: width - 2 * inset),
        ])

        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 320), styleMask: [.titled, .closable],
                         backing: .buffered, defer: true)
        w.title = "Colours"
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.contentView = content
        w.setContentSize(content.fittingSize)
        w.center()
        window = w
    }

    @objc private func edgesMoved() {
        onWallpaper?(wallRow.colours.map { $0.hex }, edges.doubleValue)
    }

    @objc private func wallDefault() { onPreset?(.colour) }
    @objc private func wallBlackWhite() { onPreset?(.blackAndWhite) }
    @objc private func wallBoulderOpal() { onPreset?(.boulderOpal) }
    @objc private func saverDefault() { onSaver?(nil) }
    @objc private func previewNow() { onPreview?() }

    func windowDidBecomeKey(_ n: Notification) {
        onFront?()
    }

    func windowWillClose(_ n: Notification) {
        // The colour picker belongs to the swatches here: it goes with the window
        if NSColorPanel.sharedColorPanelExists { NSColorPanel.shared.orderOut(nil) }
    }
}
