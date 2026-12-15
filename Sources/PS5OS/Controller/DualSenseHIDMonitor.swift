import Foundation
import IOKit
import IOKit.hid

struct DualSenseHIDSideData: Sendable {
    var muteButtonPressed: Bool = false
    var touchActive: Bool = false
    /// Normalized 0...1 (left -> right)
    var touchX: CGFloat = 0.5
    /// Normalized 0...1 (top -> bottom)
    var touchY: CGFloat = 0.5
    var lastReportTimestamp: TimeInterval = 0
}

/// Passive, non-seizing IOHIDManager side-listener for Sony DualSense & DualSense Edge.
/// Captures two hardware signals that Apple's GameController framework doesn't directly expose:
///   1. The dedicated Mic / Mute button under the PS logo.
///   2. The exact hardware finger-contact bit and raw 1920x1080 touchpad coordinates.
/// Fails gracefully if Input Monitoring isn't granted (GameController still handles everything else).
final class DualSenseHIDMonitor {
    private static let sonyVendorID = 0x054C
    private static let dualSensePIDs = [0x0CE6, 0x0DF2] // DualSense & DualSense Edge

    private var manager: IOHIDManager?
    private var reportBuffer = [UInt8](repeating: 0, count: 128)
    private let lock = NSLock()
    private var _latest = DualSenseHIDSideData()
    private var _isActive = false

    var onMuteButtonChanged: ((Bool) -> Void)?
    var onActiveChanged: ((Bool) -> Void)?

    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isActive
    }

    var latest: DualSenseHIDSideData {
        lock.lock()
        defer { lock.unlock() }
        return _latest
    }

    func start() {
        stop()

        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matches: [[String: Any]] = Self.dualSensePIDs.map { pid in
            [
                kIOHIDVendorIDKey as String: Self.sonyVendorID,
                kIOHIDProductIDKey as String: pid
            ]
        }
        IOHIDManagerSetDeviceMatchingMultiple(mgr, matches as CFArray)

        let context = Unmanaged.passUnretained(self).toOpaque()

        IOHIDManagerRegisterDeviceMatchingCallback(mgr, { ctx, _, _, device in
            guard let ctx else { return }
            let monitor = Unmanaged<DualSenseHIDMonitor>.fromOpaque(ctx).takeUnretainedValue()
            monitor.handleDeviceMatched(device)
        }, context)

        IOHIDManagerRegisterDeviceRemovalCallback(mgr, { ctx, _, _, _ in
            guard let ctx else { return }
            let monitor = Unmanaged<DualSenseHIDMonitor>.fromOpaque(ctx).takeUnretainedValue()
            monitor.setActive(false)
        }, context)

        IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        let result = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        if result == kIOReturnSuccess {
            manager = mgr
        } else {
            IOHIDManagerUnscheduleFromRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            setActive(false)
        }
    }

    func stop() {
        if let mgr = manager {
            IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
            IOHIDManagerUnscheduleFromRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            manager = nil
        }
        setActive(false)
    }

    private func setActive(_ active: Bool) {
        lock.lock()
        let changed = (_isActive != active)
        _isActive = active
        lock.unlock()
        if changed {
            onActiveChanged?(active)
        }
    }

    private func handleDeviceMatched(_ device: IOHIDDevice) {
        let context = Unmanaged.passUnretained(self).toOpaque()
        reportBuffer.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            IOHIDDeviceRegisterInputReportCallback(
                device,
                base,
                rawBuf.count,
                { ctx, _, _, _, reportID, report, reportLength in
                    guard let ctx else { return }
                    let monitor = Unmanaged<DualSenseHIDMonitor>.fromOpaque(ctx).takeUnretainedValue()
                    monitor.parseReport(reportID: reportID, bytes: report, length: reportLength)
                },
                context
            )
        }
        setActive(true)
    }

    private func parseReport(reportID: UInt32, bytes: UnsafePointer<UInt8>, length: CFIndex) {
        // USB DualSense full report: reportID == 0x01, length >= 40
        // Bluetooth DualSense full report: reportID == 0x31, length >= 42 (offset +1 vs USB)
        let offset: Int
        if reportID == 0x01 && length >= 38 {
            offset = 0
        } else if reportID == 0x31 && length >= 39 {
            offset = 1
        } else {
            return
        }

        let miscButtons = bytes[10 + offset]
        let mutePressed = (miscButtons & 0x04) != 0

        let touchHeader = bytes[33 + offset]
        let touchActive = (touchHeader & 0x80) == 0

        let b0 = Int(bytes[34 + offset])
        let b1 = Int(bytes[35 + offset])
        let b2 = Int(bytes[36 + offset])
        let rawX = b0 | ((b1 & 0x0F) << 8)
        let rawY = (b1 >> 4) | (b2 << 4)

        let normX = max(0, min(1, CGFloat(rawX) / 1919.0))
        let normY = max(0, min(1, CGFloat(rawY) / 1079.0))

        var muteChangedTo: Bool?
        lock.lock()
        let prevMute = _latest.muteButtonPressed
        _latest.muteButtonPressed = mutePressed
        _latest.touchActive = touchActive
        if touchActive {
            _latest.touchX = normX
            _latest.touchY = normY
        }
        _latest.lastReportTimestamp = ProcessInfo.processInfo.systemUptime
        if mutePressed != prevMute {
            muteChangedTo = mutePressed
        }
        lock.unlock()

        if let muteChangedTo {
            onMuteButtonChanged?(muteChangedTo)
        }
    }
}
