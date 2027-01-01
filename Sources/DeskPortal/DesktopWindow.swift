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

/// Shared AppKit/CoreGraphics vector renderer used by both the frozen capture overlay and pinned image export.
enum AnnotationCompositor {
    static func draw(_ ann: ImageAnnotation, in rect: NSRect) {
        let size = rect.size
        guard size.width > 0, size.height > 0 else { return }
        let p1 = NSPoint(x: rect.minX + ann.start.x * size.width, y: rect.minY + (1 - ann.start.y) * size.height)
        let p2 = NSPoint(x: rect.minX + ann.end.x * size.width, y: rect.minY + (1 - ann.end.y) * size.height)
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
            guard ann.points.count >= 2 else { return }
            let path = NSBezierPath()
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.lineWidth = ann.tool == .highlighter ? strokeW * 4.2 : strokeW
            let first = NSPoint(
                x: rect.minX + ann.points[0].x * size.width,
                y: rect.minY + (1 - ann.points[0].y) * size.height
            )
            path.move(to: first)
            for pt in ann.points.dropFirst() {
                path.line(to: NSPoint(
                    x: rect.minX + pt.x * size.width,
                    y: rect.minY + (1 - pt.y) * size.height
                ))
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
            guard len > 2 else { return }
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
            guard !ann.text.isEmpty else { return }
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
            let textX = min(max(p1.x - textW / 2, rect.minX + 6), max(rect.minX + 6, rect.maxX - textW - 6))
            let textY = min(max(p1.y - textH / 2, rect.minY + 6), max(rect.minY + 6, rect.maxY - textH - 6))
            attrStr.draw(in: NSRect(x: textX, y: textY, width: textW, height: textH))
        }
    }

    static func composite(annotations: [ImageAnnotation], onto baseImage: NSImage) -> NSImage {
        let size = baseImage.size
        guard !annotations.isEmpty, size.width > 0, size.height > 0 else { return baseImage }

        let bestRep = baseImage.representations
            .compactMap { $0 as? NSBitmapImageRep }
            .max(by: { $0.pixelsWide < $1.pixelsWide })
        let pxW = max(Int(round(size.width)), bestRep?.pixelsWide ?? Int(round(size.width * 2)))
        let pxH = max(Int(round(size.height)), bestRep?.pixelsHigh ?? Int(round(size.height * 2)))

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
            // Setting `targetRep.size = size` on a Retina-backed NSBitmapImageRep already configures
            // the graphics context CTM to (pixelsWide / size.width, pixelsHigh / size.height).
            // Scaling again would double-scale to 4x and crop only the bottom-left quarter!
            baseImage.draw(in: NSRect(origin: .zero, size: size))
            let canvasRect = NSRect(origin: .zero, size: size)
            for ann in annotations {
                draw(ann, in: canvasRect)
            }
        }
        NSGraphicsContext.restoreGraphicsState()

        let out = NSImage(size: size)
        out.addRepresentation(targetRep)
        return out
    }
}

final class FloatingPinPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    override init(
        contentRect: NSRect,
        styleMask style: NSWindow.StyleMask,
        backing backingStoreType: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        self.hidesOnDeactivate = false
    }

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
    var toolbarPanel: NSPanel?
    var onSyncToolbarPosition: (() -> Void)?
    var onUndoAction: (() -> Void)?
    var onRedoAction: (() -> Void)?
    var onCopyImageAction: (() -> Void)?
    var onEscapeAction: (() -> Bool)?

    override init(
        contentRect: NSRect,
        styleMask style: NSWindow.StyleMask,
        backing backingStoreType: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        self.hidesOnDeactivate = false
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(frameRect, display: flag)
        onSyncToolbarPosition?()
    }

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
    private var panels: [String: ZoomableImagePanel] = [:]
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
        p.hidesOnDeactivate = false
        p.delegate = self

        let toolbarPanel = PinToolbarPanel(
            contentRect: NSRect(x: rect.minX, y: rect.minY - 44, width: 560, height: 38),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        toolbarPanel.isOpaque = false
        toolbarPanel.backgroundColor = .clear
        toolbarPanel.hasShadow = true
        toolbarPanel.level = .floating
        toolbarPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        toolbarPanel.appearance = NSAppearance(named: .darkAqua)
        toolbarPanel.isReleasedWhenClosed = false
        toolbarPanel.hidesOnDeactivate = false

        let state = PinAnnotationState(
            image: image,
            title: title ?? "贴图",
            showToolbarInitially: showToolbarInitially,
            onCopyRendered: { rendered in
                let pb = NSPasteboard.general
                pb.clearContents()
                if let pngData = Self.losslessPNGData(from: rendered) {
                    pb.setData(pngData, forType: .png)
                    ClipboardStore.shared.addPNGData(pngData, silentIfDuplicate: true)
                } else {
                    pb.writeObjects([rendered])
                    ClipboardStore.shared.addImage(rendered, silentIfDuplicate: true)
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
            onClose: { [weak p] in
                p?.close()
            }
        )

        let canvasHosting = NSHostingView(rootView: ImagePreviewCanvasView(state: state))
        canvasHosting.wantsLayer = true
        canvasHosting.layer?.cornerRadius = 10
        canvasHosting.layer?.masksToBounds = true
        p.contentView = canvasHosting

        let toolbarHosting = FirstMouseHostingView(rootView: PinFloatingToolbarView(state: state))
        toolbarHosting.sizingOptions = []
        toolbarHosting.wantsLayer = true
        toolbarHosting.layer?.backgroundColor = NSColor.clear.cgColor
        toolbarPanel.contentView = toolbarHosting
        p.toolbarPanel = toolbarPanel

        let syncToolbar: () -> Void = { [weak p, weak toolbarPanel, weak toolbarHosting, weak state] in
            guard let p, let toolbarPanel, let toolbarHosting, let state else { return }

            let hostScreen = p.screen
                ?? NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: p.frame.midX, y: p.frame.midY)) })
                ?? NSScreen.main
            let visible = hostScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let gap: CGFloat = 6
            // Reserve full expanded height (main bar + style bar) so toggling annotation tools never flips above/below
            let reservedHeight: CGFloat = 76
            let canPlaceBelow = (p.frame.minY - reservedHeight - gap) >= (visible.minY + 4)
            let canPlaceAbove = (p.frame.maxY + reservedHeight + gap) <= (visible.maxY - 4)
            let placeAbove = !canPlaceBelow && canPlaceAbove

            if state.isToolbarPlacedAbove != placeAbove {
                state.isToolbarPlacedAbove = placeAbove
            }

            toolbarHosting.layoutSubtreeIfNeeded()
            let measured = state.measuredToolbarSize
            let fallbackW: CGFloat = (!state.annotations.isEmpty || !state.redoStack.isEmpty) ? 560 : 510
            let fallbackH: CGFloat = state.activeTool != .none ? 72 : 38
            let rawW = measured.width > 10 ? measured.width : max(toolbarHosting.fittingSize.width, fallbackW)
            let rawH = measured.height > 10 ? measured.height : max(toolbarHosting.fittingSize.height, fallbackH)
            let bw = min(ceil(rawW) + 2, max(320, visible.width - 16))
            let bh = ceil(max(rawH, 36))

            var bx = round(p.frame.maxX - bw)
            if bx < visible.minX + 8 {
                bx = max(visible.minX + 8, round(p.frame.minX))
            }
            if bx + bw > visible.maxX - 8 {
                bx = max(visible.minX + 8, round(visible.maxX - bw - 8))
            }

            let by: CGFloat
            if canPlaceBelow {
                by = round(p.frame.minY - bh - gap)
            } else if canPlaceAbove {
                by = round(p.frame.maxY + gap)
            } else {
                by = round(visible.minY + 12)
            }

            let targetRect = NSRect(x: bx, y: by, width: bw, height: bh)
            if toolbarPanel.frame != targetRect {
                toolbarPanel.setFrame(targetRect, display: true)
            }

            if state.isToolbarVisible {
                if toolbarPanel.parent !== p {
                    p.addChildWindow(toolbarPanel, ordered: .above)
                }
                toolbarPanel.ignoresMouseEvents = false
                if toolbarPanel.alphaValue < 0.99 {
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0.14
                        toolbarPanel.animator().alphaValue = 1.0
                    }
                }
            } else {
                toolbarPanel.ignoresMouseEvents = true
                if toolbarPanel.alphaValue > 0.01 {
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0.14
                        toolbarPanel.animator().alphaValue = 0.0
                    }
                }
            }
        }

        p.onSyncToolbarPosition = syncToolbar
        state.onToolbarStateChanged = {
            DispatchQueue.main.async {
                syncToolbar()
            }
        }
        p.onUndoAction = { [weak state] in state?.performUndo() }
        p.onRedoAction = { [weak state] in state?.performRedo() }
        p.onCopyImageAction = { [weak state] in state?.copyRenderedNow() }
        p.onEscapeAction = { [weak state] in
            guard let state else { return false }
            if state.pendingTextNormPoint != nil {
                state.cancelPendingText()
                return true
            }
            return false
        }

        panels[key] = p

        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
        toolbarPanel.alphaValue = state.isToolbarVisible ? 1.0 : 0.0
        toolbarPanel.ignoresMouseEvents = !state.isToolbarVisible
        p.addChildWindow(toolbarPanel, ordered: .above)
        syncToolbar()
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

    func windowDidMove(_ notification: Notification) {
        if let panel = notification.object as? ZoomableImagePanel {
            panel.onSyncToolbarPosition?()
        }
    }

    func windowDidResize(_ notification: Notification) {
        if let panel = notification.object as? ZoomableImagePanel {
            panel.onSyncToolbarPosition?()
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? ZoomableImagePanel else { return }
        if let tb = closing.toolbarPanel {
            closing.removeChildWindow(tb)
            tb.contentView = nil
            tb.close()
            closing.toolbarPanel = nil
        }
        closing.onSyncToolbarPosition = nil
        closing.contentView = nil
        if let pair = panels.first(where: { $0.value === closing }) {
            panels.removeValue(forKey: pair.key)
        }
    }
}

private final class PinToolbarPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
private final class PinAnnotationState: ObservableObject {
    let image: NSImage
    let title: String
    let onCopyRendered: (NSImage) -> Void
    let onSaveRendered: (NSImage) -> Void
    let onRequestQuickSaveOriginal: (() -> Void)?
    let onToggleMovable: (Bool) -> Void
    let onTogglePinnedLock: (Bool) -> Void
    let onToggleGhostOpacity: (Bool) -> Void
    let onClose: () -> Void
    var onToolbarStateChanged: (() -> Void)?

    @Published var isImageHovered: Bool = false
    @Published var isToolbarHovered: Bool = false
    @Published var showInitialBar: Bool
    @Published var isToolbarVisible: Bool
    @Published var isToolbarPlacedAbove: Bool = false
    @Published var isPinnedLocked: Bool = false
    @Published var isGhostOpacity: Bool = false
    @Published var activeTool: AnnotationTool = .none
    @Published var selectedColor: AnnotationColor = AnnotationColor.palette[0]
    @Published var selectedStroke: AnnotationStrokeSize = .medium
    @Published var selectedArrowStyle: ArrowStyle = .filled
    @Published var annotations: [ImageAnnotation] = []
    @Published var redoStack: [ImageAnnotation] = []
    @Published var draftAnnotation: ImageAnnotation?
    @Published var pendingTextNormPoint: CGPoint?
    @Published var pendingTextInput: String = ""
    @Published var toastText: String?

    private var hideWorkItem: DispatchWorkItem?
    var measuredToolbarSize: CGSize = .zero

    func updateMeasuredToolbarSize(_ size: CGSize) {
        guard size.width > 10, size.height > 10 else { return }
        if abs(measuredToolbarSize.width - size.width) > 0.5 || abs(measuredToolbarSize.height - size.height) > 0.5 {
            measuredToolbarSize = size
            onToolbarStateChanged?()
        }
    }

    var nextStepNumber: Int {
        let maxStep = annotations.compactMap { $0.tool == .step ? $0.stepNumber : nil }.max() ?? 0
        return maxStep + 1
    }

    init(
        image: NSImage,
        title: String,
        showToolbarInitially: Bool,
        onCopyRendered: @escaping (NSImage) -> Void,
        onSaveRendered: @escaping (NSImage) -> Void,
        onRequestQuickSaveOriginal: (() -> Void)?,
        onToggleMovable: @escaping (Bool) -> Void,
        onTogglePinnedLock: @escaping (Bool) -> Void,
        onToggleGhostOpacity: @escaping (Bool) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.image = image
        self.title = title
        self.showInitialBar = showToolbarInitially
        self.isToolbarVisible = showToolbarInitially
        self.onCopyRendered = onCopyRendered
        self.onSaveRendered = onSaveRendered
        self.onRequestQuickSaveOriginal = onRequestQuickSaveOriginal
        self.onToggleMovable = onToggleMovable
        self.onTogglePinnedLock = onTogglePinnedLock
        self.onToggleGhostOpacity = onToggleGhostOpacity
        self.onClose = onClose
    }

    private var shouldKeepToolbarVisible: Bool {
        isImageHovered || isToolbarHovered || showInitialBar || activeTool != .none || pendingTextNormPoint != nil
    }

    func setImageHovered(_ hovering: Bool) {
        isImageHovered = hovering
        if !hovering && !isToolbarHovered {
            showInitialBar = false
        }
        refreshToolbarVisibility()
    }

    func setToolbarHovered(_ hovering: Bool) {
        isToolbarHovered = hovering
        if !hovering && !isImageHovered {
            showInitialBar = false
        }
        refreshToolbarVisibility()
    }

    func refreshToolbarVisibility() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        if shouldKeepToolbarVisible {
            if !isToolbarVisible {
                isToolbarVisible = true
            }
            onToolbarStateChanged?()
        } else {
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.shouldKeepToolbarVisible else { return }
                self.isToolbarVisible = false
                self.onToolbarStateChanged?()
            }
            hideWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.24, execute: work)
        }
    }

    func selectTool(_ tool: AnnotationTool) {
        let nextTool: AnnotationTool = (activeTool == tool && tool != .none) ? .none : tool
        if pendingTextNormPoint != nil && nextTool != .text {
            commitPendingText()
        }
        activeTool = nextTool
        onToggleMovable(activeTool == .none)
        refreshToolbarVisibility()
    }

    func togglePinnedLock() {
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
        refreshToolbarVisibility()
    }

    func toggleGhostOpacity() {
        isGhostOpacity.toggle()
        onToggleGhostOpacity(isGhostOpacity)
    }

    func runOCR() {
        showToast(L10n.shared.t("正在识别文字…", "Recognizing text…"))
        OCRService.recognizeText(from: image) { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                switch result {
                case .success(let text):
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        self.showToast(L10n.shared.t("未识别到文字", "No text detected"))
                    } else {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(trimmed, forType: .string)
                        ClipboardStore.shared.addText(trimmed, silentIfDuplicate: true)
                        self.showToast(L10n.shared.t("已识别并复制 \(trimmed.count) 字", "Copied \(trimmed.count) chars"))
                    }
                case .failure:
                    self.showToast(L10n.shared.t("识别失败", "OCR failed"))
                }
            }
        }
    }

    func saveRenderedNow() {
        if pendingTextNormPoint != nil { commitPendingText() }
        if annotations.isEmpty, let quickSave = onRequestQuickSaveOriginal {
            quickSave()
        } else {
            onSaveRendered(renderFinalImage())
        }
    }

    func appendAnnotation(_ ann: ImageAnnotation) {
        annotations.append(ann)
        redoStack.removeAll()
        onToolbarStateChanged?()
    }

    func performUndo() {
        if pendingTextNormPoint != nil {
            cancelPendingText()
            return
        }
        guard let last = annotations.popLast() else { return }
        redoStack.append(last)
        showToast(L10n.shared.t("已撤销", "Undone"))
        onToolbarStateChanged?()
    }

    func performRedo() {
        guard let restored = redoStack.popLast() else { return }
        annotations.append(restored)
        showToast(L10n.shared.t("已重做", "Redone"))
        onToolbarStateChanged?()
    }

    func clearAnnotations() {
        annotations.removeAll()
        redoStack.removeAll()
        showToast(L10n.shared.t("已清空标注", "Annotations cleared"))
        onToolbarStateChanged?()
    }

    func commitPendingText() {
        defer {
            pendingTextNormPoint = nil
            pendingTextInput = ""
            refreshToolbarVisibility()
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

    func cancelPendingText() {
        pendingTextNormPoint = nil
        pendingTextInput = ""
        refreshToolbarVisibility()
    }

    func copyRenderedNow() {
        if pendingTextNormPoint != nil { commitPendingText() }
        let rendered = renderFinalImage()
        onCopyRendered(rendered)
        showToast(
            annotations.isEmpty
                ? L10n.shared.t("已复制原图", "Copied original image")
                : L10n.shared.t("已复制带标注图片", "Copied annotated image")
        )
    }

    func showToast(_ msg: String) {
        toastText = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            if self?.toastText == msg { self?.toastText = nil }
        }
    }

    func renderFinalImage() -> NSImage {
        AnnotationCompositor.composite(annotations: annotations, onto: image)
    }
}

private struct ImagePreviewCanvasView: View {
    @ObservedObject var state: PinAnnotationState
    @FocusState private var isTextInputFocused: Bool

    var body: some View {
        ZStack(alignment: .top) {
            Color(NSColor(calibratedWhite: 0.08, alpha: 0.94))

            GeometryReader { geo in
                let fitted = fittedImageRect(in: geo.size)
                ZStack(alignment: .topLeading) {
                    Image(nsImage: state.image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: fitted.width, height: fitted.height)
                        .offset(x: fitted.minX, y: fitted.minY)

                    // Annotation overlay
                    Canvas { ctx, _ in
                        let all = state.annotations + (state.draftAnnotation.map { [$0] } ?? [])
                        for ann in all {
                            drawAnnotation(ann, in: fitted, ctx: &ctx)
                        }
                    }
                    .allowsHitTesting(false)

                    // Inline floating text annotation input
                    if let normPt = state.pendingTextNormPoint, fitted.width > 1, fitted.height > 1 {
                        let px = fitted.minX + normPt.x * fitted.width
                        let py = fitted.minY + normPt.y * fitted.height
                        let clampedX = min(max(px, 90), max(90, geo.size.width - 90))
                        let clampedY = min(max(py, 24), max(24, geo.size.height - 24))

                        HStack(spacing: 5) {
                            TextField(L10n.shared.t("输入批注，回车确认…", "Type note, press Enter…"), text: $state.pendingTextInput)
                                .textFieldStyle(.plain)
                                .font(.system(size: state.selectedStroke.fontSize, weight: .bold))
                                .foregroundStyle(state.selectedColor.swiftUIColor)
                                .frame(minWidth: 130, maxWidth: 260)
                                .focused($isTextInputFocused)
                                .onSubmit {
                                    state.commitPendingText()
                                }

                            Button {
                                state.commitPendingText()
                            } label: {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(state.selectedColor.swiftUIColor)
                            }
                            .buttonStyle(.plain)

                            Button {
                                state.cancelPendingText()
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
                                .stroke(state.selectedColor.swiftUIColor.opacity(0.75), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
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
                            guard state.activeTool != .none, state.pendingTextNormPoint == nil, fitted.width > 1, fitted.height > 1 else { return }
                            switch state.activeTool {
                            case .rect, .ellipse, .arrow, .mosaic:
                                let dx = value.location.x - value.startLocation.x
                                let dy = value.location.y - value.startLocation.y
                                guard hypot(dx, dy) >= 2 else { return }
                                let s = normalize(value.startLocation, in: fitted)
                                let e = normalize(value.location, in: fitted)
                                state.draftAnnotation = ImageAnnotation(
                                    tool: state.activeTool,
                                    start: s,
                                    end: e,
                                    color: state.selectedColor,
                                    strokeSize: state.selectedStroke,
                                    arrowStyle: state.selectedArrowStyle
                                )
                            case .pen, .highlighter:
                                let pt = normalize(value.location, in: fitted)
                                if var existing = state.draftAnnotation, existing.tool == state.activeTool {
                                    if let last = existing.points.last {
                                        let dist = hypot((pt.x - last.x) * fitted.width, (pt.y - last.y) * fitted.height)
                                        if dist >= 1.5 {
                                            existing.points.append(pt)
                                            existing.end = pt
                                            state.draftAnnotation = existing
                                        }
                                    } else {
                                        existing.points.append(pt)
                                        state.draftAnnotation = existing
                                    }
                                } else {
                                    let s = normalize(value.startLocation, in: fitted)
                                    state.draftAnnotation = ImageAnnotation(
                                        tool: state.activeTool,
                                        start: s,
                                        end: pt,
                                        points: [s, pt],
                                        color: state.selectedColor,
                                        strokeSize: state.selectedStroke
                                    )
                                }
                            case .step, .text, .none:
                                break
                            }
                        }
                        .onEnded { value in
                            guard state.activeTool != .none, fitted.width > 1, fitted.height > 1 else { return }
                            if state.pendingTextNormPoint != nil && state.activeTool != .text {
                                return
                            }
                            switch state.activeTool {
                            case .rect, .ellipse, .arrow, .mosaic, .pen, .highlighter:
                                if let draft = state.draftAnnotation {
                                    state.appendAnnotation(draft)
                                    state.draftAnnotation = nil
                                }
                            case .step:
                                guard fitted.contains(value.location) else { return }
                                let pt = normalize(value.location, in: fitted)
                                let ann = ImageAnnotation(
                                    tool: .step,
                                    start: pt,
                                    end: pt,
                                    color: state.selectedColor,
                                    strokeSize: state.selectedStroke,
                                    stepNumber: state.nextStepNumber
                                )
                                state.appendAnnotation(ann)
                            case .text:
                                guard fitted.contains(value.location) else { return }
                                if !state.pendingTextInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    state.commitPendingText()
                                }
                                state.pendingTextNormPoint = normalize(value.location, in: fitted)
                                state.pendingTextInput = ""
                                state.refreshToolbarVisibility()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                                    isTextInputFocused = true
                                }
                            case .none:
                                break
                            }
                        }
                )
            }

            if let toast = state.toastText {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.75))
                        .clipShape(Capsule())
                        .padding(.bottom, 10)
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    state.isPinnedLocked
                        ? Color.orange.opacity(state.isImageHovered ? 0.75 : 0.45)
                        : Color.white.opacity(state.isImageHovered ? 0.35 : 0.18),
                    lineWidth: state.isPinnedLocked ? 1.4 : 1
                )
        )
        .onHover { hovering in
            state.setImageHovered(hovering)
        }
    }

    private func fittedImageRect(in container: CGSize) -> CGRect {
        guard state.image.size.width > 0, state.image.size.height > 0 else { return .zero }
        let scale = min(container.width / state.image.size.width, container.height / state.image.size.height)
        let w = round(state.image.size.width * scale)
        let h = round(state.image.size.height * scale)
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
        let displayScale = rect.width / max(state.image.size.width, 1)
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
}

/// Detached single-row Snipaste-style toolbar floating outside the pinned image (never wraps or obscures image content).
private struct PinFloatingToolbarView: View {
    @ObservedObject var state: PinAnnotationState

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            if state.isToolbarPlacedAbove && state.activeTool != .none {
                styleBarCapsule
            }

            mainBarCapsule

            if !state.isToolbarPlacedAbove && state.activeTool != .none {
                styleBarCapsule
            }
        }
        .padding(2)
        .fixedSize()
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear {
                        state.updateMeasuredToolbarSize(proxy.size)
                    }
                    .onChange(of: proxy.size) { newSize in
                        state.updateMeasuredToolbarSize(newSize)
                    }
            }
        )
        .onHover { hovering in
            state.setToolbarHovered(hovering)
        }
    }

    private var mainBarCapsule: some View {
        HStack(spacing: 4) {
                Button {
                    state.onClose()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .buttonStyle(.plain)
                .help(L10n.shared.t("关闭贴图 (Esc)", "Close Pin (Esc)"))

                Text("\(Int(state.image.size.width))×\(Int(state.image.size.height))")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)

                Divider().frame(height: 14).opacity(0.35)

                ForEach(AnnotationTool.allCases) { tool in
                    Button {
                        state.selectTool(tool)
                    } label: {
                        Image(systemName: tool.iconName)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(state.activeTool == tool ? Color.white : .white.opacity(0.78))
                            .frame(width: 23, height: 22)
                            .background(state.activeTool == tool ? Color.accentColor : Color.white.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help(tool.localizedLabel)
                }

                if !state.annotations.isEmpty || !state.redoStack.isEmpty {
                    Divider().frame(height: 14).opacity(0.35)

                    Button {
                        state.performUndo()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 11))
                            .foregroundStyle(state.annotations.isEmpty ? .white.opacity(0.32) : .white.opacity(0.9))
                            .frame(width: 22, height: 22)
                            .background(Color.white.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(state.annotations.isEmpty)
                    .help(L10n.shared.t("撤销标注 (⌘Z)", "Undo Annotation (⌘Z)"))

                    if !state.redoStack.isEmpty {
                        Button {
                            state.performRedo()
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

                Divider().frame(height: 14).opacity(0.35)

                Button {
                    state.runOCR()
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
                    state.togglePinnedLock()
                } label: {
                    Image(systemName: state.isPinnedLocked ? "pin.fill" : "pin")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(state.isPinnedLocked ? Color.white : .white.opacity(0.82))
                        .frame(width: 23, height: 22)
                        .background(state.isPinnedLocked ? Color.orange : Color.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(state.isPinnedLocked
                      ? L10n.shared.t("已固定到屏幕（点击解锁拖动/缩放）", "Pinned (Click to unlock drag/zoom)")
                      : L10n.shared.t("固定贴图到屏幕（防误拖、防缩放、防 Esc 误关）", "Pin Image (Lock position, zoom & Esc)"))

                Button {
                    state.toggleGhostOpacity()
                } label: {
                    Image(systemName: state.isGhostOpacity ? "circle.lefthalf.filled" : "circle.righthalf.filled")
                        .font(.system(size: 11))
                        .foregroundStyle(state.isGhostOpacity ? Color.accentColor : .white.opacity(0.8))
                        .frame(width: 23, height: 22)
                        .background(Color.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(L10n.shared.t("半透明叠图对比", "Ghost Opacity Overlay"))

                Button {
                    state.saveRenderedNow()
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 11))
                        .foregroundStyle(.white)
                        .frame(width: 23, height: 22)
                        .background(Color.white.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(L10n.shared.t("重命名保存（含标注）", "Save Image with Annotations"))

                Button {
                    state.copyRenderedNow()
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 22)
                        .background(Color.accentColor)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(L10n.shared.t("复制图片（含标注 ⌘C）", "Copy Image with Annotations (⌘C)"))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(.ultraThinMaterial)
            .background(Color.black.opacity(0.58))
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6))
    }

    private var styleBarCapsule: some View {
        HStack(spacing: 6) {
                    HStack(spacing: 5) {
                        ForEach(AnnotationStrokeSize.allCases) { sz in
                            Button {
                                state.selectedStroke = sz
                            } label: {
                                Circle()
                                    .fill(state.selectedStroke == sz ? Color.white : Color.white.opacity(0.45))
                                    .frame(width: sz.dotDiameter, height: sz.dotDiameter)
                                    .frame(width: 18, height: 18)
                                    .background(state.selectedStroke == sz ? Color.accentColor.opacity(0.7) : Color.clear)
                                    .clipShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .help(L10n.shared.t("粗细 / 字号", "Stroke / Font Size"))
                        }
                    }

                    if state.activeTool.usesColor {
                        Divider().frame(height: 12).opacity(0.35)
                        HStack(spacing: 5) {
                            ForEach(AnnotationColor.palette) { c in
                                Button {
                                    state.selectedColor = c
                                } label: {
                                    Circle()
                                        .fill(c.swiftUIColor)
                                        .frame(width: 13, height: 13)
                                        .overlay(
                                            Circle()
                                                .strokeBorder(
                                                    state.selectedColor == c ? Color.white : Color.white.opacity(0.3),
                                                    lineWidth: state.selectedColor == c ? 2.0 : 0.7
                                                )
                                        )
                                        .scaleEffect(state.selectedColor == c ? 1.15 : 1.0)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if state.activeTool == .arrow || !state.annotations.isEmpty {
                        Divider().frame(height: 12).opacity(0.35)
                        HStack(spacing: 5) {
                            if state.activeTool == .arrow {
                                ForEach(ArrowStyle.allCases) { style in
                                    Button {
                                        state.selectedArrowStyle = style
                                    } label: {
                                        Text(style.localizedName)
                                            .font(.system(size: 10, weight: .medium))
                                            .foregroundStyle(state.selectedArrowStyle == style ? .white : .white.opacity(0.65))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2.5)
                                            .background(state.selectedArrowStyle == style ? Color.accentColor : Color.white.opacity(0.08))
                                            .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            if !state.annotations.isEmpty {
                                Button {
                                    state.clearAnnotations()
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
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(.ultraThinMaterial)
                .background(Color.black.opacity(0.58))
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6))
    }
}
