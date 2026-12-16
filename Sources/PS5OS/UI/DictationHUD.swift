import SwiftUI

struct DictationHUDView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        let ds = appState.dictationState
        let accent: Color = ds.willAutoSend
            ? Color(red: 1.0, green: 0.34, blue: 0.36)
            : Color(red: 1.0, green: 0.68, blue: 0.18)

        VStack(spacing: 0) {
            Spacer(minLength: 0)

            VStack(spacing: 10) {
                HStack(alignment: .top, spacing: 14) {
                    // Live animated microphone waveform bars
                    HStack(spacing: 3.5) {
                        ForEach(0..<5, id: \.self) { idx in
                            let factor = [0.55, 0.85, 1.0, 0.8, 0.5][idx]
                            let barH = max(6, CGFloat(ds.audioLevel) * 26 * factor + 6)
                            Capsule()
                                .fill(accent)
                                .frame(width: 4, height: barH)
                                .animation(.easeOut(duration: 0.08), value: ds.audioLevel)
                        }
                    }
                    .frame(width: 34, height: 32)
                    .padding(.top, 2)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(ds.willAutoSend ? "SEND ARMED ↵" : (ds.isHandsFree ? "HANDS-FREE DICTATION" : "DICTATING DRAFT"))
                                .font(.system(size: 11, weight: .black, design: .rounded))
                                .foregroundStyle(accent)
                                .tracking(0.8)

                            Spacer()

                            Text(ds.isHandsFree ? "Mic/Options Done · ○ Cancel" : (ds.willAutoSend ? "Release R2 to Send · ○ Cancel" : "Squeeze R2 to Send · ○ Cancel"))
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .foregroundStyle(Color.white.opacity(0.76))
                        }

                        // Grows vertically as you speak with zero ellipsis truncation; auto-scrolls if very long
                        ScrollViewReader { proxy in
                            ScrollView(.vertical, showsIndicators: false) {
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(ds.partialTranscript.isEmpty ? ds.statusText : ds.partialTranscript)
                                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                                        .foregroundStyle(ds.partialTranscript.isEmpty ? Color.white.opacity(0.70) : Color.white)
                                        .lineLimit(nil)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Color.clear
                                        .frame(height: 1)
                                        .id("dictationBottom")
                                }
                            }
                            .frame(maxHeight: 380)
                            .fixedSize(horizontal: false, vertical: true)
                            .onChange(of: ds.partialTranscript) { _, _ in
                                proxy.scrollTo("dictationBottom", anchor: .bottom)
                            }
                        }
                    }
                }

                // R2 Two-Stage Trigger Progress Bar (shows the 82% physical click wall)
                if !ds.isHandsFree {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.white.opacity(0.18))
                            Capsule()
                                .fill(accent)
                                .frame(width: max(8, geo.size.width * CGFloat(max(0, min(1, ds.triggerProgress)))))
                            Rectangle()
                                .fill(Color.white)
                                .frame(width: 2, height: 10)
                                .offset(x: geo.size.width * 0.82)
                        }
                    }
                    .frame(height: 5)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 15)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color(red: 0.07, green: 0.08, blue: 0.13).opacity(0.93))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(accent.opacity(0.85), lineWidth: 1.8)
            )
            .shadow(color: Color.black.opacity(0.55), radius: 24, y: 8)
            .animation(.easeOut(duration: 0.12), value: ds.partialTranscript)
            .padding(14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .environment(\.colorScheme, .dark)
    }
}
