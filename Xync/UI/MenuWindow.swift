import SwiftUI

/// Control Center has no panel of its own: each control floats on the desktop. SwiftUI always draws a glass panel
/// around a menu bar extra and has no way to turn it off, so on macOS 26+ this hides that glass and puts Control
/// Center's soft blur (MenuHalo) behind the controls instead. If a later macOS builds the panel differently, nothing
/// is found and it simply shows. (Before 26 Control Center has a panel, so it stays.)
struct ClearMenuWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ v: NSView, context: Context) { (v as? Probe)?.clear() }

    /// Sits in the background of the whole menu, so the views above it are only the window's own.
    private final class Probe: NSView {
        private var halo: MenuHalo?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if halo?.menu !== window { halo?.close(); halo = nil }
            clear()
            DispatchQueue.main.async { [weak self] in self?.clear() }
        }
        override func layout() { super.layout(); clear() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func clear() {
            guard #available(macOS 26.0, *), let window else { return }
            if window.appearance?.name != .darkAqua { window.appearance = NSAppearance(named: .darkAqua) } // see menuAppearance
            // the panel's glass: a blur and an edge layer to hide, and a portal that shows the menu itself to keep
            var view = superview, found = false
            while let v = view {
                for glass in v.layer?.sublayers ?? [] {
                    let parts = (glass.sublayers ?? []).map { ($0, String(describing: type(of: $0))) }
                    guard parts.contains(where: { $0.1 == "CABackdropLayer" }), parts.contains(where: { $0.1.contains("Portal") }) else { continue }
                    for (part, name) in parts where !name.contains("Portal") { part.isHidden = true }
                    found = true
                }
                view = v.superview
            }
            guard found else { return }
            window.hasShadow = false // the controls have their own
            if halo == nil { halo = MenuHalo(menu: window) }
        }
    }
}

/// What Control Center does to the desktop around it: dims it slightly, fading out slowly, and blurs it a little close to
/// the controls. It reaches past the menu, so it's a window of its own right behind it, which clicks go through.
@MainActor
private final class MenuHalo {
    private(set) weak var menu: NSWindow?
    private let panel: NSPanel
    private let blur = ProgressiveBlurView()
    private let dim = CALayer()
    private var watching: [Any] = []

    private static let margin: CGFloat = 180

    // Both measured on the real one (macOS 27.3), as how much there is `d` points outside the menu.
    private static func dimming(_ d: CGFloat) -> CGFloat { 0.5 * (1 + erf((43 - d) / (58 * 2.squareRoot()))) }
    private static func blurring(_ d: CGFloat) -> CGFloat {
        let d = d + MenuGrid.margin // from the controls themselves
        let curve: [(d: CGFloat, amount: CGFloat)] = [(-12, 1), (0, 0.58), (10, 0.38), (20, 0.3), (48, 0)]
        guard let i = curve.firstIndex(where: { d < $0.d }) else { return 0 }
        guard i > 0 else { return 1 }
        let a = curve[i - 1], b = curve[i]
        return a.amount + (b.amount - a.amount) * (d - a.d) / (b.d - a.d)
    }

    init(menu: NSWindow) {
        self.menu = menu
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.ignoresMouseEvents = true; panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.appearance = NSAppearance(named: .darkAqua)
        let content = NSView()
        content.wantsLayer = true
        panel.contentView = content
        blur.autoresizingMask = [.width, .height]
        content.addSubview(blur)
        let shade = NSView()
        shade.wantsLayer = true
        shade.autoresizingMask = [.width, .height]
        dim.opacity = 0.08
        shade.layer?.addSublayer(dim)
        content.addSubview(shade)

        watching.append(menu.observe(\.isVisible) { [weak self] _, _ in MainActor.assumeIsolated { self?.update() } })
        for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
            watching.append(NotificationCenter.default.addObserver(forName: name, object: menu, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            })
        }
        update()
    }

    func close() {
        for w in watching { if let w = w as? NSKeyValueObservation { w.invalidate() } else { NotificationCenter.default.removeObserver(w) } }
        watching = []
        hide()
    }

    private func hide() {
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    private func update() {
        guard let menu, menu.isVisible, let screen = menu.screen else { return hide() }
        var frame = menu.frame.insetBy(dx: -Self.margin, dy: -Self.margin)
        frame.size.height = min(frame.maxY, screen.frame.maxY) - frame.minY
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
            let bounds = CGRect(origin: .zero, size: frame.size)
            let inside = menu.frame.offsetBy(dx: -frame.minX, dy: -frame.minY)
            panel.contentView?.subviews.forEach { $0.frame = bounds }
            // the menu bar is dimmed like the rest, or its edge would show as a line, but its icons stay sharp
            blur.frame.size.height = min(frame.maxY, screen.visibleFrame.maxY) - frame.minY
            blur.mask = Self.mask(size: blur.frame.size, around: inside, Self.blurring)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            dim.frame = bounds
            dim.contents = Self.mask(size: frame.size, around: inside, Self.dimming)
            CATransaction.commit()
        }
        if panel.parent == nil {
            menu.addChildWindow(panel, ordered: .below)
            panel.alphaValue = 0
            NSAnimationContext.runAnimationGroup { $0.duration = 0.18; panel.animator().alphaValue = 1 }
        }
    }

    /// Black whose opacity is how much of the effect there is. Small, as it's smooth: one pixel for every 4 points.
    private static func mask(size: CGSize, around menu: CGRect, _ amount: (CGFloat) -> CGFloat) -> CGImage? {
        let step: CGFloat = 4, w = max(1, Int(size.width / step)), h = max(1, Int(size.height / step))
        func falloff(_ n: Int, _ length: CGFloat, _ from: CGFloat, _ to: CGFloat) -> [CGFloat] {
            (0..<n).map { i in
                let x = (CGFloat(i) + 0.5) / CGFloat(n) * length
                return amount(max(from - x, x - to))
            }
        }
        let xs = falloff(w, size.width, menu.minX, menu.maxX), ys = falloff(h, size.height, menu.minY, menu.maxY)
        var pixels = [UInt8](repeating: 0, count: w * h * 4) // premultiplied black: only alpha counts
        for y in 0..<h { for x in 0..<w { pixels[(y * w + x) * 4 + 3] = UInt8((xs[x] * ys[h - 1 - y] * 255).rounded()) } } // rows from the top
        guard let data = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: data, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Blurs what's behind the window by as much as `mask` is opaque there. AppKit only has blurs of one strength, so this
/// gives the backdrop of an ordinary one the system's own variable blur. Where that doesn't exist, it shows nothing.
private final class ProgressiveBlurView: NSVisualEffectView {
    private static let radius = 1.6 // comes out as a Gaussian of 2.9 points, Control Center's
    var mask: CGImage? { didSet { needsDisplay = true; apply() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .underWindowBackground
        blendingMode = .behindWindow
        state = .active
    }
    required init?(coder: NSCoder) { nil }

    override func updateLayer() { super.updateLayer(); apply() }
    override func layout() { super.layout(); apply() }

    private func apply() {
        guard let material = layer?.sublayers?.first(where: { $0.sublayers?.contains(where: Self.isBackdrop) == true }),
              let backdrop = material.sublayers?.first(where: Self.isBackdrop), let mask, let filter = Self.variableBlur(mask)
        else { layer?.opacity = 0; return }
        layer?.opacity = 1
        for part in material.sublayers ?? [] where part !== backdrop { part.isHidden = true }
        // an ordinary blur samples the desktop coarsely, which would show where this one is weak
        if backdrop.responds(to: NSSelectorFromString("setScale:")) { backdrop.setValue(window?.backingScaleFactor ?? 2, forKey: "scale") }
        backdrop.filters = [filter]
    }

    private static func isBackdrop(_ l: CALayer) -> Bool { String(describing: type(of: l)) == "CABackdropLayer" }

    private static func variableBlur(_ mask: CGImage) -> NSObject? {
        let make = NSSelectorFromString("filterWithType:")
        guard let type = NSClassFromString("CAFilter") as? NSObject.Type, type.responds(to: make),
              let filter = type.perform(make, with: "variableBlur")?.takeUnretainedValue() as? NSObject else { return nil }
        filter.setValue(radius, forKey: "inputRadius")
        filter.setValue(mask, forKey: "inputMaskImage")
        filter.setValue(true, forKey: "inputNormalizeEdges")
        return filter
    }
}
