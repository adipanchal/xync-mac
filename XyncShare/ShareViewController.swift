import AppKit
import UniformTypeIdentifiers

/// Finder → Share → "Send to Phone": hands the selected files to the Xync app via xync://send.
/// (The extension is sandboxed; it only passes paths, the unsandboxed app reads the files.)
final class ShareViewController: NSViewController {
    override func loadView() { view = NSView(frame: .zero) }

    override func viewDidAppear() {
        super.viewDidAppear()
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        var paths: [String] = []
        let group = DispatchGroup()
        let lock = NSLock()
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url { lock.withLock { paths.append(url.path) } }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            var c = URLComponents()
            c.scheme = "xync"
            c.host = "send"
            c.queryItems = paths.map { URLQueryItem(name: "file", value: $0) }
            if let url = c.url, !paths.isEmpty { NSWorkspace.shared.open(url) }
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
    }
}
