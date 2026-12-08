import AppKit
import AVFoundation
import XyncCore

/// The ringtones and message tones that macOS itself ships, read from disk so the lists always match this Mac.
struct Tone: Identifiable, Hashable {
    /// The file's path, or "" for Xync's own ringtone / the standard notification sound.
    let id: String
    let name: String

    struct Group: Identifiable {
        let title: String
        let tones: [Tone]
        var id: String { title }
    }

    static let ringtoneKey = "ringtone"
    static let messageToneKey = "messageTone"
    static let notificationToneKey = "notificationTone"
    static let silent = "none"
    /// Other notifications: play whatever the message tone is.
    static let sameAsMessage = "same"

    private static let library = "/System/Library/PrivateFrameworks/ToneLibrary.framework/Versions/A/Resources"
    /// Newer tones carry this in the file name; macOS lists them first and the others under "Classic".
    private static let newSuffix = "-EncoreInfinitum"
    private static let userSounds = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Sounds").path
    private static let messagePrefix = "Xync Message Tone - "
    private static let notificationPrefix = "Xync Notification Tone - "

    static func ringtones() -> [Group] {
        let all = files("\(library)/Ringtones")
        return groups([("Ringtones", all.filter { $0.id.contains(newSuffix) }), ("Classic", all.filter { !$0.id.contains(newSuffix) })])
    }

    static func messageTones() -> [Group] {
        groups([("Text Tones", files("\(library)/AlertTones/EncoreInfinitum") + files("\(library)/AlertTones/Modern")),
                ("Classic", files("\(library)/AlertTones/Classic")),
                ("Alert Sounds", files("/System/Library/Sounds")),
                ("Your Sounds", files(userSounds).filter { !$0.name.hasPrefix(messagePrefix) && !$0.name.hasPrefix(notificationPrefix) })])
    }

    private static func groups(_ g: [(String, [Tone])]) -> [Group] {
        g.filter { !$0.1.isEmpty }.map { Group(title: $0.0, tones: $0.1.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) }
    }

    private static func files(_ dir: String) -> [Tone] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
            .filter { ["m4r", "caf", "aiff", "aif", "wav", "m4a"].contains(($0 as NSString).pathExtension.lowercased()) }
            .map { Tone(id: "\(dir)/\($0)", name: ($0 as NSString).deletingPathExtension.replacingOccurrences(of: newSuffix, with: "")) }
    }

    /// Makes `path` the sound of message banners. Notification Center plays the sound (so Focus and the
    /// notification settings still apply), but only finds PCM files in ~/Library/Sounds: put a copy there.
    static func installMessageTone(_ path: String) throws {
        try install(path, prefix: messagePrefix, key: SystemNotificationPresenter.messageSoundKey, standard: nil)
    }

    /// The same for every other notification; `sameAsMessage` leaves them on the message tone.
    static func installNotificationTone(_ path: String) throws {
        if path == sameAsMessage {
            try install("", prefix: notificationPrefix, key: SystemNotificationPresenter.otherSoundKey, standard: nil)
        } else {
            try install(path, prefix: notificationPrefix, key: SystemNotificationPresenter.otherSoundKey,
                        standard: SystemNotificationPresenter.standardSound)
        }
    }

    /// `standard` is what "" (the standard sound) is saved as; nil removes the key.
    private static func install(_ path: String, prefix: String, key: String, standard: String?) throws {
        let fm = FileManager.default
        var installed = standard
        if path == silent {
            installed = ""
        } else if !path.isEmpty {
            let source = URL(fileURLWithPath: path)
            let name = prefix + source.deletingPathExtension().lastPathComponent + ".caf"
            try fm.createDirectory(atPath: userSounds, withIntermediateDirectories: true)
            try convert(source, to: URL(fileURLWithPath: userSounds).appendingPathComponent(name))
            installed = name
        }
        UserDefaults.standard.set(installed, forKey: key)
        for old in (try? fm.contentsOfDirectory(atPath: userSounds)) ?? [] where old.hasPrefix(prefix) && old != installed {
            try? fm.removeItem(atPath: "\(userSounds)/\(old)")
        }
    }

    private static func convert(_ source: URL, to target: URL) throws {
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        let output = try AVAudioFile(forWriting: target, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ])
        let limit = AVAudioFramePosition(format.sampleRate * 29) // longer sounds are replaced by the standard one
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32_768)!
        while input.framePosition < min(input.length, limit) {
            try input.read(into: buffer)
            if buffer.frameLength == 0 { break }
            try output.write(from: buffer)
        }
    }
}

/// Plays a tone in Settings when it is picked, or with the play button.
@MainActor
final class TonePreview: ObservableObject {
    /// The settings key of the tone that is playing.
    @Published private(set) var playing: String?
    private let ringer = Ringer()
    private var timer: Timer?

    func play(_ path: String, for key: String) {
        stop()
        var path = path
        if key == Tone.notificationToneKey, path == Tone.sameAsMessage {
            path = UserDefaults.standard.string(forKey: Tone.messageToneKey) ?? ""
        }
        guard path != Tone.silent else { return }
        let length: TimeInterval
        if key == Tone.messageToneKey || key == Tone.notificationToneKey {
            // "" = the standard notification sound, which has no file of its own: play the Mac's alert sound.
            if path.isEmpty { NSSound.beep(); return }
            length = ringer.play(path, loops: false)
        } else {
            length = min(ringer.play(path, loops: true), 10)
        }
        guard length > 0 else { return }
        playing = key
        timer = Timer.scheduledTimer(withTimeInterval: length, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    func stop() {
        timer?.invalidate(); timer = nil
        ringer.stop()
        playing = nil
    }
}
