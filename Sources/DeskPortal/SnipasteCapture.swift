import Foundation
import AppKit
import SwiftUI
import QuartzCore
import ScreenCaptureKit

struct CapturedScreenImage {
    let image: NSImage
    let pngData: Data?
    let screenRect: NSRect
}

// MARK: - Direct Screen Frame Capture (Zero Clipboard Race, Full 2x Retina)

@MainActor
enum DirectScreenCapturer {
    /// Wraps a Retina `CGImage` into an `NSImage` + lossless PNG `Data` without ever downsampling to 1x.
    static func makeRetinaResult(from cgImage: CGImage, screenRect: NSRect) -> CapturedScreenImage {
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = screenRect.size
        let img = NSImage(size: screenRect.size)
        img.addRepresentation(rep)
        let pngData = rep.representation(using: .png, properties: [:])
        return CapturedScreenImage(image: img, pngData: pngData, screenRect: screenRect)
    }

    /// Captures the full display matching `screen` into a crisp Retina `CGImage`.
    static func captureDisplay(for screen: NSScreen) async -> CGImage? {
        if #available(macOS 14.0, *) {
            if let cg = await captureViaScreenCaptureKit(screen: screen, cropRectInScreenPoints: nil) {
                return cg
            }
        }
        return await captureViaTempFile(cocoaRect: screen.frame)
    }

    /// Captures a specific Cocoa-coordinate global rect directly into a full-Retina `CapturedScreenImage`.
    static func captureRegion(cocoaRect: NSRect) async -> CapturedScreenImage? {
        guard cocoaRect.width >= 4, cocoaRect.height >= 4 else { return nil }

        if #available(macOS 14.0, *) {
            // Only use single-display ScreenCaptureKit when the entire selection stays inside one display;
            // cross-monitor selections fall back to captureViaTempFile which supports multi-display rects.
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(cocoaRect) }) {
                let localInScreen = NSRect(
                    x: cocoaRect.minX - screen.frame.minX,
                    y: cocoaRect.minY - screen.frame.minY,
                    width: cocoaRect.width,
                    height: cocoaRect.height
                )
                if let cg = await captureViaScreenCaptureKit(screen: screen, cropRectInScreenPoints: localInScreen) {
                    return makeRetinaResult(from: cg, screenRect: cocoaRect)
                }
            }
        }

        if let cg = await captureViaTempFile(cocoaRect: cocoaRect) {
            return makeRetinaResult(from: cg, screenRect: cocoaRect)
        }
        return nil
    }

    @available(macOS 14.0, *)
    private static func captureViaScreenCaptureKit(
        screen: NSScreen,
        cropRectInScreenPoints: NSRect?
    ) async -> CGImage? {
        guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
            return nil
        }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else {
                return nil
            }
            let filter = SCContentFilter(display: scDisplay, excludingWindows: [])
            let config = SCStreamConfiguration()
            let scale = screen.backingScaleFactor
            config.showsCursor = false
            config.scalesToFit = true
            config.captureResolution = .best
            config.pixelFormat = kCVPixelFormatType_32BGRA

            if let local = cropRectInScreenPoints {
                let clampedX = max(0, min(screen.frame.width - 1, local.minX))
                let clampedW = max(1, min(screen.frame.width - clampedX, local.width))
                let topY = max(0, min(screen.frame.height - 1, screen.frame.height - local.maxY))
                let clampedH = max(1, min(screen.frame.height - topY, local.height))
                config.sourceRect = CGRect(x: clampedX, y: topY, width: clampedW, height: clampedH)
                config.width = max(1, Int(round(clampedW * scale)))
                config.height = max(1, Int(round(clampedH * scale)))
            } else {
                config.sourceRect = CGRect(x: 0, y: 0, width: scDisplay.width, height: scDisplay.height)
                config.width = max(1, Int(round(screen.frame.width * scale)))
                config.height = max(1, Int(round(screen.frame.height * scale)))
            }

            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            return nil
        }
    }

    private static func captureViaTempFile(cocoaRect: NSRect) async -> CGImage? {
        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.main?.frame.height
            ?? 900
        let cgX = Int(round(cocoaRect.minX))
        let cgY = Int(round(primaryHeight - cocoaRect.maxY))
        let cgW = max(1, Int(round(cocoaRect.width)))
        let cgH = max(1, Int(round(cocoaRect.height)))

        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("deskportal_cap_\(UUID().uuidString).png")

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                defer { try? FileManager.default.removeItem(at: tmpURL) }
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                process.arguments = ["-x", "-t", "png", "-R", "\(cgX),\(cgY),\(cgW),\(cgH)", tmpURL.path]
                do {
                    try process.run()
                    process.waitUntilExit()
                } catch {
                    continuation.resume(returning: nil)
                    return
                }
                guard process.terminationStatus == 0,
                      let data = try? Data(contentsOf: tmpURL),
                      let rep = NSBitmapImageRep(data: data),
                      let cg = rep.cgImage else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: cg)
            }
        }
    }
}

// MARK: - Snipaste-Style Frozen-Screen Interactive Capture Overlay

private final class SnipasteOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    var onUndoAction: (() -> Void)?
    var onRedoAction: (() -> Void)?
    var onCopyAction: (() -> Void)?
    var onSaveAction: (() -> Void)?

    private var isEditingText: Bool {
        firstResponder is NSTextView
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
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
                    onCopyAction?()
                    return true
                }
                if flags == .command && key == "s" {
                    onSaveAction?()
                    return true
                }
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

private enum SelectionHandle: CaseIterable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left, move
}

private struct OverlayAnnotation {
    let tool: AnnotationTool
    /// Coordinates in `SnipasteOverlayView` bounds (Cocoa bottom-left origin)
    var start: NSPoint
    var end: NSPoint
    var points: [NSPoint] = []
    var color: AnnotationColor
    var strokeSize: AnnotationStrokeSize
    var arrowStyle: ArrowStyle = .filled
    var text: String = ""
    var stepNumber: Int = 0

    func toImageAnnotation(in rect: NSRect) -> ImageAnnotation {
        func norm(_ pt: NSPoint) -> CGPoint {
            CGPoint(
                x: (pt.x - rect.minX) / max(rect.width, 1),
                y: 1.0 - (pt.y - rect.minY) / max(rect.height, 1)
            )
        }
        return ImageAnnotation(
            tool: tool,
            start: norm(start),
            end: norm(end),
            points: points.map(norm),
            color: color,
            strokeSize: strokeSize,
            arrowStyle: arrowStyle,
            text: text,
            stepNumber: stepNumber
        )
    }
}

private final class CaptureAnnotationCanvasView: NSView {
    var selectionRect: NSRect = .zero
    var annotations: [OverlayAnnotation] = []
    var draftAnnotation: OverlayAnnotation?

    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard selectionRect.width > 1, selectionRect.height > 1 else { return }
        guard !annotations.isEmpty || draftAnnotation != nil else { return }
        guard let ctx = NSGraphicsContext.current else { return }
        ctx.saveGraphicsState()
        NSBezierPath(rect: selectionRect).addClip()
        for ann in annotations {
            AnnotationCompositor.draw(ann.toImageAnnotation(in: selectionRect), in: selectionRect)
        }
        if let draft = draftAnnotation {
            AnnotationCompositor.draw(draft.toImageAnnotation(in: selectionRect), in: selectionRect)
        }
        ctx.restoreGraphicsState()
    }
}

private final class SnipasteOverlayView: NSView, NSTextFieldDelegate {
    let frozenImage: CGImage
    let screenFrame: NSRect
    let screenScale: CGFloat

    var onPin: ((CapturedScreenImage) -> Void)?
    var onCopy: ((CapturedScreenImage) -> Void)?
    var onOCR: ((CapturedScreenImage) -> Void)?
    var onSave: ((CapturedScreenImage) -> Void)?
    var onCancel: (() -> Void)?

    // GPU-accelerated layers (zero full-screen CPU redraws -> silky 120fps)
    private let bgLayer = CALayer()
    private let dimLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let handlesLayer = CAShapeLayer()
    private let crosshairLayer = CAShapeLayer()
    private let annotationCanvas = CaptureAnnotationCanvasView()

    private let sizeBadge: NSTextField = {
        let tf = NSTextField(labelWithString: "")
        tf.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        tf.textColor = .white
        tf.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 0.86)
        tf.drawsBackground = true
        tf.alignment = .center
        tf.wantsLayer = true
        tf.layer?.cornerRadius = 5
        tf.layer?.masksToBounds = true
        tf.isHidden = true
        return tf
    }()

    private let hintBadge: NSTextField = {
        let tf = NSTextField(labelWithString: "")
        tf.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        tf.textColor = .white
        tf.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 0.82)
        tf.drawsBackground = true
        tf.alignment = .center
        tf.wantsLayer = true
        tf.layer?.cornerRadius = 7
        tf.layer?.masksToBounds = true
        return tf
    }()

    private let actionBarContainer = CaptureActionBarView()
    private let toolbarState = CaptureToolbarState()
    private var toolbarHosting: NSHostingView<CaptureOverlayToolbarView>?

    private var selectionRect: NSRect = .zero
    private var isCreatingSelection: Bool = false
    private var activeHandle: SelectionHandle?
    private var dragOriginPoint: NSPoint = .zero
    private var dragOriginRect: NSRect = .zero
    private var trackingAreaRef: NSTrackingArea?

    // Live in-overlay annotation state
    private var annotations: [OverlayAnnotation] = []
    private var redoStack: [OverlayAnnotation] = []
    private var draftAnnotation: OverlayAnnotation?
    private var isDrawingAnnotation: Bool = false
    private var drawStartPoint: NSPoint = .zero
    private var inlineTextField: NSTextField?
    private var inlineTextAnchor: NSPoint?

    private var nextStepNumber: Int {
        (annotations.compactMap { $0.tool == .step ? $0.stepNumber : nil }.max() ?? 0) + 1
    }

    init(frame: NSRect, screenFrame: NSRect, frozenImage: CGImage, screenScale: CGFloat) {
        self.screenFrame = screenFrame
        self.frozenImage = frozenImage
        self.screenScale = screenScale
        super.init(frame: frame)
        wantsLayer = true
        setupLayers()
        setupActionBar()
        setupHintBadge()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bgLayer.frame = bounds
        dimLayer.frame = bounds
        crosshairLayer.frame = bounds
        borderLayer.frame = bounds
        handlesLayer.frame = bounds
        CATransaction.commit()
    }

    private func setupLayers() {
        guard let root = layer else { return }

        bgLayer.frame = bounds
        bgLayer.contents = frozenImage
        bgLayer.contentsGravity = .resize
        bgLayer.contentsScale = screenScale
        root.addSublayer(bgLayer)

        dimLayer.frame = bounds
        dimLayer.fillRule = .evenOdd
        dimLayer.fillColor = NSColor(calibratedWhite: 0, alpha: 0.30).cgColor
        dimLayer.path = CGPath(rect: bounds, transform: nil)
        root.addSublayer(dimLayer)

        crosshairLayer.frame = bounds
        crosshairLayer.strokeColor = NSColor.white.withAlphaComponent(0.55).cgColor
        crosshairLayer.lineWidth = 1.0
        crosshairLayer.lineDashPattern = [4, 3]
        root.addSublayer(crosshairLayer)

        borderLayer.frame = bounds
        borderLayer.fillColor = nil
        borderLayer.strokeColor = NSColor.systemBlue.cgColor
        borderLayer.lineWidth = 1.8
        root.addSublayer(borderLayer)

        handlesLayer.frame = bounds
        handlesLayer.fillColor = NSColor.white.cgColor
        handlesLayer.strokeColor = NSColor.systemBlue.cgColor
        handlesLayer.lineWidth = 1.4
        root.addSublayer(handlesLayer)

        annotationCanvas.frame = bounds
        annotationCanvas.autoresizingMask = [.width, .height]
        addSubview(annotationCanvas)

        addSubview(sizeBadge)
        addSubview(hintBadge)
    }

    private func setupHintBadge() {
        let t = L10n.shared.t
        hintBadge.stringValue = t(
            "  拖拽框选后可直接标注 · 回车/⌘C 复制 · ⌘Z 撤销 · 右键/Esc 取消  ",
            "  Drag to select & annotate directly · Enter/⌘C Copy · ⌘Z Undo · Esc Cancel  "
        )
        hintBadge.sizeToFit()
        let w = hintBadge.frame.width + 12
        let h = hintBadge.frame.height + 8
        hintBadge.frame = NSRect(x: (bounds.width - w) / 2, y: bounds.height - h - 22, width: w, height: h)
    }

    private func setupActionBar() {
        actionBarContainer.wantsLayer = true
        actionBarContainer.layer?.backgroundColor = NSColor.clear.cgColor
        actionBarContainer.isHidden = true

        toolbarState.onToolSelected = { [weak self] tool in
            guard let self else { return }
            if self.inlineTextField != nil && tool != .text {
                self.commitInlineText()
            }
            let next: AnnotationTool = (self.toolbarState.activeTool == tool) ? .none : tool
            self.toolbarState.activeTool = next
            self.updateVisualLayers(showHandles: next == .none)
            self.positionActionBar()
        }
        toolbarState.onStyleChanged = { [weak self] in
            self?.refreshInlineTextFieldStyle()
        }
        toolbarState.onUndo = { [weak self] in self?.performUndo() }
        toolbarState.onRedo = { [weak self] in self?.performRedo() }
        toolbarState.onClear = { [weak self] in self?.clearAnnotations() }
        toolbarState.onPin = { [weak self] in self?.handlePinButton() }
        toolbarState.onOCR = { [weak self] in self?.handleOCRButton() }
        toolbarState.onSave = { [weak self] in self?.handleSaveButton() }
        toolbarState.onCancel = { [weak self] in self?.handleCancelButton() }
        toolbarState.onCopy = { [weak self] in self?.handleCopyButton() }
        toolbarState.onMeasuredSizeChanged = { [weak self] in
            DispatchQueue.main.async {
                guard let self, !self.actionBarContainer.isHidden else { return }
                self.positionActionBar()
            }
        }

        let hosting = FirstMouseHostingView(rootView: CaptureOverlayToolbarView(state: toolbarState))
        hosting.sizingOptions = []
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.translatesAutoresizingMaskIntoConstraints = false
        actionBarContainer.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: actionBarContainer.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: actionBarContainer.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: actionBarContainer.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: actionBarContainer.bottomAnchor)
        ])
        self.toolbarHosting = hosting
        addSubview(actionBarContainer)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if selectionRect.width < 2 {
            updateCrosshair(at: pt)
        } else {
            crosshairLayer.path = nil
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if inlineTextField != nil {
            cancelInlineText()
            return
        }
        onCancel?()
    }

    override func mouseDown(with event: NSEvent) {
        let pt = clampedToBounds(convert(event.locationInWindow, from: nil))
        hintBadge.isHidden = true
        crosshairLayer.path = nil

        // If typing inline text and clicking elsewhere, commit it first
        if let tf = inlineTextField {
            if tf.frame.contains(pt) {
                return
            }
            commitInlineText()
        }

        // Direct in-overlay annotation mode when a drawing tool is active
        let tool = toolbarState.activeTool
        if tool != .none && selectionRect.width >= 6 && selectionRect.height >= 6 {
            guard selectionRect.contains(pt) else { return }
            switch tool {
            case .rect, .ellipse, .arrow, .mosaic:
                isDrawingAnnotation = true
                drawStartPoint = pt
                draftAnnotation = nil
            case .pen, .highlighter:
                isDrawingAnnotation = true
                drawStartPoint = pt
                draftAnnotation = OverlayAnnotation(
                    tool: tool,
                    start: pt,
                    end: pt,
                    points: [pt],
                    color: toolbarState.selectedColor,
                    strokeSize: toolbarState.selectedStroke
                )
                redrawAnnotations()
            case .step:
                let ann = OverlayAnnotation(
                    tool: .step,
                    start: pt,
                    end: pt,
                    color: toolbarState.selectedColor,
                    strokeSize: toolbarState.selectedStroke,
                    stepNumber: nextStepNumber
                )
                appendAnnotation(ann)
            case .text:
                beginInlineText(at: pt)
            case .none:
                break
            }
            return
        }

        if selectionRect.width >= 6 && selectionRect.height >= 6 {
            if event.clickCount == 2 && selectionRect.contains(pt) {
                handleCopyButton()
                return
            }
            if let handle = hitTestHandle(at: pt) {
                activeHandle = handle
                dragOriginPoint = pt
                dragOriginRect = selectionRect
                actionBarContainer.isHidden = true
                return
            }
        }

        // Clicking/dragging outside an existing selection starts a brand-new selection (Snipaste behavior)
        annotations.removeAll()
        redoStack.removeAll()
        draftAnnotation = nil
        syncAnnotationCounts()
        redrawAnnotations()

        isCreatingSelection = true
        activeHandle = nil
        dragOriginPoint = pt
        selectionRect = NSRect(origin: pt, size: .zero)
        actionBarContainer.isHidden = true
        updateVisualLayers(showHandles: false)
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = clampedToBounds(convert(event.locationInWindow, from: nil))

        if isDrawingAnnotation {
            let clamped = NSPoint(
                x: max(selectionRect.minX, min(selectionRect.maxX, pt.x)),
                y: max(selectionRect.minY, min(selectionRect.maxY, pt.y))
            )
            let tool = toolbarState.activeTool
            switch tool {
            case .rect, .ellipse, .arrow, .mosaic:
                guard hypot(clamped.x - drawStartPoint.x, clamped.y - drawStartPoint.y) >= 2 else { return }
                draftAnnotation = OverlayAnnotation(
                    tool: tool,
                    start: drawStartPoint,
                    end: clamped,
                    color: toolbarState.selectedColor,
                    strokeSize: toolbarState.selectedStroke,
                    arrowStyle: toolbarState.selectedArrowStyle
                )
                redrawAnnotations()
            case .pen, .highlighter:
                if var existing = draftAnnotation {
                    if let last = existing.points.last {
                        if hypot(clamped.x - last.x, clamped.y - last.y) >= 1.5 {
                            existing.points.append(clamped)
                            existing.end = clamped
                            draftAnnotation = existing
                            redrawAnnotations()
                        }
                    } else {
                        existing.points.append(clamped)
                        existing.end = clamped
                        draftAnnotation = existing
                        redrawAnnotations()
                    }
                }
            default:
                break
            }
            return
        }

        if isCreatingSelection {
            selectionRect = NSRect(
                x: min(dragOriginPoint.x, pt.x),
                y: min(dragOriginPoint.y, pt.y),
                width: abs(pt.x - dragOriginPoint.x),
                height: abs(pt.y - dragOriginPoint.y)
            )
            updateVisualLayers(showHandles: false)
            return
        }

        guard let handle = activeHandle else { return }
        let dx = pt.x - dragOriginPoint.x
        let dy = pt.y - dragOriginPoint.y
        var r = dragOriginRect

        switch handle {
        case .move:
            r.origin.x = max(0, min(bounds.width - r.width, r.origin.x + dx))
            r.origin.y = max(0, min(bounds.height - r.height, r.origin.y + dy))
        case .topLeft:
            let newMinX = min(r.maxX - 8, max(0, r.minX + dx))
            let newMaxY = max(r.minY + 8, min(bounds.height, r.maxY + dy))
            r = NSRect(x: newMinX, y: r.minY, width: r.maxX - newMinX, height: newMaxY - r.minY)
        case .top:
            let newMaxY = max(r.minY + 8, min(bounds.height, r.maxY + dy))
            r = NSRect(x: r.minX, y: r.minY, width: r.width, height: newMaxY - r.minY)
        case .topRight:
            let newMaxX = max(r.minX + 8, min(bounds.width, r.maxX + dx))
            let newMaxY = max(r.minY + 8, min(bounds.height, r.maxY + dy))
            r = NSRect(x: r.minX, y: r.minY, width: newMaxX - r.minX, height: newMaxY - r.minY)
        case .right:
            let newMaxX = max(r.minX + 8, min(bounds.width, r.maxX + dx))
            r = NSRect(x: r.minX, y: r.minY, width: newMaxX - r.minX, height: r.height)
        case .bottomRight:
            let newMaxX = max(r.minX + 8, min(bounds.width, r.maxX + dx))
            let newMinY = min(r.maxY - 8, max(0, r.minY + dy))
            r = NSRect(x: r.minX, y: newMinY, width: newMaxX - r.minX, height: r.maxY - newMinY)
        case .bottom:
            let newMinY = min(r.maxY - 8, max(0, r.minY + dy))
            r = NSRect(x: r.minX, y: newMinY, width: r.width, height: r.maxY - newMinY)
        case .bottomLeft:
            let newMinX = min(r.maxX - 8, max(0, r.minX + dx))
            let newMinY = min(r.maxY - 8, max(0, r.minY + dy))
            r = NSRect(x: newMinX, y: newMinY, width: r.maxX - newMinX, height: r.maxY - newMinY)
        case .left:
            let newMinX = min(r.maxX - 8, max(0, r.minX + dx))
            r = NSRect(x: newMinX, y: r.minY, width: r.maxX - newMinX, height: r.height)
        }

        selectionRect = r
        updateVisualLayers(showHandles: false)
    }

    override func mouseUp(with event: NSEvent) {
        if isDrawingAnnotation {
            isDrawingAnnotation = false
            if let draft = draftAnnotation {
                appendAnnotation(draft)
                draftAnnotation = nil
                redrawAnnotations()
            }
            return
        }

        isCreatingSelection = false
        activeHandle = nil

        if selectionRect.width < 6 || selectionRect.height < 6 {
            selectionRect = .zero
            actionBarContainer.isHidden = true
            updateVisualLayers(showHandles: false)
            return
        }

        updateVisualLayers(showHandles: toolbarState.activeTool == .none)
        actionBarContainer.isHidden = false
        positionActionBar()
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 53 { // Esc
            if inlineTextField != nil {
                cancelInlineText()
                return
            }
            onCancel?()
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
            if inlineTextField != nil {
                commitInlineText()
                return
            }
            if selectionRect.width >= 6, selectionRect.height >= 6 {
                handleCopyButton()
            }
            return
        }
        if let key = event.charactersIgnoringModifiers?.lowercased() {
            if flags == .command && key == "z" {
                performUndo()
                return
            }
            if flags == [.command, .shift] && key == "z" {
                performRedo()
                return
            }
            if flags == .command && key == "c", selectionRect.width >= 6, selectionRect.height >= 6 {
                handleCopyButton()
                return
            }
            if flags == .command && key == "s", selectionRect.width >= 6, selectionRect.height >= 6 {
                handleSaveButton()
                return
            }
        }
    }

    // MARK: - Inline Text Annotation

    private func beginInlineText(at pt: NSPoint) {
        commitInlineText()
        let tf = NSTextField(frame: .zero)
        tf.placeholderString = L10n.shared.t("输入文字，回车确认…", "Type text, Enter…")
        tf.isBordered = false
        tf.drawsBackground = false
        tf.focusRingType = .none
        tf.delegate = self
        tf.wantsLayer = true
        tf.layer?.cornerRadius = 4
        tf.layer?.borderWidth = 1
        tf.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.20).cgColor

        let fontSize = toolbarState.selectedStroke.fontSize
        tf.font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        tf.textColor = toolbarState.selectedColor.nsColor
        tf.layer?.borderColor = toolbarState.selectedColor.nsColor.withAlphaComponent(0.85).cgColor

        let fieldW: CGFloat = min(max(160, selectionRect.width * 0.5), max(120, selectionRect.width - 12))
        let fieldH: CGFloat = ceil(fontSize * 1.45) + 6
        let fx = min(max(pt.x - fieldW / 2, selectionRect.minX + 4), max(selectionRect.minX + 4, selectionRect.maxX - fieldW - 4))
        let fy = min(max(pt.y - fieldH / 2, selectionRect.minY + 4), max(selectionRect.minY + 4, selectionRect.maxY - fieldH - 4))
        tf.frame = NSRect(x: fx, y: fy, width: fieldW, height: fieldH)

        addSubview(tf, positioned: .below, relativeTo: actionBarContainer)
        inlineTextField = tf
        inlineTextAnchor = NSPoint(x: fx + fieldW / 2, y: fy + fieldH / 2)
        window?.makeFirstResponder(tf)
    }

    private func refreshInlineTextFieldStyle() {
        guard let tf = inlineTextField else { return }
        let fontSize = toolbarState.selectedStroke.fontSize
        tf.font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        tf.textColor = toolbarState.selectedColor.nsColor
        tf.layer?.borderColor = toolbarState.selectedColor.nsColor.withAlphaComponent(0.85).cgColor
        var f = tf.frame
        f.size.height = ceil(fontSize * 1.45) + 6
        tf.frame = f
    }

    private func commitInlineText() {
        guard let tf = inlineTextField else { return }
        let trimmed = tf.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let anchor = inlineTextAnchor ?? NSPoint(x: tf.frame.midX, y: tf.frame.midY)
        tf.delegate = nil
        tf.removeFromSuperview()
        inlineTextField = nil
        inlineTextAnchor = nil
        window?.makeFirstResponder(self)

        guard !trimmed.isEmpty else { return }
        appendAnnotation(
            OverlayAnnotation(
                tool: .text,
                start: anchor,
                end: anchor,
                color: toolbarState.selectedColor,
                strokeSize: toolbarState.selectedStroke,
                text: trimmed
            )
        )
    }

    private func cancelInlineText() {
        guard let tf = inlineTextField else { return }
        tf.delegate = nil
        tf.removeFromSuperview()
        inlineTextField = nil
        inlineTextAnchor = nil
        window?.makeFirstResponder(self)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitInlineText()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelInlineText()
            return true
        }
        return false
    }

    // MARK: - Annotation History Helpers

    private func appendAnnotation(_ ann: OverlayAnnotation) {
        annotations.append(ann)
        redoStack.removeAll()
        syncAnnotationCounts()
        redrawAnnotations()
    }

    func performUndo() {
        if inlineTextField != nil {
            cancelInlineText()
            return
        }
        guard let last = annotations.popLast() else { return }
        redoStack.append(last)
        syncAnnotationCounts()
        redrawAnnotations()
    }

    func performRedo() {
        guard let restored = redoStack.popLast() else { return }
        annotations.append(restored)
        syncAnnotationCounts()
        redrawAnnotations()
    }

    private func clearAnnotations() {
        cancelInlineText()
        annotations.removeAll()
        redoStack.removeAll()
        draftAnnotation = nil
        syncAnnotationCounts()
        redrawAnnotations()
    }

    private func syncAnnotationCounts() {
        toolbarState.hasAnnotations = !annotations.isEmpty
        toolbarState.hasRedo = !redoStack.isEmpty
    }

    private func redrawAnnotations() {
        annotationCanvas.selectionRect = selectionRect
        annotationCanvas.annotations = annotations
        annotationCanvas.draftAnnotation = draftAnnotation
        annotationCanvas.needsDisplay = true
    }

    private func updateCrosshair(at pt: NSPoint) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: pt.y))
        path.addLine(to: CGPoint(x: bounds.width, y: pt.y))
        path.move(to: CGPoint(x: pt.x, y: 0))
        path.addLine(to: CGPoint(x: pt.x, y: bounds.height))
        crosshairLayer.path = path
        CATransaction.commit()
    }

    private func updateVisualLayers(showHandles: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let dimPath = CGMutablePath()
        dimPath.addRect(bounds)
        if selectionRect.width > 1 && selectionRect.height > 1 {
            dimPath.addRect(selectionRect)
            borderLayer.path = CGPath(rect: selectionRect.insetBy(dx: -0.5, dy: -0.5), transform: nil)
        } else {
            borderLayer.path = nil
        }
        dimLayer.path = dimPath

        if showHandles && selectionRect.width >= 12 && selectionRect.height >= 12 {
            let hp = CGMutablePath()
            let r: CGFloat = 4.0
            for pt in handleCenters(for: selectionRect) {
                hp.addEllipse(in: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
            }
            handlesLayer.path = hp
        } else {
            handlesLayer.path = nil
        }

        CATransaction.commit()
        redrawAnnotations()
        updateSizeBadge()
    }

    private func updateSizeBadge() {
        guard selectionRect.width > 1, selectionRect.height > 1 else {
            sizeBadge.isHidden = true
            return
        }
        let pxW = Int(round(selectionRect.width * screenScale))
        let pxH = Int(round(selectionRect.height * screenScale))
        sizeBadge.stringValue = " \(Int(round(selectionRect.width))) × \(Int(round(selectionRect.height))) (\(pxW)×\(pxH)px) "
        sizeBadge.sizeToFit()
        let bw = sizeBadge.frame.width + 8
        let bh = sizeBadge.frame.height + 4
        var bx = selectionRect.minX
        var by = selectionRect.maxY + 6
        if by + bh > bounds.maxY - 6 {
            by = max(bounds.minY + 6, selectionRect.minY - bh - 6)
        }
        if bx + bw > bounds.maxX - 6 {
            bx = bounds.maxX - bw - 6
        }
        sizeBadge.frame = NSRect(x: bx, y: by, width: bw, height: bh)
        sizeBadge.isHidden = false
    }

    private func positionActionBar() {
        let bottomSafeMargin: CGFloat = {
            if let screen = NSScreen.screens.first(where: { $0.frame == screenFrame }) ?? NSScreen.main {
                return max(10, screen.visibleFrame.minY - screenFrame.minY + 6)
            }
            return 10
        }()
        let topSafeMargin: CGFloat = {
            if let screen = NSScreen.screens.first(where: { $0.frame == screenFrame }) ?? NSScreen.main {
                return max(10, screenFrame.maxY - screen.visibleFrame.maxY + 6)
            }
            return 10
        }()

        let gap: CGFloat = 8
        let reservedHeight: CGFloat = 76
        let canPlaceBelow = (selectionRect.minY - reservedHeight - gap) >= bottomSafeMargin
        let canPlaceAbove = (selectionRect.maxY + reservedHeight + gap) <= (bounds.height - topSafeMargin)
        let placeAbove = !canPlaceBelow && canPlaceAbove

        if toolbarState.isPlacedAbove != placeAbove {
            toolbarState.isPlacedAbove = placeAbove
        }

        let measured = toolbarState.measuredSize
        let fallbackW: CGFloat = (toolbarState.hasAnnotations || toolbarState.hasRedo) ? 580 : 525
        let fallbackH: CGFloat = toolbarState.activeTool != .none ? 72 : 38
        let bw = min(ceil(measured.width > 10 ? measured.width : fallbackW) + 2, max(320, bounds.width - 20))
        let bh = ceil(max(measured.height > 10 ? measured.height : fallbackH, 36))

        var bx = round(selectionRect.maxX - bw)
        if bx < 10 { bx = max(10, round(selectionRect.minX)) }
        if bx + bw > bounds.width - 10 { bx = max(10, round(bounds.width - bw - 10)) }

        let by: CGFloat
        if canPlaceBelow {
            by = round(selectionRect.minY - bh - gap)
        } else if canPlaceAbove {
            by = round(selectionRect.maxY + gap)
        } else {
            by = round(bottomSafeMargin + 6)
        }

        actionBarContainer.frame = NSRect(x: bx, y: by, width: bw, height: bh)
    }

    private func handleCenters(for r: NSRect) -> [NSPoint] {
        [
            NSPoint(x: r.minX, y: r.maxY),
            NSPoint(x: r.midX, y: r.maxY),
            NSPoint(x: r.maxX, y: r.maxY),
            NSPoint(x: r.maxX, y: r.midY),
            NSPoint(x: r.maxX, y: r.minY),
            NSPoint(x: r.midX, y: r.minY),
            NSPoint(x: r.minX, y: r.minY),
            NSPoint(x: r.minX, y: r.midY)
        ]
    }

    private func hitTestHandle(at pt: NSPoint) -> SelectionHandle? {
        let handles: [SelectionHandle] = [.topLeft, .top, .topRight, .right, .bottomRight, .bottom, .bottomLeft, .left]
        let centers = handleCenters(for: selectionRect)
        for (h, c) in zip(handles, centers) {
            if hypot(pt.x - c.x, pt.y - c.y) <= 9 {
                return h
            }
        }
        if selectionRect.contains(pt) {
            return .move
        }
        return nil
    }

    private func clampedToBounds(_ pt: NSPoint) -> NSPoint {
        NSPoint(x: max(0, min(bounds.width, pt.x)), y: max(0, min(bounds.height, pt.y)))
    }

    private func cropSelectedImage(includeAnnotations: Bool) -> CapturedScreenImage? {
        if includeAnnotations {
            commitInlineText()
        }
        guard selectionRect.width >= 4, selectionRect.height >= 4 else { return nil }
        let imgW = CGFloat(frozenImage.width)
        let imgH = CGFloat(frozenImage.height)
        let scaleX = imgW / max(bounds.width, 1)
        let scaleY = imgH / max(bounds.height, 1)

        // Cocoa view origin is bottom-left; CGImage origin is top-left
        let cropX = max(0, min(imgW - 1, floor(selectionRect.minX * scaleX)))
        let cropY = max(0, min(imgH - 1, floor((bounds.height - selectionRect.maxY) * scaleY)))
        let cropW = max(1, min(imgW - cropX, ceil(selectionRect.width * scaleX)))
        let cropH = max(1, min(imgH - cropY, ceil(selectionRect.height * scaleY)))

        let cropRect = CGRect(x: cropX, y: cropY, width: cropW, height: cropH)
        guard let cropped = frozenImage.cropping(to: cropRect) else { return nil }

        let globalRect = NSRect(
            x: round(screenFrame.minX + selectionRect.minX),
            y: round(screenFrame.minY + selectionRect.minY),
            width: round(selectionRect.width),
            height: round(selectionRect.height)
        )
        let base = DirectScreenCapturer.makeRetinaResult(from: cropped, screenRect: globalRect)
        guard includeAnnotations, !annotations.isEmpty else { return base }

        let mapped = annotations.map { $0.toImageAnnotation(in: selectionRect) }
        let rendered = AnnotationCompositor.composite(annotations: mapped, onto: base.image)
        let pngData: Data? = {
            if let rep = rendered.representations.compactMap({ $0 as? NSBitmapImageRep }).max(by: { $0.pixelsWide < $1.pixelsWide }) {
                return rep.representation(using: .png, properties: [:])
            }
            return base.pngData
        }()
        return CapturedScreenImage(image: rendered, pngData: pngData, screenRect: globalRect)
    }

    func handlePinButton() {
        guard let captured = cropSelectedImage(includeAnnotations: true) else { return }
        onPin?(captured)
    }

    func handleCopyButton() {
        guard let captured = cropSelectedImage(includeAnnotations: true) else { return }
        onCopy?(captured)
    }

    func handleOCRButton() {
        guard let captured = cropSelectedImage(includeAnnotations: false) else { return }
        onOCR?(captured)
    }

    func handleSaveButton() {
        guard let captured = cropSelectedImage(includeAnnotations: true) else { return }
        onSave?(captured)
    }

    func handleCancelButton() {
        onCancel?()
    }
}

@MainActor
final class SnipasteOverlayController: NSObject, NSWindowDelegate {
    static let shared = SnipasteOverlayController()

    private var overlayWindow: SnipasteOverlayWindow?
    private var isLaunching: Bool = false

    private override init() { super.init() }

    var isActive: Bool {
        overlayWindow != nil || isLaunching
    }

    func startInteractiveCapture(
        onPin: @escaping (CapturedScreenImage) -> Void,
        onCopy: @escaping (CapturedScreenImage) -> Void,
        onOCR: @escaping (CapturedScreenImage) -> Void,
        onSave: @escaping (CapturedScreenImage) -> Void
    ) {
        guard !isActive else { return }
        isLaunching = true

        let mousePt = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first(where: { NSMouseInRect(mousePt, $0.frame, false) })
            ?? NSScreen.main

        guard let screen = targetScreen else {
            isLaunching = false
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            let frozen = await DirectScreenCapturer.captureDisplay(for: screen)
            self.isLaunching = false

            guard let cgImage = frozen else { return }
            self.presentOverlay(
                on: screen,
                frozenImage: cgImage,
                onPin: onPin,
                onCopy: onCopy,
                onOCR: onOCR,
                onSave: onSave
            )
        }
    }

    func dismiss() {
        overlayWindow?.delegate = nil
        overlayWindow?.orderOut(nil)
        overlayWindow?.contentView = nil
        overlayWindow = nil
    }

    func windowDidResignKey(_ notification: Notification) {
        dismiss()
    }

    private func presentOverlay(
        on screen: NSScreen,
        frozenImage: CGImage,
        onPin: @escaping (CapturedScreenImage) -> Void,
        onCopy: @escaping (CapturedScreenImage) -> Void,
        onOCR: @escaping (CapturedScreenImage) -> Void,
        onSave: @escaping (CapturedScreenImage) -> Void
    ) {
        let win = SnipasteOverlayWindow(
            contentRect: screen.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        win.isOpaque = true
        win.backgroundColor = .black
        win.hasShadow = false
        win.ignoresMouseEvents = false
        win.level = .screenSaver
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        win.isReleasedWhenClosed = false
        win.delegate = self

        let view = SnipasteOverlayView(
            frame: NSRect(origin: .zero, size: screen.frame.size),
            screenFrame: screen.frame,
            frozenImage: frozenImage,
            screenScale: screen.backingScaleFactor
        )
        view.onPin = { [weak self] captured in
            self?.dismiss()
            onPin(captured)
        }
        view.onCopy = { [weak self] captured in
            self?.dismiss()
            onCopy(captured)
        }
        view.onOCR = { [weak self] captured in
            self?.dismiss()
            onOCR(captured)
        }
        view.onSave = { [weak self] captured in
            self?.dismiss()
            onSave(captured)
        }
        view.onCancel = { [weak self] in
            self?.dismiss()
        }

        win.contentView = view
        win.setFrame(screen.frame, display: true)
        win.onUndoAction = { [weak view] in view?.performUndo() }
        win.onRedoAction = { [weak view] in view?.performRedo() }
        win.onCopyAction = { [weak view] in view?.handleCopyButton() }
        win.onSaveAction = { [weak view] in view?.handleSaveButton() }
        self.overlayWindow = win

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        win.makeFirstResponder(view)
    }
}

// MARK: - Unified Snipaste-Style Capture Toolbar (Direct Annotation + Actions)

private final class CaptureActionBarView: NSView {
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    override func mouseDown(with event: NSEvent) {
        // Swallow stray clicks in padding/gaps so they don't reset the selection
    }

    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
}

@MainActor
private final class CaptureToolbarState: ObservableObject {
    @Published var activeTool: AnnotationTool = .none
    @Published var selectedColor: AnnotationColor = AnnotationColor.palette[0]
    @Published var selectedStroke: AnnotationStrokeSize = .medium
    @Published var selectedArrowStyle: ArrowStyle = .filled
    @Published var hasAnnotations: Bool = false
    @Published var hasRedo: Bool = false
    @Published var isPlacedAbove: Bool = false

    var measuredSize: CGSize = .zero

    var onToolSelected: ((AnnotationTool) -> Void)?
    var onStyleChanged: (() -> Void)?
    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?
    var onClear: (() -> Void)?
    var onPin: (() -> Void)?
    var onOCR: (() -> Void)?
    var onSave: (() -> Void)?
    var onCancel: (() -> Void)?
    var onCopy: (() -> Void)?
    var onMeasuredSizeChanged: (() -> Void)?

    func updateMeasuredSize(_ size: CGSize) {
        guard size.width > 10, size.height > 10 else { return }
        if abs(measuredSize.width - size.width) > 0.5 || abs(measuredSize.height - size.height) > 0.5 {
            measuredSize = size
            onMeasuredSizeChanged?()
        }
    }
}

private struct CaptureOverlayToolbarView: View {
    @ObservedObject var state: CaptureToolbarState

    private var drawingTools: [AnnotationTool] {
        AnnotationTool.allCases.filter { $0 != .none }
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            if state.isPlacedAbove && state.activeTool != .none {
                styleBarCapsule
            }

            mainBarCapsule

            if !state.isPlacedAbove && state.activeTool != .none {
                styleBarCapsule
            }
        }
        .padding(2)
        .fixedSize()
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { state.updateMeasuredSize(proxy.size) }
                    .onChange(of: proxy.size) { state.updateMeasuredSize($0) }
            }
        )
    }

    private var mainBarCapsule: some View {
        let t = L10n.shared.t
        return HStack(spacing: 4) {
            ForEach(drawingTools) { tool in
                Button {
                    state.onToolSelected?(tool)
                } label: {
                    Image(systemName: tool.iconName)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(state.activeTool == tool ? Color.white : .white.opacity(0.84))
                        .frame(width: 24, height: 24)
                        .background(state.activeTool == tool ? Color.accentColor : Color.white.opacity(0.10))
                        .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(tool.localizedLabel)
            }

            if state.hasAnnotations || state.hasRedo {
                Divider().frame(height: 15).opacity(0.35)

                Button {
                    state.onUndo?()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 11))
                        .foregroundStyle(state.hasAnnotations ? .white.opacity(0.92) : .white.opacity(0.32))
                        .frame(width: 23, height: 24)
                        .background(Color.white.opacity(0.10))
                        .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!state.hasAnnotations)
                .help(t("撤销标注 (⌘Z)", "Undo (⌘Z)"))

                if state.hasRedo {
                    Button {
                        state.onRedo?()
                    } label: {
                        Image(systemName: "arrow.uturn.forward")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.92))
                            .frame(width: 23, height: 24)
                            .background(Color.white.opacity(0.10))
                            .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help(t("重做标注 (⇧⌘Z)", "Redo (⇧⌘Z)"))
                }
            }

            Divider().frame(height: 15).opacity(0.35)

            actionPill(title: t("贴图", "Pin"), symbol: "pin.fill", primary: false) {
                state.onPin?()
            }
            .help(t("贴到屏幕（支持缩放/半透明/继续标注）", "Pin to Screen"))

            actionPill(title: "OCR", symbol: "text.viewfinder", primary: false) {
                state.onOCR?()
            }
            .help(t("识别文字并复制 (离线 OCR)", "Extract Text (Offline OCR)"))

            actionPill(title: t("保存", "Save"), symbol: "square.and.arrow.down", primary: false) {
                state.onSave?()
            }
            .help(t("保存截图 (⌘S)", "Save Screenshot (⌘S)"))

            Divider().frame(height: 15).opacity(0.35)

            Button {
                state.onCancel?()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
            }
            .buttonStyle(.plain)
            .help(t("取消 (Esc)", "Cancel (Esc)"))

            actionPill(title: t("复制", "Copy"), symbol: "doc.on.doc", primary: true) {
                state.onCopy?()
            }
            .help(t("复制截图 (回车 / ⌘C)", "Copy Screenshot (Enter / ⌘C)"))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial)
        .background(Color.black.opacity(0.62))
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.7))
    }

    private func actionPill(title: String, symbol: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: primary ? .semibold : .medium))
                Text(title)
                    .font(.system(size: 11.5, weight: primary ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(primary ? Color.accentColor : Color.white.opacity(0.13))
            .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var styleBarCapsule: some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                ForEach(AnnotationStrokeSize.allCases) { sz in
                    Button {
                        state.selectedStroke = sz
                        state.onStyleChanged?()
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
                            state.onStyleChanged?()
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

            if state.activeTool == .arrow || state.hasAnnotations {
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
                    if state.hasAnnotations {
                        Button {
                            state.onClear?()
                        } label: {
                            Text(L10n.shared.t("清空", "Clear"))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.white.opacity(0.85))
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
        .background(Color.black.opacity(0.62))
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6))
    }
}
