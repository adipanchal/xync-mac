import AppKit
import XyncCore
import SwiftUI
import UniformTypeIdentifiers

/// Home: the phone on top, in its wallpaper's light; then today's numbers and what happened recently.
/// Files dropped anywhere on the page go to the phone.
struct HomePage: View {
    @EnvironmentObject var model: AppModel
    /// With the sidebar hidden, the window buttons sit over this page, so it starts below them.
    var sidebarShown = true
    @State private var dropping = false
    @State private var editing = false
    @AppStorage(HomeLayout.orderKey) private var order = ""
    @AppStorage(HomeLayout.hiddenKey) private var hidden = ""
    @AppStorage(HomeLayout.automaticKey) private var automatic = false
    /// The automatic order, worked out when Home comes into view and then left alone, so nothing moves under the pointer.
    @State private var arranged: [HomeLayout.Section] = []
    /// This visit's order includes the phone's texts and calls.
    @State private var settled = false
    @State private var outOfSight = false

    var body: some View {
        let s = model.state
        let paired = !s.phones.isEmpty
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PhoneHeader()
                if paired {
                    if let call = s.call { CallStrip(call: call) }
                    sections
                    Button("Edit Home…") { editing = true }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.regular)
                        .frame(maxWidth: .infinity).padding(.top, 4)
                        .help("Choose and order what Home shows")
                } else {
                    SetupCard()
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 28)
            .frame(maxWidth: 920, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(alignment: .top) {
            WallpaperLight(wallpaper: model.phoneWallpaper, lit: model.connectedPhone != nil || !paired)
                .frame(height: 420).ignoresSafeArea()
        }
        .ignoresSafeArea(.container, edges: sidebarShown ? .top : [])
        .overlay { if dropping { DropHint(phone: model.phoneName) } }
        .animation(.easeOut(duration: 0.15), value: dropping)
        .onDrop(of: paired ? [.fileURL] : [], isTargeted: $dropping) { providers in
            let selection = model.state.selectionID
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { DispatchQueue.main.async { model.files.send([url], selection: selection) } }
                }
            }
            return true
        }
        .sheet(isPresented: $editing) { HomeEditor(arranged: arranged) }
        .onAppear(perform: loadContacts)
        .onAppear(perform: arrange)
        .onChange(of: automatic) { arrange() }
        .onChange(of: loaded) { if loaded, !settled { arrange() } } // Home opened before the phone had answered
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { n in
            guard let w = n.object as? NSWindow, w.identifier?.rawValue == "main" else { return }
            let visible = w.occlusionState.contains(.visible)
            if visible, outOfSight { arrange() }
            outOfSight = !visible
        }
        .onChange(of: model.connectedPhone?.id) { _, _ in loadContacts() }
        .hiddenWindowTitle("Home")
    }

    /// The chosen sections in the chosen order: the numbers across the page, the others two by two.
    @ViewBuilder private var sections: some View {
        let off = HomeLayout.hidden(hidden)
        let shown = (automatic && !arranged.isEmpty ? arranged : HomeLayout.order(order)).filter { !off.contains($0) }
        let rows = HomeLayout.rows(shown)
        ForEach(rows, id: \.self) { row in
            if row.count == 2 {
                CardPair { section(row[0]) } trailing: { section(row[1]) }
            } else {
                section(row[0])
            }
        }
        if shown.isEmpty {
            EmptyNote(symbol: "square.grid.2x2", title: "Nothing on Home", detail: "Choose what to show with Edit Home.")
                .padding(.vertical, 20).frame(maxWidth: .infinity).cardSurface()
        }
    }

    @ViewBuilder private func section(_ s: HomeLayout.Section) -> some View {
        Group {
            switch s {
            case .stats: StatRow()
            case .messages: MessagesSection()
            case .calls: CallsSection()
            case .nowPlaying: NowPlayingSection()
            case .notifications: NotificationsSection()
            case .clipboard: ClipboardSection()
            case .files: FilesSection()
            }
        }
        .contextMenu {
            Button("Hide \(s.title)") { hidden = HomeLayout.setHidden(s, true, in: hidden) }
            Button("Edit Home…") { editing = true }
        }
    }

    /// The texts and calls Home shows are here.
    private var loaded: Bool {
        let off = HomeLayout.hidden(hidden)
        return (off.contains(.messages) || !model.state.sms.threads.isEmpty) && (off.contains(.calls) || model.state.phoneBook.recentsLoaded)
    }

    private func arrange() {
        settled = loaded
        arranged = automatic ? HomeLayout.arranged(order, by: model.homeActivity.latest(model.state, nowPlaying: model.nowPlaying)) : []
    }

    /// The rows show contact photos, which need the contacts.
    private func loadContacts() {
        let pb = model.state.phoneBook
        if model.connectedPhone != nil, pb.contactsNeeded, !pb.loadingContacts { model.phoneBook.refreshContacts() }
    }
}

extension View {
    /// No title and no toolbar band, so the page can start at the top of the window.
    @ViewBuilder func hiddenWindowTitle(_ title: String) -> some View {
        if #available(macOS 15.0, *) {
            self.navigationTitle(title).toolbar(removing: .title).toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        } else {
            self.navigationTitle("").toolbarBackground(.hidden, for: .windowToolbar)
        }
    }
}

/// Two sections side by side at the same height, or stacked when the window is narrow.
private struct CardPair<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 20) { cards }.fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 24) { cards }
        }
    }

    @ViewBuilder private var cards: some View {
        leading.frame(minWidth: 290, idealWidth: 290, maxWidth: .infinity)
        trailing.frame(minWidth: 290, idealWidth: 290, maxWidth: .infinity)
    }
}

/// A section's title that is also the way to its page: "Messages ›".
struct SectionHeader: View {
    let title: String
    var action: (() -> Void)? = nil
    @State private var hover = false

    var body: some View {
        if let action {
            Button(action: action) {
                HStack(spacing: 5) {
                    Text(title).font(.title3.bold())
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(hover ? .primary : .secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).focusEffectDisabled()
            .onHover { hover = $0 }
        } else {
            Text(title).font(.title3.bold())
        }
    }
}

/// A title above a soft, borderless group of rows.
struct HomeSection<Content: View>: View {
    let title: String
    var action: (() -> Void)? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: title, action: action).padding(.leading, 4)
            VStack(spacing: 0) { content }
                .padding(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .cardSurface()
        }
    }
}

extension View {
    /// The system's own button look: Liquid Glass where macOS has it.
    @ViewBuilder func headerButton(prominent: Bool) -> some View {
        Group {
            if #available(macOS 26.0, *) {
                if prominent { self.buttonStyle(.glassProminent) } else { self.buttonStyle(.glass) }
            } else {
                if prominent { self.buttonStyle(.borderedProminent) } else { self.buttonStyle(.bordered) }
            }
        }
        .controlSize(.large).buttonBorderShape(.capsule).focusEffectDisabled()
    }
}

/// Shown over the page while files are dragged onto it.
private struct DropHint: View {
    let phone: String
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "arrow.down.doc.fill").font(.system(size: 34)).foregroundStyle(Color.accentColor)
            Text("Send to \(phone)").font(.headline)
        }
        .padding(.horizontal, 36).padding(.vertical, 26)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.2))
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

// MARK: - The phone

private struct PhoneHeader: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let welcome = model.state.phones.isEmpty
        let status = model.phoneStatus
        let phone = model.connectedPhone
        HStack(spacing: 24) {
            PhoneFrame(wallpaper: model.phoneWallpaper, screen: model.phoneScreen, connected: phone != nil || welcome, width: 80)
            VStack(alignment: .leading, spacing: 4) {
                Text(welcome ? "Welcome to Xync" : model.phoneName).font(.largeTitle.bold()).lineLimit(2).minimumScaleFactor(0.8)
                Group {
                    if welcome {
                        Text("Your Android phone's notifications, texts, calls, photos and screen, right here on your Mac.")
                    } else {
                        HStack(spacing: 6) {
                            Circle().fill(status.color).frame(width: 8, height: 8)
                            Text(phone == nil ? status.title : "Connected").help(phone?.address ?? "")
                            // the rare action, quietly next to the state it changes (paused: the blue button connects;
                            // removing the phone lives in Settings, away from the everyday buttons)
                            if let main = model.mainPhone, !main.paused, !model.license.status.locked {
                                Text("·")
                                InlineLink(title: "Disconnect") { model.server.disconnect(deviceId: main.deviceId) }
                                    .help("Stops the connection but keeps the phone paired")
                            }
                        }
                        if phone == nil, let d = status.detail { Text(d) }
                    }
                }
                .font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !welcome {
                    HStack(spacing: 10) {
                        if let main = model.mainPhone, main.paused {
                            Button { model.server.connect(deviceId: main.deviceId) } label: { Text("Connect").padding(.horizontal, 10) }
                                .headerButton(prominent: true)
                        } else {
                            Button { model.openMirror() } label: { Label("Mirror", systemImage: "rectangle.on.rectangle").padding(.horizontal, 4) }
                                .headerButton(prominent: true)
                                .disabled(phone == nil).help("Show and use your phone's screen on this Mac")
                        }
                        Button { model.chooseFilesToSend() } label: { Label("Send Files", systemImage: "paperplane.fill").padding(.horizontal, 4) }
                            .headerButton(prominent: false)
                            .help("Choose files to send to your phone")
                        Button { model.findPhone.toggle() } label: {
                            Label(model.phoneRinging ? "Stop Ringing" : model.ringRefused ? "Off on Phone" : "Find Phone",
                                  systemImage: model.phoneRinging ? "speaker.slash.fill" : "bell.and.waves.left.and.right.fill").padding(.horizontal, 4)
                        }
                        .headerButton(prominent: false)
                        .disabled(phone == nil && !model.phoneRinging).help("Make your phone ring loudly, even in silent mode")
                    }
                    .padding(.top, 14)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

/// A text button that sits in a sentence: link colour, underlined under the pointer, no focus ring.
private struct InlineLink: View {
    let title: String
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) { Text(title).underline(hover) }
            .buttonStyle(.plain)
            .foregroundStyle(Color(nsColor: .linkColor))
            .focusEffectDisabled()
            .onHover { inside in
                hover = inside
                if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
    }
}

/// The wallpaper's colour falling on the top of the page and fading into the window, like album art in Music.
struct WallpaperLight: View {
    let wallpaper: NSImage?
    let lit: Bool
    /// Where the phone stands, 0…1 across the page.
    var phoneX: CGFloat = 0.12
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let tint = wallpaper.map(WallpaperTint.of) ?? WallpaperTint(hue: 0.69, saturation: 0.6)
        let colour = scheme == .dark ? tint.color(brightness: 0.62) : Color(hue: tint.hue, saturation: tint.saturation * 0.42, brightness: 1)
        ZStack {
            LinearGradient(stops: [.init(color: colour.opacity(0.62), location: 0), .init(color: colour.opacity(0.34), location: 0.4),
                                   .init(color: colour.opacity(0.1), location: 0.75), .init(color: colour.opacity(0), location: 1)],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [colour.opacity(0.5), colour.opacity(0)], center: UnitPoint(x: phoneX, y: 0.3), startRadius: 0, endRadius: 260)
        }
        .saturation(lit ? 1 : 0)
        .opacity(lit ? 1 : 0.5)
        .animation(.easeInOut(duration: 0.3), value: lit)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The wallpaper's most present colour (a plain average turns colourful pictures to mud).
struct WallpaperTint {
    var hue: Double
    var saturation: Double

    /// Greys are drawn darker: at the same brightness they look much lighter than a colour.
    func color(brightness: Double) -> Color {
        Color(hue: hue, saturation: saturation, brightness: brightness * (0.5 + 0.5 * min(saturation / 0.6, 1)))
    }

    /// Less colourful, for large areas with text on them.
    var soft: WallpaperTint { WallpaperTint(hue: hue, saturation: saturation * 0.7) }

    /// A light wash of the colour, for light mode.
    func pastel(_ amount: Double) -> Color { Color(hue: hue, saturation: min(saturation, 0.6) * amount, brightness: 0.97) }

    private final class Box { let tint: WallpaperTint; init(_ t: WallpaperTint) { tint = t } }
    private static let cache = NSCache<NSImage, Box>()

    static func of(_ image: NSImage) -> WallpaperTint {
        if let b = cache.object(forKey: image) { return b.tint }
        let tint = compute(image)
        cache.setObject(Box(tint), forKey: image)
        return tint
    }

    /// Sorts a tiny copy's pixels into 12 hues, weighted by how colourful they are, and averages the strongest.
    private static func compute(_ image: NSImage) -> WallpaperTint {
        let n = 24
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return WallpaperTint(hue: 0, saturation: 0) }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        var bins = [(weight: Double, x: Double, y: Double)](repeating: (0, 0, 0), count: 12)
        for i in stride(from: 0, to: px.count, by: 4) {
            let c = NSColor(srgbRed: CGFloat(px[i]) / 255, green: CGFloat(px[i + 1]) / 255, blue: CGFloat(px[i + 2]) / 255, alpha: 1)
            let h = Double(c.hueComponent), w = Double(c.saturationComponent * c.brightnessComponent)
            let b = min(Int(h * 12), 11)
            bins[b].weight += w
            bins[b].x += w * cos(h * 2 * .pi)
            bins[b].y += w * sin(h * 2 * .pi)
        }
        guard let top = bins.max(by: { $0.weight < $1.weight }), top.weight > 0 else { return WallpaperTint(hue: 0, saturation: 0) }
        let hue = atan2(top.y, top.x) / (2 * .pi)
        let colourful = bins.reduce(0) { $0 + $1.weight } / Double(n * n) // 0 for a grey picture
        return WallpaperTint(hue: hue < 0 ? hue + 1 : hue, saturation: colourful < 0.06 ? 0.08 : min(0.68, 0.45 + colourful * 0.5))
    }
}

/// The phone, drawn like a real one but no particular model: a thin titanium band with its side buttons, an even black
/// border, and a lock screen on its own home-screen wallpaper (§6.13), in its own screen shape. Every outline shares the
/// screen corner's centre, as on a real phone. Dimmed when not connected.
struct PhoneFrame: View {
    let wallpaper: NSImage?
    let screen: CGSize?
    let connected: Bool
    /// Of the screen; the border and the metal band come on top.
    var width: CGFloat = 80

    private var height: CGFloat { width / (screen.map { $0.width / $0.height } ?? (9.0 / 19.5)) }
    private var radius: CGFloat { width * 0.15 }
    private var border: CGFloat { width * 0.03 }
    private var band: CGFloat { max(1.25, width * 0.017) }
    private var hairline: CGFloat { min(0.75, width * 0.005) }

    private static func grey(_ w: Double) -> Color { Color(red: w * 0.98, green: w * 0.975, blue: w) }

    /// Brushed titanium: the long sides are even, the light turns around the corners.
    private var metal: AngularGradient {
        let s: [(Double, Double)] = [(0, 0.40), (0.14, 0.36), (0.19, 0.24), (0.235, 0.62), (0.265, 0.62), (0.31, 0.26), (0.36, 0.44),
                                     (0.5, 0.52), (0.64, 0.50), (0.69, 0.92), (0.735, 0.60), (0.765, 0.60), (0.81, 0.86), (0.86, 0.42), (1, 0.40)]
        return AngularGradient(stops: s.map { .init(color: Self.grey($0.1), location: $0.0) }, center: .center)
    }

    var body: some View {
        screenContent
            .frame(width: width, height: height)
            .clipShape(rounded(radius))
            .padding(border)
            .background(rounded(radius + border).fill(Color(white: 0.015)))
            // where the glass meets the metal
            .overlay(rounded(radius + border).strokeBorder(.white.opacity(0.10), lineWidth: hairline))
            .padding(band)
            .background(rounded(radius + border + band).fill(metal))
            // the band is rounded: bright along its middle, dark where it turns away
            .overlay(rounded(radius + border + band).strokeBorder(.black.opacity(0.45), lineWidth: hairline))
            .overlay(rounded(radius + border + band - hairline).strokeBorder(
                LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.12), .white.opacity(0.28)], startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: hairline).padding(hairline))
            .background(alignment: .topTrailing) { sideButtons }
            .compositingGroup()
            .shadow(color: .black.opacity(0.35), radius: width * 0.02, y: width * 0.012)
            .shadow(color: .black.opacity(0.35), radius: width * 0.16, y: width * 0.09)
            .saturation(connected ? 1 : 0.15)
            .opacity(connected ? 1 : 0.75)
            .animation(.easeInOut(duration: 0.3), value: connected)
            .accessibilityHidden(true)
    }

    private func rounded(_ r: CGFloat) -> RoundedRectangle { RoundedRectangle(cornerRadius: r, style: .continuous) }

    /// Volume and power: slim, sticking out by less than the band's thickness.
    private var sideButtons: some View {
        let out = max(0.75, width * 0.009)
        return VStack(spacing: height * 0.045) {
            ForEach([0.125, 0.075], id: \.self) { part in
                UnevenRoundedRectangle(bottomTrailingRadius: out, topTrailingRadius: out)
                    .fill(LinearGradient(stops: [.init(color: Self.grey(0.22), location: 0), .init(color: Self.grey(0.55), location: 0.06),
                                                 .init(color: Self.grey(0.42), location: 0.94), .init(color: Self.grey(0.16), location: 1)],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: out * 2, height: height * part)
            }
        }
        .padding(.top, height * 0.21)
        .offset(x: out)
    }

    private var screenContent: some View {
        ZStack(alignment: .top) {
            if let wallpaper {
                Image(nsImage: wallpaper).resizable().interpolation(.high).scaledToFill().frame(width: width, height: height)
            } else {
                LinearGradient(colors: [Color(red: 0.51, green: 0.39, blue: 1), Color(red: 0.2, green: 0.14, blue: 0.5)], startPoint: .top, endPoint: .bottom)
            }
            if connected {
                // lock screens darken the wallpaper a little behind the clock
                LinearGradient(stops: [.init(color: .black.opacity(0.22), location: 0), .init(color: .black.opacity(0.10), location: 0.3),
                                       .init(color: .clear, location: 0.5), .init(color: .black.opacity(0.12), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                clock
                Capsule().fill(.white.opacity(0.8)).frame(width: width * 0.28, height: max(0.75, width * 0.011))
                    .padding(.bottom, width * 0.04)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            } else {
                Image(systemName: "iphone.slash").font(.system(size: width * 0.32, weight: .light)).foregroundStyle(.white.opacity(0.85))
                    .frame(maxHeight: .infinity)
            }
            camera
        }
    }

    /// A hole in the screen with a lens in it.
    private var camera: some View {
        Circle().fill(.black)
            .overlay {
                Circle().fill(RadialGradient(colors: [Color(red: 0.16, green: 0.18, blue: 0.30), .black], center: .init(x: 0.4, y: 0.35),
                                             startRadius: 0, endRadius: width * 0.014))
                    .padding(width * 0.012)
            }
            .frame(width: width * 0.052, height: width * 0.052)
            .padding(.top, width * 0.045)
    }

    private var clock: some View {
        TimelineView(.everyMinute) { ctx in
            VStack(spacing: width * 0.005) {
                Text(ctx.date, format: .dateTime.weekday(.abbreviated).day().month(.wide))
                    .font(.system(size: width * 0.068, weight: .medium)).opacity(0.92)
                Text(ctx.date, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
                    .font(.system(size: width * 0.29, weight: .regular)).tracking(-width * 0.008)
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            .padding(.horizontal, width * 0.06)
            .foregroundStyle(.white)
            .padding(.top, width * 0.23)
        }
    }
}

// MARK: - First run

private struct SetupCard: View {
    var body: some View {
        SectionCard(title: "Connect your phone", subtitle: "Takes about a minute.") {
            VStack(alignment: .leading, spacing: 12) {
                SetupStep(n: 1, title: "Install Xync on your Android phone", text: "It's the companion to this Mac app.")
                SetupStep(n: 2, title: "Join the same Wi-Fi", text: "Or turn on the phone's hotspot and connect this Mac to it.")
                SetupStep(n: 3, title: "Scan to pair", text: "Click the button below, then scan the QR code with Xync on your phone.")
            }
            ConnectPhoneButton().padding(.top, 4)
        }
    }
}

private struct SetupStep: View {
    let n: Int
    let title: String
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)").font(.callout.bold()).foregroundStyle(.white)
                .frame(width: 24, height: 24).background(Circle().fill(Color.accentColor))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Call

private struct CallStrip: View {
    @EnvironmentObject var model: AppModel
    let call: CallInfo
    var body: some View {
        HStack(spacing: 12) {
            IconTile(symbol: "phone.fill", color: .green, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(call.state == .ringing ? "Incoming call" : "On a call").font(.caption).foregroundStyle(.secondary)
                Text(call.title).font(.headline)
            }
            Spacer()
            if call.state == .ringing {
                Button("Decline") { model.calls.decline() }.tint(.red)
                Button("Answer") { model.calls.answer() }.buttonStyle(.borderedProminent).tint(.green)
            } else {
                Button("End") { model.calls.end() }.buttonStyle(.borderedProminent).tint(.red)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.green.opacity(0.16)))
    }
}

// MARK: - Choosing what Home shows

/// What Home shows and in which order, kept in UserDefaults. Sections added in later versions appear, switched on, at the end.
enum HomeLayout {
    enum Section: String, CaseIterable, Identifiable {
        case stats, nowPlaying, messages, calls, notifications, clipboard, files
        var id: String { rawValue }
        var title: String {
            switch self {
            case .stats: "Today"
            case .messages: "Messages"
            case .calls: "Calls"
            case .nowPlaying: "Now Playing"
            case .notifications: "Notifications"
            case .clipboard: "Clipboard"
            case .files: "Files"
            }
        }
        var detail: String {
            switch self {
            case .stats: "Battery, unread texts, missed calls, notifications"
            case .messages: "Latest conversations"
            case .calls: "Recent calls"
            case .nowPlaying: "Control music and videos on your phone"
            case .notifications: "What's on your phone right now"
            case .clipboard: "Recently copied text and pictures"
            case .files: "Transfers and received files"
            }
        }
        var symbol: String {
            switch self {
            case .stats: "gauge.with.dots.needle.33percent"
            case .messages: "message.fill"
            case .calls: "phone.fill"
            case .nowPlaying: "play.fill"
            case .notifications: "bell.badge.fill"
            case .clipboard: "doc.on.clipboard.fill"
            case .files: "folder.fill"
            }
        }
        var color: Color {
            switch self {
            case .stats: .green
            case .messages: .blue
            case .calls: .green
            case .nowPlaying: .pink
            case .notifications: .red
            case .clipboard: .orange
            case .files: .cyan
            }
        }
        /// Takes the whole width of the page.
        var wide: Bool { self == .stats }
    }

    static let orderKey = "homeOrder"
    static let hiddenKey = "homeHidden"
    static let automaticKey = "homeAutomatic"
    static let standard: [Section] = [.stats, .nowPlaying, .messages, .calls, .notifications, .clipboard, .files]

    static func order(_ stored: String) -> [Section] {
        var order = stored.split(separator: ",").compactMap { Section(rawValue: String($0)) }
        // a section added in an update goes where it is in the standard order, after its neighbour there
        for (i, s) in standard.enumerated() where !order.contains(s) {
            let after = standard[..<i].last { order.contains($0) }
            order.insert(s, at: after.flatMap { order.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
        }
        return order
    }

    static func hidden(_ stored: String) -> Set<Section> { Set(stored.split(separator: ",").compactMap { Section(rawValue: String($0)) }) }

    /// Today first, then the newest activity; the user's own order decides between sections without any.
    static func arranged(_ stored: String, by times: [HomeActivity: Date]) -> [Section] {
        let own = Self.order(stored)
        return own.filter { HomeActivity(rawValue: $0.rawValue) == nil }
            + HomeActivityLog.sorted(own.compactMap { HomeActivity(rawValue: $0.rawValue) }, by: times).compactMap { Section(rawValue: $0.rawValue) }
    }

    static func setHidden(_ s: Section, _ on: Bool, in stored: String) -> String {
        var off = hidden(stored)
        if on { off.insert(s) } else { off.remove(s) }
        return standard.filter(off.contains).map(\.rawValue).joined(separator: ",")
    }

    static func encode(_ order: [Section]) -> String { order.map(\.rawValue).joined(separator: ",") }

    /// Wide sections on their own row; the others in pairs, a last one alone across the page.
    static func rows(_ shown: [Section]) -> [[Section]] {
        var rows: [[Section]] = [], pending: [Section] = []
        for s in shown {
            if s.wide {
                if !pending.isEmpty { rows.append(pending); pending = [] }
                rows.append([s])
            } else {
                pending.append(s)
                if pending.count == 2 { rows.append(pending); pending = [] }
            }
        }
        if !pending.isEmpty { rows.append(pending) }
        return rows
    }
}

/// The sheet behind "Edit Home…": a switch per section, drag to reorder (like Safari's start page options), or let Home order itself.
private struct HomeEditor: View {
    /// Home's order now, while it is automatic.
    let arranged: [HomeLayout.Section]
    @Environment(\.dismiss) private var dismiss
    @AppStorage(HomeLayout.orderKey) private var order = ""
    @AppStorage(HomeLayout.hiddenKey) private var hidden = ""
    @AppStorage(HomeLayout.automaticKey) private var automatic = false

    var body: some View {
        let sections = automatic && !arranged.isEmpty ? arranged : HomeLayout.order(order)
        let off = HomeLayout.hidden(hidden)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Edit Home").font(.headline)
                Text(automatic ? "Choose what Home shows." : "Choose what Home shows. Drag to change the order.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 14)
            Toggle(isOn: $automatic.animation(.snappy)) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Automatic Order")
                    Text("Newest activity first, each time you open Home").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch).controlSize(.small)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.055)))
            .padding(.horizontal, 14).padding(.bottom, 6)
            List {
                ForEach(sections) { s in
                    HStack(spacing: 10) {
                        if !automatic { Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).help("Drag to move") }
                        IconTile(symbol: s.symbol, color: s.color, size: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.title)
                            Text(s.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Toggle(s.title, isOn: Binding(get: { !off.contains(s) }, set: { hidden = HomeLayout.setHidden(s, !$0, in: hidden) }))
                            .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                    .padding(.vertical, 4)
                }
                .onMove(perform: automatic ? nil : { from, to in
                    var o = sections
                    o.move(fromOffsets: from, toOffset: to)
                    order = HomeLayout.encode(o)
                })
            }
            .listStyle(.inset(alternatesRowBackgrounds: false))
            .scrollDisabled(true)
            .frame(height: CGFloat(sections.count) * 46 + 12)
            Divider()
            HStack {
                Button("Reset") { order = ""; hidden = ""; automatic = false }.disabled(order.isEmpty && hidden.isEmpty && !automatic)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 400)
    }
}

// MARK: - Notifications

/// What's on the phone right now, newest first. Click to open the Notifications page.
private struct NotificationsSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let info = model.state.notifications
        let items = Array(info.items.prefix(4))
        HomeSection(title: "Notifications", action: { model.section = .notifications }) {
            if !info.enabled {
                EmptyNote(symbol: "bell.slash", title: "Phone Notifications are off", detail: "Turn them on in Notifications.")
            } else if model.connectedPhone == nil && items.isEmpty {
                EmptyNote(symbol: "bell", title: "Connect your phone to see notifications")
            } else if items.isEmpty {
                EmptyNote(symbol: "bell", title: "No Notifications", detail: "You're all caught up.")
            } else {
                ForEach(items) { NotificationRow(item: $0, divider: $0.id != items.last?.id) }
            }
        }
    }
}

private struct NotificationRow: View {
    @EnvironmentObject var model: AppModel
    let item: NotificationsInfo.Item
    let divider: Bool
    @State private var hover = false

    var body: some View {
        Button { model.section = .notifications } label: {
            HStack(spacing: 10) {
                AppIcon(name: item.appName, png: item.iconPng, size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    HStack {
                        Text(item.title.isEmpty ? item.appName : item.title).font(.system(size: 13)).lineLimit(1)
                        Spacer(minLength: 6)
                        if !hover {
                            Text(shortAgo(item.postedAt)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    Text(item.text.isEmpty ? item.appName : item.text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .padding(.vertical, 7).padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hover ? Color.primary.opacity(0.06) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .overlay(alignment: .topTrailing) {
            if hover {
                Button { model.notifications.dismiss(ids: [item.id]) } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).help("Clear on Mac and phone").accessibilityLabel("Clear").padding(.top, 8).padding(.trailing, 8)
            }
        }
        .overlay(alignment: .bottom) {
            if divider { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5).padding(.leading, 48) }
        }
    }
}

// MARK: - Today's numbers

/// Four equal tiles: battery, unread messages, missed calls and notifications. The last three open their page.
private struct StatRow: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 12) { battery; unread; missed; notifications }
    }

    private var online: Bool { model.connectedPhone != nil }

    private var battery: some View {
        let b = model.connectedPhone?.battery
        return StatTile(title: b?.charging == true ? "Charging" : "Battery", value: b.map { "\($0.level)%" } ?? "–", quiet: b == nil) {
            BatteryRing(battery: b)
        }
    }

    private var unread: some View {
        let threads = model.state.sms.threads
        let n = threads.reduce(0) { $0 + $1.unreadCount }
        return StatTile(title: "Unread", value: threads.isEmpty && !online ? "–" : "\(n)", quiet: n == 0, action: { model.section = .messages }) {
            AppStyleIcon(symbol: "message.fill", color: .blue, size: 32)
        }
    }

    private var missed: some View {
        let pb = model.state.phoneBook
        let n = pb.recents.filter {
            $0.kind == "missed" && Calendar.current.isDateInToday(Date(timeIntervalSince1970: Double($0.date) / 1000))
        }.count
        return StatTile(title: "Missed Today", value: pb.recentsLoaded ? "\(n)" : "–", quiet: n == 0, action: { model.section = .calls }) {
            AppStyleIcon(symbol: "phone.arrow.down.left.fill", color: .red, size: 32)
        }
    }

    private var notifications: some View {
        let info = model.state.notifications
        return StatTile(title: "Notifications", value: !info.enabled ? "Off" : online ? "\(info.items.count)" : "–",
                        quiet: !info.enabled || !online || info.items.isEmpty, action: { model.section = .notifications }) {
            AppStyleIcon(symbol: "bell.fill", color: .orange, size: 32)
        }
    }
}

/// Icon and number on top, label below. `quiet` greys the number when there's nothing to see.
private struct StatTile<Icon: View>: View {
    let title: String
    let value: String
    let quiet: Bool
    var action: (() -> Void)? = nil
    @ViewBuilder var icon: Icon
    @State private var hover = false

    var body: some View {
        if let action {
            Button(action: action) { tile.contentShape(Rectangle()) }
                .buttonStyle(.plain).focusEffectDisabled()
                .onHover { hover = $0 }
        } else {
            tile
        }
    }

    private var tile: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                icon
                Spacer(minLength: 0)
                Text(value).font(.system(size: 24, weight: .bold, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .foregroundStyle(quiet ? .secondary : .primary)
            }
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(hover: hover)
        .accessibilityElement(children: .combine)
    }
}

/// The battery level around a small phone, like the Batteries widget: green, red when low, empty when not connected.
private struct BatteryRing: View {
    let battery: BatteryView?

    var body: some View {
        let level = battery?.level ?? 0
        let charging = battery?.charging == true
        ZStack {
            Circle().stroke(Color.primary.opacity(0.12), lineWidth: 3.5)
            Circle().trim(from: 0, to: CGFloat(min(max(level, 0), 100)) / 100)
                .stroke(level <= 15 && !charging ? Color.red : .green, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .opacity(level > 0 ? 1 : 0) // a round cap would still draw a dot
            Image(systemName: charging ? "bolt.fill" : "smartphone").font(.system(size: 12, weight: .medium))
                .foregroundStyle(charging ? Color.green : .primary)
        }
        .padding(1.75)
        .frame(width: 32, height: 32)
        .animation(.easeInOut(duration: 0.4), value: level)
    }
}

/// A round icon with a glossy coloured glyph, like macOS app icons: on soft grey in dark mode, on white in light mode.
private struct AppStyleIcon: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 36
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let glossy = LinearGradient(colors: [blend(.white, 0.32), color, blend(.black, 0.18)], startPoint: .top, endPoint: .bottom)
        let dark = scheme == .dark
        // A little lighter than the card in both modes, so the circle looks raised. See-through in dark mode: the page's light shows.
        let tile = dark ? [Color.white.opacity(0.14), Color.white.opacity(0.08)] : [.white, .white]
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .medium))
            .foregroundStyle(glossy.shadow(.inner(color: .white.opacity(dark ? 0.55 : 0), radius: 0.6, y: 0.6)))
            .frame(width: size, height: size)
            .background(Circle().fill(LinearGradient(colors: tile, startPoint: .top, endPoint: .bottom)))
    }

    private func blend(_ other: NSColor, _ fraction: CGFloat) -> Color {
        let base = NSColor(color).usingColorSpace(.sRGB) ?? NSColor(color)
        return Color(nsColor: base.blended(withFraction: fraction, of: other) ?? base)
    }
}

// MARK: - Messages

private struct MessagesSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let sms = model.state.sms
        HomeSection(title: "Messages", action: { model.section = .messages }) {
            if sms.threads.isEmpty {
                if sms.loadingThreads { ProgressView().controlSize(.small).padding(.vertical, 18).frame(maxWidth: .infinity, maxHeight: .infinity) }
                else if let e = sms.error { EmptyNote(symbol: "exclamationmark.bubble", title: "Couldn't load messages", detail: e) }
                else if model.connectedPhone == nil { EmptyNote(symbol: "message", title: "Connect your phone to see messages") }
                else { EmptyNote(symbol: "message", title: "No messages", detail: "If you expected some, switch on Messages in Xync on your phone.") }
            } else {
                ForEach(Array(sms.threads.prefix(4).enumerated()), id: \.element.threadId) { i, t in
                    ThreadRow(thread: t, divider: i < min(4, sms.threads.count) - 1)
                }
            }
        }
        .onAppear(perform: load)
        .onChange(of: model.connectedPhone?.id) { _, _ in load() }
    }

    private func load() {
        let sms = model.state.sms
        if model.connectedPhone != nil, sms.threads.isEmpty, !sms.loadingThreads { model.sms.refreshThreads() }
    }
}

private struct ThreadRow: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var photos: ContactPhotos
    let thread: SmsThread
    let divider: Bool
    @State private var hover = false

    var body: some View {
        let contact = contactMatching(thread.addresses.first, in: model.state.phoneBook.contacts)
        let name = thread.contactName ?? thread.addresses.first.map(prettyNumber) ?? "Unknown"
        Button {
            if let a = thread.addresses.first { model.compose(to: a) } else { model.section = .messages }
        } label: {
            HStack(spacing: 10) {
                PersonAvatar(name: thread.contactName, size: 32, photo: contact.flatMap { photos.small[$0.contactId] },
                             business: isBusinessSender(thread.addresses.first ?? ""))
                VStack(alignment: .leading, spacing: 1) {
                    HStack {
                        Text(name).font(.system(size: 13, weight: thread.unreadCount > 0 ? .semibold : .regular)).lineLimit(1)
                        Spacer(minLength: 6)
                        Text(shortAgo(Date(timeIntervalSince1970: Double(thread.date) / 1000)))
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    HStack {
                        Text(thread.snippet).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 6)
                        if thread.unreadCount > 0 { Circle().fill(Color.accentColor).frame(width: 8, height: 8) }
                    }
                }
            }
            .padding(.vertical, 7).padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hover ? Color.primary.opacity(0.06) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .task(id: contact?.contactId) {
            if let c = contact, c.hasPhoto == true { model.phoneBook.requestPhotos([c.contactId], large: false) }
        }
        .overlay(alignment: .bottom) {
            if divider { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5).padding(.leading, 48) }
        }
    }
}

// MARK: - Calls

private struct CallsSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let pb = model.state.phoneBook
        HomeSection(title: "Calls", action: { model.section = .calls }) {
            if pb.recents.isEmpty {
                if pb.loadingRecents { ProgressView().controlSize(.small).padding(.vertical, 18).frame(maxWidth: .infinity, maxHeight: .infinity) }
                else if let e = pb.recentsError { EmptyNote(symbol: "phone.badge.exclamationmark", title: "Couldn't load calls", detail: e) }
                else if model.connectedPhone == nil { EmptyNote(symbol: "phone", title: "Connect your phone to see calls") }
                else { EmptyNote(symbol: "phone", title: "No recent calls", detail: "If you expected some, switch on Calls in Xync on your phone.") }
            } else {
                let groups = CallGroup.make(pb.recents, limit: 4)
                ForEach(groups) { g in CallRow(call: g.latest, count: g.count, divider: g.id != groups.last?.id) }
            }
        }
        .onAppear(perform: load)
        .onChange(of: model.connectedPhone?.id) { _, _ in load() }
    }

    private func load() {
        let pb = model.state.phoneBook
        if model.connectedPhone != nil, !pb.recentsLoaded, !pb.loadingRecents { model.phoneBook.refreshRecents() }
    }
}

private struct CallRow: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var photos: ContactPhotos
    let call: CallLogEntry
    let count: Int
    let divider: Bool
    @State private var hover = false

    private var missed: Bool { CallGroup.isMissed(call) }

    var body: some View {
        let contact = contactMatching(call.number, in: model.state.phoneBook.contacts)
        HStack(spacing: 10) {
            PersonAvatar(name: call.contactName, size: 32, photo: contact.flatMap { photos.small[$0.contactId] })
            VStack(alignment: .leading, spacing: 1) {
                Text((call.contactName ?? call.number.map(prettyNumber) ?? "Private number") + (count > 1 ? " (\(count))" : ""))
                    .font(.system(size: 13)).lineLimit(1).foregroundStyle(missed ? Color.red : Color.primary)
                Label(call.kindTitle, systemImage: call.symbol)
                    .font(.caption).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
            }
            Spacer(minLength: 6)
            if hover, let n = call.number {
                Button { model.calls.dial(n) } label: { Image(systemName: "phone.fill") }
                    .buttonStyle(.borderless).help("Call back").disabled(model.connectedPhone == nil)
            } else {
                Text(shortAgo(Date(timeIntervalSince1970: Double(call.date) / 1000)))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .padding(.vertical, 7).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hover ? Color.primary.opacity(0.06) : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .task(id: contact?.contactId) {
            if let c = contact, c.hasPhoto == true { model.phoneBook.requestPhotos([c.contactId], large: false) }
        }
        .overlay(alignment: .bottom) {
            if divider { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5).padding(.leading, 48) }
        }
    }
}

// MARK: - Clipboard & files

/// Text recently shared between the two devices. Click one to copy it again. (On/off is in Settings.)
private struct ClipboardSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let s = model.state
        let items = Array(s.clipboardHistory.prefix(4))
        HomeSection(title: "Clipboard") {
            if !s.clipboardEnabled {
                EmptyNote(symbol: "doc.on.clipboard", title: "Shared Clipboard is off", detail: "Turn it on in Settings.")
            } else if items.isEmpty {
                EmptyNote(symbol: "doc.on.clipboard", title: "Nothing copied yet", detail: "Text and pictures you copy on this Mac or share from your phone appear here.")
            } else {
                ForEach(items) { ClipRow(item: $0, divider: $0.id != items.last?.id) }
            }
        }
    }
}

private struct FilesSection: View {
    @EnvironmentObject var model: AppModel
    @State private var hover = false

    var body: some View {
        let transfers = model.state.transfers
        HomeSection(title: "Files", action: { model.section = .files }) {
            ForEach(transfers.prefix(3)) { t in TransferRow(t: t).padding(.vertical, 7).padding(.horizontal, 6) }
            Button { model.openReceivedFiles() } label: {
                HStack(spacing: 10) {
                    Image(systemName: "folder.fill").font(.system(size: 15)).foregroundStyle(Color.accentColor).frame(width: 20)
                    Text("Received Files").font(.system(size: 13))
                    Spacer(minLength: 6)
                    Image(systemName: "arrow.up.forward").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                }
                .frame(height: 16)
                .padding(.vertical, 8).padding(.horizontal, 6)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hover ? Color.primary.opacity(0.06) : .clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).focusEffectDisabled()
            .onHover { hover = $0 }
            .help("Show the files your phone sent, in Finder")
            if transfers.isEmpty {
                Text("To send files, drop them anywhere on this page.")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).padding(.top, 4).padding(.bottom, 6)
            }
        }
    }
}

private struct ClipRow: View {
    @EnvironmentObject var model: AppModel
    let item: ClipboardInfo
    let divider: Bool
    @State private var hover = false
    @State private var copied = false

    var body: some View {
        Button(action: copy) {
            HStack(spacing: 10) {
                Image(systemName: item.fromPhone != nil ? "iphone.gen3" : "laptopcomputer")
                    .font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 20)
                if item.image != nil { Image(systemName: "photo").font(.system(size: 12)).foregroundStyle(.secondary) }
                Text(item.preview).font(.system(size: 13)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 6)
                if copied {
                    Text("Copied").font(.caption).foregroundStyle(.secondary)
                } else if hover {
                    Image(systemName: "doc.on.doc").font(.system(size: 11)).foregroundStyle(.secondary)
                } else {
                    Text(shortAgo(item.at)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .frame(height: 16)
            .padding(.vertical, 8).padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hover ? Color.primary.opacity(0.06) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusEffectDisabled()
        .onHover { hover = $0 }
        .help(item.fromPhone.map { "From \($0). Click to copy." } ?? "From this Mac. Click to copy.")
        .contextMenu {
            Button("Copy", action: copy)
            Divider()
            Button("Clear History") { model.clipboard.clearHistory() }
        }
        .overlay(alignment: .bottom) {
            if divider { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5).padding(.leading, 36) }
        }
    }

    private func copy() {
        if let image = item.image { SystemPasteboard().write(image) } else { copyToPasteboard(item.text) }
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
    }
}
