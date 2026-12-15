import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

@MainActor
final class EventSynthesizer {
    /// Separate mouse (`.hidSystemState`) and keyboard (`.privateState`) event sources:
    /// - Mouse uses `.hidSystemState` (with explicit `flags = []`) so macOS WindowServer's modal
    ///   titlebar/window drag loop sees `leftButton == DOWN` and drags native & Electron windows smoothly.
    /// - Keyboard uses `.privateState` so synthetic chords (Ctrl+Tab, Cmd+Tab) NEVER poison HID modifier flags!
    private let mouseSource = CGEventSource(stateID: .hidSystemState)
    private let source = CGEventSource(stateID: .privateState)
    private(set) var isLeftMouseDown = false
    private(set) var isCommandTabHeld = false

    private var mouseEventNumber: Int64 = 1
    private var activeLeftClickCount: Int64 = 1
    private var lastCursorPos: CGPoint?

    // MARK: - Cursor & Mouse

    var currentCursorLocation: CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    func moveCursor(to point: CGPoint) {
        let clamped = clampToScreens(point)
        let prev = lastCursorPos ?? currentCursorLocation
        let dx = Int64(round(clamped.x - prev.x))
        let dy = Int64(round(clamped.y - prev.y))
        lastCursorPos = clamped

        let eventType: CGEventType = isLeftMouseDown ? .leftMouseDragged : .mouseMoved
        let button: CGMouseButton = .left
        if let event = CGEvent(mouseEventSource: mouseSource, mouseType: eventType, mouseCursorPosition: clamped, mouseButton: button) {
            event.flags = []
            event.setIntegerValueField(.mouseEventDeltaX, value: dx)
            event.setIntegerValueField(.mouseEventDeltaY, value: dy)
            if isLeftMouseDown {
                event.setIntegerValueField(.mouseEventNumber, value: mouseEventNumber)
                event.setIntegerValueField(.mouseEventClickState, value: activeLeftClickCount)
            }
            event.post(tap: .cghidEventTap)
        } else {
            CGWarpMouseCursorPosition(clamped)
        }
    }

    func leftMouseDown(at point: CGPoint? = nil, clickCount: Int64 = 1) {
        let pos = point.map(clampToScreens) ?? currentCursorLocation
        lastCursorPos = pos
        isLeftMouseDown = true
        activeLeftClickCount = clickCount
        mouseEventNumber += 1

        if let event = CGEvent(mouseEventSource: mouseSource, mouseType: .leftMouseDown, mouseCursorPosition: pos, mouseButton: .left) {
            event.flags = []
            event.setIntegerValueField(.mouseEventClickState, value: clickCount)
            event.setIntegerValueField(.mouseEventNumber, value: mouseEventNumber)
            event.post(tap: .cghidEventTap)
        }
    }

    func leftMouseUp(at point: CGPoint? = nil) {
        let pos = point.map(clampToScreens) ?? currentCursorLocation
        lastCursorPos = pos
        isLeftMouseDown = false

        if let event = CGEvent(mouseEventSource: mouseSource, mouseType: .leftMouseUp, mouseCursorPosition: pos, mouseButton: .left) {
            event.flags = []
            event.setIntegerValueField(.mouseEventClickState, value: activeLeftClickCount)
            event.setIntegerValueField(.mouseEventNumber, value: mouseEventNumber)
            event.post(tap: .cghidEventTap)
        }
        activeLeftClickCount = 1
    }

    func leftClick(at point: CGPoint? = nil, doubleClick: Bool = false) {
        let pos = point.map(clampToScreens) ?? currentCursorLocation
        if point != nil { moveCursor(to: pos) }
        leftMouseDown(at: pos, clickCount: 1)
        leftMouseUp(at: pos)
        if doubleClick {
            leftMouseDown(at: pos, clickCount: 2)
            leftMouseUp(at: pos)
        }
    }

    func rightClick(at point: CGPoint? = nil) {
        let pos = point.map(clampToScreens) ?? currentCursorLocation
        if point != nil { moveCursor(to: pos) }
        mouseEventNumber += 1
        if let down = CGEvent(mouseEventSource: mouseSource, mouseType: .rightMouseDown, mouseCursorPosition: pos, mouseButton: .right),
           let up = CGEvent(mouseEventSource: mouseSource, mouseType: .rightMouseUp, mouseCursorPosition: pos, mouseButton: .right) {
            down.flags = []
            up.flags = []
            down.setIntegerValueField(.mouseEventClickState, value: 1)
            up.setIntegerValueField(.mouseEventClickState, value: 1)
            down.setIntegerValueField(.mouseEventNumber, value: mouseEventNumber)
            up.setIntegerValueField(.mouseEventNumber, value: mouseEventNumber)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }

    func scroll(deltaX: Int32, deltaY: Int32) {
        guard deltaX != 0 || deltaY != 0 else { return }
        if let event = CGEvent(
            scrollWheelEvent2Source: mouseSource,
            units: .pixel,
            wheelCount: 2,
            wheel1: deltaY,
            wheel2: deltaX,
            wheel3: 0
        ) {
            event.flags = []
            event.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Keyboard Shortcuts

    func tapKey(_ keyCode: Int, flags: CGEventFlags = []) {
        let vk = CGKeyCode(keyCode)
        // Explicitly bracket modifier flags (especially Control/Command/Option/Shift) with keyDown/keyUp
        // so macOS WindowServer never leaves a modifier stuck in HID state after a synthetic shortcut.
        var modifierKeys: [Int] = []
        if flags.contains(.maskCommand) { modifierKeys.append(kVK_Command) }
        if flags.contains(.maskControl) { modifierKeys.append(kVK_Control) }
        if flags.contains(.maskAlternate) { modifierKeys.append(kVK_Option) }
        if flags.contains(.maskShift) { modifierKeys.append(kVK_Shift) }

        if !modifierKeys.isEmpty && !isCommandTabHeld {
            var runningFlags: CGEventFlags = []
            for modVK in modifierKeys {
                runningFlags.formUnion(flagForModifierKey(modVK))
                if let modDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(modVK), keyDown: true) {
                    modDown.flags = runningFlags
                    modDown.post(tap: .cghidEventTap)
                }
            }
        }

        if let down = CGEvent(keyboardEventSource: source, virtualKey: vk, keyDown: true),
           let up = CGEvent(keyboardEventSource: source, virtualKey: vk, keyDown: false) {
            down.flags = flags
            up.flags = flags
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }

        if !modifierKeys.isEmpty && !isCommandTabHeld {
            var runningFlags = flags
            for modVK in modifierKeys.reversed() {
                runningFlags.remove(flagForModifierKey(modVK))
                if let modUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(modVK), keyDown: false) {
                    modUp.flags = runningFlags
                    modUp.post(tap: .cghidEventTap)
                }
            }
        }
    }

    private func flagForModifierKey(_ vk: Int) -> CGEventFlags {
        switch vk {
        case kVK_Command: return .maskCommand
        case kVK_Control: return .maskControl
        case kVK_Option: return .maskAlternate
        case kVK_Shift: return .maskShift
        default: return []
        }
    }

    /// Explicit Command-chord tap (Command down -> key down/up -> Command up),
    /// which Electron / Chromium apps (like T3 Code) reliably intercept as menu/editor shortcuts.
    func tapCommandChord(_ keyCode: Int, extraFlags: CGEventFlags = []) {
        tapKey(keyCode, flags: extraFlags.union(.maskCommand))
    }

    /// Directly injects Unicode characters via CGEvent keyboard events (bypasses clipboard completely).
    func typeUnicodeText(_ text: String) {
        let utf16 = Array(text.utf16)
        guard !utf16.isEmpty else { return }
        let chunkSize = 16
        var idx = 0
        while idx < utf16.count {
            let end = min(idx + chunkSize, utf16.count)
            var slice = Array(utf16[idx..<end])
            if let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
               let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
                down.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                up.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
            }
            idx = end
        }
    }

    func sendReturn(shift: Bool = false) {
        tapKey(kVK_Return, flags: shift ? .maskShift : [])
    }

    func sendEscape() {
        tapKey(kVK_Escape)
    }

    func sendTab(reverse: Bool = false) {
        tapKey(kVK_Tab, flags: reverse ? .maskShift : [])
    }

    func sendArrow(_ direction: PSButtonSymbol, flags: CGEventFlags = []) {
        switch direction {
        case .up: tapKey(kVK_UpArrow, flags: flags)
        case .down: tapKey(kVK_DownArrow, flags: flags)
        case .left: tapKey(kVK_LeftArrow, flags: flags)
        case .right: tapKey(kVK_RightArrow, flags: flags)
        default: break
        }
    }

    // MARK: - App & Window Navigation

    func pingPongLastApp() {
        guard let cmdDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Command), keyDown: true),
              let tabDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Tab), keyDown: true),
              let tabUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Tab), keyDown: false),
              let cmdUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Command), keyDown: false) else { return }
        cmdDown.flags = .maskCommand
        tabDown.flags = .maskCommand
        tabUp.flags = .maskCommand
        cmdUp.flags = []
        cmdDown.post(tap: .cghidEventTap)
        tabDown.post(tap: .cghidEventTap)
        tabUp.post(tap: .cghidEventTap)
        cmdUp.post(tap: .cghidEventTap)
    }

    func stepAppSwitcher(forward: Bool) {
        if !isCommandTabHeld {
            if let cmdDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Command), keyDown: true) {
                cmdDown.flags = .maskCommand
                cmdDown.post(tap: .cghidEventTap)
                isCommandTabHeld = true
            }
        }
        let flags: CGEventFlags = forward ? .maskCommand : [.maskCommand, .maskShift]
        tapKey(kVK_Tab, flags: flags)
    }

    func releaseAppSwitcher() {
        guard isCommandTabHeld else { return }
        isCommandTabHeld = false
        if let cmdUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Command), keyDown: false) {
            cmdUp.flags = []
            cmdUp.post(tap: .cghidEventTap)
        }
    }

    func switchAppWindow(forward: Bool) {
        let flags: CGEventFlags = forward ? .maskCommand : [.maskCommand, .maskShift]
        tapKey(kVK_ANSI_Grave, flags: flags)
    }

    func switchTab(next: Bool, frontmostBundleID: String?) {
        let bundle = (frontmostBundleID ?? "").lowercased()
        // Vertical sidebar / Slack / Discord apps often use Opt+Up/Down
        if bundle.contains("tinyspeck.slackmacgap") || bundle.contains("discord") {
            tapKey(next ? kVK_DownArrow : kVK_UpArrow, flags: .maskAlternate)
            return
        }
        // Browsers, Electron apps (T3 Code, VS Code, Cursor), Terminals, Finder
        if bundle.contains("safari") || bundle.contains("chrome") || bundle.contains("brave")
            || bundle.contains("firefox") || bundle.contains("arc") || bundle.contains("finder")
            || bundle.contains("terminal") || bundle.contains("iterm") || bundle.contains("ghostty") {
            tapKey(kVK_Tab, flags: next ? .maskControl : [.maskControl, .maskShift])
            return
        }
        // Default macOS tab switching (Cmd+Shift+] / Cmd+Shift+[)
        tapKey(next ? kVK_ANSI_RightBracket : kVK_ANSI_LeftBracket, flags: [.maskCommand, .maskShift])
    }

    // MARK: - Edit & Browser Shortcuts

    func copy() { tapCommandChord(kVK_ANSI_C) }
    func cut() { tapCommandChord(kVK_ANSI_X) }
    func paste() { tapCommandChord(kVK_ANSI_V) }
    func undo() { tapCommandChord(kVK_ANSI_Z) }
    func redo() { tapCommandChord(kVK_ANSI_Z, extraFlags: .maskShift) }
    func selectAll() { tapCommandChord(kVK_ANSI_A) }
    func clearInput() {
        tapCommandChord(kVK_ANSI_A)
        tapKey(kVK_Delete)
    }
    func deleteLastWord() { tapKey(kVK_Delete, flags: .maskAlternate) }
    func backspace() { tapKey(kVK_Delete) }
    func backNavigation() { tapCommandChord(kVK_ANSI_LeftBracket) }
    func closeTab() { tapCommandChord(kVK_ANSI_W) }
    func quitApp() { tapCommandChord(kVK_ANSI_Q) }
    func newTab() { tapCommandChord(kVK_ANSI_T) }
    func reopenClosedTab() { tapCommandChord(kVK_ANSI_T, extraFlags: .maskShift) }
    func minimizeWindow() { tapCommandChord(kVK_ANSI_M) }
    func reloadPage() { tapCommandChord(kVK_ANSI_R) }
    func commandPalette() { tapCommandChord(kVK_ANSI_K) }
    func spotlight() { tapCommandChord(kVK_Space) }
    func zoomIn() { tapCommandChord(kVK_ANSI_Equal) }
    func zoomOut() { tapCommandChord(kVK_ANSI_Minus) }

    // MARK: - macOS System Actions

    func openMissionControl() {
        let url = URL(fileURLWithPath: "/System/Applications/Mission Control.app")
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        } else {
            tapKey(kVK_UpArrow, flags: .maskControl)
        }
    }

    func openAppExpose() {
        tapKey(kVK_DownArrow, flags: .maskControl)
    }

    func switchSpace(right: Bool) {
        tapKey(right ? kVK_RightArrow : kVK_LeftArrow, flags: .maskControl)
    }

    func openControlCenter() {
        // Trigger Control Center natively via Accessibility on com.apple.controlcenter's menu bar extra.
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first {
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            var extrasRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, "AXExtrasMenuBar" as CFString, &extrasRef) == .success,
               let extras = extrasRef {
                var childrenRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(extras as! AXUIElement, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                   let children = childrenRef as? [AXUIElement] {
                    for child in children {
                        var descRef: CFTypeRef?
                        var idRef: CFTypeRef?
                        AXUIElementCopyAttributeValue(child, kAXDescriptionAttribute as CFString, &descRef)
                        AXUIElementCopyAttributeValue(child, kAXIdentifierAttribute as CFString, &idRef)
                        let desc = (descRef as? String ?? "").lowercased()
                        let ident = (idRef as? String ?? "").lowercased()
                        if desc.contains("control center") || ident.contains("bentobox") || ident.contains("controlcenter") {
                            AXUIElementPerformAction(child, kAXPressAction as CFString)
                            return
                        }
                    }
                }
            }
        }
        // Fallback: Fn+C or Control Center shortcut
        tapKey(kVK_ANSI_C, flags: .maskSecondaryFn)
    }

    func captureRegionToClipboard(onFinished: (@MainActor (Bool) -> Void)? = nil) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-i", "-c"]
        task.terminationHandler = { proc in
            let success = (proc.terminationStatus == 0)
            Task { @MainActor in
                onFinished?(success)
            }
        }
        do {
            try task.run()
        } catch {
            PS5Log.error("screencapture failed to launch: \(error.localizedDescription)")
            onFinished?(false)
        }
    }

    // MARK: - Media & Volume Aux Keys

    func sendAuxMediaKey(_ keyType: Int32) {
        func post(down: Bool) {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0x0A00 : 0x0B00)
            let data1 = Int((keyType << 16) | (down ? 0x0A00 : 0x0B00))
            let event = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            )
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
        post(down: true)
        post(down: false)
    }

    func volumeUp() { sendAuxMediaKey(0) }      // NX_KEYTYPE_SOUND_UP
    func volumeDown() { sendAuxMediaKey(1) }    // NX_KEYTYPE_SOUND_DOWN
    func playPause() { sendAuxMediaKey(16) }    // NX_KEYTYPE_PLAY
    func nextTrack() { sendAuxMediaKey(17) }    // NX_KEYTYPE_NEXT
    func prevTrack() { sendAuxMediaKey(18) }    // NX_KEYTYPE_PREVIOUS

    // MARK: - Display Bounds Clamping

    private func clampToScreens(_ point: CGPoint) -> CGPoint {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return point }
        let primaryHeight = screens[0].frame.height

        // Convert screens to CG coordinate space (top-left origin of primary display)
        let cgRects = screens.map { screen -> CGRect in
            let f = screen.frame
            return CGRect(x: f.origin.x, y: primaryHeight - f.maxY, width: f.width, height: f.height)
        }

        if cgRects.contains(where: { $0.contains(point) }) {
            return point
        }

        // Clamp to nearest display rect
        var bestPoint = point
        var bestDist = CGFloat.greatestFiniteMagnitude
        for r in cgRects {
            let cx = max(r.minX, min(r.maxX - 1, point.x))
            let cy = max(r.minY, min(r.maxY - 1, point.y))
            let dx = cx - point.x
            let dy = cy - point.y
            let d = dx * dx + dy * dy
            if d < bestDist {
                bestDist = d
                bestPoint = CGPoint(x: cx, y: cy)
            }
        }
        return bestPoint
    }
}
