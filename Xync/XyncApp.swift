import AppKit
import XyncCore
import SwiftUI

@main
struct XyncApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra("Xync", image: "MenuBarIcon") {
            MenuView()
                .environmentObject(model)
        }
        .menuBarExtraStyle(.window)

        Window("Xync", id: "main") {
            MainWindow()
                .environmentObject(model)
                .environmentObject(model.contactPhotos)
        }
        .defaultSize(width: 900, height: 620)
    }
}

/// Connects XyncCore (networking on its own queue) to SwiftUI.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()
    enum Section: String, CaseIterable, Identifiable {
        case home, messages, calls, contacts, photos, files, notifications, settings
        var id: String { rawValue }
    }
    @Published private(set) var state = XyncState()
    @Published var section: Section = .home
    /// Set to a phone number to open Messages on that conversation (or a new message to it).
    @Published var composeTo: String?
    let server: XyncServer
    let clipboard = ClipboardSync()
    private let presenter = SystemNotificationPresenter()
    lazy var notifications = NotificationsFeature(presenter: presenter)
    lazy var files = FilesFeature(notifier: presenter)
    let sms = SmsFeature()
    let calls = CallsFeature()
    let phoneBook = PhoneBookFeature()
    let contactPhotos = ContactPhotos()
    lazy var phoneFiles = PhoneFilesFeature(files: files)
    lazy var photos = PhotosFeature(files: files)
    let photoLibrary = PhotosModel()
    let mirror = MirrorFeature()
    let wallpaper = WallpaperFeature(macImage: DesktopPicture.current)
    /// The phone's home-screen wallpaper and screen shape (§6.13), for the phone frame on Home.
    @Published private(set) var phoneWallpaper: NSImage?
    /// No phone yet: the window shows the setup wizard instead of the pages. Read from the saved pairings
    /// at launch, so a paired Mac never flashes the wizard; the wizard itself ends it once a phone is in.
    @Published var showSetup = (UserDefaults.standard.array(forKey: "pairedPhones") ?? []).isEmpty
    @Published private(set) var phoneScreen: CGSize?
    private lazy var mirrorWindow = MirrorWindowController(feature: mirror)
    private let callPanel = CallPanelController()
    private let pairingPanel = PairingPanelController()

    init() {
        server = XyncServer()
        server.onState = { [weak self] s in
            MainActor.assumeIsolated { self?.update(s) }
        }
        server.register(clipboard)
        server.register(notifications)
        server.register(files)
        server.register(phoneFiles)
        server.register(photos)
        photos.onLibrary = { [photoLibrary] l in
            DispatchQueue.main.async { MainActor.assumeIsolated { photoLibrary.set(l) } }
        }
        photos.onThumbs = { [photoLibrary] data, large in
            DispatchQueue.global(qos: .userInitiated).async {
                let images = PhotosModel.decode(data)
                DispatchQueue.main.async { MainActor.assumeIsolated { photoLibrary.add(images, large: large) } }
            }
        }
        photos.onMissing = { [photoLibrary] ids in
            DispatchQueue.main.async { MainActor.assumeIsolated { photoLibrary.addMissing(ids) } }
        }
        server.register(sms)
        server.register(phoneBook) // before calls: it watches call.state ended to refresh Recents
        phoneBook.onPhotos = { [contactPhotos] photos, large in
            DispatchQueue.main.async { MainActor.assumeIsolated { contactPhotos.add(photos, large: large) } }
        }
        server.register(calls)
        server.register(mirror)
        server.register(wallpaper)
        DesktopPicture.onFetched = { [wallpaper] in wallpaper.checkMacPicture() } // don't wait for the 10 s look
        wallpaper.onWallpaper = { [weak self] w in
            let image = w.jpeg.flatMap { NSImage(data: $0) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if w.screenWidth > 0, w.screenHeight > 0 { self?.phoneScreen = CGSize(width: w.screenWidth, height: w.screenHeight) }
                    self?.phoneWallpaper = image
                }
            }
        }
        presenter.onReveal = { url in NSWorkspace.shared.activateFileViewerSelecting([url]) }
        server.start()
        #if DEBUG
        // Testing aid: `open Xync.app --args -XyncPairingMode YES` starts in pairing mode.
        if UserDefaults.standard.bool(forKey: "XyncPairingMode") { server.startPairingMode() }
        #endif
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [server] _ in
            server.stop()
        }
    }

    private func update(_ s: XyncState) {
        state = s
        if s.phones.isEmpty, !showSetup { showSetup = true } // the last phone was removed
        pairingPanel.show(prompt: s.pairing, confirm: { [server] in server.confirmPairing() },
                          reject: { [server] in server.rejectPairing() })
        showCallPanel(s.call, error: s.callError)
        mirrorWindow.update(s.mirror, phoneName: connectedPhone?.name ?? "Phone", screen: phoneScreen)
    }

    var connectedPhone: XyncState.Phone? { state.phones.first { $0.connected } }

    /// Opens the "Xync" window without a SwiftUI environment (launch, URL hooks): SwiftUI lists
    /// every Window scene in the app's Window menu, so we trigger that item.
    func openMainWindow(_ section: Section = .home) {
        self.section = section
        for top in NSApp.mainMenu?.items ?? [] {
            for item in top.submenu?.items ?? [] where item.title == "Xync" {
                if let action = item.action { NSApp.sendAction(action, to: item.target, from: item); NSApp.activate(); return }
            }
        }
        Log.write("main window menu item not found")
    }

    #if DEBUG
    func playWindowSteps(_ steps: [String]) {
        Task { @MainActor in
            for step in steps {
                let main = { NSApp.windows.first { $0.identifier?.rawValue == "main" && $0.isVisible } }
                if step == "close" { main()?.close() } else if let s = Section(rawValue: step) { openMainWindow(s) }
                try? await Task.sleep(for: .seconds(1.2))
                let seps = (main()?.toolbar?.items ?? []).compactMap { $0 as? NSTrackingSeparatorToolbarItem }
                Log.write("window step \(step): separators attached \(seps.map { $0.splitView.window != nil }), top inset \(main()?.contentView?.safeAreaInsets.top ?? -1)")
            }
        }
    }
    func previewCall(_ call: CallInfo?) { showCallPanel(call, error: nil) }
    #endif

    /// The call card, with the caller's contact photo when the phone has one (asked for once, shown when it arrives).
    private func showCallPanel(_ call: CallInfo?, error: String?) {
        let contact = contactMatching(call?.number, in: state.phoneBook.contacts)
        if let c = contact, c.hasPhoto == true, contactPhotos.small[c.contactId] == nil { phoneBook.requestPhotos([c.contactId], large: false) }
        callPanel.show(call: call, error: error, calls: calls, extras: callExtras, photos: contactPhotos, contactId: contact?.contactId)
    }

    private var callExtras: CallExtras {
        CallExtras(message: { [weak self] n in self?.compose(to: n) },
                   phoneScreen: { [weak self] in self?.openMirror() },
                   openApp: { [weak self] in self?.openMainWindow(.home) })
    }

    /// Open Messages on that number's conversation, or a new message to it.
    func compose(to number: String) {
        composeTo = number
        openMainWindow(.messages)
    }

    func openMirror() { mirrorWindow.open(phoneName: connectedPhone?.name ?? "Phone") }
}

/// Handles xync://send?file=/path&file=/path (used by the Finder Share extension).
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // First run (no phone yet): show the window with the 3 setup steps instead of only a menu bar icon.
        // Ask the pairing store itself: the published state may not list the paired phones yet this early.
        MainActor.assumeIsolated { AppModel.shared.server }.hasPairedPhones { paired in
            if !paired { MainActor.assumeIsolated { AppModel.shared.openMainWindow() } }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        #if DEBUG
        // Testing aid: xync://debug?sms=threads | xync://debug?sms=first (opens the newest conversation)
        for url in urls where url.scheme == "xync" && url.host == "debug" {
            let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            MainActor.assumeIsolated {
                let m = AppModel.shared
                switch q.first(where: { $0.name == "sms" })?.value {
                case "threads": m.sms.refreshThreads()
                case "first": if let t = m.state.sms.threads.first { m.sms.loadMessages(t.threadId); if let a = t.addresses.first { m.compose(to: a) } }
                default: break
                }
                // xync://debug?call=ringing|active|end : preview the call window without a real call
                if let c = q.first(where: { $0.name == "call" })?.value {
                    // ringing | active | muted (active, microphone muted) | end
                    let info = CallInfo.State(rawValue: c == "muted" ? "active" : c).map {
                        CallInfo(state: $0, number: "+91 98765 43210", contactName: "Test Caller", phoneName: m.phoneName, since: Date(), muted: c == "muted")
                    }
                    m.previewCall(info)
                }
                // xync://debug?dialer=98765 : open the Calls keypad with those digits typed
                if let d = q.first(where: { $0.name == "dialer" })?.value {
                    NotificationCenter.default.post(name: .xyncDebugDialer, object: d)
                }
                // xync://debug?contactsLetter=B : scroll the Contacts list to that letter
                if let l = q.first(where: { $0.name == "contactsLetter" })?.value {
                    NotificationCenter.default.post(name: .xyncDebugContactsLetter, object: l)
                }
                // xync://debug?fs=<path> : list a phone folder (§6.11), e.g. fs=primary/DCIM (logs counts only)
                if let p = q.first(where: { $0.name == "fs" })?.value { m.phoneFiles.list(p) }
                // xync://debug?photo=12 : open the 12th photo (from 0) in the big view (Photos page must be showing)
                if let i = q.first(where: { $0.name == "photo" })?.value.flatMap(Int.init) {
                    NotificationCenter.default.post(name: .xyncDebugPhoto, object: i)
                }
                // xync://debug?window=home|messages|calls|contacts|files|notifications|settings
                if let w = q.first(where: { $0.name == "window" })?.value, let sec = AppModel.Section(rawValue: w) { m.openMainWindow(sec) }
                // xync://debug?seq=home,close,messages  ·  opens / closes the main window step by step and logs its toolbar
                if let steps = q.first(where: { $0.name == "seq" })?.value?.split(separator: ",").map(String.init) { m.playWindowSteps(steps) }
                // xync://debug?mirror=open|stop|home|back  ·  xync://debug?tap=0.5,0.5
                switch q.first(where: { $0.name == "mirror" })?.value {
                case "open": m.openMirror()
                case "stop": m.mirror.stop()
                case let k? where ["home", "back", "recents"].contains(k): m.mirror.key(k)
                default: break
                }
                if let t = q.first(where: { $0.name == "tap" })?.value?.split(separator: ","), t.count == 2,
                   let x = Double(t[0]), let y = Double(t[1]) { m.mirror.tap(x: x, y: y) }
                // xync://debug?drag=x1,y1,x2,y2 : a live finger drag over 300 ms
                if let d = q.first(where: { $0.name == "drag" })?.value?.split(separator: ",").compactMap({ Double($0) }), d.count == 4 {
                    m.mirror.touch("down", x: d[0], y: d[1])
                    for i in 1...18 {
                        let f = Double(i) / 18
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016 * Double(i)) {
                            m.mirror.touch(i == 18 ? "up" : "move", x: d[0] + (d[2] - d[0]) * f, y: d[1] + (d[3] - d[1]) * f)
                        }
                    }
                }
            }
        }
        #endif
        for url in urls where url.scheme == "xync" && url.host == "send" {
            let files = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .filter { $0.name == "file" }.compactMap(\.value).map { URL(fileURLWithPath: $0) } ?? []
            Log.write("share extension: \(files.count) file(s)")
            MainActor.assumeIsolated { AppModel.shared.files.send(files) }
        }
    }
}
