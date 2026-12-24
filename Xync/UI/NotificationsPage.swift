import AppKit
import XyncCore
import SwiftUI

/// What's on the phone right now, as cards stacked by app (reply / clear from here).
/// Which apps show on this Mac is behind the toolbar button.
struct NotificationsPage: View {
    @EnvironmentObject var model: AppModel
    /// Apps whose stack is open.
    @State private var open: Set<String> = []
    @State private var choosing = false

    var body: some View {
        let info = model.state.notifications
        VStack(spacing: 0) {
            problems(info)
            if info.items.isEmpty { empty(info) } else { cards(info) }
        }
        .navigationTitle("Notifications")
        .toolbar {
            ToolbarItemGroup {
                if !info.items.isEmpty {
                    Button("Clear All") { model.notifications.dismiss(ids: info.items.map(\.id)) }
                        .help("Clears them here and on your phone")
                }
                Button { choosing.toggle() } label: { Label("Choose Apps", systemImage: "slider.horizontal.3") }
                    .help("Choose which apps show on this Mac")
                    .popover(isPresented: $choosing, arrowEdge: .bottom) { AppChooser().environmentObject(model) }
            }
        }
        .onAppear { model.notifications.refreshApps() }
        .onChange(of: model.connectedPhone?.id) { model.notifications.refreshApps() }
    }

    private func cards(_ info: NotificationsInfo) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(AppStack.make(info.items)) { stack in
                    StackView(stack: stack, open: Binding(get: { open.contains(stack.id) },
                                                          set: { if $0 { open.insert(stack.id) } else { open.remove(stack.id) } }))
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 20)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private func empty(_ info: NotificationsInfo) -> some View {
        if !info.enabled {
            VStack(spacing: 0) {
                EmptyNote(symbol: "bell.slash", title: "Phone notifications are off", detail: "They still show on your phone.")
                    .fixedSize()
                Button("Turn On") { model.notifications.setEnabled(true) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.connectedPhone == nil {
            EmptyNote(symbol: "bell.slash", title: "Your phone isn't connected", detail: "Its notifications appear here when it is.")
        } else if info.offOnPhone {
            EmptyNote(symbol: "bell.slash", title: "Notifications are off on your phone",
                      detail: "Open Xync on your phone, go to Features and switch on Notifications.")
        } else {
            EmptyNote(symbol: "bell", title: "No Notifications", detail: "You're all caught up.")
        }
    }

    /// Only there when something needs attention.
    @ViewBuilder private func problems(_ info: NotificationsInfo) -> some View {
        let blocked = info.enabled && info.authorized == false
        if blocked || info.lastFailure != nil {
            VStack(spacing: 8) {
                if blocked {
                    HStack {
                        Label("macOS is blocking Xync's banners", systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                        Spacer()
                        Button("Open System Settings…") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10).cardSurface()
                }
                if let f = info.lastFailure {
                    HStack {
                        Label(f, systemImage: "xmark.octagon.fill").symbolRenderingMode(.multicolor)
                        Spacer()
                        Button { model.notifications.clearFailure() } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).help("Dismiss").accessibilityLabel("Dismiss")
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10).cardSurface()
                }
            }
            .padding(.horizontal, 24).padding(.top, 20)
            .frame(maxWidth: 720)
        }
    }
}

// MARK: - Which apps show on this Mac

/// The main switch, then one list of the phone's apps, those that notified lately first.
struct AppChooser: View {
    @EnvironmentObject var model: AppModel
    /// Settings has the main switch right above its button.
    var mainSwitch = true
    @State private var search = ""
    /// The apps that are on and notified lately. Fixed while open, so rows don't move under the pointer.
    @State private var recent: [String] = []

    var body: some View {
        let info = model.state.notifications
        VStack(spacing: 0) {
            if mainSwitch {
                Toggle(isOn: Binding(get: { info.enabled }, set: { model.notifications.setEnabled($0) })) {
                    Text("Show on This Mac").font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch).controlSize(.small)
                .padding(.horizontal, 16).padding(.vertical, 14)
            }
            if info.enabled {
                searchField.padding(.horizontal, 12).padding(.top, mainSwitch ? 0 : 12).padding(.bottom, 8)
                Divider()
                list(info).frame(height: 340)
                if model.connectedPhone == nil {
                    Divider()
                    Text("Connect your phone to see all its apps.")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 10)
                }
            }
        }
        .frame(width: 320)
        .onAppear {
            model.notifications.refreshApps()
            recent = model.state.notifications.apps.filter { $0.recent && !$0.muted }
                .sorted { $0.lastNotified ?? .distantPast > $1.lastNotified ?? .distantPast }.map(\.id)
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search apps", text: $search).textFieldStyle(.plain)
                .multilineTextAlignment(.leading) // the Settings form would align it right
            if !search.isEmpty {
                Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
    }

    @ViewBuilder private func list(_ info: NotificationsInfo) -> some View {
        let found = info.apps.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
        if found.isEmpty {
            if info.loadingApps { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
            else { EmptyNote(symbol: "app.dashed", title: search.isEmpty ? "No apps yet" : "No apps match “\(search)”") }
        } else {
            let first = search.isEmpty ? recent.compactMap { id in found.first { $0.id == id } } : []
            let rest = first.isEmpty ? found : found.filter { !recent.contains($0.id) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if !first.isEmpty {
                        caption("Recent")
                        ForEach(first) { row($0) }
                        if !rest.isEmpty { caption("Other Apps") }
                    }
                    ForEach(rest) { row($0) }
                }
                .padding(.horizontal, 16).padding(.vertical, 6)
            }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 8).padding(.bottom, 2)
    }

    private func row(_ app: NotificationsInfo.App) -> some View {
        Toggle(isOn: Binding(get: { !app.muted }, set: { model.notifications.setMuted(app.packageName, !$0) })) {
            HStack(spacing: 10) {
                AppIcon(name: app.name, png: app.iconPng, size: 24)
                Text(app.name).font(.system(size: 13)).lineLimit(1)
                Spacer(minLength: 8)
            }
        }
        .toggleStyle(.switch).controlSize(.mini)
        .padding(.vertical, 6)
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
