import XyncCore
import SwiftUI

// The menu bar popover's controls: the grid, each control in its sizes, and Edit Controls.
// Which ones there are and how they pack is MenuLayout (XyncCore).

/// Control Center's own measurements: 64 pt cells, 12 pt apart.
enum MenuGrid {
    static let key = "menuControls"
    static let notificationsKey = "menuNotifications"
    static let cell: CGFloat = 64, gap: CGFloat = 12, margin: CGFloat = 12
    static let radius: CGFloat = 32
    static let width = length(MenuLayout.columns)
    static let spring = Animation.spring(response: 0.34, dampingFraction: 0.82)

    static func length(_ cells: Int) -> CGFloat { cells <= 0 ? 0 : CGFloat(cells) * (cell + gap) - gap }

    static func frame(_ s: MenuLayout.Slot) -> CGRect {
        CGRect(x: CGFloat(s.column) * (cell + gap), y: CGFloat(s.row) * (cell + gap),
               width: length(s.item.size.columns), height: length(s.item.size.rows))
    }

    /// A point on the grid in cells, the unit MenuLayout works in.
    static func cells(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x + gap / 2) / (cell + gap), y: (p.y + gap / 2) / (cell + gap)) }
}

// MARK: - The grid

struct MenuControlGrid: View {
    @Binding var stored: String
    @Binding var editing: Bool
    let open: OpenMainAction
    @State private var drag: Drag?
    @State private var resizing: Resize?
    @State private var hovered: MenuControl?

    private struct Drag { let control: MenuControl; let start: CGRect; var offset: CGSize }
    private struct Resize { let control: MenuControl; let start: CGSize }

    var body: some View {
        let layout = MenuLayout(stored: stored)
        // drawn in a fixed order, so reordering moves the views and never ends the drag that caused it
        let slots = layout.slots.sorted { $0.id.rawValue < $1.id.rawValue }
        ZStack(alignment: .topLeading) {
            Color.clear.frame(width: MenuGrid.width, height: MenuGrid.length(layout.rows))
            ForEach(slots) { slot in
                let frame = MenuGrid.frame(slot)
                let held = drag?.control == slot.id ? drag : nil
                let origin = held.map { CGPoint(x: $0.start.minX + $0.offset.width, y: $0.start.minY + $0.offset.height) } ?? frame.origin
                tile(slot, layout)
                    .frame(width: frame.width, height: frame.height)
                    .scaleEffect(held == nil ? 1 : 1.05)
                    .offset(x: origin.x, y: origin.y)
                    .zIndex(held == nil ? 0 : 1)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .frame(width: MenuGrid.width, alignment: .topLeading)
        .coordinateSpace(name: MenuGrid.key)
        .onChange(of: editing) { _, on in if !on { drag = nil; resizing = nil } }
    }

    @ViewBuilder private func tile(_ slot: MenuLayout.Slot, _ layout: MenuLayout) -> some View {
        let control = slot.id
        MenuControlTile(control: control, size: slot.item.size, editing: editing, open: open)
            .allowsHitTesting(!editing)
            .overlay {
                if editing {
                    Color.clear.contentShape(Rectangle()).gesture(dragging(slot))
                        .accessibilityLabel(control.title)
                        .accessibilityAction(named: "Remove") { change { $0.remove(control) } }
                }
            }
            .overlay(alignment: .topLeading) {
                if editing { RemoveBadge(label: "Remove \(control.title)") { change { $0.remove(control) } }.offset(x: -2, y: -2) }
            }
            .overlay(alignment: .bottomTrailing) {
                if editing, let next = layout.nextSize(of: control) {
                    ResizeHandle()
                        .opacity(resizing?.control == control || (resizing == nil && drag == nil && hovered == control) ? 1 : 0)
                        .animation(.easeOut(duration: 0.15), value: hovered)
                        .gesture(sizing(slot))
                        .help("Drag to resize")
                        .accessibilityElement().accessibilityAddTraits(.isButton).accessibilityLabel("Resize \(control.title)")
                        .accessibilityAction { change { $0.resize(control, to: next) } }
                }
            }
            .onHover { if $0 { hovered = control } else if hovered == control { hovered = nil } }
            .contextMenu {
                if let next = layout.nextSize(of: control) { Button("Change Size") { change { $0.resize(control, to: next) } } }
                Button("Remove \(control.title)") { change { $0.remove(control) } }
                if !editing {
                    Divider()
                    Button("Edit Controls…") { withAnimation(MenuGrid.spring) { editing = true } }
                }
            }
    }

    private func dragging(_ slot: MenuLayout.Slot) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named(MenuGrid.key))
            .onChanged { v in
                var d = drag?.control == slot.id ? drag! : Drag(control: slot.id, start: MenuGrid.frame(slot), offset: .zero)
                d.offset = v.translation
                drag = d
                let center = CGPoint(x: d.start.midX + v.translation.width, y: d.start.midY + v.translation.height)
                let now = MenuLayout(stored: stored), moved = now.moving(slot.id, to: MenuGrid.cells(center))
                if moved != now { withAnimation(MenuGrid.spring) { stored = moved.stored } }
            }
            .onEnded { _ in withAnimation(MenuGrid.spring) { drag = nil } }
    }

    /// The control takes the size closest to where its corner is pulled; a click goes to the next one.
    private func sizing(_ slot: MenuLayout.Slot) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(MenuGrid.key))
            .onChanged { v in
                let r = resizing?.control == slot.id ? resizing! : Resize(control: slot.id, start: MenuGrid.frame(slot).size)
                resizing = r
                guard hypot(v.translation.width, v.translation.height) > 3 else { return }
                func distance(_ size: MenuControl.Size) -> CGFloat {
                    hypot(MenuGrid.length(size.columns) - r.start.width - v.translation.width,
                          MenuGrid.length(size.rows) - r.start.height - v.translation.height)
                }
                if let size = slot.id.sizes.min(by: { distance($0) < distance($1) }), size != MenuLayout(stored: stored).slots.first(where: { $0.id == slot.id })?.item.size {
                    change { $0.resize(slot.id, to: size) }
                }
            }
            .onEnded { v in
                if hypot(v.translation.width, v.translation.height) <= 3, let next = MenuLayout(stored: stored).nextSize(of: slot.id) {
                    change { $0.resize(slot.id, to: next) }
                }
                resizing = nil
            }
    }

    private func change(_ edit: (inout MenuLayout) -> Void) {
        var l = MenuLayout(stored: stored)
        edit(&l)
        withAnimation(MenuGrid.spring) { stored = l.stored }
    }
}

/// The dark ⊖ on a control's corner while editing, like Control Center's.
private struct RemoveBadge: View {
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Capsule().fill(.white).frame(width: 9.5, height: 1.75)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.black.opacity(0.6)))
                .drawingGroup() // or the menu's vibrancy thins the dark out
                .contentShape(Circle())
        }
        .buttonStyle(.plain).focusEffectDisabled()
        .help(label).accessibilityLabel(label)
    }
}

/// The white arc on a control's bottom right corner while editing and pointed at.
private struct ResizeHandle: View {
    var body: some View {
        Path { p in
            let r = MenuGrid.radius // the frame is the corner itself, so its middle is the frame's top left
            p.addArc(center: .zero, radius: r + 1.5, startAngle: .degrees(22), endAngle: .degrees(68), clockwise: false)
        }
        .stroke(.white, style: StrokeStyle(lineWidth: 5, lineCap: .round))
        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        .frame(width: MenuGrid.radius, height: MenuGrid.radius)
        .contentShape(Rectangle().inset(by: -4).offset(x: 6, y: 6))
    }
}

/// While editing, where the latest notifications are otherwise: whether the menu shows them.
struct MenuNotificationsSwitch: View {
    @Binding var shown: Bool

    var body: some View {
        MenuCard {
            Toggle(isOn: $shown) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Show Notifications").font(.system(size: 13, weight: .semibold))
                    Text(shown ? "The latest ones, below the controls" : "Hidden here, still in Notification Center")
                        .font(.system(size: 11)).foregroundStyle(Color.menuDetail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch).controlSize(.small)
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
    }
}

/// Below the grid while editing: the controls that aren't in the menu. Click one to add it.
struct MenuControlGallery: View {
    @Binding var stored: String

    var body: some View {
        let available = MenuLayout(stored: stored).available
        MenuCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("Add Controls").font(.system(size: 13, weight: .semibold))
                if available.isEmpty {
                    Text("All controls are in the menu.").font(.system(size: 11)).foregroundStyle(.secondary)
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4, alignment: .top), count: 4), spacing: 12) {
                        ForEach(available) { c in
                            Button {
                                var l = MenuLayout(stored: stored)
                                l.add(c)
                                withAnimation(MenuGrid.spring) { stored = l.stored }
                            } label: {
                                VStack(spacing: 5) {
                                    Image(systemName: c.symbol).font(.system(size: 16, weight: .medium))
                                        .frame(width: 42, height: 42).background(Circle().fill(Color.primary.opacity(0.1)))
                                    Text(c.title).font(.system(size: 10)).foregroundStyle(.secondary)
                                        .multilineTextAlignment(.center).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                }
                                .frame(maxWidth: .infinity).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).focusEffectDisabled()
                            .help("Add \(c.title)").accessibilityLabel("Add \(c.title)")
                        }
                    }
                }
            }
            .padding(16)
        }
    }
}

// MARK: - Controls

extension MenuControl {
    var title: String {
        switch self {
        case .phone: "Phone"
        case .mirror: "Mirror"
        case .sendFiles: "Send Files"
        case .messages: "Messages"
        case .calls: "Calls"
        case .contacts: "Contacts"
        case .photos: "Photos"
        case .files: "Files"
        case .notifications: "Notifications"
        case .findPhone: "Find Phone"
        case .nowPlaying: "Now Playing"
        case .volume: "Phone Volume"
        case .clipboard: "Clipboard"
        case .phoneAlerts: "Phone Alerts"
        case .ring: "Ring on Mac"
        case .receivedFiles: "Received"
        }
    }

    var symbol: String {
        switch self {
        case .phone: "smartphone"
        case .mirror: "rectangle.on.rectangle"
        case .sendFiles: "paperplane.fill"
        case .messages: "message.fill"
        case .calls: "phone.fill"
        case .contacts: "person.crop.circle.fill"
        case .photos: "photo.on.rectangle"
        case .files: "folder.fill"
        case .notifications: "bell.badge.fill"
        case .findPhone: "bell.and.waves.left.and.right.fill"
        case .nowPlaying: "play.fill"
        case .volume: "speaker.wave.2.fill"
        case .clipboard: "doc.on.clipboard.fill"
        case .phoneAlerts: "app.badge.fill"
        case .ring: "phone.arrow.down.left.fill"
        case .receivedFiles: "tray.and.arrow.down.fill"
        }
    }
}

/// One control, in the size the user gave it.
private struct MenuControlTile: View {
    @EnvironmentObject var model: AppModel
    @AppStorage(Ringer.enabledKey) private var ringOnMac = true
    let control: MenuControl
    let size: MenuControl.Size
    let editing: Bool
    let open: OpenMainAction

    var body: some View {
        switch control {
        case .nowPlaying: PlayerTile(size: size)
        case .volume: VolumeTile(size: size)
        default: ButtonTile(size: size, look: look)
        }
    }

    private var look: ButtonTile.Look {
        let s = model.state
        let connected = model.connectedPhone != nil
        func page(_ section: AppModel.Section, _ detail: String, badge: Int = 0) -> ButtonTile.Look {
            .init(control, detail: detail, badge: editing ? 0 : badge) { open(section) }
        }
        func toggle(_ on: Bool, _ set: @escaping (Bool) -> Void) -> ButtonTile.Look {
            .init(control, detail: on ? "On" : "Off", on: on, isToggle: true) { set(!on) }
        }
        switch control {
        case .phone:
            // like Wi-Fi's: the disc is lit while connected, a click connects or disconnects
            guard s.versionMismatch == nil, let phone = model.mainPhone else {
                return .init(control, title: model.phoneName, detail: "Update Needed", help: model.phoneStatus.detail) { open(.home) }
            }
            let battery = model.connectedPhone?.battery.map { " · \($0.level)%" } ?? ""
            return .init(control, title: phone.name, detail: phone.paused ? "Off" : connected ? "On" + battery : "Searching…",
                         help: phone.paused ? "Connect \(phone.name)" : connected ? "Disconnect \(phone.name)" : model.phoneStatus.detail,
                         on: connected, isToggle: true) {
                if phone.paused { model.server.connect(deviceId: phone.deviceId) } else { model.server.disconnect(deviceId: phone.deviceId) }
            }
        case .mirror:
            let live = s.mirror.status == .streaming, on = live || s.mirror.status == .requesting
            return .init(control, detail: !connected ? "Not Connected" : live ? "On" : on ? "Connecting…" : "Phone Screen",
                         help: on ? "Stop mirroring" : nil, on: on, enabled: connected, isToggle: true) {
                if on { model.mirror.stop() } else { model.openMirror() } // stopping closes the window too
            }
        case .sendFiles: return .init(control, detail: "Or Drop Here") { model.chooseFilesToSend() }
        case .messages:
            let unread = s.sms.threads.reduce(0) { $0 + $1.unreadCount }
            return page(.messages, unread == 0 ? "No Unread" : "\(unread) Unread", badge: unread)
        case .calls: return page(.calls, "Recents")
        case .contacts: return page(.contacts, "On Your Phone")
        case .photos: return page(.photos, "Library")
        case .files: return page(.files, "On Your Phone")
        case .notifications:
            let n = s.notifications.items.count
            return page(.notifications, n == 0 ? "None" : "\(n) New", badge: n)
        case .findPhone:
            let on = model.phoneRinging
            return .init(control, symbol: on ? "speaker.slash.fill" : nil, title: on ? "Stop" : nil, detail: on ? "Ringing" : model.ringRefused ? "Off on Phone" : "Play Sound",
                         on: on, enabled: connected || on) { model.findPhone.toggle() }
        case .clipboard: return toggle(s.clipboardEnabled) { model.clipboard.setEnabled($0) }
        case .phoneAlerts: return toggle(s.notifications.enabled) { model.notifications.setEnabled($0) }
        case .ring: return toggle(ringOnMac) { ringOnMac = $0 }
        case .receivedFiles: return .init(control, detail: "In Finder") { model.openReceivedFiles() }
        case .nowPlaying, .volume: return .init(control, detail: "") {}
        }
    }
}

/// A button or switch: a circle with its symbol, or a wide capsule with the name and state.
private struct ButtonTile: View {
    struct Look {
        let symbol: String, title: String, detail: String
        let help: String? // the tooltip, if not just the name of a small one
        let on: Bool, isToggle: Bool, enabled: Bool
        let badge: Int
        let action: () -> Void
        init(_ c: MenuControl, symbol: String? = nil, title: String? = nil, detail: String, help: String? = nil, on: Bool = false, enabled: Bool = true,
             isToggle: Bool = false, badge: Int = 0, action: @escaping () -> Void) {
            self.symbol = symbol ?? c.symbol; self.title = title ?? c.title; self.detail = detail; self.help = help
            self.on = on; self.isToggle = isToggle; self.enabled = enabled; self.badge = badge; self.action = action
        }
    }

    let size: MenuControl.Size
    let look: Look
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let small = size == .small
        let shape = RoundedRectangle(cornerRadius: MenuGrid.radius, style: small ? .circular : .continuous)
        Button(action: look.action) {
            Group {
                if small {
                    symbol(22).foregroundStyle(look.on ? onGlyph : .primary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background { if look.on { Circle().fill(onDisc) } }
                } else {
                    HStack(spacing: 8) {
                        symbol(17).foregroundStyle(look.on ? onGlyph : .primary)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(look.on ? AnyShapeStyle(onDisc) : AnyShapeStyle(Color.primary.opacity(0.1))))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(look.title).font(.system(size: 12, weight: .semibold))
                            Text(look.detail).font(.system(size: 11)).foregroundStyle(Color.menuDetail)
                        }
                        .lineLimit(1).minimumScaleFactor(0.85)
                    }
                    .padding(.leading, 14).padding(.trailing, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain).focusEffectDisabled()
        .disabled(!look.enabled)
        .opacity(look.enabled ? 1 : 0.45)
        .menuGlass(in: shape, interactive: look.enabled)
        .overlay(alignment: .topTrailing) {
            if small, look.badge > 0 { // the wide one says it in words
                Text(look.badge > 99 ? "99+" : "\(look.badge)").font(.system(size: 10.5, weight: .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
                    .background(Capsule().fill(Color.red))
                    .drawingGroup() // drawn as a picture, or the menu's vibrancy washes the red out
                    .accessibilityHidden(true)
            }
        }
        .help(look.help ?? (small ? look.title : ""))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(look.title).accessibilityValue(look.detail)
        .accessibilityAddTraits(look.isToggle ? [.isButton, .isToggle] : .isButton)
        .accessibilityAction { if look.enabled { look.action() } }
    }

    // On, like the system's: a white disc with a coloured symbol on dark glass, the other way round on light.
    private var onDisc: Color { scheme == .dark ? .white : .accentColor }
    private var onGlyph: Color { scheme == .dark ? .accentColor : .white }

    private func symbol(_ size: CGFloat) -> some View {
        Image(systemName: look.symbol).font(.system(size: size, weight: .medium)).contentTransition(.symbolEffect(.replace))
    }
}

/// What the phone plays: the square one like Control Center's, or one row across.
private struct PlayerTile: View {
    @EnvironmentObject var model: AppModel
    let size: MenuControl.Size

    var body: some View {
        let p = model.connectedPhone == nil ? nil : model.nowPlaying
        let title = Text(p == nil ? "Not Playing" : p?.title ?? "Unknown").font(.system(size: 12, weight: .semibold))
        let artist = p.map { $0.artist?.isEmpty == false ? $0.artist! : $0.appName ?? "" } ?? ""
        let art = Artwork(image: p == nil ? nil : model.nowPlayingArt, size: 40)
        Group {
            if size == .large {
                VStack(alignment: .leading, spacing: 0) {
                    art
                    Spacer(minLength: 0)
                    title.lineLimit(1)
                    if !artist.isEmpty { Text(artist).font(.system(size: 11)).foregroundStyle(Color.menuDetail).lineLimit(1) }
                    TransportButtons(p: p, size: .small).frame(maxWidth: .infinity).padding(.top, 6)
                }
                .padding(14)
            } else {
                HStack(spacing: 10) {
                    art
                    VStack(alignment: .leading, spacing: 1) {
                        title.lineLimit(1)
                        if !artist.isEmpty { Text(artist).font(.system(size: 11)).foregroundStyle(Color.menuDetail).lineLimit(1) }
                    }
                    Spacer(minLength: 4)
                    TransportButtons(p: p, size: .small)
                }
                .padding(.leading, 16).padding(.trailing, 14)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .menuGlass(in: RoundedRectangle(cornerRadius: MenuGrid.radius, style: .continuous))
        .accessibilityElement(children: .contain).accessibilityLabel("Now Playing")
    }
}

/// The phone's media volume, like Control Center's Sound.
private struct VolumeTile: View {
    @EnvironmentObject var model: AppModel
    let size: MenuControl.Size
    @State private var hover = false

    var body: some View {
        let volume = model.connectedPhone == nil ? nil : model.phoneVolume
        VStack(alignment: .leading, spacing: 7) {
            Text("Phone Volume").font(.system(size: 12, weight: .semibold)).lineLimit(1)
            HStack(spacing: 8) {
                Image(systemName: "speaker.fill").font(.system(size: 12))
                LevelBar(level: Double(volume ?? 0) / 100, knob: hover && volume != nil) { model.player.setVolume(Int(($0 * 100).rounded())) }
                if size == .full { Image(systemName: "speaker.wave.3.fill").font(.system(size: 12)) }
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .disabled(volume == nil).opacity(volume == nil ? 0.45 : 1)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .menuGlass(in: RoundedRectangle(cornerRadius: MenuGrid.radius, style: .continuous))
        .help(volume != nil ? "" : model.connectedPhone == nil ? "Connect your phone to change its volume"
              : model.nowPlaying != nil ? "This can't be changed for what's playing now" : "Turn on Now playing in Xync on your phone")
    }
}

/// Control Center's slider: a thin bar that shows its knob when pointed at. Click or drag anywhere on it.
private struct LevelBar: View {
    let level: Double
    let knob: Bool
    let set: (Double) -> Void
    @State private var dragging: Double?

    var body: some View {
        let shown = min(1, max(0, dragging ?? level))
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.15))
                Capsule().fill(Color.primary.opacity(0.9)).frame(width: geo.size.width * shown)
            }
            .frame(height: 4)
            .frame(maxHeight: .infinity)
            .overlay {
                if knob || dragging != nil {
                    SliderKnob(pressed: dragging != nil)
                        .position(x: min(max(SliderKnob.width / 2, geo.size.width * shown), geo.size.width - SliderKnob.width / 2), y: geo.size.height / 2)
                        .transition(.opacity) // no scale: it would be around the middle of the bar, and slide the knob in
                }
            }
            .animation(.easeOut(duration: 0.15), value: knob)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: dragging != nil)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    let l = min(1, max(0, v.location.x / max(1, geo.size.width)))
                    dragging = l
                    set(l)
                }
                .onEnded { _ in dragging = nil })
        }
        .frame(height: 16)
        .accessibilityElement().accessibilityLabel("Phone volume").accessibilityValue("\(Int(shown * 100))%")
        .accessibilityAdjustableAction { set(min(1, max(0, level + ($0 == .increment ? 0.1 : -0.1)))) }
    }
}

/// A white pill that turns into a drop of clear glass, with the bar showing through, while it's dragged. Drawn, since
/// real glass shows what's behind the window and not the bar.
private struct SliderKnob: View {
    static let width: CGFloat = 18
    let pressed: Bool

    var body: some View {
        if pressed {
            let lit = Gradient(stops: [.init(color: .white, location: 0), .init(color: .white.opacity(0.15), location: 0.35),
                                       .init(color: .white.opacity(0.15), location: 0.65), .init(color: .white, location: 1)])
            ZStack {
                Capsule().fill(.black.opacity(0.25)).blur(radius: 4).offset(y: 6)
                Capsule().fill(LinearGradient(gradient: lit, startPoint: .top, endPoint: .bottom)).opacity(0.28)
                Capsule().inset(by: 1).strokeBorder(LinearGradient(gradient: lit, startPoint: .top, endPoint: .bottom), lineWidth: 0.75).opacity(0.55)
                Capsule().strokeBorder(.black.opacity(0.45), lineWidth: 1)
            }
            .frame(width: 24, height: 19)
            .padding(16) // room for the shadow
            .drawingGroup() // or the menu's vibrancy thins the dark out
        } else {
            Capsule().fill(.white).frame(width: Self.width, height: 14).shadow(color: .black.opacity(0.2), radius: 1.5, y: 0.5)
        }
    }
}
