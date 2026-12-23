import AVFoundation
import ImageIO
import AppKit
import XyncCore
import Combine
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Model (thumbnails and previews in memory only, never on disk)

@MainActor
final class PhotosModel: ObservableObject {
    @Published private(set) var library = PhotosLibrary()
    /// Big-view pictures, the last few only.
    @Published private(set) var large: [String: NSImage] = [:]
    /// Album covers shown in the chips (small, kept while the app runs).
    @Published private(set) var covers: [String: NSImage] = [:]
    /// Ids the phone has no picture for.
    @Published private(set) var missing: Set<String> = []
    /// Grid thumbnails arrived for these ids: the grid refreshes the cells showing them.
    let thumbsArrived = PassthroughSubject<Set<String>, Never>()
    /// A short message for the status bar (a failed copy, say).
    @Published var notice: String?

    /// Originals on their way to the temporary folder (Open, Play, zooming in).
    @Published private(set) var fetching: Set<String> = []

    private let grid = NSCache<NSString, NSImage>()
    /// Big-view pictures again, for the grid at 2–3 per row (bounded by memory, not count).
    private let sharpCache = NSCache<NSString, NSImage>()
    private var waiting: [String: [(URL?) -> Void]] = [:]
    private var largeOrder: [String] = []
    private var coverIds: Set<String> = []
    /// Originals already copied to the temporary folder for Open / Play, this session.
    private var opened: [String: URL] = [:]

    init() {
        grid.countLimit = 5000
        grid.totalCostLimit = 128 * 1024 * 1024
        sharpCache.totalCostLimit = 250_000_000
    }

    private(set) var generation = UUID()
    func reset() {
        generation = UUID()
        library = PhotosLibrary()
        grid.removeAllObjects()
        sharpCache.removeAllObjects()
        large = [:]
        covers = [:]
        missing = []
        notice = nil
        fetching = []
        waiting = [:]
        largeOrder = []
        coverIds = []
        opened = [:]
    }

    func set(_ l: PhotosLibrary) {
        if l != library { library = l }
        coverIds = Set(l.albums.map(\.coverId))
    }

    func gridThumb(_ id: String) -> NSImage? { grid.object(forKey: id as NSString) }
    func sharp(_ id: String) -> NSImage? { sharpCache.object(forKey: id as NSString) }
    /// The sharpest picture at hand.
    func best(_ id: String) -> NSImage? { large[id] ?? sharp(id) ?? gridThumb(id) }

    func add(_ images: [String: NSImage], large isLarge: Bool) {
        if isLarge {
            for (id, i) in images {
                large[id] = i
                sharpCache.setObject(i, forKey: id as NSString, cost: Int(i.size.width * i.size.height) * 4)
                largeOrder.removeAll { $0 == id }; largeOrder.append(id)
            }
            while largeOrder.count > 12 { large[largeOrder.removeFirst()] = nil }
            thumbsArrived.send(Set(images.keys))
        } else {
            for (id, i) in images {
                grid.setObject(i, forKey: id as NSString, cost: Int(i.size.width * i.size.height) * 4)
                if coverIds.contains(id) { covers[id] = i }
            }
            thumbsArrived.send(Set(images.keys))
        }
    }

    func addMissing(_ ids: [String]) {
        missing.formUnion(ids)
        thumbsArrived.send(Set(ids))
    }

    func clearMissing() { if !missing.isEmpty { missing = [] } }

    func openedFile(_ id: String) -> URL? {
        guard let u = opened[id], FileManager.default.fileExists(atPath: u.path) else { return nil }
        return u
    }

    /// Wait for an original; true if the caller should start the copy (nobody else has).
    func wait(for id: String, _ done: @escaping (URL?) -> Void) -> Bool {
        waiting[id, default: []].append(done)
        return fetching.insert(id).inserted
    }

    func arrived(_ id: String, _ url: URL?) {
        if let url { opened[id] = url }
        fetching.remove(id)
        for w in waiting.removeValue(forKey: id) ?? [] { w(url) }
    }

    /// Decode JPEGs off the main thread (ImageIO), so scrolling never waits on it.
    nonisolated static func decode(_ data: [String: Data]) -> [String: NSImage] {
        var out: [String: NSImage] = [:]
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceShouldCacheImmediately: true,
                       kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary
        for (id, d) in data {
            guard let src = CGImageSourceCreateWithData(d as CFData, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options) else { continue }
            out[id] = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
        return out
    }
}

// MARK: - Page

/// Photos page: the phone's photos and videos by date, newest first. Drag to Finder or Download
/// to copy originals; double-click (or Space) for a big view (PhotoViewer).
struct PhotosPage: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var lib: PhotosModel
    /// Photos per row: − shows more (smaller), + shows fewer (bigger), like Apple Photos.
    @AppStorage("photosColumns") private var columns = 5
    @AppStorage("photosInfo") private var showInfo = false
    private static let columnRange = 2...12
    @State private var selection: Set<String> = []
    /// mediaId of the open photo: an id, so a new photo arriving doesn't switch the one you're looking at.
    @State private var viewing: String?
    /// After closing the big view: the photo the grid selects and scrolls to.
    @State private var reveal: String?
    /// The date the grid is scrolled to (nil at the top).
    @State private var scrolledTo: String?
    @StateObject private var zoom = ZoomControl()
    /// The album grid is showing (Albums in the bar), instead of photos.
    @State private var showingAlbums = false

    private var photos: PhotosFeature { model.photos }

    var body: some View {
        let l = lib.library
        let open = viewing.flatMap { id in l.items.firstIndex { $0.mediaId == id } }
        ZStack {
            // edge to edge, under the toolbar and the albums, like Photos
            GeometryReader { g in
                if showingAlbums {
                    // edge to edge and fading under the title and the bar, like the photos
                    AlbumsGrid(lib: lib, albums: l.albums, topInset: g.safeAreaInsets.top + AlbumBar.height,
                               openVideos: { openFilter(PhotosFilter(kind: "video")) },
                               open: { openFilter(PhotosFilter(albumId: $0.albumId)) })
                        .ignoresSafeArea(.container, edges: .top)
                        .mask { HeaderFade() }
                } else {
                    PhotoGrid(items: l.items, columns: columns, lib: lib, photos: photos, selection: $selection, reveal: reveal,
                              topInset: g.safeAreaInsets.top + AlbumBar.height,
                              open: { reveal = nil; viewing = $0 }, scrolledTo: { scrolledTo = $0 }, actions: actions)
                        .ignoresSafeArea(.container, edges: .top)
                        .mask { HeaderFade() }
                }
            }
            .overlay { if !showingAlbums { overlay(l) } }
            .overlay(alignment: .top) {
                AlbumBar(filter: l.filter, showingAlbums: showingAlbums,
                         select: { f in selection = []; showingAlbums = false; photos.show(f) },
                         albums: { selection = []; showingAlbums = true })
            }
            .overlay(alignment: .bottom) { if open == nil && !showingAlbums { floatingBar(l) } }
            .accessibilityHidden(open != nil)
            if let open {
                PhotoViewer(items: l.items, index: open, lib: lib, photos: photos, actions: actions, zoom: zoom, showInfo: $showInfo,
                            show: { viewing = $0 }, close: closeViewer)
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
        }
        .animation(.easeOut(duration: 0.18), value: open == nil)
        .animation(.snappy(duration: 0.2), value: selection.isEmpty)
        .navigationTitle(open.map { day(l.items[$0]) } ?? (showingAlbums ? "Albums" : title(l)))
        .transparentToolbar()
        .navigationSubtitle(open.map { "\(time(l.items[$0])) · \(($0 + 1).formatted()) of \(l.total.formatted())" }
                            ?? (showingAlbums ? (l.albums.count == 1 ? "1 album" : "\(l.albums.count) albums") : subtitle(l)))
        .toolbar {
            if let open { viewerToolbar(l.items[open]) } else { gridToolbar(l) }
        }
        .onAppear { photos.setActive(true) }
        .onDisappear { photos.setActive(false) }
        .onChange(of: l.filter) { _, _ in selection = []; viewing = nil; reveal = nil }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .xyncDebugPhoto)) { n in
            if let i = n.object as? Int, l.items.indices.contains(i) { reveal = nil; viewing = l.items[i].mediaId }
        }
        #endif
    }

    private func closeViewer() { reveal = viewing; viewing = nil }

    private func openFilter(_ f: PhotosFilter) {
        selection = []
        showingAlbums = false
        photos.show(f)
    }

    // MARK: toolbar

    @ToolbarContentBuilder private func gridToolbar(_ l: PhotosLibrary) -> some ToolbarContent {
        if (l.filter.albumId != nil || l.filter.kind == "video") && !showingAlbums {
            ToolbarItem(placement: .navigation) {
                Button { selection = []; showingAlbums = true } label: { Label("Albums", systemImage: "chevron.left") }
                    .help("Back to all albums")
            }
        }
        if !showingAlbums {
            ToolbarItem {
                HStack(spacing: 0) {
                    zoomButton("minus", "Smaller photos, more in each row", disabled: columns >= Self.columnRange.upperBound) { columns += 1 }
                    Divider().frame(height: 18)
                    zoomButton("plus", "Bigger photos, fewer in each row", disabled: columns <= Self.columnRange.lowerBound) { columns -= 1 }
                }
            }
            if #available(macOS 26.0, *) { ToolbarSpacer(.fixed) } // its own glass capsule, apart from the other buttons
        }
        ToolbarItem {
            Button { lib.clearMissing(); photos.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                .help("Reload from the phone").disabled(l.loading)
        }
    }

    @ToolbarContentBuilder private func viewerToolbar(_ item: MediaItem) -> some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button(action: closeViewer) { Label("Back", systemImage: "chevron.left") }.help("Back to all photos (Esc)")
        }
        if !item.video {
            ToolbarItem {
                HStack(spacing: 0) {
                    zoomButton("minus", "Zoom out", disabled: zoom.level <= ZoomControl.range.lowerBound) { zoom.step(1 / 1.5) }
                    Divider().frame(height: 18)
                    zoomButton("plus", "Zoom in", disabled: zoom.level >= ZoomControl.range.upperBound) { zoom.step(1.5) }
                }
            }
            if #available(macOS 26.0, *) { ToolbarSpacer(.fixed) }
        }
        ToolbarItemGroup {
            Button { actions.open(item) } label: { Label("Open", systemImage: "arrow.up.forward.app") }
                .help(item.video ? "Open in QuickTime Player" : "Open the original in Preview")
            Button { actions.copyTo([item.mediaId]) } label: { Label("Copy to…", systemImage: "folder.badge.plus") }
                .help("Choose a folder on this Mac to copy it into")
            Button { actions.download([item.mediaId]) } label: { Label("Download", systemImage: "arrow.down.circle") }
                .help("Copy the original to Downloads → Xync")
        }
        if #available(macOS 26.0, *) { ToolbarSpacer(.fixed) }
        ToolbarItem {
            Button { withAnimation(.easeOut(duration: 0.2)) { showInfo.toggle() } } label: { Label("Info", systemImage: showInfo ? "info.circle.fill" : "info.circle") }
                .help("Show or hide details (I)")
        }
    }

    private func zoomButton(_ symbol: String, _ help: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium)).frame(width: 36, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help).disabled(disabled)
    }

    private var actions: PhotoActions { PhotoActions(photos: photos, lib: lib, model: model) }

    private func title(_ l: PhotosLibrary) -> String {
        if l.filter.kind == "video" { return "Videos" }
        if let a = l.filter.albumId { return l.albums.first { $0.albumId == a }?.name ?? "Photos" }
        return "Recents"
    }

    private func subtitle(_ l: PhotosLibrary) -> String {
        guard l.loaded, l.error == nil else { return "" }
        return scrolledTo ?? countText(l)
    }

    private func day(_ i: MediaItem) -> String {
        Date(timeIntervalSince1970: Double(i.taken) / 1000).formatted(.dateTime.day().month(.wide).year())
    }
    private func time(_ i: MediaItem) -> String {
        Date(timeIntervalSince1970: Double(i.taken) / 1000).formatted(date: .omitted, time: .shortened)
    }

    /// What's going on (copying, problems) and what can be done with the selected photos, floating over the grid.
    private func floatingBar(_ l: PhotosLibrary) -> some View {
        VStack(spacing: 8) {
            if let n = lib.notice {
                pill { Label(n, systemImage: "exclamationmark.triangle.fill").lineLimit(1) }
            }
            if l.limited {
                pill { Label("Xync sees only the photos you picked on the phone", systemImage: "exclamationmark.circle").foregroundStyle(.orange) }
            }
            if l.activePulls > 0 {
                let t = model.state.transfers.filter { !$0.outgoing && !$0.finished }
                let total = t.reduce(Int64(0)) { $0 + $1.size }
                pill {
                    if total > 0 { ProgressView(value: Double(t.reduce(Int64(0)) { $0 + $1.transferred }), total: Double(total)).frame(width: 110) }
                    else { ProgressView().controlSize(.small) }
                    Text("Copying from phone…")
                }
            }
            if !selection.isEmpty {
                let bytes = l.items.reduce(Int64(0)) { selection.contains($1.mediaId) ? $0 + $1.size : $0 }
                pill {
                    Text("\(selection.count.formatted()) selected").fontWeight(.semibold)
                    Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)).foregroundStyle(.secondary)
                    Divider().frame(height: 18)
                    Button { actions.copyTo(Array(selection)) } label: { Label("Copy to…", systemImage: "folder.badge.plus") }
                        .buttonStyle(.plain).help("Choose a folder on this Mac to copy them into")
                    Button { actions.download(Array(selection)) } label: { Label("Download", systemImage: "arrow.down.circle.fill") }
                        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).help("Copy them to Downloads → Xync on this Mac")
                    Button { selection = [] } label: { Image(systemName: "xmark").font(.caption.weight(.bold)).frame(width: 20, height: 20).contentShape(Rectangle()) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Deselect all").accessibilityLabel("Deselect all")
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.bottom, 14)
    }

    private func pill<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 12, content: content)
            .font(.callout)
            .padding(.horizontal, 16).frame(height: 44)
            .liquidGlass(in: Capsule())
    }

    private func countText(_ l: PhotosLibrary) -> String {
        let n = l.total.formatted()
        switch l.filter.kind {
        case "video": return l.total == 1 ? "1 video" : "\(n) videos"
        default: return l.total == 1 ? "1 item" : "\(n) photos and videos"
        }
    }

    @ViewBuilder private func overlay(_ l: PhotosLibrary) -> some View {
        if let e = l.error, l.items.isEmpty || e == "permission_denied" {
            VStack(spacing: 10) {
                Image(systemName: e == "permission_denied" ? "lock.shield" : e == "offline" ? "iphone.slash" : "exclamationmark.triangle")
                    .font(.system(size: 34)).foregroundStyle(.secondary)
                Text(message(e)).multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 400)
                if e != "offline" { Button("Try Again") { photos.refresh() } }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.background)
        } else if l.items.isEmpty && (l.loading || !l.loaded) {
            ProgressView()
        } else if l.items.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "photo.on.rectangle").font(.system(size: 34)).foregroundStyle(.tertiary)
                Text(l.filter.kind == "video" ? "No videos on the phone." : "Nothing here yet.").foregroundStyle(.secondary)
            }
            .allowsHitTesting(false)
        }
    }

    private func message(_ code: String) -> String {
        switch code {
        case "permission_denied": return "Your phone hasn't let Xync see its photos yet. On the phone, open Xync → Finish setup → Photos on your Mac."
        case "offline": return "Connect your phone to see its photos and videos."
        case "timeout": return "The phone didn't answer."
        default: return "The phone couldn't list its photos."
        }
    }
}

#if DEBUG
extension Notification.Name {
    static let xyncDebugPhoto = Notification.Name("xyncDebugPhoto")
}
#endif

/// Copy / open actions shared by the grid, its menu and the big view.
@MainActor
struct PhotoActions {
    let photos: PhotosFeature
    let lib: PhotosModel
    let model: AppModel

    private func fail(_ e: Error) {
        let msg = e.localizedDescription
        DispatchQueue.main.async {
            lib.notice = msg
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { if lib.notice == msg { lib.notice = nil } }
        }
    }

    /// To ~/Downloads/Xync, then show them in Finder.
    func download(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        photos.download(ids) { r in
            switch r {
            case .success(let urls): DispatchQueue.main.async { if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) } }
            case .failure(let e): fail(e)
            }
        }
    }

    func copyTo(_ ids: [String]) {
        let owner = photos.selection
        guard !ids.isEmpty else { return }
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = "Copy Here"
        panel.message = "Choose where to copy \(ids.count == 1 ? "this item" : "\(ids.count) items") on this Mac"
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        photos.pull(ids, into: dir, selection: owner) { r in
            switch r {
            case .success(let urls): DispatchQueue.main.async { if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) } }
            case .failure(let e): fail(e)
            }
        }
    }

    /// The original in a temporary folder, copied from the phone once per session (nil if that failed).
    func original(_ item: MediaItem, _ done: @escaping (URL?) -> Void) {
        if let u = lib.openedFile(item.mediaId) { done(u); return }
        guard lib.wait(for: item.mediaId, done) else { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Xync Photos/\(UUID().uuidString)")
        let generation = lib.generation
        photos.pull([item.mediaId], into: dir) { r in
            if case .failure(let e) = r { DispatchQueue.main.async { MainActor.assumeIsolated { fail(e) } } }
            DispatchQueue.main.async { MainActor.assumeIsolated { guard generation == lib.generation else { return }; lib.arrived(item.mediaId, (try? r.get())?.first) } }
        }
    }

    /// Open the original in its Mac app (Preview, QuickTime…).
    func open(_ item: MediaItem) { original(item) { if let u = $0 { ReceivedMedia.openOrReveal(u) } } }
}

// MARK: - Album chips

/// Photos melt into the page around the album buttons and are gone behind the title, like rows under the search field in
/// Messages. (macOS 26 does this by itself for SwiftUI lists only, not for the AppKit grid.) Starts under the toolbar.
/// Every album as a cover with its name and count, like Albums in Photos. Clicking one opens it.
private struct AlbumsGrid: View {
    @ObservedObject var lib: PhotosModel
    let albums: [MediaAlbum]
    let topInset: CGFloat
    let openVideos: () -> Void
    let open: (MediaAlbum) -> Void

    var body: some View {
        ScrollView {
            if albums.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "rectangle.stack").font(.system(size: 34)).foregroundStyle(.secondary)
                    Text("No Albums").font(.headline)
                }
                .frame(maxWidth: .infinity).padding(.top, 120)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 240), spacing: 18, alignment: .top)], spacing: 22) {
                    AlbumCard(lib: lib, name: "Videos", count: nil, coverId: nil, symbol: "video", action: openVideos)
                    ForEach(albums, id: \.albumId) { a in
                        AlbumCard(lib: lib, name: a.name, count: a.count, coverId: a.coverId) { open(a) }
                    }
                }
                .padding(.horizontal, 20).padding(.top, topInset + 8).padding(.bottom, 24)
            }
        }
        .onAppear { requestCovers() }
        .onChange(of: albums.map(\.coverId)) { _, _ in requestCovers() }
    }

    private func requestCovers() {
        AppModel.shared.photos.requestThumbs(albums.map(\.coverId).filter { lib.covers[$0] == nil })
    }
}

private struct AlbumCard: View {
    @ObservedObject var lib: PhotosModel
    let name: String
    let count: Int?
    let coverId: String?
    var symbol = "photo.on.rectangle"
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Color.primary.opacity(0.08)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        if let coverId, let img = lib.covers[coverId] {
                            Image(nsImage: img).resizable().scaledToFill()
                        } else {
                            Image(systemName: symbol).font(.system(size: 30)).foregroundStyle(.secondary)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                    .brightness(hover ? 0.04 : 0)
                    .shadow(color: .black.opacity(hover ? 0.25 : 0.12), radius: hover ? 10 : 4, y: hover ? 5 : 2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(count.map { $0.formatted() } ?? "All videos").font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusEffectDisabled()
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.15), value: hover)
        .help(count.map { "\(name): \($0.formatted()) items" } ?? name)
    }
}

private struct HeaderFade: View {
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.12), location: 0.25),
                                   .init(color: .black.opacity(0.75), location: 0.75), .init(color: .black, location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: AlbumBar.height + 6)
            Color.black
        }
    }
}

private struct AlbumBar: View {
    static let height: CGFloat = 46
    let filter: PhotosFilter
    let showingAlbums: Bool
    let select: (PhotosFilter) -> Void
    let albums: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            chip("Recents", count: nil, on: !showingAlbums && filter == PhotosFilter()) { select(PhotosFilter()) }
            chip("Albums", count: nil, on: showingAlbums || filter != PhotosFilter(), action: albums)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: Self.height)
    }

    /// Selected = the opposite of the page (white in dark mode), so it reads on any photo.
    private func chip(_ title: String, count: Int?, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).fontWeight(.medium).lineLimit(1)
            .font(.system(size: 13))
            .foregroundStyle(on ? Color.white : .primary)
            .padding(.horizontal, 13).frame(height: 30)
            .background { if on { Capsule().fill(Color.accentColor) } }   // selected: the accent blue, in light and dark
            .contentShape(Capsule())
            .modifier(ChipGlass(on: on))
        }
        .buttonStyle(.plain).focusEffectDisabled()
        .help(count.map { "\(title): \($0.formatted()) items" } ?? title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private struct ChipGlass: ViewModifier {
        let on: Bool
        func body(content: Content) -> some View { if on { content } else { content.liquidGlass(in: Capsule(), interactive: true) } }
    }
}

func formatDuration(_ ms: Int64) -> String {
    let s = Int((Double(ms) / 1000).rounded())
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

// MARK: - The grid (AppKit: multi-select, rubber band, keyboard, file promises for dragging out)

private struct PhotoGrid: NSViewRepresentable {
    let items: [MediaItem]
    let columns: Int
    let lib: PhotosModel
    let photos: PhotosFeature
    @Binding var selection: Set<String>
    let reveal: String?
    /// The toolbar and the albums, which the grid scrolls under.
    let topInset: CGFloat
    let open: (String) -> Void
    let scrolledTo: (String?) -> Void
    let actions: PhotoActions

    func makeCoordinator() -> Coordinator { Coordinator(lib: lib) }

    func makeNSView(context: Context) -> NSScrollView {
        let layout = SquareLayout()
        let cv = GridView()
        cv.collectionViewLayout = layout
        cv.isSelectable = true
        cv.allowsMultipleSelection = true
        cv.backgroundColors = [.clear]
        cv.register(PhotoCell.self, forItemWithIdentifier: PhotoCell.id)
        cv.register(DateHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: DateHeader.id)
        cv.dataSource = context.coordinator
        cv.delegate = context.coordinator
        cv.setDraggingSourceOperationMask(.copy, forLocal: false)
        cv.setDraggingSourceOperationMask([], forLocal: true)
        cv.menu = context.coordinator.menu
        cv.coordinator = context.coordinator
        context.coordinator.view = cv
        let scroll = NSScrollView()
        scroll.documentView = cv
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        context.coordinator.inset(scroll, topInset)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.scrolled),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) { context.coordinator.update(self) }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate, NSFilePromiseProviderDelegate, NSMenuDelegate {
        weak var view: GridView?
        private let lib: PhotosModel
        private var parent: PhotoGrid?
        private(set) var items: [MediaItem] = []
        private var sections: [DateSection] = []
        private var sub: AnyCancellable?
        private var pageSelection: Set<String> = []
        private var revealed: String?
        private var topTitle: String?
        /// At 2–3 photos per row the small thumbnails look soft: use the big-view pictures.
        private var sharp: Bool { (parent?.columns ?? 5) <= 3 }
        lazy var menu: NSMenu = { let m = NSMenu(); m.delegate = self; return m }()
        nonisolated let promiseQueue: OperationQueue = {
            let q = OperationQueue()
            q.qualityOfService = .userInitiated
            q.maxConcurrentOperationCount = 4
            return q
        }()

        init(lib: PhotosModel) {
            self.lib = lib
            super.init()
            sub = lib.thumbsArrived.sink { [weak self] ids in self?.refresh(ids) }
        }

        /// Room above for the toolbar and albums, below for the floating bar.
        func inset(_ scroll: NSScrollView, _ top: CGFloat) {
            guard scroll.contentInsets.top != top || scroll.contentInsets.bottom != 64 else { return }
            let atTop = scroll.contentView.bounds.minY <= -scroll.contentInsets.top + 1
            scroll.contentInsets = NSEdgeInsets(top: top, left: 0, bottom: 64, right: 0)
            if atTop { toTop(scroll) }
        }

        private func toTop(_ scroll: NSScrollView) {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: -scroll.contentInsets.top))
            scroll.reflectScrolledClipView(scroll.contentView)
        }

        /// How far the photos have moved up under the bars (0 at the top).
        private var offset: CGFloat {
            guard let scroll = view?.enclosingScrollView else { return 0 }
            return scroll.contentView.bounds.minY + scroll.contentInsets.top
        }

        func update(_ p: PhotoGrid) {
            parent = p
            guard let cv = view else { return }
            if let scroll = cv.enclosingScrollView { inset(scroll, p.topInset) }
            if let l = cv.collectionViewLayout as? SquareLayout, l.columns != p.columns {
                // keep the photo in the middle of the window in place (unless we're at the very top)
                let seen = cv.visibleRect
                let anchor = offset <= 1 ? nil
                    : cv.indexPathForItem(at: NSPoint(x: seen.midX, y: seen.midY)) ?? cv.indexPathsForVisibleItems().min()
                l.columns = p.columns; l.invalidateLayout()
                if let anchor {
                    cv.layoutSubtreeIfNeeded()
                    cv.scrollToItems(at: [anchor], scrollPosition: .centeredVertically)
                }
                if sharp { for case let cell as PhotoCell in cv.visibleItems() { load(cell) } }
            }
            if p.items != items {
                let old = items, before = sections
                items = p.items
                sections = DateSection.group(items)
                let n = before.count
                if n > 0, items.count > old.count, Array(items.prefix(old.count)) == old, sections.count >= n,
                   Array(sections.prefix(n - 1)) == Array(before.prefix(n - 1)), sections[n - 1].title == before[n - 1].title {
                    // the next page: the last date grows, then new dates follow
                    let added = Set((before[n - 1].range.count..<sections[n - 1].range.count).map { IndexPath(item: $0, section: n - 1) })
                    let newSections = IndexSet(integersIn: n..<sections.count)
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0
                        cv.performBatchUpdates {
                            if !added.isEmpty { cv.insertItems(at: added) }
                            if !newSections.isEmpty { cv.insertSections(newSections) }
                        }
                    }
                } else {
                    let keep = Set(cv.selectionIndexPaths.compactMap { ip in
                        before.indices.contains(ip.section) && ip.item < before[ip.section].range.count
                            ? old[before[ip.section].range.lowerBound + ip.item].mediaId : nil })
                    cv.reloadData()
                    if old.first?.mediaId != items.first?.mediaId && keep.isEmpty, let scroll = cv.enclosingScrollView { toTop(scroll) }
                    select(keep)
                }
                DispatchQueue.main.async { [weak self] in self?.scrolled() }
            }
            // the page cleared the selection (filter changed, or the bar's ✕)
            if p.selection.isEmpty && !pageSelection.isEmpty { cv.deselectAll(nil) }
            pageSelection = p.selection
            // back from the big view: select the photo it was on, and bring it into view
            if p.reveal != revealed {
                revealed = p.reveal
                if let id = p.reveal, let ip = path(id) {
                    select([id])
                    if !cv.visibleRect.contains(cv.layoutAttributesForItem(at: ip)?.frame ?? .zero) {
                        cv.scrollToItems(at: [ip], scrollPosition: .centeredVertically)
                    }
                    DispatchQueue.main.async { cv.window?.makeFirstResponder(cv) }
                }
            }
        }

        private func item(_ ip: IndexPath) -> MediaItem? {
            guard sections.indices.contains(ip.section), ip.item < sections[ip.section].range.count else { return nil }
            return items[sections[ip.section].range.lowerBound + ip.item]
        }

        private func path(_ id: String) -> IndexPath? {
            guard let i = items.firstIndex(where: { $0.mediaId == id }), let s = sections.firstIndex(where: { $0.range.contains(i) }) else { return nil }
            return IndexPath(item: i - sections[s].range.lowerBound, section: s)
        }

        /// Tell the page which date is at the top, for the window's subtitle.
        @objc func scrolled() {
            guard let cv = view, let layout = cv.collectionViewLayout else { return }
            let y = offset
            var title: String?
            if y > 12, !sections.isEmpty {
                var lo = 0, hi = sections.count - 1 // last header at or above the top edge
                while lo < hi {
                    let mid = (lo + hi + 1) / 2
                    let f = layout.layoutAttributesForSupplementaryView(ofKind: NSCollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: mid))?.frame
                    if let f, f.minY <= y + 8 { lo = mid } else { hi = mid - 1 }
                }
                title = sections[lo].title
            }
            guard title != topTitle else { return }
            topTitle = title
            DispatchQueue.main.async { [weak self] in self?.parent?.scrolledTo(title) }
        }

        private func selectedIds() -> Set<String> {
            Set(view?.selectionIndexPaths.compactMap { item($0)?.mediaId } ?? [])
        }

        private func select(_ ids: Set<String>) {
            guard let cv = view else { return }
            cv.selectionIndexPaths = Set(ids.compactMap(path))
            selectionChanged()
        }

        func selectionChanged() {
            let ids = selectedIds()
            if parent?.selection != ids { DispatchQueue.main.async { [weak self] in self?.parent?.selection = ids } }
        }

        private func refresh(_ ids: Set<String>) {
            guard let cv = view else { return }
            // Every visible cell: ones whose request was dropped from a full queue (fast scrolling) ask again here.
            for case let cell as PhotoCell in cv.visibleItems() {
                if ids.contains(cell.mediaId) { load(cell, fade: true) } else { ask(cell.mediaId) }
            }
        }

        private func load(_ cell: PhotoCell, fade: Bool = false) {
            let id = cell.mediaId
            cell.show((sharp ? lib.sharp(id) : nil) ?? lib.gridThumb(id), missing: lib.missing.contains(id), fade: fade)
            ask(id)
        }

        /// Request what this cell still lacks (the feature ignores ids already on their way).
        private func ask(_ id: String) {
            guard !lib.missing.contains(id) else { return }
            if lib.gridThumb(id) == nil { parent?.photos.requestThumbs([id]) }
            if sharp && lib.sharp(id) == nil { parent?.photos.requestThumbs([id], large: true) }
        }

        // MARK: data

        func numberOfSections(in collectionView: NSCollectionView) -> Int { sections.count }
        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { sections[section].range.count }

        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let cell = collectionView.makeItem(withIdentifier: PhotoCell.id, for: indexPath) as! PhotoCell
            guard let item = item(indexPath) else { return cell }
            cell.configure(item)
            load(cell)
            if sections[indexPath.section].range.lowerBound + indexPath.item >= items.count - 90 { parent?.photos.loadMore() }
            return cell
        }

        func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
                            at indexPath: IndexPath) -> NSView {
            let v = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: DateHeader.id, for: indexPath)
            if let h = v as? DateHeader, sections.indices.contains(indexPath.section) { h.title.stringValue = sections[indexPath.section].title }
            return v
        }

        func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { selectionChanged() }
        func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { selectionChanged() }

        func open(_ ip: IndexPath) { if let i = item(ip) { parent?.open(i.mediaId) } }

        // MARK: menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            let sel = selectedItems()
            guard !sel.isEmpty else { return }
            if sel.count == 1 {
                add(menu, "Show", #selector(showItem))
                add(menu, sel[0].video ? "Play on This Mac" : "Open on This Mac", #selector(openItem))
                menu.addItem(.separator())
            }
            add(menu, sel.count == 1 ? "Download" : "Download \(sel.count) Items", #selector(downloadItems))
            add(menu, "Copy to…", #selector(copyItems))
        }

        private func selectedItems() -> [MediaItem] {
            (view?.selectionIndexPaths ?? []).sorted().compactMap { item($0) }
        }

        private func add(_ menu: NSMenu, _ title: String, _ action: Selector) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            menu.addItem(i)
        }

        @objc private func showItem() { if let ip = view?.selectionIndexPaths.min() { open(ip) } }
        @objc private func openItem() { if let i = selectedItems().first { parent?.actions.open(i) } }
        @objc private func downloadItems() { parent?.actions.download(selectedItems().map(\.mediaId)) }
        @objc private func copyItems() { parent?.actions.copyTo(selectedItems().map(\.mediaId)) }

        // MARK: drag out: a file promise per item, fulfilled by pulling the original

        func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool { true }

        func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
            guard let item = item(indexPath), let photos = parent?.photos else { return nil }
            let type = UTType(mimeType: item.mime) ?? UTType(filenameExtension: (item.name as NSString).pathExtension) ?? (item.video ? .movie : .image)
            let p = NSFilePromiseProvider(fileType: type.identifier, delegate: self)
            p.userInfo = PromisedPhoto(item: item, photos: photos)
            return p
        }

        nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
            FilesFeature.sanitize((filePromiseProvider.userInfo as? PromisedPhoto)?.item.name ?? "photo")
        }

        nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                                             completionHandler: @escaping ((any Error)?) -> Void) {
            guard let p = filePromiseProvider.userInfo as? PromisedPhoto else { completionHandler(CocoaError(.fileWriteUnknown)); return }
            // Finder waits; the copy shows as "Copying from phone…" under the grid meanwhile.
            p.photos.pull([p.item.mediaId], into: url.deletingLastPathComponent(), selection: p.selection) { r in
                if case .failure(let e) = r { completionHandler(e) } else { completionHandler(nil) }
            }
        }

        nonisolated func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { promiseQueue }
    }
}

private final class PromisedPhoto: NSObject {
    let item: MediaItem
    let photos: PhotosFeature
    let selection: UUID?
    init(item: MediaItem, photos: PhotosFeature) { self.selection = photos.selection; self.item = item; self.photos = photos }
}

/// A run of photos under one heading: Last 7 Days, then a month. (Single days would leave mostly empty rows.)
private struct DateSection: Equatable {
    let title: String
    var range: Range<Int>

    /// `items` are newest first, so each heading is one run.
    static func group(_ items: [MediaItem]) -> [DateSection] {
        let cal = Calendar.current
        let week = cal.date(byAdding: .day, value: -6, to: cal.startOfDay(for: Date())) ?? Date()
        var out: [DateSection] = []
        var monthStart = Date.distantFuture // of the last heading, if it is a month
        for (i, item) in items.enumerated() {
            let d = Date(timeIntervalSince1970: Double(item.taken) / 1000)
            let title: String
            if d >= week { title = "Last 7 Days" }
            else if d >= monthStart, let last = out.last { title = last.title }
            else {
                monthStart = cal.dateInterval(of: .month, for: d)?.start ?? d
                title = d.formatted(.dateTime.month(.wide).year())
            }
            if out.last?.title == title { out[out.count - 1].range = out[out.count - 1].range.lowerBound..<(i + 1) }
            else { out.append(DateSection(title: title, range: i..<(i + 1))) }
        }
        return out
    }
}

private final class DateHeader: NSView, NSCollectionViewSectionHeaderView {
    static let id = NSUserInterfaceItemIdentifier("date")
    let title = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        title.font = .systemFont(ofSize: 17, weight: .bold)
        title.translatesAutoresizingMaskIntoConstraints = false
        addSubview(title)
        NSLayoutConstraint.activate([title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
                                     title.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)])
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// Space / Return opens the big view; double-click too; a right-click selects the item under it.
final class GridView: NSCollectionView {
    fileprivate weak var coordinator: PhotoGrid.Coordinator?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 || event.keyCode == 36, let ip = selectionIndexPaths.min() { coordinator?.open(ip); return }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if event.clickCount == 2, let ip = indexPathForItem(at: convert(event.locationInWindow, from: nil)) { coordinator?.open(ip) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        if let ip = indexPathForItem(at: convert(event.locationInWindow, from: nil)), !selectionIndexPaths.contains(ip) {
            selectionIndexPaths = [ip]
            coordinator?.selectionChanged()
        }
        return selectionIndexPaths.isEmpty ? nil : super.menu(for: event)
    }
}

/// Square tiles, `columns` to a row, edge to edge with a hairline gap, like Photos.
private final class SquareLayout: NSCollectionViewFlowLayout {
    var columns = 5
    private var lastWidth: CGFloat = 0

    override init() {
        super.init()
        minimumInteritemSpacing = 2
        minimumLineSpacing = 2
        sectionInset = NSEdgeInsets(top: 0, left: 0, bottom: 8, right: 0)
        headerReferenceSize = NSSize(width: 100, height: 42)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func prepare() {
        if let w = collectionView?.enclosingScrollView?.contentView.bounds.width ?? collectionView?.bounds.width, w > 0 {
            lastWidth = w
            let usable = w - sectionInset.left - sectionInset.right
            let cols = CGFloat(max(1, columns))
            let scale = collectionView?.window?.backingScaleFactor ?? 2 // whole pixels, no strip left over at the right edge
            let side = floor((usable - minimumInteritemSpacing * (cols - 1)) / cols * scale) / scale
            itemSize = NSSize(width: side, height: side)
        }
        super.prepare()
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool { newBounds.width != lastWidth }
}

private final class PhotoCell: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("photo")
    private(set) var mediaId = ""
    private let image = CALayer()
    private let shade = CAGradientLayer()
    private let badge = NSTextField(labelWithString: "")
    private let videoIcon = NSImageView()
    private let placeholder = NSImageView()
    private let check = NSImageView()

    override func loadView() {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.masksToBounds = true
        v.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        image.contentsGravity = .resizeAspectFill
        image.masksToBounds = true
        v.layer?.addSublayer(image)
        shade.colors = [NSColor.clear.cgColor, NSColor.black.withAlphaComponent(0.55).cgColor]
        shade.startPoint = CGPoint(x: 0.5, y: 0.6); shade.endPoint = CGPoint(x: 0.5, y: 0) // layer y grows upward
        v.layer?.addSublayer(shade)
        placeholder.image = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
        placeholder.contentTintColor = .tertiaryLabelColor
        badge.font = .systemFont(ofSize: 11, weight: .semibold)
        badge.textColor = .white
        videoIcon.image = NSImage(systemSymbolName: "video.fill", accessibilityDescription: "Video")
        videoIcon.contentTintColor = .white
        check.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Selected")
        check.contentTintColor = .controlAccentColor
        check.symbolConfiguration = .init(pointSize: 18, weight: .bold).applying(.init(paletteColors: [.white, .controlAccentColor]))
        for s in [placeholder, badge, videoIcon, check] as [NSView] {
            s.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(s)
        }
        NSLayoutConstraint.activate([
            placeholder.centerXAnchor.constraint(equalTo: v.centerXAnchor), placeholder.centerYAnchor.constraint(equalTo: v.centerYAnchor),
            badge.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -6), badge.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -4),
            videoIcon.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 6), videoIcon.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            check.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -5), check.topAnchor.constraint(equalTo: v.topAnchor, constant: 5),
        ])
        view = v
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        image.frame = view.bounds
        shade.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: min(34, view.bounds.height))
        CATransaction.commit()
    }

    func configure(_ item: MediaItem) {
        mediaId = item.mediaId
        let video = item.video
        badge.stringValue = video ? item.durationMs.map(formatDuration) ?? "" : ""
        badge.isHidden = !video
        videoIcon.isHidden = !video
        shade.isHidden = !video
        view.toolTip = item.name
        updateSelection()
    }

    func show(_ img: NSImage?, missing: Bool, fade: Bool = false) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if fade && image.contents == nil && img != nil {
            let t = CATransition(); t.type = .fade; t.duration = 0.2
            image.add(t, forKey: "fade")
        }
        image.contents = img
        CATransaction.commit()
        placeholder.isHidden = img != nil
        placeholder.image = NSImage(systemSymbolName: missing ? "exclamationmark.triangle" : "photo", accessibilityDescription: nil)
    }

    override var isSelected: Bool { didSet { updateSelection() } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { updateSelection() } }

    private func updateSelection() {
        let on = isSelected || highlightState == .forSelection
        check.isHidden = !on
        view.layer?.borderWidth = on ? 3 : 0
        view.layer?.borderColor = NSColor.controlAccentColor.cgColor
        image.opacity = on ? 0.82 : 1
    }
}

/// A phone-supplied extension alone never authorizes launching a downloaded file.
enum ReceivedMedia {
    @MainActor static func openOrReveal(_ url: URL) {
        Task {
            if await verified(url) { NSWorkspace.shared.open(url) }
            else { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }

    private static func verified(_ url: URL) async -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return false }
        if [.jpeg, .png, .heic, .gif, .tiff, .webP].contains(type),
           let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let actual = CGImageSourceGetType(source) {
            return actual as String == type.identifier && CGImageSourceGetCount(source) > 0
        }
        guard type == .mpeg4Movie || type == .quickTimeMovie else { return false }
        let asset = AVURLAsset(url: url)
        return (try? await asset.loadTracks(withMediaType: .video))?.isEmpty == false
    }
}
