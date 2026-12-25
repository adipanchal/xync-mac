import AppKit
import Combine
import Security
import XyncCore
import SwiftUI

@main
struct XyncApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared
    @AppStorage(AppModel.menuBarKey) private var showInMenuBar = true

    init() {
        // macOS remembers a status item that was hidden (as it is during the setup wizard) and restores it
        // hidden at the next launch, even when we insert it. Our own setting decides, so forget what macOS kept.
        let d = UserDefaults.standard
        if d.object(forKey: AppModel.menuBarKey) as? Bool ?? true {
            for key in d.dictionaryRepresentation().keys where key.hasPrefix("NSStatusItem Visible") { d.removeObject(forKey: key) }
        }
    }

    var body: some Scene {
        // hidden until the first setup is done, and whenever it's switched off in Settings
        MenuBarExtra("Xync", image: "MenuBarIcon", isInserted: Binding(
            get: { showInMenuBar && !model.firstSetup },
            set: { if !model.firstSetup { showInMenuBar = $0 } } // ⌘-dragged out of the menu bar
        )) {
            MenuView()
                .id(model.state.selectionID)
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
    /// UserDefaults: the menu bar icon is on (Settings → General).
    static let menuBarKey = "showMenuBarIcon"
    enum Section: String, CaseIterable, Identifiable {
        case home, messages, calls, contacts, photos, files, notifications, settings
        var id: String { rawValue }
    }
    @Published private(set) var state = XyncState()
    @Published var section: Section = .home
    /// Set to a phone number to open Messages on that conversation (or a new message to it).
    @Published var composeTo: String?
    /// The "Activate Xync" sheet, with this key typed in ("" = empty). nil: not shown.
    @Published var licenseSheet: String?
    let server: XyncServer
    /// The 14-day trial and the license key: syncing stops while it's locked (PROTOCOL.md §4.13).
    let license = LicenseManager()
    private var licenseWatch: AnyCancellable?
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
    lazy var mirror = MirrorFeature(files: files)
    let wallpaper = WallpaperFeature(macImage: DesktopPicture.current)
    /// The phone's home-screen wallpaper and screen shape (§6.13), for the phone frame on Home.
    @Published private(set) var phoneWallpaper: NSImage?
    /// No phone yet: the window shows the setup wizard instead of the pages. Read from the saved pairings
    /// at launch, so a paired Mac never flashes the wizard.
    @Published var showSetup = PairingStore().phones.isEmpty   // stored as JSON data, so read it the way the store does
    /// No phone was ever connected: no menu bar icon yet. Removing the phone later shows the wizard again but keeps the
    /// icon, or Xync would seem to have quit once its window is closed.
    @Published private(set) var firstSetup = PairingStore().phones.isEmpty && !UserDefaults.standard.bool(forKey: "setupDone")
    @Published private(set) var phoneScreen: CGSize?
    let player = PlayerFeature()
    /// What the phone is playing (§6.14); nil = nothing.
    @Published private(set) var nowPlaying: NowPlaying?
    /// The phone's volume, also while nothing plays; nil = it can't be changed from here.
    @Published private(set) var phoneVolume: Int?
    /// When Home's sections last had something new, for its automatic order. Not published: Home reads it when it opens.
    private(set) var homeActivity = HomeActivityLog()
    /// `nowPlaying`'s artwork, decoded once per picture.
    @Published private(set) var nowPlayingArt: NSImage?
    let findPhone = FindPhoneFeature()
    /// The phone was asked to ring (§6.15) and hasn't stopped yet, as far as the Mac knows.
    @Published private(set) var phoneRinging = false
    /// The phone just refused to ring: Find my phone is switched off there. Goes away after a few seconds.
    @Published private(set) var ringRefused = false
    private lazy var mirrorWindow = MirrorWindowController(feature: mirror)
    private let callPanel = CallPanelController()
    private let pairingPanel = PairingPanelController()

    init() {
        #if DEBUG
        // Testing aid: `Xync -XyncEphemeralIdentity YES` runs with a throwaway identity (no Keychain prompt)
        server = UserDefaults.standard.bool(forKey: "XyncEphemeralIdentity") ? XyncServer(identity: IdentityStore(ephemeral: ())) : XyncServer()
        #else
        server = XyncServer()
        #endif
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
            DispatchQueue.main.async {
                let generation = photoLibrary.generation
                DispatchQueue.global(qos: .userInitiated).async {
                    let images = PhotosModel.decode(data)
                    DispatchQueue.main.async {
                        if generation == photoLibrary.generation { photoLibrary.add(images, large: large) }
                    }
                }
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
        server.register(player)
        player.onChange = { [weak self] p in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if p?.deviceId != self.nowPlaying?.deviceId || p?.artKey != self.nowPlaying?.artKey ||
                        (p?.artwork == nil) != (self.nowPlayingArt == nil) {
                        self.nowPlayingArt = p?.artwork.flatMap { NSImage(data: $0) }
                    }
                    self.homeActivity.player(p)
                    self.nowPlaying = p
                }
            }
        }
        player.onVolume = { [weak self] v in
            DispatchQueue.main.async { MainActor.assumeIsolated { if self?.phoneVolume != v { self?.phoneVolume = v } } }
        }
        server.register(findPhone)
        findPhone.onChange = { [weak self] on in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.phoneRinging = on } }
        }
        findPhone.onFailed = { [weak self] error in
            guard error == "permission_denied" else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.ringRefused = true } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { MainActor.assumeIsolated { self?.ringRefused = false } }
        }
        presenter.onReveal = { url in NSWorkspace.shared.activateFileViewerSelecting([url]) }
        server.setLocked(license.status.locked) // before start, so a locked Mac never syncs
        licenseWatch = license.$status.dropFirst().removeDuplicates().sink { [weak self] status in
            guard let self else { return }
            let wasLocked = self.license.status.locked // still the old value in willSet
            self.objectWillChange.send()
            self.server.setLocked(status.locked)
            if status.locked, !wasLocked { self.openMainWindow() } // the trial just ran out: say so
        }
        license.startTimer()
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
        let hadPhones = !state.phones.isEmpty
        if state.selectionID != s.selectionID {
            composeTo = nil
            phoneScreen = nil
            phoneWallpaper = nil
            photoLibrary.reset()
            contactPhotos.reset()
        }
        homeActivity.transfers(state.transfers, s.transfers)
        state = s
        if !s.phones.isEmpty, !hadPhones { UserDefaults.standard.set(true, forKey: "setupDone") }
        // the last phone was removed (not the empty list before the saved phones load at launch)
        if hadPhones, s.phones.isEmpty, !showSetup { showSetup = true }
        if showSetup, !hadPhones, !s.phones.isEmpty {
            // Finish setup even if the user closed the window while scanning the code.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
                guard let self, self.showSetup, !self.state.phones.isEmpty else { return }
                withAnimation(.easeInOut(duration: 0.35)) {
                    self.section = .home
                    self.showSetup = false
                    self.firstSetup = false
                }
            }
        }
        pairingPanel.show(prompt: s.pairing, confirm: { [server] in server.confirmPairing(connectionId: $0) },
                          reject: { [server] in server.rejectPairing(connectionId: $0) })
        showCallPanel(s.call, error: s.callError)
        mirrorWindow.update(s.mirror, phoneName: connectedPhone?.name ?? "Phone", screen: phoneScreen)
    }

    var connectedPhone: XyncState.Phone? { state.selectedPhone.flatMap { $0.connected ? $0 : nil } }

    /// Opens the "Xync" window without a SwiftUI environment (launch, URL hooks): SwiftUI lists
    /// every Window scene in the app's Window menu, so we trigger that item.
    func openMainWindow(_ section: Section = .home, tries: Int = 20) {
        self.section = section
        if let w = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" && $0.isVisible }) {
            w.makeKeyAndOrderFront(nil); NSApp.activate(); return
        }
        for top in NSApp.mainMenu?.items ?? [] {
            for item in top.submenu?.items ?? [] where item.title == "Xync" {
                if let action = item.action { NSApp.sendAction(action, to: item.target, from: item); NSApp.activate(); return }
            }
        }
        // No menu item: SwiftUI leaves it out while the menu bar icon is hidden (first setup, or switched
        // off). Ask SwiftUI's openWindow from a tiny invisible window instead.
        WindowOpener.open(id: "main")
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

    func openMirror() { mirrorWindow.open(phoneName: connectedPhone?.name ?? "Phone", screen: phoneScreen, wallpaper: phoneWallpaper) }

    /// The window with the "Activate Xync" sheet, `key` typed in.
    func showLicenseSheet(key: String = "") {
        openMainWindow(.settings)
        guard license.status != .sourceBuild, license.status != .storageUnavailable else { return }
        licenseSheet = key
    }

    func openBuyPage() { NSWorkspace.shared.open(LicenseConfig.buyURL) }
}

/// Opens a SwiftUI window scene from outside any SwiftUI view: a 1-pt invisible panel whose view calls
/// `openWindow`, then goes away.
@MainActor
private enum WindowOpener {
    private static var panel: NSPanel?

    static func open(id: String) {
        guard panel == nil else { return }
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.alphaValue = 0
        p.ignoresMouseEvents = true
        p.isReleasedWhenClosed = false
        p.contentView = NSHostingView(rootView: Opener(id: id) {
            DispatchQueue.main.async { panel?.close(); panel = nil }
        })
        panel = p
        p.orderFrontRegardless()
    }

    private struct Opener: View {
        @Environment(\.openWindow) private var openWindow
        let id: String
        let done: () -> Void
        var body: some View {
            Color.clear.frame(width: 1, height: 1).onAppear {
                openWindow(id: id)
                NSApp.activate()
                done()
            }
        }
    }
}

extension UserDefaults {
    func bool(forKey key: String, default value: Bool) -> Bool { object(forKey: key) == nil ? value : bool(forKey: key) }
}

/// Handles xync://send?file=/path&file=/path (used by the Finder Share extension).
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = MainActor.assumeIsolated { Updater.shared } // starts Sparkle's scheduled update checks
        // First run (no phone yet): show the window with the 3 setup steps instead of only a menu bar icon.
        // Ask the pairing store itself: the published state may not list the paired phones yet this early.
        let locked = MainActor.assumeIsolated { AppModel.shared.license.status.locked }
        // no menu bar icon: opening Xync by hand shows the window, or nothing would show at all
        // (not when it starts at login)
        let noIcon = !UserDefaults.standard.bool(forKey: AppModel.menuBarKey, default: true) && !Self.launchedAtLogin
        MainActor.assumeIsolated { AppModel.shared.server }.hasPairedPhones { paired in
            // locked (trial over): the window says why the phone stopped connecting
            if !paired || locked || noIcon { MainActor.assumeIsolated { AppModel.shared.openMainWindow() } }
        }
    }

    /// Xync keeps syncing with no window open, also when the menu bar icon is off (SwiftUI would quit).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opening Xync again while it runs (Finder, Spotlight, Launchpad): the window, since there's no Dock icon.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        MainActor.assumeIsolated { AppModel.shared.openMainWindow(AppModel.shared.section) }
        return false
    }

    private static var launchedAtLogin: Bool {
        let e = NSAppleEventManager.shared().currentAppleEvent
        return e?.eventID == kAEOpenApplication && e?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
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
                // xync://debug?speed=send|pull : one fixed test file, to or from the phone (the log has the times)
                switch q.first(where: { $0.name == "speed" })?.value {
                case "send": m.files.send([FileManager.default.temporaryDirectory.appendingPathComponent("xync-speed-test.bin")])
                case "pull":
                    let to = FileManager.default.temporaryDirectory.appendingPathComponent("xync-speed-pull")
                    try? FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
                    m.phoneFiles.pull("primary/Download/Xync/xync-speed-test.bin", isDir: false, to: to.appendingPathComponent("xync-speed-test.bin"))
                default: break
                }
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
                // xync://debug?type=hello · xync://debug?edit=backspace,word : the Mac's keyboard
                if let t = q.first(where: { $0.name == "type" })?.value { m.mirror.type(t) }
                if let e = q.first(where: { $0.name == "edit" })?.value?.split(separator: ",").map(String.init), let action = e.first {
                    m.mirror.edit(action, by: e.dropFirst().first { $0 != "shift" }, shift: e.contains("shift"))
                }
                // xync://debug?dragout=x,y,seconds : hold what's there, drag it off the phone and log what arrives
                if let d = q.first(where: { $0.name == "dragout" })?.value?.split(separator: ",").compactMap({ Double($0) }), d.count >= 2 {
                    let hold = d.count > 2 ? d[2] : 0.9
                    m.mirror.touch("down", x: d[0], y: d[1])
                    for i in 1...30 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + hold + 0.02 * Double(i)) {
                            m.mirror.touch("move", x: d[0] + (0.95 - d[0]) * Double(i) / 30, y: d[1])
                        }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + hold + 0.9) {
                        let asked = Date()
                        m.mirror.takeDrag { r in
                            Log.write("debug: dragout \(Int(Date().timeIntervalSince(asked) * 1000)) ms: \(r.map { "\($0.items.count) item(s)" })")
                            guard let drag = try? r.get() else { m.mirror.touch("up", x: 0.95, y: d[1]); return }
                            for i in drag.items.indices {
                                drag.whenReady(i) { Log.write("debug: item \(i) after \(Int(Date().timeIntervalSince(asked) * 1000)) ms: \($0.map { (try? Data(contentsOf: $0).count) ?? -1 })") }
                            }
                        }
                    }
                }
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
        // xync://activate?key=… (the website's page after buying): the activate sheet with the key typed in
        for url in urls where url.scheme == "xync" && url.host == "activate" {
            let key = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "key" }?.value ?? ""
            Log.write("activate link opened")
            MainActor.assumeIsolated { AppModel.shared.showLicenseSheet(key: String(key.prefix(200))) }
        }
        // xync://send names files by path, and any web page or app can open such a link: only our own share
        // extension is trusted; anything else asks first, or the link could copy any file to the phone.
        let fromShareExtension = Self.sentByOwnShareExtension()
        for url in urls where url.scheme == "xync" && url.host == "send" {
            let files = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .filter { $0.name == "file" }.compactMap(\.value).map { URL(fileURLWithPath: $0) } ?? []
            guard !files.isEmpty else { continue }
            Log.write("send link: \(files.count) file(s) from \(fromShareExtension ? "the share extension" : "another app or a web page")")
            MainActor.assumeIsolated {
                let state = AppModel.shared.state
                guard let phone = state.selectedPhone else { return }
                guard fromShareExtension || Self.confirmSend(files, phone: phone.name) else { Log.write("send link: cancelled"); return }
                AppModel.shared.files.send(files, selection: state.selectionID)
            }
        }
    }

    /// Whether the Apple event being handled (an xync:// link opening) was sent by the share extension
    /// inside this app bundle, going by the sender's audit token (which a sender can't fake).
    private static func sentByOwnShareExtension() -> Bool {
        let tokenKey = AEKeyword(0x746F_6B6E) // 'tokn' = keySenderAuditTokenAttr
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              let token = event.attributeDescriptor(forKeyword: tokenKey)?.data, !token.isEmpty,
              let plugIns = Bundle.main.builtInPlugInsURL?.resolvingSymlinksInPath().standardizedFileURL.path else { return false }
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: token] as CFDictionary, [], &code) == errSecSuccess,
              let code, SecCodeCheckValidity(code, [], nil) == errSecSuccess else { return false }
        var staticCode: SecStaticCode?
        var path: CFURL?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopyPath(staticCode, [], &path) == errSecSuccess, let path else { return false }
        let sender = (path as URL).resolvingSymlinksInPath().standardizedFileURL.path
        return sender.hasPrefix(plugIns + "/")
    }

    /// "Send these files to <phone>?" for a link that didn't come from the share extension.
    @MainActor private static func confirmSend(_ files: [URL], phone: String) -> Bool {
        let names = files.prefix(5).map { "\u{2022} " + $0.lastPathComponent }
            + (files.count > 5 ? ["and \(files.count - 5) more"] : [])
        let alert = NSAlert()
        alert.messageText = files.count == 1 ? "Send this file to \(phone)?" : "Send \(files.count) files to \(phone)?"
        alert.informativeText = "Another app or a web page asked Xync to send:\n\n" + names.joined(separator: "\n")
            + "\n\nOnly send if you asked for this."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Send")
        NSApp.activate()
        return alert.runModal() == .alertSecondButtonReturn
    }
}
