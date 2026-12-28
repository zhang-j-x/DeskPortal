import Foundation
import AppKit
import SwiftUI

final class PortalWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    init(config: PortalConfig) {
        let rect = NSRect(
            x: config.frameX,
            y: config.frameY,
            width: max(config.frameWidth, 300),
            height: config.isCollapsed ? 46 : max(config.frameHeight, 260)
        )
        super.init(
            contentRect: rect,
            styleMask: [.borderless, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.isMovableByWindowBackground = true
        self.minSize = NSSize(width: 280, height: 46)
        self.maxSize = NSSize(width: 1400, height: 1200)
        self.titlebarAppearsTransparent = true
        self.titleVisibility = .hidden
        self.isReleasedWhenClosed = false

        applyPinMode(config.pinMode)
        applyLockState(config.isLocked)
        applyThemeAppearance(config.theme)
        self.alphaValue = CGFloat(config.opacityLevel)
    }

    func applyThemeAppearance(_ theme: PortalTheme) {
        switch theme {
        case .midnight, .minimal:
            self.appearance = NSAppearance(named: .darkAqua)
        case .glacier:
            self.appearance = NSAppearance(named: .aqua)
        case .adaptive:
            self.appearance = nil
        }
    }

    func applyPinMode(_ mode: WindowPinMode) {
        switch mode {
        case .desktop:
            // Sits strictly on desktop layer (above wallpaper/icons, ALWAYS below normal app windows)
            let desktopIconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
            self.level = NSWindow.Level(rawValue: desktopIconLevel + 1)
            self.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            self.orderBack(nil)
        case .floating:
            self.level = .floating
            self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            self.orderFront(nil)
        }
    }

    func applyLockState(_ locked: Bool) {
        self.isMovable = !locked
        self.isMovableByWindowBackground = !locked
        if locked {
            self.styleMask.remove(.resizable)
        } else {
            self.styleMask.insert(.resizable)
        }
    }
}

@MainActor
final class PortalWindowManager: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = PortalWindowManager()

    private let storageKey = "DeskPortal.SavedConfigs.v3"
    @Published private(set) var configs: [PortalConfig] = []

    private var windows: [UUID: PortalWindow] = [:]
    private var stores: [UUID: FolderStore] = [:]
    private var expandedHeights: [UUID: CGFloat] = [:]
    private var isQuickPeeking: Bool = false
    private var keyMonitor: Any?
    private var frameSaveWorkItem: DispatchWorkItem?

    private override init() {
        super.init()
        loadConfigs()
        installLocalKeyMonitor()
    }

    func start() {
        if configs.isEmpty {
            let def = PortalConfig.makeDefault(index: 0)
            configs = [def]
            saveConfigs()
        }
        for cfg in configs {
            openWindow(for: cfg)
        }
    }

    func createNewPortal(path: String? = nil) {
        let cfg = PortalConfig.makeDefault(index: configs.count, path: path)
        configs.append(cfg)
        saveConfigs()
        openWindow(for: cfg)
    }

    func closePortal(id: UUID) {
        if let win = windows[id] {
            win.close()
            windows.removeValue(forKey: id)
        }
        stores.removeValue(forKey: id)
        expandedHeights.removeValue(forKey: id)
        configs.removeAll { $0.id == id }
        saveConfigs()
    }

    func toggleAllVisibility() {
        let anyVisible = windows.values.contains { $0.isVisible }
        for win in windows.values {
            if anyVisible {
                win.orderOut(nil)
            } else {
                win.orderFront(nil)
            }
        }
    }

    func bringAllToFrontTemporarily() {
        toggleQuickPeek()
    }

    func toggleQuickPeek() {
        if isQuickPeeking {
            exitQuickPeek()
        } else {
            isQuickPeeking = true
            NSApp.activate(ignoringOtherApps: true)
            for (id, win) in windows {
                if let cfg = configs.first(where: { $0.id == id }), cfg.pinMode == .desktop {
                    win.level = .floating
                }
                win.makeKeyAndOrderFront(nil)
            }
        }
    }

    func exitQuickPeek() {
        guard isQuickPeeking else { return }
        isQuickPeeking = false
        for (id, win) in windows {
            if let cfg = configs.first(where: { $0.id == id }) {
                win.applyPinMode(cfg.pinMode)
            }
        }
        // Deactivate instead of hiding the whole app so pinned screenshots and notes stay visible
        NSApp.deactivate()
    }

    private func installLocalKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self else { return event }
            return self.handleLocalKeyDown(event)
        }
    }

    private func handleLocalKeyDown(_ event: NSEvent) -> NSEvent? {
        guard let keyWin = NSApp.keyWindow as? PortalWindow,
              let pair = windows.first(where: { $0.value === keyWin }),
              let store = stores[pair.key] else {
            return event
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let isEditingText = (keyWin.firstResponder is NSTextView)

        // Cmd+F: focus search box even when editing or browsing
        if flags == .command && event.charactersIgnoringModifiers?.lowercased() == "f" {
            NotificationCenter.default.post(name: .deskPortalFocusSearch, object: pair.key)
            return nil
        }

        // Esc: if quick peeking, exit back to desktop layer
        if event.keyCode == 53 && !isEditingText && isQuickPeeking {
            exitQuickPeek()
            return nil
        }

        // Ignore file shortcuts while typing in TextField
        if isEditingText {
            return event
        }

        // Ctrl+V: in Editor mode creates a new text note from clipboard; otherwise pastes into Clipboard tab
        if flags == .control && event.charactersIgnoringModifiers?.lowercased() == "v" {
            if store.activeMode == .editor {
                _ = EditorStore.shared.createNoteFromClipboard()
            } else {
                store.activeMode = .clipboard
                ClipboardStore.shared.pasteCurrentClipboard()
            }
            return nil
        }

        // Cmd+V: paste into active mode
        if flags == .command && event.charactersIgnoringModifiers?.lowercased() == "v" {
            switch store.activeMode {
            case .clipboard:
                ClipboardStore.shared.pasteCurrentClipboard()
            case .editor:
                _ = EditorStore.shared.createNoteFromClipboard()
            case .files:
                store.pasteFromClipboard()
            }
            return nil
        }

        // File-navigation & trash shortcuts ONLY apply when actively viewing Files mode!
        guard store.activeMode == .files else {
            return event
        }

        // Cmd+Delete: move selected items to trash
        if flags == .command && event.keyCode == 51 {
            store.trashSelected()
            return nil
        }

        // Cmd+R: reload
        if flags == .command && event.charactersIgnoringModifiers?.lowercased() == "r" {
            store.reloadFiles()
            return nil
        }

        switch event.keyCode {
        case 49: // Space -> Quick Look
            if !store.selectedItemIDs.isEmpty {
                store.quickLookSelected()
                return nil
            }
        case 125: // Down arrow
            store.moveSelection(delta: 1)
            return nil
        case 126: // Up arrow
            store.moveSelection(delta: -1)
            return nil
        case 36: // Return -> Open selected
            if !store.selectedItemIDs.isEmpty {
                store.openSelected()
                return nil
            }
        default:
            break
        }

        return event
    }

    func reloadAll() {
        for store in stores.values {
            store.reloadFiles()
        }
    }

    func saveClipboardImageQuickly(_ entry: ClipboardEntry) {
        if let firstStore = stores.values.first {
            firstStore.saveClipboardImageWithSystemPanel(entry, suggestedName: "")
        }
    }

    private func openWindow(for config: PortalConfig) {
        let store = FolderStore(config: config)
        let window = PortalWindow(config: config)
        window.delegate = self
        expandedHeights[config.id] = CGFloat(config.frameHeight)

        store.onConfigChanged = { [weak self, weak window] updated in
            guard let self = self else { return }
            if let idx = self.configs.firstIndex(where: { $0.id == updated.id }) {
                let prev = self.configs[idx]
                self.configs[idx] = updated
                self.saveConfigs()

                if let win = window {
                    if prev.pinMode != updated.pinMode {
                        win.applyPinMode(updated.pinMode)
                    }
                    if prev.isLocked != updated.isLocked {
                        win.applyLockState(updated.isLocked)
                    }
                    if prev.isCollapsed != updated.isCollapsed {
                        self.applyCollapse(window: win, id: updated.id, collapsed: updated.isCollapsed)
                    }
                    if prev.opacityLevel != updated.opacityLevel {
                        win.alphaValue = CGFloat(updated.opacityLevel)
                    }
                    if prev.theme != updated.theme {
                        win.applyThemeAppearance(updated.theme)
                    }
                }
            }
        }

        let rootView = PortalView(
            store: store,
            onClosePortal: { [weak self] in
                self?.closePortal(id: config.id)
            }
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = 18
        hosting.layer?.masksToBounds = true
        window.contentView = hosting

        windows[config.id] = window
        stores[config.id] = store

        window.orderFront(nil)
    }

    private func applyCollapse(window: PortalWindow, id: UUID, collapsed: Bool) {
        var frame = window.frame
        let topY = frame.maxY
        if collapsed {
            if frame.height > 60 {
                expandedHeights[id] = frame.height
            }
            frame.size.height = 46
            frame.origin.y = topY - 46
            window.minSize = NSSize(width: 280, height: 46)
        } else {
            let restoreH = max(expandedHeights[id] ?? 480, 260)
            frame.size.height = restoreH
            frame.origin.y = topY - restoreH
            window.minSize = NSSize(width: 280, height: 260)
        }
        window.setFrame(frame, display: true, animate: true)
    }

    // MARK: - NSWindowDelegate

    func windowDidMove(_ notification: Notification) {
        persistFrame(from: notification)
    }

    func windowDidResize(_ notification: Notification) {
        persistFrame(from: notification)
    }

    private func persistFrame(from notification: Notification) {
        guard let win = notification.object as? PortalWindow,
              let pair = windows.first(where: { $0.value === win }) else { return }
        let id = pair.key
        guard let idx = configs.firstIndex(where: { $0.id == id }) else { return }
        var cfg = configs[idx]
        cfg.frameX = Double(win.frame.origin.x)
        cfg.frameY = Double(win.frame.origin.y)
        cfg.frameWidth = Double(win.frame.size.width)
        if !cfg.isCollapsed {
            cfg.frameHeight = Double(win.frame.size.height)
            expandedHeights[id] = win.frame.size.height
        }
        configs[idx] = cfg
        scheduleSaveConfigs()
    }

    private func scheduleSaveConfigs() {
        frameSaveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.saveConfigs()
        }
        frameSaveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    // MARK: - Persistence

    private func loadConfigs() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([PortalConfig].self, from: data),
           !decoded.isEmpty {
            configs = decoded
            return
        }
        // Migrate window position/size from v2 if present
        if let oldData = UserDefaults.standard.data(forKey: "DeskPortal.SavedConfigs.v2"),
           let oldConfigs = try? JSONDecoder().decode([PortalConfig].self, from: oldData),
           let firstOld = oldConfigs.first {
            var migrated = PortalConfig.makeDefault(index: 0, path: firstOld.rootPath)
            migrated.frameX = firstOld.frameX
            migrated.frameY = firstOld.frameY
            migrated.frameWidth = firstOld.frameWidth
            migrated.frameHeight = firstOld.frameHeight
            migrated.isLocked = firstOld.isLocked
            migrated.viewStyle = firstOld.viewStyle
            migrated.sortField = firstOld.sortField
            migrated.sortAscending = firstOld.sortAscending
            configs = [migrated]
            saveConfigs()
            return
        }
        configs = []
    }

    private func saveConfigs() {
        if let data = try? JSONEncoder().encode(configs) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}

extension Notification.Name {
    static let deskPortalFocusSearch = Notification.Name("DeskPortalFocusSearch")
}

// MARK: - Multi-Window Zoomable & Annotatable Image Preview (Snipaste-grade Pin)

enum AnnotationTool: String, CaseIterable, Identifiable {
    case none = "浏览"
    case rect = "方框"
    case ellipse = "椭圆"
    case arrow = "箭头"
    case pen = "画笔"
    case highlighter = "荧光笔"
    case mosaic = "打码"
    case step = "序号"
    case text = "文字"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .none: return "hand.point.up.left"
        case .rect: return "rectangle"
        case .ellipse: return "oval"
        case .arrow: return "arrow.up.right"
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .mosaic: return "checkerboard.rectangle"
        case .step: return "1.circle.fill"
        case .text: return "character.textbox"
        }
    }

    @MainActor
    var localizedLabel: String {
        let t = L10n.shared.t
        switch self {
        case .none: return t("浏览 / 拖动窗口", "Browse / Drag Window")
        case .rect: return t("方框", "Rectangle")
        case .ellipse: return t("椭圆 / 圆形", "Ellipse / Circle")
        case .arrow: return t("箭头", "Arrow")
        case .pen: return t("画笔（自由绘制）", "Freehand Pen")
        case .highlighter: return t("荧光笔（半透明高亮）", "Highlighter")
        case .mosaic: return t("马赛克打码", "Mosaic Blur")
        case .step: return t("步骤序号 ①②③", "Step Badge ①②③")
        case .text: return t("文字批注（透明背景）", "Text Label")
        }
    }

    var usesColor: Bool {
        switch self {
        case .none, .mosaic: return false
        default: return true
        }
    }
}

enum ArrowStyle: String, CaseIterable, Identifiable {
    case filled = "实心"
    case open = "线框"

    var id: String { rawValue }

    @MainActor
    var localizedName: String {
        switch self {
        case .filled: return L10n.shared.t("实心箭头", "Filled")
        case .open: return L10n.shared.t("线框箭头", "Open")
        }
    }
}

enum AnnotationStrokeSize: CGFloat, CaseIterable, Identifiable {
    case small = 2.2
    case medium = 3.6
    case large = 6.0

    var id: CGFloat { rawValue }

    var dotDiameter: CGFloat {
        switch self {
        case .small: return 5
        case .medium: return 8
        case .large: return 11.5
        }
    }

    var fontSize: CGFloat {
        switch self {
        case .small: return 13
        case .medium: return 16
        case .large: return 22
        }
    }

    var stepRadius: CGFloat {
        switch self {
        case .small: return 10
        case .medium: return 12.5
        case .large: return 16
        }
    }
}

struct AnnotationColor: Identifiable, Equatable {
    let id: String
    let r: CGFloat
    let g: CGFloat
    let b: CGFloat

    var swiftUIColor: Color { Color(red: r, green: g, blue: b) }
    var nsColor: NSColor { NSColor(calibratedRed: r, green: g, blue: b, alpha: 1.0) }
    var isLight: Bool { (0.299 * r + 0.587 * g + 0.114 * b) > 0.72 }

    static let palette: [AnnotationColor] = [
        AnnotationColor(id: "red",    r: 0.94, g: 0.22, b: 0.22),
        AnnotationColor(id: "orange", r: 1.00, g: 0.58, b: 0.00),
        AnnotationColor(id: "yellow", r: 1.00, g: 0.84, b: 0.04),
        AnnotationColor(id: "green",  r: 0.19, g: 0.82, b: 0.35),
        AnnotationColor(id: "blue",   r: 0.04, g: 0.52, b: 1.00),
        AnnotationColor(id: "purple", r: 0.69, g: 0.32, b: 0.87),
        AnnotationColor(id: "white",  r: 1.00, g: 1.00, b: 1.00),
        AnnotationColor(id: "black",  r: 0.12, g: 0.12, b: 0.13)
    ]
}

struct ImageAnnotation: Identifiable {
    let id = UUID()
    let tool: AnnotationTool
    /// Normalized coordinates (0...1) relative to image rect so resizing/exporting stays pixel-accurate
    var start: CGPoint
    var end: CGPoint
    var points: [CGPoint] = []
    var color: AnnotationColor = AnnotationColor.palette[0]
    var strokeSize: AnnotationStrokeSize = .medium
    var arrowStyle: ArrowStyle = .filled
    var text: String = ""
    var stepNumber: Int = 0
}

final class FloatingPinPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if let key = event.charactersIgnoringModifiers?.lowercased() {
            if flags == .command {
                switch key {
                case "v":
                    if NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self) { return true }
                case "c":
                    if NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self) { return true }
                case "x":
                    if NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self) { return true }
                case "a":
                    if NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self) { return true }
                case "z":
                    if NSApp.sendAction(Selector(("undo:")), to: nil, from: self) { return true }
                default:
                    break
                }
            } else if flags == [.command, .shift] && key == "z" {
                if NSApp.sendAction(Selector(("redo:")), to: nil, from: self) { return true }
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

final class ZoomableImagePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var aspectRatioSize: NSSize = NSSize(width: 400, height: 300)
    var isPinnedLocked: Bool = false
    var onUndoAction: (() -> Void)?
    var onRedoAction: (() -> Void)?
    var onCopyImageAction: (() -> Void)?
    var onEscapeAction: (() -> Bool)?

    private var isEditingText: Bool {
        firstResponder is NSTextView
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 53 { // Esc
            if onEscapeAction?() == true { return true }
            if !isPinnedLocked {
                close()
            }
            return true
        }
        if let key = event.charactersIgnoringModifiers?.lowercased() {
            if isEditingText {
                if flags == .command {
                    switch key {
                    case "v": if NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self) { return true }
                    case "c": if NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self) { return true }
                    case "x": if NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self) { return true }
                    case "a": if NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self) { return true }
                    case "z": if NSApp.sendAction(Selector(("undo:")), to: nil, from: self) { return true }
                    default: break
                    }
                } else if flags == [.command, .shift] && key == "z" {
                    if NSApp.sendAction(Selector(("redo:")), to: nil, from: self) { return true }
                }
            } else {
                if flags == .command && key == "z" {
                    onUndoAction?()
                    return true
                }
                if flags == [.command, .shift] && key == "z" {
                    onRedoAction?()
                    return true
                }
                if flags == .command && key == "c" {
                    onCopyImageAction?()
                    return true
                }
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        guard !isPinnedLocked else { return }
        let delta = event.scrollingDeltaY
        guard abs(delta) > 0.1 else {
            super.scrollWheel(with: event)
            return
        }
        let factor: CGFloat = delta > 0 ? 1.06 : 0.94
        let current = self.frame
        let aspect = aspectRatioSize.height > 0 ? (aspectRatioSize.width / aspectRatioSize.height) : (current.width / max(current.height, 1))
        var newW = current.width * factor
        var newH = newW / max(aspect, 0.2)

        if newW < 220 { newW = 220; newH = newW / max(aspect, 0.2) }
        if newH < 180 { newH = 180; newW = newH * aspect }
        if newW > 1800 { newW = 1800; newH = newW / max(aspect, 0.2) }
        if newH > 1200 { newH = 1200; newW = newH * aspect }

        let finalW = round(newW)
        let finalH = round(newH)
        let newX = round(current.midX - finalW / 2)
        let newY = round(current.midY - finalH / 2)
        self.setFrame(NSRect(x: newX, y: newY, width: finalW, height: finalH), display: true)
    }
}

@MainActor
final class ImagePreviewWindowController: NSObject, NSWindowDelegate {
    static let shared = ImagePreviewWindowController()
    private var panels: [String: NSPanel] = [:]
    private var cascadeIndex: Int = 0

    func show(
        key: String,
        title: String? = nil,
        image: NSImage,
        targetFrame: NSRect? = nil,
        showToolbarInitially: Bool = false,
        onCopy: @escaping () -> Void,
        onRequestSave: (() -> Void)? = nil
    ) {
        if let existing = panels[key], existing.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let rect: NSRect
        if let exact = targetFrame {
            // Pin right in place where the user dragged! Snap to integer pixels to prevent 0.5px blur on 1x displays
            let w = round(max(exact.width, 160))
            let h = round(max(exact.height, 90))
            let x = round(exact.midX - w / 2)
            let y = round(exact.midY - h / 2)
            rect = NSRect(x: x, y: y, width: w, height: h)
        } else {
            let targetW = min(max(image.size.width + 24, 380), screen.width * 0.65)
            let targetH = min(max(image.size.height + 24, 280), screen.height * 0.68)
            let offset = CGFloat((cascadeIndex % 6) * 34)
            cascadeIndex += 1
            let startX = min(max(screen.midX - targetW / 2 + offset - 60, screen.minX + 20), screen.maxX - targetW - 20)
            let startY = min(max(screen.midY - targetH / 2 - offset + 40, screen.minY + 20), screen.maxY - targetH - 20)
            rect = NSRect(x: startX, y: startY, width: targetW, height: targetH)
        }

        let p = ZoomableImagePanel(
            contentRect: rect,
            styleMask: [.borderless, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.aspectRatioSize = image.size
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.appearance = NSAppearance(named: .darkAqua)
        p.isReleasedWhenClosed = false
        p.delegate = self

        let view = ImagePreviewContentView(
            image: image,
            title: title ?? "贴图",
            showToolbarInitially: showToolbarInitially,
            onCopyRendered: { rendered in
                let pb = NSPasteboard.general
                pb.clearContents()
                if let pngData = Self.losslessPNGData(from: rendered) {
                    pb.setData(pngData, forType: .png)
                } else {
                    pb.writeObjects([rendered])
                }
            },
            onSaveRendered: { rendered in
                Self.saveRenderedImageWithPanel(rendered, suggestedTitle: title ?? "标注截图")
            },
            onRequestQuickSaveOriginal: onRequestSave,
            onToggleMovable: { [weak p] movable in
                guard let p else { return }
                p.isMovableByWindowBackground = movable && !p.isPinnedLocked
            },
            onTogglePinnedLock: { [weak p] locked in
                guard let p else { return }
                p.isPinnedLocked = locked
                p.isMovableByWindowBackground = !locked
                p.level = .floating
            },
            onToggleGhostOpacity: { [weak p] isGhost in
                p?.alphaValue = isGhost ? 0.55 : 1.0
            },
            onBindShortcuts: { [weak p] undo, redo, copyImg, escape in
                p?.onUndoAction = undo
                p?.onRedoAction = redo
                p?.onCopyImageAction = copyImg
                p?.onEscapeAction = escape
            },
            onClose: { [weak p] in
                p?.close()
            }
        )
        let hosting = NSHostingView(rootView: view)
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = 10
        hosting.layer?.masksToBounds = true
        p.contentView = hosting
        panels[key] = p

        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
    }

    func show(entry: ClipboardEntry, image: NSImage, onRequestSave: @escaping () -> Void) {
        show(
            key: entry.id.uuidString,
            title: "剪贴板图片",
            image: image,
            onCopy: { ClipboardStore.shared.copyToSystemClipboard(entry) },
            onRequestSave: onRequestSave
        )
    }

    private static func losslessPNGData(from image: NSImage) -> Data? {
        if let rep = image.representations.compactMap({ $0 as? NSBitmapImageRep }).max(by: { $0.pixelsWide < $1.pixelsWide }),
           let data = rep.representation(using: .png, properties: [:]) {
            return data
        }
        if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
           let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
            return data
        }
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    private static func saveRenderedImageWithPanel(_ image: NSImage, suggestedTitle: String) {
        guard let pngData = losslessPNGData(from: image) else { return }

        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = f.string(from: Date())
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(suggestedTitle)-\(stamp).png"
        panel.canCreateDirectories = true
        panel.prompt = "保存图片"
        if panel.runModal() == .OK, let url = panel.url {
            try? pngData.write(to: url)
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSPanel else { return }
        closing.contentView = nil
        if let pair = panels.first(where: { $0.value === closing }) {
            panels.removeValue(forKey: pair.key)
        }
    }
}

private struct ImagePreviewContentView: View {
    let image: NSImage
    let title: String
    let showToolbarInitially: Bool
    let onCopyRendered: (NSImage) -> Void
    let onSaveRendered: (NSImage) -> Void
    let onRequestQuickSaveOriginal: (() -> Void)?
    let onToggleMovable: (Bool) -> Void
    let onTogglePinnedLock: (Bool) -> Void
    let onToggleGhostOpacity: (Bool) -> Void
    let onBindShortcuts: (@escaping () -> Void, @escaping () -> Void, @escaping () -> Void, @escaping () -> Bool) -> Void
    let onClose: () -> Void

    @State private var isHovered: Bool = false
    @State private var showInitialBar: Bool = false
    @State private var isPinnedLocked: Bool = false
    @State private var isGhostOpacity: Bool = false
    @State private var activeTool: AnnotationTool = .none
    @State private var selectedColor: AnnotationColor = AnnotationColor.palette[0]
    @State private var selectedStroke: AnnotationStrokeSize = .medium
    @State private var selectedArrowStyle: ArrowStyle = .filled
    @State private var annotations: [ImageAnnotation] = []
    @State private var redoStack: [ImageAnnotation] = []
    @State private var draftAnnotation: ImageAnnotation?
    @State private var pendingTextNormPoint: CGPoint?
    @State private var pendingTextInput: String = ""
    @FocusState private var isTextInputFocused: Bool
    @State private var toastText: String?

    private var nextStepNumber: Int {
        let maxStep = annotations.compactMap { $0.tool == .step ? $0.stepNumber : nil }.max() ?? 0
        return maxStep + 1
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color(NSColor(calibratedWhite: 0.08, alpha: 0.94))

            GeometryReader { geo in
                let fitted = fittedImageRect(in: geo.size)
                let isCompactWidth = geo.size.width < 520
                ZStack(alignment: .top) {
                    ZStack(alignment: .topLeading) {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: fitted.width, height: fitted.height)
                            .offset(x: fitted.minX, y: fitted.minY)

                        // Annotation overlay
                        Canvas { ctx, _ in
                            let all = annotations + (draftAnnotation.map { [$0] } ?? [])
                            for ann in all {
                                drawAnnotation(ann, in: fitted, ctx: &ctx)
                            }
                        }
                        .allowsHitTesting(false)

                        // Inline floating text annotation input
                        if let normPt = pendingTextNormPoint, fitted.width > 1, fitted.height > 1 {
                            let px = fitted.minX + normPt.x * fitted.width
                            let py = fitted.minY + normPt.y * fitted.height
                            let clampedX = min(max(px, 110), max(110, geo.size.width - 110))
                            let clampedY = min(max(py, 52), max(52, geo.size.height - 28))

                            HStack(spacing: 5) {
                                TextField(L10n.shared.t("输入批注，回车确认…", "Type note, press Enter…"), text: $pendingTextInput)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: selectedStroke.fontSize, weight: .bold))
                                    .foregroundStyle(selectedColor.swiftUIColor)
                                    .frame(minWidth: 130, maxWidth: 260)
                                    .focused($isTextInputFocused)
                                    .onSubmit {
                                        commitPendingText()
                                    }

                                Button {
                                    commitPendingText()
                                } label: {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 13))
                                        .foregroundStyle(selectedColor.swiftUIColor)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    cancelPendingText()
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 13))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.clear)
                            .overlay(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .stroke(selectedColor.swiftUIColor.opacity(0.75), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            )
                            .position(x: clampedX, y: clampedY)
                            .onAppear {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                                    isTextInputFocused = true
                                }
                            }
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard activeTool != .none, pendingTextNormPoint == nil, fitted.width > 1, fitted.height > 1 else { return }
                                switch activeTool {
                                case .rect, .ellipse, .arrow, .mosaic:
                                    let dx = value.location.x - value.startLocation.x
                                    let dy = value.location.y - value.startLocation.y
                                    guard hypot(dx, dy) >= 2 else { return }
                                    let s = normalize(value.startLocation, in: fitted)
                                    let e = normalize(value.location, in: fitted)
                                    draftAnnotation = ImageAnnotation(
                                        tool: activeTool,
                                        start: s,
                                        end: e,
                                        color: selectedColor,
                                        strokeSize: selectedStroke,
                                        arrowStyle: selectedArrowStyle
                                    )
                                case .pen, .highlighter:
                                    let pt = normalize(value.location, in: fitted)
                                    if var existing = draftAnnotation, existing.tool == activeTool {
                                        if let last = existing.points.last {
                                            let dist = hypot((pt.x - last.x) * fitted.width, (pt.y - last.y) * fitted.height)
                                            if dist >= 1.5 {
                                                existing.points.append(pt)
                                                existing.end = pt
                                                draftAnnotation = existing
                                            }
                                        } else {
                                            existing.points.append(pt)
                                            draftAnnotation = existing
                                        }
                                    } else {
                                        let s = normalize(value.startLocation, in: fitted)
                                        draftAnnotation = ImageAnnotation(
                                            tool: activeTool,
                                            start: s,
                                            end: pt,
                                            points: [s, pt],
                                            color: selectedColor,
                                            strokeSize: selectedStroke
                                        )
                                    }
                                case .step, .text, .none:
                                    break
                                }
                            }
                            .onEnded { value in
                                guard activeTool != .none, fitted.width > 1, fitted.height > 1 else { return }
                                if pendingTextNormPoint != nil && activeTool != .text {
                                    return
                                }
                                switch activeTool {
                                case .rect, .ellipse, .arrow, .mosaic, .pen, .highlighter:
                                    if let draft = draftAnnotation {
                                        appendAnnotation(draft)
                                        draftAnnotation = nil
                                    }
                                case .step:
                                    guard fitted.contains(value.location) else { return }
                                    let pt = normalize(value.location, in: fitted)
                                    let ann = ImageAnnotation(
                                        tool: .step,
                                        start: pt,
                                        end: pt,
                                        color: selectedColor,
                                        strokeSize: selectedStroke,
                                        stepNumber: nextStepNumber
                                    )
                                    appendAnnotation(ann)
                                case .text:
                                    guard fitted.contains(value.location) else { return }
                                    if !pendingTextInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        commitPendingText()
                                    }
                                    pendingTextNormPoint = normalize(value.location, in: fitted)
                                    pendingTextInput = ""
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                                        isTextInputFocused = true
                                    }
                                case .none:
                                    break
                                }
                            }
                    )

                    // Floating hover toolbar (auto-wraps cleanly on narrow screenshots so Copy/Save/Pin are always visible)
                    if isHovered || showInitialBar || activeTool != .none || pendingTextNormPoint != nil {
                        VStack(spacing: 5) {
                            if isCompactWidth {
                                VStack(spacing: 5) {
                                    // Row 1: Close + Size (if fits) + Undo/Redo + OCR/Pin/Ghost/Copy/Save
                                    HStack(spacing: 4) {
                                        closeButton
                                        if geo.size.width >= 270 {
                                            Text("\(Int(image.size.width))×\(Int(image.size.height))")
                                                .font(.system(size: 9.5, design: .monospaced))
                                                .foregroundStyle(.white.opacity(0.70))
                                                .lineLimit(1)
                                        }
                                        Spacer(minLength: 2)
                                        undoRedoButtons
                                        actionButtons
                                    }

                                    // Row 2: All annotation tools wrapped cleanly via adaptive grid (zero clipping!)
                                    LazyVGrid(
                                        columns: [GridItem(.adaptive(minimum: 23, maximum: 26), spacing: 4)],
                                        alignment: .leading,
                                        spacing: 4
                                    ) {
                                        annotationToolButtons
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(.ultraThinMaterial)
                                .background(Color.black.opacity(0.58))
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6))
                            } else {
                                HStack(spacing: 4) {
                                    closeButton

                                    Text("\(Int(image.size.width))×\(Int(image.size.height))")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.72))

                                    Divider().frame(height: 14).opacity(0.35)

                                    annotationToolButtons

                                    if !annotations.isEmpty || !redoStack.isEmpty {
                                        Divider().frame(height: 14).opacity(0.35)
                                        undoRedoButtons
                                    }

                                    Divider().frame(height: 14).opacity(0.35)

                                    actionButtons
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(.ultraThinMaterial)
                                .background(Color.black.opacity(0.50))
                                .clipShape(Capsule())
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6))
                            }

                            // Secondary Snipaste style bar (auto-wraps on narrow windows)
                            if activeTool != .none {
                                styleBarView(isCompact: geo.size.width < 360)
                            }
                        }
                        .padding(.top, 8)
                        .padding(.horizontal, 8)
                        .transition(.opacity)
                    }
                }
            }

            if let toast = toastText {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.75))
                        .clipShape(Capsule())
                        .padding(.bottom, 12)
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isPinnedLocked
                        ? Color.orange.opacity(isHovered ? 0.75 : 0.45)
                        : Color.white.opacity(isHovered ? 0.35 : 0.18),
                    lineWidth: isPinnedLocked ? 1.4 : 1
                )
        )
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.16)) {
                isHovered = hovering
                if !hovering {
                    showInitialBar = false
                }
            }
        }
        .onAppear {
            showInitialBar = showToolbarInitially
            onBindShortcuts(
                { performUndo() },
                { performRedo() },
                { copyRenderedNow() },
                {
                    if pendingTextNormPoint != nil {
                        cancelPendingText()
                        return true
                    }
                    return false
                }
            )
        }
    }

    // MARK: - Responsive Toolbar Helpers

    private var closeButton: some View {
        Button {
            onClose()
        } label: {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.85))
        }
        .buttonStyle(.plain)
        .help(L10n.shared.t("关闭贴图 (Esc)", "Close Pin (Esc)"))
    }

    @ViewBuilder
    private var annotationToolButtons: some View {
        ForEach(AnnotationTool.allCases) { tool in
            Button {
                let nextTool: AnnotationTool = (activeTool == tool && tool != .none) ? .none : tool
                if pendingTextNormPoint != nil && nextTool != .text {
                    commitPendingText()
                }
                activeTool = nextTool
                onToggleMovable(activeTool == .none)
            } label: {
                Image(systemName: tool.iconName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(activeTool == tool ? Color.white : .white.opacity(0.78))
                    .frame(width: 23, height: 22)
                    .background(activeTool == tool ? Color.accentColor : Color.white.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            .buttonStyle(.plain)
            .help(tool.localizedLabel)
        }
    }

    @ViewBuilder
    private var undoRedoButtons: some View {
        if !annotations.isEmpty || !redoStack.isEmpty {
            Button {
                performUndo()
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 11))
                    .foregroundStyle(annotations.isEmpty ? .white.opacity(0.32) : .white.opacity(0.9))
                    .frame(width: 22, height: 22)
                    .background(Color.white.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(annotations.isEmpty)
            .help(L10n.shared.t("撤销标注 (⌘Z)", "Undo Annotation (⌘Z)"))

            if !redoStack.isEmpty {
                Button {
                    performRedo()
                } label: {
                    Image(systemName: "arrow.uturn.forward")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(L10n.shared.t("重做标注 (⇧⌘Z)", "Redo Annotation (⇧⌘Z)"))
            }
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        Button {
            showToast(L10n.shared.t("正在识别文字…", "Recognizing text…"))
            OCRService.recognizeText(from: image) { result in
                Task { @MainActor in
                    switch result {
                    case .success(let text):
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.isEmpty {
                            showToast(L10n.shared.t("未识别到文字", "No text detected"))
                        } else {
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.setString(trimmed, forType: .string)
                            ClipboardStore.shared.addText(trimmed, silentIfDuplicate: true)
                            showToast(L10n.shared.t("已识别并复制 \(trimmed.count) 字", "Copied \(trimmed.count) chars"))
                        }
                    case .failure:
                        showToast(L10n.shared.t("识别失败", "OCR failed"))
                    }
                }
            }
        } label: {
            Image(systemName: "text.viewfinder")
                .font(.system(size: 11))
                .foregroundStyle(.white)
                .frame(width: 23, height: 22)
                .background(Color.white.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(L10n.shared.t("识别图片中的文字 (OCR 并复制)", "Extract Text (Offline OCR)"))

        Button {
            isPinnedLocked.toggle()
            if isPinnedLocked {
                if pendingTextNormPoint != nil { commitPendingText() }
                activeTool = .none
                showInitialBar = false
                onTogglePinnedLock(true)
                showToast(L10n.shared.t("已固定贴图（锁定位置、缩放与 Esc）", "Image Pinned (Locked position, zoom & Esc)"))
            } else {
                onTogglePinnedLock(false)
                showToast(L10n.shared.t("已取消固定", "Image Unpinned"))
            }
        } label: {
            Image(systemName: isPinnedLocked ? "pin.fill" : "pin")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isPinnedLocked ? Color.white : .white.opacity(0.82))
                .frame(width: 23, height: 22)
                .background(isPinnedLocked ? Color.orange : Color.white.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(isPinnedLocked
              ? L10n.shared.t("已固定到屏幕（点击解锁拖动/缩放）", "Pinned (Click to unlock drag/zoom)")
              : L10n.shared.t("固定贴图到屏幕（防误拖、防缩放、防 Esc 误关）", "Pin Image (Lock position, zoom & Esc)"))

        Button {
            isGhostOpacity.toggle()
            onToggleGhostOpacity(isGhostOpacity)
        } label: {
            Image(systemName: isGhostOpacity ? "circle.lefthalf.filled" : "circle.righthalf.filled")
                .font(.system(size: 11))
                .foregroundStyle(isGhostOpacity ? Color.accentColor : .white.opacity(0.8))
                .frame(width: 23, height: 22)
                .background(Color.white.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(L10n.shared.t("半透明叠图对比", "Ghost Opacity Overlay"))

        Button {
            copyRenderedNow()
        } label: {
            Image(systemName: "doc.on.doc")
                .font(.system(size: 11))
                .foregroundStyle(.white)
                .frame(width: 23, height: 22)
                .background(Color.white.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(L10n.shared.t("复制图片（含标注 ⌘C）", "Copy Image with Annotations (⌘C)"))

        Button {
            if pendingTextNormPoint != nil { commitPendingText() }
            if annotations.isEmpty, let quickSave = onRequestQuickSaveOriginal {
                quickSave()
            } else {
                onSaveRendered(renderFinalImage())
            }
        } label: {
            Image(systemName: "square.and.arrow.down")
                .font(.system(size: 11))
                .foregroundStyle(.white)
                .frame(width: 23, height: 22)
                .background(Color.accentColor)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(L10n.shared.t("重命名保存（含标注）", "Save Image with Annotations"))
    }

    @ViewBuilder
    private func styleBarView(isCompact: Bool) -> some View {
        let sizeControls = HStack(spacing: 5) {
            ForEach(AnnotationStrokeSize.allCases) { sz in
                Button {
                    selectedStroke = sz
                } label: {
                    Circle()
                        .fill(selectedStroke == sz ? Color.white : Color.white.opacity(0.45))
                        .frame(width: sz.dotDiameter, height: sz.dotDiameter)
                        .frame(width: 18, height: 18)
                        .background(selectedStroke == sz ? Color.accentColor.opacity(0.7) : Color.clear)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help(L10n.shared.t("粗细 / 字号", "Stroke / Font Size"))
            }
        }

        let colorControls = HStack(spacing: 5) {
            ForEach(AnnotationColor.palette) { c in
                Button {
                    selectedColor = c
                } label: {
                    Circle()
                        .fill(c.swiftUIColor)
                        .frame(width: 13, height: 13)
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    selectedColor == c ? Color.white : Color.white.opacity(0.3),
                                    lineWidth: selectedColor == c ? 2.0 : 0.7
                                )
                        )
                        .scaleEffect(selectedColor == c ? 1.15 : 1.0)
                }
                .buttonStyle(.plain)
            }
        }

        let extraControls = HStack(spacing: 5) {
            if activeTool == .arrow {
                ForEach(ArrowStyle.allCases) { style in
                    Button {
                        selectedArrowStyle = style
                    } label: {
                        Text(style.localizedName)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(selectedArrowStyle == style ? .white : .white.opacity(0.65))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(selectedArrowStyle == style ? Color.accentColor : Color.white.opacity(0.08))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            if !annotations.isEmpty {
                Button {
                    annotations.removeAll()
                    redoStack.removeAll()
                    showToast(L10n.shared.t("已清空标注", "Annotations cleared"))
                } label: {
                    Text(L10n.shared.t("清空", "Clear"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Color.white.opacity(0.10))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }

        Group {
            if isCompact {
                VStack(spacing: 5) {
                    HStack(spacing: 6) {
                        sizeControls
                        if activeTool == .arrow || !annotations.isEmpty {
                            Divider().frame(height: 12).opacity(0.35)
                            extraControls
                        }
                    }
                    if activeTool.usesColor {
                        colorControls
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(.ultraThinMaterial)
                .background(Color.black.opacity(0.58))
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6))
            } else {
                HStack(spacing: 6) {
                    sizeControls
                    if activeTool.usesColor {
                        Divider().frame(height: 12).opacity(0.35)
                        colorControls
                    }
                    if activeTool == .arrow || !annotations.isEmpty {
                        Divider().frame(height: 12).opacity(0.35)
                        extraControls
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(.ultraThinMaterial)
                .background(Color.black.opacity(0.50))
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6))
            }
        }
    }

    private func appendAnnotation(_ ann: ImageAnnotation) {
        annotations.append(ann)
        redoStack.removeAll()
    }

    private func performUndo() {
        if pendingTextNormPoint != nil {
            cancelPendingText()
            return
        }
        guard let last = annotations.popLast() else { return }
        redoStack.append(last)
        showToast(L10n.shared.t("已撤销", "Undone"))
    }

    private func performRedo() {
        guard let restored = redoStack.popLast() else { return }
        annotations.append(restored)
        showToast(L10n.shared.t("已重做", "Redone"))
    }

    private func commitPendingText() {
        defer {
            pendingTextNormPoint = nil
            pendingTextInput = ""
            isTextInputFocused = false
        }
        guard let pt = pendingTextNormPoint else { return }
        let trimmed = pendingTextInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        appendAnnotation(
            ImageAnnotation(
                tool: .text,
                start: pt,
                end: pt,
                color: selectedColor,
                strokeSize: selectedStroke,
                text: trimmed
            )
        )
    }

    private func cancelPendingText() {
        pendingTextNormPoint = nil
        pendingTextInput = ""
        isTextInputFocused = false
    }

    private func copyRenderedNow() {
        if pendingTextNormPoint != nil { commitPendingText() }
        let rendered = renderFinalImage()
        onCopyRendered(rendered)
        showToast(
            annotations.isEmpty
                ? L10n.shared.t("已复制原图", "Copied original image")
                : L10n.shared.t("已复制带标注图片", "Copied annotated image")
        )
    }

    private func showToast(_ msg: String) {
        toastText = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            if toastText == msg { toastText = nil }
        }
    }

    private func fittedImageRect(in container: CGSize) -> CGRect {
        guard image.size.width > 0, image.size.height > 0 else { return .zero }
        let scale = min(container.width / image.size.width, container.height / image.size.height)
        let w = round(image.size.width * scale)
        let h = round(image.size.height * scale)
        return CGRect(
            x: floor((container.width - w) / 2),
            y: floor((container.height - h) / 2),
            width: w,
            height: h
        )
    }

    private func normalize(_ pt: CGPoint, in rect: CGRect) -> CGPoint {
        CGPoint(
            x: max(0, min(1, (pt.x - rect.minX) / rect.width)),
            y: max(0, min(1, (pt.y - rect.minY) / rect.height))
        )
    }

    private func drawAnnotation(_ ann: ImageAnnotation, in rect: CGRect, ctx: inout GraphicsContext) {
        let p1 = CGPoint(x: rect.minX + ann.start.x * rect.width, y: rect.minY + ann.start.y * rect.height)
        let p2 = CGPoint(x: rect.minX + ann.end.x * rect.width, y: rect.minY + ann.end.y * rect.height)
        let box = CGRect(x: min(p1.x, p2.x), y: min(p1.y, p2.y), width: abs(p2.x - p1.x), height: abs(p2.y - p1.y))
        // Scale annotation metrics proportionally to image zoom so live preview matches export 1:1
        let displayScale = rect.width / max(image.size.width, 1)
        let strokeW = ann.strokeSize.rawValue * displayScale
        let color = ann.color.swiftUIColor

        switch ann.tool {
        case .none:
            break
        case .rect:
            ctx.stroke(Path(roundedRect: box, cornerRadius: 3.5 * displayScale), with: .color(color), lineWidth: strokeW)
        case .ellipse:
            ctx.stroke(Path(ellipseIn: box), with: .color(color), lineWidth: strokeW)
        case .pen, .highlighter:
            guard ann.points.count >= 2 else { return }
            var path = Path()
            let mapped = ann.points.map { CGPoint(x: rect.minX + $0.x * rect.width, y: rect.minY + $0.y * rect.height) }
            path.move(to: mapped[0])
            for pt in mapped.dropFirst() {
                path.addLine(to: pt)
            }
            let width = ann.tool == .highlighter ? strokeW * 4.2 : strokeW
            let drawColor = ann.tool == .highlighter ? color.opacity(0.38) : color
            ctx.stroke(path, with: .color(drawColor), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        case .mosaic:
            let block: CGFloat = max(4, max(8, ann.strokeSize.rawValue * 3.0) * displayScale)
            var y = box.minY
            var row = 0
            while y < box.maxY {
                var x = box.minX
                var col = 0
                while x < box.maxX {
                    let cell = CGRect(x: x, y: y, width: min(block, box.maxX - x), height: min(block, box.maxY - y))
                    let shade: Double = ((row + col) % 2 == 0) ? 0.22 : 0.38
                    ctx.fill(Path(cell), with: .color(Color(white: shade, opacity: 0.98)))
                    x += block
                    col += 1
                }
                y += block
                row += 1
            }
        case .arrow:
            let dx = p2.x - p1.x
            let dy = p2.y - p1.y
            let len = hypot(dx, dy)
            guard len > 2 else { return }
            switch ann.arrowStyle {
            case .filled:
                let ux = dx / len
                let uy = dy / len
                let px = -uy
                let py = ux
                let headLen = min(len * 0.45, max(14 * displayScale, strokeW * 4.2))
                let headHalfW = headLen * 0.42
                let neckHalfW = strokeW * 0.58
                let tailHalfW = strokeW * 0.24
                let base = CGPoint(x: p2.x - ux * headLen, y: p2.y - uy * headLen)
                let neck = CGPoint(x: p2.x - ux * headLen * 0.80, y: p2.y - uy * headLen * 0.80)
                var poly = Path()
                poly.move(to: CGPoint(x: p1.x + px * tailHalfW, y: p1.y + py * tailHalfW))
                poly.addLine(to: CGPoint(x: neck.x + px * neckHalfW, y: neck.y + py * neckHalfW))
                poly.addLine(to: CGPoint(x: base.x + px * headHalfW, y: base.y + py * headHalfW))
                poly.addLine(to: p2)
                poly.addLine(to: CGPoint(x: base.x - px * headHalfW, y: base.y - py * headHalfW))
                poly.addLine(to: CGPoint(x: neck.x - px * neckHalfW, y: neck.y - py * neckHalfW))
                poly.addLine(to: CGPoint(x: p1.x - px * tailHalfW, y: p1.y - py * tailHalfW))
                poly.closeSubpath()
                ctx.fill(poly, with: .color(color))
            case .open:
                var line = Path()
                line.move(to: p1)
                line.addLine(to: p2)
                ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: strokeW, lineCap: .round))

                let angle = atan2(dy, dx)
                let headLen = max(12 * displayScale, strokeW * 3.6)
                let a1 = angle + .pi * 0.82
                let a2 = angle - .pi * 0.82
                var head = Path()
                head.move(to: p2)
                head.addLine(to: CGPoint(x: p2.x + cos(a1) * headLen, y: p2.y + sin(a1) * headLen))
                head.move(to: p2)
                head.addLine(to: CGPoint(x: p2.x + cos(a2) * headLen, y: p2.y + sin(a2) * headLen))
                ctx.stroke(head, with: .color(color), style: StrokeStyle(lineWidth: strokeW, lineCap: .round))
            }
        case .step:
            let radius = ann.strokeSize.stepRadius * displayScale
            let circleRect = CGRect(x: p1.x - radius, y: p1.y - radius, width: radius * 2, height: radius * 2)
            let circlePath = Path(ellipseIn: circleRect)
            ctx.fill(circlePath, with: .color(color))
            ctx.stroke(circlePath, with: .color(ann.color.isLight ? .black.opacity(0.65) : .white), lineWidth: 1.8 * displayScale)
            let numText = Text("\(ann.stepNumber)")
                .font(.system(size: ann.stepNumber >= 10 ? radius * 0.88 : radius * 1.04, weight: .bold))
                .foregroundColor(ann.color.isLight ? .black : .white)
            ctx.draw(numText, at: p1, anchor: .center)
        case .text:
            guard !ann.text.isEmpty else { return }
            let resolved = ctx.resolve(
                Text(ann.text)
                    .font(.system(size: ann.strokeSize.fontSize * displayScale, weight: .bold))
                    .foregroundColor(color)
            )
            let textSize = resolved.measure(in: CGSize(width: max(rect.width * 0.78, 160 * displayScale), height: 240 * displayScale))
            let pad = 6 * displayScale
            let drawX = min(max(p1.x - textSize.width / 2, rect.minX + pad), max(rect.minX + pad, rect.maxX - textSize.width - pad))
            let drawY = min(max(p1.y - textSize.height / 2, rect.minY + pad), max(rect.minY + pad, rect.maxY - textSize.height - pad))
            let drawRect = CGRect(x: drawX, y: drawY, width: textSize.width, height: textSize.height)
            ctx.drawLayer { layerCtx in
                layerCtx.addFilter(.shadow(color: .black.opacity(0.30), radius: 1.5 * displayScale, x: 0, y: 1.0 * displayScale))
                layerCtx.draw(resolved, in: drawRect)
            }
        }
    }

    private func renderFinalImage() -> NSImage {
        let size = image.size
        guard !annotations.isEmpty, size.width > 0, size.height > 0 else { return image }
        let drawnAnnotations = annotations
        let baseImage = image

        // Preserve full 2x/3x Retina backing resolution when compositing annotations
        let bestRep = baseImage.representations
            .compactMap { $0 as? NSBitmapImageRep }
            .max(by: { $0.pixelsWide < $1.pixelsWide })
        let pxW = max(Int(round(size.width)), bestRep?.pixelsWide ?? Int(round(size.width * 2)))
        let pxH = max(Int(round(size.height)), bestRep?.pixelsHigh ?? Int(round(size.height * 2)))
        let scaleX = CGFloat(pxW) / size.width
        let scaleY = CGFloat(pxH) / size.height

        guard let targetRep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxW,
            pixelsHigh: pxH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return baseImage
        }
        targetRep.size = size

        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: targetRep) {
            NSGraphicsContext.current = ctx
            ctx.cgContext.scaleBy(x: scaleX, y: scaleY)
            baseImage.draw(in: NSRect(origin: .zero, size: size))

            for ann in drawnAnnotations {
                let p1 = NSPoint(x: ann.start.x * size.width, y: (1 - ann.start.y) * size.height)
                let p2 = NSPoint(x: ann.end.x * size.width, y: (1 - ann.end.y) * size.height)
                let box = NSRect(x: min(p1.x, p2.x), y: min(p1.y, p2.y), width: abs(p2.x - p1.x), height: abs(p2.y - p1.y))
                let strokeW = ann.strokeSize.rawValue
                let nsColor = ann.color.nsColor

                switch ann.tool {
                case .none:
                    break
                case .rect:
                    nsColor.setStroke()
                    let path = NSBezierPath(roundedRect: box, xRadius: 3.5, yRadius: 3.5)
                    path.lineWidth = strokeW
                    path.stroke()
                case .ellipse:
                    nsColor.setStroke()
                    let path = NSBezierPath(ovalIn: box)
                    path.lineWidth = strokeW
                    path.stroke()
                case .pen, .highlighter:
                    guard ann.points.count >= 2 else { continue }
                    let path = NSBezierPath()
                    path.lineCapStyle = .round
                    path.lineJoinStyle = .round
                    path.lineWidth = ann.tool == .highlighter ? strokeW * 4.2 : strokeW
                    let first = NSPoint(x: ann.points[0].x * size.width, y: (1 - ann.points[0].y) * size.height)
                    path.move(to: first)
                    for pt in ann.points.dropFirst() {
                        path.line(to: NSPoint(x: pt.x * size.width, y: (1 - pt.y) * size.height))
                    }
                    (ann.tool == .highlighter ? nsColor.withAlphaComponent(0.38) : nsColor).setStroke()
                    path.stroke()
                case .mosaic:
                    let block = max(8.0, strokeW * 3.0)
                    var y = box.minY
                    var row = 0
                    while y < box.maxY {
                        var x = box.minX
                        var col = 0
                        while x < box.maxX {
                            let cell = NSRect(x: x, y: y, width: min(block, box.maxX - x), height: min(block, box.maxY - y))
                            let shade: CGFloat = ((row + col) % 2 == 0) ? 0.22 : 0.38
                            NSColor(calibratedWhite: shade, alpha: 0.98).setFill()
                            cell.fill()
                            x += block
                            col += 1
                        }
                        y += block
                        row += 1
                    }
                case .arrow:
                    let dx = p2.x - p1.x
                    let dy = p2.y - p1.y
                    let len = hypot(dx, dy)
                    guard len > 2 else { continue }
                    switch ann.arrowStyle {
                    case .filled:
                        let ux = dx / len
                        let uy = dy / len
                        let px = -uy
                        let py = ux
                        let headLen = min(len * 0.45, max(14.0, strokeW * 4.2))
                        let headHalfW = headLen * 0.42
                        let neckHalfW = strokeW * 0.58
                        let tailHalfW = strokeW * 0.24
                        let base = NSPoint(x: p2.x - ux * headLen, y: p2.y - uy * headLen)
                        let neck = NSPoint(x: p2.x - ux * headLen * 0.80, y: p2.y - uy * headLen * 0.80)
                        let poly = NSBezierPath()
                        poly.move(to: NSPoint(x: p1.x + px * tailHalfW, y: p1.y + py * tailHalfW))
                        poly.line(to: NSPoint(x: neck.x + px * neckHalfW, y: neck.y + py * neckHalfW))
                        poly.line(to: NSPoint(x: base.x + px * headHalfW, y: base.y + py * headHalfW))
                        poly.line(to: p2)
                        poly.line(to: NSPoint(x: base.x - px * headHalfW, y: base.y - py * headHalfW))
                        poly.line(to: NSPoint(x: neck.x - px * neckHalfW, y: neck.y - py * neckHalfW))
                        poly.line(to: NSPoint(x: p1.x - px * tailHalfW, y: p1.y - py * tailHalfW))
                        poly.close()
                        nsColor.setFill()
                        poly.fill()
                    case .open:
                        nsColor.setStroke()
                        let line = NSBezierPath()
                        line.lineWidth = strokeW
                        line.lineCapStyle = .round
                        line.move(to: p1)
                        line.line(to: p2)
                        let angle = atan2(dy, dx)
                        let headLen = max(12.0, strokeW * 3.6)
                        let a1 = angle + .pi * 0.82
                        let a2 = angle - .pi * 0.82
                        line.move(to: p2)
                        line.line(to: NSPoint(x: p2.x + cos(a1) * headLen, y: p2.y + sin(a1) * headLen))
                        line.move(to: p2)
                        line.line(to: NSPoint(x: p2.x + cos(a2) * headLen, y: p2.y + sin(a2) * headLen))
                        line.stroke()
                    }
                case .step:
                    let radius = ann.strokeSize.stepRadius
                    let circleRect = NSRect(x: p1.x - radius, y: p1.y - radius, width: radius * 2, height: radius * 2)
                    let circle = NSBezierPath(ovalIn: circleRect)
                    nsColor.setFill()
                    circle.fill()
                    (ann.color.isLight ? NSColor.black.withAlphaComponent(0.65) : NSColor.white).setStroke()
                    circle.lineWidth = 1.8
                    circle.stroke()

                    let fontSize = ann.stepNumber >= 10 ? radius * 0.88 : radius * 1.04
                    let paragraph = NSMutableParagraphStyle()
                    paragraph.alignment = .center
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
                        .foregroundColor: ann.color.isLight ? NSColor.black : NSColor.white,
                        .paragraphStyle: paragraph
                    ]
                    let attrStr = NSAttributedString(string: "\(ann.stepNumber)", attributes: attrs)
                    let textBounds = attrStr.boundingRect(with: circleRect.size, options: [.usesLineFragmentOrigin])
                    let drawRect = NSRect(
                        x: circleRect.minX,
                        y: circleRect.midY - textBounds.height / 2,
                        width: circleRect.width,
                        height: textBounds.height
                    )
                    attrStr.draw(in: drawRect)
                case .text:
                    guard !ann.text.isEmpty else { continue }
                    let fontSize = ann.strokeSize.fontSize
                    let shadow = NSShadow()
                    shadow.shadowColor = NSColor.black.withAlphaComponent(0.30)
                    shadow.shadowOffset = NSSize(width: 0, height: -1)
                    shadow.shadowBlurRadius = 1.5
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
                        .foregroundColor: nsColor,
                        .shadow: shadow
                    ]
                    let attrStr = NSAttributedString(string: ann.text, attributes: attrs)
                    let maxTextW = max(size.width * 0.78, 180)
                    let measured = attrStr.boundingRect(
                        with: NSSize(width: maxTextW, height: size.height * 0.5),
                        options: [.usesLineFragmentOrigin, .usesFontLeading]
                    )
                    let textW = ceil(measured.width) + 2
                    let textH = ceil(measured.height) + 2
                    let textX = min(max(p1.x - textW / 2, 6), max(6, size.width - textW - 6))
                    let textY = min(max(p1.y - textH / 2, 6), max(6, size.height - textH - 6))
                    attrStr.draw(in: NSRect(x: textX, y: textY, width: textW, height: textH))
                }
            }
        }
        NSGraphicsContext.restoreGraphicsState()

        let out = NSImage(size: size)
        out.addRepresentation(targetRep)
        return out
    }
}
