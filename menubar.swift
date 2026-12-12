// menubar.swift — headphone icon with a small label in the menu bar, plus a tiny menu.

import AppKit

// MARK: - Menu bar icon

enum HeadphoneState: Equatable { case absent, onMac, onPhone, paused }

final class StatusBar: NSObject, NSMenuDelegate {
    static let shared = StatusBar()
    private var item: NSStatusItem?
    private var state = HeadphoneState.absent
    private var name = "Headphones"
    private let stateLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let modeHeader = NSMenuItem(title: "Listening Mode", action: nil, keyEquivalent: "")
    private let ncItem = NSMenuItem(title: "Noise Cancelling", action: #selector(setNC), keyEquivalent: "")
    private let ambItem = NSMenuItem(title: "Ambient Sound", action: #selector(setAmb), keyEquivalent: "")
    private let offItem = NSMenuItem(title: "Off", action: #selector(setOff), keyEquivalent: "")
    private let modeSep = NSMenuItem.separator()
    private let sendItem = NSMenuItem(title: "Send to iPhone now", action: #selector(send), keyEquivalent: "")
    private let backItem = NSMenuItem(title: "Bring back to Mac", action: #selector(back), keyEquivalent: "")
    private let pauseItem = NSMenuItem(title: "Pause AutoHandoff", action: #selector(togglePause), keyEquivalent: "")
    private let hideItem = NSMenuItem(title: "Hide menu bar icon", action: #selector(hideIcon), keyEquivalent: "")
    /// Settings live in the "local.autohandoff" defaults domain.
    /// Show the icon again with:  ./install.command icon on
    static let prefs = UserDefaults.standard   // domain = bundle id "local.autohandoff"
    private var iconHidden = StatusBar.prefs.bool(forKey: "hideIcon")
    /// nil = not read yet / unreachable (Sony app holds the channel).
    private var mode: Listening?
    private var modeBusy = false

    var onSend: () -> Void = {}
    var onBack: () -> Void = {}
    var onPause: (Bool) -> Void = { _ in }
    /// Ask for the current mode (menu opening). Reply via `showMode`.
    var onRefreshMode: () -> Void = {}
    /// User picked a mode. Reply via `showMode` once applied.
    var onSetMode: (Listening) -> Void = { _ in }

    /// Call on main thread once at launch.
    func install() {
        let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        stateLine.isEnabled = false
        modeHeader.isEnabled = false
        for m in [ncItem, ambItem, offItem, sendItem, backItem, pauseItem, hideItem] { m.target = self }
        // SF Symbol icons, AirPods-style (checkmark column + icon + text).
        stateLine.image = StatusBar.menuSymbol("headphones")
        ncItem.image    = StatusBar.menuSymbol("waveform.badge.xmark")
        ambItem.image   = StatusBar.menuSymbol("ear.and.waveform")
        offItem.image   = StatusBar.menuSymbol("waveform.badge.minus")
        sendItem.image  = StatusBar.menuSymbol("iphone")
        backItem.image  = StatusBar.menuSymbol("laptopcomputer")
        hideItem.image  = StatusBar.menuSymbol("eye.slash")
        // macOS 27 (Golden Gate) hides menu-item images by default; opt back in.
        if #available(macOS 27.0, *) {
            for m in [stateLine, ncItem, ambItem, offItem, sendItem, backItem, pauseItem, hideItem] {
                m.preferredImageVisibility = .visible
            }
        }
        menu.items = [stateLine, .separator(),
                      modeHeader, ncItem, ambItem, offItem, modeSep,
                      sendItem, backItem, .separator(), pauseItem, hideItem]
        it.menu = menu
        item = it
        render()
    }

    // MARK: listening mode

    /// Show the current mode (or nil = unreachable) in the menu. Call on any thread.
    func showMode(_ m: Listening?) {
        DispatchQueue.main.async {
            self.modeBusy = false
            self.mode = m
            self.renderMode()
        }
    }

    private func renderMode() {
        let connected = state == .onMac || state == .onPhone
        for m in [modeHeader, ncItem, ambItem, offItem] { m.isHidden = !connected }
        modeSep.isHidden = !connected
        ncItem.state = mode == .nc ? .on : .off
        ambItem.state = mode == .ambient ? .on : .off
        offItem.state = mode == .off ? .on : .off
        let reachable = mode != nil || modeBusy
        for m in [ncItem, ambItem, offItem] { m.isEnabled = reachable && !modeBusy }
        modeHeader.title = modeBusy ? "Listening Mode — working…"
            : (mode == nil ? "Listening Mode — open, close Sony app on phone" : "Listening Mode")
    }

    // NSMenuDelegate: refresh the current mode each time the menu opens.
    func menuWillOpen(_ menu: NSMenu) {
        if state == .onMac || state == .onPhone { onRefreshMode() }
    }

    private func pick(_ m: Listening) {
        guard !modeBusy else { return }
        modeBusy = true; renderMode()
        onSetMode(m)
    }

    @objc private func setNC() { pick(.nc) }
    @objc private func setAmb() { pick(.ambient) }
    @objc private func setOff() { pick(.off) }

    /// Call from any thread.
    func update(_ s: HeadphoneState, name: String) {
        DispatchQueue.main.async {
            guard s != self.state || name != self.name else { return }
            self.state = s; self.name = name; self.render()
        }
    }

    private func render() {
        guard let it = item else { return }
        it.isVisible = state != .absent && !iconHidden
        it.button?.image = StatusBar.iconWithLabel(name)
        it.button?.appearsDisabled = (state == .onPhone || state == .paused)
        switch state {
        case .onMac:   stateLine.title = "\(name): on this Mac"
        case .onPhone: stateLine.title = "\(name): free for iPhone"
        case .paused:  stateLine.title = "AutoHandoff paused"
        case .absent:  stateLine.title = "\(name): not connected"
        }
        sendItem.isHidden = state != .onMac
        backItem.isHidden = state != .onPhone
        pauseItem.title = state == .paused ? "Resume AutoHandoff" : "Pause AutoHandoff"
        pauseItem.image = StatusBar.menuSymbol(state == .paused ? "play.circle" : "pause.circle")
        renderMode()
    }

    /// Hierarchical SF Symbol for a menu item — the muted, glassy AirPods-menu look:
    /// soft gray that blends with the menu (dimmer than the text), with hierarchical depth.
    /// Uses secondaryLabelColor, not the system accent, so it never comes out loud/red.
    static func menuSymbol(_ name: String) -> NSImage? {
        let base = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        let cfg = base.applying(NSImage.SymbolConfiguration(hierarchicalColor: .secondaryLabelColor))
        let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        img?.isTemplate = false   // keep the gray tint; a template would re-tint it to full text color
        return img
    }

    /// Headphones symbol with a small label (default "SONY", env AH_LABEL) underneath, as a template image.
    static func iconWithLabel(_ name: String) -> NSImage {
        let label = ProcessInfo.processInfo.environment["AH_LABEL"] ?? "SONY"
        let font = NSFont.systemFont(ofSize: 7.5, weight: .heavy)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black, .kern: 0.6]
        let textSize = (label as NSString).size(withAttributes: attrs)
        let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        let sym = NSImage(systemSymbolName: "headphones", accessibilityDescription: name)?
            .withSymbolConfiguration(cfg) ?? NSImage()
        let w = max(ceil(textSize.width) + 2, sym.size.width + 2), h: CGFloat = 22
        let img = NSImage(size: NSSize(width: w, height: h), flipped: false) { _ in
            sym.draw(in: NSRect(x: (w - sym.size.width) / 2, y: h - sym.size.height - 1,
                                width: sym.size.width, height: sym.size.height))
            (label as NSString).draw(at: NSPoint(x: (w - textSize.width) / 2, y: -1), withAttributes: attrs)
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = name
        return img
    }

    @MainActor static func renderIcon(to path: String) {
        let icon = iconWithLabel("Headphones")
        let scale: CGFloat = 4
        let size = NSSize(width: icon.size.width * scale, height: icon.size.height * scale)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(white: 0.92, alpha: 1).setFill(); NSRect(origin: .zero, size: size).fill()
        icon.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    @objc private func hideIcon() {
        iconHidden = true
        StatusBar.prefs.set(true, forKey: "hideIcon")
        render()
        NSLog("AutoHandoff: menu bar icon hidden. Show it again with: ./install.command icon on")
    }

    @objc private func send() { onSend() }
    @objc private func back() { onBack() }
    @objc private func togglePause() { onPause(state != .paused) }
}
