import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct PortalView: View {
    @ObservedObject var store: FolderStore
    @ObservedObject private var clipboard = ClipboardStore.shared
    @ObservedObject private var editor = EditorStore.shared
    @ObservedObject private var l10n = L10n.shared
    var onClosePortal: () -> Void

    @FocusState private var isSearchFocused: Bool
    @State private var showNewFolderSheet = false
    @State private var newFolderName = ""
    @State private var renamingItem: FileItem?
    @State private var renameText = ""
    @State private var renamingTab: PortalTab?
    @State private var renameTabText = ""
    @State private var showNewTabSheet = false
    @State private var newTabName = ""
    @State private var showAddNoteSheet = false
    @State private var newNoteText = ""
    @State private var savingClipEntry: ClipboardEntry?
    @State private var saveClipFileName = ""
    @State private var saveClipTargetTabID: UUID?
    @State private var savingNote: ScratchNote?
    @State private var saveNoteFileName = ""
    @State private var saveNoteTargetTabID: UUID?
    @State private var editorFindText = ""
    @State private var editorReplaceText = ""
    @State private var showEditorFindBar = false
    @State private var editorMatchIndex = 0
    @State private var editorJumpTrigger = 0
    @State private var isEditorDropTargeted = false
    @State private var clipboardSearchText = ""
    @State private var dropTargetedTabID: UUID?
    @State private var hoveredItemID: String?
    @State private var hoveredClipID: UUID?

    private let cornerRadius: CGFloat = 18

    var body: some View {
        ZStack {
            glassBackground

            VStack(spacing: 0) {
                headerBar

                if !store.config.isCollapsed {
                    hairlineDivider
                    topModeSwitcher
                    hairlineDivider
                    switch store.activeMode {
                    case .clipboard:
                        clipboardToolbar
                        hairlineDivider
                        clipboardContentArea
                        clipboardFooterBar
                    case .editor:
                        editorWorkspaceArea
                    case .files:
                        tabBar
                        hairlineDivider
                        searchAndToolbar
                        categoryBar
                        hairlineDivider
                        contentArea
                        footerBar
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .onDrop(of: [.fileURL], isTargeted: $store.isDropTargeted) { providers in
            if store.activeMode == .editor {
                return handleDropToEditor(providers: providers)
            }
            return handleDrop(providers: providers, destinationDir: store.currentURL)
        }
        .onReceive(NotificationCenter.default.publisher(for: .deskPortalFocusSearch)) { note in
            if let targetID = note.object as? UUID, targetID == store.config.id {
                if store.activeMode == .editor {
                    withAnimation(.easeOut(duration: 0.15)) {
                        showEditorFindBar = true
                    }
                } else {
                    isSearchFocused = true
                }
            }
        }
        .sheet(isPresented: $showNewFolderSheet) {
            promptSheet(
                title: "新建文件夹",
                placeholder: "输入文件夹名称",
                text: $newFolderName,
                confirmLabel: "创建"
            ) {
                store.createNewFolder(named: newFolderName)
                newFolderName = ""
                showNewFolderSheet = false
            } onCancel: {
                newFolderName = ""
                showNewFolderSheet = false
            }
        }
        .sheet(item: $renamingItem) { item in
            promptSheet(
                title: "重命名",
                placeholder: item.name,
                text: $renameText,
                confirmLabel: "保存"
            ) {
                store.renameItem(item, to: renameText)
                renamingItem = nil
            } onCancel: {
                renamingItem = nil
            }
        }
        .sheet(item: $renamingTab) { tab in
            promptSheet(
                title: "重命名标签（同步修改目录名）",
                placeholder: tab.title,
                text: $renameTabText,
                confirmLabel: "保存"
            ) {
                store.renameTab(tab, to: renameTabText)
                renamingTab = nil
            } onCancel: {
                renamingTab = nil
            }
        }
        .sheet(isPresented: $showNewTabSheet) {
            promptSheet(
                title: "新建分组标签",
                placeholder: "输入名称（自动创建 \(abbreviatedPath(store.workspaceRootURL.path))/xxx）",
                text: $newTabName,
                confirmLabel: "创建"
            ) {
                store.createWorkspaceTab(named: newTabName)
                newTabName = ""
                showNewTabSheet = false
            } onCancel: {
                newTabName = ""
                showNewTabSheet = false
            }
        }
        .sheet(isPresented: $showAddNoteSheet) {
            VStack(alignment: .leading, spacing: 10) {
                Text("新增速记 / 剪贴板条目")
                    .font(.headline)
                TextEditor(text: $newNoteText)
                    .font(.system(size: 12.5))
                    .frame(height: 110)
                    .padding(6)
                    .background(Color.primary.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                HStack {
                    Spacer()
                    Button("取消") {
                        newNoteText = ""
                        showAddNoteSheet = false
                    }
                    .keyboardShortcut(.cancelAction)
                    Button("保存") {
                        clipboard.addText(newNoteText)
                        newNoteText = ""
                        showAddNoteSheet = false
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(newNoteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(16)
            .frame(width: 310)
        }
        .sheet(item: $savingClipEntry) { entry in
            saveClipboardSheet(for: entry)
        }
        .sheet(item: $savingNote) { note in
            saveNoteSheet(for: note)
        }
    }

    // MARK: - Glass Background & Theme Styling

    @ViewBuilder
    private var glassBackground: some View {
        let theme = store.config.theme
        ZStack {
            VisualEffectBlur(
                material: blurMaterial(for: theme),
                blendingMode: .behindWindow
            )

            // Subtle ambient tint gradient
            LinearGradient(
                colors: ambientGradient(for: theme),
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Liquid Glass specular rim border
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    store.isDropTargeted
                        ? AnyShapeStyle(Color.accentColor.opacity(0.95))
                        : AnyShapeStyle(
                            LinearGradient(
                                colors: rimBorderColors(for: theme),
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        ),
                    lineWidth: store.isDropTargeted ? 2.2 : 1.0
                )
        }
    }

    private func blurMaterial(for theme: PortalTheme) -> NSVisualEffectView.Material {
        switch theme {
        case .midnight: return .hudWindow
        case .adaptive: return .sidebar
        case .glacier: return .popover
        case .minimal: return .fullScreenUI
        }
    }

    private func ambientGradient(for theme: PortalTheme) -> [Color] {
        switch theme {
        case .midnight:
            return [
                Color(red: 0.10, green: 0.13, blue: 0.20).opacity(0.52),
                Color(red: 0.06, green: 0.08, blue: 0.13).opacity(0.62)
            ]
        case .adaptive:
            return [
                Color.white.opacity(0.06),
                Color.black.opacity(0.04)
            ]
        case .glacier:
            return [
                Color.white.opacity(0.45),
                Color(red: 0.92, green: 0.95, blue: 1.0).opacity(0.32)
            ]
        case .minimal:
            return [
                Color.black.opacity(0.18),
                Color.black.opacity(0.24)
            ]
        }
    }

    private func rimBorderColors(for theme: PortalTheme) -> [Color] {
        switch theme {
        case .midnight:
            return [Color.white.opacity(0.28), Color.white.opacity(0.08), Color.blue.opacity(0.16)]
        case .adaptive:
            return [Color.white.opacity(0.32), Color.primary.opacity(0.08)]
        case .glacier:
            return [Color.white.opacity(0.75), Color.black.opacity(0.08)]
        case .minimal:
            return [Color.white.opacity(0.22), Color.white.opacity(0.05)]
        }
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 0.5)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 9) {
            if store.activeMode == .files && store.canGoUp {
                HeaderIconButton(
                    systemName: "chevron.left",
                    isActive: false,
                    helpText: l10n.t("返回上一级", "Go Up")
                ) {
                    store.goUp()
                }
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: headerBadgeColors,
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 26, height: 26)
                        .shadow(color: headerBadgeShadowColor.opacity(0.3), radius: 4, y: 2)

                    Image(systemName: headerBadgeIcon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(headerTitleText)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                if store.activeMode == .files {
                    Button {
                        store.copyPath(store.currentURL)
                    } label: {
                        HStack(spacing: 3) {
                            Text(headerSubtitleText)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 8.5))
                                .foregroundStyle(.secondary.opacity(0.8))
                        }
                    }
                    .buttonStyle(.plain)
                    .help(l10n.t("单击复制当前目录路径：\(store.currentURL.path)", "Click to copy current path: \(store.currentURL.path)"))
                } else {
                    Text(headerSubtitleText)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .onTapGesture(count: 2) {
                if store.activeMode == .files {
                    store.openCurrentInFinder()
                } else if store.activeMode == .editor, let note = editor.activeNote {
                    openLargeEditor(for: note)
                }
            }
            .help(store.activeMode == .files ? l10n.t("单击路径复制 · 双击标题在 Finder 打开", "Click path to copy · Double-click title to open in Finder") : headerTitleText)

            Spacer(minLength: 4)

            HStack(spacing: 3) {
                HeaderIconButton(
                    systemName: store.config.pinMode == .floating ? "square.2.layers.3d.top.filled" : "square.2.layers.3d",
                    isActive: store.config.pinMode == .floating,
                    helpText: store.config.pinMode == .floating ? "当前：悬浮在其他应用之上（点击切回桌面底层）" : "当前：贴在桌面底层（点击悬浮在其他应用之上）"
                ) {
                    store.updateConfig { cfg in
                        cfg.pinMode = (cfg.pinMode == .floating) ? .desktop : .floating
                    }
                }

                HeaderIconButton(
                    systemName: store.config.isLocked ? "lock.fill" : "lock.open",
                    isActive: store.config.isLocked,
                    helpText: store.config.isLocked ? "已锁定位置与大小（点击解锁）" : "锁定位置与大小（防止误拖）"
                ) {
                    store.updateConfig { cfg in
                        cfg.isLocked.toggle()
                    }
                }

                HeaderIconButton(
                    systemName: store.config.isCollapsed ? "chevron.down" : "chevron.up",
                    isActive: false,
                    helpText: store.config.isCollapsed ? "展开区域" : "折叠区域"
                ) {
                    store.updateConfig { cfg in
                        cfg.isCollapsed.toggle()
                    }
                }

                Menu {
                    Button(l10n.t("在 Finder 中打开工作区目录", "Open Workspace Root in Finder")) {
                        NSWorkspace.shared.open(store.workspaceRootURL)
                    }
                    Button(l10n.t("复制工作区目录路径", "Copy Workspace Root Path")) {
                        store.copyPath(store.workspaceRootURL)
                    }
                    Button(l10n.t("粘贴剪贴板到此目录 (⌘V)", "Paste Clipboard Here (⌘V)")) {
                        store.pasteFromClipboard()
                    }
                    Menu(l10n.t("目录设置", "Folder Options")) {
                        Toggle(l10n.t("文件夹置顶", "Folders First"), isOn: Binding(
                            get: { store.config.foldersFirst },
                            set: { val in store.updateConfig { $0.foldersFirst = val } }
                        ))
                        Toggle(l10n.t("显示隐藏文件", "Show Hidden Files"), isOn: Binding(
                            get: { store.config.showHiddenFiles },
                            set: { val in
                                store.updateConfig { $0.showHiddenFiles = val }
                                store.reloadFiles()
                            }
                        ))
                        Divider()
                        Button(l10n.t("切换工作区根目录…", "Change Workspace Root…")) {
                            store.chooseRootFolderPanel()
                        }
                        Button(l10n.t("整理根目录散落文件到 default", "Move Loose Root Files to default")) {
                            store.moveRootLooseItemsToDefault()
                        }
                    }
                    Divider()

                    Menu(l10n.t("外观与语言", "Appearance & Language")) {
                        Menu(l10n.t("外观主题", "Theme")) {
                            ForEach(PortalTheme.allCases) { theme in
                                Button(store.config.theme == theme ? "✓ \(theme.localizedName)" : theme.localizedName) {
                                    store.updateConfig { $0.theme = theme }
                                }
                            }
                        }
                        Menu(l10n.t("窗口不透明度", "Opacity")) {
                            Button(opacityLabel(1.0, title: "100%")) {
                                store.updateConfig { $0.opacityLevel = 1.0 }
                            }
                            Button(opacityLabel(0.94, title: "94%")) {
                                store.updateConfig { $0.opacityLevel = 0.94 }
                            }
                            Button(opacityLabel(0.84, title: "84%")) {
                                store.updateConfig { $0.opacityLevel = 0.84 }
                            }
                            Button(opacityLabel(0.74, title: "74%")) {
                                store.updateConfig { $0.opacityLevel = 0.74 }
                            }
                        }
                        Menu(l10n.t("语言 / Language", "Language / 语言")) {
                            ForEach(AppLanguage.allCases) { lang in
                                Button(l10n.language == lang ? "✓ \(lang.displayName)" : lang.displayName) {
                                    l10n.language = lang
                                }
                            }
                        }
                    }

                    Button(l10n.t("快捷键设置…", "Shortcut Settings…")) {
                        ShortcutSettingsWindowController.shared.show()
                    }

                    Divider()

                    Button(l10n.t("新建桌面门户", "New Desktop Portal")) {
                        PortalWindowManager.shared.createNewPortal()
                    }
                    Button(l10n.t("关闭此门户", "Close This Portal"), role: .destructive) {
                        onClosePortal()
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(Color.primary.opacity(0.05))
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 24)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    // MARK: - Top 3-in-1 Mode Switcher (Clipboard | Editor | Files)

    private var headerBadgeColors: [Color] {
        switch store.activeMode {
        case .clipboard: return [Color(red: 0.95, green: 0.56, blue: 0.22), Color(red: 0.88, green: 0.36, blue: 0.25)]
        case .editor: return [Color(red: 0.32, green: 0.56, blue: 0.96), Color(red: 0.24, green: 0.42, blue: 0.86)]
        case .files: return [Color(red: 0.22, green: 0.58, blue: 0.98), Color(red: 0.14, green: 0.46, blue: 0.88)]
        }
    }

    private var headerBadgeShadowColor: Color {
        switch store.activeMode {
        case .clipboard: return .orange
        case .editor, .files: return .blue
        }
    }

    private var headerBadgeIcon: String {
        switch store.activeMode {
        case .clipboard: return "doc.on.clipboard.fill"
        case .editor: return "doc.text.fill"
        case .files: return "folder.fill"
        }
    }

    private var headerTitleText: String {
        switch store.activeMode {
        case .clipboard: return l10n.t("全局剪贴板", "Clipboard")
        case .editor: return editor.activeNote?.title ?? l10n.t("文本编辑", "Text Editor")
        case .files: return store.currentURL.lastPathComponent
        }
    }

    private var headerSubtitleText: String {
        switch store.activeMode {
        case .clipboard:
            return clipboard.autoCapture
                ? l10n.t("自动收集已开启 · ⌥D 呼出", "Auto-capture ON · ⌥D")
                : l10n.t("Ctrl+V / ⌘V 手动贴入", "Ctrl+V / ⌘V to paste")
        case .editor:
            return l10n.t("\(editor.notes.count) 份草稿 · 自动保存", "\(editor.notes.count) notes · Auto-saved")
        case .files:
            return abbreviatedPath(store.currentURL.path)
        }
    }

    private var topModeSwitcher: some View {
        HStack(spacing: 3) {
            ForEach(PortalMode.allCases) { mode in
                let isActive = store.activeMode == mode
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        store.activeMode = mode
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isActive ? "\(mode.iconName).fill" : mode.iconName)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(isActive ? Color.primary : Color.secondary)
                        Text(mode.localizedName)
                            .font(.system(size: 11.5, weight: isActive ? .semibold : .regular))
                            .foregroundStyle(isActive ? Color.primary : Color.secondary)
                        if mode == .clipboard && !clipboard.entries.isEmpty {
                            Text("\(clipboard.entries.count)")
                                .font(.system(size: 9.5, weight: .medium, design: .rounded))
                                .foregroundStyle(.secondary)
                        } else if mode == .editor && editor.notes.count > 1 {
                            Text("\(editor.notes.count)")
                                .font(.system(size: 9.5, weight: .medium, design: .rounded))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5.5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(isActive ? Color.white.opacity(0.14) : Color.clear)
                            .shadow(color: isActive ? Color.black.opacity(0.18) : .clear, radius: 3, y: 1)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(isActive ? Color.white.opacity(0.16) : Color.clear, lineWidth: 0.6)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                .fill(Color.black.opacity(0.18))
        )
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    // MARK: - Folder Sub-Tab Bar (Files Mode)

    private var tabBar: some View {
        HStack(spacing: 5) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(store.config.tabs) { tab in
                        tabChip(tab)
                    }
                }
                .padding(.vertical, 6)
            }
            .scrollIndicators(.hidden)

            Button {
                newTabName = ""
                showNewTabSheet = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(Color.primary.opacity(0.07))
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .help(l10n.t("在 \(abbreviatedPath(store.workspaceRootURL.path))/ 下新建子目录标签", "Create subfolder tab under \(abbreviatedPath(store.workspaceRootURL.path))/"))
        }
        .padding(.horizontal, 10)
        .background(Color.primary.opacity(0.02))
    }

    private func tabChip(_ tab: PortalTab) -> some View {
        let isActive = store.activeMode == .files && store.config.activeTabID == tab.id
        let isDropTarget = dropTargetedTabID == tab.id
        return HStack(spacing: 5) {
            Image(systemName: isActive ? "folder.fill" : "folder")
                .font(.system(size: 10.5))
                .foregroundStyle(isActive ? Color.accentColor : .secondary)

            Text(tab.title)
                .font(.system(size: 11.5, weight: isActive ? .semibold : .medium))
                .foregroundStyle(isActive ? Color.primary : Color.secondary)
                .lineLimit(1)

            if !tab.isDefault && store.config.tabs.count > 1 && isActive {
                Button {
                    store.closeTab(tab, trashDirectory: false)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 14, height: 14)
                        .background(Color.primary.opacity(0.1))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help("移除此标签（保留文件夹）")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4.5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isDropTarget ? Color.accentColor.opacity(0.28) : (isActive ? Color.primary.opacity(0.12) : Color.primary.opacity(0.03)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    isDropTarget ? Color.accentColor : (isActive ? Color.white.opacity(0.18) : Color.clear),
                    lineWidth: isDropTarget ? 1.5 : 0.7
                )
        )
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeOut(duration: 0.15)) {
                store.selectTab(tab)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: Binding(
            get: { dropTargetedTabID == tab.id },
            set: { targeted in
                if targeted {
                    dropTargetedTabID = tab.id
                } else if dropTargetedTabID == tab.id {
                    dropTargetedTabID = nil
                }
            }
        )) { providers in
            handleDrop(providers: providers, destinationDir: URL(fileURLWithPath: tab.rootPath))
        }
        .contextMenu {
            if !tab.isDefault {
                Button("重命名标签与目录…") {
                    renameTabText = tab.title
                    renamingTab = tab
                }
            }
            Button(l10n.t("复制目录路径", "Copy Folder Path")) {
                store.copyPath(URL(fileURLWithPath: tab.rootPath))
            }
            Button(l10n.t("在 Finder 中打开", "Open in Finder")) {
                NSWorkspace.shared.open(URL(fileURLWithPath: tab.rootPath))
            }
            if !tab.isDefault && store.config.tabs.count > 1 {
                Divider()
                Button("仅移除标签（保留文件夹）") {
                    store.closeTab(tab, trashDirectory: false)
                }
                Button("删除标签并将文件夹移入废纸篓", role: .destructive) {
                    store.closeTab(tab, trashDirectory: true)
                }
            }
        }
        .help("\(tab.title)（\(abbreviatedPath(tab.rootPath))）— 可直接将文件拖到此标签")
    }

    // MARK: - Text / JSON Editor Workspace

    private var editorWorkspaceArea: some View {
        VStack(spacing: 0) {
            // Clean note tabs strip (with max-width truncation + all-files dropdown switcher)
            HStack(spacing: 4) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(editor.notes) { note in
                                let isSelected = editor.activeNote?.id == note.id
                                HStack(spacing: 4) {
                                    Image(systemName: note.linkedFileURL != nil ? "doc.badge.gearshape" : (note.isLikelyJSON ? "curlybraces" : "doc.text"))
                                        .font(.system(size: 10))
                                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                                    Text(note.title)
                                        .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .frame(maxWidth: 96, alignment: .leading)
                                    if editor.notes.count > 1 && isSelected {
                                        Button {
                                            editor.deleteNote(id: note.id)
                                        } label: {
                                            Image(systemName: "xmark")
                                                .font(.system(size: 7.5, weight: .bold))
                                                .foregroundStyle(.secondary)
                                                .frame(width: 14, height: 14)
                                                .background(Color.white.opacity(0.1))
                                                .clipShape(Circle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(isSelected ? Color.white.opacity(0.13) : Color.white.opacity(0.03))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(isSelected ? Color.white.opacity(0.16) : Color.clear, lineWidth: 0.6)
                                )
                                .id(note.id)
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) {
                                    editor.activeNoteID = note.id
                                    openLargeEditor(for: note)
                                }
                                .onTapGesture(count: 1) {
                                    editor.activeNoteID = note.id
                                }
                                .contextMenu {
                                    Button(l10n.t("大窗查看 / 编辑", "Open in Large Window")) {
                                        openLargeEditor(for: note)
                                    }
                                    Button(l10n.t("保存为文件…", "Save as File…")) {
                                        beginSaveNote(note)
                                    }
                                    if note.linkedFileURL != nil {
                                        Button(l10n.t("从磁盘重新加载", "Reload from Disk")) {
                                            editor.reloadLinkedFile(noteID: note.id)
                                        }
                                    }
                                    Button(l10n.t("复制全文", "Copy All")) {
                                        editor.copyNoteContent(noteID: note.id)
                                    }
                                    Divider()
                                    Button(l10n.t("删除草稿", "Delete Note"), role: .destructive) {
                                        editor.deleteNote(id: note.id)
                                    }
                                }
                                .help(note.linkedFilePath ?? l10n.t("单击切换，双击大窗查看/编辑", "Click to select, double-click for large window"))
                            }
                        }
                        .padding(.vertical, 5)
                    }
                    .scrollIndicators(.hidden)
                    .onChange(of: editor.activeNoteID) { newID in
                        if let id = newID {
                            withAnimation(.easeOut(duration: 0.15)) {
                                proxy.scrollTo(id, anchor: .center)
                            }
                        }
                    }
                }

                // Quick dropdown switcher for all open files / drafts
                Menu {
                    ForEach(editor.notes) { note in
                        let isSelected = editor.activeNote?.id == note.id
                        Button {
                            editor.activeNoteID = note.id
                        } label: {
                            Text("\(isSelected ? "✓ " : "    ")\(note.title)  (\(note.lineCount)行)")
                        }
                    }
                    Divider()
                    Button(l10n.t("打开本地已有文件…", "Open Existing File…")) {
                        editor.openFilePanel(initialDirectory: store.currentURL)
                    }
                    Button(l10n.t("新建空白文本", "New Blank Note")) {
                        _ = editor.createBlankNote()
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(Color.primary.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 24, height: 24)
                .help(l10n.t("全部已打开文件 (\(editor.notes.count))", "All Open Files (\(editor.notes.count))"))

                ToolSquareButton(systemName: "folder", helpText: l10n.t("打开本地已有文件…", "Open Existing File…")) {
                    editor.openFilePanel(initialDirectory: store.currentURL)
                }

                ToolSquareButton(systemName: "doc.on.clipboard", helpText: l10n.t("粘贴剪贴板自动新建文本文件 (Ctrl+V)", "Paste clipboard as new note (Ctrl+V)")) {
                    _ = editor.createNoteFromClipboard()
                }

                ToolSquareButton(systemName: "plus", helpText: l10n.t("新建空白文本", "New blank note")) {
                    _ = editor.createBlankNote()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 2)

            // Unified neutral glass action toolbar
            if let note = editor.activeNote {
                HStack(spacing: 5) {
                    EditorToolbarPill(
                        title: l10n.t("查找", "Find"),
                        systemName: "magnifyingglass",
                        isHighlighted: showEditorFindBar
                    ) {
                        withAnimation(.easeOut(duration: 0.15)) {
                            showEditorFindBar.toggle()
                        }
                    }

                    EditorToolbarPill(title: "JSON", systemName: "curlybraces", isHighlighted: false) {
                        editor.formatJSON(noteID: note.id)
                    }
                    .help(l10n.t("格式化 JSON", "Format JSON"))

                    EditorToolbarPill(title: l10n.t("压缩", "Min"), systemName: nil, isHighlighted: false) {
                        editor.minifyJSON(noteID: note.id)
                    }
                    .help(l10n.t("压缩 JSON 为单行", "Minify JSON"))

                    EditorToolbarPill(title: "Diff", systemName: "arrow.left.arrow.right", isHighlighted: false) {
                        DiffWindowController.shared.show(initialLeftID: note.id)
                    }
                    .help(l10n.t("打开双草稿左右差异对比大窗", "Side-by-side Diff compare"))

                    Spacer()

                    EditorToolbarPill(title: l10n.t("大窗", "Pop"), systemName: "arrow.up.left.and.arrow.down.right", isHighlighted: false) {
                        openLargeEditor(for: note)
                    }
                    .help(l10n.t("在独立大窗中查看和编辑", "Open in large floating editor"))

                    if note.linkedFileURL != nil {
                        Button {
                            editor.saveBackToLinkedFile(noteID: note.id)
                        } label: {
                            Image(systemName: "arrow.down.doc")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white)
                                .frame(width: 24, height: 24)
                                .background(Color.green.opacity(0.36))
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help(l10n.t("直接回写原文件", "Write back to original file"))

                        Button {
                            beginSaveNote(note)
                        } label: {
                            Image(systemName: "square.and.arrow.down")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white)
                                .frame(width: 24, height: 24)
                                .background(Color.accentColor.opacity(0.88))
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help(l10n.t("另存为文件到指定分组目录", "Save copy to folder"))
                    } else {
                        Button {
                            beginSaveNote(note)
                        } label: {
                            Label(l10n.t("保存", "Save"), systemImage: "square.and.arrow.down")
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                                .background(Color.accentColor.opacity(0.88))
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help(l10n.t("保存为文件到指定分组目录", "Save as file to folder"))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 7)

                if editor.externallyModifiedNoteIDs.contains(note.id) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.orange)
                        Text(l10n.t("磁盘文件已在外部更新（当前保留本地修改）", "File changed on disk (local edits kept)"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.primary.opacity(0.9))
                            .lineLimit(1)
                        Spacer()
                        Button(l10n.t("重新加载", "Reload")) {
                            editor.reloadLinkedFile(noteID: note.id)
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.orange)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.orange.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
                }

                if showEditorFindBar {
                    let matchCnt = editor.matchCount(in: note.id, query: editorFindText)
                    VStack(spacing: 6) {
                        HStack(spacing: 5) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            TextField(l10n.t("查找（回车跳下一个）…", "Find (Enter for next)…"), text: $editorFindText)
                                .textFieldStyle(.plain)
                                .font(.system(size: 11.5))
                                .onChange(of: editorFindText) { _ in
                                    editorMatchIndex = 0
                                    editorJumpTrigger += 1
                                }
                                .onSubmit {
                                    guard matchCnt > 0 else { return }
                                    editorMatchIndex = (editorMatchIndex + 1) % matchCnt
                                    editorJumpTrigger += 1
                                }
                            if !editorFindText.isEmpty {
                                Text(matchCnt > 0 ? "\(((editorMatchIndex % matchCnt) + matchCnt) % matchCnt + 1)/\(matchCnt)" : "0/0")
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundStyle(matchCnt > 0 ? Color.cyan : .secondary)
                            }
                            Button {
                                guard matchCnt > 0 else { return }
                                editorMatchIndex = (editorMatchIndex - 1 + matchCnt) % matchCnt
                                editorJumpTrigger += 1
                            } label: {
                                Image(systemName: "chevron.up")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .frame(width: 18, height: 18)
                                    .background(Color.white.opacity(0.08))
                                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(matchCnt == 0)

                            Button {
                                guard matchCnt > 0 else { return }
                                editorMatchIndex = (editorMatchIndex + 1) % matchCnt
                                editorJumpTrigger += 1
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .frame(width: 18, height: 18)
                                    .background(Color.white.opacity(0.08))
                                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(matchCnt == 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.22))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.09), lineWidth: 0.6))
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                        HStack(spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.2.squarepath")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                TextField(l10n.t("替换为…", "Replace with…"), text: $editorReplaceText)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 11.5))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.black.opacity(0.22))
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.09), lineWidth: 0.6))
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                            Button(l10n.t("替换", "Replace")) {
                                editor.replaceMatch(in: note.id, find: editorFindText, at: editorMatchIndex, replaceWith: editorReplaceText)
                                editorJumpTrigger += 1
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(editorFindText.isEmpty ? .secondary : .primary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.1))
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .disabled(editorFindText.isEmpty)

                            Button(l10n.t("全部", "All")) {
                                editor.replaceAll(in: note.id, find: editorFindText, replaceWith: editorReplaceText)
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(editorFindText.isEmpty ? Color.white.opacity(0.08) : Color.accentColor.opacity(0.85))
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .disabled(editorFindText.isEmpty)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                }

                // Zed-style recessed code editor (line numbers + live JSON/YAML syntax highlighting + search highlights)
                ZStack(alignment: .topLeading) {
                    ZedCodeEditor(
                        text: Binding(
                            get: { editor.bindingForContent(noteID: note.id) },
                            set: { editor.updateContent(noteID: note.id, newContent: $0) }
                        ),
                        fontSize: 12.0,
                        isDark: store.config.theme != .glacier,
                        searchQuery: showEditorFindBar ? editorFindText : "",
                        activeMatchIndex: editorMatchIndex,
                        jumpTrigger: editorJumpTrigger
                    )

                    if note.content.isEmpty {
                        Text(l10n.t("输入/粘贴文本，或直接拖入 .json / .yml / .log / .md 文件…", "Type, paste, or drop a .json / .yml / .log / .md file here…"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary.opacity(0.6))
                            .padding(.leading, 48)
                            .padding(.top, 11)
                            .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(store.config.theme == .glacier ? Color.white.opacity(0.55) : Color.black.opacity(0.24))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(isEditorDropTargeted ? Color.accentColor : Color.white.opacity(0.09), lineWidth: isEditorDropTargeted ? 1.8 : 0.7)
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
                .onDrop(of: [.fileURL], isTargeted: $isEditorDropTargeted) { providers in
                    handleDropToEditor(providers: providers)
                }

                // Clean footer
                HStack {
                    if let msg = editor.statusMessage {
                        Text(msg)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .lineLimit(1)
                    } else {
                        Text(l10n.t("\(note.content.count) 字 · \(note.lineCount) 行 · 双击标签大窗查看", "\(note.content.count) chars · \(note.lineCount) lines · Double-click tab to pop out"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button {
                        editor.copyNoteContent(noteID: note.id)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(l10n.t("复制全文", "Copy all"))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(0.035))
            }
        }
    }

    // MARK: - Clipboard Views

    private var clipboardToolbar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField(l10n.t("搜索剪贴板记录…", "Search clipboard history…"), text: $clipboardSearchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($isSearchFocused)
                if !clipboardSearchText.isEmpty {
                    Button {
                        clipboardSearchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.07))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isSearchFocused ? Color.orange.opacity(0.6) : Color.white.opacity(0.08), lineWidth: 0.8)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            ToolSquareButton(systemName: "doc.on.clipboard", helpText: "粘贴当前剪贴板（快捷键 ⌘V 或 Ctrl+V）") {
                clipboard.pasteCurrentClipboard()
            }

            ToolSquareButton(systemName: "square.and.pencil", helpText: "手动输入一条关键信息") {
                newNoteText = ""
                showAddNoteSheet = true
            }

            ToolSquareButton(
                systemName: clipboard.autoCapture ? "bolt.fill" : "bolt.slash",
                tint: clipboard.autoCapture ? .orange : nil,
                helpText: clipboard.autoCapture ? "自动收集全局复制：已开启（点击关闭）" : "自动收集全局复制：已关闭（点击开启）"
            ) {
                clipboard.autoCapture.toggle()
            }

            Menu {
                Button("清空未置顶记录") {
                    clipboard.clear(includePinned: false)
                }
                Button("清空全部记录（含置顶）", role: .destructive) {
                    clipboard.clear(includePinned: true)
                }
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(clipboard.entries.isEmpty ? Color.secondary.opacity(0.45) : Color.red.opacity(0.85))
                    .frame(width: 27, height: 27)
                    .background(Color.primary.opacity(0.07))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 27)
            .disabled(clipboard.entries.isEmpty)
            .help("清空剪贴板记录")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var clipboardContentArea: some View {
        let list = clipboard.filteredEntries(query: clipboardSearchText)
        if list.isEmpty {
            VStack(spacing: 10) {
                Spacer()
                Image(systemName: "doc.on.clipboard")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(.secondary.opacity(0.5))
                Text(clipboardSearchText.isEmpty
                     ? "按 Ctrl+V / ⌘V 直接贴入关键文本或截图\n（或开启右上角 ⚡ 自动收集全局复制）"
                     : "没有匹配「\(clipboardSearchText)」的剪贴板记录")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 7) {
                    ForEach(list) { entry in
                        clipboardCard(entry)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func clipboardCard(_ entry: ClipboardEntry) -> some View {
        let isHovered = hoveredClipID == entry.id
        return HStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(entry.isPinned ? Color.orange : Color.accentColor.opacity(isHovered ? 0.8 : 0.35))
                .frame(width: 3)
                .padding(.vertical, 7)
                .padding(.leading, 6)

            VStack(alignment: .leading, spacing: 6) {
                if entry.kind == .image, let img = clipboard.loadImage(for: entry) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 165, maxHeight: 105)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7)
                            )
                            .onTapGesture(count: 2) {
                                openImagePreview(entry: entry, image: img)
                            }
                            .help("双击放大查看")

                        VStack(alignment: .leading, spacing: 6) {
                                Text(l10n.t("图片截图", "Screenshot"))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.primary)

                            Text("\(Int(img.size.width)) × \(Int(img.size.height)) px")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)

                            Spacer(minLength: 2)

                            HStack(spacing: 5) {
                                Button {
                                    openImagePreview(entry: entry, image: img)
                                } label: {
                                    Label(l10n.t("放大", "Zoom"), systemImage: "plus.magnifyingglass")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3.5)
                                        .background(Color.primary.opacity(0.1))
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .help(l10n.t("放大查看图片", "Zoom & annotate"))

                                Button {
                                    beginSaveClipboardEntry(entry)
                                } label: {
                                    Label(l10n.t("保存", "Save"), systemImage: "square.and.arrow.down")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3.5)
                                        .background(Color.accentColor.opacity(0.22))
                                        .foregroundStyle(Color.accentColor)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .help(l10n.t("重命名并保存到本地目录", "Rename & save to folder"))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if let text = entry.text {
                    Text(text)
                        .font(.system(size: 12))
                        .foregroundStyle(.primary)
                        .lineLimit(4)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                HStack(spacing: 8) {
                    if entry.isPinned {
                        Label("已置顶", systemImage: "pin.fill")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(Color.orange)
                    }
                    Text(entry.formattedTime)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary.opacity(0.85))

                    Spacer()

                    HStack(spacing: 8) {
                        if entry.kind == .text {
                            Button {
                                TextPinWindowController.shared.show(entry: entry)
                            } label: {
                                Image(systemName: "macwindow.on.rectangle")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("贴到屏幕（悬浮便签）")
                        }

                        Button {
                            clipboard.copyToSystemClipboard(entry)
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("复制到系统剪贴板")

                        Button {
                            clipboard.togglePin(entry)
                        } label: {
                            Image(systemName: entry.isPinned ? "pin.slash" : "pin")
                                .font(.system(size: 10.5))
                                .foregroundStyle(entry.isPinned ? Color.orange : .secondary)
                        }
                        .buttonStyle(.plain)
                        .help(entry.isPinned ? "取消置顶" : "置顶（清空时保留）")

                        Button {
                            clipboard.delete(entry)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("删除此条")
                    }
                    .opacity(isHovered || entry.isPinned ? 1.0 : 0.45)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(entry.isPinned
                      ? Color.orange.opacity(isHovered ? 0.14 : 0.09)
                      : Color.primary.opacity(isHovered ? 0.095 : 0.055))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    entry.isPinned ? Color.orange.opacity(0.28) : Color.white.opacity(isHovered ? 0.16 : 0.07),
                    lineWidth: 0.7
                )
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            hoveredClipID = hovering ? entry.id : (hoveredClipID == entry.id ? nil : hoveredClipID)
        }
        .onTapGesture {
            clipboard.copyToSystemClipboard(entry)
        }
        .contextMenu {
            if entry.kind == .image, let img = clipboard.loadImage(for: entry) {
                Button("放大查看 / 标注") {
                    openImagePreview(entry: entry, image: img)
                }
                Button("识别图片文字 (OCR 并复制)") {
                    runOCROnImage(img)
                }
            } else if entry.kind == .text {
                Button("贴到屏幕（悬浮便签）") {
                    TextPinWindowController.shared.show(entry: entry)
                }
            }
            Button("复制到剪贴板") {
                clipboard.copyToSystemClipboard(entry)
            }
            Button(entry.isPinned ? "取消置顶" : "置顶此条") {
                clipboard.togglePin(entry)
            }
            Button("重命名并保存…") {
                beginSaveClipboardEntry(entry)
            }
            Divider()
            Button("删除", role: .destructive) {
                clipboard.delete(entry)
            }
        }
    }

    private var clipboardFooterBar: some View {
        HStack {
            if let msg = clipboard.statusMessage {
                Text(msg)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.orange)
                    .lineLimit(1)
            } else {
                Text(l10n.t("共 \(clipboard.entries.count) 条 · 单击即复制 · Ctrl+V / ⌘V 贴入", "\(clipboard.entries.count) items · Click to copy · Ctrl+V / ⌘V"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if !clipboard.entries.isEmpty {
                Button(l10n.t("清空", "Clear")) {
                    clipboard.clear(includePinned: false)
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.red.opacity(0.85))
                .help("清空未置顶记录（顶部垃圾桶图标可清空全部）")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.035))
    }

    // MARK: - Search & Sort Bar

    private var searchAndToolbar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField(
                    store.isGlobalSearch
                        ? l10n.t("全局搜索所有标签与子目录…", "Search across all tabs & subfolders…")
                        : l10n.t("搜索当前目录文件…", "Search files in current folder…"),
                    text: $store.searchText
                )
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($isSearchFocused)
                if !store.searchText.isEmpty {
                    Button {
                        store.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    store.isGlobalSearch.toggle()
                } label: {
                    Image(systemName: "globe")
                        .font(.system(size: 11))
                        .foregroundStyle(store.isGlobalSearch ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
                .help(store.isGlobalSearch ? "当前：跨标签全局搜索（点击切回当前目录）" : "当前：仅搜索本目录（点击开启跨标签全局搜索）")
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.07))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isSearchFocused ? Color.accentColor.opacity(0.6) : Color.white.opacity(0.08), lineWidth: 0.8)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            Menu {
                ForEach(SortField.allCases) { field in
                    Button {
                        store.updateConfig { cfg in
                            if cfg.sortField == field {
                                cfg.sortAscending.toggle()
                            } else {
                                cfg.sortField = field
                                cfg.sortAscending = (field == .name)
                            }
                        }
                    } label: {
                        HStack {
                            Text(field.localizedName)
                            if store.config.sortField == field {
                                Image(systemName: store.config.sortAscending ? "arrow.up" : "arrow.down")
                            }
                        }
                    }
                }
                Divider()
                Button(store.config.sortAscending ? "切换为降序" : "切换为升序") {
                    store.updateConfig { $0.sortAscending.toggle() }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 27, height: 27)
                    .background(Color.primary.opacity(0.07))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 27)
            .help("排序方式：\(store.config.sortField.rawValue)（\(store.config.sortAscending ? "升序" : "降序")）")

            ToolSquareButton(
                systemName: store.config.viewStyle == .list ? "square.grid.2x2" : "list.bullet",
                helpText: store.config.viewStyle == .list ? "切换到网格图标视图" : "切换到列表视图"
            ) {
                store.updateConfig { cfg in
                    cfg.viewStyle = (cfg.viewStyle == .list) ? .grid : .list
                }
            }

            ToolSquareButton(systemName: "folder.badge.plus", helpText: "新建文件夹") {
                newFolderName = ""
                showNewFolderSheet = true
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    // MARK: - Category Filter Pills

    private var categoryBar: some View {
        let counts = store.categoryCounts
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(FileCategory.allCases) { cat in
                    let count = counts[cat] ?? 0
                    if cat == .all || count > 0 || store.selectedCategory == cat {
                        let isSelected = store.selectedCategory == cat
                        Button {
                            withAnimation(.easeOut(duration: 0.15)) {
                                store.selectedCategory = cat
                            }
                        } label: {
                            HStack(spacing: 3.5) {
                                Text(cat.localizedName)
                                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                if count > 0 {
                                    Text("\(count)")
                                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                                        .opacity(isSelected ? 0.9 : 0.65)
                                }
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                isSelected
                                    ? AnyShapeStyle(LinearGradient(colors: [Color.accentColor, Color.accentColor.opacity(0.8)], startPoint: .top, endPoint: .bottom))
                                    : AnyShapeStyle(Color.primary.opacity(0.06))
                            )
                            .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.88))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
        }
        .scrollIndicators(.hidden)
    }

    // MARK: - Content Area

    @ViewBuilder
    private var contentArea: some View {
        let items = store.displayedItems
        if items.isEmpty {
            VStack(spacing: 10) {
                Spacer()
                Image(systemName: store.searchText.isEmpty ? "tray" : "magnifyingglass")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(.secondary.opacity(0.5))
                Text(store.searchText.isEmpty ? "拖入文件到这里，或按 ⌘V 粘贴文件" : "没有匹配「\(store.searchText)」的文件")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.config.viewStyle == .list {
            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(items) { item in
                        listRow(item)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
            }
            .scrollIndicators(.hidden)
        } else {
            let columns = [GridItem(.adaptive(minimum: 78, maximum: 94), spacing: 8)]
            ScrollView {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(items) { item in
                        gridCell(item)
                    }
                }
                .padding(10)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func listRow(_ item: FileItem) -> some View {
        let isSelected = store.selectedItemIDs.contains(item.id)
        let isHovered = hoveredItemID == item.id
        let pinned = store.isPinned(item)
        return HStack(spacing: 9) {
            Image(nsImage: item.icon(size: 22))
                .resizable()
                .frame(width: 22, height: 22)

            Text(item.name)
                .font(.system(size: 12.5, weight: isSelected ? .medium : .regular))
                .lineLimit(1)
                .truncationMode(.middle)

            if pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(Color.accentColor)
            }

            if let sourceTag = item.sourceTag {
                Text(sourceTag)
                    .font(.system(size: 9.5, weight: .medium))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Color.accentColor.opacity(0.18))
                    .foregroundStyle(Color.accentColor)
                    .clipShape(Capsule())
            }

            Spacer(minLength: 4)

            if isHovered {
                HStack(spacing: 6) {
                    Button {
                        store.copyPath(item.url)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(l10n.t("复制路径", "Copy Path"))

                    Button {
                        store.quickLook(url: item.url)
                    } label: {
                        Image(systemName: "eye")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(l10n.t("快速预览 (Space)", "Quick Look (Space)"))

                    Button {
                        store.revealInFinder(item.url)
                    } label: {
                        Image(systemName: "magnifyingglass.circle")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(l10n.t("在 Finder 中显示", "Reveal in Finder"))
                }
                .padding(.trailing, 2)
            } else {
                Text(item.formattedSize)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary.opacity(0.8))
                    .frame(width: 54, alignment: .trailing)

                Text(item.formattedDate)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary.opacity(0.8))
                    .frame(width: 70, alignment: .trailing)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected
                      ? Color.accentColor.opacity(0.28)
                      : (isHovered ? Color.primary.opacity(0.08) : Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.38) : Color.clear, lineWidth: 0.7)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            hoveredItemID = hovering ? item.id : (hoveredItemID == item.id ? nil : hoveredItemID)
        }
        .onTapGesture(count: 2) {
            store.openItem(item)
        }
        .onTapGesture(count: 1) {
            if NSEvent.modifierFlags.contains(.command) {
                if isSelected {
                    store.selectedItemIDs.remove(item.id)
                } else {
                    store.selectedItemIDs.insert(item.id)
                }
            } else {
                store.selectedItemIDs = [item.id]
            }
        }
        .onDrag {
            NSItemProvider(contentsOf: item.url) ?? NSItemProvider(object: item.url as NSURL)
        }
        .contextMenu {
            itemContextMenu(item)
        }
    }

    private func gridCell(_ item: FileItem) -> some View {
        let isSelected = store.selectedItemIDs.contains(item.id)
        let isHovered = hoveredItemID == item.id
        return VStack(spacing: 5) {
            ZStack(alignment: .topTrailing) {
                Image(nsImage: item.icon(size: 42))
                    .resizable()
                    .frame(width: 42, height: 42)
                if store.isPinned(item) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 8.5))
                        .foregroundStyle(.white)
                        .padding(3)
                        .background(Color.accentColor)
                        .clipShape(Circle())
                        .offset(x: 4, y: -2)
                }
            }

            Text(item.name)
                .font(.system(size: 11))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .truncationMode(.middle)
                .frame(height: 28, alignment: .top)
        }
        .padding(7)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected
                      ? Color.accentColor.opacity(0.28)
                      : (isHovered ? Color.primary.opacity(0.08) : Color.clear))
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            hoveredItemID = hovering ? item.id : (hoveredItemID == item.id ? nil : hoveredItemID)
        }
        .onTapGesture(count: 2) {
            store.openItem(item)
        }
        .onTapGesture(count: 1) {
            store.selectedItemIDs = [item.id]
        }
        .onDrag {
            NSItemProvider(contentsOf: item.url) ?? NSItemProvider(object: item.url as NSURL)
        }
        .contextMenu {
            itemContextMenu(item)
        }
    }

    @ViewBuilder
    private func itemContextMenu(_ item: FileItem) -> some View {
        Button(item.isDirectory && !item.isPackage ? "打开文件夹" : "打开") {
            store.openItem(item)
        }
        if item.isDirectory && !item.isPackage {
            Button("添加为新标签页") {
                store.addTab(for: item.url)
            }
        }
        if item.category == .image {
            Button(l10n.t("独立窗口查看 / 标注（多图对比）", "Open in Floating Pin / Annotate")) {
                if let img = NSImage(contentsOf: item.url) {
                    ImagePreviewWindowController.shared.show(
                        key: item.url.standardizedFileURL.path,
                        title: item.name,
                        image: img,
                        onCopy: { store.copyFileToPasteboard(item.url) }
                    )
                }
            }
            Button(l10n.t("识别图片文字 (OCR 并复制)", "Extract Text (Offline OCR)")) {
                if let img = NSImage(contentsOf: item.url) {
                    runOCROnImage(img)
                }
            }
        }
        if !item.isDirectory && !item.isPackage && item.category != .image && item.category != .archive && item.category != .media {
            Button(l10n.t("在文本编辑器中打开", "Open in Text Editor")) {
                if editor.openDroppedFile(item.url) != nil {
                    store.activeMode = .editor
                }
            }
        }
        Button("快速预览 (Quick Look)") {
            store.quickLook(url: item.url)
        }
        Button(store.isPinned(item) ? "取消置顶" : "置顶到顶部") {
            store.togglePin(item)
        }
        Button("在 Finder 中显示") {
            store.revealInFinder(item.url)
        }
        Divider()
        Button("重命名…") {
            renameText = item.name
            renamingItem = item
        }
        Button(l10n.t("拷贝文件", "Copy File")) {
            store.copyFileToPasteboard(item.url)
        }
        Button(l10n.t("复制路径", "Copy Path")) {
            store.copyPath(item.url)
        }
        Divider()
        Button("移到废纸篓", role: .destructive) {
            store.trashItems([item.url])
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack {
            if let msg = store.statusMessage {
                Text(msg)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
            } else {
                Text(l10n.t(
                    "共 \(store.displayedItems.count) 项\(store.selectedCategory == .all ? "" : "（\(store.selectedCategory.localizedName)）") · ⌥D 随时呼出",
                    "\(store.displayedItems.count) items\(store.selectedCategory == .all ? "" : " (\(store.selectedCategory.localizedName))") · ⌥D to summon"
                ))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if !store.selectedItemIDs.isEmpty {
                Button(l10n.t("复制路径", "Copy Path")) {
                    if let firstID = store.selectedItemIDs.first,
                       let item = store.displayedItems.first(where: { $0.id == firstID }) {
                        store.copyPath(item.url)
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)

                Button(l10n.t("预览", "Preview")) {
                    store.quickLookSelected()
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            }
            Button {
                store.reloadFiles()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("刷新目录")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.035))
    }

    private func openLargeEditor(for note: ScratchNote) {
        NoteEditorWindowController.shared.show(noteID: note.id) { latestNote in
            beginSaveNote(latestNote)
        }
    }

    private func beginSaveNote(_ note: ScratchNote) {
        saveNoteFileName = note.title
        saveNoteTargetTabID = store.config.activeTabID
        savingNote = note
    }

    private func saveNoteSheet(for note: ScratchNote) -> some View {
        let extHint = ".\(note.suggestedExtension)"
        return VStack(alignment: .leading, spacing: 12) {
            Text(l10n.t("保存文本为文件", "Save Note as File"))
                .font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                Text(l10n.t("文件名（未写后缀自动补 \(extHint)）", "File name (defaults to \(extHint))"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField(l10n.t("输入文件名", "Enter file name"), text: $saveNoteFileName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        confirmSaveNote(note)
                    }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(l10n.t("保存到分组目录", "Save to Workspace Folder"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Picker("Target", selection: Binding(
                    get: { saveNoteTargetTabID ?? store.config.activeTabID },
                    set: { saveNoteTargetTabID = $0 }
                )) {
                    ForEach(store.config.tabs) { tab in
                        Text("\(tab.title)（\(abbreviatedPath(tab.rootPath))）").tag(tab.id)
                    }
                }
                .labelsHidden()
            }

            HStack {
                Button(l10n.t("另存到其他位置…", "Save Elsewhere…")) {
                    let name = saveNoteFileName
                    savingNote = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        editor.saveNoteWithSystemPanel(note, suggestedName: name)
                    }
                }
                Spacer()
                Button(l10n.t("取消", "Cancel")) {
                    savingNote = nil
                }
                .keyboardShortcut(.cancelAction)
                Button(l10n.t("保存", "Save")) {
                    confirmSaveNote(note)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(saveNoteFileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 340)
    }

    private func confirmSaveNote(_ note: ScratchNote) {
        let targetID = saveNoteTargetTabID ?? store.config.activeTabID
        let targetDir: URL
        if let tab = store.config.tabs.first(where: { $0.id == targetID }) {
            targetDir = URL(fileURLWithPath: tab.rootPath)
        } else {
            targetDir = store.currentURL
        }
        editor.saveNote(note, customName: saveNoteFileName, toDirectory: targetDir)
        store.reloadFiles()
        savingNote = nil
    }

    // MARK: - Image Preview, OCR & Rename Save Helpers

    private func runOCROnImage(_ image: NSImage) {
        clipboard.showStatus(l10n.t("正在识别文字…", "Recognizing text…"))
        store.showTransientStatus(l10n.t("正在识别文字…", "Recognizing text…"))
        OCRService.recognizeText(from: image) { result in
            Task { @MainActor in
                switch result {
                case .success(let text):
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        let emptyMsg = l10n.t("未识别到文字", "No text detected")
                        clipboard.showStatus(emptyMsg)
                        store.showTransientStatus(emptyMsg)
                    } else {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(trimmed, forType: .string)
                        clipboard.addText(trimmed, silentIfDuplicate: true)
                        let msg = l10n.t("OCR 已复制 \(trimmed.count) 字", "OCR copied \(trimmed.count) chars")
                        clipboard.showStatus(msg)
                        store.showTransientStatus(msg)
                    }
                case .failure(let err):
                    let msg = l10n.t("OCR 失败：\(err.localizedDescription)", "OCR failed: \(err.localizedDescription)")
                    clipboard.showStatus(msg)
                    store.showTransientStatus(msg)
                }
            }
        }
    }

    private static let saveStampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    private func openImagePreview(entry: ClipboardEntry, image: NSImage) {
        ImagePreviewWindowController.shared.show(entry: entry, image: image) {
            beginSaveClipboardEntry(entry)
        }
    }

    private func beginSaveClipboardEntry(_ entry: ClipboardEntry) {
        let stamp = Self.saveStampFormatter.string(from: entry.createdAt)
        saveClipFileName = entry.kind == .image ? "截图-\(stamp)" : "剪贴板-\(stamp)"
        saveClipTargetTabID = store.config.activeTabID
        savingClipEntry = entry
    }

    private func saveClipboardSheet(for entry: ClipboardEntry) -> some View {
        let extHint = entry.kind == .image ? ".png" : ".md"
        return VStack(alignment: .leading, spacing: 12) {
            Text(entry.kind == .image ? "重命名并保存图片" : "重命名并保存文本")
                .font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                Text("文件名（自动补 \(extHint)）")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField("输入文件名", text: $saveClipFileName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        confirmSaveClipboardEntry(entry)
                    }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("保存到分组目录")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Picker("目标目录", selection: Binding(
                    get: { saveClipTargetTabID ?? store.config.activeTabID },
                    set: { saveClipTargetTabID = $0 }
                )) {
                    ForEach(store.config.tabs) { tab in
                        Text("\(tab.title)（\(abbreviatedPath(tab.rootPath))）").tag(tab.id)
                    }
                }
                .labelsHidden()
            }

            HStack {
                if entry.kind == .image {
                    Button("另存到其他位置…") {
                        let name = saveClipFileName
                        savingClipEntry = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            store.saveClipboardImageWithSystemPanel(entry, suggestedName: name)
                        }
                    }
                }
                Spacer()
                Button("取消") {
                    savingClipEntry = nil
                }
                .keyboardShortcut(.cancelAction)
                Button("保存") {
                    confirmSaveClipboardEntry(entry)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(saveClipFileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 340)
    }

    private func confirmSaveClipboardEntry(_ entry: ClipboardEntry) {
        let targetID = saveClipTargetTabID ?? store.config.activeTabID
        let targetDir: URL
        if let tab = store.config.tabs.first(where: { $0.id == targetID }) {
            targetDir = URL(fileURLWithPath: tab.rootPath)
        } else {
            targetDir = store.currentURL
        }
        store.saveClipboardEntry(entry, customName: saveClipFileName, toDirectory: targetDir)
        savingClipEntry = nil
    }

    // MARK: - Prompt Sheet

    private func promptSheet(
        title: String,
        placeholder: String,
        text: Binding<String>,
        confirmLabel: String,
        onConfirm: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
                .onSubmit(onConfirm)
            HStack {
                Spacer()
                Button("取消", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(confirmLabel, action: onConfirm)
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 290)
    }

    // MARK: - Unified Drop Handling

    private func extractDroppedFileURLs(from providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) -> Bool {
        let group = DispatchGroup()
        var urls: [URL] = []
        let lock = NSLock()

        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                let resolved: URL?
                if let data = item as? Data {
                    resolved = URL(dataRepresentation: data, relativeTo: nil)
                } else {
                    resolved = item as? URL
                }
                if let u = resolved {
                    lock.lock()
                    urls.append(u)
                    lock.unlock()
                }
            }
        }

        group.notify(queue: .main) {
            completion(urls)
        }
        return !providers.isEmpty
    }

    private func handleDropToEditor(providers: [NSItemProvider]) -> Bool {
        extractDroppedFileURLs(from: providers) { urls in
            for u in urls {
                _ = editor.openDroppedFile(u)
            }
        }
    }

    private func handleDrop(providers: [NSItemProvider], destinationDir: URL) -> Bool {
        let copyMode = NSEvent.modifierFlags.contains(.option)
        return extractDroppedFileURLs(from: providers) { urls in
            if !urls.isEmpty {
                store.importDroppedURLs(urls, to: destinationDir, copyInsteadOfMove: copyMode)
            }
        }
    }

    private func opacityLabel(_ value: Double, title: String) -> String {
        abs(store.config.opacityLevel - value) < 0.03 ? "✓ \(title)" : title
    }

    private func abbreviatedPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

// MARK: - Reusable Polished Icon Buttons

private struct EditorToolbarPill: View {
    let title: String
    let systemName: String?
    let isHighlighted: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon = systemName {
                    Image(systemName: icon)
                        .font(.system(size: 10.5, weight: .medium))
                }
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(isHighlighted ? .white : (isHovered ? .primary : .primary.opacity(0.85)))
            .padding(.horizontal, 7)
            .padding(.vertical, 4.5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHighlighted
                          ? Color.white.opacity(0.2)
                          : Color.white.opacity(isHovered ? 0.14 : 0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.white.opacity(isHighlighted ? 0.22 : 0.08), lineWidth: 0.6)
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

private struct HeaderIconButton: View {
    let systemName: String
    let isActive: Bool
    let helpText: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isActive ? Color.accentColor : (isHovered ? .primary : .secondary))
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isActive
                              ? Color.accentColor.opacity(0.18)
                              : (isHovered ? Color.primary.opacity(0.11) : Color.primary.opacity(0.05)))
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(helpText)
    }
}

private struct ToolSquareButton: View {
    let systemName: String
    var tint: Color? = nil
    let helpText: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tint ?? (isHovered ? .primary : .secondary))
                .frame(width: 27, height: 27)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(tint != nil
                              ? tint!.opacity(isHovered ? 0.22 : 0.14)
                              : Color.primary.opacity(isHovered ? 0.13 : 0.07))
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(helpText)
    }
}

// MARK: - Native Frosted Glass Background

struct VisualEffectBlur: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}
