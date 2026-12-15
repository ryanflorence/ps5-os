import AppKit
import Foundation

@MainActor
final class ClipboardHistory {
    private let appState: AppState
    private let events: EventSynthesizer
    private var lastChangeCount: Int = NSPasteboard.general.changeCount
    private var timer: Timer?

    private struct StoredItem {
        let entry: ClipboardEntry
        let imageData: Data?
    }

    private var items: [StoredItem] = []

    init(appState: AppState, events: EventSynthesizer) {
        self.appState = appState
        self.events = events
        captureCurrentPasteboard()
    }

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollPasteboard()
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func pollPasteboard() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChangeCount else { return }
        lastChangeCount = pb.changeCount
        captureCurrentPasteboard()
    }

    private func captureCurrentPasteboard() {
        let pb = NSPasteboard.general
        if let text = pb.string(forType: .string)?.trimmingCharacters(in: .newlines), !text.isEmpty {
            let compact = text.replacingOccurrences(of: "\n", with: " ")
            let preview = compact.count > 44 ? String(compact.prefix(44)) + "…" : compact
            if items.first?.entry.fullText == text { return }
            items.removeAll(where: { $0.entry.fullText == text })
            let entry = ClipboardEntry(preview: preview, fullText: text, hasImage: false, timestamp: Date())
            items.insert(StoredItem(entry: entry, imageData: nil), at: 0)
        } else if let png = pb.data(forType: .png) ?? pb.data(forType: .tiff) {
            let entry = ClipboardEntry(preview: "Screenshot / Image", fullText: nil, hasImage: true, timestamp: Date())
            items.insert(StoredItem(entry: entry, imageData: png), at: 0)
        } else {
            return
        }

        if items.count > 6 {
            items = Array(items.prefix(6))
        }
        appState.clipboardRingState.entries = items.map(\.entry)
    }

    func pasteEntry(at index: Int) {
        guard items.indices.contains(index) else { return }
        let chosen = items[index]
        let pb = NSPasteboard.general
        pb.clearContents()
        if let text = chosen.entry.fullText {
            pb.setString(text, forType: .string)
        } else if let data = chosen.imageData {
            pb.setData(data, forType: .png)
        }
        lastChangeCount = pb.changeCount
        events.paste()
    }
}
