import AppKit
import XyncCore
import SwiftUI

/// First run (no phone yet): the Xync icon, name and tagline with Start; then the pairing QR code;
/// then "Connected" for a moment, and the pages.
struct SetupWizard: View {
    @EnvironmentObject var model: AppModel
    @State private var step: Step = .welcome
    @State private var floating = false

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
        .onChange(of: model.state.phones.isEmpty) { _, empty in
            guard !empty else { return }
            step = .connected
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                withAnimation(.easeInOut(duration: 0.35)) {
                    model.section = .home
                    model.showSetup = false
                }
            }
        }
    }

    private var backdrop: some View {
        GalaxyBackdrop().ignoresSafeArea().accessibilityHidden(true)
    }

    // MARK: - Steps

    private var welcome: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().interpolation(.high)
                .frame(width: 160, height: 160)
                .shadow(color: .black.opacity(0.25), radius: 20, y: 10)
                .offset(y: floating ? -4 : 4)
                .animation(.easeInOut(duration: 2.6).repeatForever(autoreverses: true), value: floating)
                .onAppear { floating = true }
                .accessibilityHidden(true)
            Text("Xync").font(.system(size: 44, weight: .bold, design: .rounded)).padding(.top, 22)
            Text("Android and Mac, in sync.")
                .font(.title2.weight(.medium)).multilineTextAlignment(.center).padding(.top, 8)
            Text("Texts, calls, notifications, files, clipboard and screen mirroring.")
                .font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.top, 6).padding(.horizontal, 40)
            Spacer().frame(height: 40)
            Button {
                model.server.startPairingMode()
                step = .scan
            } label: {
                Text(startTitle).font(.title3.weight(.semibold)).frame(minWidth: 170).padding(.horizontal, 10).padding(.vertical, 3)
            }
            .headerButton(prominent: true)
            .controlSize(.extraLarge)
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
                Text("Scan with your phone").font(.largeTitle.bold())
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
                    .font(.callout).foregroundStyle(.tertiary).multilineTextAlignment(.center)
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
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(.white))
        .shadow(color: .black.opacity(0.18), radius: 24, y: 10)
        .animation(.easeInOut(duration: 0.25), value: expired)
        .accessibilityLabel(expired ? "The pairing code expired" : "QR code for pairing your phone")
    }

    private var connected: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            PhoneFrame(wallpaper: model.phoneWallpaper, screen: model.phoneScreen, connected: true, width: 150)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 44)).symbolRenderingMode(.palette).foregroundStyle(.white, .green)
                        .background(Circle().fill(Color(nsColor: .windowBackgroundColor)).padding(3))
                        .offset(x: 16, y: 12)
                }
            Text("Connected").font(.largeTitle.bold()).padding(.top, 32)
            Text(model.connectedPhone?.name ?? model.state.phones.first?.name ?? "Your phone")
                .font(.title3).foregroundStyle(.secondary).padding(.top, 4)
            Spacer(minLength: 24)
        }
    }
}

/// Deep space behind the wizard: nebula clouds, twinkling stars and a slowly turning spiral galaxy
/// with its core behind the icon. Still when Reduce Motion is on.
struct GalaxyBackdrop: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600)
            Canvas { gc, size in galaxy(gc, size, t) }
        }
    }

    /// Fills shapes of about the same opacity together: a few fills a frame, not hundreds.
    private struct Batch {
        static let levels = 12, top: CGFloat = 0.9
        var paths = [Path](repeating: Path(), count: levels)
        mutating func add(_ alpha: CGFloat, _ build: (inout Path) -> Void) {
            build(&paths[max(0, min(Self.levels - 1, Int(alpha / Self.top * CGFloat(Self.levels))))])
        }
        func fill(_ gc: GraphicsContext, _ color: Color) {
            for (i, p) in paths.enumerated() where !p.isEmpty {
                gc.fill(p, with: .color(color.opacity(Self.top * (CGFloat(i) + 0.5) / CGFloat(Self.levels))))
            }
        }
    }

    private struct Star { let x, y, size, speed, phase: CGFloat }
    private struct Particle { let r, angle, size, brightness: CGFloat; let tone: Int }

    private static let stars: [Star] = (0..<260).map { i in
        Star(x: rand(i * 5), y: rand(i * 5 + 1), size: 0.4 + 1.3 * pow(rand(i * 5 + 2), 3),
             speed: 0.4 + 1.6 * rand(i * 5 + 3), phase: rand(i * 5 + 4) * 2 * .pi)
    }
    /// Three spiral arms, thicker and brighter towards the core.
    private static let particles: [Particle] = (0..<1500).map { i in
        let arm = CGFloat(i % 3)
        let r = pow(rand(i * 7 + 100), 1.5)                                   // 0 = core, 1 = rim
        let spread = (rand(i * 7 + 101) - 0.5) * (0.9 * (1 - r) + 0.35) + (rand(i * 7 + 102) - 0.5) * 0.3
        let angle = arm * 2 * .pi / 3 + r * 4.4 + spread
        let tone = r < 0.18 ? 0 : (rand(i * 7 + 103) < 0.35 ? 2 : 1)          // core white, arms violet or pink
        return Particle(r: r, angle: angle, size: 0.5 + 1.6 * pow(rand(i * 7 + 104), 2) * (1.2 - r),
                        brightness: (0.35 + 0.65 * rand(i * 7 + 105)) * (1 - 0.55 * r), tone: tone)
    }
    /// The same "random" number for the same seed, every launch.
    private static func rand(_ seed: Int) -> CGFloat {
        let x = sin(Double(seed) * 12.9898 + 78.233) * 43758.5453
        return CGFloat(x - x.rounded(.down))
    }

    /// Deep space: a dark gradient, nebula clouds and twinkling stars.
    private func space(_ gc: GraphicsContext, _ size: CGSize, _ t: Double) {
        let w = size.width, h = size.height, tt = CGFloat(t)
        gc.fill(Path(CGRect(origin: .zero, size: size)),
                with: .linearGradient(Gradient(colors: [Color(red: 0.02, green: 0.02, blue: 0.07), Color(red: 0.05, green: 0.02, blue: 0.10)]),
                                      startPoint: .zero, endPoint: CGPoint(x: w, y: h)))
        let center = CGPoint(x: w / 2, y: h * 0.37)

        // nebula: soft clouds along the galaxy's band, drifting a little
        let clouds: [(Color, CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (Color(red: 0.45, green: 0.30, blue: 1.00), -0.22, -0.08, 0.42, 0),
            (Color(red: 0.85, green: 0.30, blue: 0.80), 0.24, 0.10, 0.36, 1.9),
            (Color(red: 0.25, green: 0.35, blue: 1.00), 0.05, -0.20, 0.30, 3.3),
            (Color(red: 0.60, green: 0.25, blue: 0.95), -0.05, 0.22, 0.34, 4.6),
            (Color(red: 0.95, green: 0.45, blue: 0.75), 0.36, -0.18, 0.22, 5.8),
        ]
        for (color, dx, dy, rad, ph) in clouds {
            let c = CGPoint(x: center.x + (dx + 0.03 * sin(tt * 0.05 + ph)) * w, y: center.y + (dy + 0.03 * cos(tt * 0.04 + ph)) * h)
            let r = rad * w
            gc.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
                    with: .radialGradient(Gradient(colors: [color.opacity(0.20), color.opacity(0.07), color.opacity(0)]),
                                          center: c, startRadius: 0, endRadius: r))
        }

        // stars, twinkling, drifting very slowly
        var stars = Batch()
        for s in Self.stars {
            let x = (s.x * w + tt * 1.5 * s.size).truncatingRemainder(dividingBy: w)
            let tw = 0.55 + 0.45 * sin(tt * s.speed + s.phase)
            let d = s.size * (0.8 + 0.3 * tw)
            stars.add(0.25 + 0.6 * tw * min(1, s.size)) { $0.addEllipse(in: CGRect(x: x - d, y: s.y * h - d, width: d * 2, height: d * 2)) }
        }
        stars.fill(gc, .white)
    }

    /// Deep space with a slowly turning spiral galaxy behind the icon.
    private func galaxy(_ gc: GraphicsContext, _ size: CGSize, _ t: Double) {
        space(gc, size, t)
        let w = size.width, h = size.height, tt = CGFloat(t)
        let center = CGPoint(x: w / 2, y: h * 0.37)
        // the spiral, tilted away from us and turning slowly
        let rim = w * 0.62, tilt: CGFloat = 0.42, lean: CGFloat = -0.32
        let spin = tt * 0.025

        // the core's glow, squashed with the disc so it has no edge
        var disc = gc
        disc.translateBy(x: center.x, y: center.y)
        disc.rotate(by: .radians(Double(lean)))
        disc.scaleBy(x: 1, y: tilt)
        let core = rim * 0.55
        disc.fill(Path(ellipseIn: CGRect(x: -core, y: -core, width: core * 2, height: core * 2)),
                  with: .radialGradient(Gradient(stops: [
                      .init(color: Color(red: 1, green: 0.88, blue: 1).opacity(0.55), location: 0),
                      .init(color: Color(red: 0.75, green: 0.5, blue: 1).opacity(0.22), location: 0.25),
                      .init(color: Color(red: 0.5, green: 0.35, blue: 1).opacity(0.07), location: 0.6),
                      .init(color: .clear, location: 1)]),
                                        center: .zero, startRadius: 0, endRadius: core))

        var haze = Path()
        var tones = [Batch(), Batch(), Batch()]
        for p in Self.particles {
            let a = p.angle + spin
            let ex = cos(a) * p.r * rim, ey = sin(a) * p.r * rim * tilt
            let x = center.x + ex * cos(lean) - ey * sin(lean)
            let y = center.y + ex * sin(lean) + ey * cos(lean)
            let d = p.size
            tones[p.tone].add(p.brightness) { $0.addEllipse(in: CGRect(x: x - d, y: y - d, width: d * 2, height: d * 2)) }
            let hz = 7 + 12 * (1 - p.r)                                        // dust along the arms
            haze.addEllipse(in: CGRect(x: x - hz, y: y - hz * 0.7, width: hz * 2, height: hz * 1.4))
        }
        gc.drawLayer { layer in                                                // blurred, so the dust is a soft glow
            layer.addFilter(.blur(radius: 18))
            layer.fill(haze, with: .color(Color(red: 0.55, green: 0.40, blue: 1).opacity(0.13)))
        }
        tones[0].fill(gc, Color(red: 1, green: 0.92, blue: 1))
        tones[1].fill(gc, Color(red: 0.62, green: 0.52, blue: 1))
        tones[2].fill(gc, Color(red: 0.95, green: 0.55, blue: 0.95))
    }
}

