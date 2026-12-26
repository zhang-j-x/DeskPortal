import Foundation
import AppKit
import Quartz

@MainActor
final class FolderStore: ObservableObject {
    @Published var config: PortalConfig
    @Published var currentURL: URL
    @Published var items: [FileItem] = []
    @Published var searchText: String = "" {
        didSet {
            if isGlobalSearch {
                refreshGlobalSearch()
            }
        }
    }
    @Published var isGlobalSearch: Bool = false {
        didSet {
            if isGlobalSearch {
                refreshGlobalSearch()
            } else {
                globalSearchItems = []
            }
        }
    }
    @Published var globalSearchItems: [FileItem] = []
    @Published var selectedCategory: FileCategory = .all
    @Published var selectedItemIDs: Set<String> = []
    @Published var isShowingClipboard: Bool = false
    @Published var statusMessage: String?
    @Published var isDropTargeted: Bool = false

    var onConfigChanged: ((PortalConfig) -> Void)?

    private var folderWatcher: DispatchSourceFileSystemObject?
    private var watchedFileDescriptor: Int32 = -1
    private var workspaceWatcher: DispatchSourceFileSystemObject?
    private var workspaceFD: Int32 = -1
    private var refreshDebounceWorkItem: DispatchWorkItem?
    private var workspaceDebounceWorkItem: DispatchWorkItem?
    private var globalSearchTask: Task<Void, Never>?
    private let fm = FileManager.default

    init(config: PortalConfig) {
        self.config = config
        let url = URL(fileURLWithPath: config.activeTab.rootPath)
        self.currentURL = url
        ensureDirectoryExists(url)
        syncWorkspaceSubfoldersToTabs()
        reloadFiles()
        startWatching(url: url)
        startWatchingWorkspaceRoot()
    }

    deinit {
        if let watcher = folderWatcher {
            watcher.cancel()
        } else if watchedFileDescriptor >= 0 {
            close(watchedFileDescriptor)
        }
        if let wsWatcher = workspaceWatcher {
            wsWatcher.cancel()
        } else if workspaceFD >= 0 {
            close(workspaceFD)
        }
    }

    var workspaceRootURL: URL {
        URL(fileURLWithPath: config.rootPath)
    }

    var rootURL: URL {
        URL(fileURLWithPath: config.activeTab.rootPath)
    }

    var canGoUp: Bool {
        currentURL.standardizedFileURL.path != rootURL.standardizedFileURL.path
    }

    var relativeBreadcrumbs: [URL] {
        let rootPath = rootURL.standardizedFileURL.path
        let currPath = currentURL.standardizedFileURL.path
        guard currPath.hasPrefix(rootPath) else {
            return [currentURL]
        }
        var result: [URL] = [rootURL]
        let remainder = String(currPath.dropFirst(rootPath.count))
        let parts = remainder.split(separator: "/").map(String.init)
        var running = rootURL
        for p in parts {
            running = running.appendingPathComponent(p)
            result.append(running)
        }
        return result
    }

    var activeSourceItems: [FileItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if isGlobalSearch && !query.isEmpty {
            return globalSearchItems
        }
        return items
    }

    var categoryCounts: [FileCategory: Int] {
        var counts: [FileCategory: Int] = [.all: activeSourceItems.count]
        for item in activeSourceItems {
            counts[item.category, default: 0] += 1
        }
        return counts
    }

    func isPinned(_ item: FileItem) -> Bool {
        config.pinnedPaths.contains(item.url.standardizedFileURL.path)
    }

    func togglePin(_ item: FileItem) {
        let path = item.url.standardizedFileURL.path
        updateConfig { cfg in
            if let idx = cfg.pinnedPaths.firstIndex(of: path) {
                cfg.pinnedPaths.remove(at: idx)
            } else {
                cfg.pinnedPaths.append(path)
            }
        }
    }

    var displayedItems: [FileItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = activeSourceItems

        let filtered = source.filter { item in
            if selectedCategory != .all && item.category != selectedCategory {
                return false
            }
            if !isGlobalSearch && !query.isEmpty {
                return item.name.localizedStandardContains(query)
            }
            return true
        }

        let pinnedSet = Set(config.pinnedPaths)

        return filtered.sorted { a, b in
            let aPinned = pinnedSet.contains(a.url.standardizedFileURL.path)
            let bPinned = pinnedSet.contains(b.url.standardizedFileURL.path)
            if aPinned != bPinned {
                return aPinned
            }

            if config.foldersFirst {
                let aFolder = a.isDirectory && !a.isPackage
                let bFolder = b.isDirectory && !b.isPackage
                if aFolder != bFolder {
                    return aFolder
                }
            }

            let ordered: ComparisonResult
            switch config.sortField {
            case .name:
                ordered = a.name.localizedStandardCompare(b.name)
            case .dateModified:
                ordered = a.dateModified.compare(b.dateModified)
            case .size:
                if a.size == b.size {
                    ordered = a.name.localizedStandardCompare(b.name)
                } else {
                    ordered = a.size < b.size ? .orderedAscending : .orderedDescending
                }
            case .kind:
                let extCmp = a.fileExtension.localizedStandardCompare(b.fileExtension)
                ordered = extCmp == .orderedSame ? a.name.localizedStandardCompare(b.name) : extCmp
            }

            if ordered == .orderedSame {
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
            return config.sortAscending ? (ordered == .orderedAscending) : (ordered == .orderedDescending)
        }
    }

    func updateConfig(_ mutate: (inout PortalConfig) -> Void) {
        mutate(&config)
        onConfigChanged?(config)
    }

    /// Rejects path traversal components (., .., /, :, empty) and verifies target remains inside parent directory.
    private func validatedChildName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed != ".",
              trimmed != "..",
              !trimmed.contains("/"),
              !trimmed.contains(":") else {
            return nil
        }
        return trimmed
    }

    private func isDirectChild(_ child: URL, of parent: URL) -> Bool {
        child.standardizedFileURL.deletingLastPathComponent().path == parent.standardizedFileURL.path
    }

    func changeRootFolder(to url: URL) {
        ensureDirectoryExists(url)
        let defaultSub = url.appendingPathComponent("default")
        ensureDirectoryExists(defaultSub)
        let defaultTab = PortalTab(title: "default", rootPath: defaultSub.path, isDefault: true)
        updateConfig { cfg in
            cfg.rootPath = url.path
            cfg.title = url.lastPathComponent
            cfg.tabs = [defaultTab]
            cfg.activeTabID = defaultTab.id
        }
        syncWorkspaceSubfoldersToTabs()
        startWatchingWorkspaceRoot()
        navigate(to: defaultSub)
    }

    // MARK: - Tab Management

    func selectTab(_ tab: PortalTab) {
        isShowingClipboard = false
        guard tab.id != config.activeTabID || currentURL.standardizedFileURL.path != URL(fileURLWithPath: tab.rootPath).standardizedFileURL.path else {
            return
        }
        let url = URL(fileURLWithPath: tab.rootPath)
        ensureDirectoryExists(url)
        updateConfig { cfg in
            cfg.activeTabID = tab.id
        }
        navigate(to: url)
    }

    func createWorkspaceTab(named rawName: String) {
        isShowingClipboard = false
        guard let sanitized = validatedChildName(rawName) else {
            showTransientStatus(L10n.shared.t("无效的分组名称", "Invalid tab name"))
            return
        }

        let targetURL = workspaceRootURL.appendingPathComponent(sanitized)
        guard isDirectChild(targetURL, of: workspaceRootURL) else { return }
        ensureDirectoryExists(targetURL)

        if let existing = config.tabs.first(where: {
            URL(fileURLWithPath: $0.rootPath).standardizedFileURL == targetURL.standardizedFileURL
        }) {
            selectTab(existing)
            showTransientStatus("已切换到「\(existing.title)」")
            return
        }

        let newTab = PortalTab(title: sanitized, rootPath: targetURL.path, isDefault: false)
        updateConfig { cfg in
            cfg.tabs.append(newTab)
            cfg.activeTabID = newTab.id
        }
        navigate(to: targetURL)
        showTransientStatus("已创建分组「\(sanitized)」")
    }

    func addTab(for url: URL) {
        ensureDirectoryExists(url)
        if let existing = config.tabs.first(where: {
            URL(fileURLWithPath: $0.rootPath).standardizedFileURL == url.standardizedFileURL
        }) {
            selectTab(existing)
            showTransientStatus("已切换到「\(existing.title)」")
            return
        }
        let newTab = PortalTab(title: url.lastPathComponent, rootPath: url.path, isDefault: false)
        updateConfig { cfg in
            cfg.tabs.append(newTab)
            cfg.activeTabID = newTab.id
        }
        navigate(to: url)
        showTransientStatus("已添加标签「\(newTab.title)」")
    }

    func renameTab(_ tab: PortalTab, to rawName: String) {
        guard !tab.isDefault else { return }
        guard let sanitized = validatedChildName(rawName), sanitized != tab.title else {
            if rawName.trimmingCharacters(in: .whitespacesAndNewlines) != tab.title {
                showTransientStatus(L10n.shared.t("无效的标签名称", "Invalid tab name"))
            }
            return
        }

        let oldURL = URL(fileURLWithPath: tab.rootPath)
        let parentURL = oldURL.deletingLastPathComponent()
        let newURL = parentURL.appendingPathComponent(sanitized)
        guard isDirectChild(newURL, of: parentURL) else { return }
        var finalURL = oldURL

        if oldURL.standardizedFileURL != newURL.standardizedFileURL {
            do {
                if !fm.fileExists(atPath: newURL.path) {
                    try fm.moveItem(at: oldURL, to: newURL)
                    finalURL = newURL
                } else {
                    showTransientStatus("目录「\(sanitized)」已存在")
                    return
                }
            } catch {
                showTransientStatus("重命名目录失败：\(error.localizedDescription)")
                return
            }
        }

        let wasActive = (config.activeTabID == tab.id)
        updateConfig { cfg in
            if let idx = cfg.tabs.firstIndex(where: { $0.id == tab.id }) {
                cfg.tabs[idx].title = sanitized
                cfg.tabs[idx].rootPath = finalURL.path
            }
        }
        if wasActive {
            navigate(to: finalURL)
        }
        showTransientStatus("已重命名为「\(sanitized)」")
    }

    func closeTab(_ tab: PortalTab, trashDirectory: Bool = false) {
        guard !tab.isDefault, config.tabs.count > 1 else { return }
        guard let idx = config.tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        let wasActive = (config.activeTabID == tab.id)
        let tabURL = URL(fileURLWithPath: tab.rootPath)
        var nextTab: PortalTab?

        updateConfig { cfg in
            cfg.tabs.remove(at: idx)
            if wasActive {
                let targetIdx = min(idx, cfg.tabs.count - 1)
                let chosen = cfg.tabs[targetIdx]
                cfg.activeTabID = chosen.id
                nextTab = chosen
            }
        }

        if trashDirectory {
            if isDirectChild(tabURL, of: workspaceRootURL) {
                try? fm.trashItem(at: tabURL, resultingItemURL: nil)
                showTransientStatus(L10n.shared.t("已将「\(tab.title)」移入废纸篓", "Moved \"\(tab.title)\" to Trash"))
            }
        }
        if let next = nextTab {
            navigate(to: URL(fileURLWithPath: next.rootPath))
        }
    }

    func moveRootLooseItemsToDefault() {
        let defaultURL = workspaceRootURL.appendingPathComponent("default")
        ensureDirectoryExists(defaultURL)
        let tabPaths = Set(config.tabs.map { URL(fileURLWithPath: $0.rootPath).standardizedFileURL.path })

        guard let entries = try? fm.contentsOfDirectory(
            at: workspaceRootURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }

        var moved = 0
        for entry in entries {
            let stdPath = entry.standardizedFileURL.path
            if tabPaths.contains(stdPath) || stdPath == defaultURL.standardizedFileURL.path {
                continue
            }
            let dest = uniqueURL(for: defaultURL.appendingPathComponent(entry.lastPathComponent))
            if (try? fm.moveItem(at: entry, to: dest)) != nil {
                moved += 1
            }
        }
        reloadFiles()
        if moved > 0 {
            showTransientStatus("已将根目录 \(moved) 项移入 default")
        } else {
            showTransientStatus("根目录没有需要归集的散落文件")
        }
    }

    func importDroppedURLs(_ urls: [URL], to destinationDir: URL, copyInsteadOfMove: Bool) {
        ensureDirectoryExists(destinationDir)
        var successCount = 0
        for source in urls {
            let stdSrc = source.standardizedFileURL
            let stdParent = stdSrc.deletingLastPathComponent().standardizedFileURL
            if stdParent == destinationDir.standardizedFileURL {
                continue
            }
            if destinationDir.standardizedFileURL.path.hasPrefix(stdSrc.path + "/") {
                continue
            }
            let target = uniqueURL(for: destinationDir.appendingPathComponent(stdSrc.lastPathComponent))
            do {
                if copyInsteadOfMove {
                    try fm.copyItem(at: stdSrc, to: target)
                } else {
                    do {
                        try fm.moveItem(at: stdSrc, to: target)
                    } catch {
                        try fm.copyItem(at: stdSrc, to: target)
                    }
                }
                successCount += 1
            } catch {
                showTransientStatus("拖入失败：\(error.localizedDescription)")
            }
        }
        if successCount > 0 {
            reloadFiles()
            let folderName = destinationDir.lastPathComponent
            showTransientStatus(copyInsteadOfMove ? "已复制 \(successCount) 项到「\(folderName)」" : "已移入 \(successCount) 项到「\(folderName)」")
        }
    }

    func chooseRootFolderPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = currentURL
        panel.prompt = "映射到此文件夹"
        panel.message = "选择一个本地文件夹（建议放在桌面/文稿以外，避免触发 iCloud 同步）"

        if panel.runModal() == .OK, let url = panel.url {
            changeRootFolder(to: url)
        }
    }

    func navigate(to url: URL) {
        currentURL = url
        selectedItemIDs.removeAll()
        searchText = ""
        selectedCategory = .all
        reloadFiles()
        startWatching(url: url)
    }

    func goUp() {
        guard canGoUp else { return }
        navigate(to: currentURL.deletingLastPathComponent())
    }

    func reloadFiles() {
        let keys: [URLResourceKey] = [
            .isDirectoryKey,
            .isPackageKey,
            .fileSizeKey,
            .totalFileSizeKey,
            .contentModificationDateKey,
            .isHiddenKey
        ]
        let options: FileManager.DirectoryEnumerationOptions = config.showHiddenFiles ? [] : [.skipsHiddenFiles]

        do {
            let urls = try fm.contentsOfDirectory(at: currentURL, includingPropertiesForKeys: keys, options: options)
            var loaded: [FileItem] = []
            loaded.reserveCapacity(urls.count)

            for url in urls {
                let values = try? url.resourceValues(forKeys: Set(keys))
                let isDir = values?.isDirectory ?? false
                let isPkg = values?.isPackage ?? false
                let fileSize = Int64(values?.fileSize ?? values?.totalFileSize ?? 0)
                let modDate = values?.contentModificationDate ?? Date.distantPast
                let category = FileCategory.classify(url: url, isDirectory: isDir && !isPkg)

                loaded.append(FileItem(
                    id: url.path,
                    url: url,
                    name: url.lastPathComponent,
                    isDirectory: isDir,
                    isPackage: isPkg,
                    size: fileSize,
                    dateModified: modDate,
                    category: category,
                    fileExtension: url.pathExtension.lowercased()
                ))
            }
            self.items = loaded
            self.statusMessage = nil
        } catch {
            self.items = []
            self.statusMessage = "无法读取目录：\(error.localizedDescription)"
        }
    }

    // MARK: - File Operations

    func openItem(_ item: FileItem) {
        if item.isDirectory && !item.isPackage {
            navigate(to: item.url)
        } else {
            NSWorkspace.shared.open(item.url)
        }
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openCurrentInFinder() {
        NSWorkspace.shared.open(currentURL)
    }

    func copyPath(_ url: URL) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(url.path, forType: .string)
        showTransientStatus("已复制路径")
    }

    func copyFileToPasteboard(_ url: URL) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([url as NSURL])
        showTransientStatus("已复制文件")
    }

    func createNewFolder(named rawName: String) {
        guard let name = validatedChildName(rawName) else {
            showTransientStatus(L10n.shared.t("无效的文件夹名称", "Invalid folder name"))
            return
        }
        let target = uniqueURL(for: currentURL.appendingPathComponent(name))
        guard isDirectChild(target, of: currentURL) else { return }
        do {
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            reloadFiles()
            showTransientStatus(L10n.shared.t("已新建文件夹「\(target.lastPathComponent)」", "Created folder \"\(target.lastPathComponent)\""))
        } catch {
            showTransientStatus(L10n.shared.t("新建失败：\(error.localizedDescription)", "Create failed: \(error.localizedDescription)"))
        }
    }

    func renameItem(_ item: FileItem, to rawName: String) {
        guard let newName = validatedChildName(rawName), newName != item.name else {
            if rawName.trimmingCharacters(in: .whitespacesAndNewlines) != item.name {
                showTransientStatus(L10n.shared.t("无效的文件名", "Invalid file name"))
            }
            return
        }
        let parent = item.url.deletingLastPathComponent()
        let dest = parent.appendingPathComponent(newName)
        guard isDirectChild(dest, of: parent) else { return }
        do {
            try fm.moveItem(at: item.url, to: dest)
            reloadFiles()
            showTransientStatus(L10n.shared.t("已重命名为「\(newName)」", "Renamed to \"\(newName)\""))
        } catch {
            showTransientStatus(L10n.shared.t("重命名失败：\(error.localizedDescription)", "Rename failed: \(error.localizedDescription)"))
        }
    }

    func trashItems(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        var count = 0
        for url in urls {
            do {
                try fm.trashItem(at: url, resultingItemURL: nil)
                count += 1
            } catch {
                showTransientStatus("删除失败：\(error.localizedDescription)")
            }
        }
        if count > 0 {
            selectedItemIDs.removeAll()
            reloadFiles()
            showTransientStatus("已移入废纸篓（\(count) 项）")
        }
    }

    func quickLookSelected() {
        let selectedURLs = displayedItems.filter { selectedItemIDs.contains($0.id) }.map(\.url)
        guard let first = selectedURLs.first else { return }
        QuickLookCoordinator.shared.preview(urls: selectedURLs.isEmpty ? [first] : selectedURLs)
    }

    func quickLook(url: URL) {
        QuickLookCoordinator.shared.preview(urls: [url])
    }

    // MARK: - Keyboard Navigation & Clipboard Paste

    func moveSelection(delta: Int) {
        let list = displayedItems
        guard !list.isEmpty else { return }
        if let currentID = selectedItemIDs.first,
           let idx = list.firstIndex(where: { $0.id == currentID }) {
            let nextIdx = max(0, min(list.count - 1, idx + delta))
            selectedItemIDs = [list[nextIdx].id]
        } else {
            selectedItemIDs = [delta >= 0 ? list[0].id : list[list.count - 1].id]
        }
    }

    func openSelected() {
        let list = displayedItems
        guard let firstID = selectedItemIDs.first,
              let item = list.first(where: { $0.id == firstID }) else { return }
        openItem(item)
    }

    func trashSelected() {
        let urls = displayedItems.filter { selectedItemIDs.contains($0.id) }.map(\.url)
        trashItems(urls)
    }

    func pasteFromClipboard() {
        let pb = NSPasteboard.general

        // 1. Check for copied file URLs
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            importDroppedURLs(urls, to: currentURL, copyInsteadOfMove: true)
            return
        }

        // 2. Check for image (e.g. screenshot)
        if let image = NSImage(pasteboard: pb),
           let tiff = image.tiffRepresentation,
           let bitmap = NSBitmapImageRep(data: tiff),
           let pngData = bitmap.representation(using: .png, properties: [:]) {
            let stamp = Self.timestampString()
            let target = uniqueURL(for: currentURL.appendingPathComponent("截图-\(stamp).png"))
            do {
                try pngData.write(to: target)
                reloadFiles()
                showTransientStatus("已粘贴图片「\(target.lastPathComponent)」")
            } catch {
                showTransientStatus("保存图片失败：\(error.localizedDescription)")
            }
            return
        }

        // 3. Check for plain text / code / log snippet
        if let text = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            let stamp = Self.timestampString()
            let target = uniqueURL(for: currentURL.appendingPathComponent("剪贴板-\(stamp).md"))
            do {
                try text.write(to: target, atomically: true, encoding: .utf8)
                reloadFiles()
                showTransientStatus("已粘贴文本「\(target.lastPathComponent)」")
            } catch {
                showTransientStatus("保存文本失败：\(error.localizedDescription)")
            }
            return
        }

        showTransientStatus("剪贴板为空或不支持的内容")
    }

    func saveClipboardEntryToCurrentFolder(_ entry: ClipboardEntry) {
        let stamp = Self.timestampString()
        let defaultName = entry.kind == .image ? "截图-\(stamp)" : "剪贴板-\(stamp)"
        saveClipboardEntry(entry, customName: defaultName, toDirectory: currentURL)
    }

    func saveClipboardEntry(_ entry: ClipboardEntry, customName: String, toDirectory dir: URL) {
        ensureDirectoryExists(dir)
        let cleaned = customName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
        let stamp = Self.timestampString()

        switch entry.kind {
        case .text:
            guard let text = entry.text else { return }
            let base = cleaned.isEmpty ? "剪贴板-\(stamp)" : cleaned
            let fileName = base.contains(".") ? base : "\(base).md"
            let target = uniqueURL(for: dir.appendingPathComponent(fileName))
            do {
                try text.write(to: target, atomically: true, encoding: .utf8)
                reloadFiles()
                ClipboardStore.shared.statusMessage = "已保存到 \(dir.lastPathComponent)/\(target.lastPathComponent)"
            } catch {
                ClipboardStore.shared.statusMessage = "保存失败：\(error.localizedDescription)"
            }
        case .image:
            guard let srcURL = ClipboardStore.shared.imageURL(for: entry) else { return }
            let base = cleaned.isEmpty ? "截图-\(stamp)" : cleaned
            let fileName = base.lowercased().hasSuffix(".png") ? base : "\(base).png"
            let target = uniqueURL(for: dir.appendingPathComponent(fileName))
            do {
                try fm.copyItem(at: srcURL, to: target)
                reloadFiles()
                ClipboardStore.shared.statusMessage = "已保存到 \(dir.lastPathComponent)/\(target.lastPathComponent)"
            } catch {
                ClipboardStore.shared.statusMessage = "保存失败：\(error.localizedDescription)"
            }
        }
    }

    func saveClipboardImageWithSystemPanel(_ entry: ClipboardEntry, suggestedName: String) {
        guard let srcURL = ClipboardStore.shared.imageURL(for: entry) else { return }
        let panel = NSSavePanel()
        panel.directoryURL = currentURL
        let cleanName = suggestedName.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = cleanName.isEmpty ? "截图-\(Self.timestampString())" : cleanName
        panel.nameFieldStringValue = base.lowercased().hasSuffix(".png") ? base : "\(base).png"
        panel.canCreateDirectories = true
        panel.prompt = "保存图片"

        if panel.runModal() == .OK, let dest = panel.url {
            do {
                if fm.fileExists(atPath: dest.path) {
                    try fm.removeItem(at: dest)
                }
                try fm.copyItem(at: srcURL, to: dest)
                reloadFiles()
                ClipboardStore.shared.statusMessage = "已保存：\(dest.lastPathComponent)"
            } catch {
                ClipboardStore.shared.statusMessage = "保存失败：\(error.localizedDescription)"
            }
        }
    }

    private static func timestampString() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }

    // MARK: - Global Cross-Tab Search (Debounced Off-Main-Thread)

    func refreshGlobalSearch() {
        globalSearchTask?.cancel()
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isGlobalSearch, !query.isEmpty else {
            globalSearchItems = []
            return
        }

        let tabsSnapshot = config.tabs
        let showHidden = config.showHiddenFiles

        globalSearchTask = Task.detached(priority: .userInitiated) {
            try? await Task.sleep(nanoseconds: 160_000_000)
            if Task.isCancelled { return }

            let fm = FileManager.default
            let keys: [URLResourceKey] = [
                .isDirectoryKey, .isPackageKey, .fileSizeKey, .totalFileSizeKey, .contentModificationDateKey
            ]
            let opts: FileManager.DirectoryEnumerationOptions = showHidden
                ? [.skipsPackageDescendants]
                : [.skipsHiddenFiles, .skipsPackageDescendants]

            var results: [FileItem] = []
            var seenPaths = Set<String>()

            for tab in tabsSnapshot {
                if Task.isCancelled { return }
                let tabURL = URL(fileURLWithPath: tab.rootPath)
                guard let enumerator = fm.enumerator(at: tabURL, includingPropertiesForKeys: keys, options: opts) else { continue }
                for case let fileURL as URL in enumerator {
                    if Task.isCancelled { return }
                    let name = fileURL.lastPathComponent
                    if name == "node_modules" || name == ".git" || name == ".build" {
                        enumerator.skipDescendants()
                        continue
                    }
                    guard name.localizedStandardContains(query) else { continue }
                    let stdPath = fileURL.standardizedFileURL.path
                    guard !seenPaths.contains(stdPath) else { continue }
                    seenPaths.insert(stdPath)

                    let values = try? fileURL.resourceValues(forKeys: Set(keys))
                    let isDir = values?.isDirectory ?? false
                    let isPkg = values?.isPackage ?? false
                    let size = Int64(values?.fileSize ?? values?.totalFileSize ?? 0)
                    let modDate = values?.contentModificationDate ?? Date.distantPast
                    let cat = FileCategory.classify(url: fileURL, isDirectory: isDir && !isPkg)

                    results.append(FileItem(
                        id: stdPath,
                        url: fileURL,
                        name: name,
                        isDirectory: isDir,
                        isPackage: isPkg,
                        size: size,
                        dateModified: modDate,
                        category: cat,
                        fileExtension: fileURL.pathExtension.lowercased(),
                        sourceTag: tab.title
                    ))
                    if results.count >= 200 { break }
                }
                if results.count >= 200 { break }
            }

            if !Task.isCancelled {
                await MainActor.run { [weak self] in
                    self?.globalSearchItems = results
                }
            }
        }
    }

    // MARK: - Sync Workspace Subfolders to Tabs

    func syncWorkspaceSubfoldersToTabs() {
        guard let entries = try? fm.contentsOfDirectory(
            at: workspaceRootURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let existingPaths = Set(config.tabs.map { URL(fileURLWithPath: $0.rootPath).standardizedFileURL.path })
        var newTabs: [PortalTab] = []

        for entry in entries.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            let vals = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            guard vals?.isDirectory == true, vals?.isPackage != true else { continue }
            let stdPath = entry.standardizedFileURL.path
            if !existingPaths.contains(stdPath) {
                let isDef = entry.lastPathComponent == "default"
                newTabs.append(PortalTab(title: entry.lastPathComponent, rootPath: entry.path, isDefault: isDef))
            }
        }

        if !newTabs.isEmpty {
            updateConfig { cfg in
                cfg.tabs.append(contentsOf: newTabs)
            }
        }
    }

    private func startWatchingWorkspaceRoot() {
        stopWatchingWorkspaceRoot()
        let fd = open(workspaceRootURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        workspaceFD = fd

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete],
            queue: DispatchQueue.global(qos: .utility)
        )
        source.setEventHandler { [weak self] in
            DispatchQueue.main.async {
                self?.scheduleWorkspaceSync()
            }
        }
        source.setCancelHandler {
            close(fd)
        }
        workspaceWatcher = source
        source.resume()
    }

    private func stopWatchingWorkspaceRoot() {
        if let watcher = workspaceWatcher {
            watcher.cancel()
            workspaceWatcher = nil
            workspaceFD = -1
        } else if workspaceFD >= 0 {
            close(workspaceFD)
            workspaceFD = -1
        }
    }

    private func scheduleWorkspaceSync() {
        workspaceDebounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.syncWorkspaceSubfoldersToTabs()
        }
        workspaceDebounceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    // MARK: - Helpers

    private func ensureDirectoryExists(_ url: URL) {
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    private func uniqueURL(for proposed: URL) -> URL {
        if !fm.fileExists(atPath: proposed.path) {
            return proposed
        }
        let dir = proposed.deletingLastPathComponent()
        let ext = proposed.pathExtension
        let base = ext.isEmpty ? proposed.lastPathComponent : proposed.deletingPathExtension().lastPathComponent
        for i in 2...999 {
            let candidateName = ext.isEmpty ? "\(base) \(i)" : "\(base) \(i).\(ext)"
            let candidate = dir.appendingPathComponent(candidateName)
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return proposed
    }

    private func showTransientStatus(_ message: String) {
        statusMessage = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            if self?.statusMessage == message {
                self?.statusMessage = nil
            }
        }
    }

    private func startWatching(url: URL) {
        stopWatching()
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        watchedFileDescriptor = fd

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .extend, .attrib],
            queue: DispatchQueue.global(qos: .utility)
        )
        source.setEventHandler { [weak self] in
            DispatchQueue.main.async {
                self?.scheduleReload()
            }
        }
        source.setCancelHandler {
            close(fd)
        }
        folderWatcher = source
        source.resume()
    }

    private func stopWatching() {
        if let watcher = folderWatcher {
            watcher.cancel()
            folderWatcher = nil
            watchedFileDescriptor = -1
        } else if watchedFileDescriptor >= 0 {
            close(watchedFileDescriptor)
            watchedFileDescriptor = -1
        }
    }

    private func scheduleReload() {
        refreshDebounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.reloadFiles()
        }
        refreshDebounceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }
}

// MARK: - QuickLook Coordinator

final class QuickLookCoordinator: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLookCoordinator()
    private var urls: [URL] = []

    func preview(urls: [URL]) {
        guard !urls.isEmpty else { return }
        self.urls = urls
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.delegate = self
        if panel.isVisible {
            panel.reloadData()
        } else {
            panel.makeKeyAndOrderFront(nil)
            panel.reloadData()
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        urls.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        urls[index] as NSURL
    }
}
