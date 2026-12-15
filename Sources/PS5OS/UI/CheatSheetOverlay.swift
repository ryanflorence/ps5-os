import SwiftUI

struct CheatSheetOverlayView: View {
    @ObservedObject var appState: AppState

    private let leftColumn: [(String, String)] = [
        ("Left Stick", "Magnetic cursor · Hold L1: Quick window snaps"),
        ("Right Stick", "Smooth scroll · L1: Exposé/Spaces · L2: Zoom · R1: Volume"),
        ("L3 / R3", "L3: 12×12 Liquid-Glass Grid · R3: Screenshot → Clipboard"),
        ("D-Pad ↑ / ↓", "Tabs/Threads · Input Mode: Arrows · L2: Select (⇧) · R1: Focus"),
        ("D-Pad ← / →", "App Windows (⌘`) · Input Mode: Arrows · L2: Select (⇧) · R1: Apps"),
        ("Touchpad", "Drag: 1:1 Desktop Window Map · Click: Control Center"),
        ("Create / Options", "Create: Focus/Blur Input · Options: Return (Hold in Input: Blur)")
    ]

    private let rightColumn: [(String, String)] = [
        ("✕ Cross", "Left Click (Hold: Drag) · L1: Max · L2: Undo/All · R1: Play/Pause"),
        ("○ Circle", "In Input: Backspace (Hold: Del Words) · Else: Esc / ⌘W · L2: Del Word · L2+Create: Clear"),
        ("□ Square", "Right Click · Hold: Clipboard Ring · L2: Copy/Cut · R1: Reload"),
        ("△ Triangle", "Quick Jump · L1: New Tab · L2: Paste · R1: ⌘K"),
        ("L1 Bumper", "Tap: Spotlight (⌘Space) · Hold: OS / Window Layer"),
        ("R1 Bumper", "Tap: Ping-Pong Last App · Hold: App / Focus / Media"),
        ("L2 / R2 Triggers", "L2: Analog Fine Cursor + Edit · R2: Dictate (Click Wall = Send ↵)")
    ]

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                HStack(spacing: 10) {
                    Image(systemName: "gamecontroller.fill")
                        .font(.title2)
                        .foregroundStyle(.cyan)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("PS5 OS · Control Reference")
                            .font(.system(size: 18, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                        Text("\(appState.controllerName) · Mode: \(appState.mode.rawValue)")
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.68))
                    }
                }
                Spacer()
                Text("Tap PS to Close · Hold PS for Couch Lock")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.cyan)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.cyan.opacity(0.14), in: Capsule())
            }

            Divider().overlay(Color.white.opacity(0.18))

            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(leftColumn, id: \.0) { item in
                        row(item.0, item.1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 10) {
                    ForEach(rightColumn, id: \.0) { item in
                        row(item.0, item.1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(24)
        .background(Color(red: 0.07, green: 0.08, blue: 0.13).opacity(0.94), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.30), lineWidth: 1.4)
        )
        .shadow(color: .black.opacity(0.55), radius: 32)
        .environment(\.colorScheme, .dark)
    }

    private func row(_ key: String, _ desc: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(key)
                .font(.system(size: 12, weight: .heavy, design: .rounded))
                .foregroundStyle(.cyan)
            Text(desc)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct ToastOverlayView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        if let toast = appState.toast {
            HStack(spacing: 12) {
                Image(systemName: toast.icon)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.cyan)
                VStack(alignment: .leading, spacing: 2) {
                    Text(toast.title)
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    if let sub = toast.subtitle, !sub.isEmpty {
                        Text(sub)
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.72))
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .background(Color(red: 0.07, green: 0.08, blue: 0.13).opacity(0.92), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.32), lineWidth: 1.2))
            .shadow(color: .black.opacity(0.55), radius: 18, y: 4)
            .environment(\.colorScheme, .dark)
        }
    }
}
