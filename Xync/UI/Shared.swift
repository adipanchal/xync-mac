import AppKit
import XyncCore
import CoreImage.CIFilterBuiltins
import SwiftUI

/// The phone's state in everyday words (menu popover + main window).
struct PhoneStatus {
    let color: Color
    let title: String
    let detail: String?
}

extension AppModel {
    var phoneStatus: PhoneStatus {
        let s = state
        if license.status.locked {
            return PhoneStatus(color: .red, title: license.status.lockedTitle, detail: license.status.lockedShort)
        }
        if s.versionMismatch != nil {
            return PhoneStatus(color: .red, title: "Update needed",
                               detail: "Xync on your phone and on this Mac are different versions. Update the older one.")
        }
        if let p = connectedPhone {
            return PhoneStatus(color: .green, title: "Connected", detail: p.battery.map { "Battery \($0.level)%\($0.charging ? ", charging" : "")" })
        }
        if s.phones.isEmpty { return PhoneStatus(color: .gray, title: "No phone connected yet", detail: nil) }
        if mainPhone?.paused == true {
            return PhoneStatus(color: .gray, title: "Disconnected", detail: "It stays paired. Connect again whenever you like.")
        }
        if !s.listening { return PhoneStatus(color: .gray, title: "Starting…", detail: nil) }
        return PhoneStatus(color: .orange, title: "Looking for your phone…",
                           detail: "Make sure Xync is open on the phone and it's on the same Wi-Fi as this Mac.")
    }

    /// The connected phone, else the one being waited for, else a disconnected one.
    var mainPhone: XyncState.Phone? { state.selectedPhone }

    var phoneName: String { mainPhone?.name ?? "Your phone" }

    /// "Send files…": a file picker, then off to the phone.
    func chooseFilesToSend() {
        let selection = state.selectionID
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Send"
        panel.message = "Choose files to send to \(phoneName)"
        if panel.runModal() == .OK { files.send(panel.urls, selection: selection) }
    }

    func openReceivedFiles() {
        try? FileManager.default.createDirectory(at: files.directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(files.directory)
    }
}

struct BatteryLabel: View {
    let battery: BatteryView
    var body: some View {
        let symbol = battery.charging ? "battery.100percent.bolt"
            : battery.level > 75 ? "battery.100percent" : battery.level > 50 ? "battery.75percent"
            : battery.level > 25 ? "battery.50percent" : battery.level > 10 ? "battery.25percent" : "battery.0percent"
        Label("\(battery.level)%", systemImage: symbol)
            .font(.caption)
            .foregroundStyle(battery.level <= 15 && !battery.charging ? .red : .primary)
    }
}

/// Round icon used for the phone and the feature rows.
struct Glyph: View {
    let symbol: String
    var size: CGFloat = 36
    var tint: Color = .accentColor
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.45, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(Circle().fill(tint.opacity(0.15)))
    }
}

/// A big square button: icon on top, label below.
struct ActionTile: View {
    let symbol: String
    let title: String
    var badge: Int = 0
    var disabled = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 20)).frame(height: 24)
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(hover && !disabled ? 0.12 : 0.06)))
            .overlay(alignment: .topTrailing) {
                if badge > 0 {
                    Text("\(badge)").font(.caption2.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 1).background(Capsule().fill(.red)).padding(6)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .onHover { hover = $0 }
    }
}

/// "Disconnect" while the phone is connected or being looked for, "Connect" after that.
struct DisconnectButton: View {
    @EnvironmentObject var model: AppModel
    let phone: XyncState.Phone
    var body: some View {
        if phone.paused {
            Button("Connect") { model.server.connect(deviceId: phone.deviceId) }
                .help("Your phone connects within a few seconds, or half a minute after a longer break")
        } else {
            Button("Disconnect") { model.server.disconnect(deviceId: phone.deviceId) }
                .help("Stops the connection but keeps the phone paired")
        }
    }
}

extension View {
    /// Asks before removing (unpairing) the phone in `phone`.
    func removePhoneDialog(_ phone: Binding<XyncState.Phone?>, model: AppModel) -> some View {
        confirmationDialog("Remove \(phone.wrappedValue?.name ?? "")?",
                           isPresented: Binding(get: { phone.wrappedValue != nil }, set: { if !$0 { phone.wrappedValue = nil } })) {
            Button("Remove", role: .destructive) {
                if let p = phone.wrappedValue { model.server.forget(deviceId: p.deviceId) }
                phone.wrappedValue = nil
            }
        } message: {
            Text("You'll need to connect it again to use it with Xync. To stop the connection for now, choose Disconnect instead.")
        }
    }
}

/// "Connect a phone": opens pairing for 5 minutes and explains what to do on the phone.
struct ConnectPhoneButton: View {
    @EnvironmentObject var model: AppModel
    var prominent = true

    var body: some View {
        if let until = model.state.pairingModeUntil, until > Date() {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let left = max(0, Int(until.timeIntervalSince(ctx.date)))
                VStack(spacing: 10) {
                    Group {
                        if let uri = model.state.pairingQR, let img = QRCode.image(uri) {
                            Image(nsImage: img).interpolation(.none).resizable()
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .frame(width: 168, height: 168)
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.black.opacity(0.08)))
                    .accessibilityLabel("QR code for pairing")

                    VStack(spacing: 3) {
                        Text("Scan with your phone").font(.headline)
                        Text("In Xync on your phone, tap Scan QR code. Keep this code private.")
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Text("Expires in \(left / 60):\(String(format: "%02d", left % 60))")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Spacer()
                        Button("Cancel") { model.server.cancelPairingMode() }.controlSize(.small)
                    }
                    Text("No camera? Tap \(Host.current().localizedName ?? "this Mac") in the app on your phone and compare the code.")
                        .font(.caption2).foregroundStyle(.tertiary).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.accentColor.opacity(0.10)))
            }
        } else if prominent {
            Button { model.server.startPairingMode() } label: {
                Label("Connect a phone", systemImage: "plus").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
        } else {
            Button { model.server.startPairingMode() } label: { Label("Connect Another Phone…", systemImage: "plus.circle") }
                .buttonStyle(.borderless)
        }
    }
}

/// Pairing QR codes (§4.12), drawn by Core Image at one pixel per module and scaled up sharp.
enum QRCode {
    private static var cache: (String, NSImage)?

    static func image(_ text: String) -> NSImage? {
        if let c = cache, c.0 == text { return c.1 }
        let f = CIFilter.qrCodeGenerator()
        // Plain text avoids dispatch through a system camera's URL handler.
        let payload = text.replacingOccurrences(of: "xync://pair?", with: "Xync Pair ")
        f.message = Data(payload.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage,
              let cg = CIContext(options: [.useSoftwareRenderer: true]).createCGImage(out, from: out.extent) else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: out.extent.width, height: out.extent.height))
        cache = (text, img)
        return img
    }
}

struct TransferRow: View {
    @EnvironmentObject var model: AppModel
    let t: TransferInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: t.outgoing ? "arrow.up.circle" : "arrow.down.circle").foregroundStyle(.secondary)
                Text(t.name).font(.callout).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(status).font(.caption).foregroundStyle(t.state == .failed ? .red : t.state == .done ? .green : .secondary)
                if !t.finished {
                    Button { model.files.cancel(t.fileId) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).help("Stop")
                } else if t.state == .done, !t.outgoing, let url = t.url {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "magnifyingglass.circle") }
                        .buttonStyle(.borderless).help("Show in Finder")
                }
            }
            if !t.finished { ProgressView(value: t.progress).controlSize(.small) }
            if t.state == .failed, let e = t.error { Text(e).font(.caption2).foregroundStyle(.red) }
        }
    }

    private var status: String {
        switch t.state {
        case .waiting: return "waiting for phone"
        case .active: return "\(Int(t.progress * 100))% of \(ByteCountFormatter.string(fromByteCount: t.size, countStyle: .file))"
        case .verifying: return "checking…"
        case .done: return t.outgoing ? "sent" : "received"
        case .failed: return "didn't finish"
        case .cancelled: return "stopped"
        }
    }
}

/// Opens the main window on a given page.
@MainActor
struct OpenMainAction {
    let openWindow: OpenWindowAction
    let model: AppModel
    func callAsFunction(_ section: AppModel.Section) {
        model.section = section
        openWindow(id: "main")
        NSApp.activate()
    }
}

/// Blurred, vibrant material: what stands in for Liquid Glass before macOS 26.
struct VibrantMaterial: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    var blending: NSVisualEffectView.BlendingMode = .withinWindow
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blending
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) { nsView.material = material }
}

extension View {
    /// Liquid Glass in `shape` where macOS has it (26+), the classic vibrant material with a hairline before that.
    /// `interactive` = the glass reacts to the pointer, for buttons. `behindWindow`: the fallback blurs the desktop
    /// (for borderless, transparent panels like the call card).
    /// `tint` colours the glass (e.g. a pale white for light buttons).
    @ViewBuilder func liquidGlass<S: InsettableShape>(in shape: S, interactive: Bool = false, behindWindow: Bool = false,
                                                      tint: Color? = nil) -> some View {
        if #available(macOS 26.0, *) {
            let glass = tint.map { Glass.regular.tint($0) } ?? .regular
            self.glassEffect(interactive ? glass.interactive() : glass, in: shape)
        } else {
            self.background(shape.fill(tint ?? .clear))
                .background(VibrantMaterial(blending: behindWindow ? .behindWindow : .withinWindow)).clipShape(shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
        }
    }
}

// MARK: - Page building blocks (Home, Notifications, Settings)

/// A small icon like the ones in System Settings: a rounded square with a lit rim and a softly shaded glyph.
/// Follows System Settings → Appearance → Icon & widget style: Default is a white glyph on colour, Dark a coloured
/// glyph on near-black, Clear is grey, Tinted uses the accent colour.
struct IconTile: View {
    let symbol: String
    var color: Color = .accentColor
    var size: CGFloat = 28
    @Environment(\.colorScheme) private var scheme
    /// macOS's own setting (global domain, only read here): "RegularDark", "ClearAutomatic", "TintedLight"…; unset = Default.
    @AppStorage("AppleIconAppearanceTheme") private var theme = ""

    var body: some View {
        let dark = theme.hasSuffix("Dark") || (theme.hasSuffix("Automatic") && scheme == .dark)
        let clear = theme.hasPrefix("Clear")
        let tint = clear ? Color(white: dark ? 0.17 : 0.49) : theme.hasPrefix("Tinted") ? .accentColor : color
        let darkTile = dark && !clear
        let shape = RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
        Image(systemName: symbol)
            .resizable().scaledToFit().fontWeight(.medium) // every glyph fills the same box
            .symbolRenderingMode(.monochrome)
            .frame(width: size * 0.63, height: size * 0.63)
            .foregroundStyle(LinearGradient(colors: darkTile ? [tint, tint.opacity(0.85)] : [.white, .white.opacity(0.85)],
                                            startPoint: .top, endPoint: .bottom))
            .shadow(color: .black.opacity(darkTile ? 0 : 0.15), radius: size * 0.02, y: size * 0.015)
            .frame(width: size, height: size)
            .background {
                if darkTile {
                    shape.fill(LinearGradient(colors: [Color(white: 0.125), Color(white: 0.055)], startPoint: .top, endPoint: .bottom))
                } else {
                    shape.fill(tint)
                        .overlay(shape.fill(LinearGradient(colors: [.white.opacity(0.04), .black.opacity(0.03)], startPoint: .top, endPoint: .bottom)))
                }
            }
            .overlay { // light catches the top and bottom edges
                shape.strokeBorder(LinearGradient(stops: [.init(color: .white.opacity(darkTile || clear ? 0.28 : 0.4), location: 0),
                                                          .init(color: .white.opacity(0.04), location: 0.35),
                                                          .init(color: .white.opacity(0.04), location: 0.7),
                                                          .init(color: .white.opacity(darkTile || clear ? 0.18 : 0.25), location: 1)],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.15), radius: 0.75, y: 0.5)
    }
}

/// A grouped surface with an optional header row (title + trailing controls), used for every block on a page.
struct SectionCard<Accessory: View, Content: View>: View {
    var title: String? = nil
    var subtitle: String? = nil
    var padding: CGFloat = 16
    /// Stretch to the height offered, so cards in a row match.
    var fillHeight = false
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if title != nil || subtitle != nil {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        if let title { Text(title).font(.headline) }
                        if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 8)
                    accessory
                }
            }
            content
        }
        .padding(padding)
        .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
        .cardSurface()
    }
}

extension View {
    /// The one surface used across Home: a soft fill without a border.
    func cardSurface(hover: Bool = false) -> some View {
        background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.primary.opacity(hover ? 0.09 : 0.055)))
    }
}

extension SectionCard where Accessory == EmptyView {
    init(title: String? = nil, subtitle: String? = nil, padding: CGFloat = 16, fillHeight: Bool = false,
         @ViewBuilder content: () -> Content) {
        self.title = title; self.subtitle = subtitle; self.padding = padding; self.fillHeight = fillHeight
        self.accessory = EmptyView(); self.content = content()
    }
}

/// Small capsule: a coloured dot and a word ("Connected", "Off").
struct StatusPill: View {
    let text: String
    let color: Color
    var onDark = false
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.caption.weight(.medium))
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
        .foregroundStyle(onDark ? Color.white.opacity(0.92) : Color.primary)
        .background(Capsule().fill(onDark ? Color.white.opacity(0.14) : color.opacity(0.14)))
    }
}

/// Centered placeholder for empty lists.
struct EmptyNote: View {
    let symbol: String
    let title: String
    var detail: String? = nil
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 26, weight: .light)).foregroundStyle(.tertiary)
            Text(title).font(.callout.weight(.medium)).foregroundStyle(.secondary)
            if let detail {
                Text(detail).font(.caption).foregroundStyle(.tertiary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 18)
    }
}

/// Short relative time for lists: "now", "5m", "3h", "Yesterday", "12 Nov".
func shortAgo(_ date: Date, now: Date = Date()) -> String {
    let s = now.timeIntervalSince(date)
    if s < 60 { return "now" }
    if s < 3600 { return "\(Int(s / 60))m" }
    let cal = Calendar.current
    if cal.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
    if cal.isDateInYesterday(date) { return "Yesterday" }
    if s < 6 * 86400 { return date.formatted(.dateTime.weekday(.abbreviated)) }
    return date.formatted(.dateTime.day().month(.abbreviated))
}
