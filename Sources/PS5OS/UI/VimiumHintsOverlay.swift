import AppKit
import SwiftUI

struct VimiumHintsOverlayView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        GeometryReader { geo in
            let screenFrame = appState.vimiumState.screen?.frame ?? NSScreen.main?.frame ?? CGRect(origin: .zero, size: geo.size)
            let visible = appState.vimiumState.visibleTargets
            let prefix = appState.vimiumState.firstInput

            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.10)
                    .ignoresSafeArea()

                ForEach(visible) { target in
                    let relX = target.appKitFrame.minX - screenFrame.minX
                    let relYTop = screenFrame.maxY - target.appKitFrame.maxY
                    let badgeX = max(28, min(geo.size.width - 28, relX + min(target.appKitFrame.width * 0.5, 42)))
                    let badgeY = max(24, min(geo.size.height - 24, relYTop + min(target.appKitFrame.height * 0.5, 16)))

                    // Subtle highlight around the target element itself
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(
                            (target.isTextInput ? Color.cyan : Color.purple).opacity(prefix != nil ? 0.72 : 0.36),
                            lineWidth: prefix != nil ? 1.8 : 1.0
                        )
                        .frame(width: max(16, target.appKitFrame.width), height: max(16, target.appKitFrame.height))
                        .position(
                            x: relX + target.appKitFrame.width / 2,
                            y: relYTop + target.appKitFrame.height / 2
                        )

                    // PlayStation 2-button pill badge
                    hintPill(target: target, matchedPrefix: prefix != nil)
                        .position(x: badgeX, y: badgeY)
                }

                // Floating top status bar
                HStack(spacing: 12) {
                    Image(systemName: "scope")
                        .foregroundStyle(.purple)
                    Text(prefix == nil
                         ? "Quick Jump · \(visible.count) targets"
                         : "Prefix [\(prefix!.rawValue)] · Tap second button")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text("· Hold L2 Right-Click · Hold R2 Focus & Dictate · △ Cancel")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.75))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(Color(red: 0.07, green: 0.08, blue: 0.13).opacity(0.92), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.purple.opacity(0.75), lineWidth: 1.4))
                .shadow(color: .black.opacity(0.55), radius: 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, 38)
            }
            .environment(\.colorScheme, .dark)
        }
    }

    private func hintPill(target: VimiumTarget, matchedPrefix: Bool) -> some View {
        HStack(spacing: 4) {
            if !matchedPrefix {
                Text(target.first.rawValue)
                    .font(.system(size: 12, weight: .black, design: .rounded))
                    .foregroundStyle(target.first.accentColor)
            }
            Text(target.second.rawValue)
                .font(.system(size: matchedPrefix ? 16 : 12, weight: .black, design: .rounded))
                .foregroundStyle(target.second.accentColor)
        }
        .padding(.horizontal, matchedPrefix ? 10 : 7)
        .padding(.vertical, matchedPrefix ? 5 : 3)
        .background(
            Capsule()
                .fill(Color(red: 0.08, green: 0.09, blue: 0.14).opacity(0.92))
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    matchedPrefix ? target.second.accentColor : Color.white.opacity(0.35),
                    lineWidth: matchedPrefix ? 1.8 : 1.0
                )
        )
        .shadow(color: .black.opacity(0.55), radius: 6, y: 2)
    }
}
