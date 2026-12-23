import Foundation

/// Which part of the library is shown: one album and/or only videos (nil = everything).
public struct PhotosFilter: Equatable, Hashable, Sendable {
    public var albumId: String?
    public var kind: String?
    public init(albumId: String? = nil, kind: String? = nil) { self.albumId = albumId; self.kind = kind }
}

/// What the Photos page shows. Kept out of XyncState: a library can hold tens of thousands of items.
public struct PhotosLibrary: Equatable, Sendable {
    public var filter = PhotosFilter()
    /// Loaded so far, newest first (more arrive with `loadMore`).
    public var items: [MediaItem] = []
    /// How many items match the filter on the phone.
    public var total = 0
    public var hasMore = false
    public var loaded = false
    public var loading = false
    /// "permission_denied", "failed", "timeout" or "offline".
    public var error: String?
    /// The user let Xync see only some photos (Android 14+).
    public var limited = false
    public var albums: [MediaAlbum] = []
    /// Pulls (phone → Mac) still running.
    public var activePulls = 0

    public init() {}
}

/// Photos & videos on the phone (PROTOCOL.md §6.12): pages of items, albums, thumbnails (batched,
/// newest requests first), and pulls of originals through FilesFeature (§6.5), so they resume like any transfer.
public final class PhotosFeature: XyncFeature {
    static let pageSize = 300
    static let gridBatch = 24, largeBatch = 2
    /// Enough for a full window: 12 per row, or big tiles at 2–3 per row.
    static let maxQueuedGrid = 200, maxQueuedLarge = 18

    private final class Pull {
        let dir: URL
        var expected: Int?
        var remaining: ArraySlice<String>
        var batchStart = 0
        var batchSize = 0
        var saved: [URL] = []
        var failed = 0
        let completion: (Result<[URL], Error>) -> Void
        init(dir: URL, ids: [String], completion: @escaping (Result<[URL], Error>) -> Void) {
            self.dir = dir
            self.remaining = ids[...]
            self.completion = completion
        }
    }
    private struct ListRequest { let id: String; let offset: Int; let reload: Bool }

    private weak var server: XyncServer?
    private let files: FilesFeature
    private var lib = PhotosLibrary()
    private var listRequest: ListRequest?
    private var reloadBuffer: [MediaItem] = []
    private var reloadTarget = 0
    private var albumsRequest: String?
    private var active = false
    private var stale = false

    // Thumbnails: "g:<id>" / "l:<id>" keys of queued or in-flight ids.
    private var asked: Set<String> = []
    private var queue: [Bool: [String]] = [false: [], true: []]
    private var inFlight: [String: (large: Bool, ids: [String])] = [:]
    private var missing: Set<String> = []
    private var pumpScheduled = false

    private var pulls: [String: Pull] = [:]

    /// Called on the server queue.
    public var onLibrary: ((PhotosLibrary) -> Void)?
    /// Thumbnails arrived (mediaId → JPEG). Called on the server queue.
    public var onThumbs: ((_ thumbs: [String: Data], _ large: Bool) -> Void)?
    /// These have no picture on the phone (show a placeholder). Called on the server queue.
    public var onMissing: ((_ ids: [String]) -> Void)?

    public init(files: FilesFeature) { self.files = files }

    public func selectionChanged() {
        for p in pulls.values { p.completion(.failure(PullError.phone("offline"))) }
        pulls = [:]
        lib = PhotosLibrary()
        listRequest = nil
        reloadBuffer = []
        reloadTarget = 0
        albumsRequest = nil
        active = false
        stale = false
        asked = []
        queue = [false: [], true: []]
        inFlight = [:]
        missing = []
        publish()
    }

    public func attach(to server: XyncServer) {
        self.server = server
        files.addPullHandler(.init(destination: { [weak self] pullId, relPath in self?.destination(pullId, relPath) },
                                   finished: { [weak self] pullId, saved in self?.pullFileFinished(pullId, saved) }))
    }

    // MARK: UI (any thread)

    /// The Photos page appeared (true) or went away. While it's shown, phone changes reload it.
    public func setActive(_ on: Bool) {
        server?.forSelection { [self] in
            active = on
            guard on else { return }
            if !lib.loaded || stale || lib.error != nil { stale = false; reload(); requestAlbums() }
        }
    }

    /// Show an album and/or only videos, from the newest item.
    public func show(_ filter: PhotosFilter) {
        server?.forSelection { [self] in
            guard filter != lib.filter || !lib.loaded else { return }
            lib.filter = filter
            lib.items = []; lib.total = 0; lib.hasMore = false; lib.loaded = false
            request(offset: 0, limit: Self.pageSize, reload: false)
        }
    }

    /// The next page, when the grid scrolls near the end.
    public func loadMore() {
        server?.forSelection { [self] in
            guard lib.hasMore, listRequest == nil, lib.error == nil else { return }
            request(offset: lib.items.count, limit: Self.pageSize, reload: false)
        }
    }

    /// Reload what's shown (as many items as are loaded now), and the albums.
    public func refresh() { server?.forSelection { [self] in missing = []; reload(); requestAlbums() } }

    /// Fetch thumbnails. The most recently asked are fetched first; older queued ones are dropped
    /// (a cell that scrolled away asks again when it comes back).
    public func requestThumbs(_ ids: [String], large: Bool = false) {
        server?.forSelection { [self] in
            let p = large ? "l:" : "g:"
            for id in ids where !missing.contains(id) && asked.insert(p + id).inserted { queue[large, default: []].append(id) }
            let cap = large ? Self.maxQueuedLarge : Self.maxQueuedGrid
            if let q = queue[large], q.count > cap {
                for id in q.prefix(q.count - cap) { asked.remove(p + id) }
                queue[large] = Array(q.suffix(cap))
            }
            schedulePump()
        }
    }

    /// Copy originals into `dir` (free names). `completion` gets the saved files, on any thread.
    public var selection: UUID? { server?.displayedSelection }

    public func pull(_ ids: [String], into dir: URL, selection: UUID? = nil, completion: @escaping (Result<[URL], Error>) -> Void = { _ in }) {
        server?.forSelection(selection, otherwise: { completion(.failure(PullError.phone("offline"))) }) { [self] in
            guard !ids.isEmpty else { completion(.success([])); return }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var unique = Set<String>()
            requestBatch(Pull(dir: dir, ids: ids.filter { unique.insert($0).inserted }, completion: completion))
        }
    }

    // A selection can exceed the protocol's 500 IDs per request. Keep only one batch
    // in flight and finish the original completion once, on the same phone selection.
    private func requestBatch(_ pull: Pull) {
        guard let server, let phone = server.selectedConnected else {
            lib.activePulls = pulls.count
            publish()
            pull.completion(.failure(PullError.phone("offline")))
            return
        }
        let m = MediaPull(mediaIds: Array(pull.remaining.prefix(500)))
        pull.batchSize = m.mediaIds.count
        pull.batchStart = pull.saved.count + pull.failed
        pull.remaining = pull.remaining.dropFirst(pull.batchSize)
        pull.expected = nil
        pulls[m.id] = pull
        lib.activePulls = pulls.count
        publish()
        server.send(m, to: phone)
        server.queue.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, let pending = self.pulls[m.id], pending.expected == nil else { return }
            self.complete(m.id, .failure(PullError.timeout))
        }
    }

    /// Copy originals to ~/Downloads/Xync.
    public func download(_ ids: [String], completion: @escaping (Result<[URL], Error>) -> Void = { _ in }) {
        pull(ids, into: files.directory, completion: completion)
    }

    // MARK: phone -> Mac

    public func handle(_ message: any XyncMessage, payload: Data, from deviceId: String) -> FeatureResult {
        guard server?.selectedDeviceId == deviceId else { return .notMine }
        switch message {
        case let l as MediaList: listed(l)
        case let a as MediaAlbums:
            guard a.refId == albumsRequest else { return .handled(nil) }
            albumsRequest = nil
            if a.error == nil { lib.albums = a.albums }
            publish()
        case let t as MediaThumbs: thumbs(t, payload)
        case let p as MediaPulling:
            guard let pull = pulls[p.refId] else { return .handled(nil) }
            if let e = p.error, e != "not_found" {
                complete(p.refId, .failure(PullError.phone(e))); return .handled(nil)
            }
            guard (0...pull.batchSize).contains(p.files), p.bytes >= 0 else {
                complete(p.refId, .failure(PullError.phone("failed"))); return .handled(nil)
            }
            pull.expected = pull.batchStart + p.files
            Log.write("photos: pulling \(p.files) files, \(p.bytes) bytes")
            checkDone(p.refId)
        case is MediaChanged:
            missing = []
            if active { reload(); requestAlbums() } else { stale = true }
        default:
            return .notMine
        }
        return .handled(nil)
    }

    /// A new session: requests in flight were lost.
    public func peerSnapshot(_ snapshot: SyncSnapshot, from deviceId: String) {
        for (_, r) in inFlight { for id in r.ids { asked.remove((r.large ? "l:" : "g:") + id) } }
        inFlight = [:]
        listRequest = nil; albumsRequest = nil
        if active { reload(); requestAlbums() } else { stale = true }
        schedulePump()
    }

    // MARK: lists

    private func reload() {
        reloadBuffer = []
        reloadTarget = max(lib.items.count, Self.pageSize)
        request(offset: 0, limit: min(500, reloadTarget), reload: true)
    }

    private func request(offset: Int, limit: Int, reload: Bool) {
        guard let server, let phone = server.selectedConnected else {
            listRequest = nil
            lib.loading = false; lib.error = "offline"
            publish(); return
        }
        let m = MediaGet(limit: limit, offset: offset == 0 ? nil : offset, albumId: lib.filter.albumId, kind: lib.filter.kind)
        listRequest = ListRequest(id: m.id, offset: offset, reload: reload)
        lib.loading = true
        publish()
        server.send(m, to: phone)
        server.queue.asyncAfter(deadline: .now() + 15) { [weak self] in // requests time out after 15 s
            guard let self, self.listRequest?.id == m.id else { return }
            self.listRequest = nil
            self.lib.loading = false; self.lib.error = "timeout"
            self.publish()
        }
    }

    private func listed(_ l: MediaList) {
        guard let r = listRequest, r.id == l.refId else { return } // an older request: ignore
        listRequest = nil
        lib.limited = l.limited == true
        if let e = l.error {
            lib.loading = false; lib.error = e
            if e == "permission_denied" { lib.items = []; lib.total = 0; lib.hasMore = false; lib.loaded = true }
            publish(); return
        }
        lib.error = nil
        if r.reload {
            reloadBuffer += l.items
            if l.hasMore && !l.items.isEmpty && reloadBuffer.count < reloadTarget {
                request(offset: reloadBuffer.count, limit: min(500, reloadTarget - reloadBuffer.count), reload: true)
                return
            }
            lib.items = Self.unique(reloadBuffer)
            reloadBuffer = []
        } else if r.offset == 0 {
            lib.items = Self.unique(l.items)
        } else {
            var have = Set(lib.items.map(\.mediaId))
            lib.items += l.items.filter { have.insert($0.mediaId).inserted }
        }
        lib.total = l.total
        lib.hasMore = l.hasMore
        lib.loaded = true
        lib.loading = false
        Log.write("photos: \(lib.items.count) of \(l.total) items loaded") // counts only
        publish()
    }

    private static func unique(_ items: [MediaItem]) -> [MediaItem] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.mediaId).inserted }
    }

    private func requestAlbums() {
        guard albumsRequest == nil, let server, let phone = server.selectedConnected else { return }
        let m = MediaAlbumsGet()
        albumsRequest = m.id
        server.send(m, to: phone)
        server.queue.asyncAfter(deadline: .now() + 15) { [weak self] in
            if self?.albumsRequest == m.id { self?.albumsRequest = nil }
        }
    }

    // MARK: thumbnails

    private func schedulePump() {
        guard !pumpScheduled else { return }
        pumpScheduled = true
        server?.queue.asyncAfter(deadline: .now() + 0.04) { [weak self] in // gather a scroll's worth
            self?.pumpScheduled = false
            self?.pump()
        }
    }

    private func pump() {
        guard let server, let phone = server.selectedConnected else { return }
        for large in [true, false] {
            let limit = large ? 1 : 2
            while inFlight.values.filter({ $0.large == large }).count < limit, let q = queue[large], !q.isEmpty {
                let batch = Array(q.suffix(large ? Self.largeBatch : Self.gridBatch)) // newest asks first
                queue[large] = Array(q.dropLast(batch.count))
                let m = MediaThumbsGet(mediaIds: batch, size: large ? "large" : "grid")
                inFlight[m.id] = (large, batch)
                server.send(m, to: phone)
                server.queue.asyncAfter(deadline: .now() + 15) { [weak self] in
                    guard let self, let r = self.inFlight.removeValue(forKey: m.id) else { return }
                    for id in r.ids { self.asked.remove((large ? "l:" : "g:") + id) }
                    self.pump()
                }
            }
        }
    }

    private func thumbs(_ t: MediaThumbs, _ payload: Data) {
        guard let r = inFlight.removeValue(forKey: t.refId) else { return }
        let p = r.large ? "l:" : "g:"
        for id in r.ids { asked.remove(p + id) } // received, missing or left out: free to ask again
        defer { pump() }
        guard t.size == (r.large ? "large" : "grid"),
              let out = Self.splitThumbs(t, payload, requested: Set(r.ids)) else { return }
        if !out.isEmpty { onThumbs?(out, r.large) }
        if let m = t.missing, !m.isEmpty { missing.formUnion(m); onMissing?(m) }
    }

    static func splitThumbs(_ t: MediaThumbs, _ payload: Data, requested: Set<String>) -> [String: Data]? {
        guard t.payloadSize == payload.count, payload.count <= 960 * 1024 else { return nil }
        var remaining = requested
        var out: [String: Data] = [:]
        var at = payload.startIndex
        for th in t.thumbs {
            guard remaining.remove(th.mediaId) != nil, th.length > 0, th.length <= payload.endIndex - at else { return nil }
            out[th.mediaId] = payload.subdata(in: at..<(at + th.length))
            at += th.length
        }
        for id in t.missing ?? [] where remaining.remove(id) == nil { return nil }
        return at == payload.endIndex ? out : nil
    }

    // MARK: pulls

    private func destination(_ pullId: String, _ relPath: String) -> URL? {
        guard let p = pulls[pullId] else { return nil }
        return p.dir.appendingPathComponent(FilesFeature.sanitize(relPath)) // FilesFeature picks a free name
    }

    private func pullFileFinished(_ pullId: String, _ saved: URL?) {
        guard let p = pulls[pullId] else { return }
        if let saved { p.saved.append(saved) } else { p.failed += 1 }
        checkDone(pullId)
    }

    private func checkDone(_ pullId: String) {
        guard let p = pulls[pullId], let expected = p.expected, p.saved.count + p.failed >= expected else { return }
        if !p.remaining.isEmpty {
            pulls[pullId] = nil
            requestBatch(p)
            return
        }
        if p.saved.isEmpty && p.failed == 0 {
            complete(pullId, .failure(PullError.phone("not_found")))
            return
        }
        complete(pullId, p.failed > 0 ? .failure(PullError.someFailed(p.failed)) : .success(p.saved))
    }

    private func complete(_ pullId: String, _ result: Result<[URL], Error>) {
        guard let p = pulls.removeValue(forKey: pullId) else { return }
        lib.activePulls = pulls.count
        publish()
        if case .failure(let e) = result { Log.write("photos: pull failed: \(e.localizedDescription)") }
        p.completion(result)
    }

    private func publish() {
        let l = lib
        onLibrary?(l)
    }
}
