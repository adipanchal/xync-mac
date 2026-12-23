import AppKit
import AVFoundation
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
/// resizable (aspect kept), mouse/keys → phone input. Its buttons are in a bar that appears above it
/// when the pointer nears the top.
@MainActor
final class MirrorWindowController: NSObject, NSWindowDelegate {
    private let feature: MirrorFeature
    private var window: NSWindow?
    private var bar: MirrorBar?
    private let video = MirrorVideoView()
    private let pending = PendingVideoFrame()
    private var status: MirrorInfo.Status = .idle
    private let overlay = NSHostingView(rootView: MirrorOverlay(info: MirrorInfo(), phone: ""))
    private var lastSize = CGSize.zero

    init(feature: MirrorFeature) {
        self.feature = feature
        super.init()
        video.feature = feature
        feature.onFrame = { [weak self, pending] buffer in
            guard pending.offer(buffer) else { return }
            DispatchQueue.main.async {
                guard let frame = pending.take(), let self, self.status == .streaming else { return }
                self.video.show(frame)
            }
        }
    }

    func open(phoneName: String) {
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
            let content = NSView()
            video.translatesAutoresizingMaskIntoConstraints = false
            overlay.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(video)
            content.addSubview(overlay)
            NSLayoutConstraint.activate([
                video.leadingAnchor.constraint(equalTo: content.leadingAnchor), video.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                video.topAnchor.constraint(equalTo: content.topAnchor), video.bottomAnchor.constraint(equalTo: content.bottomAnchor),
                overlay.centerXAnchor.constraint(equalTo: content.centerXAnchor), overlay.centerYAnchor.constraint(equalTo: content.centerYAnchor),
                overlay.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -24),
            ])
            w.contentView = content
            w.center()
            if let top = (w.screen ?? .main)?.visibleFrame.maxY {
                w.setFrameOrigin(NSPoint(x: w.frame.minX, y: min(w.frame.minY, top - MirrorBar.height - 16 - w.frame.height)))
            }
            window = w
            let b = MirrorBar(feature: feature, phone: w)
            video.onPointerNearTop = { [weak b] near in b?.pointer(nearTop: near) }
            bar = b
        }
        window?.title = phoneName
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(video)
        bar?.flash()
        feature.start()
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
            }
            if status == .idle, window.isVisible || window.isMiniaturized {
                window.close()
                return
            }
        }
        overlay.rootView = MirrorOverlay(info: info, phone: phoneName)
        // nothing to watch: keep the close button in sight
        if case .ended = info.status { bar?.pinned = window.isVisible } else { bar?.pinned = info.status == .requesting && window.isVisible }
        let size = Self.shape(info, screen: screen)
        if info.width > 0, size != lastSize {
            lastSize = size
            window.contentAspectRatio = lastSize
            // fit 80% of the screen height, keep aspect; the top centre stays put
            let maxH = ((window.screen ?? .main)?.visibleFrame.height ?? 900) * 0.8
            let h = min(maxH, CGFloat(info.height), ((window.screen ?? .main)?.visibleFrame.width ?? 1400) * 0.8 * size.height / size.width)
            let w = h * lastSize.width / lastSize.height
            let f = window.frame
            let visible = (window.screen ?? .main)?.visibleFrame ?? f
            let top = max(min(f.maxY, visible.maxY - MirrorBar.height - 16), visible.minY + h) // room for the bar above
            window.setFrame(NSRect(x: f.midX - w / 2, y: top - h, width: w, height: h), display: true, animate: true)
        }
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
        bar?.place()
    }

    func windowDidMove(_ notification: Notification) { bar?.place() }
    func windowWillMiniaturize(_ notification: Notification) { bar?.hide() }

    func windowWillClose(_ notification: Notification) {
        bar?.pinned = false
        bar?.hide()
        feature.stop()
        status = .idle
        pending.take()
        video.clear()
        lastSize = .zero
    }
}

/// Borderless windows refuse keys and ⌘W by default.
private final class MirrorWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func performClose(_ sender: Any?) { close() }
    override func performMiniaturize(_ sender: Any?) { miniaturize(sender) }
}

/// The floating bar with the window buttons and Back / Home / Recents. A child window, so it moves with the phone.
@MainActor
final class MirrorBar {
    static let height: CGFloat = 40
    private let panel: NSPanel
    private weak var phone: NSWindow?
    private var hideWork: DispatchWorkItem?
    private var hovered = false
    /// Stay visible, e.g. while waiting for the phone.
    var pinned = false {
        didSet { if pinned != oldValue { if pinned { show() } else { scheduleHide(after: 3) } } }
    }

    init(feature: MirrorFeature, phone: NSWindow) {
        self.phone = phone
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: Self.height),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        panel.contentView = FirstMouseHostingView(rootView: MirrorBarView(
            feature: feature, window: phone, onHover: { [weak self] in self?.hover($0) }))
    }

    func pointer(nearTop near: Bool) { if near { show() } else { scheduleHide(after: 0.6) } }

    /// Show briefly, so people find it.
    func flash() { show(); scheduleHide(after: 3) }

    func hide() {
        hideWork?.cancel(); hideWork = nil
        hovered = false
        guard panel.isVisible else { return }
        phone?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    /// Above the phone, or over its top edge when there's no room below the menu bar.
    func place() {
        guard let phone else { return }
        let f = phone.frame
        let width = min(max(f.width, 230), 340)
        let top = (phone.screen ?? .main)?.visibleFrame.maxY ?? .greatestFiniteMagnitude
        let above = f.maxY + 8
        let y = above + Self.height <= top ? above : min(f.maxY, top) - Self.height - 8
        panel.setFrame(NSRect(x: f.midX - width / 2, y: y, width: width, height: Self.height), display: true)
    }

    private func show() {
        hideWork?.cancel(); hideWork = nil
        guard let phone, phone.isVisible, !phone.isMiniaturized, !panel.isVisible else { return }
        place()
        phone.addChildWindow(panel, ordered: .above)
    }

    private func hover(_ inside: Bool) {
        hovered = inside
        if inside { show() } else { scheduleHide(after: 0.6) }
    }

    private func scheduleHide(after seconds: Double) {
        guard panel.isVisible, hideWork == nil || seconds > 1 else { return }
        hideWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hideWork = nil
            if !self.pinned, !self.hovered { self.hide() }
        }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }
}

/// Its buttons react to the first click even though the bar never becomes the key window.
private final class FirstMouseHostingView<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct MirrorBarView: View {
    let feature: MirrorFeature
    weak var window: NSWindow?
    let onHover: (Bool) -> Void
    @State private var hover = false
    @State private var dragStart: (mouse: CGPoint, origin: CGPoint)?

    var body: some View {
        let shape = Capsule(style: .continuous)
        HStack(spacing: 8) {
            light(Color(red: 1, green: 0.37, blue: 0.34), "xmark", "Close") { window?.close() }
            light(Color(red: 1, green: 0.74, blue: 0.18), "minus", "Minimize") { window?.miniaturize(nil) }
            Spacer(minLength: 8)
            KeyBar(feature: feature)
        }
        .padding(.leading, 16).padding(.trailing, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(shape)
        .gesture(DragGesture(minimumDistance: 1).onChanged { _ in drag() }.onEnded { _ in dragStart = nil })
        .liquidGlass(in: shape, behindWindow: true)
        .onHover { hover = $0; onHover($0) }
    }

    private func light(_ color: Color, _ symbol: String, _ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle().fill(color).frame(width: 13, height: 13)
                .overlay { if hover { Image(systemName: symbol).font(.system(size: 7, weight: .heavy)).foregroundStyle(.black.opacity(0.55)) } }
                .contentShape(Circle())
        }
        .buttonStyle(.plain).focusEffectDisabled().help(name).accessibilityLabel(name)
    }

    /// Drags the phone; this bar is its child window and follows.
    private func drag() {
        guard let window else { return }
        let m = NSEvent.mouseLocation
        let s = dragStart ?? (m, window.frame.origin)
        if dragStart == nil { dragStart = s }
        window.setFrameOrigin(CGPoint(x: s.origin.x + m.x - s.mouse.x, y: s.origin.y + m.y - s.mouse.y))
    }
}

/// Status text over the video while not streaming (or when taps can't work).
struct MirrorOverlay: View {
    let info: MirrorInfo
    let phone: String
    @State private var waiting = false
    var body: some View {
        let text: String? = switch info.status {
        case .idle: nil
        case .requesting: waiting ? "Allow mirroring on \(phone)…\nTap the Xync notification and approve screen sharing." : "Starting…"
        case .streaming: info.canControl ? nil : "View only. Check remote control and Accessibility on the phone."
        case .ended(let why): why
        }
        if let text {
            Text(text).multilineTextAlignment(.center).font(.callout).foregroundStyle(.white)
                .padding(12).background(RoundedRectangle(cornerRadius: 10).fill(.black.opacity(0.7)))
                .task(id: info.status) {
                    waiting = false
                    guard info.status == .requesting, (try? await Task.sleep(for: .seconds(2.5))) != nil else { return }
                    waiting = true
                }
        }
    }
}

/// Back, Home and Recent apps.
struct KeyBar: View {
    let feature: MirrorFeature
    var body: some View {
        HStack(spacing: 10) {
            KeyButton(glyph: .back, name: "Back", help: "Back (Esc)") { feature.key("back") }
            KeyButton(glyph: .home, name: "Home", help: "Home") { feature.key("home") }
            KeyButton(glyph: .recents, name: "Recent Apps", help: "Recent Apps") { feature.key("recents") }
        }
    }
}

/// Arrow, circle, square: drawn as one set so size and line weight match.
private enum KeyGlyph: Shape {
    case back, home, recents
    func path(in r: CGRect) -> Path {
        switch self {
        case .back:
            Path { p in
                p.move(to: CGPoint(x: r.midX + r.width * 0.2, y: r.minY + r.height * 0.02))
                p.addLine(to: CGPoint(x: r.midX - r.width * 0.28, y: r.midY))
                p.addLine(to: CGPoint(x: r.midX + r.width * 0.2, y: r.maxY - r.height * 0.02))
            }
        case .home: Path(ellipseIn: r)
        case .recents: Path(roundedRect: r.insetBy(dx: r.width * 0.04, dy: r.height * 0.04), cornerRadius: r.width * 0.24, style: .continuous)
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
            glyph.stroke(Color.primary.opacity(hover ? 1 : 0.85), style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
                .frame(width: 13, height: 13)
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
    private let display = AVSampleBufferDisplayLayer()
    private var scrollWork: DispatchWorkItem?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        display.videoGravity = .resizeAspectFill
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
        layer?.cornerRadius = min(bounds.width, bounds.height) * 0.11
        CATransaction.commit()
    }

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

    /// The pointer is (or no longer is) close to the top edge: shows the button bar.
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
    private func pointerMoved(_ p: CGPoint) { setNearTop(bounds.contains(p) && p.y > bounds.maxY - 44) }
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
        let (x, y) = normalized(convert(event.locationInWindow, from: nil))
        feature?.touch("down", x: x, y: y)
        lastMove = Date()
    }

    override func mouseDragged(with event: NSEvent) {
        let p = normalized(convert(event.locationInWindow, from: nil))
        if Date().timeIntervalSince(lastMove) >= 0.016 {
            feature?.touch("move", x: p.0, y: p.1)
            lastMove = Date(); pendingMove = nil
        } else {
            pendingMove = p // sent with the next event or on release
        }
    }

    override func mouseUp(with event: NSEvent) {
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

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { feature?.key("back") } // Esc
        else { super.keyDown(with: event) }
    }
}
