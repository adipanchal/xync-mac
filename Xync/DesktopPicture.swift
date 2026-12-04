import AppKit
import XyncCore
import Photos

/// This Mac's desktop picture as a file, for the phone (§6.13).
///
/// A wallpaper chosen from the Photos app has no file: macOS only stores the photo's id, and
/// `NSWorkspace.desktopImageURL` then answers with the system default picture. For those, the photo is
/// fetched from the library (needs Photos access, asked once) and kept in Caches; until it's there, the
/// default picture is used and WallpaperFeature's 10-second check sends the real one once it appears.
enum DesktopPicture {
    private static let queue = DispatchQueue(label: "xync.desktop-picture", qos: .utility)
    private static var fetching: Set<String> = [] // queue only
    /// Called (on any thread) once a photo from the library is ready, so it goes to the phone right away.
    static var onFetched: (() -> Void)?

    /// Called on the main thread; never blocks.
    static func current() -> URL? {
        if let id = photosAssetId() {
            let file = cacheFile(for: id)
            if FileManager.default.fileExists(atPath: file.path) { return file }
            fetch(id, to: file)
        }
        return WallpaperFeature.desktopImage()
    }

    /// The Photos item behind the desktop picture, if that's where it comes from.
    static func photosAssetId() -> String? {
        let index = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")
        guard let data = try? Data(contentsOf: index),
              let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        for scope in ["AllSpacesAndDisplays", "SystemDefault"] {
            guard let desktop = (root[scope] as? [String: Any])?["Desktop"] as? [String: Any],
                  let choice = ((desktop["Content"] as? [String: Any])?["Choices"] as? [[String: Any]])?.first else { continue }
            guard choice["Provider"] as? String == "com.apple.wallpaper.extension.photos",
                  let config = choice["Configuration"] as? Data,
                  let c = try? PropertyListSerialization.propertyList(from: config, format: nil) as? [String: Any],
                  let id = c["identifier"] as? String, !id.isEmpty else { return nil }
            return id
        }
        return nil
    }

    private static func cacheFile(for id: String) -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("com.theadidev.xync.mac/desktop", isDirectory: true)
        let safe = id.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return dir.appendingPathComponent("photos-\(safe).img")
    }

    private static func fetch(_ id: String, to file: URL) {
        queue.async {
            guard !fetching.contains(id) else { return }
            fetching.insert(id)
            authorized { ok in
                queue.async {
                    defer { fetching.remove(id) }
                    guard ok else { Log.write("desktop picture: no Photos access, sending the default"); return }
                    let localId = id.contains("/") ? id : "\(id)/L0/001"
                    guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localId], options: nil).firstObject else {
                        Log.write("desktop picture: photo not found in the library"); return
                    }
                    let options = PHImageRequestOptions()
                    options.isSynchronous = true
                    options.isNetworkAccessAllowed = true // may be in iCloud only
                    options.deliveryMode = .highQualityFormat
                    options.version = .current
                    var bytes: Data?
                    PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in bytes = data }
                    guard let bytes else { Log.write("desktop picture: couldn't load the photo"); return }
                    do {
                        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                        // only the current picture is kept
                        for old in (try? FileManager.default.contentsOfDirectory(at: file.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? [] {
                            try? FileManager.default.removeItem(at: old)
                        }
                        try bytes.write(to: file, options: .atomic)
                        Log.write("desktop picture: from Photos, \(bytes.count) bytes")
                        onFetched?()
                    } catch {
                        Log.write("desktop picture: couldn't save: \(error.localizedDescription)")
                    }
                }
            }
        }
    }

    private static func authorized(_ done: @escaping (Bool) -> Void) {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized, .limited: done(true)
        case .notDetermined: PHPhotoLibrary.requestAuthorization(for: .readWrite) { done($0 == .authorized || $0 == .limited) }
        default: done(false)
        }
    }
}
