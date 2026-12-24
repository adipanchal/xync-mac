import AppKit
import AVFoundation
import QuartzCore
import XyncCore
import SwiftUI

/// Keep at most one decoded frame waiting for AppKit, including during a resize or menu interaction.
private final class PendingVideoFrame: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: CVPixelBuffer?

    func offer(_ frame: CVPixelBuffer) -> Bool {
        lock.withLock {
            let needsDisplay = latest == nil
            latest = frame
            return needsDisplay
        }
    }

    @discardableResult
    func take() -> CVPixelBuffer? {
        lock.withLock {
            defer { latest = nil }
            return latest
        }
    }
}

/// The phone's screen floating on the desktop, like iPhone Mirroring: no title bar, rounded corners,
/// resizable (aspect kept), mouse and keyboard → phone (MirrorInput.swift). With the pointer on the phone's status bar, a glass frame
/// with the window buttons grows out around it.
@MainActor
final class MirrorWindowController: NSObject, NSWindowDelegate {
    private let feature: MirrorFeature
    private var window: NSWindow?
    private var frame: MirrorChrome?
    private let video = MirrorVideoView()
    private let pending = PendingVideoFrame()
    private var status: MirrorInfo.Status = .idle
    private let overlay = ClickThroughHostingView(rootView: MirrorOverlay())
    private var info = MirrorInfo()
    private var name = ""
    private var backdrop: MirrorBackdrop?
    /// The first picture of this session is on screen.
    private var live = false
    private var lastSize = CGSize.zero

    init(feature: MirrorFeature) {
        self.feature = feature
        super.init()
        video.feature = feature
        feature.onPhoneDrag = { [weak self] on in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.video.dragOut.phoneHasItem = on } }
        }
        feature.onFrame = { [weak self, pending] buffer in
            guard pending.offer(buffer) else { return }
            DispatchQueue.main.async {
                guard let frame = pending.take(), let self, self.status == .streaming else { return }
                self.video.show(frame)
                if !self.live { self.live = true; self.refreshOverlay() }
            }
        }
    }

    /// `screen`, `wallpaper`: the phone's, if known (§6.13), for the right shape and backdrop while connecting.
    func open(phoneName: String, screen: CGSize?, wallpaper: NSImage?) {
        if window == nil {
            let w = MirrorWindow(contentRect: NSRect(x: 0, y: 0, width: 314, height: 680),
                                 styleMask: [.borderless, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = true
            w.collectionBehavior = [.fullScreenNone, .managed]
            w.minSize = NSSize(width: 200, height: 200)
            overlay.sizingOptions = [] // the window decides the size
            overlay.frame = video.bounds
            overlay.autoresizingMask = [.width, .height]
            video.addSubview(overlay) // inside the video view, which clips it to the phone's corners
            w.contentView = video
            w.center()
            if let top = (w.screen ?? .main)?.visibleFrame.maxY {
                w.setFrameOrigin(NSPoint(x: w.frame.minX, y: min(w.frame.minY, top - MirrorChrome.strip - 8 - w.frame.height)))
            }
            window = w
            let f = MirrorChrome(feature: feature, phone: w)
            video.onPointerNearTop = { [weak f] near in f?.pointer(nearTop: near) }
            frame = f
        }
        window?.title = phoneName
        name = phoneName
        if backdrop?.image !== wallpaper || backdrop == nil { backdrop = MirrorBackdrop(image: wallpaper) }
        if status != .streaming, let screen, screen.width > 0, screen.height > 0 { fit(screen, maxHeight: nil, animate: false) }
        refreshOverlay()
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(video)
        feature.start()
    }

    private func refreshOverlay() {
        overlay.rootView = MirrorOverlay(info: info, phone: name, backdrop: backdrop, live: live)
    }

    /// `screen`: the phone's real size in pixels, if known (§6.13).
    func update(_ info: MirrorInfo, phoneName: String, screen: CGSize?) {
        guard let window else { return }
        if status != info.status {
            status = info.status
            if status != .streaming {
                pending.take()
                video.clear()
                lastSize = .zero
                live = false
            }
            if status == .idle, window.isVisible || window.isMiniaturized {
                window.close()
                return
            }
        }
        self.info = info
        name = phoneName
        refreshOverlay()
        // nothing to watch: keep the close button in sight
        if case .ended = info.status { frame?.pinned = window.isVisible } else { frame?.pinned = false }
        let size = Self.shape(info, screen: screen)
        if info.width > 0, size != lastSize {
            lastSize = size
            fit(size, maxHeight: CGFloat(info.height), animate: true)
        }
    }

    /// Gives the window the phone's shape at up to 80% of the screen; the top centre stays put.
    private func fit(_ size: CGSize, maxHeight: CGFloat?, animate: Bool) {
        guard let window else { return }
        window.contentAspectRatio = size
        let f = window.frame
        let visible = (window.screen ?? .main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1400, height: 900)
        let h = min(visible.height * 0.8, maxHeight ?? .greatestFiniteMagnitude, visible.width * 0.8 * size.height / size.width)
        let w = h * size.width / size.height
        let top = max(min(f.maxY, visible.maxY - MirrorChrome.strip - 8), visible.minY + h) // room for the frame above
        window.setFrame(NSRect(x: f.midX - w / 2, y: top - h, width: w, height: h), display: true, animate: animate)
    }

    /// The encoded size is rounded to multiples of 16 (§6.9), which leaves thin black bars in the video. Giving
    /// the window the real screen's shape lets the aspect-filled video push them out of sight.
    private static func shape(_ info: MirrorInfo, screen: CGSize?) -> CGSize {
        let encoded = CGSize(width: info.width, height: info.height)
        guard let screen, screen.width > 0, screen.height > 0, info.width > 0, info.height > 0 else { return encoded }
        let landscape = info.width > info.height
        let real = landscape == (screen.width > screen.height) ? screen : CGSize(width: screen.height, height: screen.width)
        let ratio = (real.width / real.height) / (encoded.width / encoded.height)
        return abs(ratio - 1) < 0.03 ? real : encoded
    }

    func windowDidResize(_ notification: Notification) {
        window?.invalidateShadow() // it follows the rounded corners
        frame?.place()
    }

    func windowDidMove(_ notification: Notification) { frame?.place() }
    func windowWillMiniaturize(_ notification: Notification) { frame?.hide() }

    func windowWillClose(_ notification: Notification) {
        frame?.pinned = false
        frame?.hide()
        feature.stop()
        status = .idle
        pending.take()
        video.clear()
        lastSize = .zero
        live = false
    }
}

/// Lets every click through to the video below.
private final class ClickThroughHostingView<V: View>: NSHostingView<V> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Borderless windows refuse keys and ⌘W by default.
private final class MirrorWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func performClose(_ sender: Any?) { close() }
    override func performMiniaturize(_ sender: Any?) { miniaturize(sender) }
}

/// The glass frame around the phone, like iPhone Mirroring's: window buttons and Back / Home / Recents in a strip
/// on top, a thin edge on the other sides. A child window behind the phone, so the phone never moves or resizes;
/// it springs out from behind the phone and back.
@MainActor
final class MirrorChrome: NSObject {
    /// Height of the strip above the phone, and the width of the other edges.
    static let strip: CGFloat = 38
    static let edge: CGFloat = 7

    /// 0 = tucked away behind the phone, 1 = fully out.
    final class Growth: ObservableObject { @Published var value: CGFloat = 0 }

    private let panel: NSPanel
    /// The frame's shadow, in a panel of its own that clicks pass through: macOS's adds a black line around the glass.
    private let shade: NSPanel
    private weak var phone: NSWindow?
    private let growth = Growth()
    private var velocity: CGFloat = 0
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private var hideWork: DispatchWorkItem?
    private var shown = false
    /// Stay visible, e.g. when mirroring has ended and there's only the close button left to use.
    var pinned = false {
        didSet { if pinned != oldValue { if pinned { show() } else { scheduleHide() } } }
    }

    init(feature: MirrorFeature, phone: NSWindow) {
        self.phone = phone
        panel = ChromePanel(contentRect: NSRect(x: 0, y: 0, width: 328, height: 725),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        shade = ShadePanel(contentRect: panel.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        for p in [panel, shade] {
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.becomesKeyOnlyIfNeeded = true
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.isExcludedFromWindowsMenu = true
            p.animationBehavior = .none
        }
        shade.ignoresMouseEvents = true
        shade.contentView = NSHostingView(rootView: MirrorShadeView(growth: growth))
        panel.contentView = FirstMouseHostingView(rootView: MirrorChromeView(
            growth: growth, feature: feature, window: phone, onHover: { [weak self] in self?.pointer(nearTop: $0) }))
    }

    /// The frame's outline: the phone's own corners when tucked away.
    static func shape(_ size: CGSize, growth g: CGFloat) -> UnevenRoundedRectangle {
        let radius = MirrorVideoView.cornerRadius(CGSize(width: size.width - edge * 2, height: size.height - edge - strip))
        let top = radius + (20 - radius) * g
        let bottom = radius + edge * g // concentric with the phone's corners
        return UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom,
                                      bottomTrailingRadius: bottom, topTrailingRadius: top, style: .continuous)
    }

    func pointer(nearTop near: Bool) { if near { show() } else { scheduleHide() } }

    /// At once, for closing and minimizing.
    func hide() {
        hideWork?.cancel(); hideWork = nil
        shown = false
        growth.value = 0
        settle()
    }

    func place() {
        guard let phone, panel.isVisible else { return }
        let f = phone.frame
        let frame = NSRect(x: f.minX - Self.edge, y: f.minY - Self.edge,
                           width: f.width + Self.edge * 2, height: f.height + Self.edge + Self.strip)
        panel.setFrame(frame, display: true)
        shade.setFrame(frame.insetBy(dx: -MirrorShadeView.room, dy: -MirrorShadeView.room), display: true)
    }

    private func show() {
        guard let phone, phone.isVisible, !phone.isMiniaturized, !shown else { return }
        shown = true
        // the strip mustn't end up under the menu bar
        if let top = (phone.screen ?? .main)?.visibleFrame.maxY, phone.frame.maxY + Self.strip > top {
            phone.setFrameOrigin(NSPoint(x: phone.frame.minX, y: top - Self.strip - phone.frame.height))
        }
        if !panel.isVisible {
            phone.addChildWindow(panel, ordered: .below)
            phone.addChildWindow(shade, ordered: .below)
            shade.order(.below, relativeTo: panel.windowNumber)
        }
        place()
        phone.hasShadow = false // the shade is there now
        animate()
        scheduleHide()
    }

    // MARK: animation

    private func animate() {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { growth.value = shown ? 1 : 0; settle(); return }
        guard link == nil, let view = panel.contentView else { return } // already moving: it turns around by itself
        lastTick = 0
        let l = view.displayLink(target: self, selector: #selector(tick))
        l.add(to: .main, forMode: .common)
        link = l
    }

    /// One step of a critically damped spring: quick start, soft landing, no bounce, and it can turn around midway.
    @objc private func tick(_ l: CADisplayLink) {
        let dt = lastTick == 0 ? l.duration : min(l.timestamp - lastTick, 1.0 / 20)
        lastTick = l.timestamp
        let target: CGFloat = shown ? 1 : 0
        let speed: CGFloat = 17
        let d = growth.value - target, c = velocity + speed * d, decay = exp(-speed * dt)
        growth.value = target + (d + c * dt) * decay
        velocity = (velocity - speed * c * dt) * decay
        if abs(growth.value - target) < 0.002, abs(velocity) < 0.05 {
            growth.value = target
            settle()
        }
    }

    private func settle() {
        link?.invalidate(); link = nil
        velocity = 0
        guard !shown else { return }
        phone?.hasShadow = true
        guard panel.isVisible else { return }
        for p in [panel, shade] { phone?.removeChildWindow(p); p.orderOut(nil) }
    }

    // MARK: pointer

    /// On the strip or the phone's status bar. Asked directly: a missed "pointer left" event would leave the frame open.
    private var pointerIsOnTop: Bool {
        guard let f = phone?.frame else { return false }
        let bar = MirrorVideoView.statusBar(f.size)
        return NSMouseInRect(NSEvent.mouseLocation, NSRect(x: f.minX - Self.edge, y: f.maxY - bar, width: f.width + Self.edge * 2,
                                                           height: bar + Self.strip), false)
    }

    /// Tucks the frame away once the pointer has been gone for a moment.
    private func scheduleHide() {
        hideWork?.cancel(); hideWork = nil
        guard shown, !pinned else { return }
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.shown, !self.pinned else { return }
            if self.pointerIsOnTop { self.scheduleHide(); return }
            self.shown = false
            self.animate()
        }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }
}

/// Never the key window, but its close and minimize buttons keep their colours.
private final class ChromePanel: NSPanel {
    @objc(hasKeyAppearance) private func keyAppearance() -> Bool { true }
}

/// Goes where it's put, also behind the menu bar: macOS would push it down, away from the frame.
private final class ShadePanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Its buttons react to the first click even though the frame never becomes the key window.
private final class FirstMouseHostingView<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// As soft and dark as macOS's window shadow, only around the frame: the glass is see-through.
private struct MirrorShadeView: View {
    @ObservedObject var growth: MirrorChrome.Growth
    /// Space for it around the frame.
    static let room: CGFloat = 40

    var body: some View {
        GeometryReader { geo in
            let g = growth.value
            let shape = MirrorChrome.shape(CGSize(width: geo.size.width - Self.room * 2, height: geo.size.height - Self.room * 2), growth: g)
            ZStack {
                shape.fill(.black).shadow(color: .black.opacity(0.3), radius: 10, y: 5)
                shape.fill(.black).blendMode(.destinationOut)
            }
            .padding(.top, MirrorChrome.strip * (1 - g))
            .padding([.horizontal, .bottom], MirrorChrome.edge * (1 - g))
            .padding(Self.room)
            .compositingGroup()
        }
        .ignoresSafeArea()
    }
}

private struct MirrorChromeView: View {
    @ObservedObject var growth: MirrorChrome.Growth
    let feature: MirrorFeature
    weak var window: NSWindow?
    let onHover: (Bool) -> Void
    @State private var dragStart: (mouse: CGPoint, origin: CGPoint)?

    var body: some View {
        GeometryReader { geo in
            let g = growth.value
            let shape = MirrorChrome.shape(geo.size, growth: g)
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    TrafficLights(close: { window?.close() }, minimize: { window?.miniaturize(nil) })
                        .frame(width: TrafficLights.size.width, height: TrafficLights.size.height)
                    Spacer(minLength: 8)
                    KeyBar(feature: feature)
                }
                .padding(.leading, 14).padding(.trailing, 10)
                .frame(height: MirrorChrome.strip)
                .contentShape(Rectangle())
                .onHover(perform: onHover) // the strip only: the rest lies behind the phone
                .opacity(max(0, (g - 0.3) / 0.7))
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(shape)
            .gesture(DragGesture(minimumDistance: 1).onChanged { _ in drag() }.onEnded { _ in dragStart = nil })
            .liquidGlass(in: shape, behindWindow: true)
            .padding(.top, MirrorChrome.strip * (1 - g))
            .padding([.horizontal, .bottom], MirrorChrome.edge * (1 - g))
        }
        .ignoresSafeArea()
    }

    /// Drags the phone; the frame is its child window and follows. The strip stays below the menu bar.
    private func drag() {
        guard let window else { return }
        let m = NSEvent.mouseLocation
        let s = dragStart ?? (m, window.frame.origin)
        if dragStart == nil { dragStart = s }
        let screen = NSScreen.screens.first { $0.frame.contains(m) } ?? window.screen
        let top = (screen?.visibleFrame.maxY ?? .greatestFiniteMagnitude) - MirrorChrome.strip - window.frame.height
        window.setFrameOrigin(CGPoint(x: s.origin.x + m.x - s.mouse.x, y: min(s.origin.y + m.y - s.mouse.y, top)))
    }
}

/// macOS's own window buttons, so they always look like the ones on every other window. There's no full screen,
/// so the third stays grey.
private struct TrafficLights: NSViewRepresentable {
    static let size = CGSize(width: 60, height: 14)
    let close: () -> Void
    let minimize: () -> Void

    func makeNSView(context: Context) -> Group { Group() }
    func updateNSView(_ view: Group, context: Context) { view.close = close; view.minimize = minimize }

    final class Group: NSView {
        var close: () -> Void = {}
        var minimize: () -> Void = {}
        private var inside = false { didSet { subviews.forEach { $0.needsDisplay = true } } }

        init() {
            super.init(frame: NSRect(origin: .zero, size: TrafficLights.size))
            let mask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
            for (i, type) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
                guard let b = NSWindow.standardWindowButton(type, for: mask) else { continue }
                b.setFrameOrigin(NSPoint(x: CGFloat(i) * 23, y: 0))
                b.target = self
                switch type {
                case .closeButton: b.action = #selector(closeWindow); b.toolTip = "Close"
                case .miniaturizeButton: b.action = #selector(minimizeWindow); b.toolTip = "Minimize"
                default: b.action = nil; b.isEnabled = false
                }
                addSubview(b)
            }
        }
        required init?(coder: NSCoder) { fatalError() }

        @objc private func closeWindow() { close() }
        @objc private func minimizeWindow() { minimize() }

        /// The buttons ask their container whether to show × and –. Without an answer they'd just stay plain.
        @objc(_mouseInGroup:) private func mouseInGroup(_ button: NSButton) -> Bool { inside }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }
        override func mouseEntered(with event: NSEvent) { inside = true }
        override func mouseExited(with event: NSEvent) { inside = false }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); inside = false }
    }
}

/// What's behind "Connecting to …": the phone's wallpaper, and whether dark text reads better on it.
final class MirrorBackdrop {
    let image: NSImage?
    let isLight: Bool

    init(image: NSImage?) {
        self.image = image
        var px = [UInt8](repeating: 0, count: 4)
        if let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil), let space = CGColorSpace(name: CGColorSpace.sRGB),
           let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
           // the text sits across the middle
           let middle = cg.cropping(to: CGRect(x: 0, y: cg.height * 2 / 5, width: cg.width, height: max(1, cg.height / 5))) {
            ctx.interpolationQuality = .medium
            ctx.draw(middle, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        isLight = 0.299 * Double(px[0]) + 0.587 * Double(px[1]) + 0.114 * Double(px[2]) > 140
    }
}

/// Over the video: the blurred wallpaper with "Connecting to …" until the first picture, or why it ended.
struct MirrorOverlay: View {
    var info = MirrorInfo()
    var phone = ""
    var backdrop: MirrorBackdrop?
    var live = false

    var body: some View {
        ZStack {
            Color.clear
            if !live, info.status != .idle {
                MirrorCurtain(info: info, phone: phone, backdrop: backdrop)
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
            }
            if live, !info.canControl {
                Text("View only. To control your phone from here, open Xync on it and go to Features → Screen mirroring.")
                    .multilineTextAlignment(.center).font(.callout).foregroundStyle(.white)
                    .padding(12).background(RoundedRectangle(cornerRadius: 10).fill(.black.opacity(0.7))).padding(12)
            }
        }
        .animation(.easeInOut(duration: 0.45), value: live)
    }
}

private struct MirrorCurtain: View {
    let info: MirrorInfo
    let phone: String
    let backdrop: MirrorBackdrop?
    @State private var needsApproval = false

    var body: some View {
        let ink: Color = backdrop?.isLight == true ? .black : .white
        GeometryReader { geo in
            let size = min(geo.size.width * 0.115, 44)
            ZStack {
                Group {
                    if let image = backdrop?.image { Image(nsImage: image).resizable().scaledToFill() }
                    else { LinearGradient(colors: [Color(white: 0.34), Color(white: 0.12)], startPoint: .top, endPoint: .bottom) }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .blur(radius: geo.size.width * 0.12, opaque: true)
                .clipped()
                VStack(spacing: size * 0.12) {
                    if case .ended(let why) = info.status {
                        Text(phone).font(.system(size: size, weight: .bold)).lineLimit(1).minimumScaleFactor(0.5)
                        Text(why).font(.system(size: size * 0.45, weight: .medium)).opacity(0.7)
                    } else {
                        Text("Connecting to").font(.system(size: size * 0.52, weight: .medium)).opacity(0.6)
                        FillingText(text: phone, size: size)
                        if needsApproval {
                            Text("Tap the Xync notification on your phone and approve screen sharing.")
                                .font(.system(size: size * 0.38)).opacity(0.7).padding(.top, size * 0.4)
                                .transition(.opacity)
                        }
                    }
                }
                .multilineTextAlignment(.center)
                .foregroundStyle(ink)
                .padding(.horizontal, 24)
            }
        }
        .task(id: info.status) {
            needsApproval = false
            // phones that start without asking are done long before this
            guard info.status == .requesting, (try? await Task.sleep(for: .seconds(4))) != nil else { return }
            withAnimation { needsApproval = true }
        }
    }
}

/// The name in pale letters that fill with solid colour from the bottom, again and again while connecting.
private struct FillingText: View {
    let text: String
    let size: CGFloat
    @State private var full = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let label = Text(text).font(.system(size: size, weight: .bold)).lineLimit(1).minimumScaleFactor(0.5)
        label.opacity(0.35)
            .overlay {
                label.mask {
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12)],
                                   startPoint: .top, endPoint: .bottom)
                        .scaleEffect(y: full || reduceMotion ? 1.2 : 0, anchor: .bottom)
                }
                .accessibilityHidden(true)
            }
            .onAppear {
                withAnimation(.easeInOut(duration: 1.3).repeatForever(autoreverses: true)) { full = true }
            }
    }
}

/// Back, Home and Recent apps.
struct KeyBar: View {
    let feature: MirrorFeature
    var body: some View {
        HStack(spacing: 4) {
            KeyButton(glyph: .back, name: "Back", help: "Back (Esc)") { feature.key("back") }
            KeyButton(glyph: .home, name: "Home", help: "Home") { feature.key("home") }
            KeyButton(glyph: .recents, name: "Recent Apps", help: "Recent Apps") { feature.key("recents") }
        }
    }
}

/// Arrow, app grid, app switcher (the last two as in iPhone Mirroring), drawn as one set so they match.
private enum KeyGlyph: View {
    case back, home, recents
    private static let line = StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)

    var body: some View {
        switch self {
        case .back:
            Path { p in
                p.move(to: CGPoint(x: 9, y: 1.5))
                p.addLine(to: CGPoint(x: 3.5, y: 7))
                p.addLine(to: CGPoint(x: 9, y: 12.5))
            }
            .stroke(style: Self.line).frame(width: 14, height: 14)
        case .home:
            Path { p in
                for row in 0..<3 {
                    for column in 0..<3 {
                        p.addRoundedRect(in: CGRect(x: 1 + Double(column) * 4.5, y: 1 + Double(row) * 4.5, width: 3, height: 3),
                                         cornerSize: CGSize(width: 0.9, height: 0.9))
                    }
                }
            }
            .fill().frame(width: 14, height: 14)
        case .recents:
            Path { p in
                p.addRoundedRect(in: CGRect(x: 6, y: 0.75, width: 8.5, height: 12.5), cornerSize: CGSize(width: 2, height: 2))
                p.move(to: CGPoint(x: 3.4, y: 1.8)); p.addLine(to: CGPoint(x: 3.4, y: 12.2))
                p.move(to: CGPoint(x: 0.8, y: 2.8)); p.addLine(to: CGPoint(x: 0.8, y: 11.2))
            }
            .stroke(style: Self.line).frame(width: 15, height: 14)
        }
    }
}

private struct KeyButton: View {
    let glyph: KeyGlyph
    let name: String
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            glyph.foregroundStyle(Color.primary.opacity(hover ? 1 : 0.7))
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.primary.opacity(hover ? 0.14 : 0)))
                .contentShape(Circle())
                .animation(.easeOut(duration: 0.12), value: hover)
        }
        .buttonStyle(.plain).focusEffectDisabled()
        .onHover { hover = $0 }
        .help(help).accessibilityLabel(name)
    }
}

/// Shows decoded frames and turns mouse/keyboard into input messages (normalized 0–1).
final class MirrorVideoView: NSView {
    weak var feature: MirrorFeature?
    /// Being composed with an input method, not typed yet.
    var markedText = ""
    /// The last click, in window coordinates.
    private(set) var lastClick = CGPoint.zero
    private(set) lazy var dragOut = PhoneDragOut(view: self)
    private let display = AVSampleBufferDisplayLayer()
    private var scrollWork: DispatchWorkItem?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        display.videoGravity = .resizeAspectFill
        display.zPosition = -1 // below the overlay
        layer?.addSublayer(display)
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(white: 1, alpha: 0.18).cgColor
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        display.frame = bounds
        layer?.cornerRadius = Self.cornerRadius(bounds.size)
        CATransaction.commit()
    }

    static func cornerRadius(_ size: CGSize) -> CGFloat { min(size.width, size.height) * 0.11 }

    /// About the height of the phone's status bar in a view of this size.
    static func statusBar(_ size: CGSize) -> CGFloat { min(max(size.height * 0.038, 16), 28) }

    func show(_ buffer: CVPixelBuffer) {
        var fmt: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &fmt) == noErr,
              let fmt else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescription: fmt,
                                                       sampleTiming: &timing, sampleBufferOut: &sample) == noErr, let sample else { return }
        if let att = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(att) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(att, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        let r = display.sampleBufferRenderer
        if r.status == .failed { r.flush() }
        r.enqueue(sample)
    }

    func clear() {
        scrollWork?.cancel()
        scrollWork = nil
        scrollPoint = nil
        pendingMove = nil
        display.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }

    /// Where the video is drawn inside the view (aspect fit).
    private var videoRect: CGRect {
        guard let ratio = window?.contentAspectRatio, ratio.width > 0, ratio.height > 0 else { return bounds }
        return AVMakeRect(aspectRatio: ratio, insideRect: bounds)
    }

    private func normalized(_ p: CGPoint) -> (Double, Double) {
        let r = videoRect
        guard r.width > 0, r.height > 0 else { return (0, 0) }
        let x = (p.x - r.minX) / r.width
        let y = 1 - (p.y - r.minY) / r.height // AppKit's y goes up
        return (Double(min(max(x, 0), 1)), Double(min(max(y, 0), 1)))
    }

    /// The pointer is (or no longer is) on the phone's status bar: shows the frame.
    var onPointerNearTop: ((Bool) -> Void)?
    private var nearTop = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with event: NSEvent) { pointerMoved(convert(event.locationInWindow, from: nil)) }
    override func mouseEntered(with event: NSEvent) { pointerMoved(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { setNearTop(false) }
    private func pointerMoved(_ p: CGPoint) { setNearTop(bounds.contains(p) && p.y > bounds.maxY - Self.statusBar(bounds.size)) }
    private func setNearTop(_ near: Bool) {
        guard near != nearTop else { return }
        nearTop = near
        onPointerNearTop?(near)
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // Live touch (PROTOCOL.md §6.9): the phone's finger follows the mouse while you drag.
    private var lastMove = Date.distantPast
    private var pendingMove: (Double, Double)?
    private var scrollPoint: CGPoint?

    override func mouseDown(with event: NSEvent) {
        lastClick = event.locationInWindow
        dragOut.phoneHasItem = false
        let (x, y) = normalized(convert(event.locationInWindow, from: nil))
        feature?.touch("down", x: x, y: y)
        lastMove = Date()
    }

    override func mouseDragged(with event: NSEvent) {
        if dragOut.moved(event) { pendingMove = nil; return }
        let p = normalized(convert(event.locationInWindow, from: nil))
        if Date().timeIntervalSince(lastMove) >= 0.016 {
            feature?.touch("move", x: p.0, y: p.1)
            lastMove = Date(); pendingMove = nil
        } else {
            pendingMove = p // sent with the next event or on release
        }
    }

    override func mouseUp(with event: NSEvent) {
        if dragOut.released() { pendingMove = nil; return }
        if let p = pendingMove { feature?.touch("move", x: p.0, y: p.1); pendingMove = nil }
        let (x, y) = normalized(convert(event.locationInWindow, from: nil))
        feature?.touch("up", x: x, y: y)
    }

    /// Scrolling = a live finger drag that starts at the pointer and moves with the scroll.
    override func scrollWheel(with event: NSEvent) {
        if event.momentumPhase != [] { return } // let the phone do its own fling
        let r = videoRect
        guard r.height > 0 else { return }
        if scrollPoint == nil {
            scrollPoint = convert(event.locationInWindow, from: nil)
            let (x, y) = normalized(scrollPoint!)
            feature?.touch("down", x: x, y: y)
        }
        // content follows the fingers: scrolling down (negative delta) drags the finger up
        let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
        scrollPoint!.y -= event.scrollingDeltaY * factor
        scrollPoint!.x += event.scrollingDeltaX * factor
        let (x, y) = normalized(scrollPoint!)
        feature?.touch("move", x: x, y: y)
        scrollWork?.cancel()
        if event.phase == .ended || event.phase == .cancelled { endScroll(); return }
        let w = DispatchWorkItem { [weak self] in self?.endScroll() }
        scrollWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: w)
    }

    private func endScroll() {
        guard let p = scrollPoint else { return }
        scrollPoint = nil
        let (x, y) = normalized(p)
        feature?.touch("up", x: x, y: y)
    }
}
