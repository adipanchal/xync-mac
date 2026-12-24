import XyncCore
import SwiftUI

/// The menu bar popover, laid out like Control Center: separate glass controls on a four-column grid,
/// which the user picks, sizes and arranges with Edit Controls (MenuControls.swift).
/// The whole popover is a drop target for sending files.
struct MenuView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage(MenuGrid.key) private var stored = ""
    @AppStorage(MenuGrid.notificationsKey) private var showNotifications = true
    @State private var editing = false
    @State private var dropping = false

    var body: some View {
        let s = model.state
        let open = OpenMainAction(openWindow: openWindow, model: model)
        let usable = !s.phones.isEmpty && model.license.status != .storageUnavailable && !model.license.status.locked
        VStack(spacing: MenuGrid.gap) {
            if !usable {
                MenuHeader()
                MenuCard { setup(open).padding(14) }
            } else {
                if let call = s.call { MenuCallModule(call: call) }
                if MenuLayout(stored: stored).rows > 0 { MenuControlGrid(stored: $stored, editing: $editing, open: open) }
                if editing {
                    MenuNotificationsSwitch(shown: $showNotifications)
                    MenuControlGallery(stored: $stored)
                } else {
                    let active = s.transfers.filter { !$0.finished }
                    if !active.isEmpty {
                        MenuCard { VStack(alignment: .leading, spacing: 8) { ForEach(active.prefix(3)) { TransferRow(t: $0) } }.padding(14) }
                    }
                    if let until = s.pairingModeUntil, until > Date() { MenuCard { ConnectPhoneButton() } }
                    if showNotifications && s.notifications.enabled && !s.notifications.items.isEmpty { MenuNotifications(open: open) }
                }
            }

            MenuFooter(stored: $stored, showNotifications: $showNotifications, editing: $editing, canEdit: usable, open: open)
        }
        .frame(width: MenuGrid.width)
        .padding(MenuGrid.margin)
        .background { ClearMenuWindow() }
        .menuAppearance()
        .onAppear {
            editing = false
            // the Messages badge needs the thread list; fetch it once if nothing has asked yet
            let sms = model.state.sms
            if model.connectedPhone != nil, sms.threads.isEmpty, !sms.loadingThreads { model.sms.refreshThreads() }
        }
        .overlay {
            if dropping {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.down.doc.fill").font(.system(size: 30)).foregroundStyle(Color.accentColor)
                    Text("Send to \(model.phoneName)").font(.system(size: 13, weight: .semibold))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: MenuGrid.radius, style: .continuous).fill(.ultraThinMaterial))
                .overlay(RoundedRectangle(cornerRadius: MenuGrid.radius, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2))
                .padding(6)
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

    /// Instead of the controls: no phone yet, the trial is over, or the Keychain can't be read.
    @ViewBuilder private func setup(_ open: OpenMainAction) -> some View {
        if model.license.status == .storageUnavailable {
            Button { model.license.retryStorage() } label: { Text("Retry Keychain Access").frame(maxWidth: .infinity) }.controlSize(.large)
        } else if model.license.status.locked {
            HStack(spacing: 8) {
                Button { model.showLicenseSheet() } label: { Text("Enter Key…").frame(maxWidth: .infinity) }
                Button { model.openBuyPage() } label: { Text("Buy Xync").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        } else if let until = model.state.pairingModeUntil, until > Date() {
            ConnectPhoneButton()
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text("Get your phone's notifications, texts, calls, photos and screen right here on your Mac.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button { open(.home) } label: { Text("Set Up Xync…").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }
        }
    }
}

// MARK: - Building blocks

extension Color {
    /// The second line on the menu's glass, as bright as Control Center's (`.secondary` gets lost on it).
    static let menuDetail = Color.primary.opacity(0.7)
}

/// A full-width glass card for what isn't a control: a call, transfers, notifications.
struct MenuCard<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .menuGlass(in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }
}

extension View {
    /// White on dimmed glass in light mode too, as Control Center does since macOS 26. ClearMenuWindow does the window's part.
    @ViewBuilder fileprivate func menuAppearance() -> some View {
        if #available(macOS 26.0, *) { environment(\.colorScheme, .dark) } else { self }
    }

    /// Control Center's surface: Liquid Glass straight on the desktop (macOS 26+), or a softly filled module on
    /// the popover's own material before that.
    @ViewBuilder func menuGlass<S: InsettableShape>(in shape: S, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            self.modifier(MenuGlass(shape: shape, interactive: interactive))
        } else {
            self.background(MenuModuleFill(shape: shape))
        }
    }
}

/// SwiftUI's clear glass is paler than Control Center's, which dims what's behind it, deepens its colours and is still
/// a soft grey on black. These numbers were fitted to the real one over eight solid colours (macOS 27.3), with MenuHalo
/// behind. The glass is behind the content, so that the content's colours stay.
@available(macOS 26.0, *)
private struct MenuGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    let interactive: Bool
    func body(content: Content) -> some View {
        let glass = Glass.clear.tint(Color(white: 0.25).opacity(0.38))
        content.background {
            Color.clear.glassEffect(interactive ? glass.interactive() : glass, in: shape).saturation(1.6)
        }
    }
}

private struct MenuModuleFill<S: InsettableShape>: View {
    let shape: S
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let light = scheme == .light
        shape.fill(Color.white.opacity(light ? 0.58 : 0.075))
            .overlay(shape.strokeBorder(light ? Color.black.opacity(0.05) : Color.white.opacity(0.07), lineWidth: 0.5))
            .shadow(color: .black.opacity(light ? 0.05 : 0), radius: 1.5, y: 0.5)
    }
}

// MARK: - Footer

/// Edit Controls in the middle like Control Center's, with the window and the rest of the menu around it.
private struct MenuFooter: View {
    @EnvironmentObject var model: AppModel
    @Binding var stored: String
    @Binding var showNotifications: Bool
    @Binding var editing: Bool
    let canEdit: Bool
    let open: OpenMainAction

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                if editing {
                    let unchanged = stored.isEmpty && showNotifications
                    capsule("Reset") { withAnimation(MenuGrid.spring) { stored = ""; showNotifications = true } }
                        .disabled(unchanged).opacity(unchanged ? 0.5 : 1)
                    capsule("Done") { withAnimation(MenuGrid.spring) { editing = false } }
                } else {
                    capsule("Open Xync") { open(.home) }
                    if canEdit { capsule("Edit Controls") { withAnimation(MenuGrid.spring) { editing = true } } }
                    more
                }
            }
            if !editing, let left = model.license.status.trialLeft {
                capsule("Buy Xync · \(left)") { model.openBuyPage() }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var more: some View {
        Button {
            var items: [MoreMenu.Item] = [.init(title: "Settings…", key: ",") { open(.settings) }]
            if Updater.enabled { items.append(.init(title: "Check for Updates…") { Updater.shared.checkForUpdates() }) }
            MoreMenu.show(items as [MoreMenu.Item?] + [nil, .init(title: "Quit Xync", key: "q") { NSApp.terminate(nil) }])
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.menuDetail)
                .frame(width: 34, height: 24).contentShape(Capsule())
        }
        .buttonStyle(.plain).focusEffectDisabled()
        .menuGlass(in: Capsule(), interactive: true)
        .help("Settings and more").accessibilityLabel("More")
    }

    private func capsule(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.menuDetail)
                .padding(.horizontal, 11).frame(height: 24).contentShape(Capsule())
        }
        .buttonStyle(.plain).focusEffectDisabled()
        .menuGlass(in: Capsule(), interactive: true)
    }
}

/// The standard menu behind "…", opened at the pointer.
@MainActor
private enum MoreMenu {
    struct Item { let title: String; var key = ""; let run: () -> Void }

    private final class Target: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func pick() { run() }
    }

    /// nil = a separator.
    static func show(_ items: [Item?]) {
        let menu = NSMenu()
        for item in items {
            guard let item else { menu.addItem(.separator()); continue }
            let target = Target(item.run)
            let i = NSMenuItem(title: item.title, action: #selector(Target.pick), keyEquivalent: item.key)
            i.target = target
            i.representedObject = target // the item's own target is weak
            menu.addItem(i)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

// MARK: - Header

/// Above the setup card, where there are no controls and so no phone among them: what's the matter.
private struct MenuHeader: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let status = model.phoneStatus
        MenuCard {
            HStack(spacing: 11) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Xync").font(.system(size: 13, weight: .semibold))
                    Text(status.title).font(.system(size: 11)).foregroundStyle(Color.menuDetail)
                    if let d = status.detail {
                        Text(d).font(.system(size: 11)).foregroundStyle(Color.menuDetail).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(14)
        }
    }
}

// MARK: - Call

private struct MenuCallModule: View {
    @EnvironmentObject var model: AppModel
    let call: CallInfo
    var body: some View {
        MenuCard {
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
            .padding(14)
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

// MARK: - Latest notifications

/// The latest ones, stacked like in Notification Center: a title with its buttons, then a card for each.
private struct MenuNotifications: View {
    @EnvironmentObject var model: AppModel
    let open: OpenMainAction
    @State private var clearing = false // the ✕ asks first by turning into "Clear All", like the system's

    var body: some View {
        let items = model.state.notifications.items
        VStack(spacing: 7) {
            HStack(spacing: 7) {
                Text("Notifications").font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 4)
                if items.count > 3 { pill { open(.notifications) } label: { Text("Show All").padding(.horizontal, 10) } }
                pill {
                    if clearing { model.notifications.dismiss(ids: items.map(\.id)) }
                    withAnimation(MenuGrid.spring) { clearing.toggle() }
                } label: {
                    if clearing { Text("Clear All").padding(.horizontal, 10) }
                    else { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 22) }
                }
                .help("Clear all on Mac and phone").accessibilityLabel("Clear All")
            }
            .padding(.leading, 6).padding(.top, 4)
            .onHover { if !$0, clearing { withAnimation(MenuGrid.spring) { clearing = false } } }
            ForEach(items.prefix(3)) { MenuNotificationRow(item: $0, open: open) }
        }
    }

    private func pill<L: View>(_ action: @escaping () -> Void, @ViewBuilder label: () -> L) -> some View {
        Button(action: action) {
            label().font(.system(size: 11, weight: .medium)).foregroundStyle(Color.menuDetail).frame(height: 22).contentShape(Capsule())
        }
        .buttonStyle(.plain).focusEffectDisabled()
        .menuGlass(in: Capsule(), interactive: true)
    }
}

private struct MenuNotificationRow: View {
    @EnvironmentObject var model: AppModel
    let item: NotificationsInfo.Item
    let open: OpenMainAction
    @State private var hover = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        HStack(spacing: 11) {
            AppIcon(name: item.appName, png: item.iconPng, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline) {
                    Text(item.title.isEmpty ? item.appName : item.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    if hover {
                        Button { model.notifications.dismiss(ids: [item.id]) } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(Color.menuDetail)
                        }
                        .buttonStyle(.plain).help("Clear on Mac and phone")
                    } else {
                        Text(shortAgo(item.postedAt)).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                if !item.text.isEmpty { Text(item.text).font(.system(size: 12)).foregroundStyle(.primary.opacity(0.88)).lineLimit(2) }
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .contentShape(shape)
        .menuGlass(in: shape, interactive: true)
        .onHover { hover = $0 }
        .onTapGesture { open(.notifications) }
    }
}
