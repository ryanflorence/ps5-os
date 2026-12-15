import AppKit
import Foundation

enum WindowSwitchFeedbackStyle: String, CaseIterable, Identifiable {
    case controllerTick = "Controller Tick"
    case controllerPaper = "Controller Paper"
    case paperFlick = "Paper Flick (Mac)"
    case inkPaper = "Ink Paper (Mac)"
    case menuPip = "Menu Pip (Mac)"
    case pop = "Pop (Mac)"
    case tink = "Tink (Mac)"
    case silent = "Silent"

    var id: String { rawValue }
    var isControllerAudio: Bool { self == .controllerTick || self == .controllerPaper }
}

@MainActor
final class SoundEffects {
    private var cachedSounds: [WindowSwitchFeedbackStyle: NSSound] = [:]

    init() {
        preloadSounds()
    }

    func playWindowSwitch(style: WindowSwitchFeedbackStyle, volume: Float = 0.45) {
        guard !style.isControllerAudio && style != .silent else { return }
        guard let template = cachedSounds[style] ?? loadSound(for: style) else { return }
        cachedSounds[style] = template

        // Copy so rapid Touchpad / D-Pad window flicks overlap smoothly without hard cutoffs
        if let instance = template.copy() as? NSSound {
            instance.volume = volume
            instance.play()
        } else {
            template.stop()
            template.volume = volume
            template.play()
        }
    }

    private func preloadSounds() {
        for style in WindowSwitchFeedbackStyle.allCases where !style.isControllerAudio && style != .silent {
            if let s = loadSound(for: style) {
                cachedSounds[style] = s
            }
        }
    }

    private func loadSound(for style: WindowSwitchFeedbackStyle) -> NSSound? {
        switch style {
        case .paperFlick:
            return NSSound(data: Self.synthesizePaperFlickWAV())
        case .inkPaper:
            return soundAt("/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/ink/InkSoundStroke1.aif")
        case .menuPip:
            return soundAt("/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Media Keys.aif")
        case .pop:
            return NSSound(named: NSSound.Name("Pop")) ?? soundAt("/System/Library/Sounds/Pop.aiff")
        case .tink:
            return NSSound(named: NSSound.Name("Tink")) ?? soundAt("/System/Library/Sounds/Tink.aiff")
        case .controllerTick, .controllerPaper, .silent:
            return nil
        }
    }

    private func soundAt(_ path: String) -> NSSound? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        return NSSound(contentsOfFile: path, byReference: true)
    }

    /// Synthesizes a subtle, crisp 62ms papery card-slide / UI flick sound (bandpass-filtered warm noise burst)
    /// into an in-memory 44.1kHz mono 16-bit PCM WAV buffer.
    private static func synthesizePaperFlickWAV() -> Data {
        let sampleRate = 44_100
        let durationSec = 0.062
        let frameCount = Int(Double(sampleRate) * durationSec)

        // Deterministic lightweight PRNG so the timbre is identical every launch
        var seed: UInt64 = 0x5EED_CAFE_1234_5678
        func nextWhite() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let u = Double((seed >> 33) & 0x7FFF_FFFF) / Double(0x7FFF_FFFF)
            return u * 2.0 - 1.0
        }

        // Gentle 1-pole high-pass (~1.4kHz) + 1-pole low-pass (~5.2kHz) -> airy, delicate paper flick
        let hpAlpha = 0.82
        let lpAlpha = 0.42
        var prevIn = 0.0
        var hpOut = 0.0
        var lpOut = 0.0

        var pcm = [Int16](repeating: 0, count: frameCount)
        let attackFrames = Double(sampleRate) * 0.006

        for i in 0..<frameCount {
            let t = Double(i) / Double(frameCount)
            let x = nextWhite()
            hpOut = hpAlpha * (hpOut + x - prevIn)
            prevIn = x
            lpOut += lpAlpha * (hpOut - lpOut)

            // Crisp soft envelope: 6ms rise + smooth papery taper
            let attack = min(1.0, Double(i) / max(1.0, attackFrames))
            let decay = pow(1.0 - t, 2.2)
            // Subtle crisp soft-wood body transient in the first 10ms
            let body = sin(2.0 * .pi * 920.0 * (Double(i) / Double(sampleRate))) * exp(-Double(i) / (Double(sampleRate) * 0.004)) * 0.18
            let sample = (lpOut * 0.85 * attack * decay + body) * 0.72
            let clamped = max(-1.0, min(1.0, sample))
            pcm[i] = Int16(clamped * Double(Int16.max))
        }

        // Encode minimal 44-byte RIFF/WAVE header + PCM payload
        let dataSize = UInt32(frameCount * 2)
        let riffSize = UInt32(36) + dataSize
        var wav = Data(capacity: 44 + Int(dataSize))

        func appendU32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }
        func appendU16(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }

        wav.append(contentsOf: "RIFF".utf8)
        appendU32(riffSize)
        wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8)
        appendU32(16)                      // PCM chunk size
        appendU16(1)                       // PCM format
        appendU16(1)                       // Mono
        appendU32(UInt32(sampleRate))      // Sample rate
        appendU32(UInt32(sampleRate * 2))  // Byte rate
        appendU16(2)                       // Block align
        appendU16(16)                      // Bits per sample
        wav.append(contentsOf: "data".utf8)
        appendU32(dataSize)

        pcm.withUnsafeBytes { raw in
            wav.append(contentsOf: raw)
        }
        return wav
    }
}
