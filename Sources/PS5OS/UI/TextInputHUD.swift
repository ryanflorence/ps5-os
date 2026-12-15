import SwiftUI

struct TextInputHUDView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        let isSelecting = appState.heldLayer == .editPrecision
        let mint = Color(red: 0.22, green: 0.90, blue: 0.72)

        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Circle()
                    .fill(isSelecting ? Color.cyan : mint)
                    .frame(width: 7, height: 7)
                Text(isSelecting ? "SELECT (⇧)" : "INPUT MODE")
                    .font(.system(size: 10, weight: .black, design: .rounded))
                    .foregroundStyle(isSelecting ? Color.cyan : mint)
                    .tracking(0.8)
            }

            Divider()
                .frame(height: 12)
                .overlay(Color.white.opacity(0.22))

            pillChip("D-Pad", isSelecting ? "Select Text" : "Arrows", highlight: isSelecting)
            pillChip("L2+D-Pad", "Select ⇧", highlight: isSelecting)
            pillChip("○", "Delete / Hold Words", highlight: false)
            pillChip("Create / Hold Opts", "Blur", highlight: false)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Color(red: 0.07, green: 0.08, blue: 0.13).opacity(0.88), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder((isSelecting ? Color.cyan : mint).opacity(0.55), lineWidth: 1.1)
        )
        .shadow(color: .black.opacity(0.42), radius: 14, y: 4)
        .environment(\.colorScheme, .dark)
    }

    private func pillChip(_ key: String, _ label: String, highlight: Bool) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10, weight: .heavy, design: .rounded))
                .foregroundStyle(highlight ? Color.cyan : Color.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background((highlight ? Color.cyan : Color.white).opacity(highlight ? 0.22 : 0.12), in: Capsule())
            Text(label)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.82))
        }
    }
}
