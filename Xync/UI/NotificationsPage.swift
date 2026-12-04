import AppKit
import XyncCore
import SwiftUI

/// Notifications, like Notification Center: what's on the phone right now as cards, stacked by app (reply / clear from here),
/// then the main switch and the per-app switches.
struct NotificationsPage: View {
    @EnvironmentObject var model: AppModel
    /// Apps switched on or off during this visit.
    @State private var switched: Set<String> = []
    @State private var showAll = false
    @State private var search = ""
    /// Apps whose stack is open.
    @State private var open: Set<String> = []

    var body: some View {
        let info = model.state.notifications
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if info.enabled { onPhone(info) }
                settings(info)
            }
            .padding(.horizontal, 24).padding(.vertical, 20)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Notifications")
        .onAppear { model.notifications.refreshApps() }
        .onDisappear { switched = []; showAll = false; search = "" }
        .onChange(of: model.connectedPhone?.id) { model.notifications.refreshApps() }
    }

    private func onPhone(_ info: NotificationsInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionHeader(title: "On Your Phone")
                Spacer()
                if !info.items.isEmpty {
                    Button("Clear All") { model.notifications.dismiss(ids: info.items.map(\.id)) }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule).help("Clears them here and on your phone")
                }
            }
            .padding(.leading, 4)
            if info.items.isEmpty {
                Group {
                    if model.connectedPhone == nil {
                        EmptyNote(symbol: "bell.slash", title: "Your phone isn't connected", detail: "Its notifications appear here when it is.")
                    } else {
                        EmptyNote(symbol: "bell", title: "No Notifications", detail: "You're all caught up.")
                    }
                }
                .padding(.vertical, 10).cardSurface()
            } else {
                ForEach(AppStack.make(info.items)) { stack in
                    StackView(stack: stack, open: Binding(get: { open.contains(stack.id) },
                                                          set: { if $0 { open.insert(stack.id) } else { open.remove(stack.id) } }))
                }
            }
        }
    }

    private func settings(_ info: NotificationsInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Show on This Mac").padding(.leading, 4)
            VStack(spacing: 0) {
                SwitchRow(title: "Phone Notifications", detail: info.enabled ? "Banners include Reply. Clearing one here also clears it on your phone."
                                                                             : "Off. Your phone still shows its notifications as usual.",
                          isOn: Binding(get: { info.enabled }, set: { model.notifications.setEnabled($0) })) {
                    IconTile(symbol: "bell.badge.fill", color: .red, size: 28)
                }
                if info.authorized == false {
                    RowDivider()
                    HStack {
                        Label("macOS is blocking Xync's banners", systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                        Spacer()
                        Button("Open System Settings…") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                        }
                    }
                    .padding(.vertical, 8)
                }
                if let f = info.lastFailure {
                    RowDivider()
                    Label(f, systemImage: "xmark.octagon.fill").symbolRenderingMode(.multicolor).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 4)
            .cardSurface()
            if info.enabled { apps(info) }
        }
    }

    /// The apps of the last 24 hours, newest first, then every app on the phone, folded away.
    @ViewBuilder private func apps(_ info: NotificationsInfo) -> some View {
        // One you switch off stays until you leave the page, so it can be switched back.
        let recent = info.apps.filter { $0.recent && (!$0.muted || switched.contains($0.id)) }
            .sorted { $0.lastNotified ?? .distantPast > $1.lastNotified ?? .distantPast }
        HStack {
            SectionHeader(title: "Recent Apps")
            Spacer()
            if !recent.isEmpty {
                Button("Clear") { withAnimation(.snappy) { model.notifications.clearRecentApps() } }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule)
                    .help("Empties this list. Nothing changes on your phone, and apps come back with their next notification.")
            }
        }
        .padding(.leading, 4).padding(.top, 14)
        if recent.isEmpty {
            Text("No apps have notified you lately.")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 16).cardSurface()
        } else {
            appRows(recent) { $0.muted ? "Off" : $0.lastNotified.map(lastSeen) ?? "Banners" }
        }
        if !info.apps.isEmpty { allApps(info) }
    }

    @ViewBuilder private func allApps(_ info: NotificationsInfo) -> some View {
        let off = info.apps.filter(\.muted).count
        Button { withAnimation(.snappy) { showAll.toggle() } } label: {
            HStack(spacing: 12) {
                IconTile(symbol: "square.grid.2x2.fill", color: .indigo, size: 28)
                Text("All Apps").font(.system(size: 13))
                Spacer()
                if info.loadingApps { ProgressView().controlSize(.small) }
                Text(off == 0 ? "\(info.apps.count)" : "\(info.apps.count) · \(off) off").foregroundStyle(.secondary).monospacedDigit()
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(showAll ? 90 : 0))
            }
            .padding(.vertical, 12).padding(.horizontal, 14).contentShape(Rectangle())
        }
        .buttonStyle(.plain).cardSurface().padding(.top, 14)
        .accessibilityLabel("All Apps, \(info.apps.count), \(off) off").accessibilityValue(showAll ? "Expanded" : "Collapsed")
        if showAll {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search apps", text: $search).textFieldStyle(.plain)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain).accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
            let shown = info.apps.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
            if shown.isEmpty {
                Text("No apps match “\(search)”.").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 16).cardSurface()
            } else {
                appRows(shown) { $0.muted ? "Off" : "Banners" }
            }
        }
        Text((model.connectedPhone == nil ? "Connect your phone to see all its apps. " : "")
             + "Turning an app off only hides it on this Mac. It still notifies on your phone.")
            .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14)
    }

    private func appRows(_ apps: [NotificationsInfo.App], detail: @escaping (NotificationsInfo.App) -> String) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(apps) { app in
                SwitchRow(title: app.name, detail: detail(app),
                          isOn: Binding(get: { !app.muted }, set: { on in
                              switched.insert(app.id)
                              model.notifications.setMuted(app.packageName, !on)
                          })) {
                    AppIcon(name: app.name, png: app.iconPng, size: 28)
                }
                if app.id != apps.last?.id { RowDivider() }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 4)
        .cardSurface()
    }

    private func lastSeen(_ date: Date) -> String {
        Date().timeIntervalSince(date) < 60 ? "Just now" : date.formatted(.relative(presentation: .named)).capitalizedFirst
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

private struct RowDivider: View {
    var body: some View { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5).padding(.leading, 40) }
}

private struct SwitchRow<Icon: View>: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool
    @ViewBuilder var icon: Icon

    var body: some View {
        HStack(spacing: 12) {
            icon
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13))
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityHidden(true) // the switch says it
            Spacer(minLength: 12)
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
        .padding(.vertical, 8)
    }
}

// MARK: - Notifications on the phone

/// One app's notifications, newest first.
private struct AppStack: Identifiable {
    let id: String // package name
    var items: [NotificationsInfo.Item]

    /// In the order of each app's newest notification.
    static func make(_ items: [NotificationsInfo.Item]) -> [AppStack] {
        var stacks: [AppStack] = []
        for item in items {
            if let i = stacks.firstIndex(where: { $0.id == item.packageName }) { stacks[i].items.append(item) }
            else { stacks.append(AppStack(id: item.packageName, items: [item])) }
        }
        return stacks
    }
}

/// A single card, or several of one app: closed, the newest with the others peeking out below; open, all of them.
private struct StackView: View {
    @EnvironmentObject var model: AppModel
    let stack: AppStack
    @Binding var open: Bool

    var body: some View {
        let items = stack.items
        if items.count == 1 {
            NotificationCard(item: items[0])
        } else if open {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(items[0].appName).font(.headline)
                    Spacer()
                    Button("Show Less") { withAnimation(.snappy) { open = false } }
                    Button("Clear") { model.notifications.dismiss(ids: items.map(\.id)) }.help("Clears these here and on your phone")
                }
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                .padding(.leading, 4).padding(.top, 4)
                ForEach(items) { NotificationCard(item: $0) }
            }
        } else {
            VStack(spacing: 1.5) {
                NotificationCard(item: items[0], more: items.count - 1) { withAnimation(.snappy) { open = true } }
                peek(inset: 12, opacity: 0.045)
                if items.count > 2 { peek(inset: 26, opacity: 0.03) }
            }
        }
    }

    private func peek(inset: CGFloat, opacity: Double) -> some View {
        UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10, style: .continuous)
            .fill(Color.primary.opacity(opacity)).frame(height: 6).padding(.horizontal, inset)
    }
}

private struct NotificationCard: View {
    @EnvironmentObject var model: AppModel
    let item: NotificationsInfo.Item
    /// Others of the same app behind this one; `expand` shows them.
    var more = 0
    var expand: (() -> Void)? = nil
    @State private var hover = false
    @State private var replying = false
    @State private var reply = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                AppIcon(name: item.appName, png: item.iconPng, size: 36).help(item.appName)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(item.title.isEmpty ? item.appName : item.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(shortAgo(item.postedAt)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            .opacity(hover || replying ? 0 : 1)
                    }
                    if !item.text.isEmpty {
                        Text(item.text).font(.system(size: 13)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    }
                    if let expand {
                        Button("\(more) more from \(item.appName)", action: expand)
                            .buttonStyle(.plain).font(.caption.weight(.medium)).foregroundStyle(.secondary).padding(.top, 2)
                    }
                }
                .selectableText(expand == nil) // a closed stack opens when clicked, also on its text
            }
            if replying {
                HStack(spacing: 8) {
                    TextField("Reply to \(item.title.isEmpty ? item.appName : item.title)…", text: $reply)
                        .textFieldStyle(.plain).focused($focused)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                        .onSubmit(send)
                        .onExitCommand { replying = false; reply = "" }
                    Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.system(size: 22)).foregroundStyle(Color.accentColor) }
                        .buttonStyle(.plain).help("Send").accessibilityLabel("Send")
                        .disabled(reply.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(.leading, 48)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(hover: hover)
        .overlay(alignment: .topTrailing) {
            if hover || replying { actions.padding(8) }
        }
        .contentShape(Rectangle())
        .onTapGesture { expand?() }
        .onHover { hover = $0 }
        .contextMenu {
            if item.canReply { Button("Reply…") { replying = true; focused = true } }
            Button("Copy Text") { copyToPasteboard([item.title, item.text].filter { !$0.isEmpty }.joined(separator: "\n")) }
            Divider()
            Button("Clear") { model.notifications.dismiss(ids: [item.id]) }
            Button("Turn Off \(item.appName) on This Mac") { model.notifications.setMuted(item.packageName, true) }
        }
    }

    private var actions: some View {
        HStack(spacing: 4) {
            if item.canReply {
                Button { replying.toggle(); focused = replying } label: { Image(systemName: "arrowshape.turn.up.left.fill") }
                    .help("Reply").accessibilityLabel("Reply")
            }
            Button { model.notifications.dismiss(ids: [item.id]) } label: { Image(systemName: "xmark") }
                .help("Clear on Mac and phone").accessibilityLabel("Clear")
        }
        .buttonStyle(.bordered).buttonBorderShape(.circle).controlSize(.small)
    }

    private func send() {
        let t = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        model.notifications.reply(id: item.id, text: t)
        reply = ""; replying = false
    }
}

private extension View {
    @ViewBuilder func selectableText(_ on: Bool) -> some View {
        if on { textSelection(.enabled) } else { textSelection(.disabled) }
    }
}

/// The phone app's icon as sent with its notifications, or a quiet monogram until one arrives.
struct AppIcon: View {
    let name: String
    let png: Data?
    var size: CGFloat = 24
    var body: some View {
        if let png, let image = NSImage(data: png) {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                .fill(LinearGradient(colors: [Color(white: 0.55), Color(white: 0.38)], startPoint: .top, endPoint: .bottom))
                .frame(width: size, height: size)
                .overlay {
                    Text(name.first.map { String($0).uppercased() } ?? "?")
                        .font(.system(size: size * 0.46, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                }
                .overlay(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
        }
    }
}
