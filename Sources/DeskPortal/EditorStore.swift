import Foundation
import AppKit

struct ScratchNote: Identifiable, Codable, Equatable {
    var id: UUID
    var title: String
    var content: String
    var updatedAt: Date
    var linkedFilePath: String? = nil

    var formattedTime: String {
        Self.formatter.string(from: updatedAt)
    }

    var isLikelyJSON: Bool {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) ||
               (trimmed.hasPrefix("[") && trimmed.hasSuffix("]"))
    }

    var suggestedExtension: String {
        if let linked = linkedFilePath {
            let ext = URL(fileURLWithPath: linked).pathExtension
            if !ext.isEmpty { return ext }
        }
        return isLikelyJSON ? "json" : "txt"
    }

    var linkedFileURL: URL? {
        guard let p = linkedFilePath, !p.isEmpty else { return nil }
        return URL(fileURLWithPath: p)
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()
}

@MainActor
final class EditorStore: ObservableObject {
    static let shared = EditorStore()

    @Published var notes: [ScratchNote] = []
    @Published var activeNoteID: UUID?
    @Published var statusMessage: String?

    private let fm = FileManager.default
    private var saveWorkItem: DispatchWorkItem?

    private var notesDir: URL {
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent(".deskportal")
        let dir = base.appendingPathComponent("DeskPortal/notes", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var indexURL: URL {
        notesDir.appendingPathComponent("notes_index.json")
    }

    private init() {
        loadNotes()
        if notes.isEmpty {
            let welcome = ScratchNote(
                id: UUID(),
                title: L10n.shared.t("草稿 1", "Note 1"),
                content: "",
                updatedAt: Date()
            )
            notes = [welcome]
            activeNoteID = welcome.id
            persistNow()
        } else {
            activeNoteID = notes.first?.id
        }
    }

    var activeNoteIndex: Int? {
        guard let id = activeNoteID else { return notes.isEmpty ? nil : 0 }
        return notes.firstIndex(where: { $0.id == id }) ?? (notes.isEmpty ? nil : 0)
    }

    var activeNote: ScratchNote? {
        guard let idx = activeNoteIndex else { return nil }
        return notes[idx]
    }

    func bindingForContent(noteID: UUID) -> String {
        notes.first(where: { $0.id == noteID })?.content ?? ""
    }

    func updateContent(noteID: UUID, newContent: String) {
        guard let idx = notes.firstIndex(where: { $0.id == noteID }) else { return }
        guard notes[idx].content != newContent else { return }
        notes[idx].content = newContent
        notes[idx].updatedAt = Date()
        schedulePersist()
    }

    func updateTitle(noteID: UUID, newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = notes.firstIndex(where: { $0.id == noteID }) else { return }
        notes[idx].title = trimmed
        notes[idx].updatedAt = Date()
        persistNow()
    }

    @discardableResult
    func createBlankNote() -> ScratchNote {
        let stamp = Self.shortTimestamp()
        let note = ScratchNote(
            id: UUID(),
            title: L10n.shared.t("文本-\(stamp)", "Note-\(stamp)"),
            content: "",
            updatedAt: Date()
        )
        notes.insert(note, at: 0)
        activeNoteID = note.id
        persistNow()
        showStatus(L10n.shared.t("已新建文本草稿", "New note created"))
        return note
    }

    /// Reads current system clipboard text and automatically creates a new persisted text note file.
    @discardableResult
    func createNoteFromClipboard() -> ScratchNote? {
        let pb = NSPasteboard.general
        guard let raw = pb.string(forType: .string),
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showStatus(L10n.shared.t("剪贴板中没有文本内容", "No text in clipboard"))
            return nil
        }

        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let isJSON = (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) ||
                     (trimmed.hasPrefix("[") && trimmed.hasSuffix("]"))
        let stamp = Self.shortTimestamp()
        let autoTitle = isJSON
            ? "JSON-\(stamp)"
            : Self.deriveTitle(from: trimmed, fallback: L10n.shared.t("粘贴-\(stamp)", "Paste-\(stamp)"))

        let note = ScratchNote(
            id: UUID(),
            title: autoTitle,
            content: raw,
            updatedAt: Date()
        )
        notes.insert(note, at: 0)
        activeNoteID = note.id
        persistNow()
        showStatus(L10n.shared.t("已从剪贴板生成「\(autoTitle)」", "Created \"\(autoTitle)\" from clipboard"))
        return note
    }

    func deleteNote(id: UUID) {
        let fileURL = notesDir.appendingPathComponent("\(id.uuidString).txt")
        try? fm.removeItem(at: fileURL)
        notes.removeAll { $0.id == id }
        if notes.isEmpty {
            _ = createBlankNote()
        } else if activeNoteID == id {
            activeNoteID = notes.first?.id
        }
        persistNow()
        showStatus(L10n.shared.t("已删除草稿", "Note deleted"))
    }

    func clearAllNotes() {
        for n in notes {
            try? fm.removeItem(at: notesDir.appendingPathComponent("\(n.id.uuidString).txt"))
        }
        notes.removeAll()
        _ = createBlankNote()
        showStatus(L10n.shared.t("已清空全部草稿", "Cleared all notes"))
    }

    // MARK: - JSON Format & Minify

    func formatJSON(noteID: UUID) {
        guard let idx = notes.firstIndex(where: { $0.id == noteID }) else { return }
        let raw = notes[idx].content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = raw.data(using: .utf8), !raw.isEmpty else {
            showStatus(L10n.shared.t("内容为空", "Empty content"))
            return
        }
        do {
            let obj = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            let prettyData = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            if let formatted = String(data: prettyData, encoding: .utf8) {
                notes[idx].content = formatted
                notes[idx].updatedAt = Date()
                persistNow()
                showStatus(L10n.shared.t("JSON 格式化成功", "JSON formatted"))
            }
        } catch {
            showStatus(L10n.shared.t("JSON 格式错误：\(error.localizedDescription)", "Invalid JSON: \(error.localizedDescription)"))
        }
    }

    func minifyJSON(noteID: UUID) {
        guard let idx = notes.firstIndex(where: { $0.id == noteID }) else { return }
        let raw = notes[idx].content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = raw.data(using: .utf8), !raw.isEmpty else { return }
        do {
            let obj = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            let compactData = try JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes])
            if let minified = String(data: compactData, encoding: .utf8) {
                notes[idx].content = minified
                notes[idx].updatedAt = Date()
                persistNow()
                showStatus(L10n.shared.t("JSON 压缩完成", "JSON minified"))
            }
        } catch {
            showStatus(L10n.shared.t("JSON 格式错误：\(error.localizedDescription)", "Invalid JSON: \(error.localizedDescription)"))
        }
    }

    // MARK: - Search & Replace

    func matchCount(in noteID: UUID, query: String, caseSensitive: Bool = false) -> Int {
        guard !query.isEmpty, let content = notes.first(where: { $0.id == noteID })?.content else { return 0 }
        let options: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        var count = 0
        var searchRange = content.startIndex..<content.endIndex
        while let found = content.range(of: query, options: options, range: searchRange) {
            count += 1
            searchRange = found.upperBound..<content.endIndex
        }
        return count
    }

    func replaceFirst(in noteID: UUID, find: String, replaceWith: String, caseSensitive: Bool = false) {
        guard !find.isEmpty, let idx = notes.firstIndex(where: { $0.id == noteID }) else { return }
        let options: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        if let range = notes[idx].content.range(of: find, options: options) {
            notes[idx].content.replaceSubrange(range, with: replaceWith)
            notes[idx].updatedAt = Date()
            persistNow()
            showStatus(L10n.shared.t("已替换 1 处", "Replaced 1 match"))
        } else {
            showStatus(L10n.shared.t("未找到匹配项", "No match found"))
        }
    }

    func replaceAll(in noteID: UUID, find: String, replaceWith: String, caseSensitive: Bool = false) {
        guard !find.isEmpty, let idx = notes.firstIndex(where: { $0.id == noteID }) else { return }
        let count = matchCount(in: noteID, query: find, caseSensitive: caseSensitive)
        guard count > 0 else {
            showStatus(L10n.shared.t("未找到匹配项", "No match found"))
            return
        }
        let options: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        notes[idx].content = notes[idx].content.replacingOccurrences(of: find, with: replaceWith, options: options)
        notes[idx].updatedAt = Date()
        persistNow()
        showStatus(L10n.shared.t("已全部替换 \(count) 处", "Replaced \(count) matches"))
    }

    func copyNoteContent(noteID: UUID) {
        guard let content = notes.first(where: { $0.id == noteID })?.content else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(content, forType: .string)
        showStatus(L10n.shared.t("已复制全文", "Copied text"))
    }

    // MARK: - Open Dropped Text File & Save Back

    @discardableResult
    func openDroppedFile(_ url: URL) -> ScratchNote? {
        let stdURL = url.standardizedFileURL
        // If already opened from this exact file, focus it and reload fresh content
        if let idx = notes.firstIndex(where: { $0.linkedFilePath == stdURL.path }) {
            if let fresh = try? String(contentsOf: stdURL, encoding: .utf8) {
                notes[idx].content = fresh
                notes[idx].updatedAt = Date()
            }
            activeNoteID = notes[idx].id
            persistNow()
            showStatus(L10n.shared.t("已重新载入「\(stdURL.lastPathComponent)」", "Reloaded \"\(stdURL.lastPathComponent)\""))
            return notes[idx]
        }

        // Guard against huge binary files (> 5 MB)
        if let attrs = try? fm.attributesOfItem(atPath: stdURL.path),
           let size = attrs[.size] as? Int64, size > 5 * 1024 * 1024 {
            showStatus(L10n.shared.t("文件超过 5MB，暂不支持直接编辑", "File exceeds 5MB limit"))
            return nil
        }

        guard let data = try? Data(contentsOf: stdURL),
              let content = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            showStatus(L10n.shared.t("无法作为文本读取「\(stdURL.lastPathComponent)」", "Cannot read \"\(stdURL.lastPathComponent)\" as text"))
            return nil
        }

        let note = ScratchNote(
            id: UUID(),
            title: stdURL.lastPathComponent,
            content: content,
            updatedAt: Date(),
            linkedFilePath: stdURL.path
        )
        notes.insert(note, at: 0)
        activeNoteID = note.id
        persistNow()
        showStatus(L10n.shared.t("已打开「\(stdURL.lastPathComponent)」", "Opened \"\(stdURL.lastPathComponent)\""))
        return note
    }

    func saveBackToLinkedFile(noteID: UUID) {
        guard let note = notes.first(where: { $0.id == noteID }),
              let targetURL = note.linkedFileURL else { return }
        do {
            try note.content.write(to: targetURL, atomically: true, encoding: .utf8)
            showStatus(L10n.shared.t("已回写原文件「\(targetURL.lastPathComponent)」", "Saved back to \"\(targetURL.lastPathComponent)\""))
        } catch {
            showStatus(L10n.shared.t("回写失败：\(error.localizedDescription)", "Save back failed: \(error.localizedDescription)"))
        }
    }

    // MARK: - Save to Disk / Workspace Folder

    func saveNote(_ note: ScratchNote, customName: String, toDirectory dir: URL) {
        let trimmed = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed != ".",
              trimmed != "..",
              !trimmed.contains("/"),
              !trimmed.contains(":") else {
            showStatus(L10n.shared.t("无效的文件名", "Invalid file name"))
            return
        }

        let fileName = trimmed.contains(".") ? trimmed : "\(trimmed).\(note.suggestedExtension)"
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var target = dir.appendingPathComponent(fileName)
        if fm.fileExists(atPath: target.path) {
            let ext = target.pathExtension
            let base = target.deletingPathExtension().lastPathComponent
            for i in 2...999 {
                let candidate = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(i)" : "\(base) \(i).\(ext)")
                if !fm.fileExists(atPath: candidate.path) {
                    target = candidate
                    break
                }
            }
        }
        guard target.standardizedFileURL.deletingLastPathComponent().path == dir.standardizedFileURL.path else { return }

        do {
            try note.content.write(to: target, atomically: true, encoding: .utf8)
            showStatus(L10n.shared.t("已保存到 \(dir.lastPathComponent)/\(target.lastPathComponent)", "Saved to \(dir.lastPathComponent)/\(target.lastPathComponent)"))
        } catch {
            showStatus(L10n.shared.t("保存失败：\(error.localizedDescription)", "Save failed: \(error.localizedDescription)"))
        }
    }

    func saveNoteWithSystemPanel(_ note: ScratchNote, suggestedName: String) {
        let panel = NSSavePanel()
        let clean = suggestedName.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = clean.isEmpty ? note.title : clean
        panel.nameFieldStringValue = base.contains(".") ? base : "\(base).\(note.suggestedExtension)"
        panel.canCreateDirectories = true
        panel.prompt = L10n.shared.t("保存文件", "Save File")

        if panel.runModal() == .OK, let url = panel.url {
            do {
                try note.content.write(to: url, atomically: true, encoding: .utf8)
                showStatus(L10n.shared.t("已保存：\(url.lastPathComponent)", "Saved: \(url.lastPathComponent)"))
            } catch {
                showStatus(L10n.shared.t("保存失败：\(error.localizedDescription)", "Save failed: \(error.localizedDescription)"))
            }
        }
    }

    // MARK: - Persistence

    private func schedulePersist() {
        saveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.persistNow()
        }
        saveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func persistNow() {
        if let data = try? JSONEncoder().encode(notes) {
            try? data.write(to: indexURL, options: .atomic)
        }
        // Also mirror each note as an individual readable .txt/.json file inside notesDir
        for note in notes {
            let fileURL = notesDir.appendingPathComponent("\(note.id.uuidString).txt")
            try? note.content.write(to: fileURL, atomically: true, encoding: .utf8)
        }
    }

    private func loadNotes() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([ScratchNote].self, from: data) else {
            notes = []
            return
        }
        notes = decoded
    }

    private func showStatus(_ msg: String) {
        statusMessage = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in
            if self?.statusMessage == msg {
                self?.statusMessage = nil
            }
        }
    }

    private static func shortTimestamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "HHmmss"
        return f.string(from: Date())
    }

    private static func deriveTitle(from text: String, fallback: String) -> String {
        let firstLine = text.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleaned = firstLine
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        if cleaned.isEmpty { return fallback }
        return String(cleaned.prefix(16))
    }
}

// MARK: - Line-by-Line Side-by-Side Diff Engine

enum DiffLineKind {
    case unchanged
    case removed
    case added
    case modified
}

struct SideBySideDiffRow: Identifiable {
    let id = UUID()
    let leftLineNumber: Int?
    let leftText: String
    let rightLineNumber: Int?
    let rightText: String
    let kind: DiffLineKind
}

enum TextDiffEngine {
    static func computeSideBySide(left: String, right: String) -> [SideBySideDiffRow] {
        let leftLines = left.isEmpty ? [] : left.components(separatedBy: "\n")
        let rightLines = right.isEmpty ? [] : right.components(separatedBy: "\n")
        let diff = rightLines.difference(from: leftLines)

        var removedOffsets = Set<Int>()
        var insertedByOffset: [Int: String] = [:]
        for change in diff {
            switch change {
            case .remove(let offset, _, _):
                removedOffsets.insert(offset)
            case .insert(let offset, let element, _):
                insertedByOffset[offset] = element
            }
        }

        var rows: [SideBySideDiffRow] = []
        var li = 0
        var ri = 0

        while li < leftLines.count || ri < rightLines.count {
            var pendingRemoved: [(Int, String)] = []
            while li < leftLines.count && removedOffsets.contains(li) {
                pendingRemoved.append((li + 1, leftLines[li]))
                li += 1
            }

            var pendingAdded: [(Int, String)] = []
            while ri < rightLines.count && insertedByOffset[ri] != nil {
                pendingAdded.append((ri + 1, rightLines[ri]))
                ri += 1
            }

            if !pendingRemoved.isEmpty || !pendingAdded.isEmpty {
                let count = max(pendingRemoved.count, pendingAdded.count)
                for k in 0..<count {
                    let lItem = k < pendingRemoved.count ? pendingRemoved[k] : nil
                    let rItem = k < pendingAdded.count ? pendingAdded[k] : nil
                    let kind: DiffLineKind
                    if lItem != nil && rItem != nil {
                        kind = .modified
                    } else if lItem != nil {
                        kind = .removed
                    } else {
                        kind = .added
                    }
                    rows.append(SideBySideDiffRow(
                        leftLineNumber: lItem?.0,
                        leftText: lItem?.1 ?? "",
                        rightLineNumber: rItem?.0,
                        rightText: rItem?.1 ?? "",
                        kind: kind
                    ))
                }
            } else if li < leftLines.count && ri < rightLines.count {
                rows.append(SideBySideDiffRow(
                    leftLineNumber: li + 1,
                    leftText: leftLines[li],
                    rightLineNumber: ri + 1,
                    rightText: rightLines[ri],
                    kind: .unchanged
                ))
                li += 1
                ri += 1
            } else {
                break
            }
        }
        return rows
    }
}
