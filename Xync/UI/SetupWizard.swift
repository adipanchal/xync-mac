import AppKit
import XyncCore
import SwiftUI

/// First run (no phone yet): the phone alone in the window and Start; then the pairing QR code;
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

    /// The window in the app's violet, brightest behind the phone.
    private var backdrop: some View {
        let violet = Color(red: 0.45, green: 0.33, blue: 1)
        return ZStack {
            Color(nsColor: .windowBackgroundColor)
            RadialGradient(colors: [violet.opacity(0.42), violet.opacity(0.12), violet.opacity(0)],
                           center: UnitPoint(x: 0.5, y: 0.42), startRadius: 0, endRadius: 420)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    // MARK: - Steps

    private var welcome: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            PhoneFrame(wallpaper: nil, screen: nil, connected: true, width: 168)
                .offset(y: floating ? -5 : 5)
                .animation(.easeInOut(duration: 2.6).repeatForever(autoreverses: true), value: floating)
                .onAppear { floating = true }
            Spacer().frame(height: 48)
            Button {
                model.server.startPairingMode()
                step = .scan
            } label: {
                Text("Start").font(.title3.weight(.semibold)).frame(width: 170).padding(.vertical, 3)
            }
            .headerButton(prominent: true)
            .controlSize(.extraLarge)
            .keyboardShortcut(.defaultAction)
            Spacer(minLength: 24)
        }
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
