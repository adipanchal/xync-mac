import XyncCore
import SwiftUI

/// The menu bar popover, styled like the system's own menu bar extras (Wi-Fi, Bluetooth, Control Center):
/// circular monochrome icons, quiet modules, native menu rows at the bottom.
/// The whole popover is a drop target for sending files.
struct MenuView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var dropping = false

    var body: some View {
        let s = model.state
        let open = OpenMainAction(openWindow: openWindow, model: model)
        VStack(alignment: .leading, spacing: 0) {
            MenuHeader().padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 10)

            if model.license.status == .storageUnavailable {
                Button("Retry Keychain Access", action: model.license.retryStorage)
                    .padding(.horizontal, 14).padding(.bottom, 12)
            } else if model.license.status.locked {
                HStack(spacing: 8) {
                    Button { model.showLicenseSheet() } label: { Text("Enter Key…").frame(maxWidth: .infinity) }
                    Button { model.openBuyPage() } label: { Text("Buy Xync").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent)
                }
                .controlSize(.large)
                .padding(.horizontal, 14).padding(.bottom, 12)
            } else if s.phones.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Get your phone's notifications, texts, calls, photos and screen right here on your Mac.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if let until = s.pairingModeUntil, until > Date() {
                        ConnectPhoneButton()
                    } else {
                        Button { open(.home) } label: { Text("Set Up Xync…").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                    }
                }
                .padding(.horizontal, 14).padding(.bottom, 12)
            } else {
                VStack(spacing: 10) {
                    if let call = s.call { MenuCallModule(call: call) }
                    if let p = model.nowPlaying, model.connectedPhone != nil { Module { MenuNowPlaying(p: p).padding(10) } }
                    MenuPrimaryModules()
                    MenuShortcuts(open: open)
                    let active = s.transfers.filter { !$0.finished }
                    if !active.isEmpty {
                        Module { VStack(alignment: .leading, spacing: 6) { ForEach(active.prefix(3)) { TransferRow(t: $0) } }.padding(10) }
                    }
                    if let until = s.pairingModeUntil, until > Date() { ConnectPhoneButton() }
                }
                .padding(.horizontal, 10).padding(.bottom, 10)

                if s.notifications.enabled && !s.notifications.items.isEmpty {
                    MenuSeparator()
                    MenuNotifications(open: open)
                }
            }

            MenuSeparator()
            VStack(spacing: 0) {
                if let left = model.license.status.trialLeft {
                    MenuItemRow(title: "Buy Xync…", shortcut: left) { model.openBuyPage() }
                }
                MenuItemRow(title: "Open Xync") { open(.home) }
                if Updater.enabled { MenuItemRow(title: "Check for Updates…") { Updater.shared.checkForUpdates() } }
                MenuItemRow(title: "Settings…", shortcut: "⌘,") { open(.settings) }
                MenuItemRow(title: "Quit Xync", shortcut: "⌘Q") { NSApp.terminate(nil) }
            }
            .padding(.horizontal, 5).padding(.vertical, 5)
        }
        .frame(width: 320)
        .onAppear {
            // the Messages badge needs the thread list; fetch it once if nothing has asked yet
            let sms = model.state.sms
            if model.connectedPhone != nil, sms.threads.isEmpty, !sms.loadingThreads { model.sms.refreshThreads() }
        }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2))
                    .overlay {
                        VStack(spacing: 8) {
                            CircleIcon(symbol: "arrow.down.doc.fill", active: true, size: 44)
                            Text("Send to \(model.phoneName)").font(.system(size: 13, weight: .semibold))
                        }
                    }
                    .padding(5)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            guard !s.phones.isEmpty else { return false }
            let selection = model.state.selectionID
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { DispatchQueue.main.async { model.files.send([url], selection: selection) } }
                }
            }
            return true
        }
    }
}

// MARK: - Building blocks

/// The system's round icon: accent-filled when active, a quiet grey disc otherwise.
private struct CircleIcon: View {
    let symbol: String
    var active = false
    var size: CGFloat = 26
    var hover = false
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.4, weight: .semibold))
            .foregroundStyle(active ? Color.white : Color.primary.opacity(0.85))
            .frame(width: size, height: size)
            .background(Circle().fill(active ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.primary.opacity(hover ? 0.16 : 0.09))))
    }
}

/// A Control Center–style module: a softly filled rounded rectangle.
private struct Module<Content: View>: View {
    var hover = false
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let light = scheme == .light
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(Color.white.opacity(light ? (hover ? 0.78 : 0.58) : (hover ? 0.13 : 0.075))))
            .overlay(shape.strokeBorder(light ? Color.black.opacity(0.05) : Color.white.opacity(0.07), lineWidth: 0.5))
            .shadow(color: .black.opacity(light ? 0.05 : 0), radius: 1.5, y: 0.5)
    }
}

private struct MenuSeparator: View {
    var body: some View { Divider().padding(.horizontal, 14) }
}

/// A row that behaves like a native menu item: full-width highlight on hover, shortcut on the right.
private struct MenuItemRow: View {
    let title: String
    var shortcut: String? = nil
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack {
                Text(title).font(.system(size: 13))
                Spacer()
                if let shortcut { Text(shortcut).font(.system(size: 13)).foregroundStyle(hover ? Color.white.opacity(0.8) : Color.secondary.opacity(0.7)) }
            }
            .foregroundStyle(hover ? Color.white : Color.primary)
            .padding(.horizontal, 9).frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(hover ? Color.accentColor : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hover = $0 }
    }
}

// MARK: - Header

private struct MenuHeader: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let s = model.state
        let status = model.phoneStatus
        let phone = model.connectedPhone
        let main = model.mainPhone
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 11) {
                if s.phones.isEmpty {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 34, height: 34)
                } else {
                    PhoneThumb(wallpaper: model.phoneWallpaper, on: phone != nil)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.phones.isEmpty ? "Xync" : model.phoneName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 4) {
                        Text(subtitle(status)).lineLimit(1)
                        if let b = phone?.battery {
                            Text("·")
                            BatteryGlyph(battery: b)
                        }
                    }
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if let main, !model.license.status.locked {
                    Toggle("", isOn: Binding(
                        get: { !main.paused },
                        set: { on in
                            if on { model.server.connect(deviceId: main.deviceId) } else { model.server.disconnect(deviceId: main.deviceId) }
                        }))
                        .toggleStyle(.switch).labelsHidden()
                        .help(main.paused ? "Connect \(main.name)" : "Disconnect \(main.name)")
                }
            }
            if phone == nil, let d = status.detail, !s.phones.isEmpty {
                Text(d).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 39)
                    .onTapGesture { if s.versionMismatch != nil { model.server.dismissVersionWarning() } }
            }
        }
    }

    private func subtitle(_ status: PhoneStatus) -> String {
        guard let p = model.connectedPhone else { return status.title }
        return p.address != nil ? "Connected · Wi-Fi" : "Connected"
    }
}

/// The phone in miniature: its own wallpaper behind glass, a black bezel and a thin metal edge.
private struct PhoneThumb: View {
    let wallpaper: NSImage?
    let on: Bool
    var body: some View {
        let w: CGFloat = 22, h: CGFloat = 42
        ZStack {
            if let wallpaper {
                Image(nsImage: wallpaper).resizable().interpolation(.high).scaledToFill().frame(width: w, height: h)
            } else {
                LinearGradient(colors: [Color(red: 0.51, green: 0.39, blue: 1), Color(red: 0.2, green: 0.14, blue: 0.5)], startPoint: .top, endPoint: .bottom)
            }
            LinearGradient(stops: [.init(color: .white.opacity(0.25), location: 0), .init(color: .white.opacity(0), location: 0.45)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .frame(width: w, height: h)
        .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
        .padding(1.6)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.black))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color(white: 0.62), lineWidth: 0.6))
        .shadow(color: .black.opacity(0.22), radius: 2, y: 1)
        .saturation(on ? 1 : 0.15)
        .opacity(on ? 1 : 0.7)
        .accessibilityHidden(true)
    }
}

/// Battery like the menu bar shows it: percentage, then the glyph.
private struct BatteryGlyph: View {
    let battery: BatteryView
    var body: some View {
        HStack(spacing: 3) {
            Text("\(battery.level)%").monospacedDigit()
            Image(systemName: battery.charging ? "battery.100percent.bolt"
                  : battery.level > 75 ? "battery.100percent" : battery.level > 50 ? "battery.75percent"
                  : battery.level > 25 ? "battery.50percent" : battery.level > 10 ? "battery.25percent" : "battery.0percent")
                .font(.system(size: 12))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(battery.level <= 15 && !battery.charging ? Color.red : Color.secondary)
        }
    }
}

// MARK: - Call

private struct MenuCallModule: View {
    @EnvironmentObject var model: AppModel
    let call: CallInfo
    var body: some View {
        Module {
            HStack(spacing: 10) {
                Image(systemName: "phone.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 26, height: 26).background(Circle().fill(Color.green))
                VStack(alignment: .leading, spacing: 0) {
                    Text(call.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(call.state == .ringing ? "Incoming call" : "On a call").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                if call.state == .ringing {
                    RoundAction(symbol: "phone.down.fill", color: .red) { model.calls.decline() }
                    RoundAction(symbol: "phone.fill", color: .green) { model.calls.answer() }
                } else {
                    RoundAction(symbol: "phone.down.fill", color: .red) { model.calls.end() }
                }
            }
            .padding(10)
        }
    }
}

private struct RoundAction: View {
    let symbol: String
    let color: Color
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                .frame(width: 28, height: 28).background(Circle().fill(color))
        }
        .buttonStyle(.plain).focusEffectDisabled()
    }
}

// MARK: - Primary modules (the two big things: mirror and send)

private struct MenuPrimaryModules: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let connected = model.connectedPhone != nil
        HStack(spacing: 10) {
            BigModule(symbol: "rectangle.on.rectangle", title: "Mirror",
                      detail: connected ? "Phone screen" : "Not connected",
                      disabled: !connected) { model.openMirror() }
            BigModule(symbol: "paperplane.fill", title: "Send Files", detail: "Or drop here") { model.chooseFilesToSend() }
        }
    }
}

private struct BigModule: View {
    let symbol: String
    let title: String
    let detail: String
    var active = false
    var disabled = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Module(hover: hover && !disabled) {
                HStack(spacing: 8) {
                    CircleIcon(symbol: symbol, active: active, size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                        Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10).padding(.vertical, 10)
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
        .onHover { hover = $0 }
    }
}

// MARK: - Shortcuts row (Control Center–style round buttons)

private struct MenuShortcuts: View {
    @EnvironmentObject var model: AppModel
    let open: OpenMainAction
    var body: some View {
        let unread = model.state.sms.threads.reduce(0) { $0 + $1.unreadCount }
        HStack(spacing: 0) {
            RoundShortcut(symbol: "message.fill", title: "Messages", badge: unread) { open(.messages) }
            RoundShortcut(symbol: "phone.fill", title: "Calls") { open(.calls) }
            RoundShortcut(symbol: "photo.on.rectangle", title: "Photos") { open(.photos) }
            RoundShortcut(symbol: "folder.fill", title: "Files") { open(.files) }
            RoundShortcut(symbol: model.phoneRinging ? "speaker.slash.fill" : "bell.and.waves.left.and.right.fill",
                          title: model.phoneRinging ? "Stop" : "Find Phone", active: model.phoneRinging) { model.findPhone.toggle() }
                .disabled(model.connectedPhone == nil && !model.phoneRinging)
                .opacity(model.connectedPhone == nil && !model.phoneRinging ? 0.5 : 1)
        }
        .padding(.vertical, 4)
    }
}

private struct RoundShortcut: View {
    let symbol: String
    let title: String
    var badge = 0
    var active = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(active ? Color.white : Color.primary.opacity(0.85))
                    .frame(width: 40, height: 40)
                    .background { if active { Circle().fill(Color.accentColor) } else { RoundShortcutDisc(hover: hover) } }
                    .overlay(alignment: .topTrailing) {
                        if badge > 0 {
                            Text(badge > 99 ? "99+" : "\(badge)").font(.system(size: 9.5, weight: .bold)).foregroundStyle(.white)
                                .padding(.horizontal, 4.5).frame(minWidth: 16, minHeight: 16)
                                .background(Capsule().fill(Color.red))
                                .offset(x: 5, y: -3)
                        }
                    }
                Text(title).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hover = $0 }
        .help(title)
    }
}

// MARK: - Latest notifications

private struct MenuNotifications: View {
    @EnvironmentObject var model: AppModel
    let open: OpenMainAction

    var body: some View {
        let items = model.state.notifications.items
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text("Recent Notifications").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                if items.count > 3 {
                    Button("Show All") { open(.notifications) }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 9).padding(.top, 2).padding(.bottom, 3)
            ForEach(items.prefix(3)) { MenuNotificationRow(item: $0, open: open) }
        }
        .padding(.horizontal, 5).padding(.vertical, 6)
    }
}

private struct MenuNotificationRow: View {
    @EnvironmentObject var model: AppModel
    let item: NotificationsInfo.Item
    let open: OpenMainAction
    @State private var hover = false

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            AppIcon(name: item.appName, png: item.iconPng, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline) {
                    Text(item.title.isEmpty ? item.appName : item.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    if hover {
                        Button { model.notifications.dismiss(ids: [item.id]) } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain).help("Clear on Mac and phone")
                    } else {
                        Text(shortAgo(item.postedAt)).font(.system(size: 10.5)).foregroundStyle(.tertiary).monospacedDigit()
                    }
                }
                if !item.text.isEmpty { Text(item.text).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2) }
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hover ? Color.primary.opacity(0.07) : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { open(.notifications) }
    }
}

/// The round button's disc: a white platter in light mode, a soft light one in dark, like Control Center's.
private struct RoundShortcutDisc: View {
    let hover: Bool
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let light = scheme == .light
        Circle()
            .fill(Color.white.opacity(light ? (hover ? 0.8 : 0.6) : (hover ? 0.16 : 0.09)))
            .overlay(Circle().strokeBorder(light ? Color.black.opacity(0.05) : Color.white.opacity(0.07), lineWidth: 0.5))
            .shadow(color: .black.opacity(light ? 0.05 : 0), radius: 1.5, y: 0.5)
    }
}
