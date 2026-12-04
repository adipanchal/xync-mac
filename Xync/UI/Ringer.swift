import AVFoundation
import XyncCore

/// Rings on the Mac while the phone rings, with the ringtone chosen in Settings (`Tone`). Xync's own
/// tone is synthesised (soft marimba-like arpeggio, 3 s loop), so there is no sound file to ship.
@MainActor
final class Ringer {
    static let enabledKey = "ringOnMac"
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var filePlayer: AVAudioPlayer?
    private var stopTimer: Timer?
    private(set) var ringing = false

    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    func start() {
        guard !ringing, Self.enabled else { return }
        guard play(UserDefaults.standard.string(forKey: Tone.ringtoneKey) ?? "", loops: true) > 0 else { return }
        ringing = true
        // Phones stop ringing after about a minute; never ring forever if the end message is lost.
        stopTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    /// Plays a tone file, or Xync's own tone for "" (or if the file is gone, e.g. after a macOS update).
    /// Returns the length (looping: infinity); 0 = couldn't play.
    func play(_ path: String, loops: Bool) -> TimeInterval {
        if !path.isEmpty {
            do {
                let p = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: path))
                p.numberOfLoops = loops ? -1 : 0
                if p.play() { filePlayer = p; return loops ? .infinity : p.duration }
                Log.write("ringer: couldn't play the chosen tone")
            } catch { Log.write("ringer: \(error)") }
        }
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        do { try engine.start() } catch { Log.write("ringer: \(error)"); return 0 }
        player.scheduleBuffer(Self.ringtone(format), at: nil, options: loops ? .loops : [])
        player.play()
        self.engine = engine; self.player = player
        return loops ? .infinity : 3
    }

    func stop() {
        stopTimer?.invalidate(); stopTimer = nil
        player?.stop(); engine?.stop(); filePlayer?.stop()
        player = nil; engine = nil; filePlayer = nil; ringing = false
    }

    private static func ringtone(_ format: AVAudioFormat) -> AVAudioPCMBuffer {
        let rate = format.sampleRate
        let total = AVAudioFrameCount(rate * 3.0)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: total)!
        buffer.frameLength = total
        let out = buffer.floatChannelData![0]
        for i in 0..<Int(total) { out[i] = 0 }
        // E5 B5 G#5 E6, played twice, then a pause.
        let notes: [Double] = [659.25, 987.77, 830.61, 1318.51]
        var starts: [(Double, Double)] = []
        for rep in 0..<2 { for (k, f) in notes.enumerated() { starts.append((Double(rep) * 0.8 + Double(k) * 0.17, f)) } }
        for (start, f) in starts {
            let s0 = Int(start * rate), len = Int(0.7 * rate)
            for n in 0..<len where s0 + n < Int(total) {
                let t = Double(n) / rate
                let attack = min(1, t / 0.004)
                let body = sin(2 * .pi * f * t) * exp(-t * 6)
                let shimmer = 0.25 * sin(2 * .pi * f * 4 * t) * exp(-t * 18)
                out[s0 + n] += Float(attack * (body + shimmer) * 0.32)
            }
        }
        return buffer
    }
}
