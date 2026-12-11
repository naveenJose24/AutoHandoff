// menubar.swift — headphone icon with a small label in the menu bar, plus a tiny menu.

import AppKit

// MARK: - Menu bar icon

enum HeadphoneState: Equatable { case absent, onMac, onPhone, paused }

final class StatusBar: NSObject {
    static let shared = StatusBar()
    private var item: NSStatusItem?
    private var state = HeadphoneState.absent
    private var name = "Headphones"
    private let stateLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let sendItem = NSMenuItem(title: "Send to iPhone now", action: #selector(send), keyEquivalent: "")
    private let backItem = NSMenuItem(title: "Bring back to Mac", action: #selector(back), keyEquivalent: "")
    private let pauseItem = NSMenuItem(title: "Pause AutoHandoff", action: #selector(togglePause), keyEquivalent: "")
    private let hideItem = NSMenuItem(title: "Hide menu bar icon", action: #selector(hideIcon), keyEquivalent: "")
    /// Settings live in the "local.autohandoff" defaults domain.
    /// Show the icon again with:  ./install.command icon on
    static let prefs = UserDefaults.standard   // domain = bundle id "local.autohandoff"
    private var iconHidden = StatusBar.prefs.bool(forKey: "hideIcon")

    var onSend: () -> Void = {}
    var onBack: () -> Void = {}
    var onPause: (Bool) -> Void = { _ in }

    /// Call on main thread once at launch.
    func install() {
        let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        stateLine.isEnabled = false
        for m in [sendItem, backItem, pauseItem, hideItem] { m.target = self }
        menu.items = [stateLine, .separator(), sendItem, backItem, .separator(), pauseItem, hideItem]
        it.menu = menu
        item = it
        render()
    }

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
