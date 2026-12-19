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
        case .phone(let code): return code == "permission_denied" ? "Xync on the phone isn't allowed to read files." : "The phone couldn't send it (\(code))."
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
        let completion: (Error?) -> Void
        init(root: URL, isDir: Bool, completion: @escaping (Error?) -> Void) { self.root = root; self.isDir = isDir; self.completion = completion }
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
        for p in pulls.values { p.completion(PullError.phone("offline")) }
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
                                   finished: { [weak self] pullId, saved in self?.pullFileFinished(pullId, saved != nil) }))
        files.onUploadFinished = { [weak self] dir in self?.uploadFinished(dir) }
    }

    // MARK: UI (any thread)

    /// Show a folder ("" = top level).
    public func list(_ path: String) {
        server?.forSelection { [self] in
            state.path = path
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
    }

    public func refresh() { server?.forSelection { [self] in list(state.path) } }

    /// Copy a phone file or folder to `root` (the exact URL it should end up at). `completion` runs once
    /// every file arrived (nil) or something failed, on any thread.
    public func pull(_ path: String, isDir: Bool, to root: URL, selection: UUID? = nil, completion: @escaping (Error?) -> Void = { _ in }) {
        server?.forSelection(selection, otherwise: { completion(PullError.phone("offline")) }) { [self] in
            guard let server, let phone = server.selectedConnected else { completion(PullError.phone("offline")); return }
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
        let url = dest
        pull(FilesFeature.joinPath([folder, entry.name]), isDir: entry.dir, to: url) { error in completion(error == nil ? url : nil) }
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

    /// A new session: answers to changes sent in the last one are lost.
    public func peerSnapshot(_ snapshot: SyncSnapshot, from deviceId: String) {
        for e in edits { finishEdit(e.id, "disconnected") }
    }

    // MARK: phone -> Mac

    public func handle(_ message: any XyncMessage, payload: Data, from deviceId: String) -> FeatureResult {
        guard server?.selectedDeviceId == deviceId else { return .notMine }
        switch message {
        case let l as FsListing:
            guard l.refId == listRequest else { return .handled(nil) } // an older request: ignore
            listRequest = nil
            state.loading = false
            state.error = l.error
            if l.error == nil {
                state.entries = l.entries
                state.listedPath = l.path
                if l.path.isEmpty { state.volumes = l.entries }
            } else if l.error == "permission_denied" {
                state.entries = []; state.listedPath = l.path
            }
            Log.write("files: listed \(l.entries.count) entries" + (l.error.map { " (\($0))" } ?? ""))
            publish()
        case let p as FsPulling:
            guard let pull = pulls[p.refId] else { return .handled(nil) }
            if let e = p.error { complete(p.refId, PullError.phone(e)); return .handled(nil) }
            pull.expected = p.files
            Log.write("files: pulling \(p.files) files, \(p.bytes) bytes")
            if p.files == 0 && pull.isDir { try? FileManager.default.createDirectory(at: pull.root, withIntermediateDirectories: true) }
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
        let rest = relPath.split(separator: "/").dropFirst().map { FilesFeature.sanitize(String($0)) }
        return rest.reduce(p.root) { $0.appendingPathComponent($1) }
    }

    private func pullFileFinished(_ pullId: String, _ ok: Bool) {
        guard let p = pulls[pullId] else { return }
        if ok { p.ok += 1 } else { p.failed += 1 }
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
        p.completion(error)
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
