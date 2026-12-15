import CoreHaptics
import Foundation
import GameController

enum LightbarTheme {
    case normal
    case textInput
    case dictatingDraft
    case dictatingSendArmed
    case gridMode
    case vimiumHints
    case touchpadMap
    case layerShift
    case clipboardRing
    case couchLock
    case successPulse
    case errorPulse

    var gcColor: GCColor {
        switch self {
        case .normal: return GCColor(red: 0.12, green: 0.45, blue: 1.0)
        case .textInput: return GCColor(red: 0.10, green: 0.85, blue: 0.65)
        case .dictatingDraft: return GCColor(red: 1.0, green: 0.52, blue: 0.06)
        case .dictatingSendArmed: return GCColor(red: 1.0, green: 0.14, blue: 0.18)
        case .gridMode: return GCColor(red: 0.10, green: 0.88, blue: 0.96)
        case .vimiumHints: return GCColor(red: 0.64, green: 0.24, blue: 1.0)
        case .touchpadMap: return GCColor(red: 0.25, green: 0.78, blue: 1.0)
        case .layerShift: return GCColor(red: 0.46, green: 0.34, blue: 1.0)
        case .clipboardRing: return GCColor(red: 0.95, green: 0.38, blue: 0.76)
        case .couchLock: return GCColor(red: 0.03, green: 0.04, blue: 0.07)
        case .successPulse: return GCColor(red: 0.12, green: 0.95, blue: 0.48)
        case .errorPulse: return GCColor(red: 1.0, green: 0.18, blue: 0.20)
        }
    }
}

enum HapticCue {
    case microTick        // UI target magnet, subtle cell step
    case controllerPaperTick // Ultra-crisp, high-sharpness papery click straight out of the DualSense (no heavy rumble)
    case controllerPaperBrush // Soft 45ms papery whisper right out of the DualSense voice coils (no rumble)
    case majorTick        // Grid thirds/halves (cols/rows 4, 6, 8), window boundary
    case anchorThock      // Grid start corner anchor, click lock
    case confirm          // Grid commit, hint click, send prompt
    case cancel           // Low soft thud
    case dictationStart   // Crisp mic-open click
    case stageTwoClick    // Squeezed past R2 trigger wall
    case spaceLeft        // Stereo sweep Right -> Left
    case spaceRight       // Stereo sweep Left -> Right
    case chargeTick(Float) // Rising intensity for hold-to-close / hold-to-quit
    case couchLockToggle
}

@MainActor
final class HapticsAndLEDs {
    private weak var controller: GCController?
    private let usbVoiceCoil = DualSenseVoiceCoilAudio()
    private var defaultEngine: CHHapticEngine?
    private var leftEngine: CHHapticEngine?
    private var rightEngine: CHHapticEngine?
    private var currentTheme: LightbarTheme = .normal
    private var pulseResetTask: Task<Void, Never>?

    var hapticsEnabled: Bool = true
    var adaptiveTriggersEnabled: Bool = true {
        didSet { applyDefaultTriggers() }
    }

    func attach(controller: GCController) {
        detach()
        self.controller = controller
        usbVoiceCoil.startIfAvailable()
        if !usbVoiceCoil.isReady {
            setupHapticEngines(for: controller)
        }
        controller.playerIndex = .index1
        setLightbar(.normal)
        applyDefaultTriggers()
    }

    func detach() {
        pulseResetTask?.cancel()
        usbVoiceCoil.stop()
        defaultEngine?.stop(completionHandler: nil)
        leftEngine?.stop(completionHandler: nil)
        rightEngine?.stop(completionHandler: nil)
        defaultEngine = nil
        leftEngine = nil
        rightEngine = nil
        controller = nil
    }

    private func setupHapticEngines(for controller: GCController) {
        guard let haptics = controller.haptics else { return }

        if let engine = haptics.createEngine(withLocality: .default) {
            configureAndStart(engine)
            defaultEngine = engine
        }
        if haptics.supportedLocalities.contains(.leftHandle),
           let engine = haptics.createEngine(withLocality: .leftHandle) {
            configureAndStart(engine)
            leftEngine = engine
        }
        if haptics.supportedLocalities.contains(.rightHandle),
           let engine = haptics.createEngine(withLocality: .rightHandle) {
            configureAndStart(engine)
            rightEngine = engine
        }
    }

    private func configureAndStart(_ engine: CHHapticEngine) {
        // Keep auto-shutdown OFF so CoreHaptics doesn't tear itself down while PS5 OS runs in the background.
        engine.isAutoShutdownEnabled = false
        engine.resetHandler = { [weak engine] in
            try? engine?.start()
        }
        try? engine.start()
    }

    // MARK: - Lightbar & Player LEDs

    func setLightbar(_ theme: LightbarTheme) {
        currentTheme = theme
        pulseResetTask?.cancel()
        controller?.light?.color = theme.gcColor
    }

    func pulseLightbar(_ pulse: LightbarTheme, duration: TimeInterval = 0.45) {
        pulseResetTask?.cancel()
        controller?.light?.color = pulse.gcColor
        let restore = currentTheme
        pulseResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.controller?.light?.color = restore.gcColor
        }
    }

    func setPlayerLED(spaceIndex: Int) {
        let clamped = max(0, min(3, spaceIndex))
        controller?.playerIndex = GCControllerPlayerIndex(rawValue: clamped) ?? .index1
    }

    // MARK: - Adaptive Triggers (DualSense Hardware)

    func applyDefaultTriggers() {
        guard let ds = controller?.extendedGamepad as? GCDualSenseGamepad else { return }
        guard adaptiveTriggersEnabled else {
            ds.leftTrigger.setModeOff()
            ds.rightTrigger.setModeOff()
            return
        }
        // L2: Smooth progressive analog resistance for fine-grained cursor precision (standard PS5 ADS)
        ds.leftTrigger.setModeSlopeFeedback(
            startPosition: 0.16,
            endPosition: 0.92,
            startStrength: 0.10,
            endStrength: 0.38
        )
        // R2: Two-stage camera shutter wall — light pull to dictate draft, crisp physical break wall at 0.62..0.78 to SEND!
        ds.rightTrigger.setModeWeaponWithStartPosition(
            0.62,
            endPosition: 0.78,
            resistiveStrength: 0.92
        )
    }

    func applyCouchLockTriggers() {
        guard let ds = controller?.extendedGamepad as? GCDualSenseGamepad else { return }
        ds.leftTrigger.setModeOff()
        ds.rightTrigger.setModeOff()
    }

    func applyGridModeTriggers() {
        guard let ds = controller?.extendedGamepad as? GCDualSenseGamepad, adaptiveTriggersEnabled else { return }
        ds.leftTrigger.setModeOff()
        ds.rightTrigger.setModeFeedbackWithStartPosition(0.35, resistiveStrength: 0.25)
    }

    // MARK: - HD Voice-Coil Haptics

    func play(_ cue: HapticCue) {
        guard hapticsEnabled else { return }
        // Prefer direct 4-channel DualSense USB voice-coil audio when connected via USB —
        // it works 100% reliably in the background across window switches (CoreHaptics suspends in background).
        if usbVoiceCoil.play(cue) {
            return
        }
        switch cue {
        case .microTick:
            playTransient(engine: defaultEngine, intensity: 0.24, sharpness: 0.85)

        case .controllerPaperTick:
            // Maximum sharpness + low intensity drives the DualSense voice-coil actuators as a crisp,
            // dry papery acoustic tick right out of the controller without palm vibration.
            playTransient(engine: defaultEngine, intensity: 0.18, sharpness: 1.0)

        case .controllerPaperBrush:
            // Short high-sharpness continuous whisper -> delicate paper-slide sound straight from the DualSense voice coils.
            playPattern(engine: defaultEngine, events: [
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.16),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 1.0)
                    ],
                    relativeTime: 0,
                    duration: 0.045
                )
            ])

        case .majorTick:
            playTransient(engine: defaultEngine, intensity: 0.52, sharpness: 0.92)

        case .anchorThock:
            playTransient(engine: defaultEngine, intensity: 0.68, sharpness: 0.45)

        case .confirm:
            playPattern(engine: defaultEngine, events: [
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.55),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.75)
                    ],
                    relativeTime: 0
                ),
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.80),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.95)
                    ],
                    relativeTime: 0.065
                )
            ])

        case .cancel:
            playPattern(engine: defaultEngine, events: [
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.38),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.15)
                    ],
                    relativeTime: 0,
                    duration: 0.12
                )
            ])

        case .dictationStart:
            playTransient(engine: rightEngine ?? defaultEngine, intensity: 0.45, sharpness: 0.90)

        case .stageTwoClick:
            playTransient(engine: rightEngine ?? defaultEngine, intensity: 0.95, sharpness: 1.0)

        case .spaceLeft:
            playStereoSweep(first: rightEngine ?? defaultEngine, second: leftEngine ?? defaultEngine)

        case .spaceRight:
            playStereoSweep(first: leftEngine ?? defaultEngine, second: rightEngine ?? defaultEngine)

        case .chargeTick(let progress):
            let clamped = max(0.15, min(1.0, progress))
            playTransient(engine: defaultEngine, intensity: clamped * 0.7, sharpness: 0.3 + clamped * 0.6)

        case .couchLockToggle:
            playPattern(engine: defaultEngine, events: [
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.45),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.25)
                    ],
                    relativeTime: 0,
                    duration: 0.18
                )
            ])
        }
    }

    private func playStereoSweep(first: CHHapticEngine?, second: CHHapticEngine?) {
        playTransient(engine: first, intensity: 0.45, sharpness: 0.55)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(55))
            self?.playTransient(engine: second, intensity: 0.68, sharpness: 0.78)
        }
    }

    private func playTransient(engine: CHHapticEngine?, intensity: Float, sharpness: Float) {
        let event = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness)
            ],
            relativeTime: 0
        )
        playPattern(engine: engine, events: [event])
    }

    private func playPattern(engine: CHHapticEngine?, events: [CHHapticEvent]) {
        guard let engine else { return }
        do {
            let pattern = try CHHapticPattern(events: events, parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            // Try starting once if engine had stopped
            do {
                try engine.start()
                let pattern = try CHHapticPattern(events: events, parameters: [])
                let player = try engine.makePlayer(with: pattern)
                try player.start(atTime: CHHapticTimeImmediate)
            } catch {
                PS5Log.error("CoreHaptics playPattern failed: \(error.localizedDescription)")
            }
        }
    }
}
