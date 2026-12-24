import AppKit
import Foundation
import UniformTypeIdentifiers
import UserNotifications

/// How the Mac shows notifications (system implementation below; a fake in tests).
public protocol NotificationPresenter: AnyObject {
    /// id = "<phoneDeviceId>|<notification key>". `quiet` = add to Notification Center without banner/sound.
    /// `isMessage` = a text or chat message: uses the message tone chosen in Settings.
    func present(id: String, title: String, subtitle: String, body: String, canReply: Bool, iconPng: Data?, quiet: Bool, isMessage: Bool, thread: String)
    func remove(ids: [String])
    /// Set by the feature: the user replied / dismissed on the Mac.
    var onReply: ((_ id: String, _ text: String) -> Void)? { get set }
    var onDismiss: ((_ id: String) -> Void)? { get set }
    /// Asks for permission; reports whether notifications are allowed.
    func authorize(_ done: @escaping (Bool) -> Void)
}

public struct NotificationsInfo: Equatable {
    public struct App: Equatable, Identifiable {
        public let packageName: String
        public let name: String
        public var muted: Bool
        /// The app's icon (PNG).
        public var iconPng: Data? = nil
        /// Its last notification on this Mac (shown or not).
        public var lastNotified: Date? = nil
        /// It notified in the last 24 hours.
        public var recent = false
        public var id: String { packageName }
    }
    /// A notification that is on the phone right now (for the Notifications page).
    public struct Item: Equatable, Identifiable {
        /// "<phoneDeviceId>|<key>", same as the Notification Center id.
        public let id: String
        public let packageName: String
        public let appName: String
        public let title: String
        public let text: String
        public let canReply: Bool
        public let postedAt: Date
        public let iconPng: Data?
    }
    public var enabled = true
    /// The phone shares none: switched off in its Xync, or not allowed there yet.
    public var offOnPhone = false
    public var authorized: Bool?
    public var showing = 0
    /// Every app on the phone once `refreshApps` has loaded them (until then, those that have notified), by name.
    public var apps: [App] = []
    public var loadingApps = false
    /// Current notifications from non-muted apps, newest first (empty while the feature is off).
    public var items: [Item] = []
    public var lastFailure: String?
}

/// Phone notifications on the Mac (PROTOCOL.md §6.4): banners for new ones, quiet adds for
/// snapshot/icon updates, reply + dismiss back to the phone, per-app mute list.
public final class NotificationsFeature: XyncFeature {
    private let presenter: NotificationPresenter
    private let defaults: UserDefaults
    private weak var server: XyncServer?
    private var items: [String: [String: NotificationData]] = [:] // deviceId -> key -> data
    private var withIcon: Set<String> = []                          // ids presented with an icon
    private var authorized: Bool?
    private var lastFailure: String?
    /// The phone's apps (notif.apps, §6.4), in memory only: packageName -> name and icon.
    private var phoneApps: [String: (name: String, icon: Data?)] = [:]
    /// Pages received so far in the current load; published when the last one arrives.
    private var appsBuffer: [NotifApp] = []
    private var appsRequest: String?
    private var appsLoaded = false
    static let appsPage = 24

    public init(presenter: NotificationPresenter, defaults: UserDefaults = .standard) {
        self.presenter = presenter
        self.defaults = defaults
    }

    private var enabled: Bool { defaults.object(forKey: "notificationsEnabled") as? Bool ?? true }
    private var muted: Set<String> { Set(defaults.stringArray(forKey: "mutedApps") ?? []) }
    /// packageName -> icon PNG of the apps that have notified, so they show icons while the phone is away.
    private var appIcons: [String: Data] {
        get { defaults.dictionary(forKey: "appIcons") as? [String: Data] ?? [:] }
        set { defaults.set(newValue, forKey: "appIcons") }
    }
    /// packageName -> when it last notified.
    private var notifiedAt: [String: Date] {
        get { defaults.dictionary(forKey: "appsNotifiedAt") as? [String: Date] ?? [:] }
        set { defaults.set(newValue, forKey: "appsNotifiedAt") }
    }
    static let recentHours = 24.0
    private var seenApps: [String: String] {
        get { defaults.dictionary(forKey: "seenApps") as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: "seenApps") }
    }

    public var handlesAllPhones: Bool { true }

    public func forgot(_ deviceId: String) {
        guard let old = items.removeValue(forKey: deviceId) else { return }
        let ids = old.keys.map { id(deviceId, $0) }
        withIcon.subtract(ids)
        presenter.remove(ids: ids)
        publish()
    }

    public func selectionChanged() {
        appsBuffer = []
        phoneApps = [:]
        appsLoaded = false
        appsRequest = nil
        publish()
    }

    public func disconnected(_ deviceId: String) {
        guard deviceId == server?.selectedDeviceId else { return }
        appsLoaded = false // apps may be installed or removed before the next session
        publish()
    }

    public func attach(to server: XyncServer) {
        self.server = server
        presenter.onReply = { [weak self] id, text in self?.server?.queue.async { self?.userReplied(id, text) } }
        presenter.onDismiss = { [weak self] id in self?.server?.queue.async { self?.userDismissed(id) } }
        presenter.authorize { [weak self] ok in server.queue.async { self?.authorized = ok; self?.publish() } }
        publish()
    }

    // MARK: phone -> Mac

    public func handle(_ message: any XyncMessage, payload: Data, from deviceId: String) -> FeatureResult {
        switch message {
        case let p as NotifPosted:
            let n = NotificationData(key: p.key, packageName: p.packageName, appName: p.appName, title: p.title,
                                     text: p.text, canReply: p.canReply, postedAt: p.postedAt, iconPng: p.iconPng)
            upsert(n, from: deviceId, live: true)
        case let r as NotifRemoved:
            Log.write("phone removed \(r.key.suffix(24)) -> removing on Mac")
            items[deviceId]?[r.key] = nil
            withIcon.remove(id(deviceId, r.key))
            presenter.remove(ids: [id(deviceId, r.key)])
        case let a as NotifApps:
            guard deviceId == server?.selectedDeviceId, a.refId == appsRequest else { return .handled(nil) }
            appsBuffer += a.apps
            if a.hasMore && !a.apps.isEmpty {
                requestApps(offset: appsBuffer.count, from: deviceId)
                return .handled(nil)
            }
            finishApps()
        default:
            return .notMine
        }
        publish()
        return .handled(nil)
    }

    public func peerSnapshot(_ snapshot: SyncSnapshot, from deviceId: String) {
        if deviceId == server?.selectedDeviceId, appsLoaded || appsRequest != nil {
            // switched off or on in the phone app (§5.4), or asked before the session dropped, so it won't be answered
            appsBuffer = []
            requestApps(offset: 0, from: deviceId)
        }
        let keep = Set(snapshot.notifications.map(\.key))
        let gone = (items[deviceId] ?? [:]).keys.filter { !keep.contains($0) }
        presenter.remove(ids: gone.map { id(deviceId, $0) })
        for k in gone { items[deviceId]?[k] = nil; withIcon.remove(id(deviceId, k)) }
        for n in snapshot.notifications { upsert(n, from: deviceId, live: false) }
        publish()
    }

    private func upsert(_ n: NotificationData, from deviceId: String, live: Bool) {
        var apps = seenApps
        if apps[n.packageName] != n.appName { apps[n.packageName] = n.appName; seenApps = apps }
        let old = items[deviceId]?[n.key]
        let contentChanged = old == nil || old!.title != n.title || old!.text != n.text || old!.canReply != n.canReply
        // icons follow a snapshot by themselves (§5.4): that isn't a new notification
        let posted = live && contentChanged ? Date() : min(Date(timeIntervalSince1970: Double(n.postedAt) / 1000), Date())
        var times = notifiedAt
        if posted > times[n.packageName] ?? .distantPast { times[n.packageName] = posted; notifiedAt = times }
        if let png = n.iconPng.flatMap({ Data(base64Encoded: $0) }), png.count < 64 * 1024 {
            // May be a contact's photo, so it never replaces an icon; refreshApps brings the real ones.
            var icons = appIcons
            if icons[n.packageName] == nil { icons[n.packageName] = png; appIcons = icons }
        }
        let nid = id(deviceId, n.key)
        var stored = n
        if stored.iconPng == nil { stored.iconPng = old?.iconPng }
        items[deviceId, default: [:]][n.key] = stored
        guard enabled, !muted.contains(n.packageName) else { return }

        let iconArrived = n.iconPng != nil && !withIcon.contains(nid)
        guard contentChanged || iconArrived else { return }
        let icon = stored.iconPng.flatMap { Data(base64Encoded: $0) }
        if icon != nil { withIcon.insert(nid) }
        Log.write("notification \(n.appName) \(n.key.suffix(24)): \(live && contentChanged ? "banner" : "quiet")\(icon != nil ? " +icon" : "")")
        presenter.present(id: nid, title: n.title.isEmpty ? n.appName : n.title, subtitle: n.title.isEmpty ? "" : n.appName,
                          body: n.text, canReply: n.canReply, iconPng: icon,
                          quiet: !(live && contentChanged), isMessage: Self.isMessage(n), thread: "\(deviceId)|\(n.packageName)")
    }

    /// SMS apps whose messages count even without Reply (one-time codes, alerts from businesses).
    private static let smsApps: Set<String> = ["com.google.android.apps.messaging", "com.samsung.android.messaging", "com.android.mms"]

    /// A text or chat message: anything you can reply to, or from an SMS app.
    static func isMessage(_ n: NotificationData) -> Bool { n.canReply || smsApps.contains(n.packageName) }

    /// Phone apps, whose notifications are about calls (the makers' own and Truecaller).
    private static let phoneApps: Set<String> = ["com.google.android.dialer", "com.samsung.android.dialer", "com.samsung.android.incallui",
                                                 "com.android.dialer", "com.android.incallui", "com.android.phone",
                                                 "com.android.server.telecom", "com.truecaller"]
    static func isTextOrCall(_ packageName: String) -> Bool { smsApps.contains(packageName) || phoneApps.contains(packageName) }

    // MARK: Mac -> phone

    private func userReplied(_ nid: String, _ text: String) {
        guard let (deviceId, key) = parse(nid), items[deviceId]?[key]?.canReply == true, !text.isEmpty else { return }
        Log.write("UI: reply to \(key.suffix(24))")
        server?.sendAction(NotifReply(key: key, text: text), to: deviceId)
    }

    private func userDismissed(_ nid: String) {
        Log.write("UI: dismiss callback for \(nid.suffix(24)) (known=\(parse(nid).map { items[$0.0]?[$0.1] != nil } ?? false))")
        guard let (deviceId, key) = parse(nid), items[deviceId]?[key] != nil else { return }
        items[deviceId]?[key] = nil
        withIcon.remove(nid)
        Log.write("UI: dismissed \(key.suffix(24))")
        server?.sendAction(NotifDismiss(key: key), to: deviceId)
        publish()
    }

    public func actionCompleted(_ message: any XyncMessage, ok: Bool, error: String?, deviceId: String) {
        guard let r = message as? NotifReply, !ok else { return }
        let who = items[deviceId]?[r.key]?.title ?? "the message"
        let why = error == "expired" ? "the phone wasn't reachable" : error == "permission_denied"
            ? "Notifications is off in Xync on the phone" : (error ?? "unknown error")
        lastFailure = "Reply to \(who) failed: \(why)"
        presenter.present(id: "xync-failure-\(r.id)", title: "Reply not sent", subtitle: "", body: "\(lastFailure!). Text: \(r.text)",
                          canReply: false, iconPng: nil, quiet: false, isMessage: false, thread: "xync")
        publish()
    }

    // MARK: app list

    private func requestApps(offset: Int, from deviceId: String) {
        let m = NotifAppsGet(limit: Self.appsPage, offset: offset)
        appsRequest = m.id
        server?.send(m, to: deviceId)
        server?.queue.asyncAfter(deadline: .now() + 15) { [weak self] in // requests time out after 15 s
            guard let self, self.appsRequest == m.id else { return }
            self.appsRequest = nil // e.g. an older Xync on the phone: the apps that have notified stay listed
            self.publish()
        }
    }

    private func finishApps() {
        appsRequest = nil
        appsLoaded = true
        phoneApps = Dictionary(appsBuffer.map { ($0.packageName, ($0.name, $0.iconPng.flatMap { Data(base64Encoded: $0) })) },
                               uniquingKeysWith: { a, _ in a })
        appsBuffer = []
        var seen = seenApps
        for pkg in muted where seen[pkg] == nil { seen[pkg] = phoneApps[pkg]?.name } // turned off before they ever notified
        if seen != seenApps { seenApps = seen }
        var icons = appIcons
        for (pkg, app) in phoneApps where seen[pkg] != nil { if let icon = app.icon { icons[pkg] = icon } }
        if icons != appIcons { appIcons = icons }
        Log.write("notifications: \(phoneApps.count) apps listed")
    }

    // MARK: UI (any thread)

    /// Ask the phone for all its apps, once per session (peerSnapshot asks again when something changed there).
    public func refreshApps() {
        server?.queue.async { [self] in
            defer { publish() } // also drops apps that are no longer recent
            guard !appsLoaded, appsRequest == nil, let phone = server?.selectedConnected else { return }
            appsBuffer = []
            requestApps(offset: 0, from: phone)
        }
    }

    /// The user has seen the failed reply.
    public func clearFailure() {
        server?.queue.async { [self] in
            lastFailure = nil
            publish()
        }
    }

    public func setEnabled(_ on: Bool) {
        defaults.set(on, forKey: "notificationsEnabled")
        server?.queue.async { [self] in
            if !on { presenter.remove(ids: allIds()); withIcon.removeAll() }
            publish()
        }
    }

    public func setMuted(_ packageName: String, _ isMuted: Bool) {
        var m = muted
        if isMuted { m.insert(packageName) } else { m.remove(packageName) }
        defaults.set(Array(m).sorted(), forKey: "mutedApps")
        server?.queue.async { [self] in
            if isMuted {
                let ids = items.flatMap { dev, byKey in byKey.values.filter { $0.packageName == packageName }.map { id(dev, $0.key) } }
                presenter.remove(ids: ids)
                ids.forEach { withIcon.remove($0) }
            }
            publish()
        }
    }

    /// Reply from the Notifications page (same path as the banner's Reply).
    public func reply(id: String, text: String) {
        server?.queue.async { [self] in userReplied(id, text) }
    }

    /// Dismiss from the Notifications page: gone on the Mac and on the phone.
    public func dismiss(ids: [String]) {
        server?.queue.async { [self] in
            presenter.remove(ids: ids)
            for nid in ids { userDismissed(nid) }
        }
    }

    // MARK: helpers

    private func id(_ deviceId: String, _ key: String) -> String { "\(deviceId)|\(key)" }

    private func parse(_ nid: String) -> (String, String)? {
        guard let bar = nid.firstIndex(of: "|") else { return nil }
        return (String(nid[..<bar]), String(nid[nid.index(after: bar)...]))
    }

    private func allIds() -> [String] { items.flatMap { dev, byKey in byKey.keys.map { id(dev, $0) } } }

    private func visibleItems(muted: Set<String>) -> [NotificationsInfo.Item] {
        items.flatMap { dev, byKey in
            byKey.values.filter { !muted.contains($0.packageName) }.map { n in
                NotificationsInfo.Item(id: id(dev, n.key), packageName: n.packageName, appName: n.appName, title: n.title, text: n.text,
                                       canReply: n.canReply, postedAt: Date(timeIntervalSince1970: Double(n.postedAt) / 1000),
                                       iconPng: n.iconPng.flatMap { Data(base64Encoded: $0) })
            }
        }
        .sorted { $0.postedAt > $1.postedAt }
    }

    private func publish() {
        let m = muted
        let icons = appIcons
        let times = notifiedAt
        let since = Date().addingTimeInterval(-Self.recentHours * 3600)
        let names = seenApps.merging(phoneApps.mapValues(\.name)) { _, current in current }
        let apps = names.map { pkg, name in
            NotificationsInfo.App(packageName: pkg, name: name, muted: m.contains(pkg), iconPng: phoneApps[pkg]?.icon ?? icons[pkg],
                                  lastNotified: times[pkg], recent: times[pkg].map { $0 > since } ?? false)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let info = NotificationsInfo(
            enabled: enabled, offOnPhone: appsLoaded && phoneApps.isEmpty, authorized: authorized, showing: items.values.reduce(0) { $0 + $1.count },
            apps: apps, loadingApps: appsRequest != nil,
            items: enabled ? visibleItems(muted: m) : [],
            lastFailure: lastFailure)
        server?.mutateState { $0.notifications = info }
    }
}

/// macOS notifications via UserNotifications: reply text field, dismiss callbacks, app icon attachment.
public final class SystemNotificationPresenter: NSObject, NotificationPresenter, FileNotifier, UNUserNotificationCenterDelegate {
    public var onReply: ((String, String) -> Void)?
    public var onDismiss: ((String) -> Void)?
    public var onReveal: ((URL) -> Void)?
    /// Defaults key: file name in ~/Library/Sounds for messages. Not set = the standard sound, "" = no sound.
    public static let messageSoundKey = "messageSoundFile"
    /// Defaults key: the same for every other notification. Not set = the message sound,
    /// `standardSound` = the standard sound, "" = no sound.
    public static let otherSoundKey = "notificationSoundFile"
    public static let standardSound = "standard"
    private let center = UNUserNotificationCenter.current()
    private let iconDir = FileManager.default.temporaryDirectory.appendingPathComponent("xync-icons", isDirectory: true)

    public override init() {
        super.init()
        center.delegate = self
        let reply = UNTextInputNotificationAction(identifier: "reply", title: "Reply", options: [],
                                                  textInputButtonTitle: "Send", textInputPlaceholder: "Reply…")
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "phone.reply", actions: [reply], intentIdentifiers: [], options: [.customDismissAction]),
            UNNotificationCategory(identifier: "phone", actions: [], intentIdentifiers: [], options: [.customDismissAction]),
            UNNotificationCategory(identifier: "file.received",
                                   actions: [UNNotificationAction(identifier: "reveal", title: "Show in Finder", options: [.foreground])],
                                   intentIdentifiers: [], options: []),
        ])
        try? FileManager.default.createDirectory(at: iconDir, withIntermediateDirectories: true)
    }

    public func authorize(_ done: @escaping (Bool) -> Void) {
        center.requestAuthorization(options: [.alert, .sound, .badge]) { ok, _ in done(ok) }
    }

    public func present(id: String, title: String, subtitle: String, body: String, canReply: Bool, iconPng: Data?, quiet: Bool, isMessage: Bool, thread: String) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.subtitle = subtitle
        c.body = body
        c.threadIdentifier = thread
        c.categoryIdentifier = canReply ? "phone.reply" : "phone"
        c.sound = quiet ? nil : isMessage ? Self.messageSound : Self.otherSound
        c.interruptionLevel = quiet ? .passive : .active
        if let iconPng {
            // the system moves the file into its store, so write a fresh copy each time
            let url = iconDir.appendingPathComponent(UUID().uuidString + ".png")
            if (try? iconPng.write(to: url)) != nil,
               let a = try? UNNotificationAttachment(identifier: "icon", url: url,
                                                     options: [UNNotificationAttachmentOptionsTypeHintKey: UTType.png.identifier]) {
                c.attachments = [a]
            }
        }
        center.add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }

    private static var messageSound: UNNotificationSound? {
        guard let file = UserDefaults.standard.string(forKey: messageSoundKey) else { return .default }
        return sound(file)
    }

    private static var otherSound: UNNotificationSound? {
        guard let file = UserDefaults.standard.string(forKey: otherSoundKey) else { return messageSound }
        return file == standardSound ? .default : sound(file)
    }

    /// "" = none; a file gone missing falls back to the standard sound.
    private static func sound(_ file: String) -> UNNotificationSound? {
        if file.isEmpty { return nil }
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Sounds/\(file)")
        return FileManager.default.fileExists(atPath: url.path) ? UNNotificationSound(named: UNNotificationSoundName(file)) : .default
    }

    public func fileFinished(_ t: TransferInfo) {
        let c = UNMutableNotificationContent()
        switch (t.state, t.outgoing) {
        case (.done, false):
            c.title = "Received from \(t.phoneName)"
            c.body = "\(t.name) · Downloads/Xync"
            c.categoryIdentifier = "file.received"
            c.userInfo = ["path": t.url?.path ?? ""]
            c.sound = .default
        case (.done, true):
            c.title = "Sent to \(t.phoneName)"
            c.body = t.name
            c.interruptionLevel = .passive
        case (.cancelled, _):
            return
        default:
            c.title = t.outgoing ? "Couldn't send \(t.name)" : "Couldn't receive \(t.name)"
            c.body = t.error ?? "Transfer failed"
        }
        center.add(UNNotificationRequest(identifier: "file-\(t.fileId)", content: c, trigger: nil))
    }

    public func remove(ids: [String]) {
        guard !ids.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: ids)
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    public func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                       withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(notification.request.content.interruptionLevel == .passive ? [.list] : [.banner, .list, .sound])
    }

    public func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                       withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = response.notification.request.identifier
        if response.notification.request.content.categoryIdentifier == "file.received" {
            if response.actionIdentifier != UNNotificationDismissActionIdentifier,
               let path = response.notification.request.content.userInfo["path"] as? String, !path.isEmpty {
                onReveal?(URL(fileURLWithPath: path))
            }
            completionHandler(); return
        }
        switch response.actionIdentifier {
        case "reply":
            if let text = (response as? UNTextInputNotificationResponse)?.userText { onReply?(id, text) }
        case UNNotificationDismissActionIdentifier:
            onDismiss?(id)
        default:
            break // clicked: nothing to open yet (mirroring arrives in M8)
        }
        completionHandler()
    }
}
