import AppKit
import SwiftUI

struct TouchpadMapOverlayView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        GeometryReader { geo in
            let state = appState.touchpadMapState
            let screenFrame = currentScreenFrame(for: state) ?? CGRect(origin: .zero, size: geo.size)

            ZStack(alignment: .topLeading) {
                if let win = state.highlightedWindow {
                    let relX = win.appKitFrame.minX - screenFrame.minX
                    let relYTop = screenFrame.maxY - win.appKitFrame.maxY

                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.cyan.opacity(0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [Color.white.opacity(0.95), Color.cyan, Color.blue.opacity(0.85)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    lineWidth: 3.5
                                )
                        )
                        .shadow(color: Color.cyan.opacity(0.45), radius: 24)
                        .frame(width: win.appKitFrame.width, height: win.appKitFrame.height)
                        .position(
                            x: relX + win.appKitFrame.width / 2,
                            y: relYTop + win.appKitFrame.height / 2
                        )
                        .animation(.interactiveSpring(response: 0.14, dampingFraction: 0.85), value: win.id)

                    // Sleek app title badge anchored near top of highlighted window
                    HStack(spacing: 10) {
                        Image(systemName: "macwindow")
                            .foregroundStyle(.cyan)
                        Text(win.displayTitle)
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text("· Lift to Focus · L3 Grid · ○ Cancel")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.72))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color(red: 0.07, green: 0.08, blue: 0.13).opacity(0.92), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.cyan.opacity(0.75), lineWidth: 1.2))
                    .shadow(color: .black.opacity(0.55), radius: 14)
                    .position(
                        x: max(180, min(geo.size.width - 180, relX + win.appKitFrame.width / 2)),
                        y: max(46, min(geo.size.height - 46, relYTop + 26))
                    )
                }

                // Glowing thumb locator orb on screen
                let ptAppKit = WindowInspector.cgPointToAppKit(state.cursorScreenPoint)
                let orbX = ptAppKit.x - screenFrame.minX
                let orbY = screenFrame.maxY - ptAppKit.y
                if orbX >= -20 && orbX <= geo.size.width + 20 && orbY >= -20 && orbY <= geo.size.height + 20 {
                    Circle()
                        .fill(Color.cyan.opacity(0.32))
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.95), lineWidth: 2))
                        .frame(width: 24, height: 24)
                        .shadow(color: .cyan.opacity(0.7), radius: 10)
                        .position(x: orbX, y: orbY)
                }
            }
        }
    }

    private func currentScreenFrame(for state: TouchpadMapState) -> CGRect? {
        if let win = state.highlightedWindow {
            let center = CGPoint(x: win.appKitFrame.midX, y: win.appKitFrame.midY)
            return NSScreen.screens.first(where: { $0.frame.contains(center) })?.frame ?? NSScreen.main?.frame
        }
        return NSScreen.main?.frame
    }
}
