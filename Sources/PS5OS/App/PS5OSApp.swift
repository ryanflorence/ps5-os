import AppKit
import Combine
import SwiftUI

@main
struct PS5OSMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = PS5OSAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class PS5OSAppDelegate: NSObject, NSApplicationDelegate {
    private let appState = AppState()
    private let feedback = HapticsAndLEDs()
    private let sounds = SoundEffects()
    private let events = EventSynthesizer()
    private let windows = WindowInspector()

    private lazy var ax = AccessibilityEngine(events: events)
    private lazy var cursor = CursorEngine(appState: appState, events: events, ax: ax, feedback: feedback)
    private lazy var dictation = DictationEngine(appState: appState, events: events, feedback: feedback)
    private lazy var clipboard = ClipboardHistory(appState: appState, events: events)
    private lazy var controller = DualSenseManager(appState: appState, feedback: feedback)
    private lazy var overlays = OverlayCoordinator(appState: appState)
    private lazy var router = InputRouter(
        appState: appState,
        events: events,
        ax: ax,
        windows: windows,
        cursor: cursor,
        dictation: dictation,
        clipboard: clipboard,
        feedback: feedback,
        sounds: sounds
    )

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var cancellables: Set<AnyCancellable> = []
    private var permissionTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusBar()
        bindStateObservers()

        appState.refreshPermissions()
        dictation.refreshPermissionStatus()
        if !appState.accessibilityGranted {
            ax.promptForAccessibilityIfNeeded()
        }

        clipboard.start()
        controller.onSnapshot = { [weak self] snapshot in
            self?.router.process(snapshot)
        }
        controller.start()

        // Eagerly enable AXManualAccessibility whenever the user switches to an Electron/Chromium app (e.g. T3 Code)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.ax.warmFrontmostAppAccessibility()
            }
        }
        ax.warmFrontmostAppAccessibility()

        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.appState.refreshPermissions()
                self?.dictation.refreshPermissionStatus()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionTimer?.invalidate()
        clipboard.stop()
        controller.stop()
    }

    private func setupStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = item.button {
            btn.image = NSImage(systemSymbolName: "gamecontroller.fill", accessibilityDescription: "PS5 OS")
            btn.image?.isTemplate = true
            btn.action = #selector(togglePopover(_:))
            btn.target = self
        }
        statusItem = item

        let pop = NSPopover()
        pop.behavior = .transient
        pop.contentViewController = NSHostingController(
            rootView: MenuBarPopoverView(
                appState: appState,
                onRequestAccessibility: { [weak self] in
                    self?.ax.promptForAccessibilityIfNeeded()
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                },
                onRequestDictationPermissions: { [weak self] in
                    Task { @MainActor in
                        let ok = await self?.dictation.requestPermissions() ?? false
                        if !ok, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                },
                onToggleGrid: { [weak self] in
                    self?.popover?.performClose(nil)
                    if self?.appState.mode == .grid {
                        self?.appState.mode = .normal
                        self?.feedback.setLightbar(.normal)
                    } else {
                        self?.router.enterGridMode(preselectedWindow: nil)
                    }
                },
                onToggleCouchLock: { [weak self] in
                    self?.router.toggleCouchLock()
                },
                onToggleHandsFreeDictation: { [weak self] in
                    self?.popover?.performClose(nil)
                    self?.router.toggleHandsFreeDictation()
                },
                onPreviewWindowSound: { [weak self] style in
                    guard let self else { return }
                    switch style {
                    case .controllerTick:
                        self.feedback.play(.controllerPaperTick)
                    case .controllerPaper:
                        self.feedback.play(.controllerPaperBrush)
                    default:
                        self.sounds.playWindowSwitch(style: style)
                    }
                },
                onTestHaptics: { [weak self] in
                    self?.feedback.play(.confirm)
                    self?.feedback.pulseLightbar(.successPulse, duration: 0.5)
                },
                onQuit: {
                    NSApp.terminate(nil)
                }
            )
        )
        popover = pop
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let btn = statusItem?.button, let pop = popover else { return }
        if pop.isShown {
            pop.performClose(sender)
        } else {
            appState.refreshPermissions()
            dictation.refreshPermissionStatus()
            pop.show(relativeTo: btn.bounds, of: btn, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func bindStateObservers() {
        Publishers.MergeMany(
            appState.$mode.map { _ in () }.eraseToAnyPublisher(),
            appState.$isInTextInput.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            appState.$showCheatSheet.map { _ in () }.eraseToAnyPublisher(),
            appState.$toast.map { _ in () }.eraseToAnyPublisher(),
            appState.$isConnected.map { _ in () }.eraseToAnyPublisher(),
            appState.$touchpadMapState.map { ($0.isActive, $0.highlightedWindow?.id) }.removeDuplicates(by: ==).map { _ in () }.eraseToAnyPublisher(),
            appState.$dictationState.map(\.isListening).removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            appState.$gridState.map(\.screenIndex).removeDuplicates().map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in
            guard let self else { return }
            self.overlays.syncOverlays()
            self.updateStatusIcon()
        }
        .store(in: &cancellables)

        appState.$hapticsEnabled
            .sink { [weak self] enabled in
                self?.feedback.hapticsEnabled = enabled
            }
            .store(in: &cancellables)

        appState.$adaptiveTriggersEnabled
            .sink { [weak self] enabled in
                self?.feedback.adaptiveTriggersEnabled = enabled
            }
            .store(in: &cancellables)

        appState.$gyroEnabled
            .sink { [weak self] enabled in
                self?.controller.setMotionSensorsActive(enabled)
            }
            .store(in: &cancellables)
    }

    private func updateStatusIcon() {
        guard let btn = statusItem?.button else { return }
        let symbol: String
        if !appState.isConnected {
            symbol = "gamecontroller"
        } else if appState.mode == .couchLock {
            symbol = "moon.zzz.fill"
        } else if appState.dictationState.isListening {
            symbol = "mic.fill"
        } else if appState.mode == .grid {
            symbol = "square.grid.3x3.fill"
        } else {
            symbol = "gamecontroller.fill"
        }
        if btn.image?.accessibilityDescription != symbol {
            let img = NSImage(systemSymbolName: symbol, accessibilityDescription: symbol)
            img?.isTemplate = true
            btn.image = img
        }
    }
}
