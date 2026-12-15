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

    // Floating-point sub-pixel cursor accumulator so slow L2 fine movement and dragging never stall on integer pixel rounding
    private var subpixelX: Double = 0
    private var subpixelY: Double = 0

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

        guard mag > deadzone else {
            subpixelX = 0
            subpixelY = 0
            return
        }

        let norm = (mag - deadzone) / (1.0 - deadzone)
        let curved = pow(norm, 1.85)
        // Progressive analog precision clutch on L2 (standard PS5 ADS):
        // L2 released = 100% coarse speed; squeezing L2 smoothly dials down to fine-grained precision.
        let l2Clamped = max(0.0, min(1.0, Double(snapshot.l2)))
        let minScale = appState.fineCursorScale
        let precisionFactor = precisionADS
            ? (1.0 - l2Clamped * (1.0 - minScale))
            : (l2Clamped > 0.05 ? (1.0 - l2Clamped * (1.0 - minScale)) : 1.0)
        let baseSpeed = 1180.0 * appState.cursorSpeed * precisionFactor

        subpixelX += (lx / mag) * curved * baseSpeed * dt
        subpixelY -= (ly / mag) * curved * baseSpeed * dt // stick Y up -> CG Y down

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
