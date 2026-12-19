import AppKit
import ImageIO

/// The phone's home-screen wallpaper and screen shape (PROTOCOL.md §6.13), for drawing the phone on the Mac.
public struct PhoneWallpaper: Equatable, Sendable {
    public let deviceId: String
    /// JPEG of the wallpaper, nil when the phone couldn't send one (`error`).
    public let jpeg: Data?
    /// The phone's display in portrait, in pixels.
    public let screenWidth: Int
    public let screenHeight: Int
    public let error: String?
}

/// Asks each phone for its wallpaper at every connection and whenever it changed (a request, not queued; 15 s timeout).
/// Kept out of XyncState: it carries a picture. Also sends this Mac's desktop picture to the phone.
public final class WallpaperFeature: XyncFeature {
    private weak var server: XyncServer?
    private var pending: [String: String] = [:] // wallpaper.get id -> deviceId

    /// Called on the server queue when a phone answered.
    public var onWallpaper: ((PhoneWallpaper) -> Void)?

    /// The file of this Mac's desktop picture (asked on the main thread).
    private let macImage: () -> URL?
    private let worker = DispatchQueue(label: "xync.wallpaper", qos: .utility)
    private var macKey: String? // worker only: what `macPicture` was made from
    private var macPicture: MacPicture? // worker only
    private var timer: DispatchSourceTimer?

    public init(macImage: @escaping () -> URL? = WallpaperFeature.desktopImage) { self.macImage = macImage }
    deinit { timer?.cancel() }

    public func selectionChanged() {
        pending.removeAll()
    }

    public func attach(to server: XyncServer) {
        self.server = server
        // macOS doesn't announce a new desktop picture, so look now and then while a phone is connected.
        let t = DispatchSource.makeTimerSource(queue: server.queue)
        t.schedule(deadline: .now() + 10, repeating: 10, leeway: .seconds(2))
        t.setEventHandler { [weak self] in
            guard let self, self.server?.selectedConnected != nil else { return }
            sendMac(to: nil)
        }
        t.resume()
        timer = t
    }

    /// A new session: ask for the phone's wallpaper and send the Mac's.
    public func peerSnapshot(_ snapshot: SyncSnapshot, from deviceId: String) {
        request(deviceId)
        sendMac(to: deviceId)
    }

    // MARK: - This Mac's desktop picture

    /// The desktop picture may have changed (any thread): send it now if it did.
    public func checkMacPicture() {
        server?.queue.async { [self] in
            if server?.selectedConnected != nil { sendMac(to: nil) }
        }
    }

    struct MacPicture { let jpeg: Data, width: Int, height: Int }

    /// Check the selection again after background image processing.
    private func sendMac(to deviceId: String?) {
        guard let generation = server?.selectionID else { return }
        DispatchQueue.main.async { [self] in
            let url = macImage()
            worker.async { [self] in
                let a = url.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path) }
                let key = "\(url?.path ?? "")|\(a?[.modificationDate] as? Date ?? .distantPast)|\(a?[.size] as? Int ?? 0)"
                let changed = key != macKey
                if changed {
                    macKey = key
                    macPicture = url.flatMap(Self.picture)
                    Log.write("mac wallpaper: \(macPicture.map { "\($0.jpeg.count) bytes, \($0.width)x\($0.height)" } ?? "none readable")")
                }
                guard deviceId != nil || changed else { return }
                let p = macPicture
                server?.queue.async { [weak self] in
                    guard let server = self?.server, server.selectionID == generation,
                          let d = server.selectedConnected, deviceId == nil || d == deviceId else { return }
                    server.send(WallpaperMac(width: p?.width, height: p?.height, payloadSize: p?.jpeg.count ?? 0), payload: p?.jpeg ?? Data(), to: d)
                }
            }
        }
    }

    /// The desktop picture of the built-in display, else of the main one.
    public static func desktopImage() -> URL? {
        let builtIn = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID).map { CGDisplayIsBuiltin($0) != 0 } ?? false
        }
        return (builtIn ?? NSScreen.screens.first).flatMap { NSWorkspace.shared.desktopImageURL(for: $0) }
    }

    /// Scaled to at most 800 px and 300 KiB (§6.13); nil if the file isn't a readable picture.
    static func picture(_ url: URL) -> MacPicture? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 800]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        for quality in [0.85, 0.7, 0.5, 0.3] {
            let data = NSMutableData()
            guard let d = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(d, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            if CGImageDestinationFinalize(d), data.length <= 300 * 1024 { return MacPicture(jpeg: data as Data, width: image.width, height: image.height) }
        }
        return nil
    }

    // MARK: - The phone's wallpaper

    /// Ask the selected phone again (any thread).
    public func refresh() {
        server?.forSelection { [self] in if let d = server?.selectedConnected { request(d) } }
    }

    private func request(_ deviceId: String) {
        guard let server else { return }
        let m = WallpaperGet()
        pending[m.id] = deviceId
        server.send(m, to: deviceId)
        server.queue.asyncAfter(deadline: .now() + 15) { [weak self] in self?.pending.removeValue(forKey: m.id) }
    }

    public func handle(_ message: any XyncMessage, payload: Data, from deviceId: String) -> FeatureResult {
        if message is WallpaperChanged { request(deviceId); return .handled(nil) }
        guard let w = message as? Wallpaper else { return .notMine }
        guard pending[w.refId] == deviceId, pending.removeValue(forKey: w.refId) != nil else { return .handled(nil) }
        let jpeg = w.error == nil && !payload.isEmpty ? payload : nil
        Log.write("wallpaper: \(jpeg.map { "\($0.count) bytes" } ?? (w.error ?? "none")), screen \(w.screenWidth)x\(w.screenHeight)")
        onWallpaper?(PhoneWallpaper(deviceId: deviceId, jpeg: jpeg, screenWidth: w.screenWidth, screenHeight: w.screenHeight, error: w.error))
        return .handled(nil)
    }
}
