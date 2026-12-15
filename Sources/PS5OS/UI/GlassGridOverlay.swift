import AppKit
import SwiftUI

struct GlassGridOverlayView: View {
    @ObservedObject var appState: AppState

    private let gridCount = 12

    var body: some View {
        GeometryReader { geo in
            let pad: CGFloat = 14
            let gap: CGFloat = max(4, CGFloat(appState.gridGapPixels) * 0.6)
            let innerW = max(1, geo.size.width - pad * 2)
            let innerH = max(1, geo.size.height - pad * 2)
            let cellW = (innerW - gap * CGFloat(gridCount - 1)) / CGFloat(gridCount)
            let cellH = (innerH - gap * CGFloat(gridCount - 1)) / CGFloat(gridCount)

            let gs = appState.gridState
            let sel = gs.activeSelection
            let isAnchored = gs.anchor != nil

            ZStack(alignment: .topLeading) {
                // Soft ambient backdrop tint so the glass cells pop effortlessly
                Color.black.opacity(0.24)
                    .ignoresSafeArea()

                // Neighbor window ghost footprints
                neighborFootprints(in: geo.size)

                // 12x12 Liquid-Glass Tile Matrix
                ForEach(0..<gridCount, id: \.self) { row in
                    ForEach(0..<gridCount, id: \.self) { col in
                        let inSelection = col >= sel.minCol && col <= sel.maxCol && row >= sel.minRow && row <= sel.maxRow
                        let isFocus = gs.focus.col == col && gs.focus.row == row
                        let isAnchor = gs.anchor?.col == col && gs.anchor?.row == row
                        let isMajorGuide = (col == 3 || col == 5 || col == 7 || row == 3 || row == 5 || row == 7)

                        let x = pad + CGFloat(col) * (cellW + gap)
                        let y = pad + CGFloat(row) * (cellH + gap)

                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(cellFill(inSelection: inSelection, isAnchored: isAnchored, isFocus: isFocus))
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(.ultraThinMaterial.opacity(inSelection ? 0.55 : 0.34))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(
                                        cellStroke(inSelection: inSelection, isAnchored: isAnchored, isFocus: isFocus, isMajorGuide: isMajorGuide),
                                        lineWidth: isFocus || isAnchor ? 1.8 : 0.75
                                    )
                            )
                            .frame(width: cellW, height: cellH)
                            .position(x: x + cellW / 2, y: y + cellH / 2)
                    }
                }

                // Subtle specular guide lines at 1/3, 1/2, 2/3 (cols & rows 4, 6, 8)
                majorGuideLines(pad: pad, gap: gap, cellW: cellW, cellH: cellH, innerW: innerW, innerH: innerH)

                // Unified Luminous Glass Preview Pane over active selection
                let rectX = pad + CGFloat(sel.minCol) * (cellW + gap)
                let rectY = pad + CGFloat(sel.minRow) * (cellH + gap)
                let rectW = CGFloat(sel.cols) * cellW + CGFloat(sel.cols - 1) * gap
                let rectH = CGFloat(sel.rows) * cellH + CGFloat(sel.rows - 1) * gap

                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: isAnchored
                                ? [Color.cyan.opacity(0.26), Color.blue.opacity(0.22), Color.indigo.opacity(0.24)]
                                : [Color.white.opacity(0.18), Color.cyan.opacity(0.14)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: isAnchored
                                        ? [Color.white.opacity(0.9), Color.cyan.opacity(0.85), Color.blue.opacity(0.75)]
                                        : [Color.white.opacity(0.95), Color.cyan.opacity(0.7)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: isAnchored ? 2.5 : 2.0
                            )
                    )
                    .shadow(color: Color.cyan.opacity(isAnchored ? 0.35 : 0.2), radius: 22)
                    .frame(width: rectW, height: rectH)
                    .position(x: rectX + rectW / 2, y: rectY + rectH / 2)
                    .animation(.interactiveSpring(response: 0.14, dampingFraction: 0.84), value: sel)

                // Floating live dimension pill inside/near selection
                selectionBadge(sel: sel, isAnchored: isAnchored, gs: gs)
                    .position(
                        x: max(150, min(geo.size.width - 150, rectX + rectW / 2)),
                        y: max(60, min(geo.size.height - 90, rectY + rectH / 2))
                    )
                    .animation(.interactiveSpring(response: 0.16, dampingFraction: 0.85), value: sel)

                // Bottom sleek glass legend bar
                bottomLegend(gs: gs, isAnchored: isAnchored)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 22)
            }
        }
    }

    private func cellFill(inSelection: Bool, isAnchored: Bool, isFocus: Bool) -> Color {
        if isFocus {
            return Color.cyan.opacity(0.22)
        }
        if inSelection && isAnchored {
            return Color.cyan.opacity(0.10)
        }
        return Color.white.opacity(0.05)
    }

    private func cellStroke(inSelection: Bool, isAnchored: Bool, isFocus: Bool, isMajorGuide: Bool) -> Color {
        if isFocus { return Color.white.opacity(0.92) }
        if inSelection && isAnchored { return Color.cyan.opacity(0.45) }
        return Color.white.opacity(isMajorGuide ? 0.22 : 0.12)
    }

    @ViewBuilder
    private func majorGuideLines(pad: CGFloat, gap: CGFloat, cellW: CGFloat, cellH: CGFloat, innerW: CGFloat, innerH: CGFloat) -> some View {
        let splits = [4, 6, 8]
        ForEach(splits, id: \.self) { idx in
            let x = pad + CGFloat(idx) * (cellW + gap) - gap / 2
            let y = pad + CGFloat(idx) * (cellH + gap) - gap / 2
            let isHalf = idx == 6

            Rectangle()
                .fill(Color.white.opacity(isHalf ? 0.30 : 0.16))
                .frame(width: isHalf ? 1.5 : 1, height: innerH)
                .position(x: x, y: pad + innerH / 2)

            Rectangle()
                .fill(Color.white.opacity(isHalf ? 0.30 : 0.16))
                .frame(width: innerW, height: isHalf ? 1.5 : 1)
                .position(x: pad + innerW / 2, y: y)
        }
    }

    @ViewBuilder
    private func neighborFootprints(in size: CGSize) -> some View {
        let screens = NSScreen.screens
        let idx = max(0, min(screens.count - 1, appState.gridState.screenIndex))
        if !screens.isEmpty {
            let visible = screens[idx].visibleFrame
            ForEach(appState.gridState.neighborWindows.prefix(6)) { win in
                let relX = win.appKitFrame.minX - visible.minX
                let relYTop = visible.maxY - win.appKitFrame.maxY
                let w = min(visible.width, win.appKitFrame.width)
                let h = min(visible.height, win.appKitFrame.height)
                if w > 40 && h > 40 {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.22), style: StrokeStyle(lineWidth: 1.2, dash: [6, 5]))
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.indigo.opacity(0.08))
                        )
                        .overlay(alignment: .topLeading) {
                            Text(win.ownerName)
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.55))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                        }
                        .frame(width: w, height: h)
                        .position(x: relX + w / 2, y: relYTop + h / 2)
                }
            }
        }
    }

    private func selectionBadge(sel: GridSelection, isAnchored: Bool, gs: GridState) -> some View {
        VStack(spacing: 4) {
            if let win = gs.targetWindow {
                Text(win.ownerName)
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(.cyan)
                    .textCase(.uppercase)
                    .tracking(0.8)
            }
            Text(isAnchored ? sel.friendlyLabel : "Col \(gs.focus.col + 1) · Row \(gs.focus.row + 1)")
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
            Text(isAnchored ? "Move & press ✕ to snap" : "Press ✕ to anchor corner")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.75))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(red: 0.07, green: 0.08, blue: 0.13).opacity(0.90), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.35), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.5), radius: 14)
    }

    private func bottomLegend(gs: GridState, isAnchored: Bool) -> some View {
        HStack(spacing: 14) {
            legendChip("✕", isAnchored ? "Snap" : "Anchor", color: PSButtonSymbol.cross.accentColor)
            legendChip("□", "Full Height/Width", color: PSButtonSymbol.square.accentColor)
            legendChip("△", "Auto-Fill Gap", color: PSButtonSymbol.triangle.accentColor)
            legendChip("R1", "Next Window (\(gs.selectedWindowIdx + 1)/\(max(1, gs.availableWindows.count)))", color: .white)
            legendChip("○", "Cancel", color: PSButtonSymbol.circle.accentColor)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Color(red: 0.07, green: 0.08, blue: 0.13).opacity(0.90), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.30), lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 18)
    }

    private func legendChip(_ key: String, _ label: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Text(key)
                .font(.system(size: 12, weight: .heavy, design: .rounded))
                .foregroundStyle(color)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(color.opacity(0.18), in: Capsule())
            Text(label)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.92))
        }
    }
}
