import AppKit
import XyncCore
import ServiceManagement
import SwiftUI

/// Settings, laid out like System Settings: the phone on top, compact rows with small icons,
/// and explanations in section footers.
struct SettingsPage: View {
    @EnvironmentObject var model: AppModel
    /// With the sidebar hidden, the window buttons sit over this page, so it starts below them.
    var sidebarShown = true
    @State private var loginItem = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var forget: XyncState.Phone?
    @AppStorage(Ringer.enabledKey) private var ringOnMac = true
    @AppStorage(AppModel.menuBarKey) private var showInMenuBar = true
    @AppStorage(Tone.ringtoneKey) private var ringtone = ""
    @AppStorage(Tone.messageToneKey) private var messageTone = ""
    @State private var choosingApps = false
    @AppStorage(Tone.notificationToneKey) private var notificationTone = Tone.sameAsMessage
    @StateObject private var preview = TonePreview()
    @State private var ringtones = Tone.ringtones()
    @State private var messageTones = Tone.messageTones()
    @State private var toneError: String?
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        let s = model.state
        let main = model.mainPhone
        let mutedApps = s.notifications.apps.filter(\.muted).count
        Form {
            Section {
                if let main {
                    ForEach(s.phones.filter { $0.id != main.id }) { phone in
                        LabeledContent {
                            Button("Use This Phone") { model.server.selectPhone(phone.id) }
                            DisconnectButton(phone: phone)
                            Button("Remove…") { forget = phone }
                        } label: {
                            RowLabel(symbol: "smartphone", color: .gray, title: phone.name, value: detail(phone))
                        }
                    }
                    ConnectPhoneButton(prominent: false)
                } else {
                    ConnectPhoneButton(prominent: true)
                }
            } header: {
                DeviceHeader(phone: main, detail: main.map(detail) ?? "Install Xync on your Android phone, then connect it here.") { forget = main }
            }

            Section {
                Toggle(isOn: Binding(get: { s.notifications.enabled }, set: { model.notifications.setEnabled($0) })) {
                    RowLabel(symbol: "bell.badge.fill", color: .red, title: "Phone Notifications")
                }
                if s.notifications.enabled {
                    LabeledContent {
                        Button("Choose…") { choosingApps.toggle() }
                            .popover(isPresented: $choosingApps, arrowEdge: .bottom) { AppChooser(mainSwitch: false).environmentObject(model) }
                    } label: {
                        RowLabel(symbol: "square.grid.2x2.fill", color: .indigo, title: "Apps",
                                 value: mutedApps == 0 ? "All on" : "\(mutedApps) off")
                    }
                }
                Toggle(isOn: Binding(get: { s.clipboardEnabled }, set: { model.clipboard.setEnabled($0) })) {
                    RowLabel(symbol: "doc.on.clipboard.fill", color: .blue, title: "Shared Clipboard")
                }
            } header: {
                Text("Features")
            } footer: {
                Footer("Copy on one device and paste on the other.")
            }

            Section {
                Toggle(isOn: $ringOnMac) {
                    RowLabel(symbol: "phone.arrow.down.left.fill", color: .green, title: "Ring for Incoming Calls")
                }
                if ringOnMac {
                    TonePicker(symbol: "music.note", color: .pink, title: "Ringtone", key: Tone.ringtoneKey, standard: "Xync",
                               groups: ringtones, selection: Binding(get: { ringtone }, set: { ringtone = $0; preview.play($0, for: Tone.ringtoneKey) }),
                               preview: preview)
                }
                TonePicker(symbol: "message.fill", color: .green, title: "Message Tone", key: Tone.messageToneKey, standard: "Standard",
                           allowsNone: true, groups: messageTones, selection: Binding(get: { messageTone }, set: setMessageTone), preview: preview)
                TonePicker(symbol: "bell.badge.fill", color: .red, title: "Other Notifications", key: Tone.notificationToneKey, standard: "Standard",
                           same: "Same as Message Tone", allowsNone: true, groups: messageTones,
                           selection: Binding(get: { notificationTone }, set: setNotificationTone), preview: preview)
            } header: {
                Text("Sounds")
            } footer: {
                Footer(toneError ?? "Message Tone plays for texts and chat messages. Other Notifications covers everything else from your phone, like missed calls, payments and app alerts.",
                       warn: toneError != nil)
            }

            Section {
                Toggle(isOn: Binding(get: { loginItem }, set: setLoginItem)) {
                    RowLabel(symbol: "power", color: .gray, title: "Open at Login")
                }
                Toggle(isOn: $showInMenuBar) {
                    RowLabel(symbol: "menubar.rectangle", color: .purple, title: "Show in Menu Bar")
                }
                LabeledContent {
                    Button("Show in Finder") { model.openReceivedFiles() }
                } label: {
                    RowLabel(symbol: "folder.fill", color: .cyan, title: "Received Files",
                             value: (model.files.directory.path as NSString).abbreviatingWithTildeInPath)
                }
            } header: {
                Text("General")
            } footer: {
                Footer(loginError ?? (showInMenuBar
                    ? "Opening at login keeps your phone connected from the moment you sign in."
                    : "Opening at login keeps your phone connected from the moment you sign in. Without the menu bar icon, open Xync from Applications to get back here."),
                       warn: loginError != nil)
            }

            Section {
                LabeledContent {
                    if s.notifications.authorized == false {
                        Button("Open…") { openPane("com.apple.Notifications-Settings.extension") }
                    } else {
                        Text(s.notifications.authorized == true ? "Allowed" : "Not Asked").foregroundStyle(.secondary)
                    }
                } label: {
                    RowLabel(symbol: "app.badge.fill", color: .red, title: "Notifications")
                }
                LabeledContent {
                    Button("Open…") { openPane("com.apple.preference.security?Privacy_LocalNetwork") }
                } label: {
                    RowLabel(symbol: "network", color: .blue, title: "Local Network")
                }
            } header: {
                Text("Privacy & Security")
            } footer: {
                Footer("Xync needs Local Network access so your phone can reach this Mac.")
            }

            DesktopModeSection()

            LicenseSection(license: model.license)

            Section("About") {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")
                if Updater.enabled {
                    Toggle("Check for updates automatically", isOn: $updater.automaticChecks)
                    LabeledContent("Software Update") {
                        Button("Check Now") { updater.checkForUpdates() }.disabled(!updater.canCheck)
                    }
                } else if case .sourceBuild = model.license.status {
                    LabeledContent("Software Update") {
                        Text("Built from source: to update, pull the latest source and build again.")
                            .foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    }
                }
                if let w = s.identityWarning {
                    Label(w, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                }
            }

            Section {
                Button("Quit Xync") { NSApp.terminate(nil) }.buttonStyle(.borderless).frame(maxWidth: .infinity)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .toggleStyle(.switch)
        .controlSize(.small)
        .frame(maxWidth: 680)
        .frame(maxWidth: .infinity)
        .background(alignment: .top) {
            GeometryReader { g in
                // The light also falls under the sidebar; its centre stays behind the phone.
                let side = g.safeAreaInsets.leading, full = side + g.size.width + g.safeAreaInsets.trailing
                WallpaperLight(wallpaper: model.phoneWallpaper, lit: model.connectedPhone != nil || s.phones.isEmpty,
                               phoneX: (side + g.size.width / 2) / max(full, 1))
                    .frame(height: 380).ignoresSafeArea()
            }
        }
        .ignoresSafeArea(.container, edges: sidebarShown ? .top : [])
        .hiddenWindowTitle("Settings")
        .onAppear { loginItem = SMAppService.mainApp.status == .enabled }
        .onDisappear { preview.stop() }
        .removePhoneDialog($forget, model: model)
    }

    private func detail(_ p: XyncState.Phone) -> String {
        guard p.connected else { return p.paused ? "Disconnected" : "Looking for your phone…" }
        var parts = ["Connected"]
        if let b = p.battery { parts.append("\(b.level)%\(b.charging ? " · Charging" : "")") }
        if p.address != nil { parts.append("Wi-Fi") }
        return parts.joined(separator: " · ")
    }

    private func openPane(_ id: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:\(id)")!)
    }

    private func setMessageTone(_ path: String) {
        do {
            try Tone.installMessageTone(path)
            messageTone = path
            toneError = nil
            preview.play(path, for: Tone.messageToneKey)
        } catch {
            toneError = "Couldn't use that tone: \(error.localizedDescription)"
        }
    }

    private func setNotificationTone(_ path: String) {
        do {
            try Tone.installNotificationTone(path)
            notificationTone = path
            toneError = nil
            preview.play(path, for: Tone.notificationToneKey)
        } catch {
            toneError = "Couldn't use that tone: \(error.localizedDescription)"
        }
    }

    private func setLoginItem(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "macOS didn't allow it: \(error.localizedDescription)"
        }
        loginItem = SMAppService.mainApp.status == .enabled
    }
}

/// The trial or the license: buy, enter a key, or deactivate this Mac.
private struct LicenseSection: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var license: LicenseManager
    @State private var confirmDeactivate = false
    @State private var deactivating = false
    @State private var deactivateError: String?

    var body: some View {
        Section {
            switch license.status {
            case .trial(_, let days):
                LabeledContent {
                    Button("Enter Key…") { model.licenseSheet = "" }
                    Button("Buy…") { model.openBuyPage() }
                } label: {
                    RowLabel(symbol: "clock.fill", color: .orange, title: "Free Trial", value: days == 1 ? "Last day" : "\(days) days left")
                }
            case .licensed(let l):
                LabeledContent {
                    if deactivating { ProgressView().controlSize(.small) }
                    Button("Deactivate…") { confirmDeactivate = true }.disabled(deactivating)
                } label: {
                    RowLabel(symbol: "checkmark.seal.fill", color: .green, title: "Licensed", value: l.productName ?? (l.testMode ? "Test mode" : nil))
                }
            case .storageUnavailable:
                Button("Retry Keychain Access", action: license.retryStorage)
            case .checkNeeded, .expired:
                LabeledContent {
                    Button("Enter Key…") { model.licenseSheet = "" }
                } label: {
                    RowLabel(symbol: "exclamationmark.triangle.fill", color: .red, title: license.status.lockedTitle)
                }
            case .sourceBuild:
                RowLabel(symbol: "hammer.fill", color: .gray, title: "Built from Source", value: "Free")
            }
        } header: {
            Text("License")
        } footer: {
            Footer(deactivateError ?? footer, warn: deactivateError != nil)
        }
        .confirmationDialog("Deactivate Xync on this Mac?", isPresented: $confirmDeactivate) {
            Button("Deactivate", role: .destructive, action: deactivate)
        } message: {
            Text("This frees your license for another Mac. Xync stops connecting to your phone here until you enter a key again.")
        }
    }

    private var footer: String {
        switch license.status {
        case .trial(let end, _):
            return "Xync is free to try until \(end.formatted(date: .long, time: .omitted)). Then buy a license to keep using your phone with this Mac. The Android app is free."
        case .licensed(let l):
            let who = [l.customerName, l.customerEmail.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
            return (who.isEmpty ? "" : "Licensed to \(who). ") + "To move Xync to another Mac, deactivate it here first."
        case .checkNeeded, .expired, .storageUnavailable:
            return license.status.lockedShort
        case .sourceBuild:
            return "You built Xync yourself, so it's free, with no trial and no key. It doesn't update itself: build the latest source to update. The copy from the website has a free trial, then a license, and updates itself."
        }
    }

    private func deactivate() {
        deactivating = true
        deactivateError = nil
        Task {
            do {
                try await license.deactivate()
            } catch {
                deactivateError = "Couldn't deactivate: \(error.localizedDescription)"
            }
            deactivating = false
        }
    }
}

/// Small System Settings icon + title (+ a grey value on the right of the title).
struct RowLabel: View {
    let symbol: String
    let color: Color
    let title: String
    var value: String? = nil
    var beta = false
    var body: some View {
        HStack(spacing: 10) {
            IconTile(symbol: symbol, color: color, size: 22)
            Text(title)
            if beta {
                Text("Beta").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.1)))
            }
            if let value { Text(value).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
        }
    }
}

/// A pop-up menu of macOS tones with a play / stop button.
private struct TonePicker: View {
    let symbol: String
    let color: Color
    let title: String
    let key: String
    /// Name of the "" choice.
    let standard: String
    /// Name of a "same as the message tone" choice, if there is one.
    var same: String? = nil
    var allowsNone = false
    let groups: [Tone.Group]
    @Binding var selection: String
    @ObservedObject var preview: TonePreview

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                Picker(title, selection: $selection) {
                    if let same { Text(same).tag(Tone.sameAsMessage) }
                    Text(standard).tag("")
                    if allowsNone { Text("None").tag(Tone.silent) }
                    // The chosen file is gone (e.g. after a macOS update): the standard tone plays instead.
                    if !selection.isEmpty, selection != Tone.silent, selection != Tone.sameAsMessage,
                       !groups.contains(where: { $0.tones.contains { $0.id == selection } }) {
                        Text("Unavailable").tag(selection)
                    }
                    ForEach(groups) { g in
                        Section(g.title) { ForEach(g.tones) { Text($0.name).tag($0.id) } }
                    }
                }
                .labelsHidden().fixedSize()
                let playing = preview.playing == key
                Button { playing ? preview.stop() : preview.play(selection, for: key) } label: {
                    Image(systemName: playing ? "stop.fill" : "play.fill").frame(width: 12)
                }
                .help(playing ? "Stop" : "Play")
                .accessibilityLabel(playing ? "Stop \(title)" : "Play \(title)")
                .disabled(selection == Tone.silent)
            }
        } label: {
            RowLabel(symbol: symbol, color: color, title: title)
        }
    }
}

struct Footer: View {
    let text: String
    var warn = false
    init(_ text: String, warn: Bool = false) { self.text = text; self.warn = warn }
    var body: some View {
        Text(text).font(.caption).foregroundStyle(warn ? Color.red : Color.secondary)
    }
}

/// The phone at the top of Settings, centred like the Mac in About This Mac.
private struct DeviceHeader: View {
    @EnvironmentObject var model: AppModel
    let phone: XyncState.Phone?
    let detail: String
    let remove: () -> Void

    var body: some View {
        VStack(spacing: 4) {
            PhoneFrame(wallpaper: model.phoneWallpaper, screen: model.phoneScreen, connected: phone?.connected ?? true, width: 58)
                .padding(.bottom, 12)
            Text(phone?.name ?? "No Phone Connected").font(.title2.bold()).foregroundStyle(.primary)
            HStack(spacing: 6) {
                if let phone { Circle().fill(phone.connected ? Color.green : phone.paused ? .gray : .orange).frame(width: 7, height: 7) }
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            if let phone {
                HStack(spacing: 8) {
                    DisconnectButton(phone: phone)
                    Button("Remove…", role: .destructive, action: remove).help("Unpairs the phone from this Mac")
                }
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.regular)
                .padding(.top, 12)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 4).padding(.bottom, 14)
    }
}
