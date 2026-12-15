import AppKit
import Foundation

private struct ButtonMask: OptionSet {
    let rawValue: UInt32

    static let cross     = ButtonMask(rawValue: 1 << 0)
    static let circle    = ButtonMask(rawValue: 1 << 1)
    static let square    = ButtonMask(rawValue: 1 << 2)
    static let triangle  = ButtonMask(rawValue: 1 << 3)
    static let dpadUp    = ButtonMask(rawValue: 1 << 4)
    static let dpadDown  = ButtonMask(rawValue: 1 << 5)
    static let dpadLeft  = ButtonMask(rawValue: 1 << 6)
    static let dpadRight = ButtonMask(rawValue: 1 << 7)
    static let l1        = ButtonMask(rawValue: 1 << 8)
    static let r1        = ButtonMask(rawValue: 1 << 9)
    static let l3        = ButtonMask(rawValue: 1 << 10)
    static let r3        = ButtonMask(rawValue: 1 << 11)
    static let create    = ButtonMask(rawValue: 1 << 12)
    static let options   = ButtonMask(rawValue: 1 << 13)
    static let psButton  = ButtonMask(rawValue: 1 << 14)

    static let nonModifiers: ButtonMask = [
        .cross, .circle, .square, .triangle,
        .dpadUp, .dpadDown, .dpadLeft, .dpadRight,
        .l3, .r3, .create, .options
    ]

    static func pressed(in s: ControllerSnapshot) -> ButtonMask {
        var m: ButtonMask = []
        if s.cross { m.insert(.cross) }
        if s.circle { m.insert(.circle) }
        if s.square { m.insert(.square) }
        if s.triangle { m.insert(.triangle) }
        if s.dpadUp { m.insert(.dpadUp) }
        if s.dpadDown { m.insert(.dpadDown) }
        if s.dpadLeft { m.insert(.dpadLeft) }
        if s.dpadRight { m.insert(.dpadRight) }
        if s.l1 { m.insert(.l1) }
        if s.r1 { m.insert(.r1) }
        if s.l3 { m.insert(.l3) }
        if s.r3 { m.insert(.r3) }
        if s.create { m.insert(.create) }
        if s.options { m.insert(.options) }
        if s.psButton { m.insert(.psButton) }
        return m
    }
}

@MainActor
final class InputRouter {
    private let appState: AppState
    private let events: EventSynthesizer
    private let ax: AccessibilityEngine
    private let windows: WindowInspector
    private let cursor: CursorEngine
    private let dictation: DictationEngine
    private let clipboard: ClipboardHistory
    private let feedback: HapticsAndLEDs
    private let sounds: SoundEffects

    private var prev: ControllerSnapshot?
    private var latestRaw: ControllerSnapshot?

    /// Release barrier: buttons held across a modal/layer transition are completely swallowed
    /// until physically released so completing a Jump Hint combo or exiting Grid never leaks into Normal mode.
    private var suppressedButtons: ButtonMask = []

    // Modifier / Tap-vs-Hold tracking (guarded by explicit *PressActive flags)
    private var l1PressActive = false
    private var l1DownTime: TimeInterval = 0
    private var l1UsedAsModifier = false
    private var r1PressActive = false
    private var r1DownTime: TimeInterval = 0
    private var r1UsedAsModifier = false

    private var psPressActive = false
    private var psDownTime: TimeInterval = 0
    private var psHoldTriggered = false

    private var circlePressActive = false
    private var circleDownTime: TimeInterval = 0
    private var circleHoldTriggered = false
    private var circleChargeStage = 0
    private var circleStartedInTextInput = false
    private var circleDeleteRepeatTime: TimeInterval = 0
    private var lastCircleTapTime: TimeInterval = 0

    private var squarePressActive = false
    private var squareDownTime: TimeInterval = 0
    private var squareHoldTriggered = false

    private var l2SquarePressActive = false
    private var l2SquareDownTime: TimeInterval = 0
    private var l2SquareHoldTriggered = false

    private var l2CrossPressActive = false
    private var l2CrossDownTime: TimeInterval = 0
    private var l2CrossHoldTriggered = false

    private var l2CirclePressActive = false

    private var optionsPressActive = false
    private var optionsDownTime: TimeInterval = 0
    private var optionsHoldTriggered = false

    // Text Input Mode detection throttling
    private var lastTextInputPollTime: TimeInterval = 0
    private var suppressTextInputPollUntil: TimeInterval = 0

    private var lastCrossClickTime: TimeInterval = 0

    private var l1CirclePressActive = false
    private var l1QuitHoldStart: TimeInterval = 0
    private var l1QuitTriggered = false
    private var l1QuitChargeStage = 0

    // Stick flick latches (for L1 OS / R1 Media / L2 Zoom)
    private var l1RightStickLatched = false
    private var l1LeftStickLatched = false
    private var r1RightTrackLatched = false
    private var lastVolumeStepTime: TimeInterval = 0
    private var lastZoomStepTime: TimeInterval = 0
    private var lastL2DeleteRepeatTime: TimeInterval = 0
    private var currentSpaceIndex = 0

    // D-Pad repeat tracking
    private var dpadHoldDir: PSButtonSymbol? = nil
    private var dpadHoldStart: TimeInterval = 0
    private var dpadLastRepeat: TimeInterval = 0

    // Grid Mode stick stepping accumulator
    private var gridAccumX: Double = 0
    private var gridAccumY: Double = 0
    private var gridAnchorStartedOnThisCross = false

    // Touchpad 1:1 Desktop Map tracking
    private var touchStartCoord = CGPoint.zero
    private var touchStartTime: TimeInterval = 0
    private var touchDragged = false
    private var touchCancelled = false
    private var touchClickedDuringContact = false

    // R2 Dictation tracking
    private var r2DictationActive = false
    private var r2CancelledDuringHold = false

    // R3 Interactive Clipboard Screen Capture tracking (supports both Hold-Drag-Release ✕ AND Tap ✕ -> Move -> Tap ✕)
    private var isScreenCaptureActive = false
    private var screenCaptureAnchored = false
    private var screenCaptureAnchorPos = CGPoint.zero

    // Vimium finishing with R2
    private var pendingDictateAfterVimium = false

    init(
        appState: AppState,
        events: EventSynthesizer,
        ax: AccessibilityEngine,
        windows: WindowInspector,
        cursor: CursorEngine,
        dictation: DictationEngine,
        clipboard: ClipboardHistory,
        feedback: HapticsAndLEDs,
        sounds: SoundEffects
    ) {
        self.appState = appState
        self.events = events
        self.ax = ax
        self.windows = windows
        self.cursor = cursor
        self.dictation = dictation
        self.clipboard = clipboard
        self.feedback = feedback
        self.sounds = sounds
    }

    private func playWindowSwitchCue() {
        let style = appState.windowSwitchFeedback
        switch style {
        case .controllerTick:
            feedback.play(.controllerPaperTick)
        case .controllerPaper:
            feedback.play(.controllerPaperBrush)
        default:
            sounds.playWindowSwitch(style: style)
        }
    }

    func process(_ raw: ControllerSnapshot) {
        latestRaw = raw
        guard appState.enabled else {
            prev = raw
            return
        }

        // Release any barrier bits whose physical buttons have now been lifted
        let currentlyPressed = ButtonMask.pressed(in: raw)
        suppressedButtons = suppressedButtons.intersection(currentlyPressed)

        let s = applyingSuppression(to: raw, mask: suppressedButtons)
        let p = prev ?? s

        // 1. PS Button (works even in Couch Lock so user can wake!)
        handlePSButton(s, prev: p)

        if appState.mode == .couchLock {
            prev = applyingSuppression(to: raw, mask: suppressedButtons)
            return
        }

        // 2. DualSense Hardware Mic/Mute button (Hands-free Dictation Toggle)
        if edgeUp(s.muteButton, p.muteButton) {
            toggleHandsFreeDictation()
        }

        // 3. Touchpad 1:1 Desktop Map & Control Center Click (works from Normal mode)
        if appState.mode == .normal || appState.touchpadMapState.isActive {
            handleTouchpad(s, prev: p)
            if appState.touchpadMapState.isActive {
                prev = applyingSuppression(to: raw, mask: suppressedButtons)
                return
            }
        }

        // 4. Interactive Clipboard Screen Capture (R3)
        if isScreenCaptureActive {
            handleScreenCaptureMode(s, prev: p)
            prev = applyingSuppression(to: raw, mask: suppressedButtons)
            return
        }

        // 5. Route Modal Modes
        switch appState.mode {
        case .grid:
            handleGridMode(s, prev: p)
            prev = applyingSuppression(to: raw, mask: suppressedButtons)
            return
        case .vimiumHints:
            handleVimiumMode(s, prev: p)
            prev = applyingSuppression(to: raw, mask: suppressedButtons)
            return
        case .clipboardRing:
            handleClipboardRingMode(s, prev: p)
            prev = applyingSuppression(to: raw, mask: suppressedButtons)
            return
        case .normal, .touchpadMap:
            break
        case .couchLock:
            prev = applyingSuppression(to: raw, mask: suppressedButtons)
            return
        }

        // 5. Normal Mode + Stances (L1, R1, L2, R2)
        handleNormalMode(s, prev: p)
        prev = applyingSuppression(to: raw, mask: suppressedButtons)
    }

    private func swallowHeldButtons(only: ButtonMask? = nil, releaseMouseDrag: Bool = true) {
        if let raw = latestRaw {
            let pressed = ButtonMask.pressed(in: raw)
            if let only {
                suppressedButtons.formUnion(pressed.intersection(only))
            } else {
                suppressedButtons.formUnion(pressed)
            }
        }
        resetAllLayerPressStates(releaseMouseDrag: releaseMouseDrag)
    }

    private func resetAllLayerPressStates(releaseMouseDrag: Bool = true) {
        circlePressActive = false
        circleHoldTriggered = false
        circleChargeStage = 0
        squarePressActive = false
        squareHoldTriggered = false
        l1CirclePressActive = false
        l1QuitTriggered = false
        l1QuitChargeStage = 0
        l2SquarePressActive = false
        l2SquareHoldTriggered = false
        l2CrossPressActive = false
        l2CrossHoldTriggered = false
        l2CirclePressActive = false
        optionsPressActive = false
        optionsHoldTriggered = false
        dpadHoldDir = nil
        if releaseMouseDrag && events.isLeftMouseDown {
            events.leftMouseUp()
        }
    }

    private func applyingSuppression(to raw: ControllerSnapshot, mask: ButtonMask) -> ControllerSnapshot {
        guard !mask.isEmpty else { return raw }
        var copy = raw
        if mask.contains(.cross) { copy.cross = false }
        if mask.contains(.circle) { copy.circle = false }
        if mask.contains(.square) { copy.square = false }
        if mask.contains(.triangle) { copy.triangle = false }
        if mask.contains(.dpadUp) { copy.dpadUp = false }
        if mask.contains(.dpadDown) { copy.dpadDown = false }
        if mask.contains(.dpadLeft) { copy.dpadLeft = false }
        if mask.contains(.dpadRight) { copy.dpadRight = false }
        if mask.contains(.l1) { copy.l1 = false }
        if mask.contains(.r1) { copy.r1 = false }
        if mask.contains(.l3) { copy.l3 = false }
        if mask.contains(.r3) { copy.r3 = false }
        if mask.contains(.create) { copy.create = false }
        if mask.contains(.options) { copy.options = false }
        if mask.contains(.psButton) { copy.psButton = false }
        return copy
    }

    // MARK: - PS Button (Cheat Sheet & Couch Lock)

    private func handlePSButton(_ s: ControllerSnapshot, prev p: ControllerSnapshot) {
        if edgeUp(s.psButton, p.psButton) {
            psPressActive = true
            psDownTime = s.timestamp
            psHoldTriggered = false
        }
        if psPressActive && s.psButton && !psHoldTriggered {
            let held = s.timestamp - psDownTime
            if held >= 1.35 {
                psHoldTriggered = true
                psPressActive = false
                toggleCouchLock()
            }
        }
        if edgeDown(s.psButton, p.psButton) {
            let wasActive = psPressActive
            psPressActive = false
            if wasActive && !psHoldTriggered && appState.mode != .couchLock {
                appState.showCheatSheet.toggle()
                feedback.play(.microTick)
            }
        }
    }

    func toggleCouchLock() {
        isScreenCaptureActive = false
        screenCaptureAnchored = false
        swallowHeldButtons()
        if appState.mode == .couchLock {
            appState.mode = .normal
            feedback.setLightbar(.normal)
            feedback.applyDefaultTriggers()
            feedback.play(.couchLockToggle)
            appState.showToast(icon: "lock.open.fill", title: "PS5 OS Active", subtitle: "Controller unlocked")
        } else {
            if appState.dictationState.isListening { dictation.cancel() }
            if events.isCommandTabHeld { events.releaseAppSwitcher() }
            if events.isLeftMouseDown { events.leftMouseUp() }
            appState.touchpadMapState.isActive = false
            appState.showCheatSheet = false
            appState.mode = .couchLock
            appState.heldLayer = .none
            feedback.setLightbar(.couchLock)
            feedback.applyCouchLockTriggers()
            feedback.play(.couchLockToggle)
            appState.showToast(icon: "moon.zzz.fill", title: "Couch Lock Enabled", subtitle: "Hold PS to resume")
        }
    }

    // MARK: - Touchpad: 1:1 Desktop Window Map & Control Center Click

    private func handleTouchpad(_ s: ControllerSnapshot, prev p: ControllerSnapshot) {
        // Click without dragging -> Control Center!
        if edgeUp(s.touchpadClick, p.touchpadClick) && !touchDragged {
            touchClickedDuringContact = true
            appState.touchpadMapState.isActive = false
            appState.touchpadMapState.highlightedWindow = nil
            feedback.setLightbar(.normal)
            feedback.play(.confirm)
            events.openControlCenter()
            appState.showToast(icon: "switch.2", title: "Control Center", duration: 1.0)
            return
        }

        if edgeUp(s.touchpadTouched, p.touchpadTouched) {
            touchStartCoord = CGPoint(x: s.touchpadX, y: s.touchpadY)
            touchStartTime = s.timestamp
            touchDragged = false
            touchCancelled = false
            touchClickedDuringContact = s.touchpadClick
        }

        if s.touchpadTouched && !touchClickedDuringContact && !touchCancelled {
            let dist = hypot(s.touchpadX - touchStartCoord.x, s.touchpadY - touchStartCoord.y)
            if dist > 0.028 {
                touchDragged = true
            }

            if touchDragged || (s.timestamp - touchStartTime) > 0.11 {
                if !appState.touchpadMapState.isActive {
                    appState.touchpadMapState.isActive = true
                    feedback.setLightbar(.touchpadMap)
                }

                // Cancel highlight with ○
                if edgeUp(s.circle, p.circle) {
                    touchCancelled = true
                    appState.touchpadMapState.isActive = false
                    appState.touchpadMapState.highlightedWindow = nil
                    swallowHeldButtons()
                    feedback.setLightbar(.normal)
                    feedback.play(.cancel)
                    return
                }

                // Jump straight into 12x12 Glass Grid for the highlighted window with L3 or L1!
                if (edgeUp(s.l3, p.l3) || edgeUp(s.l1, p.l1)),
                   let targetWin = appState.touchpadMapState.highlightedWindow {
                    touchCancelled = true
                    appState.touchpadMapState.isActive = false
                    appState.touchpadMapState.highlightedWindow = nil
                    swallowHeldButtons()
                    enterGridMode(preselectedWindow: targetWin)
                    return
                }

                let desktop = WindowInspector.combinedDesktopCGRect()
                let cgPt = CGPoint(
                    x: desktop.minX + s.touchpadX * desktop.width,
                    y: desktop.minY + s.touchpadY * desktop.height
                )

                let prevID = appState.touchpadMapState.highlightedWindow?.id
                let hit = windows.window(atCGPoint: cgPt)

                appState.touchpadMapState.normalizedX = s.touchpadX
                appState.touchpadMapState.normalizedY = s.touchpadY
                appState.touchpadMapState.cursorScreenPoint = cgPt
                appState.touchpadMapState.highlightedWindow = hit

                if hit?.id != prevID && hit != nil {
                    playWindowSwitchCue()
                }
            }
        }

        if edgeDown(s.touchpadTouched, p.touchpadTouched) {
            if appState.touchpadMapState.isActive && !touchCancelled && !touchClickedDuringContact {
                if let win = appState.touchpadMapState.highlightedWindow {
                    ax.focusWindow(win)
                    playWindowSwitchCue()
                    appState.showToast(icon: "macwindow", title: win.ownerName, subtitle: win.title.isEmpty ? nil : win.title, duration: 1.1)
                }
            }
            appState.touchpadMapState.isActive = false
            appState.touchpadMapState.highlightedWindow = nil
            touchDragged = false
            touchCancelled = false
            touchClickedDuringContact = false
            if appState.mode == .normal {
                feedback.setLightbar(.normal)
            }
        }
    }

    // MARK: - Normal Mode & Stances

    private func handleNormalMode(_ s: ControllerSnapshot, prev p: ControllerSnapshot) {
        // L3 -> Toggle 12×12 Liquid-Glass Grid Mode
        if edgeUp(s.l3, p.l3) {
            enterGridMode(preselectedWindow: nil)
            return
        }

        // R3 -> Interactive Clipboard Screen Capture (crosshair drag -> clipboard!)
        if edgeUp(s.r3, p.r3) {
            startClipboardScreenCapture()
            return
        }

        // Track L1 Tap vs Hold
        if edgeUp(s.l1, p.l1) {
            l1PressActive = true
            l1DownTime = s.timestamp
            l1UsedAsModifier = false
            l1RightStickLatched = false
            l1LeftStickLatched = false
            l1CirclePressActive = false
            l1QuitTriggered = false
            l1QuitChargeStage = 0
        }
        if edgeDown(s.l1, p.l1) {
            let wasActive = l1PressActive
            l1PressActive = false
            if wasActive && !l1UsedAsModifier && (s.timestamp - l1DownTime) < 0.28 {
                events.spotlight()
                feedback.play(.microTick)
            }
        }

        // Track R1 Tap vs Hold
        if edgeUp(s.r1, p.r1) {
            r1PressActive = true
            r1DownTime = s.timestamp
            r1UsedAsModifier = false
            r1RightTrackLatched = false
        }
        if edgeDown(s.r1, p.r1) {
            let wasActive = r1PressActive
            r1PressActive = false
            if events.isCommandTabHeld {
                events.releaseAppSwitcher()
                playWindowSwitchCue()
            } else if wasActive && !r1UsedAsModifier && (s.timestamp - r1DownTime) < 0.28 {
                events.pingPongLastApp()
                playWindowSwitchCue()
            }
        }

        // Handle Two-Stage Adaptive Trigger R2 Dictation (unless L1/R1 held)
        handleR2Dictation(s, prev: p)
        if appState.dictationState.isListening {
            // While hands-free dictating, Options finishes & inserts, ○ cancels
            if appState.dictationState.isHandsFree {
                if edgeUp(s.options, p.options) {
                    swallowHeldButtons(only: .options)
                    dictation.finish(autoSend: false)
                } else if edgeUp(s.circle, p.circle) {
                    swallowHeldButtons(only: .circle)
                    dictation.cancel()
                }
            } else if edgeUp(s.circle, p.circle) {
                r2CancelledDuringHold = true
                swallowHeldButtons(only: .circle)
                dictation.cancel()
            }
            // Still allow cursor & scroll while dictating hands-free!
            if !appState.dictationState.isHandsFree {
                appState.heldLayer = .dictation
                return
            }
        }

        // Periodically detect whether macOS focus is inside a text input so Input Mode engages automatically!
        if s.timestamp >= suppressTextInputPollUntil && (s.timestamp - lastTextInputPollTime) >= 0.18 {
            lastTextInputPollTime = s.timestamp
            let inInput = ax.isFocusedElementTextInput()
            if inInput != appState.isInTextInput {
                appState.isInTextInput = inInput
                if appState.heldLayer == .none && !appState.dictationState.isListening {
                    feedback.setLightbar(inInput ? .textInput : .normal)
                }
            }
        }

        let l2Held = s.l2 > 0.25
        let nextLayer: HeldLayer = s.l1 ? .osLayer : (s.r1 ? .appFocus : (l2Held ? .editPrecision : .none))

        // Transitioning between stances (e.g. releasing L1/R1/L2 while still pressing a face/D-Pad button):
        // swallow held non-modifier buttons so nothing leaks across layers — EXCEPT keep an active ✕ mouse drag alive
        // when feathering L2 for fine-grained drag placement!
        if nextLayer != appState.heldLayer {
            let preserveDrag = events.isLeftMouseDown && (nextLayer == .editPrecision || appState.heldLayer == .editPrecision)
            if preserveDrag {
                var mask = ButtonMask.nonModifiers
                mask.remove(.cross)
                swallowHeldButtons(only: mask, releaseMouseDrag: false)
            } else {
                swallowHeldButtons(only: .nonModifiers)
            }
            appState.heldLayer = nextLayer
            if nextLayer == .none {
                if !appState.dictationState.isListening {
                    feedback.setLightbar(appState.isInTextInput ? .textInput : .normal)
                }
            } else {
                feedback.setLightbar(.layerShift)
            }
        }

        switch nextLayer {
        case .osLayer:
            handleL1Layer(s, prev: p)
        case .appFocus:
            handleR1Layer(s, prev: p)
        case .editPrecision:
            handleL2Layer(s, prev: p)
        case .none, .dictation:
            handleDefaultLayer(s, prev: p)
        }
    }

    // MARK: - Default Layer (No Modifiers)

    private func handleDefaultLayer(_ s: ControllerSnapshot, prev p: ControllerSnapshot) {
        // Left Stick: Magnetic cursor · Right Stick: Smooth analog scroll
        cursor.updateCursor(snapshot: s, precisionADS: false)
        cursor.updateScroll(snapshot: s)

        // D-Pad:
        //   • Text Input Mode: Arrow Keys (↑ ↓ ← →) to move the caret!
        //   • Normal Mode: ↑/↓ Tabs/Threads · ←/→ App Windows (Cmd+`)
        if let dir = dpadTriggeredDirection(s, prev: p) {
            if appState.isInTextInput {
                events.sendArrow(dir)
                feedback.play(.microTick)
            } else {
                let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                switch dir {
                case .up:
                    events.switchTab(next: false, frontmostBundleID: bundleID)
                    feedback.play(.microTick)
                case .down:
                    events.switchTab(next: true, frontmostBundleID: bundleID)
                    feedback.play(.microTick)
                case .left:
                    events.switchAppWindow(forward: false)
                    playWindowSwitchCue()
                case .right:
                    events.switchAppWindow(forward: true)
                    playWindowSwitchCue()
                default: break
                }
            }
        }

        // ✕ Cross: Zero-latency Left Click & Hold-to-Drag (double-tap = double-click)
        if edgeUp(s.cross, p.cross) {
            let isDouble = (s.timestamp - lastCrossClickTime) < 0.32
            lastCrossClickTime = s.timestamp
            events.leftMouseDown(clickCount: isDouble ? 2 : 1)
            feedback.play(.microTick)
        }
        if edgeDown(s.cross, p.cross) && events.isLeftMouseDown {
            events.leftMouseUp()
            // Re-check text input focus right after a click so Input Mode turns on/off immediately
            lastTextInputPollTime = 0
        }

        // ○ Circle:
        //   • Inside a text input: Tap = Delete / Backspace (⌫) · Hold = Rapid Delete Word (⌥⌫)
        //   • Outside a text input: Tap = Esc · Double-Tap = Back (⌘[) · Hold = Close Tab (⌘W)
        if edgeUp(s.circle, p.circle) {
            circlePressActive = true
            circleDownTime = s.timestamp
            circleHoldTriggered = false
            circleChargeStage = 0
            circleStartedInTextInput = appState.isInTextInput || ax.isFocusedElementTextInput()
            circleDeleteRepeatTime = s.timestamp + 0.26
        }
        if circlePressActive && s.circle {
            let held = s.timestamp - circleDownTime
            if circleStartedInTextInput {
                if held >= 0.26 && s.timestamp >= circleDeleteRepeatTime {
                    circleHoldTriggered = true
                    events.deleteLastWord()
                    circleDeleteRepeatTime = s.timestamp + 0.125
                    feedback.play(.microTick)
                }
            } else if !circleHoldTriggered {
                if held >= 0.22 && circleChargeStage == 0 {
                    circleChargeStage = 1
                    feedback.play(.chargeTick(0.35))
                } else if held >= 0.36 && circleChargeStage == 1 {
                    circleChargeStage = 2
                    feedback.play(.chargeTick(0.70))
                } else if held >= 0.50 {
                    circleHoldTriggered = true
                    events.closeTab()
                    feedback.play(.confirm)
                    appState.showToast(icon: "xmark.square", title: "Closed Tab", duration: 0.9)
                }
            }
        }
        if edgeDown(s.circle, p.circle) {
            let wasActive = circlePressActive
            circlePressActive = false
            if wasActive && !circleHoldTriggered {
                if circleStartedInTextInput {
                    events.backspace()
                    feedback.play(.microTick)
                } else if dictation.canUndoRecentDictation() {
                    dictation.undoRecentDictation()
                } else if (s.timestamp - lastCircleTapTime) < 0.34 {
                    lastCircleTapTime = 0
                    events.backNavigation()
                    feedback.play(.microTick)
                } else {
                    lastCircleTapTime = s.timestamp
                    events.sendEscape()
                    feedback.play(.microTick)
                }
            }
        }

        // □ Square: Tap = Right-Click · Hold = Visual Clipboard Ring
        if edgeUp(s.square, p.square) {
            squarePressActive = true
            squareDownTime = s.timestamp
            squareHoldTriggered = false
        }
        if squarePressActive && s.square && !squareHoldTriggered && (s.timestamp - squareDownTime) >= 0.34 {
            squareHoldTriggered = true
            squarePressActive = false
            enterClipboardRingMode()
            return
        }
        if edgeDown(s.square, p.square) {
            let wasActive = squarePressActive
            squarePressActive = false
            if wasActive && !squareHoldTriggered {
                events.rightClick()
                feedback.play(.microTick)
            }
        }

        // △ Triangle: Quick Jump Mode!
        if edgeUp(s.triangle, p.triangle) {
            enterVimiumMode()
            return
        }

        // Create: Toggle Text Input Focus (when in Input Mode -> Blur/Exit cleanly; otherwise -> Warp into main text input!)
        if edgeUp(s.create, p.create) {
            if appState.isInTextInput {
                blurActiveTextInput(at: s.timestamp)
            } else {
                let result = ax.warpToPrimaryTextInput()
                if result.found {
                    appState.isInTextInput = true
                    lastTextInputPollTime = s.timestamp
                    feedback.setLightbar(.textInput)
                    feedback.play(.confirm)
                    appState.showToast(icon: "text.cursor", title: "Focused Input", subtitle: result.label, duration: 1.0)
                } else {
                    feedback.play(.cancel)
                    appState.showToast(icon: "text.cursor", title: "No Text Input Found", duration: 1.1)
                }
            }
        }

        // Options:
        //   • Inside Text Input Mode: Tap = Return/Send · Hold (0.36s) = Blur / Exit Input Mode (without sending!)
        //   • Outside Text Input Mode: Tap = Return / Enter
        if appState.isInTextInput {
            if edgeUp(s.options, p.options) {
                optionsPressActive = true
                optionsDownTime = s.timestamp
                optionsHoldTriggered = false
            }
            if optionsPressActive && s.options && !optionsHoldTriggered && (s.timestamp - optionsDownTime) >= 0.36 {
                optionsHoldTriggered = true
                optionsPressActive = false
                blurActiveTextInput(at: s.timestamp)
            }
            if edgeDown(s.options, p.options) {
                let wasActive = optionsPressActive
                optionsPressActive = false
                if wasActive && !optionsHoldTriggered {
                    events.sendReturn()
                    feedback.play(.microTick)
                }
            }
        } else if edgeUp(s.options, p.options) {
            events.sendReturn()
            feedback.play(.microTick)
        }
    }

    private func blurActiveTextInput(at timestamp: TimeInterval) {
        _ = ax.blurFocusedTextInput()
        appState.isInTextInput = false
        suppressTextInputPollUntil = timestamp + 0.55
        feedback.setLightbar(.normal)
        feedback.play(.cancel)
        appState.showToast(icon: "escape", title: "Exited Input Mode", duration: 0.9)
    }

    // MARK: - L1 Layer (OS & Window Management)

    private func handleL1Layer(_ s: ControllerSnapshot, prev p: ControllerSnapshot) {
        // Right Stick Flicks: Up = Mission Control, Down = App Exposé, Left/Right = Spaces
        let rx = Double(s.rightX)
        let ry = Double(s.rightY)
        let rMag = hypot(rx, ry)
        if rMag < 0.25 {
            l1RightStickLatched = false
        } else if rMag > 0.65 && !l1RightStickLatched {
            l1RightStickLatched = true
            l1UsedAsModifier = true
            if abs(ry) >= abs(rx) {
                if ry > 0 {
                    events.openMissionControl()
                    feedback.play(.confirm)
                } else {
                    events.openAppExpose()
                    feedback.play(.microTick)
                }
            } else {
                let goingRight = rx > 0
                events.switchSpace(right: goingRight)
                currentSpaceIndex = max(0, min(3, currentSpaceIndex + (goingRight ? 1 : -1)))
                feedback.setPlayerLED(spaceIndex: currentSpaceIndex)
                feedback.play(goingRight ? .spaceRight : .spaceLeft)
            }
        }

        // Left Stick Flicks: 1-flick quick snaps (Left Half, Right Half, Maximize, Center 75%)
        let lx = Double(s.leftX)
        let ly = Double(s.leftY)
        let lMag = hypot(lx, ly)
        if lMag < 0.25 {
            l1LeftStickLatched = false
        } else if lMag > 0.68 && !l1LeftStickLatched {
            l1LeftStickLatched = true
            l1UsedAsModifier = true
            let gap = CGFloat(appState.gridGapPixels)
            if abs(lx) >= abs(ly) {
                ax.quickSnapFrontmostWindow(lx < 0 ? .leftHalf : .rightHalf, gap: gap)
                feedback.play(.confirm)
                appState.showToast(icon: "rectangle.split.2x1", title: lx < 0 ? "Snapped Left Half" : "Snapped Right Half", duration: 0.9)
            } else {
                ax.quickSnapFrontmostWindow(ly > 0 ? .maximize : .center75, gap: gap)
                feedback.play(.confirm)
                appState.showToast(icon: "macwindow", title: ly > 0 ? "Maximized Window" : "Centered 75%", duration: 0.9)
            }
        }

        // Inside Text Input Mode: L1 + D-Pad jumps by word (←/→ = ⌥←/→) or line start/end (↑/↓ = ⌘←/→)!
        if appState.isInTextInput, let dir = dpadTriggeredDirection(s, prev: p) {
            l1UsedAsModifier = true
            switch dir {
            case .left: events.sendArrow(.left, flags: .maskAlternate)
            case .right: events.sendArrow(.right, flags: .maskAlternate)
            case .up: events.sendArrow(.left, flags: .maskCommand)
            case .down: events.sendArrow(.right, flags: .maskCommand)
            default: break
            }
            feedback.play(.microTick)
        }

        // Face buttons under L1
        if edgeUp(s.cross, p.cross) {
            l1UsedAsModifier = true
            ax.toggleMaximizeFrontmostWindow()
            feedback.play(.confirm)
        }
        if edgeUp(s.square, p.square) {
            l1UsedAsModifier = true
            events.minimizeWindow()
            feedback.play(.microTick)
        }
        if edgeUp(s.triangle, p.triangle) {
            l1UsedAsModifier = true
            events.newTab()
            feedback.play(.microTick)
        }

        // L1 + ○: Tap = Close Tab (Cmd+W) · Hold 0.75s = Quit App (Cmd+Q) with haptic ramp!
        if edgeUp(s.circle, p.circle) {
            l1UsedAsModifier = true
            l1CirclePressActive = true
            l1QuitHoldStart = s.timestamp
            l1QuitTriggered = false
            l1QuitChargeStage = 0
        }
        if l1CirclePressActive && s.circle && !l1QuitTriggered {
            let held = s.timestamp - l1QuitHoldStart
            if held >= 0.25 && l1QuitChargeStage == 0 {
                l1QuitChargeStage = 1
                feedback.play(.chargeTick(0.4))
            } else if held >= 0.50 && l1QuitChargeStage == 1 {
                l1QuitChargeStage = 2
                feedback.play(.chargeTick(0.8))
            } else if held >= 0.75 {
                l1QuitTriggered = true
                l1CirclePressActive = false
                events.quitApp()
                feedback.play(.stageTwoClick)
                appState.showToast(icon: "power", title: "Quit App (⌘Q)", duration: 1.0)
            }
        }
        if edgeDown(s.circle, p.circle) {
            let wasActive = l1CirclePressActive
            l1CirclePressActive = false
            if wasActive && !l1QuitTriggered {
                events.closeTab()
                feedback.play(.microTick)
            }
        }
    }

    // MARK: - R1 Layer (App Switcher, Focus Cycling, Media & Volume)

    private func handleR1Layer(_ s: ControllerSnapshot, prev p: ControllerSnapshot) {
        if let dir = dpadTriggeredDirection(s, prev: p) {
            r1UsedAsModifier = true
            switch dir {
            case .left:
                events.stepAppSwitcher(forward: false)
                playWindowSwitchCue()
            case .right:
                events.stepAppSwitcher(forward: true)
                playWindowSwitchCue()
            case .up:
                events.sendTab(reverse: true)
                feedback.play(.microTick)
            case .down:
                events.sendTab(reverse: false)
                feedback.play(.microTick)
            default: break
            }
        }

        // Right Stick Up/Down = System Volume · Left/Right = Prev/Next Track
        if abs(s.rightY) > 0.50 && (s.timestamp - lastVolumeStepTime) > 0.13 {
            r1UsedAsModifier = true
            lastVolumeStepTime = s.timestamp
            if s.rightY > 0 { events.volumeUp() } else { events.volumeDown() }
            feedback.play(.microTick)
        }
        if abs(s.rightX) < 0.25 {
            r1RightTrackLatched = false
        } else if abs(s.rightX) > 0.70 && !r1RightTrackLatched {
            r1RightTrackLatched = true
            r1UsedAsModifier = true
            if s.rightX > 0 { events.nextTrack() } else { events.prevTrack() }
            feedback.play(.microTick)
        }

        // Face buttons under R1
        if edgeUp(s.cross, p.cross) {
            r1UsedAsModifier = true
            events.playPause()
            feedback.play(.microTick)
        }
        if edgeUp(s.square, p.square) {
            r1UsedAsModifier = true
            events.reloadPage()
            feedback.play(.microTick)
        }
        if edgeUp(s.triangle, p.triangle) {
            r1UsedAsModifier = true
            events.commandPalette()
            feedback.play(.microTick)
        }
        if edgeUp(s.circle, p.circle) {
            r1UsedAsModifier = true
            events.reopenClosedTab()
            feedback.play(.microTick)
        }
    }

    // MARK: - L2 Layer (Gyro Precision Aim + Text Surgery + Zoom)

    private func handleL2Layer(_ s: ControllerSnapshot, prev p: ControllerSnapshot) {
        // Gyro Precision ADS Slow-Mo Cursor!
        cursor.updateCursor(snapshot: s, precisionADS: true)

        // L2 + Right Stick Up/Down = Zoom In / Out (Cmd+ / Cmd-)
        if abs(s.rightY) > 0.55 && (s.timestamp - lastZoomStepTime) > 0.22 {
            lastZoomStepTime = s.timestamp
            if s.rightY > 0 { events.zoomIn() } else { events.zoomOut() }
            feedback.play(.microTick)
        }

        // L2 + D-Pad:
        //   • Inside Text Input Mode: Shift + Arrow Keys (select text!) — feels just like holding Shift!
        //   • Outside Text Input Mode: Plain Arrow Keys (menus/lists)
        if let dir = dpadTriggeredDirection(s, prev: p) {
            if appState.isInTextInput {
                events.sendArrow(dir, flags: .maskShift)
            } else {
                events.sendArrow(dir)
            }
            feedback.play(.microTick)
        }

        // L2 + □: Copy (tap) / Cut (hold 0.42s)
        if edgeUp(s.square, p.square) {
            l2SquarePressActive = true
            l2SquareDownTime = s.timestamp
            l2SquareHoldTriggered = false
        }
        if l2SquarePressActive && s.square && !l2SquareHoldTriggered && (s.timestamp - l2SquareDownTime) >= 0.42 {
            l2SquareHoldTriggered = true
            l2SquarePressActive = false
            events.cut()
            feedback.play(.confirm)
            appState.showToast(icon: "scissors", title: "Cut", duration: 0.8)
        }
        if edgeDown(s.square, p.square) {
            let wasActive = l2SquarePressActive
            l2SquarePressActive = false
            if wasActive && !l2SquareHoldTriggered {
                events.copy()
                feedback.play(.microTick)
                appState.showToast(icon: "doc.on.doc", title: "Copied", duration: 0.8)
            }
        }

        // L2 + △: Paste
        if edgeUp(s.triangle, p.triangle) {
            events.paste()
            feedback.play(.microTick)
        }

        // If user is mid-drag (holding ✕ from Default layer) and feathered L2 for surgical drag precision,
        // keep dragging cleanly and finish the drag on ✕ release instead of triggering Undo/Select All!
        if events.isLeftMouseDown {
            if edgeDown(s.cross, p.cross) {
                events.leftMouseUp()
            }
        } else {
            // L2 + ✕: Undo (tap) / Select All (hold 0.42s)
            if edgeUp(s.cross, p.cross) {
                l2CrossPressActive = true
                l2CrossDownTime = s.timestamp
                l2CrossHoldTriggered = false
            }
            if l2CrossPressActive && s.cross && !l2CrossHoldTriggered && (s.timestamp - l2CrossDownTime) >= 0.42 {
                l2CrossHoldTriggered = true
                l2CrossPressActive = false
                events.selectAll()
                feedback.play(.confirm)
                appState.showToast(icon: "selection.pin.in.out", title: "Selected All", duration: 0.8)
            }
            if edgeDown(s.cross, p.cross) {
                let wasActive = l2CrossPressActive
                l2CrossPressActive = false
                if wasActive && !l2CrossHoldTriggered {
                    events.undo()
                    feedback.play(.microTick)
                }
            }
        }

        // L2 + ○: Delete Last Word (tap + repeat while held!)
        if edgeUp(s.circle, p.circle) {
            l2CirclePressActive = true
            events.deleteLastWord()
            lastL2DeleteRepeatTime = s.timestamp + 0.26
            feedback.play(.microTick)
        } else if l2CirclePressActive && s.circle && s.timestamp >= lastL2DeleteRepeatTime {
            events.deleteLastWord()
            lastL2DeleteRepeatTime = s.timestamp + 0.13
            feedback.play(.microTick)
        } else if !s.circle {
            l2CirclePressActive = false
        }

        // L2 + Options: Shift+Return (Newline without sending!)
        if edgeUp(s.options, p.options) {
            events.sendReturn(shift: true)
            feedback.play(.microTick)
        }

        // L2 + Create: Clear entire input (Cmd+A then Delete)
        if edgeUp(s.create, p.create) {
            events.clearInput()
            feedback.play(.confirm)
            appState.showToast(icon: "trash", title: "Cleared Input", duration: 0.9)
        }
    }

    // MARK: - R2 Two-Stage Adaptive Trigger Dictation

    private func handleR2Dictation(_ s: ControllerSnapshot, prev p: ControllerSnapshot) {
        if appState.dictationState.isHandsFree { return }

        if s.r2 < 0.12 {
            r2CancelledDuringHold = false
        }

        guard !s.l1 && !s.r1 && s.l2 < 0.25 else { return }

        // Stage 1 Start: Soft pull R2 past 0.24
        if !r2DictationActive && !r2CancelledDuringHold && s.r2 >= 0.24 && p.r2 < 0.24 {
            r2DictationActive = true
            dictation.start(handsFree: false)
        }

        // Stage 2 Arm: Squeeze R2 past physical weapon click detent (~0.84)
        if r2DictationActive && appState.dictationState.isListening {
            let armed = s.r2 >= 0.84
            dictation.updateStageTwoArmed(armed, progress: Double(s.r2))
        }

        // Release R2: Finish as Draft (soft) or Auto-Send (if Stage 2 armed!)
        if r2DictationActive && s.r2 < 0.14 {
            r2DictationActive = false
            if !r2CancelledDuringHold {
                dictation.finish(autoSend: appState.dictationState.willAutoSend)
            }
        }
    }

    func toggleHandsFreeDictation() {
        if appState.dictationState.isListening {
            dictation.finish(autoSend: false)
        } else {
            dictation.start(handsFree: true)
        }
    }

    // MARK: - R3 Interactive Clipboard Screen Capture

    private func startClipboardScreenCapture() {
        swallowHeldButtons()
        isScreenCaptureActive = true
        screenCaptureAnchored = false
        screenCaptureAnchorPos = .zero
        feedback.setLightbar(.gridMode)
        feedback.play(.anchorThock)
        appState.showToast(
            icon: "camera.viewfinder",
            title: "Screen Capture → Clipboard",
            subtitle: "✕ start & ✕ capture (or hold-drag ✕) · L2 fine aim · ○ cancel",
            duration: 2.2
        )

        events.captureRegionToClipboard { [weak self] success in
            guard let self else { return }
            let wasActive = self.isScreenCaptureActive
            self.isScreenCaptureActive = false
            self.screenCaptureAnchored = false
            if self.events.isLeftMouseDown {
                self.events.leftMouseUp()
            }
            if self.appState.mode == .normal {
                self.feedback.setLightbar(.normal)
            }
            if wasActive && success {
                self.feedback.play(.confirm)
                self.feedback.pulseLightbar(.successPulse, duration: 0.4)
                self.appState.showToast(
                    icon: "doc.on.clipboard.fill",
                    title: "Screenshot Copied!",
                    subtitle: "Paste with L2 + △ (or Hold □ for Clipboard Ring)",
                    duration: 2.0
                )
            }
        }
    }

    private func handleScreenCaptureMode(_ s: ControllerSnapshot, prev p: ControllerSnapshot) {
        // Move crosshair smoothly with Left Stick + optional L2 fine precision (magnetism off for exact pixel framing)
        cursor.updateCursor(snapshot: s, precisionADS: s.l2 > 0.15, disableMagnetism: true)

        // Cancel with ○ or R3
        if edgeUp(s.circle, p.circle) || edgeUp(s.r3, p.r3) {
            isScreenCaptureActive = false
            screenCaptureAnchored = false
            swallowHeldButtons()
            if events.isLeftMouseDown {
                events.leftMouseUp()
            }
            events.sendEscape()
            feedback.setLightbar(.normal)
            feedback.play(.cancel)
            return
        }

        // ✕ Cross: supports BOTH Two-Tap (✕ start -> move -> ✕ capture) AND Hold-Drag-Release ✕!
        if edgeUp(s.cross, p.cross) {
            if !screenCaptureAnchored {
                screenCaptureAnchored = true
                screenCaptureAnchorPos = events.currentCursorLocation
                events.leftMouseDown(clickCount: 1)
                feedback.play(.anchorThock)
            } else {
                // Second tap finishes drag & captures to clipboard!
                screenCaptureAnchored = false
                swallowHeldButtons(only: .cross, releaseMouseDrag: false)
                events.leftMouseUp()
            }
        } else if edgeDown(s.cross, p.cross) && screenCaptureAnchored {
            let nowPos = events.currentCursorLocation
            let draggedDist = hypot(nowPos.x - screenCaptureAnchorPos.x, nowPos.y - screenCaptureAnchorPos.y)
            if draggedDist > 12 {
                // User held ✕ and dragged across a region -> release immediately captures!
                screenCaptureAnchored = false
                events.leftMouseUp()
            }
            // Otherwise (<12px): keep leftMouseDown latched so user can drag freely and tap ✕ again to capture!
        }
    }

    // MARK: - 12×12 Liquid-Glass Grid Mode (L3)

    func enterGridMode(preselectedWindow: WindowDescriptor?) {
        let allWins = windows.visibleWindows()
        let chosen = preselectedWindow ?? allWins.first
        let screenIdx = windows.screenIndex(for: chosen)
        let screens = NSScreen.screens
        let activeScreen = screens.indices.contains(screenIdx) ? screens[screenIdx] : (NSScreen.main ?? screens.first)

        // Place initial focus near the target window's current top-left grid cell
        var startFocus = GridCoord(col: 0, row: 0)
        if let chosen, let activeScreen {
            let vis = WindowInspector.cgRect(for: activeScreen, visibleOnly: true)
            let relX = (chosen.cgFrame.minX - vis.minX) / max(1, vis.width)
            let relY = (chosen.cgFrame.minY - vis.minY) / max(1, vis.height)
            startFocus = GridCoord(
                col: Int(floor(relX * 12.0)),
                row: Int(floor(relY * 12.0))
            ).clamped()
        }

        let neighbors = allWins.filter { $0.id != chosen?.id }
        let selectedIdx = allWins.firstIndex(where: { $0.id == chosen?.id }) ?? 0

        appState.gridState = GridState(
            screenIndex: screenIdx,
            focus: startFocus,
            anchor: nil,
            isHoldingCross: false,
            targetWindow: chosen,
            targetWindowGridRect: nil,
            neighborWindows: neighbors,
            availableWindows: allWins,
            selectedWindowIdx: selectedIdx
        )

        gridAccumX = 0
        gridAccumY = 0
        gridAnchorStartedOnThisCross = false
        swallowHeldButtons()
        appState.mode = .grid
        appState.heldLayer = .none
        feedback.setLightbar(.gridMode)
        feedback.applyGridModeTriggers()
        feedback.play(.anchorThock)
    }

    private func exitGridMode() {
        swallowHeldButtons()
        appState.mode = .normal
        feedback.setLightbar(.normal)
        feedback.applyDefaultTriggers()
    }

    private func handleGridMode(_ s: ControllerSnapshot, prev p: ControllerSnapshot) {
        // L3 again exits Grid Mode
        if edgeUp(s.l3, p.l3) {
            exitGridMode()
            feedback.play(.cancel)
            return
        }

        // ○ Circle: Clear anchor if anchored, otherwise exit Grid Mode
        if edgeUp(s.circle, p.circle) {
            if appState.gridState.anchor != nil {
                appState.gridState.anchor = nil
                feedback.play(.cancel)
            } else {
                exitGridMode()
                feedback.play(.cancel)
            }
            return
        }

        // D-Pad 1-cell stepping
        if let dir = dpadTriggeredDirection(s, prev: p) {
            switch dir {
            case .left: stepGrid(dc: -1, dr: 0)
            case .right: stepGrid(dc: 1, dr: 0)
            case .up: stepGrid(dc: 0, dr: -1)
            case .down: stepGrid(dc: 0, dr: 1)
            default: break
            }
        }

        // Left Stick smooth cell-by-cell glide
        let lx = Double(s.leftX)
        let ly = Double(s.leftY)
        if abs(lx) > 0.22 {
            let speed = (abs(lx) - 0.22) / 0.78
            gridAccumX += (lx > 0 ? 1 : -1) * (4.5 + pow(speed, 1.6) * 20.0) * s.dt
        } else {
            gridAccumX = 0
        }
        if abs(ly) > 0.22 {
            let speed = (abs(ly) - 0.22) / 0.78
            gridAccumY += (ly > 0 ? -1 : 1) * (4.5 + pow(speed, 1.6) * 20.0) * s.dt
        } else {
            gridAccumY = 0
        }

        while gridAccumX >= 1.0 { gridAccumX -= 1.0; stepGrid(dc: 1, dr: 0) }
        while gridAccumX <= -1.0 { gridAccumX += 1.0; stepGrid(dc: -1, dr: 0) }
        while gridAccumY >= 1.0 { gridAccumY -= 1.0; stepGrid(dc: 0, dr: 1) }
        while gridAccumY <= -1.0 { gridAccumY += 1.0; stepGrid(dc: 0, dr: -1) }

        // ✕ Cross: Two-tap Anchor -> Finish OR Hold-Drag-Release!
        if edgeUp(s.cross, p.cross) {
            if appState.gridState.anchor == nil {
                appState.gridState.anchor = appState.gridState.focus
                appState.gridState.isHoldingCross = true
                gridAnchorStartedOnThisCross = true
                feedback.play(.anchorThock)
            } else {
                // Second tap commits!
                commitGridSelection()
                return
            }
        }
        if edgeDown(s.cross, p.cross) {
            appState.gridState.isHoldingCross = false
            if gridAnchorStartedOnThisCross {
                gridAnchorStartedOnThisCross = false
                if let anchor = appState.gridState.anchor, anchor != appState.gridState.focus {
                    // User held ✕ and dragged to a finishing square -> commit immediately!
                    commitGridSelection()
                    return
                }
            }
        }

        // □ Square: Full Height / Full Width stretch toggle
        if edgeUp(s.square, p.square) {
            let sel = appState.gridState.activeSelection
            if sel.rows < 12 {
                appState.gridState.anchor = GridCoord(col: sel.minCol, row: 0)
                appState.gridState.focus = GridCoord(col: sel.maxCol, row: 11)
            } else {
                appState.gridState.anchor = GridCoord(col: 0, row: sel.minRow)
                appState.gridState.focus = GridCoord(col: 11, row: sel.maxRow)
            }
            feedback.play(.majorTick)
        }

        // △ Triangle: Auto-Fill Largest Empty Gap around focus!
        if edgeUp(s.triangle, p.triangle) {
            autoFillGridGap()
            feedback.play(.anchorThock)
        }

        // R1: Batch Tile — cycle to next window without leaving Grid Mode!
        if edgeUp(s.r1, p.r1) {
            let count = appState.gridState.availableWindows.count
            if count > 1 {
                let nextIdx = (appState.gridState.selectedWindowIdx + 1) % count
                let nextWin = appState.gridState.availableWindows[nextIdx]
                appState.gridState.selectedWindowIdx = nextIdx
                appState.gridState.targetWindow = nextWin
                appState.gridState.neighborWindows = appState.gridState.availableWindows.filter { $0.id != nextWin.id }
                appState.gridState.anchor = nil
                feedback.play(.microTick)
            }
        }
    }

    private func stepGrid(dc: Int, dr: Int) {
        let cur = appState.gridState.focus
        var nextCol = cur.col + dc
        let nextRow = max(0, min(11, cur.row + dr))

        // Multi-monitor horizontal hop when pushing past col 0 or col 11
        let screens = NSScreen.screens
        if screens.count > 1 && (nextCol < 0 || nextCol > 11) {
            let sorted = screens.enumerated().sorted { $0.element.frame.minX < $1.element.frame.minX }
            if let pos = sorted.firstIndex(where: { $0.offset == appState.gridState.screenIndex }) {
                let targetPos = pos + (nextCol < 0 ? -1 : 1)
                if sorted.indices.contains(targetPos) {
                    appState.gridState.screenIndex = sorted[targetPos].offset
                    appState.gridState.anchor = nil
                    appState.gridState.focus = GridCoord(col: nextCol < 0 ? 11 : 0, row: nextRow)
                    feedback.play(nextCol < 0 ? .spaceLeft : .spaceRight)
                    return
                }
            }
        }

        nextCol = max(0, min(11, nextCol))
        let next = GridCoord(col: nextCol, row: nextRow)
        guard next != cur else { return }

        // Stronger haptic bump when crossing thirds/halves (4, 6, 8 boundaries)!
        let majorBoundaries = [(3, 4), (4, 3), (5, 6), (6, 5), (7, 8), (8, 7)]
        let crossedMajor = majorBoundaries.contains(where: { ($0.0 == cur.col && $0.1 == next.col) || ($0.0 == cur.row && $0.1 == next.row) })

        appState.gridState.focus = next
        feedback.play(crossedMajor ? .majorTick : .microTick)
    }

    private func commitGridSelection() {
        let gs = appState.gridState
        let sel = gs.activeSelection
        let screens = NSScreen.screens
        let idx = max(0, min(screens.count - 1, gs.screenIndex))
        guard screens.indices.contains(idx) else {
            exitGridMode()
            return
        }

        let visCG = WindowInspector.cgRect(for: screens[idx], visibleOnly: true)
        let gap = CGFloat(appState.gridGapPixels)
        let innerW = visCG.width - gap * 2
        let innerH = visCG.height - gap * 2
        let cellW = innerW / 12.0
        let cellH = innerH / 12.0

        let rawX = visCG.minX + gap + CGFloat(sel.minCol) * cellW
        let rawY = visCG.minY + gap + CGFloat(sel.minRow) * cellH
        let rawW = CGFloat(sel.cols) * cellW
        let rawH = CGFloat(sel.rows) * cellH

        // Apply half-gap inner padding on non-outer edges so side-by-side windows have clean separation
        let padL: CGFloat = sel.minCol > 0 ? gap * 0.5 : 0
        let padR: CGFloat = sel.maxCol < 11 ? gap * 0.5 : 0
        let padT: CGFloat = sel.minRow > 0 ? gap * 0.5 : 0
        let padB: CGFloat = sel.maxRow < 11 ? gap * 0.5 : 0

        let finalRect = CGRect(
            x: rawX + padL,
            y: rawY + padT,
            width: max(120, rawW - padL - padR),
            height: max(100, rawH - padT - padB)
        )

        ax.setWindowFrame(finalRect, for: gs.targetWindow)
        exitGridMode()
        feedback.play(.confirm)
        feedback.pulseLightbar(.successPulse, duration: 0.4)
        appState.showToast(
            icon: "square.grid.3x3.fill",
            title: gs.targetWindow?.ownerName ?? "Window Snapped",
            subtitle: sel.friendlyLabel,
            duration: 1.3
        )
    }

    private func autoFillGridGap() {
        let gs = appState.gridState
        let screens = NSScreen.screens
        let idx = max(0, min(screens.count - 1, gs.screenIndex))
        guard screens.indices.contains(idx) else { return }

        let visCG = WindowInspector.cgRect(for: screens[idx], visibleOnly: true)
        var occupied = Array(repeating: Array(repeating: false, count: 12), count: 12)

        for win in gs.neighborWindows.prefix(6) {
            let inter = win.cgFrame.intersection(visCG)
            if inter.isNull || inter.width < 40 || inter.height < 40 { continue }
            for r in 0..<12 {
                for c in 0..<12 {
                    let cellCenter = CGPoint(
                        x: visCG.minX + (CGFloat(c) + 0.5) * (visCG.width / 12.0),
                        y: visCG.minY + (CGFloat(r) + 0.5) * (visCG.height / 12.0)
                    )
                    if inter.contains(cellCenter) {
                        occupied[r][c] = true
                    }
                }
            }
        }

        let f = gs.focus
        var minC = f.col, maxC = f.col
        while minC > 0 && !occupied[f.row][minC - 1] { minC -= 1 }
        while maxC < 11 && !occupied[f.row][maxC + 1] { maxC += 1 }

        var minR = f.row, maxR = f.row
        while minR > 0 && (minC...maxC).allSatisfy({ !occupied[minR - 1][$0] }) { minR -= 1 }
        while maxR < 11 && (minC...maxC).allSatisfy({ !occupied[maxR + 1][$0] }) { maxR += 1 }

        appState.gridState.anchor = GridCoord(col: minC, row: minR)
        appState.gridState.focus = GridCoord(col: maxC, row: maxR)
    }

    // MARK: - △ PS5-Vimium Hint Mode

    private func enterVimiumMode() {
        guard ax.isTrusted else {
            feedback.play(.cancel)
            appState.showToast(
                icon: "exclamationmark.shield",
                title: "Accessibility Required",
                subtitle: "Enable PS5 OS in Privacy → Accessibility",
                duration: 2.2
            )
            return
        }

        if let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            _ = ax.ensureElectronAccessibilityEnabled(for: frontPID)
        }

        let targets = ax.scanVimiumTargets()
        if targets.count > 4 {
            presentVimiumTargets(targets)
            return
        }

        // First-time AX activation in Electron/Chromium (e.g. T3 Code) builds its DOM AX tree asynchronously (~180ms)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, self.appState.mode == .normal else { return }
            let retried = self.ax.scanVimiumTargets()
            self.presentVimiumTargets(retried.isEmpty ? targets : retried)
        }
    }

    private func presentVimiumTargets(_ targets: [VimiumTarget]) {
        guard !targets.isEmpty else {
            feedback.play(.cancel)
            appState.showToast(
                icon: "scope",
                title: "No Clickable Targets Found",
                subtitle: "Try clicking the window once or check Accessibility",
                duration: 1.6
            )
            return
        }

        let center = targets[0].cgFrame.origin
        let screen = windows.screen(containingCGPoint: center)
        swallowHeldButtons()
        appState.vimiumState = VimiumState(targets: targets, firstInput: nil, screen: screen)
        appState.mode = .vimiumHints
        feedback.setLightbar(.vimiumHints)
        feedback.play(.microTick)
    }

    private func exitVimiumMode() {
        swallowHeldButtons()
        appState.vimiumState = VimiumState()
        appState.mode = .normal
        feedback.setLightbar(.normal)
    }

    private func handleVimiumMode(_ s: ControllerSnapshot, prev p: ControllerSnapshot) {
        // Cancel cleanly with L1, L3, R3, Options, or moving Left Stick
        if edgeUp(s.l1, p.l1) || edgeUp(s.l3, p.l3) || edgeUp(s.r3, p.r3) || edgeUp(s.options, p.options)
            || hypot(Double(s.leftX), Double(s.leftY)) > 0.60 {
            exitVimiumMode()
            feedback.play(.cancel)
            return
        }

        // Detect any of the 8 hint symbols pressed
        let pressed: PSButtonSymbol? = {
            if edgeUp(s.dpadUp, p.dpadUp) { return .up }
            if edgeUp(s.dpadDown, p.dpadDown) { return .down }
            if edgeUp(s.dpadLeft, p.dpadLeft) { return .left }
            if edgeUp(s.dpadRight, p.dpadRight) { return .right }
            if edgeUp(s.cross, p.cross) { return .cross }
            if edgeUp(s.circle, p.circle) { return .circle }
            if edgeUp(s.square, p.square) { return .square }
            if edgeUp(s.triangle, p.triangle) { return .triangle }
            return nil
        }()

        guard let symbol = pressed else { return }

        if let first = appState.vimiumState.firstInput {
            // Second tap -> find exact match
            if let match = appState.vimiumState.targets.first(where: { $0.first == first && $0.second == symbol }) {
                let rightClick = s.l2 > 0.35
                let startDictation = s.r2 > 0.35
                exitVimiumMode()
                ax.activateVimiumTarget(match, rightClick: rightClick)
                feedback.play(.confirm)
                if startDictation {
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(120))
                        self?.dictation.start(handsFree: false)
                        self?.r2DictationActive = true
                    }
                }
            } else {
                // Invalid second tap -> reset prefix
                appState.vimiumState.firstInput = nil
                feedback.play(.cancel)
            }
        } else {
            // First tap -> filter visible badges
            let matching = appState.vimiumState.targets.filter { $0.first == symbol }
            if matching.isEmpty {
                // If pressing △ again with no targets starting with △, dismiss cleanly
                exitVimiumMode()
                feedback.play(.cancel)
            } else if matching.count == 1 {
                let rightClick = s.l2 > 0.35
                exitVimiumMode()
                ax.activateVimiumTarget(matching[0], rightClick: rightClick)
                feedback.play(.confirm)
            } else {
                appState.vimiumState.firstInput = symbol
                feedback.play(.microTick)
            }
        }
    }

    // MARK: - □ Hold Visual Clipboard Ring

    private func enterClipboardRingMode() {
        appState.clipboardRingState.isActive = true
        appState.clipboardRingState.selectedIndex = 0
        appState.mode = .clipboardRing
        feedback.setLightbar(.clipboardRing)
        feedback.play(.anchorThock)
    }

    private func handleClipboardRingMode(_ s: ControllerSnapshot, prev p: ControllerSnapshot) {
        let count = appState.clipboardRingState.entries.count

        // Cancel with ○
        if edgeUp(s.circle, p.circle) {
            appState.clipboardRingState.isActive = false
            swallowHeldButtons()
            appState.mode = .normal
            feedback.setLightbar(.normal)
            feedback.play(.cancel)
            return
        }

        if count > 0 {
            let lx = Double(s.leftX)
            let ly = Double(s.leftY)
            if hypot(lx, ly) > 0.35 {
                // Compute radial slice matching visual layout (index 0 at 12 o'clock, clockwise)
                var angle = atan2(-ly, lx) + .pi / 2.0
                if angle < 0 { angle += 2.0 * .pi }
                let sliceSize = (2.0 * .pi) / Double(count)
                let idx = Int(((angle + sliceSize / 2.0).truncatingRemainder(dividingBy: 2.0 * .pi)) / sliceSize) % count
                if idx != appState.clipboardRingState.selectedIndex {
                    appState.clipboardRingState.selectedIndex = idx
                    feedback.play(.microTick)
                }
            }
        }

        // Release □ -> Paste chosen item!
        if edgeDown(s.square, p.square) {
            let chosen = appState.clipboardRingState.selectedIndex
            appState.clipboardRingState.isActive = false
            swallowHeldButtons()
            appState.mode = .normal
            feedback.setLightbar(.normal)
            if count > 0 {
                clipboard.pasteEntry(at: chosen)
                feedback.play(.confirm)
            }
        }
    }

    // MARK: - Edge & D-Pad Repeat Helpers

    private func edgeUp(_ now: Bool, _ before: Bool) -> Bool { now && !before }
    private func edgeDown(_ now: Bool, _ before: Bool) -> Bool { !now && before }

    private func dpadTriggeredDirection(_ s: ControllerSnapshot, prev p: ControllerSnapshot) -> PSButtonSymbol? {
        let current: PSButtonSymbol? = {
            if s.dpadUp { return .up }
            if s.dpadDown { return .down }
            if s.dpadLeft { return .left }
            if s.dpadRight { return .right }
            return nil
        }()

        guard let dir = current else {
            dpadHoldDir = nil
            return nil
        }

        if dir != dpadHoldDir {
            dpadHoldDir = dir
            dpadHoldStart = s.timestamp
            dpadLastRepeat = s.timestamp
            return dir
        }

        // Repeat after 280ms every 125ms
        if (s.timestamp - dpadHoldStart) >= 0.28 && (s.timestamp - dpadLastRepeat) >= 0.125 {
            dpadLastRepeat = s.timestamp
            return dir
        }
        return nil
    }
}
