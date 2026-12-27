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
        saveConfigs()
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
    case rect = "红框"
    case arrow = "箭头"
    case mosaic = "打码"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .none: return "hand.point.up.left"
        case .rect: return "rectangle"
        case .arrow: return "arrow.up.right"
        case .mosaic: return "checkerboard.rectangle"
        }
    }
}

struct ImageAnnotation: Identifiable {
    let id = UUID()
    let tool: AnnotationTool
    /// Normalized coordinates (0...1) relative to image rect so resizing/exporting stays pixel-accurate
    var start: CGPoint
    var end: CGPoint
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

    override func scrollWheel(with event: NSEvent) {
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

        let newX = current.midX - newW / 2
        let newY = current.midY - newH / 2
        self.setFrame(NSRect(x: newX, y: newY, width: newW, height: newH), display: true)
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
        onCopy: @escaping () -> Void,
        onRequestSave: (() -> Void)? = nil
    ) {
        if let existing = panels[key], existing.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let targetW = min(max(image.size.width + 24, 380), screen.width * 0.65)
        let targetH = min(max(image.size.height + 24, 280), screen.height * 0.68)

        let offset = CGFloat((cascadeIndex % 6) * 34)
        cascadeIndex += 1
        let startX = min(max(screen.midX - targetW / 2 + offset - 60, screen.minX + 20), screen.maxX - targetW - 20)
        let startY = min(max(screen.midY - targetH / 2 - offset + 40, screen.minY + 20), screen.maxY - targetH - 20)

        let rect = NSRect(x: startX, y: startY, width: targetW, height: targetH)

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
            onCopyRendered: { rendered in
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.writeObjects([rendered])
            },
            onSaveRendered: { rendered in
                Self.saveRenderedImageWithPanel(rendered, suggestedTitle: title ?? "标注截图")
            },
            onRequestQuickSaveOriginal: onRequestSave,
            onToggleMovable: { [weak p] movable in
                p?.isMovableByWindowBackground = movable
            },
            onToggleGhostOpacity: { [weak p] isGhost in
                p?.alphaValue = isGhost ? 0.55 : 1.0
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

    private static func saveRenderedImageWithPanel(_ image: NSImage, suggestedTitle: String) {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let pngData = rep.representation(using: .png, properties: [:]) else { return }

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
    let onCopyRendered: (NSImage) -> Void
    let onSaveRendered: (NSImage) -> Void
    let onRequestQuickSaveOriginal: (() -> Void)?
    let onToggleMovable: (Bool) -> Void
    let onToggleGhostOpacity: (Bool) -> Void
    let onClose: () -> Void

    @State private var isHovered: Bool = false
    @State private var isGhostOpacity: Bool = false
    @State private var activeTool: AnnotationTool = .none
    @State private var annotations: [ImageAnnotation] = []
    @State private var draftAnnotation: ImageAnnotation?
    @State private var toastText: String?

    var body: some View {
        ZStack(alignment: .top) {
            Color(NSColor(calibratedWhite: 0.08, alpha: 0.94))

            GeometryReader { geo in
                let fitted = fittedImageRect(in: geo.size)
                ZStack {
                    Image(nsImage: image)
                        .resizable()
                        .frame(width: fitted.width, height: fitted.height)
                        .position(x: fitted.midX, y: fitted.midY)

                    // Annotation overlay
                    Canvas { ctx, _ in
                        let all = annotations + (draftAnnotation.map { [$0] } ?? [])
                        for ann in all {
                            drawAnnotation(ann, in: fitted, ctx: &ctx)
                        }
                    }
                    .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { value in
                            guard activeTool != .none, fitted.width > 1, fitted.height > 1 else { return }
                            let s = normalize(value.startLocation, in: fitted)
                            let e = normalize(value.location, in: fitted)
                            draftAnnotation = ImageAnnotation(tool: activeTool, start: s, end: e)
                        }
                        .onEnded { _ in
                            if let draft = draftAnnotation {
                                annotations.append(draft)
                                draftAnnotation = nil
                            }
                        }
                )
            }

            // Floating hover toolbar (auto-hides when mouse leaves for borderless Snipaste look)
            if isHovered || activeTool != .none {
                HStack(spacing: 6) {
                    Button {
                        onClose()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .buttonStyle(.plain)
                    .help("关闭贴图 (Esc)")

                    Text("\(Int(image.size.width))×\(Int(image.size.height))")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.75))

                    Divider().frame(height: 14).opacity(0.35)

                    // Annotation tools
                    ForEach(AnnotationTool.allCases) { tool in
                        Button {
                            activeTool = (activeTool == tool && tool != .none) ? .none : tool
                            onToggleMovable(activeTool == .none)
                        } label: {
                            Image(systemName: tool.iconName)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(activeTool == tool ? Color.white : .white.opacity(0.75))
                                .frame(width: 24, height: 22)
                                .background(activeTool == tool ? Color.accentColor : Color.white.opacity(0.08))
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help(tool == .none ? "浏览 / 拖动窗口" : "标注：\(tool.rawValue)")
                    }

                    if !annotations.isEmpty {
                        Button {
                            _ = annotations.popLast()
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 11))
                                .foregroundStyle(.white.opacity(0.85))
                                .frame(width: 24, height: 22)
                                .background(Color.white.opacity(0.08))
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help("撤销上一笔标注")
                    }

                    Spacer(minLength: 4)

                    Button {
                        showToast("正在识别文字…")
                        OCRService.recognizeText(from: image) { result in
                            Task { @MainActor in
                                switch result {
                                case .success(let text):
                                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                                    if trimmed.isEmpty {
                                        showToast("未识别到文字")
                                    } else {
                                        let pb = NSPasteboard.general
                                        pb.clearContents()
                                        pb.setString(trimmed, forType: .string)
                                        ClipboardStore.shared.addText(trimmed, silentIfDuplicate: true)
                                        showToast("已识别并复制 \(trimmed.count) 字")
                                    }
                                case .failure:
                                    showToast("识别失败")
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "text.viewfinder")
                            .font(.system(size: 11))
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 22)
                            .background(Color.white.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("识别图片中的文字 (OCR 并复制)")

                    Button {
                        isGhostOpacity.toggle()
                        onToggleGhostOpacity(isGhostOpacity)
                    } label: {
                        Image(systemName: isGhostOpacity ? "circle.lefthalf.filled" : "circle.righthalf.filled")
                            .font(.system(size: 11))
                            .foregroundStyle(isGhostOpacity ? Color.accentColor : .white.opacity(0.8))
                            .frame(width: 24, height: 22)
                            .background(Color.white.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("半透明叠图对比")

                    Button {
                        let rendered = renderFinalImage()
                        onCopyRendered(rendered)
                        showToast(annotations.isEmpty ? "已复制原图" : "已复制带标注图片")
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 11))
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 22)
                            .background(Color.white.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("复制图片（含标注）")

                    Button {
                        if annotations.isEmpty, let quickSave = onRequestQuickSaveOriginal {
                            quickSave()
                        } else {
                            onSaveRendered(renderFinalImage())
                        }
                    } label: {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 11))
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 22)
                            .background(Color.accentColor)
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("重命名保存（含标注）")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial)
                .background(Color.black.opacity(0.45))
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6))
                .padding(.top, 8)
                .padding(.horizontal, 10)
                .transition(.opacity)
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
                .strokeBorder(Color.white.opacity(isHovered ? 0.35 : 0.18), lineWidth: 1)
        )
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.16)) {
                isHovered = hovering
            }
        }
        .background(
            Button("") { onClose() }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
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
        let w = image.size.width * scale
        let h = image.size.height * scale
        return CGRect(x: (container.width - w) / 2, y: (container.height - h) / 2, width: w, height: h)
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

        switch ann.tool {
        case .none:
            break
        case .rect:
            ctx.stroke(Path(roundedRect: box, cornerRadius: 3), with: .color(.red), lineWidth: 2.8)
        case .mosaic:
            let block: CGFloat = 10
            var y = box.minY
            var row = 0
            while y < box.maxY {
                var x = box.minX
                var col = 0
                while x < box.maxX {
                    let cell = CGRect(x: x, y: y, width: min(block, box.maxX - x), height: min(block, box.maxY - y))
                    let shade: Double = ((row + col) % 2 == 0) ? 0.22 : 0.38
                    ctx.fill(Path(cell), with: .color(Color(white: shade, opacity: 0.96)))
                    x += block
                    col += 1
                }
                y += block
                row += 1
            }
        case .arrow:
            var line = Path()
            line.move(to: p1)
            line.addLine(to: p2)
            ctx.stroke(line, with: .color(.red), style: StrokeStyle(lineWidth: 2.8, lineCap: .round))

            let angle = atan2(p2.y - p1.y, p2.x - p1.x)
            let headLen: CGFloat = 13
            let a1 = angle + .pi * 0.82
            let a2 = angle - .pi * 0.82
            var head = Path()
            head.move(to: p2)
            head.addLine(to: CGPoint(x: p2.x + cos(a1) * headLen, y: p2.y + sin(a1) * headLen))
            head.move(to: p2)
            head.addLine(to: CGPoint(x: p2.x + cos(a2) * headLen, y: p2.y + sin(a2) * headLen))
            ctx.stroke(head, with: .color(.red), style: StrokeStyle(lineWidth: 2.8, lineCap: .round))
        }
    }

    private func renderFinalImage() -> NSImage {
        let size = image.size
        guard !annotations.isEmpty, size.width > 0, size.height > 0 else { return image }
        let drawnAnnotations = annotations
        let baseImage = image

        return NSImage(size: size, flipped: false) { rect in
            baseImage.draw(in: rect)

            for ann in drawnAnnotations {
                let p1 = NSPoint(x: ann.start.x * size.width, y: (1 - ann.start.y) * size.height)
                let p2 = NSPoint(x: ann.end.x * size.width, y: (1 - ann.end.y) * size.height)
                let box = NSRect(x: min(p1.x, p2.x), y: min(p1.y, p2.y), width: abs(p2.x - p1.x), height: abs(p2.y - p1.y))
                let strokeW = max(2.5, min(size.width, size.height) * 0.0045)

                switch ann.tool {
                case .none:
                    break
                case .rect:
                    NSColor.systemRed.setStroke()
                    let path = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
                    path.lineWidth = strokeW
                    path.stroke()
                case .mosaic:
                    let block = max(12.0, min(size.width, size.height) * 0.018)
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
                    NSColor.systemRed.setStroke()
                    let line = NSBezierPath()
                    line.lineWidth = strokeW
                    line.lineCapStyle = .round
                    line.move(to: p1)
                    line.line(to: p2)
                    let angle = atan2(p2.y - p1.y, p2.x - p1.x)
                    let headLen = max(14.0, strokeW * 4.5)
                    let a1 = angle + .pi * 0.82
                    let a2 = angle - .pi * 0.82
                    line.move(to: p2)
                    line.line(to: NSPoint(x: p2.x + cos(a1) * headLen, y: p2.y + sin(a1) * headLen))
                    line.move(to: p2)
                    line.line(to: NSPoint(x: p2.x + cos(a2) * headLen, y: p2.y + sin(a2) * headLen))
                    line.stroke()
                }
            }
            return true
        }
    }
}

// MARK: - Floating Pinned Text Note Window (Text Pinning)

@MainActor
final class TextPinWindowController: NSObject, NSWindowDelegate {
    static let shared = TextPinWindowController()
    private var panels: [UUID: NSPanel] = [:]
    private var cascadeIndex: Int = 0

    func show(entry: ClipboardEntry) {
        guard let text = entry.text, !text.isEmpty else { return }
        if let existing = panels[entry.id], existing.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let w: CGFloat = 320
        let h: CGFloat = min(max(CGFloat(text.count / 24) * 20 + 90, 130), 380)
        let offset = CGFloat((cascadeIndex % 6) * 28)
        cascadeIndex += 1
        let rect = NSRect(x: screen.midX - w / 2 + offset, y: screen.midY - h / 2 - offset, width: w, height: h)

        let p = FloatingPinPanel(
            contentRect: rect,
            styleMask: [.borderless, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.appearance = NSAppearance(named: .darkAqua)
        p.isReleasedWhenClosed = false
        p.delegate = self

        let view = PinnedTextNoteView(
            text: text,
            onCopy: { ClipboardStore.shared.copyToSystemClipboard(entry) },
            onClose: { [weak p] in p?.close() }
        )
        let hosting = NSHostingView(rootView: view)
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = 12
        hosting.layer?.masksToBounds = true
        p.contentView = hosting
        panels[entry.id] = p

        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSPanel else { return }
        closing.contentView = nil
        if let pair = panels.first(where: { $0.value === closing }) {
            panels.removeValue(forKey: pair.key)
        }
    }
}

// MARK: - Large Floating Text / JSON Editor Window

@MainActor
final class NoteEditorWindowController: NSObject, NSWindowDelegate {
    static let shared = NoteEditorWindowController()
    private var panels: [UUID: NSPanel] = [:]
    private var cascadeIndex: Int = 0

    func show(noteID: UUID, onRequestSave: @escaping (ScratchNote) -> Void) {
        if let existing = panels[noteID], existing.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let w: CGFloat = min(760, screen.width * 0.65)
        let h: CGFloat = min(560, screen.height * 0.72)
        let offset = CGFloat((cascadeIndex % 5) * 30)
        cascadeIndex += 1
        let rect = NSRect(x: screen.midX - w / 2 + offset, y: screen.midY - h / 2 - offset, width: w, height: h)

        let p = FloatingPinPanel(
            contentRect: rect,
            styleMask: [.borderless, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.minSize = NSSize(width: 440, height: 320)
        p.isMovableByWindowBackground = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.appearance = NSAppearance(named: .darkAqua)
        p.isReleasedWhenClosed = false
        p.delegate = self

        let view = LargeNoteEditorView(
            noteID: noteID,
            onRequestSave: onRequestSave,
            onClose: { [weak p] in p?.close() }
        )
        let hosting = NSHostingView(rootView: view)
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = 14
        hosting.layer?.masksToBounds = true
        p.contentView = hosting
        panels[noteID] = p

        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSPanel else { return }
        closing.contentView = nil
        if let pair = panels.first(where: { $0.value === closing }) {
            panels.removeValue(forKey: pair.key)
        }
    }
}

private struct LargeNoteEditorView: View {
    let noteID: UUID
    let onRequestSave: (ScratchNote) -> Void
    let onClose: () -> Void

    @ObservedObject private var editor = EditorStore.shared
    @ObservedObject private var l10n = L10n.shared
    @State private var findText = ""
    @State private var replaceText = ""
    @State private var showFindBar = false
    @State private var caseSensitive = false
    @State private var activeMatchIndex = 0
    @State private var jumpTrigger = 0

    private var currentNote: ScratchNote? {
        editor.notes.first(where: { $0.id == noteID })
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top bar (Zed One Dark minimal style)
            HStack(spacing: 8) {
                Image(systemName: "doc.text")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))

                if let note = currentNote {
                    TextField(l10n.t("标题", "Title"), text: Binding(
                        get: { note.title },
                        set: { editor.updateTitle(noteID: noteID, newTitle: $0) }
                    ))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                }

                Spacer()

                Button {
                    showFindBar.toggle()
                } label: {
                    Label(l10n.t("查找替换", "Find"), systemImage: "magnifyingglass")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(showFindBar ? Color.white.opacity(0.2) : Color.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .keyboardShortcut("f", modifiers: .command)

                Button {
                    editor.formatJSON(noteID: noteID)
                } label: {
                    Label("JSON", systemImage: "curlybraces")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(Color.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(l10n.t("格式化 JSON", "Pretty-print JSON"))

                Button {
                    editor.minifyJSON(noteID: noteID)
                } label: {
                    Text(l10n.t("压缩", "Minify"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(Color.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    editor.copyNoteContent(noteID: noteID)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 26, height: 24)
                        .background(Color.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(l10n.t("复制全文", "Copy all"))

                if let note = currentNote, note.linkedFileURL != nil {
                    Button {
                        editor.saveBackToLinkedFile(noteID: noteID)
                    } label: {
                        Label(l10n.t("回写", "Write"), systemImage: "arrow.down.doc")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.95))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4.5)
                            .background(Color.green.opacity(0.32))
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help(l10n.t("直接回写原文件：\(note.linkedFilePath ?? "")", "Save back to original file"))
                }

                if let note = currentNote {
                    Button {
                        onRequestSave(note)
                    } label: {
                        Label(l10n.t("保存", "Save"), systemImage: "square.and.arrow.down")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4.5)
                            .background(Color.accentColor)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.07))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(red: 0.14, green: 0.15, blue: 0.19))

            if showFindBar {
                let count = editor.matchCount(in: noteID, query: findText, caseSensitive: caseSensitive)
                HStack(spacing: 6) {
                    TextField(l10n.t("查找内容（回车跳下一个）…", "Find (Enter for next)…"), text: $findText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                        .onChange(of: findText) { _ in
                            activeMatchIndex = 0
                            jumpTrigger += 1
                        }
                        .onSubmit {
                            guard count > 0 else { return }
                            activeMatchIndex = (activeMatchIndex + 1) % count
                            jumpTrigger += 1
                        }

                    Text(findText.isEmpty ? "" : (count > 0 ? "\(((activeMatchIndex % count) + count) % count + 1)/\(count)" : "0/0"))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(count > 0 ? Color.cyan : .secondary)
                        .frame(minWidth: 36)

                    Button {
                        guard count > 0 else { return }
                        activeMatchIndex = (activeMatchIndex - 1 + count) % count
                        jumpTrigger += 1
                    } label: {
                        Image(systemName: "chevron.up")
                    }
                    .controlSize(.small)
                    .disabled(count == 0)
                    .help(l10n.t("上一个匹配", "Previous match"))

                    Button {
                        guard count > 0 else { return }
                        activeMatchIndex = (activeMatchIndex + 1) % count
                        jumpTrigger += 1
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .controlSize(.small)
                    .disabled(count == 0)
                    .help(l10n.t("下一个匹配", "Next match"))

                    TextField(l10n.t("替换为…", "Replace with…"), text: $replaceText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))

                    Button(l10n.t("替换", "Replace")) {
                        editor.replaceFirst(in: noteID, find: findText, replaceWith: replaceText, caseSensitive: caseSensitive)
                    }
                    .controlSize(.small)
                    .disabled(findText.isEmpty)

                    Button(l10n.t("全部替换", "All")) {
                        editor.replaceAll(in: noteID, find: findText, replaceWith: replaceText, caseSensitive: caseSensitive)
                    }
                    .controlSize(.small)
                    .disabled(findText.isEmpty)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.black.opacity(0.25))
            }

            Divider().opacity(0.2)

            ZedCodeEditor(
                text: Binding(
                    get: { editor.bindingForContent(noteID: noteID) },
                    set: { editor.updateContent(noteID: noteID, newContent: $0) }
                ),
                fontSize: 13.0,
                isDark: true,
                searchQuery: showFindBar ? findText : "",
                activeMatchIndex: activeMatchIndex,
                jumpTrigger: jumpTrigger
            )
            .padding(.horizontal, 4)
            .padding(.vertical, 4)

            HStack {
                if let msg = editor.statusMessage {
                    Text(msg)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.purple)
                } else if let note = currentNote {
                    let lines = note.content.isEmpty ? 0 : note.content.components(separatedBy: .newlines).count
                    Text(l10n.t("共 \(note.content.count) 字符 · \(lines) 行 · 实时自动保存", "\(note.content.count) chars · \(lines) lines · Auto-saved"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("Esc \(l10n.t("关闭", "to close"))")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color.white.opacity(0.04))
        }
        .background(Color(red: 0.11, green: 0.12, blue: 0.15))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        )
        .background(
            Button("") { onClose() }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
        )
    }
}

// MARK: - Side-by-Side Dual Note Diff Window

@MainActor
final class DiffWindowController: NSObject, NSWindowDelegate {
    static let shared = DiffWindowController()
    private var panel: NSPanel?

    func show(initialLeftID: UUID? = nil, initialRightID: UUID? = nil) {
        if let existing = panel, existing.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let w: CGFloat = min(1060, screen.width * 0.82)
        let h: CGFloat = min(660, screen.height * 0.78)
        let rect = NSRect(x: screen.midX - w / 2, y: screen.midY - h / 2, width: w, height: h)

        let p = FloatingPinPanel(
            contentRect: rect,
            styleMask: [.borderless, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.minSize = NSSize(width: 640, height: 380)
        p.isMovableByWindowBackground = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.appearance = NSAppearance(named: .darkAqua)
        p.isReleasedWhenClosed = false
        p.delegate = self

        let view = SideBySideDiffView(
            initialLeftID: initialLeftID,
            initialRightID: initialRightID,
            onClose: { [weak p] in p?.close() }
        )
        let hosting = NSHostingView(rootView: view)
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = 14
        hosting.layer?.masksToBounds = true
        p.contentView = hosting
        panel = p

        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if let closing = notification.object as? NSPanel {
            closing.contentView = nil
        }
        panel = nil
    }
}

private struct SideBySideDiffView: View {
    let initialLeftID: UUID?
    let initialRightID: UUID?
    let onClose: () -> Void

    @ObservedObject private var editor = EditorStore.shared
    @ObservedObject private var l10n = L10n.shared
    @State private var leftID: UUID?
    @State private var rightID: UUID?
    @State private var onlyShowChanges = false
    @State private var cachedRows: [SideBySideDiffRow] = []

    private var leftNote: ScratchNote? {
        editor.notes.first(where: { $0.id == leftID }) ?? editor.notes.first
    }

    private var rightNote: ScratchNote? {
        editor.notes.first(where: { $0.id == rightID }) ?? (editor.notes.count > 1 ? editor.notes[1] : editor.notes.first)
    }

    private var diffSignature: String {
        "\(leftNote?.id.uuidString ?? "")|\(leftNote?.updatedAt.timeIntervalSince1970 ?? 0)|\(rightNote?.id.uuidString ?? "")|\(rightNote?.updatedAt.timeIntervalSince1970 ?? 0)"
    }

    private var visibleRows: [SideBySideDiffRow] {
        onlyShowChanges ? cachedRows.filter { $0.kind != .unchanged } : cachedRows
    }

    private func recomputeDiff() {
        cachedRows = TextDiffEngine.computeSideBySide(
            left: leftNote?.content ?? "",
            right: rightNote?.content ?? ""
        )
    }

    var body: some View {
        let rows = cachedRows
        let addedCnt = rows.filter { $0.kind == .added }.count
        let removedCnt = rows.filter { $0.kind == .removed }.count
        let modifiedCnt = rows.filter { $0.kind == .modified }.count

        VStack(spacing: 0) {
            // Header
            HStack(spacing: 10) {
                Image(systemName: "arrow.left.arrow.right.square")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.cyan)
                Text(l10n.t("双草稿差异对比 (Diff)", "Side-by-Side Diff"))
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)

                Spacer()

                Button {
                    if let lid = leftNote?.id { editor.formatJSON(noteID: lid) }
                    if let rid = rightNote?.id, rid != leftNote?.id { editor.formatJSON(noteID: rid) }
                } label: {
                    Label(l10n.t("格式化两侧 JSON", "Format Both JSON"), systemImage: "curlybraces")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(Color.white.opacity(0.09))
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)

                Toggle(l10n.t("仅看差异", "Changes only"), isOn: $onlyShowChanges)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.85))

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.08))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color(red: 0.14, green: 0.15, blue: 0.19))

            // Dual note pickers
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    Text(l10n.t("左侧 (旧):", "Left:"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Picker("Left", selection: Binding(
                        get: { leftNote?.id ?? UUID() },
                        set: { leftID = $0 }
                    )) {
                        ForEach(editor.notes) { n in
                            Text(n.title).tag(n.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 260)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity)

                Rectangle().fill(Color.white.opacity(0.12)).frame(width: 1, height: 18)

                HStack(spacing: 6) {
                    Text(l10n.t("右侧 (新):", "Right:"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Picker("Right", selection: Binding(
                        get: { rightNote?.id ?? UUID() },
                        set: { rightID = $0 }
                    )) {
                        ForEach(editor.notes) { n in
                            Text(n.title).tag(n.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 260)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity)
            }
            .frame(height: 36)
            .background(Color(red: 0.12, green: 0.13, blue: 0.17))

            Divider().opacity(0.2)

            // Diff lines body
            if visibleRows.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 28))
                        .foregroundStyle(.green.opacity(0.8))
                    Text(l10n.t("两份文本内容完全一致", "Both notes are identical"))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visibleRows) { row in
                            diffRowView(row)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }

            // Footer summary
            HStack(spacing: 12) {
                Text("+\(addedCnt) \(l10n.t("新增", "added"))")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.green)
                Text("-\(removedCnt) \(l10n.t("删除", "removed"))")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.red.opacity(0.9))
                Text("~\(modifiedCnt) \(l10n.t("修改", "modified"))")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.orange)
                Spacer()
                Text("Esc \(l10n.t("关闭", "to close"))")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background(Color(red: 0.14, green: 0.15, blue: 0.19))
        }
        .background(Color(red: 0.11, green: 0.12, blue: 0.15))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        )
        .onAppear {
            if leftID == nil { leftID = initialLeftID ?? editor.notes.first?.id }
            if rightID == nil {
                rightID = initialRightID ?? (editor.notes.count > 1 ? editor.notes[1].id : editor.notes.first?.id)
            }
            recomputeDiff()
        }
        .onChange(of: diffSignature) { _ in
            recomputeDiff()
        }
        .background(
            Button("") { onClose() }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
        )
    }

    private func diffRowView(_ row: SideBySideDiffRow) -> some View {
        let leftBg: Color = {
            switch row.kind {
            case .removed, .modified: return Color.red.opacity(0.18)
            case .added: return Color.white.opacity(0.02)
            case .unchanged: return Color.clear
            }
        }()
        let rightBg: Color = {
            switch row.kind {
            case .added, .modified: return Color.green.opacity(0.18)
            case .removed: return Color.white.opacity(0.02)
            case .unchanged: return Color.clear
            }
        }()

        return HStack(spacing: 0) {
            // Left side
            HStack(alignment: .top, spacing: 8) {
                Text(row.leftLineNumber.map(String.init) ?? "")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.32))
                    .frame(width: 34, alignment: .trailing)
                Text(row.kind == .removed || row.kind == .modified ? "-" : " ")
                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.red.opacity(0.85))
                Text(inlineHighlightedText(
                    source: row.leftText,
                    other: row.rightText,
                    isLeft: true,
                    kind: row.kind
                ))
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(leftBg)
            .frame(maxWidth: .infinity)

            Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)

            // Right side
            HStack(alignment: .top, spacing: 8) {
                Text(row.rightLineNumber.map(String.init) ?? "")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.32))
                    .frame(width: 34, alignment: .trailing)
                Text(row.kind == .added || row.kind == .modified ? "+" : " ")
                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.green.opacity(0.9))
                Text(inlineHighlightedText(
                    source: row.rightText,
                    other: row.leftText,
                    isLeft: false,
                    kind: row.kind
                ))
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(rightBg)
            .frame(maxWidth: .infinity)
        }
    }

    private func inlineHighlightedText(
        source: String,
        other: String,
        isLeft: Bool,
        kind: DiffLineKind
    ) -> AttributedString {
        guard !source.isEmpty else { return AttributedString(" ") }

        var attr = AttributedString(source)
        attr.foregroundColor = Color.white.opacity(0.9)

        // Only compute character-level highlight on modified lines of reasonable length
        guard kind == .modified, source.count <= 800, other.count <= 800 else {
            return attr
        }

        let srcChars = Array(source)
        let otherChars = Array(other)
        let diff = isLeft
            ? otherChars.difference(from: srcChars) // removals in srcChars
            : srcChars.difference(from: otherChars) // insertions in srcChars

        var changedIndices = Set<Int>()
        for change in diff {
            switch change {
            case .remove(let offset, _, _) where isLeft:
                changedIndices.insert(offset)
            case .insert(let offset, _, _) where !isLeft:
                changedIndices.insert(offset)
            default:
                break
            }
        }

        guard !changedIndices.isEmpty else { return attr }

        let highlightBg = isLeft ? Color.red.opacity(0.58) : Color.green.opacity(0.55)
        var result = AttributedString()
        var idx = 0
        while idx < srcChars.count {
            let isChanged = changedIndices.contains(idx)
            var end = idx + 1
            while end < srcChars.count && changedIndices.contains(end) == isChanged {
                end += 1
            }
            var segment = AttributedString(String(srcChars[idx..<end]))
            segment.foregroundColor = isChanged ? .white : Color.white.opacity(0.82)
            if isChanged {
                segment.backgroundColor = highlightBg
                segment.font = .system(size: 12, weight: .semibold, design: .monospaced)
            }
            result.append(segment)
            idx = end
        }
        return result
    }
}

private struct PinnedTextNoteView: View {
    let text: String
    let onCopy: () -> Void
    let onClose: () -> Void
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                Text("贴图便签")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                Button {
                    onCopy()
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                } label: {
                    Text(copied ? "已复制" : "复制")
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Color.white.opacity(0.12))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.75))
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.white.opacity(0.06))

            ScrollView {
                Text(text)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.95))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .scrollIndicators(.hidden)
        }
        .background(VisualEffectBlur(material: .hudWindow, blendingMode: .behindWindow))
        .background(Color(red: 0.08, green: 0.10, blue: 0.16).opacity(0.72))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.45), lineWidth: 1)
        )
        .background(
            Button("") { onClose() }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
        )
    }
}

