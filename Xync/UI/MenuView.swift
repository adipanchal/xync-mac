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

            if s.phones.isEmpty {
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
                if let p = model.mainPhone {
                    MenuItemRow(title: p.paused ? "Connect \(p.name)" : "Disconnect \(p.name)") {
                        if p.paused { model.server.connect(deviceId: p.deviceId) } else { model.server.disconnect(deviceId: p.deviceId) }
                    }
                }
                MenuItemRow(title: "Open Xync") { open(.home) }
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
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { DispatchQueue.main.async { model.files.send([url]) } }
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
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(active ? Color.white : Color.primary.opacity(0.85))
            .frame(width: size, height: size)
            .background(Circle().fill(active ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.primary.opacity(0.1))))
    }
}

/// A Control Center–style module: a softly filled rounded rectangle.
private struct Module<Content: View>: View {
    var hover = false
    @ViewBuilder let content: Content
    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(hover ? 0.1 : 0.055)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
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
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                CircleIcon(symbol: "iphone.gen3", active: phone != nil, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(s.phones.isEmpty ? "Xync" : model.phoneName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(subtitle(status)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if let b = phone?.battery { BatteryGlyph(battery: b) }
            }
            if phone == nil, let d = status.detail, !s.phones.isEmpty {
                Text(d).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 40)
                    .onTapGesture { if s.versionMismatch != nil { model.server.dismissVersionWarning() } }
            }
        }
    }

    private func subtitle(_ status: PhoneStatus) -> String {
        guard let p = model.connectedPhone else { return status.title }
        return p.address != nil ? "Connected · Wi-Fi" : "Connected"
    }
}

/// Battery like the menu bar shows it: percentage, then the glyph.
private struct BatteryGlyph: View {
    let battery: BatteryView
    var body: some View {
        HStack(spacing: 4) {
            Text("\(battery.level)%").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
            Image(systemName: battery.charging ? "battery.100percent.bolt"
                  : battery.level > 75 ? "battery.100percent" : battery.level > 50 ? "battery.75percent"
                  : battery.level > 25 ? "battery.50percent" : battery.level > 10 ? "battery.25percent" : "battery.0percent")
                .font(.system(size: 15))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(battery.level <= 15 && !battery.charging ? Color.red : Color.primary)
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
                      active: connected, disabled: !connected) { model.openMirror() }
            BigModule(symbol: "paperplane.fill", title: "Send Files", detail: "Or drop here", active: false) { model.chooseFilesToSend() }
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
                    CircleIcon(symbol: symbol, active: active, size: 28)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        Text(detail).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 9).padding(.vertical, 9)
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
        Module {
            HStack(spacing: 0) {
                RoundShortcut(symbol: "message.fill", title: "Messages", badge: unread) { open(.messages) }
                RoundShortcut(symbol: "phone.fill", title: "Calls") { open(.calls) }
                RoundShortcut(symbol: "photo.fill.on.rectangle.fill", title: "Photos") { open(.photos) }
                RoundShortcut(symbol: "folder.fill", title: "Files") { open(.files) }
            }
            .padding(.vertical, 10).padding(.horizontal, 4)
        }
    }
}

private struct RoundShortcut: View {
    let symbol: String
    let title: String
    var badge = 0
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.9))
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.primary.opacity(hover ? 0.18 : 0.1)))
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
