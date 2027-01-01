// Native macOS settings panel for the Boulder Opal wallpaper.
// Lets anyone switch between the four stone styles, tune every hover-light / fire / stone slider
// live on the desktop, generate a new stone seed, or copy/paste settings JSON with playground/boulder-opal.html.

import AppKit

final class BoulderOpalWindow: NSObject, NSWindowDelegate {
    /// Called on every live change (second argument is true when style/pool/vein/seed changed and needs a GPU re-bake).
    var onChange: ((BoulderOpalSettings, Bool) -> Void)?

    private(set) var window: NSWindow?
    private var settings = BoulderOpalSettings()
    private var styleButtons: [NSButton] = []
    private var sliderControls: [(key: WritableKeyPath<BoulderOpalSettings, Float>,
                                  slider: NSSlider,
                                  label: NSTextField,
                                  format: String,
                                  needsBake: Bool)] = []
    private let statusLabel = NSTextField(labelWithString: "")

    func set(_ s: BoulderOpalSettings) {
        settings = s
        syncUI()
    }

    func show() {
        if window == nil { build() }
        syncUI()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func build() {
        func heading(_ s: String) -> NSTextField {
            let t = NSTextField(labelWithString: s)
            t.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
            return t
        }
        func section(_ s: String) -> NSTextField {
            let t = NSTextField(labelWithString: s.uppercased())
            t.font = .systemFont(ofSize: 10, weight: .semibold)
            t.textColor = .secondaryLabelColor
            return t
        }
        func button(_ title: String, _ action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.bezelStyle = .rounded
            return b
        }

        // Style preset buttons (2x2 grid)
        styleButtons = BoulderOpalSettings.Style.allCases.map { st in
            let b = NSButton(title: st.title, target: self, action: #selector(pickStyle(_:)))
            b.bezelStyle = .rounded
            b.setButtonType(.pushOnPushOff)
            b.tag = st.rawValue
            return b
        }
        let styleRow1 = NSStackView(views: [styleButtons[0], styleButtons[1]])
        let styleRow2 = NSStackView(views: [styleButtons[2], styleButtons[3]])
        for r in [styleRow1, styleRow2] {
            r.orientation = .horizontal
            r.distribution = .fillEqually
            r.spacing = 8
        }

        sliderControls = []
        func sliderRow(_ title: String, _ key: WritableKeyPath<BoulderOpalSettings, Float>,
                       _ minV: Double, _ maxV: Double, _ fmt: String, _ needsBake: Bool) -> NSStackView {
            let name = NSTextField(labelWithString: title)
            name.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            name.widthAnchor.constraint(equalToConstant: 148).isActive = true

            let sl = NSSlider(value: Double(settings[keyPath: key]), minValue: minV, maxValue: maxV,
                              target: self, action: #selector(sliderMoved(_:)))
            sl.isContinuous = true
            sl.controlSize = .small
            sl.tag = sliderControls.count

            let val = NSTextField(labelWithString: String(format: fmt, settings[keyPath: key]))
            val.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            val.textColor = .secondaryLabelColor
            val.alignment = .right
            val.widthAnchor.constraint(equalToConstant: 44).isActive = true

            sliderControls.append((key, sl, val, fmt, needsBake))
            let row = NSStackView(views: [name, sl, val])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8
            return row
        }

        let hoverRows: [NSView] = [
            section("Cursor Hover Light (Opal Only)"),
            sliderRow("Hover radius",      \.hoverSize,   0.05, 0.70, "%.2f", false),
            sliderRow("Hover brightness",  \.hoverBright, 0.00, 1.00, "%.2f", false),
            sliderRow("Hover angle shift", \.hoverShift,  0.00, 1.00, "%.2f", false),
            sliderRow("Light tilt height", \.lightZ,      0.08, 0.95, "%.2f", false),
        ]
        let fireRows: [NSView] = [
            section("Opal Fire & Optics"),
            sliderRow("Opal fire strength",  \.fireGain, 0.40, 1.80, "%.2f", false),
            sliderRow("Opal glass gloss",    \.polish,   0.00, 2.00, "%.2f", false),
            sliderRow("Opal depth parallax", \.parallax, 0.00, 32.0, "%.0f", false),
            sliderRow("Opal resting glow",   \.ambient,  0.00, 0.80, "%.2f", false),
            sliderRow("Hue shift",           \.hueShift, -0.50, 0.50, "%.2f", false),
        ]
        let stoneRows: [NSView] = [
            section("Stone & Opal Mix"),
            sliderRow("Stone brightness (fixed)", \.stoneLight,  0.35, 1.35, "%.2f", false),
            sliderRow("Crystal pool size",        \.poolBias,   -0.12, 0.18, "%.2f", true),
            sliderRow("Crack opal veins",         \.veinBoost,   0.00, 1.80, "%.2f", true),
            sliderRow("Matrix pinfire sparks",    \.pinScale,    0.00, 2.00, "%.2f", false),
            sliderRow("Milky vs dark potch",      \.milkyScale,  0.00, 1.60, "%.2f", false),
        ]

        let actions = NSStackView(views: [
            button("New Stone", #selector(newStone)),
            button("Copy JSON", #selector(copyJSON)),
            button("Paste JSON", #selector(pasteJSON)),
            button("Reset", #selector(resetDefaults)),
        ])
        actions.orientation = .horizontal
        actions.distribution = .fillEqually
        actions.spacing = 6

        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = "Hover light affects only the opal; stone lighting stays fixed."

        let sep1 = NSBox(); sep1.boxType = .separator
        let sep2 = NSBox(); sep2.boxType = .separator
        let sep3 = NSBox(); sep3.boxType = .separator

        var views: [NSView] = [heading("Stone Style"), styleRow1, styleRow2, sep1]
        views.append(contentsOf: hoverRows)
        views.append(sep2)
        views.append(contentsOf: fireRows)
        views.append(sep3)
        views.append(contentsOf: stoneRows)
        views.append(actions)
        views.append(statusLabel)

        let width: CGFloat = 430, inset: CGFloat = 18
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        stack.edgeInsets = NSEdgeInsets(top: 16, left: inset, bottom: 16, right: inset)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setCustomSpacing(12, after: styleRow2)
        stack.setCustomSpacing(12, after: stoneRows.last!)

        let content = NSView()
        content.addSubview(stack)
        let innerW = width - 2 * inset
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: width),
            styleRow1.widthAnchor.constraint(equalToConstant: innerW),
            styleRow2.widthAnchor.constraint(equalToConstant: innerW),
            actions.widthAnchor.constraint(equalToConstant: innerW),
            sep1.widthAnchor.constraint(equalToConstant: innerW),
            sep2.widthAnchor.constraint(equalToConstant: innerW),
            sep3.widthAnchor.constraint(equalToConstant: innerW),
        ])
        for v in hoverRows + fireRows + stoneRows where v is NSStackView {
            v.widthAnchor.constraint(equalToConstant: innerW).isActive = true
        }

        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 540),
                         styleMask: [.titled, .closable], backing: .buffered, defer: true)
        w.title = "Boulder Opal Settings"
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.contentView = content
        w.setContentSize(content.fittingSize)
        w.center()
        window = w
    }

    private func syncUI() {
        for b in styleButtons { b.state = b.tag == settings.style.rawValue ? .on : .off }
        for item in sliderControls {
            let v = settings[keyPath: item.key]
            item.slider.doubleValue = Double(v)
            item.label.stringValue = String(format: item.format, v)
        }
    }

    private func flashStatus(_ msg: String) {
        statusLabel.stringValue = msg
    }

    @objc private func pickStyle(_ sender: NSButton) {
        guard let st = BoulderOpalSettings.Style(rawValue: sender.tag) else { return }
        settings.style = st
        syncUI()
        flashStatus("Switched to \(st.title).")
        onChange?(settings, true)
    }

    @objc private func sliderMoved(_ sender: NSSlider) {
        guard sender.tag >= 0 && sender.tag < sliderControls.count else { return }
        let item = sliderControls[sender.tag]
        let v = Float(sender.doubleValue)
        settings[keyPath: item.key] = v
        item.label.stringValue = String(format: item.format, v)
        onChange?(settings, item.needsBake)
    }

    @objc private func newStone() {
        settings.seedX = Float(Int.random(in: 0...5000))
        settings.seedY = Float(Int.random(in: 0...5000))
        flashStatus("Generated a new stone layout (seed \(Int(settings.seedX)), \(Int(settings.seedY))).")
        onChange?(settings, true)
    }

    @objc private func copyJSON() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(settings.exportJSON(), forType: .string)
        flashStatus("Copied settings JSON to clipboard.")
    }

    @objc private func pasteJSON() {
        guard let str = NSPasteboard.general.string(forType: .string),
              let parsed = BoulderOpalSettings.importJSON(str, base: settings) else {
            flashStatus("Clipboard doesn't contain valid Boulder Opal JSON.")
            return
        }
        let needsBake = parsed.bakeKey != settings.bakeKey
        settings = parsed
        syncUI()
        flashStatus("Applied settings from clipboard.")
        onChange?(settings, needsBake)
    }

    @objc private func resetDefaults() {
        let def = BoulderOpalSettings()
        let needsBake = def.bakeKey != settings.bakeKey
        settings = def
        syncUI()
        flashStatus("Restored default Ochre Fire Matrix settings.")
        onChange?(settings, needsBake)
    }
}
