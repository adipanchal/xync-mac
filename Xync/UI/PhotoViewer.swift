import AVKit
import AppKit
import XyncCore
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// The big view of one photo or video, over the grid: pinch / double-click to zoom, swipe or arrow keys to
/// move, a filmstrip below, videos play in place, and an info panel. Its buttons live in the window's
/// toolbar (PhotosPage), like Apple Photos.
struct PhotoViewer: View {
    let items: [MediaItem]
    let index: Int
    @ObservedObject var lib: PhotosModel
    let photos: PhotosFeature
    let actions: PhotoActions
    @ObservedObject var zoom: ZoomControl
    @Binding var showInfo: Bool
    let show: (String) -> Void
    let close: () -> Void

    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false
    /// The video playing in place.
    @State private var playing: (id: String, player: AVPlayer)?
    /// Callbacks may arrive after the user moved to another item or closed the viewer.
    @State private var generation = UUID()
    /// The full-quality original, loaded once you zoom in.
    @State private var full: (id: String, image: NSImage)?

    private var item: MediaItem { items[index] }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                stage
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
                Filmstrip(items: items, index: index, lib: lib, show: show)
                    .frame(height: 52)
                    .padding(.top, 8).padding(.bottom, 12)
            }
            if showInfo {
                InfoPanel(item: item, album: lib.library.albums.first { $0.albumId == item.albumId }?.name)
                    .frame(width: 256)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .background((scheme == .dark ? Color.black : Color.white).ignoresSafeArea()) // nothing but the photo, like Photos
        .background(KeyCatcher(handle: key))
        .onAppear { fetch() }
        .onChange(of: item.mediaId) { _, _ in stop(); full = nil; fetch() }
        .onChange(of: zoom.level) { _, level in if level > 1.3 { loadFull() } }
        .onDisappear { stop() }
    }

    // MARK: the picture

    private var stage: some View {
        let id = item.mediaId
        let picture = (full?.id == id ? full?.image : nil) ?? lib.best(id)
        let sharp = full?.id == id || lib.large[id] != nil || lib.sharp(id) != nil
        return ZStack {
            if let p = playing, p.id == id {
                InlinePlayer(player: p.player)
            } else if let picture {
                ZoomImage(image: picture, item: item, control: zoom, swipe: go)
                    .padding(.horizontal, 12).padding(.top, 8)
            } else if lib.missing.contains(id) {
                ContentUnavailableView("No Preview", systemImage: "photo", description: Text("The phone has no picture for this item."))
            } else {
                ProgressView().controlSize(.large)
            }
            if item.video && playing?.id != id { playButton }
        }
        .overlay(alignment: .leading) { arrow("chevron.left", "Previous", -1) }
        .overlay(alignment: .trailing) { arrow("chevron.right", "Next", 1) }
        .overlay(alignment: .bottom) {
            if !item.video && lib.fetching.contains(id) { loading("Loading full quality…") }
            else if picture != nil && !sharp && !item.video && !lib.missing.contains(id) { ProgressView().controlSize(.small).padding(14) }
        }
        .overlay(alignment: .top) {
            if let n = lib.notice {
                Label(n, systemImage: "exclamationmark.triangle.fill").font(.callout)
                    .padding(.horizontal, 14).frame(height: 34).liquidGlass(in: Capsule()).padding(.top, 12)
            }
        }
    }

    @ViewBuilder private var playButton: some View {
        if lib.fetching.contains(item.mediaId) {
            loading("Getting the video…")
        } else {
            Button(action: play) {
                Image(systemName: "play.fill").font(.system(size: 28)).frame(width: 72, height: 72).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .liquidGlass(in: Circle(), interactive: true)
            .help("Play").accessibilityLabel("Play")
        }
    }

    private func loading(_ text: String) -> some View {
        let t = model.state.transfers.first { !$0.outgoing && !$0.finished && $0.name == item.name }
        return HStack(spacing: 10) {
            if let t, t.transferred > 0 { ProgressView(value: t.progress).frame(width: 110) } else { ProgressView().controlSize(.small) }
            Text(text).font(.callout)
        }
        .padding(.horizontal, 16).frame(height: 36)
        .liquidGlass(in: Capsule())
        .padding(14)
    }

    private func arrow(_ symbol: String, _ help: String, _ d: Int) -> some View {
        let on = items.indices.contains(index + d)
        return Button { go(d) } label: {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold)).frame(width: 40, height: 40).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .liquidGlass(in: Circle(), interactive: true)
        .opacity(on && hovering ? 1 : 0).disabled(!on)
        .help(help).accessibilityLabel(help)
        .padding(16)
    }

    // MARK: actions

    private func go(_ d: Int) {
        guard items.indices.contains(index + d) else { return }
        show(items[index + d].mediaId)
    }

    private func key(_ e: NSEvent) -> Bool {
        switch e.keyCode {
        case 123: go(-1)
        case 124: go(1)
        case 53: close()
        case 49: // Space: play / pause a video that is open, else back to the grid (like Quick Look)
            if let p = playing { if p.player.rate == 0 { p.player.play() } else { p.player.pause() } } else { close() }
        case 34: withAnimation(.easeOut(duration: 0.2)) { showInfo.toggle() } // I
        default: return false
        }
        return true
    }

    private func play() {
        let i = item
        let request = generation
        actions.original(i) { url in
            guard let url, generation == request else { return }
            let p = AVPlayer(url: url)
            playing = (i.mediaId, p)
            p.play()
        }
    }

    private func stop() {
        generation = UUID()
        playing?.player.pause()
        playing = nil
    }

    private func loadFull() {
        let i = item
        let request = generation
        guard !i.video, full?.id != i.mediaId, i.size < 80_000_000, !lib.fetching.contains(i.mediaId) else { return }
        actions.original(i) { url in
            guard let url, generation == request else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let opts = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: 5000] as CFDictionary
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts) else { return }
                let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                DispatchQueue.main.async { if generation == request { full = (i.mediaId, img) } }
            }
        }
    }

    /// This picture and its neighbours, sharp (this one first).
    private func fetch() {
        let ids = [index - 1, index + 1, index].filter { items.indices.contains($0) }.map { items[$0].mediaId }
        photos.requestThumbs(ids.filter { lib.large[$0] == nil && lib.sharp($0) == nil && !lib.missing.contains($0) }, large: true)
        if index >= items.count - 30 { photos.loadMore() }
    }
}

// MARK: - Filmstrip

/// The photos around the current one, which always sits in the middle: narrow slices, and the current one in its own shape.
private struct Filmstrip: View {
    let items: [MediaItem]
    let index: Int
    let lib: PhotosModel
    let show: (String) -> Void
    private static let step: CGFloat = FilmThumb.narrow + 2

    var body: some View {
        GeometryReader { g in
            let n = Int(g.size.width / 2 / Self.step) + 2
            let range = max(0, index - n)...min(items.count - 1, index + n)
            let wide = FilmThumb.width(items[index], current: true)
            ZStack {
                ForEach(range.map { (at: $0, item: items[$0]) }, id: \.item.mediaId) { e in
                    let d = e.at - index
                    FilmThumb(item: e.item, lib: lib, current: d == 0)
                        .offset(x: CGFloat(d) * Self.step + CGFloat(d.signum()) * ((wide - FilmThumb.narrow) / 2 + 8))
                        .onTapGesture { show(e.item.mediaId) }
                }
            }
            .frame(width: g.size.width, height: g.size.height)
            .animation(.snappy(duration: 0.25), value: index)
            .onAppear { request(range) }
            .onChange(of: range) { _, r in request(r) }
        }
        .clipped()
        .mask { // fades out at both ends
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08), .init(color: .black, location: 0.92), .init(color: .clear, location: 1)],
                           startPoint: .leading, endPoint: .trailing)
        }
    }

    private func request(_ r: ClosedRange<Int>) {
        AppModel.shared.photos.requestThumbs(items[r].map(\.mediaId).filter { lib.gridThumb($0) == nil && !lib.missing.contains($0) })
    }
}

private struct FilmThumb: View {
    static let narrow: CGFloat = 30, height: CGFloat = 46
    let item: MediaItem
    let lib: PhotosModel
    let current: Bool
    @State private var image: NSImage?

    static func width(_ i: MediaItem, current: Bool) -> CGFloat {
        guard current, i.width > 0, i.height > 0 else { return current ? height : narrow }
        return min(max(height * CGFloat(i.width) / CGFloat(i.height), narrow), 84)
    }

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let i = image ?? lib.gridThumb(item.mediaId) { Image(nsImage: i).resizable().scaledToFill() }
        }
        .frame(width: Self.width(item, current: current), height: Self.height)
        .clipShape(RoundedRectangle(cornerRadius: current ? 5 : 3, style: .continuous))
        .contentShape(Rectangle())
        .onReceive(lib.thumbsArrived) { ids in if ids.contains(item.mediaId) { image = lib.gridThumb(item.mediaId) } }
        .accessibilityElement().accessibilityLabel(item.name).accessibilityAddTraits(current ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Info panel

private struct InfoPanel: View {
    let item: MediaItem
    let album: String?

    var body: some View {
        // Scrolls only when it has to: a scroll view touching the toolbar gets a lighter band drawn above it.
        ViewThatFits(in: .vertical) {
            details
            ScrollView { details }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var details: some View {
        let date = Date(timeIntervalSince1970: Double(item.taken) / 1000)
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(date.formatted(.dateTime.weekday(.wide).day().month(.wide).year())).font(.system(size: 15, weight: .bold))
                Text(date.formatted(date: .omitted, time: .shortened)).font(.callout).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)
            VStack(alignment: .leading, spacing: 4) {
                Label(item.name, systemImage: item.video ? "video" : "photo").font(.callout.weight(.semibold))
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Text([kind, megapixels].compactMap { $0 }.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14).cardSurface()
            VStack(spacing: 0) {
                row("Size", ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file), first: true)
                if item.width > 0 && item.height > 0 { row("Dimensions", dimensions) }
                if let d = item.durationMs { row("Length", formatDuration(d)) }
                if let album { row("Album", album) }
            }
            .cardSurface()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 4).padding(.trailing, 14).padding(.vertical, 10)
    }

    private var kind: String {
        (UTType(mimeType: item.mime) ?? UTType(filenameExtension: (item.name as NSString).pathExtension))?.localizedDescription ?? item.mime
    }

    private var dimensions: String { "\(item.width) × \(item.height)" }

    /// "12 MP", for photos of a megapixel or more.
    private var megapixels: String? {
        let mp = Double(item.width * item.height) / 1_000_000
        return item.video || mp < 1 ? nil : String(format: "%.0f MP", mp)
    }

    private func row(_ title: String, _ value: String, first: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .font(.callout)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .overlay(alignment: .top) { if !first { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5).padding(.leading, 14) } }
    }
}

// MARK: - Zoomable picture (AppKit: NSScrollView magnification)

/// Lets the toolbar's − and + zoom the open picture, and tells the viewer how far it is zoomed.
@MainActor
final class ZoomControl: ObservableObject {
    @Published fileprivate(set) var level: CGFloat = 1
    fileprivate weak var view: ZoomScrollView?
    static let range: ClosedRange<CGFloat> = 1...8

    func step(_ factor: CGFloat) { view?.zoom(to: level * factor) }
}

private struct ZoomImage: NSViewRepresentable {
    let image: NSImage
    let item: MediaItem
    let control: ZoomControl
    let swipe: (Int) -> Void

    func makeNSView(context: Context) -> ZoomScrollView { ZoomScrollView() }

    func updateNSView(_ v: ZoomScrollView, context: Context) {
        v.control = control
        control.view = v
        v.swipe = swipe
        v.show(image, id: item.mediaId, pixels: item.width > 0 && item.height > 0 ? NSSize(width: item.width, height: item.height) : image.size)
    }

    static func dismantleNSView(_ v: ZoomScrollView, coordinator: ()) {
        if let c = v.control, c.view === v { DispatchQueue.main.async { c.level = 1 } }
    }
}

private final class ZoomScrollView: NSScrollView {
    weak var control: ZoomControl?
    var swipe: ((Int) -> Void)?
    private let picture = NSView()
    private var id = ""
    private var pixels = NSSize(width: 1, height: 1)
    private var fitted = NSSize.zero
    private var dx: CGFloat = 0, dy: CGFloat = 0, swiped = false

    init() {
        super.init(frame: .zero)
        contentView = CenteringClipView()
        drawsBackground = false
        contentView.drawsBackground = false
        automaticallyAdjustsContentInsets = false
        hasVerticalScroller = true; hasHorizontalScroller = true
        autohidesScrollers = true; scrollerStyle = .overlay
        allowsMagnification = true
        minMagnification = ZoomControl.range.lowerBound; maxMagnification = ZoomControl.range.upperBound
        picture.wantsLayer = true
        picture.layer?.contentsGravity = .resizeAspect
        picture.layer?.minificationFilter = .trilinear
        documentView = picture
        NotificationCenter.default.addObserver(self, selector: #selector(zoomed), name: NSScrollView.didEndLiveMagnifyNotification, object: self)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ image: NSImage, id newId: String, pixels p: NSSize) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        picture.layer?.contents = image
        CATransaction.commit()
        guard newId != id || p != pixels else { return }
        if newId != id { magnification = 1; report() }
        id = newId; pixels = p; fitted = .zero
        needsLayout = true
    }

    override func layout() {
        super.layout()
        fit()
    }

    /// The picture fills the view, but small ones aren't blown up.
    private func fit() {
        guard bounds.width > 1, bounds.height > 1, pixels.width > 0, pixels.height > 0 else { return }
        let s = min(bounds.width / pixels.width, bounds.height / pixels.height, 1)
        let size = NSSize(width: max(1, pixels.width * s), height: max(1, pixels.height * s))
        guard size != fitted else { return }
        fitted = size
        picture.setFrameSize(size)
        contentView.scroll(to: contentView.constrainBoundsRect(contentView.bounds).origin)
    }

    func zoom(to m: CGFloat, at point: NSPoint? = nil) {
        let target = min(max(m, minMagnification), maxMagnification)
        let center = point ?? NSPoint(x: contentView.bounds.midX, y: contentView.bounds.midY)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            animator().setMagnification(target, centeredAt: center)
        } completionHandler: { [weak self] in self?.report() }
    }

    @objc private func zoomed() { report() }
    private func report() {
        let m = magnification
        DispatchQueue.main.async { [weak control] in if control?.level != m { control?.level = m } }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            zoom(to: magnification > 1.05 ? 1 : 2.5, at: contentView.convert(event.locationInWindow, from: nil))
        } else { super.mouseDown(with: event) }
    }

    /// Drag a zoomed picture around.
    override func mouseDragged(with event: NSEvent) {
        guard magnification > 1.01 else { return }
        var b = contentView.bounds
        b.origin.x -= event.deltaX / magnification
        b.origin.y += event.deltaY / magnification // not flipped: y grows upward
        contentView.scroll(to: contentView.constrainBoundsRect(b).origin)
        reflectScrolledClipView(contentView)
    }

    /// Not zoomed: a two-finger swipe moves to the next / previous photo (once per swipe).
    override func scrollWheel(with event: NSEvent) {
        guard magnification <= 1.01 else { super.scrollWheel(with: event); return }
        if event.phase == .began { dx = 0; dy = 0; swiped = false }
        guard !event.phase.isEmpty, !swiped else { return }
        dx += event.scrollingDeltaX; dy += event.scrollingDeltaY
        if abs(dx) > 40, abs(dx) > abs(dy) * 1.5 { swiped = true; swipe?(dx > 0 ? -1 : 1) }
    }
}

private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposed)
        guard let d = documentView?.frame else { return r }
        if r.width > d.width { r.origin.x = (d.width - r.width) / 2 }
        if r.height > d.height { r.origin.y = (d.height - r.height) / 2 }
        return r
    }
}

// MARK: - Video and keys

private struct InlinePlayer: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .floating
        v.showsFullScreenToggleButton = true
        v.player = player
        return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) { if v.player !== player { v.player = player } }
}

/// Key presses in this window go to `handle` first, whatever has the focus (the grid under the viewer, say).
private struct KeyCatcher: NSViewRepresentable {
    let handle: (NSEvent) -> Bool
    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ v: Catcher, context: Context) { v.handle = handle }

    final class Catcher: NSView {
        var handle: ((NSEvent) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, e.window === self.window, !(self.window?.firstResponder is NSText),
                      e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return e }
                return self.handle?(e) == true ? nil : e
            }
        }
    }
}
