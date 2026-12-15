import AppKit
import SwiftUI

final class NonActivatingOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(frame: CGRect) {
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        animationBehavior = .none
    }
}

@MainActor
final class OverlayCoordinator {
    private let appState: AppState

    private var gridPanel: NonActivatingOverlayPanel?
    private var vimiumPanel: NonActivatingOverlayPanel?
    private var touchpadPanel: NonActivatingOverlayPanel?
    private var dictationPanel: NonActivatingOverlayPanel?
    private var textInputPanel: NonActivatingOverlayPanel?
    private var clipboardPanel: NonActivatingOverlayPanel?
    private var cheatSheetPanel: NonActivatingOverlayPanel?
    private var toastPanel: NonActivatingOverlayPanel?

    init(appState: AppState) {
        self.appState = appState
    }

    func syncOverlays() {
        syncGridOverlay()
        syncVimiumOverlay()
        syncTouchpadOverlay()
        syncDictationOverlay()
        syncTextInputOverlay()
        syncClipboardOverlay()
        syncCheatSheetOverlay()
        syncToastOverlay()
    }

    private func ensurePanel<V: View>(
        _ slot: inout NonActivatingOverlayPanel?,
        frame: CGRect,
        visible: Bool,
        rootView: () -> V
    ) {
        if !visible {
            slot?.orderOut(nil)
            return
        }
        if let existing = slot {
            if existing.frame != frame {
                existing.setFrame(frame, display: true)
            }
            if !existing.isVisible {
                existing.orderFrontRegardless()
            }
            return
        }
        let panel = NonActivatingOverlayPanel(frame: frame)
        let hosting = NSHostingView(rootView: rootView())
        hosting.frame = CGRect(origin: .zero, size: frame.size)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        panel.orderFrontRegardless()
        slot = panel
    }

    private func syncGridOverlay() {
        let screens = NSScreen.screens
        let idx = max(0, min(screens.count - 1, appState.gridState.screenIndex))
        let screen = screens.isEmpty ? nil : screens[idx]
        let frame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        ensurePanel(&gridPanel, frame: frame, visible: appState.mode == .grid) {
            GlassGridOverlayView(appState: appState)
        }
    }

    private func syncVimiumOverlay() {
        let screen = appState.vimiumState.screen ?? NSScreen.main ?? NSScreen.screens.first
        let frame = screen?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        ensurePanel(&vimiumPanel, frame: frame, visible: appState.mode == .vimiumHints) {
            VimiumHintsOverlayView(appState: appState)
        }
    }

    private func syncTouchpadOverlay() {
        // Span full screen of the highlighted window (or main screen)
        let targetScreen: NSScreen?
        if let win = appState.touchpadMapState.highlightedWindow {
            let center = CGPoint(x: win.appKitFrame.midX, y: win.appKitFrame.midY)
            targetScreen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main
        } else {
            targetScreen = NSScreen.main ?? NSScreen.screens.first
        }
        let frame = targetScreen?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        ensurePanel(&touchpadPanel, frame: frame, visible: appState.touchpadMapState.isActive) {
            TouchpadMapOverlayView(appState: appState)
        }
    }

    private func syncDictationOverlay() {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let sf = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let width: CGFloat = 560
        let height: CGFloat = 120
        let frame = CGRect(
            x: sf.midX - width / 2,
            y: sf.minY + 34,
            width: width,
            height: height
        )
        ensurePanel(&dictationPanel, frame: frame, visible: appState.dictationState.isListening) {
            DictationHUDView(appState: appState)
        }
    }

    private func syncTextInputOverlay() {
        let shouldShow = appState.isInTextInput
            && appState.mode == .normal
            && !appState.dictationState.isListening
            && !appState.touchpadMapState.isActive
            && !appState.showCheatSheet
        let screen = NSScreen.main ?? NSScreen.screens.first
        let sf = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let width: CGFloat = 650
        let height: CGFloat = 44
        let frame = CGRect(
            x: sf.midX - width / 2,
            y: sf.minY + 14,
            width: width,
            height: height
        )
        ensurePanel(&textInputPanel, frame: frame, visible: shouldShow) {
            TextInputHUDView(appState: appState)
        }
    }

    private func syncClipboardOverlay() {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let sf = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size: CGFloat = 460
        let frame = CGRect(
            x: sf.midX - size / 2,
            y: sf.midY - size / 2,
            width: size,
            height: size
        )
        ensurePanel(&clipboardPanel, frame: frame, visible: appState.mode == .clipboardRing) {
            ClipboardRingOverlayView(appState: appState)
        }
    }

    private func syncCheatSheetOverlay() {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let sf = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let width: CGFloat = min(840, sf.width - 60)
        let height: CGFloat = min(560, sf.height - 60)
        let frame = CGRect(
            x: sf.midX - width / 2,
            y: sf.midY - height / 2,
            width: width,
            height: height
        )
        ensurePanel(&cheatSheetPanel, frame: frame, visible: appState.showCheatSheet) {
            CheatSheetOverlayView(appState: appState)
        }
    }

    private func syncToastOverlay() {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let sf = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let width: CGFloat = 420
        let height: CGFloat = 84
        let frame = CGRect(
            x: sf.midX - width / 2,
            y: sf.maxY - height - 22,
            width: width,
            height: height
        )
        ensurePanel(&toastPanel, frame: frame, visible: appState.toast != nil) {
            ToastOverlayView(appState: appState)
        }
    }
}
