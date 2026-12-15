import SwiftUI

struct ClipboardRingOverlayView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        let state = appState.clipboardRingState
        let entries = state.entries

        ZStack {
            Circle()
                .fill(Color(red: 0.07, green: 0.08, blue: 0.13).opacity(0.92))
                .frame(width: 340, height: 340)
                .overlay(
                    Circle()
                        .strokeBorder(Color.white.opacity(0.30), lineWidth: 1.5)
                )
                .shadow(color: .black.opacity(0.55), radius: 28)

            if entries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 26))
                        .foregroundStyle(.white.opacity(0.7))
                    Text("Clipboard Ring Empty")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }
            } else {
                ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                    let angle = (Double(idx) / Double(entries.count)) * 2.0 * .pi - .pi / 2.0
                    let radius: CGFloat = 114
                    let isSelected = idx == state.selectedIndex

                    VStack(spacing: 3) {
                        Image(systemName: entry.hasImage ? "photo.fill" : "doc.text.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(isSelected ? Color.pink : Color.white.opacity(0.7))
                        Text(entry.preview)
                            .font(.system(size: 11, weight: isSelected ? .bold : .medium, design: .rounded))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                    }
                    .frame(width: 102, height: 54)
                    .padding(.horizontal, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(isSelected ? Color.pink.opacity(0.32) : Color.black.opacity(0.32))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(isSelected ? Color.pink : Color.white.opacity(0.18), lineWidth: isSelected ? 2 : 1)
                    )
                    .scaleEffect(isSelected ? 1.08 : 0.96)
                    .offset(x: cos(angle) * radius, y: sin(angle) * radius)
                    .animation(.interactiveSpring(response: 0.16, dampingFraction: 0.8), value: state.selectedIndex)
                }

                // Center hub
                VStack(spacing: 3) {
                    Text("CLIPBOARD")
                        .font(.system(size: 9, weight: .black, design: .rounded))
                        .foregroundStyle(.pink)
                        .tracking(1.0)
                    Text("Release □")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text("to Paste")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .frame(width: 92, height: 92)
                .background(Color.black.opacity(0.55), in: Circle())
                .overlay(Circle().strokeBorder(Color.pink.opacity(0.6), lineWidth: 1.5))
            }
        }
    }
}
