import AppKit
import XyncCore
import SwiftUI

/// First run (no phone yet): the Xync icon, name and tagline with Start; then the pairing QR code;
/// then "Connected" for a moment, and the pages.
struct SetupWizard: View {
    @EnvironmentObject var model: AppModel
    @State private var step: Step = .welcome

    enum Step { case welcome, scan, connected }

    var body: some View {
        ZStack {
            backdrop
            switch step {
            case .welcome: welcome.transition(.opacity.combined(with: .scale(scale: 0.97)))
            case .scan: scan.transition(.opacity.combined(with: .scale(scale: 0.97)))
            case .connected: connected.transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
        }
        .animation(.spring(duration: 0.45), value: step)
        .environment(\.colorScheme, .dark)
        .hiddenWindowTitle("Xync")
        .onAppear {
            // pairing mode already on (started from the menu bar): straight to the code
            if let until = model.state.pairingModeUntil, until > Date() { step = .scan }
        }
        .onChange(of: model.state.phones.isEmpty, initial: true) { _, empty in
            if !empty { step = .connected }
            else if step == .connected { step = .welcome }
        }
    }

    private var backdrop: some View {
        GalaxyBackdrop(dimmed: step != .welcome).ignoresSafeArea().accessibilityHidden(true)
    }

    // MARK: - Steps

    private var welcome: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().interpolation(.high)
                .frame(width: 112, height: 112)
                .accessibilityHidden(true)
            Text("Xync").font(.system(size: 34, weight: .semibold)).tracking(-0.2).foregroundStyle(.white)
                .padding(.top, 16)
            Text("Android and Mac, in sync.")
                .font(.system(size: 17)).foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center).padding(.top, 6)
            Spacer().frame(height: 38)
            Button {
                model.server.startPairingMode()
                step = .scan
            } label: {
                Text(startTitle)
            }
            .buttonStyle(WhitePillStyle())
            .keyboardShortcut(.defaultAction)
            if let note = trialNote {
                Text(note).font(.callout).foregroundStyle(.secondary).padding(.top, 12)
            }
            Spacer(minLength: 24)
        }
    }

    /// "Start 14-Day Free Trial" on a fresh trial; just "Start" later in the trial or with a license.
    private var startTitle: String {
        if case .trial(_, let days) = model.license.status, days >= LicenseConfig.trialDays {
            return "Start \(LicenseConfig.trialDays)-Day Free Trial"
        }
        return "Start"
    }

    /// Setting up again partway through the trial (e.g. after removing the phone): how much is left.
    private var trialNote: String? {
        guard case .trial(_, let days) = model.license.status, days < LicenseConfig.trialDays else { return nil }
        return days == 1 ? "Last day of your free trial" : "\(days) days left in your free trial"
    }

    private var scan: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let until = model.state.pairingModeUntil
            let left = until.map { max(0, Int($0.timeIntervalSince(ctx.date))) } ?? 0
            let expired = left == 0
            VStack(spacing: 0) {
                Spacer(minLength: 20)
                qrCard(expired: expired)
                Spacer().frame(height: 28)
                Text("Scan with your phone").font(.system(size: 28, weight: .semibold)).tracking(-0.2).foregroundStyle(.white)
                Text("Open Xync on your Android phone and tap Scan QR code.")
                    .font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.top, 6)
                HStack(spacing: 14) {
                    Button {
                        model.server.cancelPairingMode()
                        step = .welcome
                    } label: { Text("Back").padding(.horizontal, 10) }
                    .headerButton(prominent: false).controlSize(.large)
                    if !expired {
                        Text("Expires in \(left / 60):\(String(format: "%02d", left % 60))")
                            .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 22)
                Spacer(minLength: 20)
                Text("No camera? In Xync on your phone, choose \(Host.current().localizedName ?? "this Mac") from the list and compare the code.")
                    .font(.callout).foregroundStyle(.white.opacity(0.6)).multilineTextAlignment(.center)
                    .padding(.horizontal, 40).padding(.bottom, 22)
            }
        }
    }

    private func qrCard(expired: Bool) -> some View {
        ZStack {
            Group {
                if let uri = model.state.pairingQR, let img = QRCode.image(uri) {
                    Image(nsImage: img).interpolation(.none).resizable()
                } else {
                    Color.clear
                }
            }
            .frame(width: 230, height: 230)
            .blur(radius: expired ? 8 : 0)
            .opacity(expired ? 0.25 : 1)
            if expired {
                VStack(spacing: 10) {
                    Text("Code expired").font(.headline).foregroundStyle(.black)
                    Button("New Code") { model.server.startPairingMode() }
                        .headerButton(prominent: true)
                }
            } else if model.state.pairingQR == nil {
                ProgressView()
            }
        }
        // the code stays black on white, with a white margin, so cameras read it; the glass around it blurs the galaxy
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white))
        .padding(16)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 32, style: .continuous))
        .animation(.easeInOut(duration: 0.25), value: expired)
        .accessibilityLabel(expired ? "The pairing code expired" : "QR code for pairing your phone")
    }

    private var connected: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            PhoneFrame(wallpaper: model.phoneWallpaper, screen: model.phoneScreen, connected: true, width: 156)
            HStack(spacing: 9) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 22, weight: .medium)).symbolRenderingMode(.palette).foregroundStyle(.white, .green)
                    .accessibilityHidden(true)
                Text("Connected").font(.system(size: 28, weight: .semibold)).tracking(-0.2).foregroundStyle(.white)
            }
            .padding(.top, 34)
            Text(model.connectedPhone?.name ?? model.state.phones.first?.name ?? "Your phone")
                .font(.system(size: 17)).foregroundStyle(.white.opacity(0.7)).padding(.top, 6)
            Spacer(minLength: 24)
        }
    }
}

/// The welcome step's button: a solid white capsule, the brightest thing in the window.
private struct WhitePillStyle: ButtonStyle {
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold)).foregroundStyle(.black)
            .padding(.horizontal, 28).frame(minWidth: 168, minHeight: 40)
            .background(Capsule().fill(.white.opacity(configuration.isPressed ? 0.7 : hover ? 1 : 0.92)))
            .contentShape(Capsule())
            .onHover { hover = $0 }
    }
}

/// The spiral galaxy M81 in the middle of the window, its core dimmed behind the content. It never moves.
/// `dimmed` darkens it a little more, behind the QR step's text.
/// A real photograph, in the public domain: NASA, ESA and the Hubble Heritage Team (STScI/AURA).
/// Its colours are the photo's own; the asset only has slightly deeper blacks.
struct GalaxyBackdrop: View {
    let dimmed: Bool

    /// Where the galaxy's core is in the photo, and the photo's width / height.
    private static let core = UnitPoint(x: 0.516, y: 0.483), aspect: CGFloat = 3000.0 / 2015

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let width = w * 1.35, height = width / Self.aspect
            Image("Galaxy")
                .resizable().interpolation(.high)
                .frame(width: width, height: height)
                .position(x: w / 2 + (0.5 - Self.core.x) * width, y: h / 2 + (0.5 - Self.core.y) * height)
        }
        .clipped()
        .overlay {
            EllipticalGradient(stops: [.init(color: .black.opacity(0.66), location: 0), .init(color: .black.opacity(0.58), location: 0.35),
                                       .init(color: .black.opacity(0.1), location: 0.8), .init(color: .clear, location: 1)])
        }
        .overlay { Color.black.opacity(dimmed ? 0.35 : 0) }
        .background(.black)
    }
}
