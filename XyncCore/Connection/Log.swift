import Foundation

/// Diagnostic log: ~/Library/Logs/Xync/xync.log (also NSLog). Rotates at 2 MB.
public enum Log {
    /// Unit tests (XCTest loaded) log to a temp file so they never mix into the app's log.
    public static let url: URL = NSClassFromString("XCTestCase") != nil
        ? FileManager.default.temporaryDirectory.appendingPathComponent("xync-tests.log")
        : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Xync/xync.log")
    private static let queue = DispatchQueue(label: "xync.log")
    private static let formatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"; return f
    }()

    public static func write(_ message: String) {
        #if DEBUG
        NSLog("[Xync] %@", message)
        let line = "\(formatter.string(from: Date())) \(message)\n"
        queue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 2_000_000 {
                try? fm.removeItem(at: url.appendingPathExtension("1"))
                try? fm.moveItem(at: url, to: url.appendingPathExtension("1"))
            }
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
        #endif
    }
}
