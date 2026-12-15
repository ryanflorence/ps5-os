import AppKit
import ApplicationServices
import AVFoundation
import Foundation
import Speech

@MainActor
final class DictationEngine {
    private let appState: AppState
    private let events: EventSynthesizer
    private let feedback: HapticsAndLEDs

    private let audioEngine = AVAudioEngine()
    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?

    private var activeSessionID = UUID()
    private var isStarting = false
    private var finishRequestedBeforeReady = false
    private var pendingAutoSend = false
    private var isStopping = false
    private var latestTranscript = ""
    private var peakAudioLevel: Double = 0

    init(appState: AppState, events: EventSynthesizer, feedback: HapticsAndLEDs) {
        self.appState = appState
        self.events = events
        self.feedback = feedback
        self.speechRecognizer = SFSpeechRecognizer(locale: .current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        refreshPermissionStatus()
    }

    func refreshPermissionStatus() {
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        appState.microphoneGranted = (micStatus == .authorized)
        appState.speechGranted = (SFSpeechRecognizer.authorizationStatus() == .authorized)
    }

    func requestPermissions() async -> Bool {
        let micOK: Bool
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            micOK = true
        case .notDetermined:
            micOK = await AVCaptureDevice.requestAccess(for: .audio)
        default:
            micOK = false
        }

        let speechOK: Bool = await withCheckedContinuation { cont in
            let current = SFSpeechRecognizer.authorizationStatus()
            if current == .authorized {
                cont.resume(returning: true)
            } else if current == .notDetermined {
                SFSpeechRecognizer.requestAuthorization { status in
                    cont.resume(returning: status == .authorized)
                }
            } else {
                cont.resume(returning: false)
            }
        }

        appState.microphoneGranted = micOK
        appState.speechGranted = speechOK
        return micOK && speechOK
    }

    func start(handsFree: Bool) {
        guard !appState.dictationState.isListening && !isStarting else { return }
        isStarting = true
        finishRequestedBeforeReady = false
        pendingAutoSend = false

        let sessionID = UUID()
        activeSessionID = sessionID

        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.ensureAuthorized()
            guard self.activeSessionID == sessionID else { return }
            self.isStarting = false

            guard ok else {
                PS5Log.error("Dictation denied: mic=\(self.appState.microphoneGranted) speech=\(self.appState.speechGranted)")
                self.appState.showToast(
                    icon: "mic.slash.fill",
                    title: "Enable Mic & Speech Access",
                    subtitle: "Open PS5 OS menu bar → Permissions"
                )
                self.feedback.play(.cancel)
                return
            }

            if self.finishRequestedBeforeReady {
                self.finishRequestedBeforeReady = false
                PS5Log.info("Dictation cancelled: R2 released before audio started")
                return
            }

            self.beginAudioAndRecognition(sessionID: sessionID, handsFree: handsFree)
        }
    }

    private func ensureAuthorized() async -> Bool {
        refreshPermissionStatus()
        if appState.microphoneGranted && appState.speechGranted { return true }
        return await requestPermissions()
    }

    private func beginAudioAndRecognition(sessionID: UUID, handsFree: Bool) {
        tearDownAudioAndTask()

        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            PS5Log.error("SFSpeechRecognizer unavailable")
            appState.showToast(icon: "exclamationmark.triangle", title: "Speech Recognizer Unavailable")
            return
        }

        isStopping = false
        pendingAutoSend = false
        latestTranscript = ""
        peakAudioLevel = 0

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        // Bias Apple Speech recognition toward developer / PS5 OS vocabulary so "Vimium" doesn't become "Vimeo"!
        request.contextualStrings = [
            "Quick Jump", "Vimium", "PS5 OS", "T3 Code", "DualSense", "macOS", "Exposé",
            "Mission Control", "Control Center", "Spotlight", "touchpad",
            "thumbstick", "D-pad", "SwiftUI", "Xcode", "Electron", "GitHub",
            "TypeScript", "JavaScript", "Safari", "Focusrite"
        ]
        // Do NOT force requiresOnDeviceRecognition=true; let macOS automatically pick on-device when assets are ready
        // and fall back cleanly if offline models aren't downloaded yet.
        request.requiresOnDeviceRecognition = false
        recognitionRequest = request

        // Reset engine cleanly in case default audio device changed (e.g. DualSense plugged/unplugged or Focusrite sample rate)
        audioEngine.reset()
        let inputNode = audioEngine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.channelCount > 0, hwFormat.sampleRate > 0 else {
            PS5Log.error("No valid microphone input format: ch=\(hwFormat.channelCount) sr=\(hwFormat.sampleRate)")
            appState.showToast(icon: "mic.slash", title: "No Microphone Input Found")
            return
        }

        PS5Log.info("Dictation start: hwFormat=\(hwFormat.sampleRate)Hz \(hwFormat.channelCount)ch handsFree=\(handsFree)")

        // Prepare clean mono float32 format at hardware sample rate so multi-channel interfaces
        // (e.g. Focusrite Scarlett 2ch where XLR mic is on Channel 1 or 2) deliver full-strength mono speech!
        let monoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: hwFormat.sampleRate,
            channels: 1,
            interleaved: false
        )

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { [weak self, weak request] buffer, _ in
            let (monoBuffer, level) = Self.downmixToMonoAndLevel(buffer: buffer, monoFormat: monoFormat)
            request?.append(monoBuffer ?? buffer)
            Task { @MainActor [weak self] in
                guard let self, self.activeSessionID == sessionID, self.appState.dictationState.isListening else { return }
                self.appState.dictationState.audioLevel = level
                if level > self.peakAudioLevel {
                    self.peakAudioLevel = level
                }
            }
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            tearDownAudioAndTask()
            PS5Log.error("AVAudioEngine failed to start: \(error.localizedDescription)")
            appState.showToast(icon: "mic.slash", title: "Audio Engine Failed", subtitle: error.localizedDescription)
            return
        }

        appState.dictationState.isListening = true
        appState.dictationState.isHandsFree = handsFree
        appState.dictationState.willAutoSend = false
        appState.dictationState.partialTranscript = ""
        appState.dictationState.audioLevel = 0
        appState.dictationState.statusText = handsFree ? "Hands-Free Dictation" : "Pull past click to Send"

        feedback.setLightbar(.dictatingDraft)
        feedback.play(.dictationStart)

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self, self.activeSessionID == sessionID else { return }
                if let result {
                    let text = result.bestTranscription.formattedString
                    if !text.isEmpty {
                        self.latestTranscript = text
                        self.appState.dictationState.partialTranscript = text
                    }
                    if result.isFinal && self.isStopping {
                        PS5Log.info("Dictation received isFinal: '\(self.latestTranscript)'")
                        self.commitFinalTranscript()
                    }
                }
                if let error {
                    PS5Log.error("Speech recognition callback error: \(error.localizedDescription)")
                    if self.isStopping {
                        self.commitFinalTranscript()
                    } else if self.latestTranscript.isEmpty {
                        self.appState.dictationState.statusText = error.localizedDescription
                    }
                }
            }
        }
    }

    func updateStageTwoArmed(_ armed: Bool, progress: Double) {
        guard appState.dictationState.isListening else { return }
        appState.dictationState.triggerProgress = progress
        if armed && !appState.dictationState.willAutoSend {
            appState.dictationState.willAutoSend = true
            appState.dictationState.statusText = "Release to SEND ↵"
            feedback.play(.stageTwoClick)
            feedback.setLightbar(.dictatingSendArmed)
        }
    }

    func finish(autoSend: Bool) {
        if isStarting && !appState.dictationState.isListening {
            finishRequestedBeforeReady = true
            return
        }
        guard appState.dictationState.isListening, !isStopping else { return }
        isStopping = true
        pendingAutoSend = autoSend || appState.dictationState.willAutoSend

        let sessionID = activeSessionID
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        appState.dictationState.statusText = pendingAutoSend ? "Finishing & Sending…" : "Finishing…"
        PS5Log.info("Dictation finish requested: autoSend=\(pendingAutoSend) peakLevel=\(String(format: "%.3f", peakAudioLevel)) partial='\(latestTranscript)'")

        // Give SFSpeechRecognizer up to 1.2s to flush final words (commits immediately as soon as isFinal fires).
        let waitMs: Int = latestTranscript.isEmpty ? 1200 : 550
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(waitMs))
            guard let self, self.activeSessionID == sessionID, self.isStopping else { return }
            PS5Log.info("Dictation flush timer committing: '\(self.latestTranscript)'")
            self.commitFinalTranscript()
        }
    }

    func cancel() {
        activeSessionID = UUID()
        isStarting = false
        isStopping = false
        finishRequestedBeforeReady = false
        guard appState.dictationState.isListening else { return }
        tearDownAudioAndTask()
        resetDictationUI()
        feedback.play(.cancel)
        feedback.setLightbar(.normal)
        appState.showToast(icon: "xmark.circle", title: "Dictation Cancelled", duration: 1.0)
    }

    private func commitFinalTranscript() {
        let text = latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldSend = pendingAutoSend
        let peak = peakAudioLevel

        activeSessionID = UUID()
        isStopping = false
        isStarting = false
        tearDownAudioAndTask()
        resetDictationUI()
        feedback.setLightbar(.normal)

        guard !text.isEmpty else {
            PS5Log.info("Dictation ended empty (peakAudioLevel=\(String(format: "%.3f", peak)))")
            feedback.play(.cancel)
            if peak < 0.02 {
                appState.showToast(icon: "mic.slash", title: "No Mic Audio Heard", subtitle: "Check macOS Input device / Focusrite gain", duration: 2.0)
            } else {
                appState.showToast(icon: "waveform.slash", title: "No Speech Recognized", subtitle: "Hold R2 slightly longer while speaking", duration: 1.8)
            }
            return
        }

        if !AXIsProcessTrusted() {
            PS5Log.error("Cannot inject transcript '\(text)' — Accessibility not granted")
            appState.showToast(icon: "exclamationmark.shield", title: "Accessibility Needed to Type", subtitle: "Grant Accessibility in PS5 OS Menu Bar", duration: 2.5)
            return
        }

        injectText(text, autoSend: shouldSend)
        appState.dictationState.lastInjectedText = text
        appState.dictationState.lastInjectedAt = Date()
        feedback.play(.confirm)
        feedback.pulseLightbar(.successPulse, duration: 0.4)
    }

    private func injectText(_ text: String, autoSend: Bool) {
        let frontApp = NSWorkspace.shared.frontmostApplication?.localizedName ?? "unknown"
        PS5Log.info("Injecting \(text.count) chars into '\(frontApp)' (autoSend=\(autoSend))")

        // Use explicit Cmd+V with a settle pause + safe delayed clipboard restore (single Cmd+Z undoes whole phrase,
        // and works reliably in Electron/T3 Code, Safari, Chrome, Terminal, and native macOS inputs).
        let pb = NSPasteboard.general
        let savedString = pb.string(forType: .string)

        pb.clearContents()
        pb.setString(text, forType: .string)
        let injectedChangeCount = pb.changeCount

        Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(35))
            self.events.paste()

            if autoSend {
                try? await Task.sleep(for: .milliseconds(140))
                self.events.sendReturn()
            }

            try? await Task.sleep(for: .milliseconds(700))
            if let savedString, pb.changeCount == injectedChangeCount {
                pb.clearContents()
                pb.setString(savedString, forType: .string)
            }
        }
    }

    func canUndoRecentDictation() -> Bool {
        guard let when = appState.dictationState.lastInjectedAt else { return false }
        return Date().timeIntervalSince(when) < 6.0 && !appState.dictationState.lastInjectedText.isEmpty
    }

    func undoRecentDictation() {
        appState.dictationState.lastInjectedAt = nil
        events.undo()
        feedback.play(.cancel)
        appState.showToast(icon: "arrow.uturn.backward", title: "Undid Last Dictation", duration: 1.1)
    }

    private func resetDictationUI() {
        appState.dictationState.isListening = false
        appState.dictationState.isHandsFree = false
        appState.dictationState.willAutoSend = false
        appState.dictationState.triggerProgress = 0
        appState.dictationState.audioLevel = 0
    }

    private func tearDownAudioAndTask() {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
    }

    /// Downmixes multi-channel hardware input (e.g. 2-channel Focusrite where only 1 XLR channel has signal)
    /// into a full-strength mono PCM buffer for SFSpeechRecognizer while reporting the peak active channel level.
    private static func downmixToMonoAndLevel(buffer: AVAudioPCMBuffer, monoFormat: AVAudioFormat?) -> (AVAudioPCMBuffer?, Double) {
        let frameCount = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)
        guard frameCount > 0, channelCount > 0, let channels = buffer.floatChannelData else {
            return (nil, 0)
        }

        // Measure per-channel energy so a mic on Channel 1 OR Channel 2 of an audio interface gets full gain!
        var maxChannelRMS: Float = 0
        var activeChannelIdx = 0
        for ch in 0..<channelCount {
            let ptr = channels[ch]
            var sum: Float = 0
            for i in 0..<frameCount {
                let s = ptr[i]
                sum += s * s
            }
            let rms = sqrt(sum / Float(frameCount))
            if rms > maxChannelRMS {
                maxChannelRMS = rms
                activeChannelIdx = ch
            }
        }

        let visualLevel = max(0, min(1, Double(maxChannelRMS) * 10.0))

        guard channelCount > 1, let monoFormat,
              let monoBuf = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameCapacity),
              let dst = monoBuf.floatChannelData?[0] else {
            return (nil, visualLevel)
        }

        monoBuf.frameLength = buffer.frameLength
        let src = channels[activeChannelIdx]
        // Sum all channels gently clamped to [-1, 1] when both have signal, or copy dominant channel cleanly
        if channelCount == 2 {
            let c0 = channels[0]
            let c1 = channels[1]
            for i in 0..<frameCount {
                let mixed = c0[i] + c1[i]
                dst[i] = max(-1.0, min(1.0, mixed))
            }
        } else {
            memcpy(dst, src, frameCount * MemoryLayout<Float>.size)
        }

        return (monoBuf, visualLevel)
    }
}
