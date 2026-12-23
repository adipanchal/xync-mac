import AppKit
import XyncCore
import SwiftUI

/// What the call card can open besides answer/decline/end.
struct CallExtras {
    let message: (String) -> Void       // text the caller
    let phoneScreen: () -> Void         // mirror the phone: its own mute / keypad / speaker buttons
    let openApp: () -> Void
}

/// Call card in the style of macOS's own call controls: a glass card at the top right that slides
/// in. Ringing: compact, Silence / Decline / Accept, the Mac rings, and the card takes keyboard
/// focus without activating Xync (Return accepts, Esc declines). On a call: caller + timer on top,
/// a row of round buttons below.
@MainActor
final class CallPanelController {
    private var panel: CallPanel?
    private let ringer = Ringer()
    private var silencedCall: Date?

    func show(call: CallInfo?, error: String?, calls: CallsFeature, extras: CallExtras, photos: ContactPhotos, contactId: String?) {
        guard let call else {
            ringer.stop(); silencedCall = nil
            dismiss()
            return
        }
        if call.state == .ringing && silencedCall != call.since { ringer.start() } else { ringer.stop() }

        let view = CallCard(call: call, error: error, calls: calls, extras: extras, ringerOn: ringer.ringing,
                            photos: photos, contactId: contactId) { [weak self] in
            self?.silencedCall = call.since
            self?.ringer.stop()
            self?.show(call: call, error: error, calls: calls, extras: extras, photos: photos, contactId: contactId)
        }
        let size = CallCard.size(for: call.state)
        guard let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        if let panel, let host = panel.contentView as? FirstClickHostingView<CallCard> {
            host.rootView = view
            if panel.frame.size != size {   // ringing → on a call: grow downwards, keep the top edge
                let f = NSRect(x: panel.frame.maxX - size.width, y: panel.frame.maxY - size.height, width: size.width, height: size.height)
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.25
                    panel.animator().setFrame(f, display: true)
                }
            }
            return
        }
        let p = CallPanel(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.isReleasedWhenClosed = false
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.hidesOnDeactivate = false
        p.contentView = FirstClickHostingView(rootView: view)

        // Slide in from the right edge, where macOS shows its notifications.
        let final = NSRect(x: screen.maxX - size.width - 12, y: screen.maxY - size.height - 10, width: size.width, height: size.height)
        p.setFrame(final.offsetBy(dx: size.width + 24, dy: 0), display: false)
        p.alphaValue = 0
        p.makeKeyAndOrderFront(nil)
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.35
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            p.animator().setFrame(final, display: true)
            p.animator().alphaValue = 1
        }
        panel = p
    }

    private func dismiss() {
        guard let p = panel else { return }
        panel = nil
        // A second phone can already have its own active call during the slide-out.
        p.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.25
            p.animator().setFrame(p.frame.offsetBy(dx: p.frame.width + 24, dy: 0), display: true)
            p.animator().alphaValue = 0
        }, completionHandler: { p.close() })
    }
}

final class CallPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Matches macOS's own call HUD (Tahoe): a rounded glass card, caller + "From Your Phone - 0:27" and a
/// live waveform on top, a row of round glass buttons below, the red End button last.
struct CallCard: View {
    let call: CallInfo
    let error: String?
    let calls: CallsFeature
    let extras: CallExtras
    let ringerOn: Bool
    @ObservedObject var photos: ContactPhotos
    let contactId: String?
    let silence: () -> Void

    static func size(for state: CallInfo.State) -> NSSize {
        state == .ringing ? NSSize(width: 400, height: 76) : NSSize(width: 367, height: 117)
    }

    private var photo: NSImage? { contactId.flatMap { photos.small[$0] } }

    var body: some View {
        Group {
            if call.state == .ringing { ringing } else { onCall }
        }
        .frame(width: Self.size(for: call.state).width, height: Self.size(for: call.state).height)
        .liquidGlass(in: RoundedRectangle(cornerRadius: call.state == .ringing ? 22 : 28, style: .continuous), behindWindow: true)
        .environment(\.colorScheme, .dark) // the system HUD is always light-on-glass
        .contextMenu {
            if call.state == .ringing && ringerOn { Button("Silence Ringing", action: silence) }
            if let n = call.number { Button("Copy Number") { copy(n) } }
        }
    }

    // MARK: ringing

    private var ringing: some View {
        HStack(spacing: 11) {
            Avatar(name: call.contactName, photo: photo, size: 44)
            VStack(alignment: .leading, spacing: 1) {
                Text(call.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text(error ?? (call.contactName != nil ? (call.number.map(prettyNumber) ?? "Incoming call") : "Incoming call"))
                    .font(.system(size: 13)).foregroundStyle(error == nil ? Color.white.opacity(0.7) : Color.red).lineLimit(2)
            }
            Spacer(minLength: 4)
            RoundButton(symbol: "bell.slash.fill", help: ringerOn ? "Silence ringing" : "Silenced", action: silence)
                .disabled(!ringerOn).opacity(ringerOn ? 1 : 0.4)
            RoundButton(symbol: "phone.down.fill", tint: .callRed, help: "Decline (Esc)") { calls.decline(since: call.since) }
                .keyboardShortcut(.cancelAction)
            RoundButton(symbol: "phone.fill", tint: .callGreen, help: "Accept (Return)") { calls.answer(since: call.since) }
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 15)
    }

    // MARK: on a call

    private var onCall: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 11) {
                Avatar(name: call.contactName, photo: photo, size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(call.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    if let error {
                        Text(error).font(.system(size: 13)).foregroundStyle(.red).lineLimit(1)
                    } else {
                        TimelineView(.periodic(from: call.since, by: 1)) { ctx in
                            let s = max(0, Int(ctx.date.timeIntervalSince(call.since)))
                            Text("From Your Phone - \(s / 60):\(String(format: "%02d", s % 60))")
                                .font(.system(size: 13).monospacedDigit()).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                        }
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: 8)
                Waveform().frame(width: 96, height: 26)
            }
            .padding(.leading, 15).padding(.trailing, 22)
            // five round buttons on the system HUD's grid: centred 33 pt from the edges, 75 pt apart
            HStack(spacing: 0) {
                RoundButton(symbol: "message.fill", help: "Send a text") { if let n = call.number { extras.message(n) } }
                    .disabled(call.number == nil)
                Spacer()
                RoundButton(symbol: "mic.slash.fill", selected: call.muted, help: call.muted ? "Unmute" : "Mute") {
                    calls.setMuted(!call.muted, since: call.since)
                }
                Spacer()
                RoundButton(symbol: "iphone.gen3", help: "Show the phone's screen: keypad and speaker are there", action: extras.phoneScreen)
                Spacer()
                Menu {
                    if let n = call.number { Button("Copy Number") { copy(n) } }
                    Button("Open Xync", action: extras.openApp)
                } label: {
                    RoundButtonFace(symbol: "ellipsis", tint: nil)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .focusEffectDisabled()
                .help("More")
                Spacer()
                RoundButton(symbol: "phone.down.fill", tint: .callRed, help: "End call") { calls.end(since: call.since) }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 14)
        }
        .padding(.top, 16).padding(.bottom, 13)
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

/// The orange-to-yellow bars at the HUD's top right: tall in the middle, dots at the ends. Xync can't hear
/// the call (the audio stays on the phone), so it just shows the call is live.
private struct Waveform: View {
    private let bars = 34
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            Canvas { g, size in
                let step = size.width / CGFloat(bars)
                let w: CGFloat = 2
                for i in 0..<bars {
                    let x = CGFloat(i) / CGFloat(bars - 1)
                    let envelope = pow(sin(Double.pi * Double(x)), 1.6)
                    let wobble = abs(0.6 * sin(t * 6.1 + Double(i) * 0.9) + 0.4 * sin(t * 3.7 + Double(i) * 1.7))
                    let h = max(w, CGFloat(envelope * wobble) * size.height)
                    let rect = CGRect(x: CGFloat(i) * step + (step - w) / 2, y: (size.height - h) / 2, width: w, height: h)
                    let color = Color(red: 1, green: 0.55 + 0.35 * x, blue: 0.12 + 0.1 * x)
                    g.fill(Path(roundedRect: rect, cornerRadius: w / 2), with: .color(color))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Contact photo, or a circle with initials (or a person glyph).
private struct Avatar: View {
    let name: String?
    let photo: NSImage?
    let size: CGFloat
    var body: some View {
        if let photo {
            Image(nsImage: photo).resizable().scaledToFill().frame(width: size, height: size).clipShape(Circle())
        } else {
            Circle()
                .fill(LinearGradient(colors: [Color(white: 0.62), Color(white: 0.42)], startPoint: .top, endPoint: .bottom))
                .frame(width: size, height: size)
                .overlay {
                    if let initials { Text(initials).font(.system(size: size * 0.4, weight: .medium, design: .rounded)).foregroundStyle(.white) }
                    else { Image(systemName: "person.fill").font(.system(size: size * 0.48)).foregroundStyle(.white) }
                }
        }
    }

    private var initials: String? {
        guard let name, name.first?.isLetter == true else { return nil }
        return name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    }
}

/// The round 38 pt face shared by buttons and the "…" menu: frosted glass, red/green when tinted,
/// white with a dark glyph when switched on (Mute), like the system HUD.
private struct RoundButtonFace: View {
    let symbol: String
    let tint: Color?
    var selected = false
    var hover = false

    var body: some View {
        let icon = Image(systemName: symbol)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(selected ? Color.black.opacity(0.85) : .white)
            .frame(width: 38, height: 38)
        if selected {
            icon.background(Circle().fill(Color.white.opacity(hover ? 0.85 : 0.95)))
        } else if let tint {
            icon.background(Circle().fill(tint.opacity(hover ? 0.85 : 1)))
        } else if #available(macOS 26.0, *) {
            icon.glassEffect(.regular.tint(.white.opacity(hover ? 0.3 : 0.2)).interactive(), in: Circle())
        } else {
            icon.background(Circle().fill(Color.white.opacity(hover ? 0.3 : 0.2)))
        }
    }
}

private struct RoundButton: View {
    let symbol: String
    var tint: Color? = nil
    var selected = false
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) { RoundButtonFace(symbol: symbol, tint: tint, selected: selected, hover: hover) }
            .buttonStyle(.plain)
            .focusEffectDisabled() // no focus ring, like the system HUD (Return / Esc still work)
            .help(help)
            .onHover { hover = $0 }
    }
}

private extension Color {
    /// The system call HUD's end/decline red and accept green (deeper than the dark-mode .red / .green).
    static let callRed = Color(red: 0.92, green: 0.10, blue: 0.11)
    static let callGreen = Color(red: 0.16, green: 0.78, blue: 0.30)
}
