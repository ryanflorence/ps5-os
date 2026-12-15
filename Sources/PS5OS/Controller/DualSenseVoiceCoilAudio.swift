import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation

/// Drives the PS5 DualSense's built-in stereo voice-coil actuators directly via its 4-channel USB CoreAudio device
/// (Channels 0-1 = 3.5mm headset jack; Channels 2-3 = Left & Right HD Voice-Coil actuators).
/// Unlike `CHHapticEngine` (which macOS suspends when a menu bar app is in the background),
/// CoreAudio stays active 100% reliably across window switches in the background!
@MainActor
final class DualSenseVoiceCoilAudio {
    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var format4ch: AVAudioFormat?
    private var cachedBuffers: [String: AVAudioPCMBuffer] = [:]
    private(set) var isReady = false

    func startIfAvailable() {
        stop()

        guard let deviceID = Self.findDualSense4ChOutputDevice() else {
            PS5Log.info("DualSenseVoiceCoilAudio: no 4-ch DualSense USB audio device found (will use CoreHaptics)")
            return
        }

        let eng = AVAudioEngine()
        guard let audioUnit = eng.outputNode.audioUnit else {
            PS5Log.error("DualSenseVoiceCoilAudio: outputNode.audioUnit nil")
            return
        }

        var devID = deviceID
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &devID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else {
            PS5Log.error("DualSenseVoiceCoilAudio: failed to bind device \(deviceID), status=\(status)")
            return
        }

        let hwFormat = eng.outputNode.outputFormat(forBus: 0)
        guard hwFormat.channelCount >= 4, hwFormat.sampleRate > 0 else {
            PS5Log.error("DualSenseVoiceCoilAudio: unexpected output format ch=\(hwFormat.channelCount) sr=\(hwFormat.sampleRate)")
            return
        }

        guard let ch4Format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: hwFormat.sampleRate,
            channels: hwFormat.channelCount,
            interleaved: false
        ) else { return }

        let player = AVAudioPlayerNode()
        eng.attach(player)
        // Connect player DIRECTLY to outputNode (bypassing stereo mainMixerNode so Channels 2 & 3 stay discrete!)
        eng.connect(player, to: eng.outputNode, format: ch4Format)

        eng.prepare()
        do {
            try eng.start()
            player.play()
        } catch {
            PS5Log.error("DualSenseVoiceCoilAudio: engine failed to start: \(error.localizedDescription)")
            return
        }

        self.engine = eng
        self.playerNode = player
        self.format4ch = ch4Format
        self.isReady = true
        preloadBuffers(format: ch4Format)
        PS5Log.info("DualSenseVoiceCoilAudio: active on device \(deviceID) (\(Int(hwFormat.sampleRate))Hz \(hwFormat.channelCount)ch)")
    }

    func stop() {
        playerNode?.stop()
        engine?.stop()
        playerNode = nil
        engine = nil
        format4ch = nil
        cachedBuffers.removeAll()
        isReady = false
    }

    func play(_ cue: HapticCue) -> Bool {
        guard isReady, let eng = engine, let player = playerNode else { return false }
        if !eng.isRunning {
            do {
                try eng.start()
                player.play()
            } catch {
                PS5Log.error("DualSenseVoiceCoilAudio: restart failed: \(error.localizedDescription)")
                return false
            }
        }
        if !player.isPlaying {
            player.play()
        }

        let key: String
        switch cue {
        case .microTick: key = "microTick"
        case .controllerPaperTick: key = "paperTick"
        case .controllerPaperBrush: key = "paperBrush"
        case .majorTick: key = "majorTick"
        case .anchorThock: key = "anchorThock"
        case .confirm: key = "confirm"
        case .cancel: key = "cancel"
        case .dictationStart: key = "dictationStart"
        case .stageTwoClick: key = "stageTwoClick"
        case .spaceLeft: key = "spaceLeft"
        case .spaceRight: key = "spaceRight"
        case .chargeTick(let p): key = p > 0.5 ? "majorTick" : "microTick"
        case .couchLockToggle: key = "cancel"
        }

        guard let buffer = cachedBuffers[key] else { return false }
        player.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
        return true
    }

    // MARK: - Voice-Coil Waveform Synthesis (Channels 2 = Left Actuator, 3 = Right Actuator)

    private func preloadBuffers(format: AVAudioFormat) {
        let sr = format.sampleRate

        // Crisp dry papery click (pure high-frequency airy impulse, zero heavy rumble!)
        cachedBuffers["paperTick"] = make4ChBuffer(format: format, duration: 0.028) { i, n in
            let t = Double(i) / sr
            let env = exp(-t / 0.0055)
            let noise = Self.hashNoise(i, seed: 101)
            let crisp = sin(2.0 * .pi * 1850.0 * t) * 0.35 + noise * 0.65
            let s = Float(crisp * env * 0.42)
            return (s, s)
        }

        // Delicate 55ms papery card-slide whisper straight out of the DualSense voice coils
        cachedBuffers["paperBrush"] = make4ChBuffer(format: format, duration: 0.058) { i, n in
            let frac = Double(i) / Double(max(1, n))
            let t = Double(i) / sr
            let attack = min(1.0, frac / 0.14)
            let decay = pow(1.0 - frac, 1.9)
            let n1 = Self.hashNoise(i, seed: 202)
            let n0 = Self.hashNoise(max(0, i - 1), seed: 202)
            // Differentiated noise emphasizes airy papery highs (1.5-5kHz) without low-frequency palm buzz
            let airy = (n1 - n0 * 0.72) * 0.75 + sin(2.0 * .pi * 1250.0 * t) * exp(-t / 0.006) * 0.25
            let s = Float(airy * attack * decay * 0.48)
            return (s, s)
        }

        // Light UI magnet / D-pad tick
        cachedBuffers["microTick"] = make4ChBuffer(format: format, duration: 0.022) { i, _ in
            let t = Double(i) / sr
            let env = exp(-t / 0.0045)
            let s = Float((sin(2.0 * .pi * 320.0 * t) * 0.6 + Self.hashNoise(i, seed: 303) * 0.4) * env * 0.32)
            return (s, s)
        }

        // Major guide line bump (1/3, 1/2, 2/3 in 12x12 Grid)
        cachedBuffers["majorTick"] = make4ChBuffer(format: format, duration: 0.036) { i, _ in
            let t = Double(i) / sr
            let env = exp(-t / 0.009)
            let s = Float(sin(2.0 * .pi * 210.0 * t) * env * 0.58)
            return (s, s)
        }

        // Grid anchor thock
        cachedBuffers["anchorThock"] = make4ChBuffer(format: format, duration: 0.048) { i, _ in
            let t = Double(i) / sr
            let env = exp(-t / 0.012)
            let s = Float(sin(2.0 * .pi * 145.0 * t) * env * 0.68)
            return (s, s)
        }

        // Crisp double-tap confirm
        cachedBuffers["confirm"] = make4ChBuffer(format: format, duration: 0.12) { i, _ in
            let t = Double(i) / sr
            var v = sin(2.0 * .pi * 280.0 * t) * exp(-t / 0.008) * 0.48
            if t >= 0.062 {
                let t2 = t - 0.062
                v += sin(2.0 * .pi * 420.0 * t2) * exp(-t2 / 0.010) * 0.62
            }
            let s = Float(v)
            return (s, s)
        }

        // Soft low cancel thud
        cachedBuffers["cancel"] = make4ChBuffer(format: format, duration: 0.11) { i, _ in
            let t = Double(i) / sr
            let env = exp(-t / 0.032)
            let s = Float(sin(2.0 * .pi * 95.0 * t) * env * 0.44)
            return (s, s)
        }

        // Right-handle dictation mic-open click
        cachedBuffers["dictationStart"] = make4ChBuffer(format: format, duration: 0.032) { i, _ in
            let t = Double(i) / sr
            let env = exp(-t / 0.006)
            let s = Float((sin(2.0 * .pi * 620.0 * t) * 0.5 + Self.hashNoise(i, seed: 404) * 0.5) * env * 0.42)
            return (s * 0.2, s)
        }

        // Right-handle Stage-2 send click
        cachedBuffers["stageTwoClick"] = make4ChBuffer(format: format, duration: 0.045) { i, _ in
            let t = Double(i) / sr
            let env = exp(-t / 0.009)
            let s = Float((sin(2.0 * .pi * 480.0 * t) * 0.6 + Self.hashNoise(i, seed: 505) * 0.4) * env * 0.75)
            return (s * 0.25, s)
        }

        // Stereo sweeps across Left <-> Right handles for macOS Space switching!
        cachedBuffers["spaceRight"] = make4ChBuffer(format: format, duration: 0.12) { i, _ in
            let t = Double(i) / sr
            let left = Float(sin(2.0 * .pi * 220.0 * t) * exp(-t / 0.014) * 0.45)
            let right: Float = t >= 0.048
                ? Float(sin(2.0 * .pi * 300.0 * (t - 0.048)) * exp(-(t - 0.048) / 0.015) * 0.58)
                : 0
            return (left, right)
        }

        cachedBuffers["spaceLeft"] = make4ChBuffer(format: format, duration: 0.12) { i, _ in
            let t = Double(i) / sr
            let right = Float(sin(2.0 * .pi * 220.0 * t) * exp(-t / 0.014) * 0.45)
            let left: Float = t >= 0.048
                ? Float(sin(2.0 * .pi * 300.0 * (t - 0.048)) * exp(-(t - 0.048) / 0.015) * 0.58)
                : 0
            return (left, right)
        }
    }

    private func make4ChBuffer(
        format: AVAudioFormat,
        duration: Double,
        generator: (_ frame: Int, _ totalFrames: Int) -> (leftActuator: Float, rightActuator: Float)
    ) -> AVAudioPCMBuffer? {
        let frameCount = max(1, Int(format.sampleRate * duration))
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)),
              let channels = buf.floatChannelData else { return nil }
        buf.frameLength = AVAudioFrameCount(frameCount)

        let chCount = Int(format.channelCount)
        for ch in 0..<chCount {
            memset(channels[ch], 0, frameCount * MemoryLayout<Float>.size)
        }

        // Channels 2 & 3 are the DualSense Left & Right HD Voice-Coil actuators!
        let chL = channels[2]
        let chR = channels[3]
        for i in 0..<frameCount {
            let (l, r) = generator(i, frameCount)
            chL[i] = max(-0.95, min(0.95, l))
            chR[i] = max(-0.95, min(0.95, r))
        }
        return buf
    }

    private static func hashNoise(_ i: Int, seed: UInt64) -> Double {
        var x = UInt64(bitPattern: Int64(i)) &+ seed &* 0x9E37_79B9_7F4A_7C15
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        x = x ^ (x >> 31)
        return (Double(x & 0xFFFF_FFFF) / Double(0xFFFF_FFFF)) * 2.0 - 1.0
    }

    // MARK: - CoreAudio DualSense Device Discovery

    private static func findDualSense4ChOutputDevice() -> AudioDeviceID? {
        var prop = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &prop, 0, nil, &size) == noErr,
              size > 0 else { return nil }

        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &prop, 0, nil, &size, &devices) == noErr else {
            return nil
        }

        for dev in devices {
            guard outputChannelCount(for: dev) >= 4 else { continue }
            if let name = deviceName(for: dev), name.localizedCaseInsensitiveContains("DualSense") {
                return dev
            }
        }
        return nil
    }

    private static func deviceName(for deviceID: AudioDeviceID) -> String? {
        var prop = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfName: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &prop, 0, nil, &size, &cfName) == noErr,
              let name = cfName?.takeRetainedValue() as String? else {
            return nil
        }
        return name
    }

    private static func outputChannelCount(for deviceID: AudioDeviceID) -> Int {
        var prop = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &prop, 0, nil, &size) == noErr, size > 0 else {
            return 0
        }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &prop, 0, nil, &size, raw) == noErr else {
            return 0
        }
        let abl = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return abl.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}
