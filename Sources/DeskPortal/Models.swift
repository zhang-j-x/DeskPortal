import Foundation
import AppKit

enum FileCategory: String, CaseIterable, Identifiable, Codable {
    case all = "全部"
    case folder = "文件夹"
    case document = "文档"
    case image = "图片"
    case media = "音视频"
    case archive = "压缩包"
    case code = "代码"
    case other = "其他"

    var id: String { rawValue }

    @MainActor
    var localizedName: String {
        switch self {
        case .all: return L10n.shared.t("全部", "All")
        case .folder: return L10n.shared.t("文件夹", "Folders")
        case .document: return L10n.shared.t("文档", "Docs")
        case .image: return L10n.shared.t("图片", "Images")
        case .media: return L10n.shared.t("音视频", "Media")
        case .archive: return L10n.shared.t("压缩包", "Archives")
        case .code: return L10n.shared.t("代码", "Code")
        case .other: return L10n.shared.t("其他", "Other")
        }
    }

    var iconName: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .folder: return "folder"
        case .document: return "doc.text"
        case .image: return "photo"
        case .media: return "play.rectangle"
        case .archive: return "archivebox"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .other: return "doc"
        }
    }

    static func classify(url: URL, isDirectory: Bool) -> FileCategory {
        if isDirectory {
            // Treat .app bundles as "other" rather than traversable folders
            if url.pathExtension.lowercased() == "app" {
                return .other
            }
            return .folder
        }
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "md", "markdown",
             "rtf", "csv", "pages", "numbers", "key", "epub", "wps":
            return .document
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "svg", "bmp", "tiff",
             "tif", "ico", "psd", "ai", "sketch", "fig", "raw":
            return .image
        case "mp4", "mov", "mkv", "avi", "webm", "flv", "wmv", "mp3", "wav", "m4a",
             "flac", "aac", "ogg":
            return .media
        case "zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "dmg", "pkg", "iso":
            return .archive
        case "swift", "py", "js", "ts", "tsx", "jsx", "java", "kt", "go", "rs", "c", "cpp",
             "h", "hpp", "cs", "rb", "php", "sh", "zsh", "bash", "json", "yaml", "yml",
             "toml", "xml", "html", "css", "scss", "sql", "vue", "svelte":
            return .code
        default:
            return .other
        }
    }
}

enum SortField: String, CaseIterable, Identifiable, Codable {
    case dateModified = "修改时间"
    case name = "名称"
    case size = "大小"
    case kind = "类型"

    var id: String { rawValue }

    @MainActor
    var localizedName: String {
        switch self {
        case .dateModified: return L10n.shared.t("修改时间", "Date Modified")
        case .name: return L10n.shared.t("名称", "Name")
        case .size: return L10n.shared.t("大小", "Size")
        case .kind: return L10n.shared.t("类型", "Kind")
        }
    }
}

enum ViewStyle: String, CaseIterable, Identifiable, Codable {
    case list = "列表"
    case grid = "网格"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .list: return "list.bullet"
        case .grid: return "square.grid.2x2"
        }
    }
}

enum WindowPinMode: String, Codable {
    case desktop   // 贴在桌面层（不挡任何 App 窗口）
    case floating  // 悬浮置顶（需要临时对照拖文件时很方便）
}

enum PortalMode: String, CaseIterable, Identifiable {
    case clipboard
    case editor
    case files

    var id: String { rawValue }

    @MainActor
    var localizedName: String {
        switch self {
        case .clipboard: return L10n.shared.t("剪贴板", "Clipboard")
        case .editor: return L10n.shared.t("文本编辑", "Editor")
        case .files: return L10n.shared.t("文件管理", "Files")
        }
    }

    var iconName: String {
        switch self {
        case .clipboard: return "doc.on.clipboard"
        case .editor: return "doc.text"
        case .files: return "folder"
        }
    }
}

enum PortalTheme: String, CaseIterable, Identifiable, Codable {
    case midnight = "极夜深邃"
    case adaptive = "液态磨砂"
    case glacier = "纯净冰川"
    case minimal = "极简通透"

    var id: String { rawValue }

    @MainActor
    var localizedName: String {
        switch self {
        case .midnight: return L10n.shared.t("极夜深邃", "Midnight Glass")
        case .adaptive: return L10n.shared.t("液态磨砂", "Adaptive Frosted")
        case .glacier: return L10n.shared.t("纯净冰川", "Glacier Light")
        case .minimal: return L10n.shared.t("极简通透", "Minimal Clear")
        }
    }
}

struct FileItem: Identifiable, Hashable {
    let id: String
    let url: URL
    let name: String
    let isDirectory: Bool
    let isPackage: Bool
    let size: Int64
    let dateModified: Date
    let category: FileCategory
    let fileExtension: String
    var sourceTag: String? = nil

    var formattedSize: String {
        if isDirectory && !isPackage {
            return "--"
        }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    var formattedDate: String {
        Self.dateFormatter.string(from: dateModified)
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    private static let iconCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 256
        return c
    }()

    func icon(size: CGFloat = 20) -> NSImage {
        let key: NSString
        if isDirectory || isPackage || fileExtension.isEmpty {
            key = "\(url.path)#\(Int(size))" as NSString
        } else {
            key = "ext:\(fileExtension)#\(Int(size))" as NSString
        }
        if let cached = Self.iconCache.object(forKey: key) {
            return cached
        }
        let img = NSWorkspace.shared.icon(forFile: url.path)
        img.size = NSSize(width: size, height: size)
        Self.iconCache.setObject(img, forKey: key)
        return img
    }
}

struct PortalTab: Identifiable, Codable, Equatable {
    var id: UUID
    var title: String
    var rootPath: String
    var isDefault: Bool

    init(id: UUID = UUID(), title: String? = nil, rootPath: String, isDefault: Bool = false) {
        self.id = id
        self.rootPath = rootPath
        self.title = title ?? URL(fileURLWithPath: rootPath).lastPathComponent
        self.isDefault = isDefault
    }

    enum CodingKeys: String, CodingKey {
        case id, title, rootPath, isDefault
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        rootPath = try c.decode(String.self, forKey: .rootPath)
        isDefault = try c.decodeIfPresent(Bool.self, forKey: .isDefault) ?? (title == "default")
    }
}

struct PortalConfig: Identifiable, Codable, Equatable {
    var id: UUID
    var title: String
    var rootPath: String
    var tabs: [PortalTab]
    var activeTabID: UUID
    var frameX: Double
    var frameY: Double
    var frameWidth: Double
    var frameHeight: Double
    var isCollapsed: Bool
    var isLocked: Bool
    var pinMode: WindowPinMode
    var viewStyle: ViewStyle
    var sortField: SortField
    var sortAscending: Bool
    var foldersFirst: Bool
    var showHiddenFiles: Bool
    var pinnedPaths: [String]
    var opacityLevel: Double
    var theme: PortalTheme

    enum CodingKeys: String, CodingKey {
        case id, title, rootPath, tabs, activeTabID
        case frameX, frameY, frameWidth, frameHeight
        case isCollapsed, isLocked, pinMode, viewStyle
        case sortField, sortAscending, foldersFirst, showHiddenFiles
        case pinnedPaths, opacityLevel, theme
    }

    init(
        id: UUID,
        title: String,
        rootPath: String,
        tabs: [PortalTab],
        activeTabID: UUID,
        frameX: Double,
        frameY: Double,
        frameWidth: Double,
        frameHeight: Double,
        isCollapsed: Bool,
        isLocked: Bool,
        pinMode: WindowPinMode,
        viewStyle: ViewStyle,
        sortField: SortField,
        sortAscending: Bool,
        foldersFirst: Bool,
        showHiddenFiles: Bool,
        pinnedPaths: [String] = [],
        opacityLevel: Double = 0.96,
        theme: PortalTheme = .midnight
    ) {
        self.id = id
        self.title = title
        self.rootPath = rootPath
        self.tabs = tabs
        self.activeTabID = activeTabID
        self.frameX = frameX
        self.frameY = frameY
        self.frameWidth = frameWidth
        self.frameHeight = frameHeight
        self.isCollapsed = isCollapsed
        self.isLocked = isLocked
        self.pinMode = pinMode
        self.viewStyle = viewStyle
        self.sortField = sortField
        self.sortAscending = sortAscending
        self.foldersFirst = foldersFirst
        self.showHiddenFiles = showHiddenFiles
        self.pinnedPaths = pinnedPaths
        self.opacityLevel = opacityLevel
        self.theme = theme
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        rootPath = try c.decode(String.self, forKey: .rootPath)
        frameX = try c.decode(Double.self, forKey: .frameX)
        frameY = try c.decode(Double.self, forKey: .frameY)
        frameWidth = try c.decode(Double.self, forKey: .frameWidth)
        frameHeight = try c.decode(Double.self, forKey: .frameHeight)
        isCollapsed = try c.decodeIfPresent(Bool.self, forKey: .isCollapsed) ?? false
        isLocked = try c.decodeIfPresent(Bool.self, forKey: .isLocked) ?? false
        pinMode = try c.decodeIfPresent(WindowPinMode.self, forKey: .pinMode) ?? .desktop
        viewStyle = try c.decodeIfPresent(ViewStyle.self, forKey: .viewStyle) ?? .list
        sortField = try c.decodeIfPresent(SortField.self, forKey: .sortField) ?? .dateModified
        sortAscending = try c.decodeIfPresent(Bool.self, forKey: .sortAscending) ?? false
        foldersFirst = try c.decodeIfPresent(Bool.self, forKey: .foldersFirst) ?? true
        showHiddenFiles = try c.decodeIfPresent(Bool.self, forKey: .showHiddenFiles) ?? false
        pinnedPaths = try c.decodeIfPresent([String].self, forKey: .pinnedPaths) ?? []
        opacityLevel = try c.decodeIfPresent(Double.self, forKey: .opacityLevel) ?? 0.96
        theme = try c.decodeIfPresent(PortalTheme.self, forKey: .theme) ?? .midnight

        if let savedTabs = try c.decodeIfPresent([PortalTab].self, forKey: .tabs), !savedTabs.isEmpty {
            tabs = savedTabs
            let savedActive = try c.decodeIfPresent(UUID.self, forKey: .activeTabID)
            activeTabID = savedTabs.contains(where: { $0.id == savedActive }) ? savedActive! : savedTabs[0].id
        } else {
            let initialTab = PortalTab(title: title, rootPath: rootPath)
            tabs = [initialTab]
            activeTabID = initialTab.id
        }
    }

    var activeTab: PortalTab {
        tabs.first(where: { $0.id == activeTabID }) ?? tabs.first ?? PortalTab(title: title, rootPath: rootPath)
    }

    static func makeDefault(index: Int = 0, path: String? = nil) -> PortalConfig {
        let defaultDir: String
        if let path = path {
            defaultDir = path
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let localDesk = home.appendingPathComponent("LocalDesk")
            try? FileManager.default.createDirectory(at: localDesk, withIntermediateDirectories: true)
            defaultDir = localDesk.path
        }

        let workspaceURL = URL(fileURLWithPath: defaultDir)
        let defaultTabURL = workspaceURL.appendingPathComponent("default")
        try? FileManager.default.createDirectory(at: defaultTabURL, withIntermediateDirectories: true)

        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width: Double = 380
        let height: Double = 520
        let offset = Double(index) * 32.0
        let x = Double(screen.maxX) - width - 28.0 - offset
        let y = Double(screen.maxY) - height - 28.0 - offset

        let firstTab = PortalTab(title: "default", rootPath: defaultTabURL.path, isDefault: true)

        return PortalConfig(
            id: UUID(),
            title: workspaceURL.lastPathComponent,
            rootPath: workspaceURL.path,
            tabs: [firstTab],
            activeTabID: firstTab.id,
            frameX: x,
            frameY: y,
            frameWidth: width,
            frameHeight: height,
            isCollapsed: false,
            isLocked: false,
            pinMode: .desktop,
            viewStyle: .list,
            sortField: .dateModified,
            sortAscending: false,
            foldersFirst: true,
            showHiddenFiles: false
        )
    }
}
