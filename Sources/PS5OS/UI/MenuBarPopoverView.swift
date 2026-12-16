import AppKit
import SwiftUI

struct MenuBarPopoverView: View {
    @ObservedObject var appState: AppState
    let onRequestAccessibility: () -> Void
    let onRequestDictationPermissions: () -> Void
    let onToggleGrid: () -> Void
    let onToggleCouchLock: () -> Void
    let onToggleHandsFreeDictation: () -> Void
    let onPreviewWindowSound: (WindowSwitchFeedbackStyle) -> Void
    let onTestHaptics: () -> Void
    let onQuit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(appState.isConnected ? Color.cyan.opacity(0.18) : Color.secondary.opacity(0.15))
                        .frame(width: 38, height: 38)
                    Image(systemName: appState.isConnected ? "gamecontroller.fill" : "gamecontroller")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(appState.isConnected ? .cyan : .secondary)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("PS5 OS")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                    Text(appState.controllerName)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                if appState.batteryLevel >= 0 {
                    Label("\(Int(round(appState.batteryLevel * 100)))%", systemImage: batteryIcon)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                }
            }

            // Live Mode Pill
            HStack {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 8, height: 8)
                Text(appState.mode == .normal
                     ? (appState.heldLayer == .none && appState.isInTextInput ? "Text Input Mode" : appState.heldLayer.rawValue)
                     : appState.mode.rawValue)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                Spacer()
                if appState.hidSideChannelActive {
                    Text("HID+")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(.cyan)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.cyan.opacity(0.14), in: Capsule())
                        .help("Direct DualSense HID active: Mic button & exact touchpad contact")
                }
                Toggle("", isOn: $appState.enabled)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            // Permissions Checklist (only loud if something is missing)
            VStack(alignment: .leading, spacing: 6) {
                Text("Permissions")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)

                permissionRow(
                    title: "Accessibility (Cursor, Grid, Quick Jump)",
                    granted: appState.accessibilityGranted,
                    actionLabel: "Grant",
                    action: onRequestAccessibility
                )
                permissionRow(
                    title: "Mic & Speech (R2 Dictation)",
                    granted: appState.microphoneGranted && appState.speechGranted,
                    actionLabel: "Allow",
                    action: onRequestDictationPermissions
                )
            }

            Divider()

            // Quick Actions
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                quickActionButton("12×12 Grid (L3)", icon: "square.grid.3x3", action: onToggleGrid)
                quickActionButton("Controls HUD (PS)", icon: "list.bullet.rectangle", action: {
                    appState.showCheatSheet.toggle()
                })
                quickActionButton(
                    appState.dictationState.isListening ? "Stop Dictation" : "Dictate (Mic)",
                    icon: appState.dictationState.isListening ? "mic.fill" : "mic",
                    action: onToggleHandsFreeDictation
                )
                quickActionButton(
                    appState.mode == .couchLock ? "Unlock Couch" : "Couch Lock",
                    icon: appState.mode == .couchLock ? "lock.open" : "moon.zzz",
                    action: onToggleCouchLock
                )
            }

            Divider()

            // Tuning Sliders & Hardware Toggles
            VStack(spacing: 8) {
                sliderRow("Cursor Speed", value: $appState.cursorSpeed, range: 0.4...2.0)
                sliderRow("Scroll Speed", value: $appState.scrollSpeed, range: 0.4...2.2)
                sliderRow("L2 Fine Speed", value: $appState.fineCursorScale, range: 0.10...0.60)
                sliderRow("Gyro Speed", value: $appState.gyroSensitivity, range: 0.3...2.2)
                sliderRow("Grid Gap (\(Int(appState.gridGapPixels))px)", value: $appState.gridGapPixels, range: 0...24)

                HStack {
                    Text("Window Switch")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 96, alignment: .leading)
                    Picker("", selection: $appState.windowSwitchFeedback) {
                        ForEach(WindowSwitchFeedbackStyle.allCases) { style in
                            Text(style.rawValue).tag(style)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .onChange(of: appState.windowSwitchFeedback) { _, newValue in
                        onPreviewWindowSound(newValue)
                    }
                }

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 6) {
                    Toggle("Gyro Aim (L2)", isOn: $appState.gyroEnabled)
                    Toggle("Magnetism", isOn: $appState.magnetismEnabled)
                    Toggle("Haptics", isOn: $appState.hapticsEnabled)
                    Toggle("Triggers", isOn: $appState.adaptiveTriggersEnabled)
                }
                .toggleStyle(.checkbox)
                .font(.system(size: 11, weight: .medium))
            }

            Divider()

            HStack {
                Button("Test Haptics", action: onTestHaptics)
                    .buttonStyle(.borderless)
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Button("Quit PS5 OS", action: onQuit)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.red)
                    .font(.system(size: 12, weight: .semibold))
            }
        }
        .padding(14)
        .frame(width: 318)
    }

    private var statusDotColor: Color {
        if !appState.isConnected { return .gray }
        switch appState.mode {
        case .couchLock: return .indigo
        case .grid: return .cyan
        case .vimiumHints: return .purple
        case .clipboardRing: return .pink
        default: return appState.dictationState.isListening ? .orange : .green
        }
    }

    private var batteryIcon: String {
        switch appState.batteryLevel {
        case 0.75...: return "battery.100"
        case 0.45...: return "battery.75"
        case 0.20...: return "battery.25"
        default: return "battery.0"
        }
    }

    private func permissionRow(title: String, granted: Bool, actionLabel: String, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? .green : .orange)
                .font(.system(size: 12))
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
            Spacer()
            if !granted {
                Button(actionLabel, action: action)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
            }
        }
    }

    private func quickActionButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func sliderRow(_ label: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .frame(width: 96, alignment: .leading)
            Slider(value: value, in: range)
                .controlSize(.mini)
        }
    }
}
