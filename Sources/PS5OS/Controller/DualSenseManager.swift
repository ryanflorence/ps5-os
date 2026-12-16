import Foundation
import GameController

struct ControllerSnapshot {
    let timestamp: TimeInterval
    let dt: TimeInterval

    // Sticks (-1...1, Y positive = UP)
    let leftX: Float
    let leftY: Float
    let rightX: Float
    let rightY: Float

    // Triggers (0...1)
    let l2: Float
    let r2: Float

    // Buttons
    var cross: Bool
    var circle: Bool
    var square: Bool
    var triangle: Bool

    var dpadUp: Bool
    var dpadDown: Bool
    var dpadLeft: Bool
    var dpadRight: Bool

    var l1: Bool
    var r1: Bool
    var l3: Bool
    var r3: Bool

    var create: Bool    // GCExtendedGamepad.buttonOptions (left of touchpad)
    var options: Bool   // GCExtendedGamepad.buttonMenu (right of touchpad)
    var psButton: Bool  // GCExtendedGamepad.buttonHome
    var muteButton: Bool

    // Touchpad
    let touchpadClick: Bool
    let touchpadTouched: Bool
    /// Normalized 0...1 (left -> right)
    let touchpadX: CGFloat
    /// Normalized 0...1 (top -> bottom)
    let touchpadY: CGFloat

    // Gyro rotation rate (rad/s) & acceleration (G, used for world-space gravity projection)
    let gyroX: Double
    let gyroY: Double
    let gyroZ: Double
    let accelX: Double
    let accelY: Double
    let accelZ: Double
}

@MainActor
final class DualSenseManager {
    private let appState: AppState
    let feedback: HapticsAndLEDs
    private let hidMonitor = DualSenseHIDMonitor()

    private var activeController: GCController?
    private var pollTimer: DispatchSourceTimer?
    private var lastTickTime: TimeInterval = ProcessInfo.processInfo.systemUptime
    private var lastTouchpadNonZeroTime: TimeInterval = 0
    private var lastTouchpadCoord = CGPoint(x: 0.5, y: 0.5)

    var onSnapshot: ((ControllerSnapshot) -> Void)?

    init(appState: AppState, feedback: HapticsAndLEDs) {
        self.appState = appState
        self.feedback = feedback
    }

    func start() {
        GCController.shouldMonitorBackgroundEvents = true

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(controllerDidConnect(_:)),
            name: .GCControllerDidConnect,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(controllerDidDisconnect(_:)),
            name: .GCControllerDidDisconnect,
            object: nil
        )

        hidMonitor.onActiveChanged = { [weak self] active in
            Task { @MainActor in
                self?.appState.hidSideChannelActive = active
            }
        }
        hidMonitor.start()

        if let existing = GCController.controllers().first {
            attach(controller: existing)
        } else {
            GCController.startWirelessControllerDiscovery(completionHandler: nil)
        }

        startPollLoop()
    }

    func stop() {
        pollTimer?.cancel()
        pollTimer = nil
        hidMonitor.stop()
        feedback.detach()
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func controllerDidConnect(_ notification: Notification) {
        guard let controller = notification.object as? GCController else { return }
        attach(controller: controller)
    }

    @objc private func controllerDidDisconnect(_ notification: Notification) {
        guard let controller = notification.object as? GCController else { return }
        if controller === activeController {
            activeController = nil
            feedback.detach()
            appState.isConnected = false
            appState.isDualSense = false
            appState.controllerName = "No DualSense Connected"
            appState.batteryLevel = -1
            appState.showToast(icon: "gamecontroller", title: "Controller Disconnected")

            if let fallback = GCController.controllers().first(where: { $0 !== controller }) {
                attach(controller: fallback)
            }
        }
    }

    private func attach(controller: GCController) {
        activeController = controller
        controller.motion?.sensorsActive = appState.gyroEnabled

        let isDS = controller.extendedGamepad is GCDualSenseGamepad
        appState.isConnected = true
        appState.isDualSense = isDS
        appState.controllerName = controller.vendorName ?? (isDS ? "DualSense Wireless Controller" : "Game Controller")
        appState.batteryLevel = controller.battery?.batteryLevel ?? -1

        feedback.hapticsEnabled = appState.hapticsEnabled
        feedback.adaptiveTriggersEnabled = appState.adaptiveTriggersEnabled
        feedback.attach(controller: controller)
        feedback.play(.confirm)

        appState.showToast(
            icon: "gamecontroller.fill",
            title: appState.controllerName,
            subtitle: isDS ? "Adaptive Triggers · HD Haptics · Gyro Ready" : "Connected"
        )
    }

    func setMotionSensorsActive(_ active: Bool) {
        activeController?.motion?.sensorsActive = active
    }

    private func startPollLoop() {
        pollTimer?.cancel()
        lastTickTime = ProcessInfo.processInfo.systemUptime

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .microseconds(8333), leeway: .microseconds(1000))
        timer.setEventHandler { [weak self] in
            self?.tick()
        }
        timer.resume()
        pollTimer = timer
    }

    private func tick() {
        guard let controller = activeController,
              let gp = controller.extendedGamepad else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let dt = max(0.001, min(0.05, now - lastTickTime))
        lastTickTime = now

        if let battery = controller.battery {
            let level = battery.batteryLevel
            if abs(level - appState.batteryLevel) > 0.02 {
                appState.batteryLevel = level
            }
        }

        let ds = gp as? GCDualSenseGamepad
        let hid = hidMonitor.latest
        let hidFresh = hidMonitor.isActive && (now - hid.lastReportTimestamp) < 0.25

        // Resolve touchpad state: prefer hardware HID contact bit when active, otherwise GameController touchpadPrimary.
        let touchActive: Bool
        let touchX: CGFloat
        let touchY: CGFloat

        if hidFresh {
            touchActive = hid.touchActive
            touchX = hid.touchX
            touchY = hid.touchY
            if touchActive {
                lastTouchpadCoord = CGPoint(x: touchX, y: touchY)
            }
        } else if let pad = ds?.touchpadPrimary {
            let gx = pad.xAxis.value
            let gy = pad.yAxis.value
            let isNonZero = abs(gx) > 0.0005 || abs(gy) > 0.0005
            if isNonZero {
                lastTouchpadNonZeroTime = now
                lastTouchpadCoord = CGPoint(
                    x: max(0, min(1, CGFloat((gx + 1.0) * 0.5))),
                    y: max(0, min(1, CGFloat((1.0 - gy) * 0.5)))
                )
            }
            let buttonTouched = ds?.touchpadButton.isTouched ?? false
            touchActive = isNonZero || buttonTouched || ((now - lastTouchpadNonZeroTime) < 0.045 && lastTouchpadNonZeroTime > 0)
            touchX = lastTouchpadCoord.x
            touchY = lastTouchpadCoord.y
        } else {
            touchActive = false
            touchX = 0.5
            touchY = 0.5
        }

        let rot = controller.motion?.rotationRate ?? GCRotationRate(x: 0, y: 0, z: 0)
        let acc = controller.motion?.acceleration ?? GCAcceleration(x: 0, y: 0, z: -1)

        let snapshot = ControllerSnapshot(
            timestamp: now,
            dt: dt,
            leftX: gp.leftThumbstick.xAxis.value,
            leftY: gp.leftThumbstick.yAxis.value,
            rightX: gp.rightThumbstick.xAxis.value,
            rightY: gp.rightThumbstick.yAxis.value,
            l2: gp.leftTrigger.value,
            r2: gp.rightTrigger.value,
            cross: gp.buttonA.isPressed,
            circle: gp.buttonB.isPressed,
            square: gp.buttonX.isPressed,
            triangle: gp.buttonY.isPressed,
            dpadUp: gp.dpad.up.isPressed,
            dpadDown: gp.dpad.down.isPressed,
            dpadLeft: gp.dpad.left.isPressed,
            dpadRight: gp.dpad.right.isPressed,
            l1: gp.leftShoulder.isPressed,
            r1: gp.rightShoulder.isPressed,
            l3: gp.leftThumbstickButton?.isPressed ?? false,
            r3: gp.rightThumbstickButton?.isPressed ?? false,
            create: gp.buttonOptions?.isPressed ?? false,
            options: gp.buttonMenu.isPressed,
            psButton: gp.buttonHome?.isPressed ?? false,
            muteButton: hidFresh ? hid.muteButtonPressed : false,
            touchpadClick: ds?.touchpadButton.isPressed ?? false,
            touchpadTouched: touchActive,
            touchpadX: touchX,
            touchpadY: touchY,
            gyroX: rot.x,
            gyroY: rot.y,
            gyroZ: rot.z,
            accelX: acc.x,
            accelY: acc.y,
            accelZ: acc.z
        )

        // Update live telemetry only when visibly changed to keep SwiftUI overhead near zero
        if abs(CGFloat(snapshot.leftX) - appState.leftStick.x) > 0.02 || abs(CGFloat(snapshot.leftY) - appState.leftStick.y) > 0.02 {
            appState.leftStick = CGPoint(x: CGFloat(snapshot.leftX), y: CGFloat(snapshot.leftY))
        }
        if abs(CGFloat(snapshot.rightX) - appState.rightStick.x) > 0.02 || abs(CGFloat(snapshot.rightY) - appState.rightStick.y) > 0.02 {
            appState.rightStick = CGPoint(x: CGFloat(snapshot.rightX), y: CGFloat(snapshot.rightY))
        }
        if abs(snapshot.l2 - appState.l2Value) > 0.02 { appState.l2Value = snapshot.l2 }
        if abs(snapshot.r2 - appState.r2Value) > 0.02 { appState.r2Value = snapshot.r2 }

        onSnapshot?(snapshot)
    }
}
