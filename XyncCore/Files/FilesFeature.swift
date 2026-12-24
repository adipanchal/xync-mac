import CryptoKit
import Foundation
import UniformTypeIdentifiers

public struct TransferInfo: Equatable, Identifiable {
    public enum State: Equatable { case waiting, active, verifying, done, failed, cancelled }
    public let fileId: String
    public let name: String
    public let size: Int64
    public let outgoing: Bool
    public var transferred: Int64
    public var state: State
    public var error: String?
    /// Received file location (DONE), or the source file (outgoing).
    public var url: URL?
    public var phoneName: String
    public var id: String { fileId }
    public var finished: Bool { state == .done || state == .failed || state == .cancelled }
    public var progress: Double { size > 0 ? min(1, Double(transferred) / Double(size)) : (state == .done ? 1 : 0) }
}

/// "Received file" notifications (implemented by SystemNotificationPresenter).
public protocol FileNotifier: AnyObject {
    func fileFinished(_ t: TransferInfo)
    var onReveal: ((URL) -> Void)? { get set }
}

/// File transfer (PROTOCOL.md §6.5) both ways: 256 KiB chunks, ≤ 32 unacked, sha256 check, resume
/// after reconnect from the real on-disk size. State lives on the server queue; hashing runs on a
/// background queue so big files never stall the connection.
public final class FilesFeature: XyncFeature {
    public static let chunk = 256 * 1024
    static let window = 32 // PROTOCOL.md §6.5
    // One full window retains 8 MiB per file. Don't open an entire folder at once.
    private static let maxSending = 2
    static let partialTTL: TimeInterval = 24 * 3600

    private final class Out {
        let fileId, deviceId, name, mime: String
        let url: URL
        let size: Int64
        /// Phone folder to save into (§6.11); nil = the phone's Downloads/Xync.
        var destDir: String?
        var state = TransferInfo.State.waiting
        var accepted = false, resume = false
        var offerAcknowledged = false
        var offerId: String?, doneId: String?
        let verification = Progress(totalUnitCount: 1)
        var next: Int64 = 0, confirmed: Int64 = 0
        var inflight: [String: Int64] = [:]
        var error: String?
        var handle: FileHandle?
        init(fileId: String, deviceId: String, url: URL, name: String, size: Int64, mime: String) {
            self.fileId = fileId; self.deviceId = deviceId; self.url = url; self.name = name; self.size = size; self.mime = mime
        }
    }

    private final class In {
        let fileId, deviceId, name: String
        let size: Int64
        let part: URL
        var handle: FileHandle?
        var written: Int64
        var sinceSync: Int64 = 0
        var state = TransferInfo.State.active
        var error: String?
        var finalURL: URL?
        var acceptId: String?
        let verification = Progress(totalUnitCount: 1)
        /// Pulled from the phone's file browser (§6.11): where it goes instead of ~/Downloads/Xync.
        var pullId: String?
        var relPath: String?
        var dest: URL?
        init(fileId: String, deviceId: String, name: String, size: Int64, part: URL, written: Int64) {
            self.fileId = fileId; self.deviceId = deviceId; self.name = name; self.size = size; self.part = part; self.written = written
        }
    }

    public let directory: URL
    private let incoming: URL
    private weak var server: XyncServer?
    private let notifier: FileNotifier?
    private let hashQueue = DispatchQueue(label: "xync.files.hash", qos: .utility, autoreleaseFrequency: .workItem)
    private var outs: [String: Out] = [:]
    private var ins: [String: In] = [:]
    private var order: [String] = []
    private var lastPublish = Date.distantPast

    // Hooks for pulls (PhoneFilesFeature §6.11, PhotosFeature §6.12), used on the server queue.
    struct PullHandler {
        /// Final location for a pulled file, from its pullId and relPath (nil = not this handler's pull).
        let destination: (_ pullId: String, _ relPath: String) -> URL?
        /// A pulled file finished (`saved` = where it ended up) or failed / was cancelled (nil).
        /// Called on every handler; each ignores unknown pullIds.
        let finished: (_ pullId: String, _ saved: URL?) -> Void
    }
    private var pullHandlers: [PullHandler] = []
    func addPullHandler(_ h: PullHandler) { pullHandlers.append(h) }
    private func pullDestination(_ pullId: String, _ relPath: String) -> URL? {
        for h in pullHandlers { if let u = h.destination(pullId, relPath) { return u } }
        return nil
    }
    private func onPullFileFinished(_ pullId: String, _ saved: URL?) { for h in pullHandlers { h.finished(pullId, saved) } }
    /// A file sent into a phone folder finished.
    var onUploadFinished: ((_ destDir: String) -> Void)?

    public init(directory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/Xync"),
                notifier: FileNotifier? = nil) {
        self.directory = directory
        incoming = directory.appendingPathComponent(".incoming", isDirectory: true)
        self.notifier = notifier
    }

    public static func sanitize(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
        var s = String(String.UnicodeScalarView(name.unicodeScalars.filter { !bad.contains($0) }))
            .trimmingCharacters(in: .whitespaces)
        while s.hasPrefix(".") { s.removeFirst() }
        s = String(s.prefix(200))
        return s.isEmpty ? "file" : s
    }

    public func attach(to server: XyncServer) {
        self.server = server
        try? FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
        cleanupPartials()
        publish(force: true)
    }

    // MARK: - Sending (UI, any thread)

    /// Send files to the connected phone (or the paired one, once it reconnects). With `destDir` (a phone
    /// folder, §6.11) they go into that folder and dropped folders are sent with their contents.
    public var handlesAllPhones: Bool { true }
    public var selection: UUID? { server?.displayedSelection }

    public func selectionChanged() {
        for i in ins.values where i.pullId != nil && !info(i).finished {
            discard(i)
            i.state = .cancelled
            server?.sendAction(FileCancel(fileId: i.fileId, reason: "user_cancelled"), to: i.deviceId)
        }
        publish(force: true)
    }

    public func forgot(_ deviceId: String) {
        for o in Array(outs.values) where o.deviceId == deviceId {
            o.state = .cancelled
            o.verification.cancel()
            try? o.handle?.close()
            outs[o.fileId] = nil
        }
        for i in Array(ins.values) where i.deviceId == deviceId {
            i.state = .cancelled
            discard(i)
            ins[i.fileId] = nil
        }
        order.removeAll { outs[$0] == nil && ins[$0] == nil }
        publish(force: true)
    }

    public func send(_ urls: [URL], destDir: String? = nil, selection: UUID? = nil) {
        server?.forSelection(selection) { [self] in
            guard let server else { return }
            guard let phone = server.selectedDeviceId else {
                Log.write("send: no paired phone"); return
            }
            for (url, dir) in Self.expand(urls, destDir: destDir) {
                guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                      attributes[.type] as? FileAttributeType == .typeRegular,
                      let size = attributes[.size] as? Int64 else {
                    Log.write("send: skipping \(url.lastPathComponent) (not a regular file)"); continue
                }
                let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                let o = Out(fileId: newId(), deviceId: phone, url: url, name: url.lastPathComponent, size: size, mime: mime)
                o.destDir = dir
                outs[o.fileId] = o
                order.append(o.fileId)
                Log.write("sending \(o.name) (\(size) bytes) to \(server.phoneName(phone) ?? "phone")")
            }
            startPending(to: phone)
            publish(force: true)
        }
    }

    /// Files to send: plain files as they are; folders (only with a phone `destDir`) as every visible file
    /// inside, each with destDir = destDir/<folder>/<sub-folders>.
    static func expand(_ urls: [URL], destDir: String?) -> [(URL, String?)] {
        var out: [(URL, String?)] = []
        for url in urls {
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { out.append((url, destDir)); continue }
            guard let destDir else { out.append((url, nil)); continue } // skipped later as "not a regular file"
            let base = url.standardizedFileURL.pathComponents
            let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
            while let f = walker?.nextObject() as? URL {
                guard (try? f.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
                let sub = f.standardizedFileURL.deletingLastPathComponent().pathComponents.dropFirst(base.count)
                out.append((f, joinPath([destDir, url.lastPathComponent] + sub)))
            }
        }
        return out
    }

    /// Joins phone path segments with "/" (PROTOCOL.md §6.11), dropping empty ones.
    public static func joinPath(_ parts: [String]) -> String {
        parts.flatMap { $0.split(separator: "/").map(String.init) }.joined(separator: "/")
    }

    private func startPending(to deviceId: String) {
        let busy = outs.values.filter { $0.deviceId == deviceId && $0.offerId != nil && !info($0).finished }.count
        var available = Self.maxSending - busy
        for id in order {
            guard available > 0 else { break }
            guard let o = outs[id], o.deviceId == deviceId, o.offerId == nil, o.state == .waiting else { continue }
            offer(o)
            available -= 1
        }
    }

    private func offer(_ o: Out) {
        let message = FileOffer(fileId: o.fileId, name: o.name, size: o.size, mime: o.mime, destDir: o.destDir)
        o.offerId = message.id
        o.offerAcknowledged = false
        server?.sendAction(message, to: o.deviceId)
    }

    public func cancel(_ fileId: String) {
        server?.queue.async { [self] in
            if let o = outs[fileId], !info(o).finished {
                finish(o, .cancelled, nil)
                server?.sendAction(FileCancel(fileId: fileId, reason: "user_cancelled"), to: o.deviceId)
            } else if let i = ins[fileId], !info(i).finished {
                discard(i); i.state = .cancelled
                server?.sendAction(FileCancel(fileId: fileId, reason: "user_cancelled"), to: i.deviceId)
                publish(force: true)
                if let pid = i.pullId { onPullFileFinished(pid, nil) }
            }
        }
    }

    /// Stop everything still coming in for a pull. On the server queue.
    func cancelPull(_ pullId: String) {
        for i in ins.values where i.pullId == pullId && !info(i).finished { cancel(i.fileId) }
    }

    private func pump(_ o: Out) {
        guard let server else { return }
        while o.state == .active, o.accepted, o.inflight.count < Self.window, o.next < o.size {
            guard server.connectedPhones.contains(o.deviceId) else { return }
            let offset = o.next
            let len = Int(min(Int64(Self.chunk), o.size - offset))
            guard let data = read(o, offset: offset, len: len) else { finish(o, .failed, "can't read the file"); return }
            o.next += Int64(len)
            let m = FileChunk(fileId: o.fileId, offset: offset, payloadSize: data.count)
            o.inflight[m.id] = offset + Int64(len)
            server.sendAction(m, payload: data, to: o.deviceId)
        }
        if o.state == .active, o.accepted, o.next >= o.size, o.inflight.isEmpty {
            o.state = .verifying
            publish(force: true)
            let url = o.url
            hashQueue.async { [weak self] in
                let h = Self.sha256(of: url, verification: o.verification)
                self?.server?.queue.async {
                    guard let self, o.state == .verifying else { return }
                    guard let h else { self.finish(o, .failed, "can't read the file"); return }
                    let done = FileDone(fileId: o.fileId, sha256: h)
                    o.doneId = done.id
                    self.server?.sendAction(done, to: o.deviceId)
                }
            }
        }
    }

    private func read(_ o: Out, offset: Int64, len: Int) -> Data? {
        if o.handle == nil { o.handle = try? FileHandle(forReadingFrom: o.url) }
        guard let h = o.handle else { return nil }
        do {
            try h.seek(toOffset: UInt64(offset))
            let d = try h.read(upToCount: len) ?? Data()
            return d.count == len ? d : nil
        } catch { return nil }
    }

    public func actionCompleted(_ message: any XyncMessage, ok: Bool, error: String?, deviceId: String) {
        switch message {
        case let c as FileChunk:
            guard let o = outs[c.fileId], o.deviceId == deviceId,
                  let end = o.inflight.removeValue(forKey: c.id) else { return }
            if ok {
                o.confirmed = max(end, o.confirmed)
                publish()
                pump(o)
            } else if error == "bad_offset" {
                o.inflight.removeAll(); o.accepted = false
                offer(o)
            } else if error != "disconnected" {
                finish(o, .failed, error ?? "couldn't save on phone")
            }
        case let a as FileAccept:
            guard !ok, error != "disconnected", let i = ins[a.fileId], i.deviceId == deviceId,
                  i.state == .active, i.acceptId == a.id else { return }
            failReceive(i, reason: "sender unavailable")
        case let d as FileDone:
            guard let o = outs[d.fileId], o.deviceId == deviceId, o.state == .verifying, o.doneId == d.id else { return }
            if ok { o.confirmed = o.size; finish(o, .done, nil) }
            else if error != "disconnected" {
                finish(o, .failed, error == "sha256_mismatch" ? "file damaged in transit" : error == "expired" ? "phone not reachable" : error)
            }
        case let f as FileOffer:
            guard error != "disconnected", let o = outs[f.fileId], o.deviceId == deviceId,
                  o.offerId == f.id, !o.accepted else { return }
            if ok { o.offerAcknowledged = true; return }
            let reason: String
            switch error {
            case "expired": reason = "phone not reachable"
            case "permission_denied": reason = o.destDir == nil ? "Files is off in Xync on the phone" : "phone didn't allow saving there"
            case "not_found": reason = "folder not found"
            case "busy": reason = "phone is busy"
            default: reason = "phone declined"
            }
            finish(o, .failed, reason)
        default:
            break
        }
    }

    public func disconnected(_ deviceId: String) {
        // An ACK removes the offer from the retry queue. A phone that restarted before
        // sending file.accept needs a fresh offer. Unacked offers still have a queued retry.
        for o in outs.values where o.deviceId == deviceId && (o.accepted || o.offerAcknowledged)
            && (o.state == .active || o.state == .waiting) {
            o.inflight.removeAll()
            o.accepted = false
            o.resume = true
        }
    }

    /// A new session resumes interrupted transfers. Mid-session snapshots leave live windows intact.
    public func peerSnapshot(_ snapshot: SyncSnapshot, from deviceId: String) {
        for o in outs.values where o.deviceId == deviceId && o.resume && !info(o).finished {
            o.resume = false
            offer(o)
        }
    }

    // MARK: - Messages from the phone

    public func handle(_ message: any XyncMessage, payload: Data, from deviceId: String) -> FeatureResult {
        switch message {
        case let m as FileAccept: return .handled(accept(m, from: deviceId))
        case let m as FileReject:
            if let o = outs[m.fileId], o.deviceId == deviceId { finish(o, .failed, "phone declined") }
            return .handled(Ack(refId: m.id, ok: true))
        case let m as FileOffer:
            let ack = offer(m, from: deviceId)
            if !ack.ok, deviceId == server?.selectedDeviceId, let pid = m.pullId, ins[m.fileId] == nil {
                // Keep Finder file promises and photo pulls from waiting forever for a refused file.
                onPullFileFinished(pid, nil)
            }
            return .handled(ack)
        case let m as FileChunk: return .handled(chunk(m, payload, from: deviceId))
        case let m as FileDone: return done(m, from: deviceId)
        case let m as FileCancel:
            // A queued pull can be cancelled on the phone before its first file.offer.
            if let pid = m.pullId, deviceId == server?.selectedDeviceId,
               ins[m.fileId] == nil, outs[m.fileId] == nil, isProtocolId(m.fileId) {
                onPullFileFinished(pid, nil)
            }
            if let o = outs[m.fileId], o.deviceId == deviceId, !info(o).finished { finish(o, .cancelled, "cancelled on the phone") }
            if let i = ins[m.fileId], i.deviceId == deviceId, !info(i).finished {
                discard(i); i.state = .cancelled; i.error = "cancelled on the phone"; publish(force: true)
                if let pid = i.pullId { onPullFileFinished(pid, nil) }
            }
            return .handled(Ack(refId: m.id, ok: true))
        default: return .notMine
        }
    }

    private func accept(_ m: FileAccept, from deviceId: String) -> Ack {
        guard let o = outs[m.fileId], o.deviceId == deviceId else { return Ack(refId: m.id, ok: false, error: "not_found") }
        if o.state == .cancelled || o.state == .failed { return Ack(refId: m.id, ok: false, error: "not_found") }
        if o.state == .done || o.accepted { return Ack(refId: m.id, ok: true) }
        guard o.offerId != nil else { return Ack(refId: m.id, ok: false, error: "not_found") }
        guard m.offset >= 0, m.offset <= o.size else { return Ack(refId: m.id, ok: false, error: "bad_offset") }
        o.accepted = true; o.state = .active; o.next = m.offset; o.confirmed = m.offset; o.inflight.removeAll(); o.resume = false
        if m.offset > 0 { Log.write("\(o.name): phone resumes at \(m.offset)") }
        publish(force: true)
        server?.queue.async { [weak self] in self?.pump(o) } // after this ack goes out
        return Ack(refId: m.id, ok: true)
    }

    private func offer(_ m: FileOffer, from deviceId: String) -> Ack {
        // fileId names the partial file: anything but a UUID could point outside .incoming (§6.5)
        guard isProtocolId(m.fileId), m.size >= 0, outs[m.fileId] == nil else {
            Log.write("file.offer refused: fileId is not a UUID")
            return Ack(refId: m.id, ok: false, error: "rejected")
        }
        let rejected = Ack(refId: m.id, ok: false, error: "rejected")
        let owner = server?.pairing.phones.first { $0.deviceId == deviceId }
        let fields = [deviceId, owner?.identityPub ?? "", owner?.epoch?.uuidString ?? "", m.fileId,
                      m.name, String(m.size), m.mime, m.pullId ?? "", m.relPath ?? ""]
        guard let encoded = try? JSONEncoder().encode(fields) else { return rejected }
        let key = Data(SHA256.hash(data: encoded)).hex
        let part = incoming.appendingPathComponent("\(key).xyncpart")
        let meta = incoming.appendingPathComponent("\(key).json")
        if let i = ins[m.fileId] {
            guard i.deviceId == deviceId, i.part == part else { return rejected }
            if i.state == .done { return Ack(refId: m.id, ok: true) }
            guard i.state == .active else { return rejected }
        } else if ins.values.filter({ !info($0).finished }).count >= 64 { return rejected }
        var destination: URL?
        if let pid = m.pullId {
            guard deviceId == server?.selectedDeviceId,
                  let url = pullDestination(pid, m.relPath ?? m.name) else { return rejected }
            destination = url
        }
        guard safeIncomingDirectory else { return rejected }
        if let attributes = try? FileManager.default.attributesOfItem(atPath: part.path),
           attributes[.type] as? FileAttributeType != .typeRegular { return rejected }
        var have = Int64((try? FileManager.default.attributesOfItem(atPath: part.path))?[.size] as? UInt64 ?? 0)
        if have > m.size { try? FileManager.default.removeItem(at: part); have = 0 }
        if !FileManager.default.fileExists(atPath: part.path) {
            guard FileManager.default.createFile(atPath: part.path, contents: nil) else { return Ack(refId: m.id, ok: false, error: "failed") }
            try? JSONSerialization.data(withJSONObject: ["name": m.name, "size": m.size, "created": Date().timeIntervalSince1970]).write(to: meta, options: .atomic)
        }
        let i = ins[m.fileId] ?? In(fileId: m.fileId, deviceId: deviceId, name: Self.sanitize(m.name), size: m.size, part: part, written: have)
        try? i.handle?.close()
        i.handle = try? FileHandle(forWritingTo: part)
        guard i.handle != nil else { return rejected }
        i.written = have
        i.state = .active
        if ins[m.fileId] == nil {
            ins[m.fileId] = i; order.append(m.fileId)
            i.pullId = m.pullId; i.relPath = m.relPath ?? m.name; i.dest = destination
        }
        Log.write("receiving \(i.name) (\(m.size) bytes)" + (have > 0 ? ", resuming at \(have)" : ""))
        let accept = FileAccept(fileId: m.fileId, offset: have)
        i.acceptId = accept.id
        server?.sendAction(accept, to: deviceId)
        publish(force: true)
        return Ack(refId: m.id, ok: true)
    }

    private func failReceive(_ i: In, reason: String) {
        discard(i)
        i.state = .failed
        i.error = reason
        publish(force: true)
        if let pid = i.pullId { onPullFileFinished(pid, nil) } else { notifyFinished(info(i)) }
    }

    private func chunk(_ m: FileChunk, _ payload: Data, from deviceId: String) -> Ack {
        guard let i = ins[m.fileId], i.deviceId == deviceId, i.state == .active, let h = i.handle else { return Ack(refId: m.id, ok: false, error: "not_found") }
        guard m.offset == i.written, payload.count == m.payloadSize, (1...Self.chunk).contains(payload.count),
              Int64(payload.count) <= i.size - i.written else { return Ack(refId: m.id, ok: false, error: "bad_offset") }
        guard let space = try? i.part.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
              space >= payload.count + (32 << 20) else {
            failReceive(i, reason: "not enough disk space")
            return Ack(refId: m.id, ok: false, error: "failed")
        }
        do {
            try h.seek(toOffset: UInt64(i.written))
            try h.write(contentsOf: payload)
        } catch {
            failReceive(i, reason: "couldn't save")
            return Ack(refId: m.id, ok: false, error: "failed")
        }
        i.acceptId = nil
        i.written += Int64(payload.count)
        i.sinceSync += Int64(payload.count)
        if i.sinceSync >= 4 << 20 { try? h.synchronize(); i.sinceSync = 0 } // not every chunk (§6.5)
        publish()
        return Ack(refId: m.id, ok: true)
    }

    private func done(_ m: FileDone, from deviceId: String) -> FeatureResult {
        guard let i = ins[m.fileId], i.deviceId == deviceId else { return .handled(Ack(refId: m.id, ok: false, error: "not_found")) }
        if i.state == .done { return .handled(Ack(refId: m.id, ok: true)) } // our ack was lost
        guard i.state == .active, i.written == i.size else { return .handled(Ack(refId: m.id, ok: false, error: "bad_offset")) }
        do {
            try i.handle?.synchronize()
            try i.handle?.close()
            i.handle = nil
        } catch {
            failReceive(i, reason: "couldn't save")
            return .handled(Ack(refId: m.id, ok: false, error: "failed"))
        }
        i.state = .verifying
        publish(force: true)
        let part = i.part
        hashQueue.async { [weak self] in
            let h = Self.sha256(of: part, verification: i.verification)
            self?.server?.queue.async {
                guard let self, self.ins[i.fileId] === i, i.state == .verifying else { return }
                let ack: Ack
                if h == m.sha256, let final = self.moveIntoPlace(i) {
                    i.state = .done; i.finalURL = final
                    Log.write("received \(i.name) -> \(final.path)")
                    ack = Ack(refId: m.id, ok: true)
                } else {
                    let damaged = h != m.sha256
                    self.discard(i)
                    i.state = .failed; i.error = damaged ? "file damaged in transit" : "couldn't save"
                    ack = Ack(refId: m.id, ok: false, error: damaged ? "sha256_mismatch" : "failed")
                }
                self.server?.sendDeferredAck(ack, to: i.deviceId)
                self.publish(force: true)
                if let pid = i.pullId { self.onPullFileFinished(pid, i.state == .done ? i.finalURL : nil) } else { self.notifyFinished(self.info(i)) }
            }
        }
        return .deferred
    }

    // MARK: - Helpers

    private func moveIntoPlace(_ i: In) -> URL? {
        let fm = FileManager.default
        var folder = directory, name = i.name
        if let d = i.dest {
            guard let pid = i.pullId, let rel = i.relPath, pullDestination(pid, rel) == d else { return nil }
            folder = d.deletingLastPathComponent(); name = d.lastPathComponent
            do { try fm.createDirectory(at: folder, withIntermediateDirectories: true) } catch { return nil }
        }
        var dest = folder.appendingPathComponent(name)
        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var n = 1
        while fm.fileExists(atPath: dest.path) {
            dest = folder.appendingPathComponent(ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)")
            n += 1
        }
        do {
            try fm.moveItem(at: i.part, to: dest)
            try? fm.removeItem(at: i.part.deletingPathExtension().appendingPathExtension("json"))
            return dest
        } catch { return nil }
    }

    private func discard(_ i: In) {
        i.verification.cancel()
        try? i.handle?.close(); i.handle = nil
        try? FileManager.default.removeItem(at: i.part)
        try? FileManager.default.removeItem(at: i.part.deletingPathExtension().appendingPathExtension("json"))
    }

    private func finish(_ o: Out, _ state: TransferInfo.State, _ error: String?) {
        guard !info(o).finished else { return }
        o.state = state; o.error = error; o.inflight.removeAll()
        if state != .done { o.verification.cancel() }
        if state == .failed, o.accepted {
            server?.sendAction(FileCancel(fileId: o.fileId, reason: "failed"), to: o.deviceId)
        }
        startPending(to: o.deviceId)
        try? o.handle?.close(); o.handle = nil
        if state != .done, let error { Log.write("sending \(o.name) \(state): \(error)") } else if state == .done { Log.write("sent \(o.name)") }
        publish(force: true)
        if let dir = o.destDir {
            if o.deviceId == server?.selectedDeviceId { onUploadFinished?(dir) }
        } else { notifyFinished(info(o)) }
    }

    private func notifyFinished(_ t: TransferInfo) {
        guard let n = notifier else { return }
        DispatchQueue.main.async { n.fileFinished(t) }
    }

    private var safeIncomingDirectory: Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: incoming.path)
        return attributes?[.type] as? FileAttributeType == .typeDirectory
    }

    private func cleanupPartials() {
        guard safeIncomingDirectory else { return }
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(at: incoming, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let stem = f.deletingPathExtension().lastPathComponent
            guard ["json", "xyncpart"].contains(f.pathExtension),
                  isProtocolId(stem) || (stem.count == 64 && stem.allSatisfy(\.isHexDigit)),
                  let attrs = try? fm.attributesOfItem(atPath: f.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  let date = attrs[.modificationDate] as? Date,
                  Date().timeIntervalSince(date) > Self.partialTTL else { continue }
            try? fm.removeItem(at: f)
        }
    }

    static func sha256(of url: URL, verification: Progress? = nil) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        do {
            // A pool for each piece: without it all of them, so the whole file, stay in memory until the end.
            while try autoreleasepool(invoking: {
                guard let d = try h.read(upToCount: 1 << 20), !d.isEmpty else { return false }
                hasher.update(data: d)
                return true
            }) {
                guard verification?.isCancelled != true else { return nil }
            }
        } catch { return nil }
        return Data(hasher.finalize()).hex
    }

    private func info(_ o: Out) -> TransferInfo {
        TransferInfo(fileId: o.fileId, name: o.name, size: o.size, outgoing: true, transferred: o.confirmed, state: o.state,
                     error: o.error, url: o.url, phoneName: server?.phoneName(o.deviceId) ?? "phone")
    }

    private func info(_ i: In) -> TransferInfo {
        TransferInfo(fileId: i.fileId, name: i.name, size: i.size, outgoing: false, transferred: i.written, state: i.state,
                     error: i.error, url: i.finalURL, phoneName: server?.phoneName(i.deviceId) ?? "phone")
    }

    private func publish(force: Bool = false) {
        guard force || Date().timeIntervalSince(lastPublish) > 0.25 else { return }
        lastPublish = Date()
        let finished = order.filter { id in (outs[id].map(info) ?? ins[id].map(info))?.finished == true }
        if finished.count > 20 { for id in finished.prefix(finished.count - 20) { order.removeAll { $0 == id }; outs[id] = nil; ins[id] = nil } }
        let list = order.reversed().compactMap { outs[$0].map(info) ?? ins[$0].map(info) }
        server?.mutateState { $0.transfers = list }
    }
}
