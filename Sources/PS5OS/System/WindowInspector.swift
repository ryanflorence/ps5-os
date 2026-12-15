import AppKit
import CoreGraphics
import Foundation

@MainActor
final class WindowInspector {
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    static var primaryScreenHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? 1080
    }

    static func cgRectToAppKit(_ cgRect: CGRect) -> CGRect {
        let h = primaryScreenHeight
        return CGRect(
            x: cgRect.origin.x,
            y: h - cgRect.origin.y - cgRect.height,
            width: cgRect.width,
            height: cgRect.height
        )
    }

    static func appKitRectToCG(_ appKitRect: CGRect) -> CGRect {
        let h = primaryScreenHeight
        return CGRect(
            x: appKitRect.origin.x,
            y: h - appKitRect.maxY,
            width: appKitRect.width,
            height: appKitRect.height
        )
    }

    static func cgPointToAppKit(_ cgPoint: CGPoint) -> CGPoint {
        CGPoint(x: cgPoint.x, y: primaryScreenHeight - cgPoint.y)
    }

    static func cgRect(for screen: NSScreen, visibleOnly: Bool = true) -> CGRect {
        let f = visibleOnly ? screen.visibleFrame : screen.frame
        return appKitRectToCG(f)
    }

    static func combinedDesktopCGRect() -> CGRect {
        let screens = NSScreen.screens
        guard let first = screens.first else {
            return CGRect(x: 0, y: 0, width: 1920, height: 1080)
        }
        var union = appKitRectToCG(first.frame)
        for s in screens.dropFirst() {
            union = union.union(appKitRectToCG(s.frame))
        }
        return union
    }

    /// Returns all visible normal-layer application windows in z-order (front-to-back).
    func visibleWindows(on screen: NSScreen? = nil) -> [WindowDescriptor] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let rawList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        let screenCGRect = screen.map { Self.appKitRectToCG($0.frame) }
        var result: [WindowDescriptor] = []

        for info in rawList {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID else { continue }
            guard let windowID = info[kCGWindowNumber as String] as? CGWindowID else { continue }
            guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else { continue }
            if cgRect.width < 90 || cgRect.height < 60 { continue }

            let alpha = info[kCGWindowAlpha as String] as? Double ?? 1.0
            if alpha <= 0.05 { continue }

            let ownerName = info[kCGWindowOwnerName as String] as? String ?? "App"
            let title = info[kCGWindowName as String] as? String ?? ""
            if ownerName == "Window Server" || ownerName == "Dock" || ownerName == "Control Center" {
                continue
            }

            if let screenCGRect {
                let center = CGPoint(x: cgRect.midX, y: cgRect.midY)
                if !screenCGRect.contains(center) && !screenCGRect.intersects(cgRect) {
                    continue
                }
            }

            result.append(WindowDescriptor(
                id: windowID,
                ownerPID: pid,
                ownerName: ownerName,
                title: title,
                cgFrame: cgRect,
                appKitFrame: Self.cgRectToAppKit(cgRect),
                layer: layer
            ))
        }

        return result
    }

    func window(atCGPoint point: CGPoint) -> WindowDescriptor? {
        for win in visibleWindows() {
            if win.cgFrame.contains(point) {
                return win
            }
        }
        return nil
    }

    func screen(containingCGPoint point: CGPoint) -> NSScreen {
        for screen in NSScreen.screens {
            if Self.appKitRectToCG(screen.frame).contains(point) {
                return screen
            }
        }
        return NSScreen.main ?? NSScreen.screens.first!
    }

    func screenIndex(for window: WindowDescriptor?) -> Int {
        guard let window else { return 0 }
        let center = CGPoint(x: window.cgFrame.midX, y: window.cgFrame.midY)
        for (idx, screen) in NSScreen.screens.enumerated() {
            if Self.appKitRectToCG(screen.frame).contains(center) {
                return idx
            }
        }
        return 0
    }
}
