import XyncCore
import SwiftUI

// The phone's Now Playing (PROTOCOL.md §6.14): a player on Home and a compact one in the menu bar.

/// Home's "Now Playing" section.
struct NowPlayingSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HomeSection(title: "Now Playing") {
            if model.connectedPhone == nil {
                EmptyNote(symbol: "music.note", title: "Connect your phone to control what it plays")
            } else if let p = model.nowPlaying {
                NowPlayingCard(p: p, art: model.nowPlayingArt).padding(10)
            } else {
                EmptyNote(symbol: "music.note", title: "Nothing Playing", detail: "Play music, a podcast or a video on your phone.")
            }
        }
    }
}

/// Artwork, title, progress, transport buttons and volume.
private struct NowPlayingCard: View {
    @EnvironmentObject var model: AppModel
    let p: NowPlaying
    let art: NSImage?

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Artwork(image: art, size: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.title ?? "Unknown").font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    if let sub = subtitle { Text(sub).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1) }
                    if let app = p.appName ?? p.app {
                        HStack(spacing: 4) {
                            AppIcon(name: app, png: appIcon, size: 13)
                            Text(app).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
                        }
                        .padding(.top, 2)
                    }
                }
                Spacer(minLength: 0)
            }
            Scrubber(p: p)
            TransportButtons(p: p, size: .large)
            if let v = p.volume { VolumeSlider(volume: v) }
        }
    }

    private var subtitle: String? {
        let parts = [p.artist, p.album].compactMap { $0?.isEmpty == false ? $0 : nil }
        return parts.isEmpty ? nil : parts.joined(separator: " — ")
    }

    private var appIcon: Data? {
        guard let pkg = p.app else { return nil }
        return model.state.notifications.apps.first { $0.packageName == pkg }?.iconPng
    }
}

/// The album art, or a quiet note when the app shows none.
struct Artwork: View {
    let image: NSImage?
    var size: CGFloat
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.16, style: .continuous)
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
            } else {
                shape.fill(Color.primary.opacity(0.08))
                    .overlay { Image(systemName: "music.note").font(.system(size: size * 0.38, weight: .medium)).foregroundStyle(.tertiary) }
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        .shadow(color: .black.opacity(image == nil ? 0 : 0.18), radius: size * 0.08, y: size * 0.03)
        .accessibilityHidden(true)
    }
}

/// Previous · Play/Pause · Next, greyed out where the app doesn't allow it.
struct TransportButtons: View {
    @EnvironmentObject var model: AppModel
    enum Size { case large, small }
    let p: NowPlaying
    var size: Size = .large

    var body: some View {
        let big = size == .large
        HStack(spacing: big ? 30 : 14) {
            button("backward.fill", "Previous", enabled: p.can("previous"), font: big ? 17 : 13) { model.player.previous() }
            button(p.playing ? "pause.fill" : "play.fill", p.playing ? "Pause" : "Play",
                   enabled: p.playing ? p.can("pause") || p.can("play") : p.can("play") || p.can("pause"), font: big ? 26 : 17) { model.player.togglePlay() }
                .frame(width: big ? 30 : 20)
            button("forward.fill", "Next", enabled: p.can("next"), font: big ? 17 : 13) { model.player.next() }
        }
    }

    private func button(_ symbol: String, _ label: String, enabled: Bool, font: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: font)).contentTransition(.symbolEffect(.replace))
                .frame(minWidth: font + 8, minHeight: font + 8).contentShape(Rectangle())
        }
        .buttonStyle(PressedStyle())
        .focusEffectDisabled()
        .disabled(!enabled)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Dims while pressed, like the system's media controls.
private struct PressedStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(enabled ? Color.primary.opacity(configuration.isPressed ? 0.45 : 0.9) : Color.primary.opacity(0.25))
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// A thin progress bar with elapsed and remaining time; drag (or click) to seek where the app allows it.
struct Scrubber: View {
    @EnvironmentObject var model: AppModel
    let p: NowPlaying
    var showTimes = true
    @State private var dragging: Double? // 0–1 while the user drags
    @State private var hover = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: p.playing ? 0.5 : 60)) { ctx in
            let duration = p.durationMs ?? 0
            let pos = p.position(at: ctx.date)
            let fraction = dragging ?? (duration > 0 ? Double(pos) / Double(duration) : 0)
            let canSeek = p.can("seek") && duration > 0
            VStack(spacing: 4) {
                GeometryReader { geo in
                    let h: CGFloat = hover || dragging != nil ? 6 : 4
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.12))
                        Capsule().fill(Color.primary.opacity(dragging != nil ? 0.75 : 0.55))
                            .frame(width: max(h, geo.size.width * min(1, max(0, fraction))))
                    }
                    .frame(height: h)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in if canSeek { dragging = min(1, max(0, v.location.x / max(1, geo.size.width))) } }
                        .onEnded { _ in
                            if let f = dragging, canSeek { model.player.seek(toMs: p.position(atFraction: f)) }
                            dragging = nil
                        })
                    .animation(.easeOut(duration: 0.15), value: h)
                }
                .frame(height: 10)
                .onHover { hover = canSeek && $0 }
                .opacity(duration > 0 ? 1 : 0.4)
                if showTimes {
                    HStack {
                        Text(duration > 0 ? clock(p.position(atFraction: fraction)) : (p.playing ? "Live" : clock(pos)))
                        Spacer()
                        if duration > 0 { Text("-" + clock(duration - p.position(atFraction: fraction))) }
                    }
                    .font(.system(size: 10, weight: .medium)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Position")
            .accessibilityValue(duration > 0 ? "\(clock(pos)) of \(clock(duration))" : clock(pos))
        }
    }
}

/// 1:05, 12:40, 1:02:03.
func clock(_ ms: Int64) -> String {
    let s = max(0, ms) / 1000
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

/// The phone's volume for what's playing.
struct VolumeSlider: View {
    @EnvironmentObject var model: AppModel
    let volume: Int
    @State private var value: Double = 0
    @State private var editing = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "speaker.fill").font(.system(size: 10)).foregroundStyle(.secondary)
            Slider(value: $value, in: 0...100) { editing = $0 }
                .controlSize(.mini)
                .tint(Color.primary.opacity(0.55))
                .onChange(of: value) { _, v in if editing { model.player.setVolume(Int(v.rounded())) } }
            Image(systemName: "speaker.wave.3.fill").font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .onAppear { value = Double(volume) }
        .onChange(of: volume) { _, v in if !editing { value = Double(v) } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Phone volume")
    }
}

/// The menu bar's compact player: artwork, title and the three buttons.
struct MenuNowPlaying: View {
    @EnvironmentObject var model: AppModel
    let p: NowPlaying

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Artwork(image: model.nowPlayingArt, size: 38)
                VStack(alignment: .leading, spacing: 1) {
                    Text(p.title ?? "Unknown").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(p.artist?.isEmpty == false ? p.artist! : (p.appName ?? "")).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                TransportButtons(p: p, size: .small)
            }
            if (p.durationMs ?? 0) > 0 { Scrubber(p: p, showTimes: false) }
        }
    }
}
