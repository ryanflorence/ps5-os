import AppKit
import ApplicationServices
import Foundation

@MainActor
final class AccessibilityEngine {
    private let events: EventSynthesizer
    private var enabledManualAXPIDs: Set<pid_t> = []

    init(events: EventSynthesizer) {
        self.events = events
    }

    var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    func promptForAccessibilityIfNeeded() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    /// Electron & Chromium apps (T3 Code, VS Code, Chrome, Slack, Arc, Discord) require
    /// AXManualAccessibility + AXEnhancedUserInterface to materialize their internal web DOM tree.
    /// (setWindowFrame temporarily disables AXEnhancedUserInterface for the few milliseconds of a resize
    /// and restores it immediately after, so both full Vimium/R3 DOM scanning AND pixel-exact resizing work!)
    @discardableResult
    func ensureElectronAccessibilityEnabled(for pid: pid_t) -> Bool {
        let axApp = AXUIElementCreateApplication(pid)
        let firstTime = !enabledManualAXPIDs.contains(pid)
        AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        enabledManualAXPIDs.insert(pid)
        if firstTime {
            PS5Log.info("Enabled AXManualAccessibility + AXEnhancedUserInterface for pid \(pid)")
        }
        return firstTime
    }

    func warmFrontmostAppAccessibility() {
        guard isTrusted, let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        ensureElectronAccessibilityEnabled(for: pid)
    }

    // MARK: - Focused Element Detection (For Smart In-Input Text Deletion)

    func isFocusedElementTextInput() -> Bool {
        guard isTrusted else { return false }
        let systemWide = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        var focusedElement: AXUIElement?

        if AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
           let focusedRef {
            focusedElement = (focusedRef as! AXUIElement)
        } else if let app = NSWorkspace.shared.frontmostApplication {
            ensureElectronAccessibilityEnabled(for: app.processIdentifier)
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            if AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
               let focusedRef {
                focusedElement = (focusedRef as! AXUIElement)
            }
        }

        guard let el = focusedElement else { return false }
        let role = stringAttribute(el, kAXRoleAttribute) ?? ""
        let subrole = stringAttribute(el, kAXSubroleAttribute) ?? ""
        if isEditableInput(element: el, role: role, subrole: subrole) {
            return true
        }
        // Check editable ancestor (common in Lexical / ProseMirror / Chromium contenteditable where a child AXStaticText or AXGroup holds focus!)
        if let parent = copyElementAttribute(el, kAXParentAttribute) {
            let pRole = stringAttribute(parent, kAXRoleAttribute) ?? ""
            let pSub = stringAttribute(parent, kAXSubroleAttribute) ?? ""
            if isEditableInput(element: parent, role: pRole, subrole: pSub) {
                return true
            }
        }
        var editableAncestorRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, "AXEditableAncestor" as CFString, &editableAncestorRef) == .success,
           editableAncestorRef != nil {
            return true
        }
        return false
    }

    /// Blurs / exits the currently focused text input cleanly across native macOS, Safari, and Electron apps (T3 Code)
    /// without permanently moving the user's mouse cursor.
    @discardableResult
    func blurFocusedTextInput() -> Bool {
        guard isTrusted else { return false }

        // 1. Try native Accessibility unfocus first
        let systemWide = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
           let focusedRef {
            let focusedEl = focusedRef as! AXUIElement
            AXUIElementSetAttributeValue(focusedEl, kAXFocusedAttribute as CFString, kCFBooleanFalse)
        }

        if let (pid, window) = frontmostWindowElement() {
            AXUIElementSetAttributeValue(window, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            if !isFocusedElementTextInput() {
                PS5Log.info("Blurred text input via AX")
                return true
            }

            // 2. For Electron / web textboxes (T3 Code, Safari <textarea>) that ignore AXFocused=false,
            // find a guaranteed neutral non-interactive spot on the active window, click it, and restore cursor!
            if let winFrame = elementCGFrame(window) {
                let axApp = AXUIElementCreateApplication(pid)
                let probePoints: [CGPoint] = [
                    CGPoint(x: winFrame.minX + 110, y: winFrame.minY + 14),
                    CGPoint(x: winFrame.maxX - 110, y: winFrame.minY + 14),
                    CGPoint(x: winFrame.minX + 12, y: winFrame.midY),
                    CGPoint(x: winFrame.maxX - 12, y: winFrame.midY),
                    CGPoint(x: winFrame.minX + 16, y: winFrame.maxY - 16),
                    CGPoint(x: winFrame.maxX - 16, y: winFrame.maxY - 16)
                ]

                let neutralRoles: Set<String> = [
                    "AXWindow", "AXToolbar", "AXGroup", "AXScrollArea", "AXSplitGroup", "AXWebArea", "AXStaticText"
                ]

                for pt in probePoints {
                    var hitRef: AXUIElement?
                    if AXUIElementCopyElementAtPosition(axApp, Float(pt.x), Float(pt.y), &hitRef) == .success,
                       let hit = hitRef {
                        let role = stringAttribute(hit, kAXRoleAttribute) ?? ""
                        let subrole = stringAttribute(hit, kAXSubroleAttribute) ?? ""
                        if neutralRoles.contains(role)
                            && !isEditableInput(element: hit, role: role, subrole: subrole)
                            && !hasAction(hit, kAXPressAction) {
                            let savedCursor = events.currentCursorLocation
                            events.leftClick(at: pt)
                            events.moveCursor(to: savedCursor)
                            PS5Log.info("Blurred text input via neutral click at \(pt) (role=\(role))")
                            return true
                        }
                    }
                }
            }
        }

        // 3. Final fallback: Escape
        events.sendEscape()
        return !isFocusedElementTextInput()
    }

    // MARK: - Window Focusing & Manipulation

    func frontmostWindowElement() -> (pid: pid_t, element: AXUIElement)? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        ensureElectronAccessibilityEnabled(for: app.processIdentifier)
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        if let focused = copyElementAttribute(axApp, kAXFocusedWindowAttribute) {
            return (app.processIdentifier, focused)
        }
        if let main = copyElementAttribute(axApp, kAXMainWindowAttribute) {
            return (app.processIdentifier, main)
        }
        if let windows = copyElementArrayAttribute(axApp, kAXWindowsAttribute), let first = windows.first {
            return (app.processIdentifier, first)
        }
        return nil
    }

    func axWindow(for descriptor: WindowDescriptor) -> AXUIElement? {
        ensureElectronAccessibilityEnabled(for: descriptor.ownerPID)
        let axApp = AXUIElementCreateApplication(descriptor.ownerPID)
        guard let windows = copyElementArrayAttribute(axApp, kAXWindowsAttribute), !windows.isEmpty else {
            return copyElementAttribute(axApp, kAXFocusedWindowAttribute)
        }

        var best: AXUIElement?
        var bestScore = CGFloat.greatestFiniteMagnitude
        for win in windows {
            let frame = elementCGFrame(win)
            let title = stringAttribute(win, kAXTitleAttribute) ?? ""
            var score = CGFloat(0)
            if let frame {
                score += abs(frame.origin.x - descriptor.cgFrame.origin.x)
                score += abs(frame.origin.y - descriptor.cgFrame.origin.y)
                score += abs(frame.width - descriptor.cgFrame.width) * 0.5
                score += abs(frame.height - descriptor.cgFrame.height) * 0.5
            } else {
                score += 10_000
            }
            if !descriptor.title.isEmpty && title == descriptor.title {
                score -= 200
            }
            if score < bestScore {
                bestScore = score
                best = win
            }
        }
        return best ?? windows.first
    }

    @discardableResult
    func focusWindow(_ descriptor: WindowDescriptor) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: descriptor.ownerPID) else { return false }
        app.activate(options: [.activateAllWindows])
        if let axWin = axWindow(for: descriptor) {
            AXUIElementSetAttributeValue(axWin, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(axWin, kAXRaiseAction as CFString)
        }
        return true
    }

    func setWindowFrame(_ cgFrame: CGRect, for descriptor: WindowDescriptor? = nil) {
        let pid: pid_t
        let win: AXUIElement
        if let descriptor {
            focusWindow(descriptor)
            guard let matched = axWindow(for: descriptor) else { return }
            pid = descriptor.ownerPID
            win = matched
        } else {
            guard let front = frontmostWindowElement() else { return }
            pid = front.pid
            win = front.element
        }

        // Famous macOS/Electron window-manager workaround (Rectangle/AeroSpace/Raycast):
        // Chromium/Electron/Safari ignore or throttle AXSize changes while AXEnhancedUserInterface is true.
        let axApp = AXUIElementCreateApplication(pid)
        var enhancedRef: CFTypeRef?
        let wasEnhanced = (AXUIElementCopyAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, &enhancedRef) == .success)
            && ((enhancedRef as? Bool) == true)
        if wasEnhanced {
            AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
        }

        var pos = cgFrame.origin
        var size = cgFrame.size

        // Size -> Position -> Size -> Position handles cross-display jumps, edge clamping, and Electron constraints cleanly.
        var sizeErr1: AXError = .success
        var posErr1: AXError = .success
        var sizeErr2: AXError = .success
        if let sizeVal = AXValueCreate(.cgSize, &size) {
            sizeErr1 = AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, sizeVal)
        }
        if let posVal = AXValueCreate(.cgPoint, &pos) {
            posErr1 = AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, posVal)
        }
        if let sizeVal = AXValueCreate(.cgSize, &size) {
            sizeErr2 = AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, sizeVal)
        }
        if let posVal = AXValueCreate(.cgPoint, &pos) {
            _ = AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, posVal)
        }

        if wasEnhanced {
            AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }

        let actual = elementCGFrame(win)
        PS5Log.info("setWindowFrame pid=\(pid) target=\(cgFrame) actual=\(actual.map { "\($0)" } ?? "nil") errs=(s1:\(sizeErr1.rawValue),p1:\(posErr1.rawValue),s2:\(sizeErr2.rawValue)) wasEnhanced=\(wasEnhanced)")
    }

    func toggleMaximizeFrontmostWindow() {
        guard let (_, win) = frontmostWindowElement(),
              let current = elementCGFrame(win) else { return }
        let center = CGPoint(x: current.midX, y: current.midY)
        let screen = NSScreen.screens.first(where: { WindowInspector.appKitRectToCG($0.frame).contains(center) })
            ?? NSScreen.main ?? NSScreen.screens[0]
        let visibleCG = WindowInspector.cgRect(for: screen, visibleOnly: true)

        let isAlreadyMax = abs(current.width - visibleCG.width) < 30 && abs(current.height - visibleCG.height) < 30
        if isAlreadyMax {
            let inset = CGRect(
                x: visibleCG.minX + visibleCG.width * 0.125,
                y: visibleCG.minY + visibleCG.height * 0.1,
                width: visibleCG.width * 0.75,
                height: visibleCG.height * 0.8
            )
            setWindowFrame(inset)
        } else {
            setWindowFrame(visibleCG)
        }
    }

    func quickSnapFrontmostWindow(_ preset: QuickSnapPreset, gap: CGFloat = 10) {
        guard let (_, win) = frontmostWindowElement() else { return }
        let current = elementCGFrame(win) ?? .zero
        let center = CGPoint(x: current.midX, y: current.midY)
        let screen = NSScreen.screens.first(where: { WindowInspector.appKitRectToCG($0.frame).contains(center) })
            ?? NSScreen.main ?? NSScreen.screens[0]
        let v = WindowInspector.cgRect(for: screen, visibleOnly: true)
        let halfG = gap * 0.5

        let target: CGRect
        switch preset {
        case .leftHalf:
            target = CGRect(x: v.minX + gap, y: v.minY + gap, width: v.width * 0.5 - gap - halfG, height: v.height - gap * 2)
        case .rightHalf:
            target = CGRect(x: v.minX + v.width * 0.5 + halfG, y: v.minY + gap, width: v.width * 0.5 - gap - halfG, height: v.height - gap * 2)
        case .maximize:
            target = CGRect(x: v.minX + gap, y: v.minY + gap, width: v.width - gap * 2, height: v.height - gap * 2)
        case .center75:
            target = CGRect(x: v.minX + v.width * 0.125, y: v.minY + v.height * 0.10, width: v.width * 0.75, height: v.height * 0.80)
        }
        setWindowFrame(target)
    }

    enum QuickSnapPreset {
        case leftHalf, rightHalf, maximize, center75
    }

    // MARK: - R3: Warp to Active Text / Chat Input

    @discardableResult
    func warpToPrimaryTextInput() -> (found: Bool, label: String) {
        guard isTrusted else {
            return (false, "Grant Accessibility in Menu Bar")
        }
        guard let (_, window) = frontmostWindowElement(),
              let winFrame = elementCGFrame(window) else {
            return (false, "No active window")
        }

        var candidates: [(element: AXUIElement, frame: CGRect, role: String, subrole: String, roleDesc: String, title: String, score: CGFloat)] = []
        walkVisibleTree(root: window, windowFrame: winFrame, maxDepth: 36, maxVisited: 4500) { el, frame in
            guard let role = self.stringAttribute(el, kAXRoleAttribute) else { return .descend }
            let subrole = self.stringAttribute(el, kAXSubroleAttribute) ?? ""

            if role == "AXStaticText" || role == "AXImage" || role == "AXScrollBar" || role == "AXSplitter" {
                return .skipChildren
            }

            if self.isEditableInput(element: el, role: role, subrole: subrole),
               let frame,
               frame.width >= 60, frame.height >= 16,
               frame.height <= winFrame.height * 0.65,
               winFrame.intersects(frame) {
                let roleDesc = self.stringAttribute(el, kAXRoleDescriptionAttribute) ?? ""
                let title = self.bestLabel(for: el)
                var score: CGFloat = 0
                if role == "AXTextArea" { score += 550 }
                if role == "AXTextField" || role == "AXComboBox" { score += 360 }
                if subrole == "AXSearchField" { score += 260 }
                let lowerTitle = title.lowercased()
                let lowerDesc = roleDesc.lowercased()
                if lowerTitle.contains("message") || lowerTitle.contains("prompt") || lowerTitle.contains("ask")
                    || lowerTitle.contains("chat") || lowerTitle.contains("reply") || lowerTitle.contains("input")
                    || lowerTitle.contains("type") || lowerTitle.contains("send") || lowerTitle.contains("anything") {
                    score += 500
                }
                if lowerDesc.contains("text entry") || lowerDesc.contains("textbox") || lowerDesc.contains("text editor") {
                    score += 320
                }
                // Strongly prefer inputs near the lower portion of the window (chat composers) and wide enough to type in
                let relY = (frame.midY - winFrame.minY) / max(1, winFrame.height)
                score += relY * 340
                score += min(frame.width, 900) * 0.35

                candidates.append((el, frame, role, subrole, roleDesc, title, score))
                // Only stop descending on leaf text controls; never skip children of AXGroup wrappers
                return role == "AXGroup" ? .descend : .skipChildren
            }
            return .descend
        }

        let sorted = candidates.sorted { $0.score > $1.score }
        let appName = NSWorkspace.shared.frontmostApplication?.localizedName ?? "unknown"
        if sorted.isEmpty {
            PS5Log.info("R3 warpToPrimaryTextInput: 0 candidates in \(appName)")
            return (false, "No text input found")
        }

        for (i, c) in sorted.prefix(4).enumerated() {
            PS5Log.info("R3 candidate #\(i): role=\(c.role) sub=\(c.subrole) desc='\(c.roleDesc)' title='\(c.title)' frame=\(c.frame) score=\(Int(c.score))")
        }

        let best = sorted[0]
        AXUIElementSetAttributeValue(best.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        let targetPt = CGPoint(x: best.frame.midX, y: best.frame.midY)
        events.leftClick(at: targetPt)
        PS5Log.info("R3 warped to '\(best.title)' (\(best.role)) at \(targetPt)")
        return (true, best.title.isEmpty ? "Text Input" : best.title)
    }

    // MARK: - △ PS5-Vimium Interactive Target Scanner (Electron + Native)

    func scanVimiumTargets() -> [VimiumTarget] {
        guard isTrusted else {
            PS5Log.error("scanVimiumTargets called without Accessibility permission")
            return []
        }
        guard let (pid, window) = frontmostWindowElement(),
              let winFrame = elementCGFrame(window) else {
            PS5Log.error("scanVimiumTargets: no frontmost AXWindow")
            return []
        }

        ensureElectronAccessibilityEnabled(for: pid)

        struct RawTarget {
            let element: AXUIElement
            let role: String
            let title: String
            let cgFrame: CGRect
            let isTextInput: Bool
        }

        var chromeRaw: [RawTarget] = []
        var raw: [RawTarget] = []
        let clickableRoles: Set<String> = [
            "AXButton", "AXLink", "AXTextField", "AXTextArea", "AXSearchField",
            "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXTabButton", "AXTab",
            "AXMenuButton", "AXComboBox", "AXDisclosureTriangle", "AXMenuItem",
            "AXOutlineRow", "AXRow"
        ]

        func appendIfUnique(_ item: RawTarget, into list: inout [RawTarget], checkAlso other: [RawTarget] = []) -> Bool {
            let center = CGPoint(x: item.cgFrame.midX, y: item.cgFrame.midY)
            if list.contains(where: { hypot($0.cgFrame.midX - center.x, $0.cgFrame.midY - center.y) < 13 }) {
                return false
            }
            if other.contains(where: { hypot($0.cgFrame.midX - center.x, $0.cgFrame.midY - center.y) < 13 }) {
                return false
            }
            list.append(item)
            return true
        }

        // PASS 1: Always collect window chrome first (stoplight traffic lights + toolbar controls + tabs)
        // so dense web pages (e.g. X.com / GitHub in Safari) can never starve the stoplights or URL bar!
        for chromeAttr in [kAXCloseButtonAttribute, kAXMinimizeButtonAttribute, kAXZoomButtonAttribute, "AXFullScreenButton"] {
            if let btn = copyElementAttribute(window, chromeAttr),
               let frame = elementCGFrame(btn),
               frame.width >= 8, frame.height >= 8,
               winFrame.intersects(frame) {
                let clipped = frame.intersection(winFrame)
                let role = stringAttribute(btn, kAXRoleAttribute) ?? "AXButton"
                _ = appendIfUnique(
                    RawTarget(element: btn, role: role, title: bestLabel(for: btn), cgFrame: clipped, isTextInput: false),
                    into: &chromeRaw
                )
            }
        }

        if let topChildren = copyElementArrayAttribute(window, kAXChildrenAttribute) {
            for child in topChildren {
                guard let childRole = stringAttribute(child, kAXRoleAttribute) else { continue }
                if childRole == "AXToolbar" || childRole == "AXTabGroup" {
                    walkVisibleTree(root: child, windowFrame: winFrame, maxDepth: 8, maxVisited: 400) { el, frame in
                        guard chromeRaw.count < 18 else { return .stop }
                        guard let role = self.stringAttribute(el, kAXRoleAttribute) else { return .descend }
                        if role == "AXWebArea" || role == "AXScrollArea" { return .skipChildren }
                        if role == "AXImage" || role == "AXStaticText" || role == "AXSplitter" { return .skipChildren }
                        let subrole = self.stringAttribute(el, kAXSubroleAttribute) ?? ""
                        let isInput = self.isEditableInput(element: el, role: role, subrole: subrole)
                        if isInput || clickableRoles.contains(role) {
                            if let frame, frame.width >= 12, frame.height >= 12, winFrame.intersects(frame) {
                                let clipped = frame.intersection(winFrame)
                                _ = appendIfUnique(
                                    RawTarget(element: el, role: role, title: self.bestLabel(for: el), cgFrame: clipped, isTextInput: isInput),
                                    into: &chromeRaw
                                )
                                return .skipChildren
                            }
                        }
                        return .descend
                    }
                }
            }
        }

        // PASS 2: Deep scan of window & web content
        walkVisibleTree(root: window, windowFrame: winFrame, maxDepth: 42, maxVisited: 6500) { el, frame in
            guard raw.count < 180 else { return .stop }
            guard let role = self.stringAttribute(el, kAXRoleAttribute) else { return .descend }

            // Never recurse into pure non-interactive leaf visuals
            if role == "AXImage" || role == "AXSplitter" || role == "AXScrollBar" {
                return .skipChildren
            }

            let subrole = self.stringAttribute(el, kAXSubroleAttribute) ?? ""
            let roleDesc = (self.stringAttribute(el, kAXRoleDescriptionAttribute) ?? "").lowercased()

            let isInput = self.isEditableInput(element: el, role: role, subrole: subrole)
            let isRoleClickable = clickableRoles.contains(role)
                || roleDesc.contains("button")
                || roleDesc.contains("link")
                || roleDesc.contains("tab")
                || roleDesc.contains("checkbox")
                || roleDesc.contains("toggle")
                || roleDesc.contains("switch")
                || roleDesc.contains("menu")
                || roleDesc.contains("option")
                || roleDesc.contains("tree item")

            let isPressActionable: Bool
            if isInput || isRoleClickable {
                isPressActionable = true
            } else if role == "AXGroup" || role == "AXGenericElement" || role == "AXStaticText" || role == "AXList" {
                // In React/Electron apps (like T3 Code), clickable sidebar threads & toolbar pills are often AXGroup with AXPress
                if let frame, frame.width <= 420, frame.height <= 96 {
                    isPressActionable = self.hasAction(el, kAXPressAction)
                } else {
                    isPressActionable = false
                }
            } else {
                isPressActionable = false
            }

            guard isPressActionable else {
                return role == "AXStaticText" ? .skipChildren : .descend
            }

            guard let frame,
                  frame.width >= 12, frame.height >= 12,
                  frame.width <= winFrame.width * 0.94,
                  frame.height <= 260,
                  winFrame.intersects(frame) else {
                return .descend
            }

            // Skip wide container rows unless they look like sidebar items
            if (role == "AXRow" || role == "AXOutlineRow") && frame.width > 380 {
                return .descend
            }

            let clipped = frame.intersection(winFrame)
            if clipped.width < 12 || clipped.height < 12 { return .descend }

            let candidate = RawTarget(
                element: el,
                role: role,
                title: self.bestLabel(for: el),
                cgFrame: clipped,
                isTextInput: isInput
            )
            if !appendIfUnique(candidate, into: &raw, checkAlso: chromeRaw) {
                return role == "AXButton" || role == "AXLink" ? .skipChildren : .descend
            }

            // Don't descend into concrete leaf buttons/inputs once tagged — NEVER skip children of AXGroup wrappers!
            if role == "AXButton" || role == "AXLink" || role == "AXCheckBox" || role == "AXTabButton"
                || role == "AXTextField" || role == "AXSearchField" || role == "AXTextArea" {
                return .skipChildren
            }
            return .descend
        }

        // Combine guaranteed chrome targets + spatially distributed page/app content targets (up to 56 clean 2-tap codes)
        let maxCodes = 56
        var combined = chromeRaw
        let remainingBudget = max(0, maxCodes - combined.count)
        if raw.count <= remainingBudget {
            combined.append(contentsOf: raw)
        } else if remainingBudget > 0 {
            var buckets: [Int: [RawTarget]] = [:]
            var priority: [RawTarget] = []
            for item in raw {
                if item.isTextInput {
                    priority.append(item)
                    continue
                }
                let nx = max(0, min(3, Int(((item.cgFrame.midX - winFrame.minX) / max(1, winFrame.width)) * 4)))
                let ny = max(0, min(3, Int(((item.cgFrame.midY - winFrame.minY) / max(1, winFrame.height)) * 4)))
                buckets[ny * 4 + nx, default: []].append(item)
            }
            var selected = Array(priority.prefix(remainingBudget))
            var round = 0
            while selected.count < remainingBudget {
                var addedAny = false
                for key in 0..<16 {
                    if let list = buckets[key], round < list.count {
                        selected.append(list[round])
                        addedAny = true
                        if selected.count >= remainingBudget { break }
                    }
                }
                if !addedAny { break }
                round += 1
            }
            combined.append(contentsOf: selected)
        }
        raw = combined

        PS5Log.info("scanVimiumTargets: found \(raw.count) targets (chrome=\(chromeRaw.count)) in \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "unknown")")

        raw.sort { a, b in
            if abs(a.cgFrame.minY - b.cgFrame.minY) > 26 {
                return a.cgFrame.minY < b.cgFrame.minY
            }
            return a.cgFrame.minX < b.cgFrame.minX
        }

        // Alternating-thumb 2-button combos first; keep △ free as first symbol so tapping △ always cleanly toggles Hint Mode off!
        let dpad: [PSButtonSymbol] = [.up, .right, .down, .left]
        let firstFace: [PSButtonSymbol] = [.cross, .square, .circle]
        let allFace: [PSButtonSymbol] = [.cross, .square, .triangle, .circle]
        var codes: [(PSButtonSymbol, PSButtonSymbol)] = []
        for d in dpad { for f in allFace { codes.append((d, f)) } }
        for f in firstFace { for d in dpad { codes.append((f, d)) } }
        for f1 in firstFace { for f2 in allFace { codes.append((f1, f2)) } }
        for d1 in dpad { for d2 in dpad { codes.append((d1, d2)) } }

        return zip(raw, codes).map { item, code in
            VimiumTarget(
                element: item.element,
                role: item.role,
                title: item.title,
                appKitFrame: WindowInspector.cgRectToAppKit(item.cgFrame),
                cgFrame: item.cgFrame,
                first: code.0,
                second: code.1,
                isTextInput: item.isTextInput
            )
        }
    }

    func activateVimiumTarget(_ target: VimiumTarget, rightClick: Bool = false) {
        let center = CGPoint(x: target.cgFrame.midX, y: target.cgFrame.midY)
        if rightClick {
            events.rightClick(at: center)
            return
        }
        if target.isTextInput {
            AXUIElementSetAttributeValue(target.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        }
        events.leftClick(at: center)
    }

    // MARK: - Magnetic Target Lookup Near Cursor

    func interactiveElementRectsNearCursor(_ cursorCG: CGPoint, radius: CGFloat = 135) -> [CGRect] {
        guard isTrusted, let (_, window) = frontmostWindowElement(),
              let winFrame = elementCGFrame(window),
              winFrame.insetBy(dx: -40, dy: -40).contains(cursorCG) else { return [] }

        let searchBox = CGRect(x: cursorCG.x - radius, y: cursorCG.y - radius, width: radius * 2, height: radius * 2)
        var rects: [CGRect] = []
        let roles: Set<String> = [
            "AXButton", "AXLink", "AXTextField", "AXTextArea", "AXSearchField",
            "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXTabButton", "AXMenuButton"
        ]

        walkVisibleTree(root: window, windowFrame: searchBox, maxDepth: 28, maxVisited: 700) { el, frame in
            guard rects.count < 18 else { return .stop }
            guard let role = self.stringAttribute(el, kAXRoleAttribute) else { return .descend }
            if role == "AXStaticText" || role == "AXImage" { return .skipChildren }

            if let frame,
               frame.intersects(searchBox),
               frame.width >= 12, frame.height >= 12, frame.width <= 420, frame.height <= 140,
               (roles.contains(role) || self.hasAction(el, kAXPressAction)) {
                rects.append(frame)
                return .skipChildren
            }
            return .descend
        }
        return rects
    }

    // MARK: - AX Deep Visible-Pruned Walker

    private enum WalkDirective {
        case descend
        case skipChildren
        case stop
    }

    /// DFS with visible-bounds pruning — reaches deep Electron/React/Web DOM buttons & inputs (depth 20-35)
    /// in milliseconds by skipping subtrees scrolled outside the window frame.
    private func walkVisibleTree(
        root: AXUIElement,
        windowFrame: CGRect,
        maxDepth: Int,
        maxVisited: Int,
        visitor: (AXUIElement, CGRect?) -> WalkDirective
    ) {
        var stack: [(AXUIElement, Int)] = [(root, 0)]
        var visited = 0

        while let (el, depth) = stack.popLast(), visited < maxVisited {
            visited += 1
            let frame = elementCGFrame(el)

            // Prune entire off-screen subtrees (huge speedup for long chat threads & webpages)
            if depth > 1, let frame, frame.width > 1, frame.height > 1, !frame.intersects(windowFrame) {
                continue
            }

            let directive = visitor(el, frame)
            switch directive {
            case .stop:
                return
            case .skipChildren:
                continue
            case .descend:
                break
            }

            if depth >= maxDepth { continue }

            // Prefer AXVisibleChildren ONLY when non-empty (Chromium often returns empty [] on AXGroup/AXWebArea!)
            let visibleChildren = copyElementArrayAttribute(el, kAXVisibleChildrenAttribute)
            let children: [AXUIElement]? = (visibleChildren?.isEmpty == false)
                ? visibleChildren
                : copyElementArrayAttribute(el, kAXChildrenAttribute)
            if let children, !children.isEmpty {
                for child in children.reversed() {
                    stack.append((child, depth + 1))
                }
            }
        }
    }

    // MARK: - AX Helpers

    private func isEditableInput(element: AXUIElement, role: String, subrole: String) -> Bool {
        // Never treat structural containers or non-text controls as editable inputs
        let containerRoles: Set<String> = [
            "AXWindow", "AXWebArea", "AXScrollArea", "AXSplitGroup", "AXToolbar",
            "AXList", "AXTable", "AXOutline", "AXMenu", "AXMenuBar", "AXTabGroup",
            "AXSlider", "AXScrollBar", "AXCheckBox", "AXRadioButton", "AXButton",
            "AXLink", "AXImage", "AXStaticText", "AXHeading", "AXRow", "AXOutlineRow",
            "AXCell", "AXColumn", "AXApplication"
        ]
        if containerRoles.contains(role) {
            return false
        }

        // Standard native & Chromium/Electron text input roles
        if role == "AXTextArea" || role == "AXTextField" || role == "AXSearchField" || role == "AXComboBox" {
            // Skip explicitly disabled inputs
            var enabledRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &enabledRef) == .success,
               let enabled = enabledRef as? Bool, !enabled {
                return false
            }
            return true
        }

        let lowerSub = subrole.lowercased()
        if lowerSub == "axsearchfield" || lowerSub == "axtextfield" || lowerSub.contains("contenteditable") {
            return true
        }

        // Chromium/Electron contenteditable divs sometimes report AXGroup with an explicit textbox/text-entry roleDescription
        let roleDesc = (stringAttribute(element, kAXRoleDescriptionAttribute) ?? "").lowercased()
        if roleDesc == "text entry area" || roleDesc == "textbox" || roleDesc == "text field"
            || roleDesc == "search text field" || roleDesc == "text editor" {
            return true
        }

        return false
    }

    private func hasAction(_ element: AXUIElement, _ action: String) -> Bool {
        var actionsRef: CFArray?
        guard AXUIElementCopyActionNames(element, &actionsRef) == .success,
              let actions = actionsRef as? [String] else { return false }
        return actions.contains(action)
    }

    private func copyElementAttribute(_ element: AXUIElement, _ attr: String) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success, let ref else { return nil }
        return (ref as! AXUIElement)
    }

    private func copyElementArrayAttribute(_ element: AXUIElement, _ attr: String) -> [AXUIElement]? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success,
              let arr = ref as? [AXUIElement] else { return nil }
        return arr
    }

    private func stringAttribute(_ element: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    private func bestLabel(for element: AXUIElement) -> String {
        for attr in [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute] {
            if let s = stringAttribute(element, attr), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return s.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return ""
    }

    func elementCGFrame(_ element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef else { return nil }

        var pos = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &pos),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &size) else { return nil }
        if size.width <= 0 || size.height <= 0 { return nil }
        return CGRect(origin: pos, size: size)
    }
}
