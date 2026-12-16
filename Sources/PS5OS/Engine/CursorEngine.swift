import CoreGraphics
import Foundation

@MainActor
final class CursorEngine {
    private let appState: AppState
    private let events: EventSynthesizer
    private let ax: AccessibilityEngine
    private let feedback: HapticsAndLEDs

    private var cachedMagnetTargets: [CGRect] = []
    private var lastMagnetScanTime: TimeInterval = 0
    private var activeMagnetRect: CGRect? = nil

    // Floating-point sub-pixel cursor accumulator so slow L2 fine movement, gyro micro-aim, and dragging never stall
    private var subpixelX: Double = 0
    private var subpixelY: Double = 0

    // World-space gyro calibration & gravity tracking (Steam Deck / Player Space style)
    private var gravX: Double = 0
    private var gravY: Double = 0
    private var gravZ: Double = -1
    private var gyroBiasX: Double = 0
    private var gyroBiasY: Double = 0
    private var gyroBiasZ: Double = 0
    private var smoothGyroDX: Double = 0
    private var smoothGyroDY: Double = 0

    private var scrollAccumX: Double = 0
    private var scrollAccumY: Double = 0

    init(appState: AppState, events: EventSynthesizer, ax: AccessibilityEngine, feedback: HapticsAndLEDs) {
        self.appState = appState
        self.events = events
        self.ax = ax
        self.feedback = feedback
    }

    func updateCursor(snapshot: ControllerSnapshot, precisionADS: Bool, disableMagnetism: Bool = false) {
        let dt = snapshot.dt
        let deadzone: Double = 0.12
        let lx = Double(snapshot.leftX)
        let ly = Double(snapshot.leftY)
        let mag = hypot(lx, ly)
        let l2Clamped = max(0.0, min(1.0, Double(snapshot.l2)))

        // Always update low-pass gravity estimate & stationary gyro bias so L2 gyro is immediately rock-steady
        updateMotionFilters(snapshot: snapshot)

        var moved = false

        // 1. Left Stick movement (progressively slowed as L2 is pulled for fine-grained control)
        if mag > deadzone {
            let norm = (mag - deadzone) / (1.0 - deadzone)
            let curved = pow(norm, 1.85)
            let minScale = appState.fineCursorScale
            let precisionFactor = precisionADS
                ? (1.0 - l2Clamped * (1.0 - minScale))
                : (l2Clamped > 0.05 ? (1.0 - l2Clamped * (1.0 - minScale)) : 1.0)
            let baseSpeed = 1180.0 * appState.cursorSpeed * precisionFactor

            subpixelX += (lx / mag) * curved * baseSpeed * dt
            subpixelY -= (ly / mag) * curved * baseSpeed * dt // stick Y up -> CG Y down
            moved = true
        }

        // 2. World-Space Gyro Micro-Aim while pulling L2 (Steam Deck / "Player Space" projection):
        //    Projecting rotation onto the live gravity vector makes horizontal cursor steering feel natural
        //    whether the DualSense is held flat on a desk or angled 45° in your hands!
        if appState.gyroEnabled && (precisionADS || l2Clamped > 0.15) {
            let rx = snapshot.gyroX - gyroBiasX
            let ry = snapshot.gyroY - gyroBiasY
            let rz = snapshot.gyroZ - gyroBiasZ

            let gMag = max(0.001, sqrt(gravX * gravX + gravY * gravY + gravZ * gravZ))
            let gx = gravX / gMag
            let gy = gravY / gMag
            let gz = gravZ / gMag

            // Right-hand rule verified on DualSense (+X right, +Y forward, +Z up):
            //   • Turning nose RIGHT around world vertical -> rot · gNorm > 0 -> +X on screen
            //   • Tilting nose UP -> rot.x > 0 -> -Y on screen (CG Y-down)
            let worldYaw = rx * gx + ry * gy + rz * gz
            let localPitch = rx

            // Soft tightening curve suppresses micro hand tremor without a sticky hard deadzone
            let speed = hypot(worldYaw, localPitch)
            let tightenThreshold = 0.08
            let tighten = speed < tightenThreshold ? (speed / tightenThreshold) : 1.0
            let softFloor = speed > 0.014 ? 1.0 : 0.0

            // Smoothly ramp gyro engagement with L2 pull depth
            let l2Ramp = min(1.0, max(0.0, (l2Clamped - 0.12) / 0.35))
            let gain = 680.0 * appState.gyroSensitivity * l2Ramp * tighten * softFloor

            let targetVX = -worldYaw * gain
            let targetVY = -localPitch * gain

            // Light 1-pole smoothing removes high-frequency wrist jitter while staying ultra-responsive
            let alpha = min(1.0, dt * 36.0)
            smoothGyroDX += (targetVX - smoothGyroDX) * alpha
            smoothGyroDY += (targetVY - smoothGyroDY) * alpha

            if abs(smoothGyroDX) > 0.5 || abs(smoothGyroDY) > 0.5 {
                subpixelX += smoothGyroDX * dt
                subpixelY += smoothGyroDY * dt
                moved = true
            }
        } else {
            smoothGyroDX = 0
            smoothGyroDY = 0
        }

        if !moved {
            subpixelX = 0
            subpixelY = 0
            return
        }

        let stepX = subpixelX.rounded(.towardZero)
        let stepY = subpixelY.rounded(.towardZero)
        guard stepX != 0 || stepY != 0 else { return }

        subpixelX -= stepX
        subpixelY -= stepY

        var next = events.currentCursorLocation
        next.x += stepX
        next.y += stepY

        // Accessibility Cursor Magnetism (disabled while dragging or capturing screenshots so crosshair stays 100% linear!)
        if appState.magnetismEnabled && !disableMagnetism && !events.isLeftMouseDown {
            let now = snapshot.timestamp
            if now - lastMagnetScanTime > 0.22 {
                lastMagnetScanTime = now
                cachedMagnetTargets = ax.interactiveElementRectsNearCursor(next, radius: 130)
            }
            next = applyMagnetism(to: next, deltaMag: hypot(stepX, stepY))
        }

        events.moveCursor(to: next)
    }

    private func updateMotionFilters(snapshot: ControllerSnapshot) {
        let aMag = sqrt(snapshot.accelX * snapshot.accelX + snapshot.accelY * snapshot.accelY + snapshot.accelZ * snapshot.accelZ)
        if aMag > 0.5 && aMag < 1.6 {
            let gAlpha = 0.06
            gravX += (snapshot.accelX - gravX) * gAlpha
            gravY += (snapshot.accelY - gravY) * gAlpha
            gravZ += (snapshot.accelZ - gravZ) * gAlpha
        }

        // Slowly calibrate out constant gyro resting bias whenever the controller is nearly still
        let rMag = sqrt(snapshot.gyroX * snapshot.gyroX + snapshot.gyroY * snapshot.gyroY + snapshot.gyroZ * snapshot.gyroZ)
        if rMag < 0.06 {
            let bAlpha = 0.025
            gyroBiasX += (snapshot.gyroX - gyroBiasX) * bAlpha
            gyroBiasY += (snapshot.gyroY - gyroBiasY) * bAlpha
            gyroBiasZ += (snapshot.gyroZ - gyroBiasZ) * bAlpha
        }
    }

    private func applyMagnetism(to point: CGPoint, deltaMag: Double) -> CGPoint {
        var hovered: CGRect?
        var nearestPull: CGPoint?
        var nearestDist: CGFloat = 22

        for rect in cachedMagnetTargets {
            if rect.insetBy(dx: -4, dy: -4).contains(point) {
                hovered = rect
                break
            }
            let cx = max(rect.minX, min(rect.maxX, point.x))
            let cy = max(rect.minY, min(rect.maxY, point.y))
            let dist = hypot(point.x - cx, point.y - cy)
            if dist < nearestDist {
                nearestDist = dist
                nearestPull = CGPoint(x: rect.midX, y: rect.midY)
            }
        }

        if let hovered {
            if activeMagnetRect != hovered {
                activeMagnetRect = hovered
                feedback.play(.microTick)
            }
            // Gentle friction pull toward target center when moving slowly
            if deltaMag < 8 {
                let pull: CGFloat = 0.08
                return CGPoint(
                    x: point.x + (hovered.midX - point.x) * pull,
                    y: point.y + (hovered.midY - point.y) * pull
                )
            }
            return point
        } else {
            activeMagnetRect = nil
            if let nearestPull, deltaMag < 10 {
                let pull: CGFloat = 0.05
                return CGPoint(
                    x: point.x + (nearestPull.x - point.x) * pull,
                    y: point.y + (nearestPull.y - point.y) * pull
                )
            }
            return point
        }
    }

    func updateScroll(snapshot: ControllerSnapshot) {
        let deadzone: Double = 0.14
        let rx = Double(snapshot.rightX)
        let ry = Double(snapshot.rightY)
        let mag = hypot(rx, ry)

        guard mag > deadzone else {
            scrollAccumX = 0
            scrollAccumY = 0
            return
        }

        let norm = (mag - deadzone) / (1.0 - deadzone)
        let curved = pow(norm, 2.2)
        let maxPixelsPerSec = 1850.0 * appState.scrollSpeed

        // Natural-feeling smooth scroll: stick UP scrolls content up (revealing higher content)
        let vx = -(rx / mag) * curved * maxPixelsPerSec * snapshot.dt
        let vy = (ry / mag) * curved * maxPixelsPerSec * snapshot.dt

        scrollAccumX += vx
        scrollAccumY += vy

        let sendX = Int32(scrollAccumX.rounded(.towardZero))
        let sendY = Int32(scrollAccumY.rounded(.towardZero))

        if sendX != 0 || sendY != 0 {
            scrollAccumX -= Double(sendX)
            scrollAccumY -= Double(sendY)
            events.scroll(deltaX: sendX, deltaY: sendY)
        }
    }
}
