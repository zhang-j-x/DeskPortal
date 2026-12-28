import Foundation
import AppKit
import DeskPortalCore

struct ScratchNote: Identifiable, Codable, Equatable {
    var id: UUID
    var title: String
    var content: String
    var updatedAt: Date
    var linkedFilePath: String? = nil
    var linkedFileMtime: TimeInterval? = nil

    var formattedTime: String {
        Self.formatter.string(from: updatedAt)
    }

    var isLikelyJSON: Bool {
        JSONTool.isLikelyJSON(content)
    }

    var lineCount: Int {
        TextSearchEngine.lineCount(of: content)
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
    @Published private(set) var statusMessage: String?
    @Published private(set) var externallyModifiedNoteIDs: Set<UUID> = []

    private let fm = FileManager.default
    private let ioQueue = DispatchQueue(label: "com.local.DeskPortal.editorIO", qos: .utility)
    private var dirtyNoteIDs = Set<UUID>()
    private var saveWorkItem: DispatchWorkItem?
    private var lastSyncedDiskContent: [UUID: String] = [:]
    private var lastSyncedFileSize: [UUID: Int64] = [:]
    private var linkedFileWatcherTimer: Timer?

    private static let shortTimestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HHmmss"
        return f
    }()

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
            dirtyNoteIDs.insert(welcome.id)
            persistAsync()
        } else {
            activeNoteID = notes.first?.id
            for note in notes where note.linkedFilePath != nil {
                lastSyncedDiskContent[note.id] = note.content
                if let path = note.linkedFilePath,
                   let attrs = try? fm.attributesOfItem(atPath: path),
                   let size = attrs[.size] as? Int64 {
                    lastSyncedFileSize[note.id] = size
                }
            }
        }
        startLinkedFileWatcher()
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
        dirtyNoteIDs.insert(noteID)
        schedulePersist()
    }

    func updateTitle(noteID: UUID, newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = notes.firstIndex(where: { $0.id == noteID }) else { return }
        notes[idx].title = trimmed
        notes[idx].updatedAt = Date()
        dirtyNoteIDs.insert(noteID)
        persistAsync()
    }

    @discardableResult
    func createBlankNote() -> ScratchNote {
        let stamp = Self.shortTimestampFormatter.string(from: Date())
        let note = ScratchNote(
            id: UUID(),
            title: L10n.shared.t("文本-\(stamp)", "Note-\(stamp)"),
            content: "",
            updatedAt: Date()
        )
        notes.insert(note, at: 0)
        activeNoteID = note.id
        dirtyNoteIDs.insert(note.id)
        persistAsync()
        showStatus(L10n.shared.t("已新建文本草稿", "New note created"))
        return note
    }

    @discardableResult
    func createNoteFromClipboard() -> ScratchNote? {
        let pb = NSPasteboard.general
        guard let raw = pb.string(forType: .string),
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showStatus(L10n.shared.t("剪贴板中没有文本内容", "No text in clipboard"))
            return nil
        }

        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let stamp = Self.shortTimestampFormatter.string(from: Date())
        let autoTitle = JSONTool.isLikelyJSON(trimmed)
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
        dirtyNoteIDs.insert(note.id)
        persistAsync()
        showStatus(L10n.shared.t("已从剪贴板生成「\(autoTitle)」", "Created \"\(autoTitle)\" from clipboard"))
        return note
    }

    func deleteNote(id: UUID) {
        let fileURL = notesDir.appendingPathComponent("\(id.uuidString).txt")
        ioQueue.async {
            try? FileManager.default.removeItem(at: fileURL)
        }
        notes.removeAll { $0.id == id }
        dirtyNoteIDs.remove(id)
        lastSyncedDiskContent.removeValue(forKey: id)
        lastSyncedFileSize.removeValue(forKey: id)
        externallyModifiedNoteIDs.remove(id)
        NotificationCenter.default.post(name: .deskPortalNoteDeleted, object: id)
        if notes.isEmpty {
            _ = createBlankNote()
        } else if activeNoteID == id {
            activeNoteID = notes.first?.id
        }
        persistAsync()
        showStatus(L10n.shared.t("已删除草稿", "Note deleted"))
    }

    // MARK: - JSON Format & Minify

    func formatJSON(noteID: UUID) {
        guard let idx = notes.firstIndex(where: { $0.id == noteID }) else { return }
        do {
            let formatted = try JSONTool.format(notes[idx].content)
            notes[idx].content = formatted
            notes[idx].updatedAt = Date()
            dirtyNoteIDs.insert(noteID)
            persistAsync()
            showStatus(L10n.shared.t("JSON 格式化成功", "JSON formatted"))
        } catch {
            showStatus(L10n.shared.t("JSON 格式错误：\(error.localizedDescription)", "Invalid JSON: \(error.localizedDescription)"))
        }
    }

    func minifyJSON(noteID: UUID) {
        guard let idx = notes.firstIndex(where: { $0.id == noteID }) else { return }
        do {
            let minified = try JSONTool.minify(notes[idx].content)
            notes[idx].content = minified
            notes[idx].updatedAt = Date()
            dirtyNoteIDs.insert(noteID)
            persistAsync()
            showStatus(L10n.shared.t("JSON 压缩完成", "JSON minified"))
        } catch {
            showStatus(L10n.shared.t("JSON 格式错误：\(error.localizedDescription)", "Invalid JSON: \(error.localizedDescription)"))
        }
    }

    // MARK: - Search & Replace (Unified with TextSearchEngine)

    func matchCount(in noteID: UUID, query: String, caseSensitive: Bool = false) -> Int {
        guard let content = notes.first(where: { $0.id == noteID })?.content else { return 0 }
        return TextSearchEngine.matchRanges(in: content, query: query, caseSensitive: caseSensitive).count
    }

    func replaceMatch(in noteID: UUID, find: String, at index: Int, replaceWith: String, caseSensitive: Bool = false) {
        guard let idx = notes.firstIndex(where: { $0.id == noteID }) else { return }
        if let result = TextSearchEngine.replacingMatch(
            in: notes[idx].content,
            query: find,
            at: index,
            with: replaceWith,
            caseSensitive: caseSensitive
        ) {
            notes[idx].content = result.newText
            notes[idx].updatedAt = Date()
            dirtyNoteIDs.insert(noteID)
            persistAsync()
            showStatus(L10n.shared.t("已替换 1 处", "Replaced 1 match"))
        } else {
            showStatus(L10n.shared.t("未找到匹配项", "No match found"))
        }
    }

    func replaceAll(in noteID: UUID, find: String, replaceWith: String, caseSensitive: Bool = false) {
        guard let idx = notes.firstIndex(where: { $0.id == noteID }) else { return }
        let res = TextSearchEngine.replacingAll(
            in: notes[idx].content,
            query: find,
            with: replaceWith,
            caseSensitive: caseSensitive
        )
        guard res.count > 0 else {
            showStatus(L10n.shared.t("未找到匹配项", "No match found"))
            return
        }
        notes[idx].content = res.newText
        notes[idx].updatedAt = Date()
        dirtyNoteIDs.insert(noteID)
        persistAsync()
        showStatus(L10n.shared.t("已全部替换 \(res.count) 处", "Replaced \(res.count) matches"))
    }

    func copyNoteContent(noteID: UUID) {
        guard let content = notes.first(where: { $0.id == noteID })?.content else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(content, forType: .string)
        showStatus(L10n.shared.t("已复制全文", "Copied text"))
    }

    // MARK: - Open Dropped / Selected Text File & Safe Write-Back

    func openFilePanel(initialDirectory: URL? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.title = L10n.shared.t("打开本地文本/配置文件", "Open Local Text/Config File")
        panel.prompt = L10n.shared.t("打开", "Open")
        if let dir = initialDirectory {
            panel.directoryURL = dir
        }
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK {
            for url in panel.urls {
                _ = openDroppedFile(url)
            }
        }
    }

    @discardableResult
    func openDroppedFile(_ url: URL) -> ScratchNote? {
        // Resolve symlinks so write-back updates the real target without replacing symlink
        let resolvedURL = url.resolvingSymlinksInPath().standardizedFileURL

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: resolvedURL.path, isDirectory: &isDir), !isDir.boolValue else {
            showStatus(L10n.shared.t("暂不支持直接拖入文件夹进行编辑", "Folders cannot be opened in text editor"))
            return nil
        }

        if let attrs = try? fm.attributesOfItem(atPath: resolvedURL.path),
           let size = attrs[.size] as? Int64, size > 5 * 1024 * 1024 {
            showStatus(L10n.shared.t("文件超过 5MB，暂不支持直接编辑", "File exceeds 5MB limit"))
            return nil
        }

        guard let data = try? Data(contentsOf: resolvedURL) else {
            showStatus(L10n.shared.t("无法读取「\(resolvedURL.lastPathComponent)」", "Cannot read \"\(resolvedURL.lastPathComponent)\""))
            return nil
        }

        // P0 binary guard: reject files with NUL bytes in the first 8KB unless valid UTF-16 BOM
        let hasUTF16BOM = data.count >= 2 && (
            (data[0] == 0xFF && data[1] == 0xFE) ||
            (data[0] == 0xFE && data[1] == 0xFF)
        )
        if !hasUTF16BOM && data.prefix(8192).contains(0) {
            showStatus(L10n.shared.t("「\(resolvedURL.lastPathComponent)」是二进制文件，不支持作为文本编辑", "\"\(resolvedURL.lastPathComponent)\" is a binary file"))
            return nil
        }

        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        guard let content = String(data: data, encoding: .utf8)
            ?? (hasUTF16BOM ? String(data: data, encoding: .utf16) : nil)
            ?? String(data: data, encoding: gb18030) else {
            showStatus(L10n.shared.t("无法作为文本读取「\(resolvedURL.lastPathComponent)」", "Cannot read \"\(resolvedURL.lastPathComponent)\" as text"))
            return nil
        }

        let attrs = try? fm.attributesOfItem(atPath: resolvedURL.path)
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970
        let fileSize = attrs?[.size] as? Int64

        if let idx = notes.firstIndex(where: { $0.linkedFilePath == resolvedURL.path }) {
            // P1 fix: do not silently overwrite unsaved local edits when re-opening an already-open tab
            activeNoteID = notes[idx].id
            if notes[idx].content == content {
                notes[idx].linkedFileMtime = mtime
                lastSyncedDiskContent[notes[idx].id] = content
                if let fileSize { lastSyncedFileSize[notes[idx].id] = fileSize }
                externallyModifiedNoteIDs.remove(notes[idx].id)
                showStatus(L10n.shared.t("已切换到「\(notes[idx].title)」", "Switched to \"\(notes[idx].title)\""))
            } else {
                showStatus(L10n.shared.t("已切换到「\(notes[idx].title)」（保留当前未保存修改）", "Switched to \"\(notes[idx].title)\" (unsaved edits preserved)"))
            }
            return notes[idx]
        }

        let note = ScratchNote(
            id: UUID(),
            title: resolvedURL.lastPathComponent,
            content: content,
            updatedAt: Date(),
            linkedFilePath: resolvedURL.path,
            linkedFileMtime: mtime
        )
        notes.insert(note, at: 0)
        activeNoteID = note.id
        lastSyncedDiskContent[note.id] = content
        if let fileSize { lastSyncedFileSize[note.id] = fileSize }
        externallyModifiedNoteIDs.remove(note.id)
        dirtyNoteIDs.insert(note.id)
        persistAsync()
        showStatus(L10n.shared.t("已打开「\(resolvedURL.lastPathComponent)」", "Opened \"\(resolvedURL.lastPathComponent)\""))
        return note
    }

    // MARK: - Live External File Watcher (Auto-Reload for Logs & External Edits)

    private func startLinkedFileWatcher() {
        linkedFileWatcherTimer?.invalidate()
        linkedFileWatcherTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollLinkedFiles()
            }
        }
    }

    private func pollLinkedFiles() {
        let targets: [(UUID, String, TimeInterval?, Int64?)] = notes.compactMap { note in
            guard let path = note.linkedFilePath else { return nil }
            return (note.id, path, note.linkedFileMtime, lastSyncedFileSize[note.id])
        }
        guard !targets.isEmpty else { return }

        ioQueue.async { [weak self] in
            let localFM = FileManager.default
            var updates: [(UUID, String, TimeInterval, Int64)] = []
            for (id, path, savedMtime, savedSize) in targets {
                guard let attrs = try? localFM.attributesOfItem(atPath: path),
                      let diskDate = attrs[.modificationDate] as? Date,
                      let diskSize = attrs[.size] as? Int64 else { continue }
                let diskMtime = diskDate.timeIntervalSince1970
                let mtimeChanged = savedMtime == nil || abs(diskMtime - (savedMtime ?? 0)) > 0.01
                let sizeChanged = savedSize == nil || diskSize != savedSize
                guard mtimeChanged || sizeChanged else { continue }
                guard diskSize <= 5 * 1024 * 1024 else { continue }
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { continue }

                let hasUTF16BOM = data.count >= 2 && (
                    (data[0] == 0xFF && data[1] == 0xFE) ||
                    (data[0] == 0xFE && data[1] == 0xFF)
                )
                if !hasUTF16BOM && data.prefix(8192).contains(0) { continue }

                let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
                guard let text = String(data: data, encoding: .utf8)
                    ?? (hasUTF16BOM ? String(data: data, encoding: .utf16) : nil)
                    ?? String(data: data, encoding: gb18030) else { continue }

                updates.append((id, text, diskMtime, diskSize))
            }

            guard !updates.isEmpty else { return }
            Task { @MainActor in
                self?.applyExternalUpdates(updates)
            }
        }
    }

    private func applyExternalUpdates(_ updates: [(UUID, String, TimeInterval, Int64)]) {
        for (id, newText, diskMtime, diskSize) in updates {
            guard let idx = notes.firstIndex(where: { $0.id == id }) else { continue }
            if notes[idx].content == newText {
                notes[idx].linkedFileMtime = diskMtime
                lastSyncedDiskContent[id] = newText
                lastSyncedFileSize[id] = diskSize
                externallyModifiedNoteIDs.remove(id)
                continue
            }

            let hasUnsavedLocalEdits = (lastSyncedDiskContent[id] != nil && notes[idx].content != lastSyncedDiskContent[id])
            if hasUnsavedLocalEdits {
                externallyModifiedNoteIDs.insert(id)
            } else {
                notes[idx].content = newText
                notes[idx].linkedFileMtime = diskMtime
                notes[idx].updatedAt = Date()
                lastSyncedDiskContent[id] = newText
                lastSyncedFileSize[id] = diskSize
                externallyModifiedNoteIDs.remove(id)
                dirtyNoteIDs.insert(id)
                schedulePersist()
                if activeNoteID == id {
                    showStatus(L10n.shared.t("已实时同步外部更新：\(notes[idx].title)", "Live synced: \(notes[idx].title)"))
                }
            }
        }
    }

    func reloadLinkedFile(noteID: UUID) {
        guard let idx = notes.firstIndex(where: { $0.id == noteID }),
              let url = notes[idx].linkedFileURL else { return }
        guard let data = try? Data(contentsOf: url) else {
            showStatus(L10n.shared.t("无法重新读取「\(url.lastPathComponent)」", "Cannot reload \"\(url.lastPathComponent)\""))
            return
        }
        let hasUTF16BOM = data.count >= 2 && (
            (data[0] == 0xFF && data[1] == 0xFE) ||
            (data[0] == 0xFE && data[1] == 0xFF)
        )
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        guard let content = String(data: data, encoding: .utf8)
            ?? (hasUTF16BOM ? String(data: data, encoding: .utf16) : nil)
            ?? String(data: data, encoding: gb18030) else { return }

        let attrs = try? fm.attributesOfItem(atPath: url.path)
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970
        let size = attrs?[.size] as? Int64

        notes[idx].content = content
        notes[idx].linkedFileMtime = mtime
        notes[idx].updatedAt = Date()
        lastSyncedDiskContent[noteID] = content
        if let size { lastSyncedFileSize[noteID] = size }
        externallyModifiedNoteIDs.remove(noteID)
        dirtyNoteIDs.insert(noteID)
        persistAsync()
        showStatus(L10n.shared.t("已从磁盘重新加载「\(notes[idx].title)」", "Reloaded \"\(notes[idx].title)\" from disk"))
    }

    func saveBackToLinkedFile(noteID: UUID) {
        guard let idx = notes.firstIndex(where: { $0.id == noteID }),
              let targetURL = notes[idx].linkedFileURL else { return }

        // Check for external modification conflict before overwriting
        if let savedMtime = notes[idx].linkedFileMtime,
           let diskDate = (try? fm.attributesOfItem(atPath: targetURL.path)[.modificationDate] as? Date),
           abs(diskDate.timeIntervalSince1970 - savedMtime) > 1.0 {
            let alert = NSAlert()
            alert.messageText = L10n.shared.t("原文件已在外部被修改", "Original File Changed on Disk")
            alert.informativeText = L10n.shared.t(
                "「\(targetURL.lastPathComponent)」自打开后已被其他程序修改，确定要用当前草稿覆盖吗？",
                "\"\(targetURL.lastPathComponent)\" was modified externally since opening. Overwrite with current draft?"
            )
            alert.addButton(withTitle: L10n.shared.t("覆盖保存", "Overwrite"))
            alert.addButton(withTitle: L10n.shared.t("取消", "Cancel"))
            if alert.runModal() != .alertFirstButtonReturn {
                return
            }
        }

        do {
            try notes[idx].content.write(to: targetURL, atomically: true, encoding: .utf8)
            let attrs = try? fm.attributesOfItem(atPath: targetURL.path)
            notes[idx].linkedFileMtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970
            lastSyncedDiskContent[noteID] = notes[idx].content
            if let size = attrs?[.size] as? Int64 { lastSyncedFileSize[noteID] = size }
            externallyModifiedNoteIDs.remove(noteID)
            dirtyNoteIDs.insert(noteID)
            persistAsync()
            showStatus(L10n.shared.t("已回写原文件「\(targetURL.lastPathComponent)」", "Saved back to \"\(targetURL.lastPathComponent)\""))
        } catch {
            showStatus(L10n.shared.t("回写失败：\(error.localizedDescription)", "Save back failed: \(error.localizedDescription)"))
        }
    }

    // MARK: - Save to Disk / Workspace Folder

    func saveNote(_ note: ScratchNote, customName: String, toDirectory dir: URL) {
        guard let validName = PathValidator.validatedChildName(customName) else {
            showStatus(L10n.shared.t("无效的文件名", "Invalid file name"))
            return
        }

        let fileName = validName.contains(".") ? validName : "\(validName).\(note.suggestedExtension)"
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
        guard PathValidator.isDirectChild(target, of: dir) else { return }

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

    func showStatus(_ msg: String) {
        statusMessage = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in
            if self?.statusMessage == msg {
                self?.statusMessage = nil
            }
        }
    }

    // MARK: - Incremental Background Persistence

    private func schedulePersist() {
        saveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.persistAsync()
        }
        saveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func persistAsync() {
        let notesSnapshot = notes
        let dirtySnapshot = dirtyNoteIDs
        dirtyNoteIDs.removeAll()
        let idxURL = indexURL
        let dir = notesDir

        ioQueue.async {
            if let data = try? JSONEncoder().encode(notesSnapshot) {
                try? data.write(to: idxURL, options: .atomic)
            }
            for note in notesSnapshot where dirtySnapshot.contains(note.id) {
                let fileURL = dir.appendingPathComponent("\(note.id.uuidString).txt")
                try? note.content.write(to: fileURL, atomically: true, encoding: .utf8)
            }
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

    private static func deriveTitle(from text: String, fallback: String) -> String {
        let firstLine = text.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleaned = firstLine
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        if cleaned.isEmpty { return fallback }
        return String(cleaned.prefix(16))
    }
}

extension Notification.Name {
    static let deskPortalNoteDeleted = Notification.Name("DeskPortalNoteDeleted")
}
