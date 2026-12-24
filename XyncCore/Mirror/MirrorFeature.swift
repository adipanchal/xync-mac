import CoreVideo
import Foundation

public struct MirrorInfo: Equatable {
    public enum Status: Equatable { case idle, requesting, streaming, ended(String) }
    public var status = Status.idle
    public var width = 0
    public var height = 0
    public var canControl = false
    public var fps = 0.0
    /// Network round trip to the phone while mirroring, ms.
    public var rttMs: Int?

    public init(status: Status = .idle) { self.status = status }

    static func validSize(width: Int, height: Int) -> Bool {
        (16...1080).contains(min(width, height)) && max(width, height) <= 1920
    }
}

/// Screen mirroring on the Mac (PROTOCOL.md §6.9): start/stop, H.264 decode, input to the phone.
public final class MirrorFeature: XyncFeature {
    public let decoder = H264Decoder()
    /// Decoded frames for the window (called on a VideoToolbox thread).
    public var onFrame: ((CVPixelBuffer) -> Void)? {
        get { decoder.onFrame }
        set { decoder.onFrame = newValue }
    }

    private weak var server: XyncServer?
    private var deviceId: String?
    private var info = MirrorInfo()
    private var lastKeyframeRequest = Date.distantPast
    private var fpsTimer: DispatchSourceTimer?
    private var lastCount = 0
    private var logTick = 0
    private var retriedBusy = false
    private var lastStop = Date.distantPast

    private let files: FilesFeature?
    private let dragFolder: URL
    /// Something on the phone's screen is being dragged that the Mac could take (called on the server queue).
    public var onPhoneDrag: ((Bool) -> Void)?
    private var take: (id: String, done: (Result<PhoneDrag, PhoneDrag.Failure>) -> Void)?
    private var drags: [String: PhoneDrag] = [:]

    /// `files` receives items dragged off the phone's screen; without it that's off.
    public init(files: FilesFeature? = nil,
                dragFolder: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("com.theadidev.xync.mac/Dragged", isDirectory: true)) {
        self.files = files
        self.dragFolder = dragFolder
    }

    // Stop unattended captures even when another phone is selected.
    public var handlesAllPhones: Bool { true }

    public func selectionChanged() {
        endDrags()
        if let phone = deviceId { sendStop("closed", to: phone) }
        finish(.idle)
    }

    public func disconnected(_ phone: String) {
        guard deviceId == phone else { return }
        endDrags()
        finish(.ended("Connection lost"))
    }

    private var requestID: String?
    private func begin(_ server: XyncServer, _ phone: String) {
        let start = MirrorStart(maxHeight: 1080, fps: 60)
        requestID = start.id
        server.sendAction(start, to: phone)
    }

    public func attach(to server: XyncServer) {
        self.server = server
        decoder.onError = { [weak self] in self?.server?.queue.async { self?.requestKeyframe() } }
        files?.addPullHandler(.init(destination: { [weak self] id, relPath in self?.drags[id]?.destination(relPath) },
                                    finished: { [weak self] id, saved in
                                        guard let self, let drag = self.drags[id] else { return }
                                        drag.finished(saved)
                                        if drag.isSettled { self.drags[id] = nil }
                                    }))
        cleanDragFolder()
    }

    // MARK: UI (any thread)

    public func start() {
        server?.forSelection { [self] in
            if info.status == .streaming || info.status == .requesting { return } // already on
            guard let server, let phone = server.selectedConnected else {
                info.status = .ended("Phone not connected"); publish(); return
            }
            deviceId = phone
            retriedBusy = false
            info = MirrorInfo(status: .requesting)
            publish()
            begin(server, phone)
            startFpsTimer()
        }
    }

    public func stop() {
        server?.forSelection { [self] in
            if let d = deviceId, info.status == .streaming || info.status == .requesting { sendStop("closed", to: d) }
            finish(.idle)
        }
    }

    public func tap(x: Double, y: Double) { input(InputTap(x: x, y: y)) }
    public func swipe(x1: Double, y1: Double, x2: Double, y2: Double, durationMs: Int) {
        input(InputSwipe(x1: x1, y1: y1, x2: x2, y2: y2, durationMs: durationMs))
    }
    public func key(_ k: String) { input(InputKey(key: k)) }
    /// Live touch (PROTOCOL.md §6.9): "down" | "move" | "up".
    public func touch(_ action: String, x: Double, y: Double) { input(InputTouch(action: action, x: x, y: y)) }

    /// Types into the phone's text field; long text goes in pieces.
    public func type(_ text: String) {
        var rest = Substring(text)
        while !rest.isEmpty {
            var end = rest.startIndex, count = 0
            while end < rest.endIndex, count + rest[end].utf16.count <= 10_000 || count == 0 { // the phone counts UTF-16
                count += rest[end].utf16.count
                end = rest.index(after: end)
            }
            input(InputText(text: String(rest[..<end])))
            rest = rest[end...]
        }
    }

    /// Enter, erase, arrows…: `action` and `by` as in PROTOCOL.md §6.9.
    public func edit(_ action: String, by: String? = nil, shift: Bool = false) {
        input(InputEdit(action: action, by: by, shift: shift ? true : nil))
    }

    // MARK: dragging items off the phone's screen

    /// The pointer left the window with an item: the phone lets go of it and sends it. `done` is called once, on any thread.
    public func takeDrag(_ done: @escaping (Result<PhoneDrag, PhoneDrag.Failure>) -> Void) {
        server?.forSelection(otherwise: { done(.failure(.nothing)) }) { [self] in
            guard files != nil, take == nil, info.status == .streaming, info.canControl, let d = deviceId, let server else { done(.failure(.nothing)); return }
            let m = MirrorDragTake()
            take = (m.id, done)
            server.send(m, to: d)
            server.queue.asyncAfter(deadline: .now() + 4) { [weak self] in
                guard let self, self.take?.id == m.id else { return }
                self.take = nil
                done(.failure(.nothing))
            }
        }
    }

    /// Dropped nowhere: stop copying.
    public func cancelDrag(_ drag: PhoneDrag) {
        server?.queue.async { [self] in
            guard drags.removeValue(forKey: drag.id) != nil else { return }
            files?.cancelPull(drag.id)
            drag.failAll()
        }
    }

    private func received(_ m: MirrorDragItems) {
        guard let t = take, t.id == m.refId else { return }
        take = nil
        guard !m.items.isEmpty, m.items.count <= 100 else {
            Log.write("mirror: nothing to take from the phone (\(m.error ?? "empty"))")
            t.done(.failure(m.error == "permission_denied" ? .notReadable : .nothing))
            return
        }
        let drag = PhoneDrag(id: m.refId, items: m.items, directory: dragFolder.appendingPathComponent(UUID().uuidString, isDirectory: true))
        drags[m.refId] = drag
        Log.write("mirror: taking \(m.items.count) dragged item(s), \(drag.totalSize) bytes")
        t.done(.success(drag))
    }

    private func endDrags() {
        let open = drags.values
        drags = [:]
        open.forEach { $0.failAll() }
        if let t = take { take = nil; t.done(.failure(.nothing)) }
    }

    /// Apps may still read a dropped file a while after the drop, so copies stay for a day.
    private func cleanDragFolder() {
        let fm = FileManager.default
        for url in (try? fm.contentsOfDirectory(at: dragFolder, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
            let made = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            if Date().timeIntervalSince(made) > 24 * 3600 { try? fm.removeItem(at: url) }
        }
    }

    private func input(_ m: any XyncMessage) {
        server?.forSelection { [self] in
            guard info.status == .streaming, info.canControl, let d = deviceId else { return }
            server?.send(m, to: d)
        }
    }

    // MARK: phone -> Mac

    public func handle(_ message: any XyncMessage, payload: Data, from deviceId: String) -> FeatureResult {
        // may arrive just after the window was closed
        if let m = message as? MirrorDragItems { received(m); return .handled(nil) }
        guard deviceId == self.deviceId, info.status == .streaming || info.status == .requesting else {
            if message is MirrorFrame, Date().timeIntervalSince(lastStop) > 2 { sendStop("closed", to: deviceId) }
            return .notMine
        }
        switch message {
        case let c as MirrorConfig:
            guard MirrorInfo.validSize(width: c.width, height: c.height) else {
                sendStop("closed", to: deviceId)
                finish(.ended("Invalid screen size from the phone"))
                return .handled(nil)
            }
            info.width = c.width; info.height = c.height; info.canControl = c.canControl ?? false
            Log.write("mirror: \(c.width)x\(c.height)" + (info.canControl ? "" : " (no control)"))
            publish()
        case let f as MirrorFrame:
            guard info.status == .streaming, info.width > 0 else { return .handled(nil) }
            decoder.decode(annexB: payload, ptsUs: f.ptsUs)
        case let d as MirrorDrag:
            onPhoneDrag?(d.active)
        case let s as MirrorStop:
            lastStop = Date()
            finish(.ended(s.reason == "user_stopped" ? "Stopped on the phone" : s.reason == "disconnected" ? "Connection lost" : "Mirroring stopped"))
        default:
            return .notMine
        }
        return .handled(nil)
    }

    /// New session: a capture left over from before (this app restarted, connection lost) has nobody watching.
    public func peerSnapshot(_ snapshot: SyncSnapshot, from deviceId: String) {
        if self.deviceId != deviceId { sendStop("closed", to: deviceId) }
    }

    public func actionCompleted(_ message: any XyncMessage, ok: Bool, error: String?, deviceId: String) {
        guard message is MirrorStart, message.id == requestID, deviceId == self.deviceId, info.status == .requesting else { return }
        if ok { info.status = .streaming; publish() }
        else if error == "busy", !retriedBusy, let server {
            // the phone still captures for a session we lost (e.g. this app restarted): end it, then start afresh (§6.9)
            retriedBusy = true
            sendStop("restart", to: deviceId)
            server.queue.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.info.status == .requesting, self.requestID == message.id, self.retriedBusy else { return }
                self.begin(server, deviceId)
            }
            return
        } else {
            if error == "expired" { sendStop("closed", to: deviceId) }
            finish(.ended(error == "rejected" ? "Declined on the phone" : error == "busy" ? "The phone is already mirroring"
                : error == "expired" ? "No answer from the phone (allow mirroring there within a minute)"
                : error == "permission_denied" ? "Screen mirroring is off in Xync on the phone" : "The phone couldn't start mirroring"))
        }
    }

    // MARK: helpers

    private func finish(_ status: MirrorInfo.Status) {
        deviceId = nil
        requestID = nil
        stopFpsTimer()
        decoder.invalidate()
        info = MirrorInfo(status: status)
        publish()
    }

    private func sendStop(_ reason: String, to phone: String) {
        lastStop = Date()
        server?.send(MirrorStop(reason: reason), to: phone)
    }

    private func requestKeyframe() {
        guard Date().timeIntervalSince(lastKeyframeRequest) > 1, let d = deviceId, info.status == .streaming else { return }
        lastKeyframeRequest = Date()
        server?.send(MirrorKeyframe(), to: d)
    }

    private func startFpsTimer() {
        stopFpsTimer()
        lastCount = decoder.decodedFrames
        guard let q = server?.queue else { return }
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            if self.info.status == .streaming, let d = self.deviceId, self.server?.connectedPhones.contains(d) != true {
                self.disconnected(d)
                return
            }
            let n = self.decoder.decodedFrames
            self.info.fps = Double(n - self.lastCount)
            self.lastCount = n
            self.logTick += 1
            if let d = self.deviceId, self.info.status == .streaming {
                self.info.rttMs = self.server?.rtt(for: d)
                if self.logTick % 2 == 0 { self.server?.ping(d) }
            }
            if self.logTick % 5 == 0, self.info.status == .streaming {
                Log.write("mirror: \(Int(self.info.fps)) fps decoded, \(n) total, round trip \(self.info.rttMs.map { "\($0) ms" } ?? "–")")
            }
            self.publish()
        }
        t.resume()
        fpsTimer = t
    }

    private func stopFpsTimer() { fpsTimer?.cancel(); fpsTimer = nil; info.fps = 0 }

    private func publish() {
        let i = info
        server?.mutateState { $0.mirror = i }
    }
}
