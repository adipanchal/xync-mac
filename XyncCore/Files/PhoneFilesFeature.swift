import Foundation

public struct PhoneFilesState: Equatable {
    /// Volumes from the last top-level listing (internal storage, SD cards, USB drives).
    public var volumes: [FsEntry] = []
    /// Folder shown (PROTOCOL.md §6.11 path: volume id first, "" = the volumes) and its entries.
    public var path = ""
    public var entries: [FsEntry] = []
    /// The path `entries` belong to (nil = nothing listed yet).
    public var listedPath: String?
    public var loading = false
    /// "permission_denied", "not_found", "failed", "timeout" or "offline".
    public var error: String?
    /// Pulls (phone → Mac) still running.
    public var activePulls = 0
    /// Changes the phone is working on ("Deleting…"), oldest first.
    public var edits: [String] = []

    public init() {}

    /// The volume a path is on, from the last top-level listing.
    public func volume(of path: String) -> FsEntry? {
        let id = path.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
        return volumes.first { $0.name == id }
    }
}

public enum PullError: LocalizedError {
    case phone(String), timeout, someFailed(Int)
    public var errorDescription: String? {
        switch self {
        case .phone(let code): return code == "permission_denied" ? "The phone isn't sharing this. Check Features in Xync on the phone." : "The phone couldn't send it (\(code))."
        case .timeout: return "The phone didn't answer."
        case .someFailed(let n): return "\(n) file\(n == 1 ? "" : "s") didn't arrive."
        }
    }
}

/// The phone's file browser (PROTOCOL.md §6.11): lists folders and pulls files or folders into a
/// destination the Mac picks (a Finder drop, or ~/Downloads/Xync). The bytes travel through
/// FilesFeature (§6.5), so pulls resume after a reconnect like any transfer.
public final class PhoneFilesFeature: XyncFeature {
    private final class Pull {
        let root: URL
        let isDir: Bool
        var expected: Int?
        var ok = 0, failed = 0
        var saved: URL?
        let completion: (URL?, Error?) -> Void
        init(root: URL, isDir: Bool, completion: @escaping (URL?, Error?) -> Void) { self.root = root; self.isDir = isDir; self.completion = completion }
    }

    private weak var server: XyncServer?
    private let files: FilesFeature
    private var state = PhoneFilesState()
    private var listRequest: String?
    private var pulls: [String: Pull] = [:]
    private var refreshScheduled = false
    private struct Edit { let id: String, title: String, completion: (String?) -> Void }
    private var edits: [Edit] = []

    public init(files: FilesFeature) { self.files = files }

    public func selectionChanged() {
        for p in pulls.values { p.completion(nil, PullError.phone("offline")) }
        for e in edits { e.completion("offline") }
        pulls = [:]
        edits = []
        listRequest = nil
        state = PhoneFilesState()
        publish()
    }

    public func attach(to server: XyncServer) {
        self.server = server
        files.addPullHandler(.init(destination: { [weak self] pullId, relPath in self?.destination(pullId, relPath) },
                                   finished: { [weak self] pullId, saved in self?.pullFileFinished(pullId, saved) }))
        files.onUploadFinished = { [weak self] dir in self?.uploadFinished(dir) }
    }

    // MARK: UI (any thread)

    /// Show a folder ("" = top level).
    public func list(_ path: String) {
        server?.forSelection { [self] in load(path) }
    }

    private func load(_ path: String) {
        state.path = path
        listRequest = nil
        guard let server, let phone = server.selectedConnected else {
            state.error = "offline"; state.loading = false; publish(); return
        }
        let m = FsList(path: path)
        listRequest = m.id
        state.loading = true; state.error = nil
        publish()
        server.send(m, to: phone)
        server.queue.asyncAfter(deadline: .now() + 15) { [weak self] in // requests time out after 15 s
            guard let self, self.listRequest == m.id else { return }
            self.listRequest = nil
            self.state.loading = false; self.state.error = "timeout"
            self.publish()
        }
    }

    /// A new session, or the user switched something on or off in the phone app (§5.4): list the shown folder again,
    /// so nothing stays here that the phone no longer shares, and what it shares again comes back by itself.
    public func peerSnapshot(_ snapshot: SyncSnapshot, from deviceId: String) {
        if state.listedPath != nil || state.error != nil { load(state.path) }
    }

    public func refresh() { server?.forSelection { [self] in list(state.path) } }

    /// Copy a phone file or folder to `root` (the exact URL it should end up at). `completion` runs once
    /// every file arrived (nil) or something failed, on any thread.
    public func pull(_ path: String, isDir: Bool, to root: URL, selection: UUID? = nil, completion: @escaping (Error?) -> Void = { _ in }) {
        beginPull(path, isDir: isDir, to: root, selection: selection) { _, error in completion(error) }
    }

    private func beginPull(_ path: String, isDir: Bool, to root: URL, selection: UUID? = nil,
                           completion: @escaping (URL?, Error?) -> Void) {
        guard let server else { completion(nil, PullError.phone("offline")); return }
        server.forSelection(selection, otherwise: { completion(nil, PullError.phone("offline")) }) { [self] in
            guard let phone = server.selectedConnected else { completion(nil, PullError.phone("offline")); return }
            let m = FsPull(path: path)
            pulls[m.id] = Pull(root: root, isDir: isDir, completion: completion)
            state.activePulls = pulls.count
            publish()
            Log.write("pulling a \(isDir ? "folder" : "file") from the phone")
            server.send(m, to: phone)
            server.queue.asyncAfter(deadline: .now() + 15) { [weak self] in
                guard let self, self.pulls[m.id]?.expected == nil else { return }
                self.complete(m.id, PullError.timeout)
            }
        }
    }

    /// Copy to ~/Downloads/Xync (free name), then `completion` with the saved URL.
    public func download(_ entry: FsEntry, in folder: String, completion: @escaping (URL?) -> Void = { _ in }) {
        let fm = FileManager.default
        try? fm.createDirectory(at: files.directory, withIntermediateDirectories: true)
        var dest = files.directory.appendingPathComponent(FilesFeature.sanitize(entry.name))
        let stem = (dest.lastPathComponent as NSString).deletingPathExtension, ext = dest.pathExtension
        var n = 1
        while fm.fileExists(atPath: dest.path) {
            dest = files.directory.appendingPathComponent(ext.isEmpty || entry.dir ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)")
            n += 1
        }
        // FilesFeature may have picked a different free name if another download finished first.
        beginPull(FilesFeature.joinPath([folder, entry.name]), isDir: entry.dir, to: dest) { saved, _ in completion(saved) }
    }

    // MARK: changing files on the phone (UI, any thread). `completion` gets nil, or an fs.changed error /
    // "offline" / "timeout" / "disconnected", on the server's queue. Never queued: nothing happens later (§6.11).

    public var selection: UUID? { server?.displayedSelection }

    public func makeFolder(_ path: String, selection: UUID? = nil, completion: @escaping (String?) -> Void = { _ in }) {
        edit(FsMkdir(path: path), "Creating folder…", timeout: 15, selection: selection, completion)
    }

    public func copy(_ paths: [String], to destDir: String, move: Bool, selection: UUID? = nil, completion: @escaping (String?) -> Void = { _ in }) {
        edit(FsCopy(paths: paths, destDir: destDir, move: move), move ? "Moving…" : "Copying on phone…", timeout: 600, selection: selection, completion)
    }

    /// Permanent: ask first.
    public func delete(_ paths: [String], selection: UUID? = nil, completion: @escaping (String?) -> Void = { _ in }) {
        edit(FsDelete(paths: paths), "Deleting…", timeout: 600, selection: selection, completion)
    }

    private func edit(_ m: any XyncMessage, _ title: String, timeout: TimeInterval, selection: UUID? = nil, _ completion: @escaping (String?) -> Void) {
        server?.forSelection(selection, otherwise: { completion("offline") }) { [self] in
            guard let server, let phone = server.selectedConnected else { completion("offline"); return }
            edits.append(Edit(id: m.id, title: title, completion: completion))
            state.edits = edits.map(\.title)
            publish()
            server.send(m, to: phone)
            server.queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.finishEdit(m.id, "timeout") }
        }
    }

    private func finishEdit(_ id: String, _ error: String?) {
        guard let i = edits.firstIndex(where: { $0.id == id }) else { return }
        let e = edits.remove(at: i)
        state.edits = edits.map(\.title)
        publish()
        Log.write("files: \(e.title) \(error ?? "done")")
        list(state.path) // even after an error: part of it may have been done
        e.completion(error)
    }

    /// A snapshot may arrive during a long copy. Only an actual disconnect invalidates edits.
    public func disconnected(_ deviceId: String) {
        guard deviceId == server?.selectedDeviceId else { return }
        listRequest = nil
        state.loading = false
        state.error = "offline"
        let pending = edits
        edits.removeAll()
        state.edits = []
        publish()
        for e in pending { e.completion("disconnected") }
    }

    // MARK: phone -> Mac

    public func handle(_ message: any XyncMessage, payload: Data, from deviceId: String) -> FeatureResult {
        guard server?.selectedDeviceId == deviceId else { return .notMine }
        switch message {
        case let l as FsListing:
            guard l.refId == listRequest else { return .handled(nil) } // an older request: ignore
            listRequest = nil
            state.loading = false
            let valid = l.path == state.path && l.entries.allSatisfy {
                !$0.name.isEmpty && $0.name != "." && $0.name != ".." && !$0.name.contains("/") && $0.size >= 0
            }
            state.error = valid ? l.error : "failed"
            if state.error == nil {
                state.entries = l.entries
                state.listedPath = l.path
                if l.path.isEmpty { state.volumes = l.entries }
            } else {
                state.entries = []; state.listedPath = nil
            }
            Log.write("files: listed \(l.entries.count) entries" + (l.error.map { " (\($0))" } ?? ""))
            publish()
        case let p as FsPulling:
            guard let pull = pulls[p.refId] else { return .handled(nil) }
            if let e = p.error { complete(p.refId, PullError.phone(e)); return .handled(nil) }
            guard p.files >= 0, p.bytes >= 0, pull.isDir || p.files == 1 else {
                complete(p.refId, PullError.phone("failed"))
                return .handled(nil)
            }
            pull.expected = p.files
            Log.write("files: pulling \(p.files) files, \(p.bytes) bytes")
            if p.files == 0 {
                do { try FileManager.default.createDirectory(at: pull.root, withIntermediateDirectories: true) }
                catch { complete(p.refId, error); return .handled(nil) }
            }
            checkDone(p.refId)
        case let c as FsChanged:
            finishEdit(c.refId, c.error)
        default:
            return .notMine
        }
        return .handled(nil)
    }

    // MARK: pulls

    private func destination(_ pullId: String, _ relPath: String) -> URL? {
        guard let p = pulls[pullId] else { return nil }
        // relPath starts with the pulled item's own name, which becomes `root`
        let parts = relPath.split(separator: "/", omittingEmptySubsequences: false)
        guard (p.isDir ? parts.count > 1 : parts.count == 1),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        var target = p.root
        for segment in parts.dropFirst() {
            // Don't merge downloads into a pre-existing link to another location.
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: target.path)) != nil { return nil }
            target.appendPathComponent(FilesFeature.sanitize(String(segment)))
        }
        return target
    }

    private func pullFileFinished(_ pullId: String, _ saved: URL?) {
        guard let p = pulls[pullId] else { return }
        if let saved { p.ok += 1; p.saved = saved } else { p.failed += 1 }
        checkDone(pullId)
    }

    private func checkDone(_ pullId: String) {
        guard let p = pulls[pullId], let expected = p.expected, p.ok + p.failed >= expected else { return }
        complete(pullId, p.failed > 0 ? PullError.someFailed(p.failed) : nil)
    }

    private func complete(_ pullId: String, _ error: Error?) {
        guard let p = pulls.removeValue(forKey: pullId) else { return }
        state.activePulls = pulls.count
        publish()
        Log.write("files: pull \(error == nil ? "finished" : "failed: \(error!.localizedDescription)")")
        p.completion(error == nil ? (p.isDir ? p.root : p.saved) : nil, error)
    }

    // MARK: uploads

    /// Refresh the shown folder when something was copied into it (or into a folder inside it).
    private func uploadFinished(_ dir: String) {
        let shown = state.path
        guard dir == shown || shown.isEmpty || dir.hasPrefix(shown + "/"), !refreshScheduled else { return }
        refreshScheduled = true
        server?.queue.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            self.list(self.state.path)
        }
    }

    private func publish() {
        let s = state
        server?.mutateState { $0.phoneFiles = s }
    }
}
