import Foundation

/// Items dragged off the phone's screen in the mirroring window (PROTOCOL.md §6.9). They start copying to a private
/// folder right away, so they are usually here before the user lets go. Thread-safe.
public final class PhoneDrag: @unchecked Sendable {
    public enum Failure: LocalizedError {
        case nothing, notReadable, failed
        public var errorDescription: String? {
            switch self {
            case .nothing: "The phone didn't hand anything over."
            case .notReadable: "This app doesn't let Xync read the item."
            case .failed: "Couldn't copy the item from the phone."
            }
        }
    }

    public let id: String
    public let items: [DragItem]
    let directory: URL
    private let lock = NSCondition()
    private var results: [Result<URL, Failure>?]
    private var waiting: [Int: [(Result<URL, Failure>) -> Void]] = [:]
    private var failed = 0

    init(id: String, items: [DragItem], directory: URL) {
        self.id = id
        self.items = items
        self.directory = directory
        results = Array(repeating: nil, count: items.count)
    }

    public var totalSize: Int64 { items.reduce(0) { $0 + max(0, $1.size) } }

    /// Calls back once item `index` is here (at once if it already is), on any thread.
    public func whenReady(_ index: Int, _ done: @escaping (Result<URL, Failure>) -> Void) {
        lock.lock()
        guard results.indices.contains(index) else { lock.unlock(); done(.failure(.nothing)); return }
        if let r = results[index] { lock.unlock(); done(r); return }
        waiting[index, default: []].append(done)
        lock.unlock()
    }

    /// Waits for item `index`, for apps that ask for the file itself when it's dropped.
    public func wait(_ index: Int, timeout: TimeInterval) -> URL? {
        let end = Date().addingTimeInterval(timeout)
        lock.lock()
        defer { lock.unlock() }
        guard results.indices.contains(index) else { return nil }
        while results[index] == nil { guard lock.wait(until: end) else { return nil } }
        return try? results[index]?.get()
    }

    /// Where a file the phone sends as `"<index>/<name>"` goes; each item has its own folder, so equal names don't clash.
    func destination(_ relPath: String) -> URL? {
        guard let slash = relPath.firstIndex(of: "/"), let i = Int(relPath[..<slash]), items.indices.contains(i) else { return nil }
        let folder = directory.appendingPathComponent(String(i), isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(FilesFeature.sanitize(String(relPath[relPath.index(after: slash)...])))
    }

    /// One transfer ended. A failed one doesn't say which it was, so the missing ones fail when nothing more can come.
    func finished(_ saved: URL?) {
        if let saved, let i = Int(saved.deletingLastPathComponent().lastPathComponent) { settle([i], .success(saved)); return }
        lock.lock()
        failed += 1
        let missing = results.indices.filter { results[$0] == nil }
        lock.unlock()
        if failed >= missing.count { settle(missing, .failure(.failed)) }
    }

    func failAll() { settle(Array(items.indices), .failure(.failed)) }

    var isSettled: Bool { lock.lock(); defer { lock.unlock() }; return !results.contains { $0 == nil } }

    private func settle(_ indices: [Int], _ result: Result<URL, Failure>) {
        lock.lock()
        var calls: [(Result<URL, Failure>) -> Void] = []
        for i in indices where results.indices.contains(i) && results[i] == nil {
            results[i] = result
            calls += waiting.removeValue(forKey: i) ?? []
        }
        lock.broadcast()
        lock.unlock()
        calls.forEach { $0(result) }
    }
}
