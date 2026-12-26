import Foundation
import AppKit
import Vision

enum ClipboardItemKind: String, Codable {
    case text
    case image
}

struct ClipboardEntry: Identifiable, Codable, Equatable {
    var id: UUID
    var kind: ClipboardItemKind
    var text: String?
    var imageFileName: String?
    var createdAt: Date
    var isPinned: Bool

    var formattedTime: String {
        Self.formatter.string(from: createdAt)
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        return f
    }()
}

@MainActor
final class ClipboardStore: ObservableObject {
    static let shared = ClipboardStore()

    @Published var entries: [ClipboardEntry] = []
    @Published var autoCapture: Bool {
        didSet {
            UserDefaults.standard.set(autoCapture, forKey: autoCaptureKey)
            if autoCapture {
                lastChangeCount = NSPasteboard.general.changeCount
                startPolling()
            } else {
                stopPolling()
            }
        }
    }
    @Published var statusMessage: String?

    private let autoCaptureKey = "DeskPortal.Clipboard.AutoCapture.v1"
    private let maxEntries = 100
    private var pollTimer: Timer?
    private var lastChangeCount: Int = NSPasteboard.general.changeCount
    private let fm = FileManager.default

    private var storageDir: URL {
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent(".deskportal")
        let dir = base.appendingPathComponent("DeskPortal", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var imagesDir: URL {
        let dir = storageDir.appendingPathComponent("clipboard_images", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var jsonURL: URL {
        storageDir.appendingPathComponent("clipboard.json")
    }

    private init() {
        let savedAuto = UserDefaults.standard.object(forKey: autoCaptureKey) as? Bool ?? true
        self.autoCapture = savedAuto
        loadEntries()
        if autoCapture {
            startPolling()
        }
    }

    func filteredEntries(query: String) -> [ClipboardEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let list = trimmed.isEmpty ? entries : entries.filter { entry in
            if let t = entry.text {
                return t.localizedStandardContains(trimmed)
            }
            return "图片 截图 image".localizedStandardContains(trimmed)
        }
        return list.sorted { a, b in
            if a.isPinned != b.isPinned {
                return a.isPinned
            }
            return a.createdAt > b.createdAt
        }
    }

    func pasteCurrentClipboard(silentIfDuplicate: Bool = false) {
        let pb = NSPasteboard.general

        // 1. Text
        if let str = pb.string(forType: .string) {
            let cleaned = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                addText(cleaned, silentIfDuplicate: silentIfDuplicate)
                return
            }
        }

        // 2. Image
        if let image = NSImage(pasteboard: pb),
           let tiff = image.tiffRepresentation,
           let bitmap = NSBitmapImageRep(data: tiff),
           let pngData = bitmap.representation(using: .png, properties: [:]) {
            let fileName = "clip-\(UUID().uuidString.prefix(8)).png"
            let fileURL = imagesDir.appendingPathComponent(fileName)
            do {
                try pngData.write(to: fileURL)
                let entry = ClipboardEntry(
                    id: UUID(),
                    kind: .image,
                    text: nil,
                    imageFileName: fileName,
                    createdAt: Date(),
                    isPinned: false
                )
                entries.insert(entry, at: 0)
                trimOverflow()
                saveEntries()
                showStatus("已贴入截图")
            } catch {
                showStatus("保存截图失败")
            }
            return
        }

        if !silentIfDuplicate {
            showStatus("剪贴板为空")
        }
    }

    func addText(_ text: String, silentIfDuplicate: Bool = false) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let existingIdx = entries.firstIndex(where: { $0.kind == .text && $0.text == trimmed }) {
            var existing = entries.remove(at: existingIdx)
            existing.createdAt = Date()
            entries.insert(existing, at: 0)
            saveEntries()
            if !silentIfDuplicate {
                showStatus("已置顶最新记录")
            }
            return
        }

        let entry = ClipboardEntry(
            id: UUID(),
            kind: .text,
            text: trimmed,
            imageFileName: nil,
            createdAt: Date(),
            isPinned: false
        )
        entries.insert(entry, at: 0)
        trimOverflow()
        saveEntries()
        if !silentIfDuplicate {
            showStatus("已贴入剪贴板")
        }
    }

    func copyToSystemClipboard(_ entry: ClipboardEntry) {
        let pb = NSPasteboard.general
        pb.clearContents()
        switch entry.kind {
        case .text:
            if let text = entry.text {
                pb.setString(text, forType: .string)
                lastChangeCount = pb.changeCount
                showStatus("已复制到剪贴板")
            }
        case .image:
            if let img = loadImage(for: entry) {
                pb.writeObjects([img])
                lastChangeCount = pb.changeCount
                showStatus("已复制图片到剪贴板")
            }
        }
    }

    func togglePin(_ entry: ClipboardEntry) {
        if let idx = entries.firstIndex(where: { $0.id == entry.id }) {
            entries[idx].isPinned.toggle()
            saveEntries()
        }
    }

    func delete(_ entry: ClipboardEntry) {
        if let fileName = entry.imageFileName {
            try? fm.removeItem(at: imagesDir.appendingPathComponent(fileName))
        }
        entries.removeAll { $0.id == entry.id }
        saveEntries()
        showStatus("已删除")
    }

    func clear(includePinned: Bool) {
        let toRemove = entries.filter { includePinned || !$0.isPinned }
        for item in toRemove {
            if let fileName = item.imageFileName {
                try? fm.removeItem(at: imagesDir.appendingPathComponent(fileName))
            }
        }
        if includePinned {
            entries.removeAll()
            showStatus("已清空全部剪贴板记录")
        } else {
            entries.removeAll { !$0.isPinned }
            showStatus("已清空未置顶记录")
        }
        saveEntries()
    }

    func loadImage(for entry: ClipboardEntry) -> NSImage? {
        guard let fileName = entry.imageFileName else { return nil }
        return NSImage(contentsOf: imagesDir.appendingPathComponent(fileName))
    }

    func imageURL(for entry: ClipboardEntry) -> URL? {
        guard let fileName = entry.imageFileName else { return nil }
        return imagesDir.appendingPathComponent(fileName)
    }

    // MARK: - Polling

    private func startPolling() {
        stopPolling()
        let timer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkSystemPasteboard()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func checkSystemPasteboard() {
        let current = NSPasteboard.general.changeCount
        guard current != lastChangeCount else { return }
        lastChangeCount = current
        pasteCurrentClipboard(silentIfDuplicate: true)
    }

    // MARK: - Persistence

    private func trimOverflow() {
        let unpinned = entries.filter { !$0.isPinned }
        if unpinned.count > maxEntries {
            let overflow = unpinned.suffix(unpinned.count - maxEntries)
            let removeIDs = Set(overflow.map(\.id))
            for item in overflow {
                if let fileName = item.imageFileName {
                    try? fm.removeItem(at: imagesDir.appendingPathComponent(fileName))
                }
            }
            entries.removeAll { removeIDs.contains($0.id) }
        }
    }

    private func loadEntries() {
        guard let data = try? Data(contentsOf: jsonURL),
              let decoded = try? JSONDecoder().decode([ClipboardEntry].self, from: data) else {
            entries = []
            return
        }
        entries = decoded
    }

    private func saveEntries() {
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: jsonURL, options: .atomic)
        }
    }

    private func showStatus(_ msg: String) {
        statusMessage = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
            if self?.statusMessage == msg {
                self?.statusMessage = nil
            }
        }
    }
}

// MARK: - Local Offline OCR (Apple Vision Framework)

enum OCRService {
    static func recognizeText(from image: NSImage, completion: @escaping @Sendable (Result<String, Error>) -> Void) {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            completion(.success(""))
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let request = VNRecognizeTextRequest { req, err in
                if let err = err {
                    DispatchQueue.main.async { completion(.failure(err)) }
                    return
                }
                let observations = req.results as? [VNRecognizedTextObservation] ?? []
                let lines = observations.compactMap { $0.topCandidates(1).first?.string }
                let text = lines.joined(separator: "\n")
                DispatchQueue.main.async { completion(.success(text)) }
            }
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            request.usesLanguageCorrection = true

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }
}
