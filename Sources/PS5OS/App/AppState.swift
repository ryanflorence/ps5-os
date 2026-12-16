import AppKit
import ApplicationServices
import Combine
import Foundation
import SwiftUI

enum OSMode: String, Equatable {
    case normal = "Normal"
    case grid = "12×12 Glass Grid"
    case vimiumHints = "Quick Jump"
    case touchpadMap = "Touchpad Window Map"
    case clipboardRing = "Clipboard Ring"
    case couchLock = "Couch Lock"
}

enum HeldLayer: String, Equatable {
    case none = "Default"
    case osLayer = "L1 · OS / Windows"
    case appFocus = "R1 · Apps / Focus"
    case editPrecision = "L2 · Fine / Edit"
    case dictation = "R2 · Dictation"
}

enum PSButtonSymbol: String, CaseIterable, Hashable {
    case up = "↑"
    case down = "↓"
    case left = "←"
    case right = "→"
    case cross = "✕"
    case circle = "○"
    case square = "□"
    case triangle = "△"

    var isDPad: Bool {
        switch self {
        case .up, .down, .left, .right: return true
        case .cross, .circle, .square, .triangle: return false
        }
    }

    var accentColor: Color {
        switch self {
        case .cross: return Color(red: 0.48, green: 0.68, blue: 1.0)
        case .circle: return Color(red: 1.0, green: 0.45, blue: 0.48)
        case .square: return Color(red: 0.96, green: 0.56, blue: 0.85)
        case .triangle: return Color(red: 0.34, green: 0.90, blue: 0.72)
        case .up, .down, .left, .right: return Color.white
        }
    }
}

struct GridCoord: Equatable, Hashable {
    var col: Int
    var row: Int

    func clamped() -> GridCoord {
        GridCoord(col: max(0, min(11, col)), row: max(0, min(11, row)))
    }
}

struct GridSelection: Equatable {
    var start: GridCoord
    var end: GridCoord

    var minCol: Int { min(start.col, end.col) }
    var maxCol: Int { max(start.col, end.col) }
    var minRow: Int { min(start.row, end.row) }
    var maxRow: Int { max(start.row, end.row) }

    var cols: Int { maxCol - minCol + 1 }
    var rows: Int { maxRow - minRow + 1 }

    var friendlyLabel: String {
        let size = "\(cols)×\(rows)"
        if cols == 12 && rows == 12 { return "\(size) · Full Screen" }
        if rows == 12 {
            if minCol == 0 && cols == 6 { return "\(size) · Left Half" }
            if minCol == 6 && cols == 6 { return "\(size) · Right Half" }
            if minCol == 0 && cols == 4 { return "\(size) · Left Third" }
            if minCol == 4 && cols == 4 { return "\(size) · Center Third" }
            if minCol == 8 && cols == 4 { return "\(size) · Right Third" }
            if minCol == 0 && cols == 8 { return "\(size) · Left Two-Thirds" }
            if minCol == 4 && cols == 8 { return "\(size) · Right Two-Thirds" }
            if minCol == 0 && cols == 3 { return "\(size) · Left Quarter" }
            if minCol == 9 && cols == 3 { return "\(size) · Right Quarter" }
            if minCol == 2 && cols == 8 { return "\(size) · Center 67%" }
        }
        if cols == 12 {
            if minRow == 0 && rows == 6 { return "\(size) · Top Half" }
            if minRow == 6 && rows == 6 { return "\(size) · Bottom Half" }
        }
        if cols == 6 && rows == 6 {
            let v = minRow == 0 ? "Top" : (minRow == 6 ? "Bottom" : "Mid")
            let h = minCol == 0 ? "Left" : (minCol == 6 ? "Right" : "Center")
            return "\(size) · \(v)-\(h) Quarter"
        }
        let wPct = Int(round(Double(cols) / 12.0 * 100.0))
        let hPct = Int(round(Double(rows) / 12.0 * 100.0))
        return "\(size) · \(wPct)% × \(hPct)%"
    }
}

struct WindowDescriptor: Identifiable, Equatable {
    let id: CGWindowID
    let ownerPID: pid_t
    let ownerName: String
    let title: String
    /// Frame in CG global display coordinates (top-left origin of primary display).
    let cgFrame: CGRect
    /// Frame in AppKit screen coordinates (bottom-left origin of primary display).
    let appKitFrame: CGRect
    let layer: Int

    var displayTitle: String {
        if title.isEmpty { return ownerName }
        return "\(ownerName) — \(title)"
    }
}

struct GridState: Equatable {
    var screenIndex: Int = 0
    var focus: GridCoord = GridCoord(col: 0, row: 0)
    var anchor: GridCoord? = nil
    var isHoldingCross: Bool = false
    var targetWindow: WindowDescriptor? = nil
    var targetWindowGridRect: GridSelection? = nil
    var neighborWindows: [WindowDescriptor] = []
    var availableWindows: [WindowDescriptor] = []
    var selectedWindowIdx: Int = 0

    var activeSelection: GridSelection {
        if let anchor {
            return GridSelection(start: anchor, end: focus)
        }
        return GridSelection(start: focus, end: focus)
    }
}

struct VimiumTarget: Identifiable {
    let id = UUID()
    let element: AXUIElement
    let role: String
    let title: String
    /// Screen frame in AppKit coordinates (bottom-left origin).
    let appKitFrame: CGRect
    /// Screen frame in CG coordinates (top-left origin).
    let cgFrame: CGRect
    let first: PSButtonSymbol
    let second: PSButtonSymbol
    let isTextInput: Bool
}

struct VimiumState {
    var targets: [VimiumTarget] = []
    var firstInput: PSButtonSymbol? = nil
    var screen: NSScreen? = nil

    var visibleTargets: [VimiumTarget] {
        guard let firstInput else { return targets }
        return targets.filter { $0.first == firstInput }
    }
}

struct TouchpadMapState: Equatable {
    var isActive: Bool = false
    var normalizedX: CGFloat = 0.5
    var normalizedY: CGFloat = 0.5
    var highlightedWindow: WindowDescriptor? = nil
    var cursorScreenPoint: CGPoint = .zero
}

struct DictationState: Equatable {
    var isListening: Bool = false
    var isHandsFree: Bool = false
    var willAutoSend: Bool = false
    var triggerProgress: Double = 0
    var partialTranscript: String = ""
    var audioLevel: Double = 0
    var statusText: String = "Listening…"
    var lastInjectedText: String = ""
    var lastInjectedAt: Date? = nil
}

struct ClipboardEntry: Identifiable, Equatable {
    let id = UUID()
    let preview: String
    let fullText: String?
    let hasImage: Bool
    let timestamp: Date
}

struct ClipboardRingState: Equatable {
    var isActive: Bool = false
    var entries: [ClipboardEntry] = []
    var selectedIndex: Int = 0
}

struct ToastBanner: Equatable {
    let id = UUID()
    let icon: String
    let title: String
    let subtitle: String?
}

@MainActor
final class AppState: ObservableObject {
    // Controller status
    @Published var isConnected: Bool = false
    @Published var controllerName: String = "No DualSense Connected"
    @Published var isDualSense: Bool = false
    @Published var batteryLevel: Float = -1
    @Published var hidSideChannelActive: Bool = false

    // Modes & layers
    @Published var mode: OSMode = .normal
    @Published var heldLayer: HeldLayer = .none
    @Published var isInTextInput: Bool = false
    @Published var showCheatSheet: Bool = false
    @Published var activeAppName: String = ""

    // Feature states
    @Published var gridState = GridState()
    @Published var vimiumState = VimiumState()
    @Published var touchpadMapState = TouchpadMapState()
    @Published var dictationState = DictationState()
    @Published var clipboardRingState = ClipboardRingState()
    @Published var toast: ToastBanner? = nil

    // Live input telemetry (for Menu Bar / Cheat Sheet visualizer)
    @Published var leftStick = CGPoint.zero
    @Published var rightStick = CGPoint.zero
    @Published var l2Value: Float = 0
    @Published var r2Value: Float = 0

    // Permissions
    @Published var accessibilityGranted: Bool = false
    @Published var microphoneGranted: Bool = false
    @Published var speechGranted: Bool = false

    // User settings
    @Published var cursorSpeed: Double = 1.0 {
        didSet { UserDefaults.standard.set(cursorSpeed, forKey: "ps5os.cursorSpeed") }
    }
    @Published var scrollSpeed: Double = 1.0 {
        didSet { UserDefaults.standard.set(scrollSpeed, forKey: "ps5os.scrollSpeed") }
    }
    @Published var fineCursorScale: Double = 0.22 {
        didSet { UserDefaults.standard.set(fineCursorScale, forKey: "ps5os.fineCursorScale") }
    }
    @Published var gyroEnabled: Bool = true {
        didSet { UserDefaults.standard.set(gyroEnabled, forKey: "ps5os.gyroEnabled") }
    }
    @Published var gyroSensitivity: Double = 1.0 {
        didSet { UserDefaults.standard.set(gyroSensitivity, forKey: "ps5os.gyroSensitivity") }
    }
    @Published var magnetismEnabled: Bool = true {
        didSet { UserDefaults.standard.set(magnetismEnabled, forKey: "ps5os.magnetismEnabled") }
    }
    @Published var hapticsEnabled: Bool = true {
        didSet { UserDefaults.standard.set(hapticsEnabled, forKey: "ps5os.hapticsEnabled") }
    }
    @Published var adaptiveTriggersEnabled: Bool = true {
        didSet { UserDefaults.standard.set(adaptiveTriggersEnabled, forKey: "ps5os.adaptiveTriggersEnabled") }
    }
    @Published var gridGapPixels: Double = 10 {
        didSet { UserDefaults.standard.set(gridGapPixels, forKey: "ps5os.gridGapPixels") }
    }
    @Published var windowSwitchFeedback: WindowSwitchFeedbackStyle = .controllerTick {
        didSet { UserDefaults.standard.set(windowSwitchFeedback.rawValue, forKey: "ps5os.windowSwitchFeedback") }
    }
    @Published var enabled: Bool = true

    private var toastDismissTask: Task<Void, Never>?

    init() {
        let d = UserDefaults.standard
        if d.object(forKey: "ps5os.cursorSpeed") != nil { cursorSpeed = d.double(forKey: "ps5os.cursorSpeed") }
        if d.object(forKey: "ps5os.scrollSpeed") != nil { scrollSpeed = d.double(forKey: "ps5os.scrollSpeed") }
        if d.object(forKey: "ps5os.fineCursorScale") != nil { fineCursorScale = d.double(forKey: "ps5os.fineCursorScale") }
        if d.object(forKey: "ps5os.gyroEnabled") != nil { gyroEnabled = d.bool(forKey: "ps5os.gyroEnabled") }
        if d.object(forKey: "ps5os.gyroSensitivity") != nil { gyroSensitivity = d.double(forKey: "ps5os.gyroSensitivity") }
        if d.object(forKey: "ps5os.magnetismEnabled") != nil { magnetismEnabled = d.bool(forKey: "ps5os.magnetismEnabled") }
        if d.object(forKey: "ps5os.hapticsEnabled") != nil { hapticsEnabled = d.bool(forKey: "ps5os.hapticsEnabled") }
        if d.object(forKey: "ps5os.adaptiveTriggersEnabled") != nil { adaptiveTriggersEnabled = d.bool(forKey: "ps5os.adaptiveTriggersEnabled") }
        if d.object(forKey: "ps5os.gridGapPixels") != nil { gridGapPixels = d.double(forKey: "ps5os.gridGapPixels") }
        if let raw = d.string(forKey: "ps5os.windowSwitchFeedback"),
           let style = WindowSwitchFeedbackStyle(rawValue: raw) {
            windowSwitchFeedback = style
        }
    }

    func showToast(icon: String, title: String, subtitle: String? = nil, duration: TimeInterval = 1.6) {
        toastDismissTask?.cancel()
        toast = ToastBanner(icon: icon, title: title, subtitle: subtitle)
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    func refreshPermissions() {
        accessibilityGranted = AXIsProcessTrusted()
    }
}
