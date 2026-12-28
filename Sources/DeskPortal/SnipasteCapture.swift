import Foundation
import AppKit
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
            config.scalesToFit = false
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
}

private enum SelectionHandle: CaseIterable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left, move
}

private final class SnipasteOverlayView: NSView {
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

    private let actionBar = NSVisualEffectView()
    private var selectionRect: NSRect = .zero
    private var isCreatingSelection: Bool = false
    private var activeHandle: SelectionHandle?
    private var dragOriginPoint: NSPoint = .zero
    private var dragOriginRect: NSRect = .zero
    private var trackingAreaRef: NSTrackingArea?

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

        addSubview(sizeBadge)
        addSubview(hintBadge)
    }

    private func setupHintBadge() {
        let t = L10n.shared.t
        hintBadge.stringValue = t(
            "  拖拽框选（松手后可微调或空白处重拖）· 回车/双击贴图 · ⌘C 复制 · 右键/Esc 取消  ",
            "  Drag to select (adjust or re-drag outside) · Enter/Double-click Pin · ⌘C Copy · Esc Cancel  "
        )
        hintBadge.sizeToFit()
        let w = hintBadge.frame.width + 12
        let h = hintBadge.frame.height + 8
        hintBadge.frame = NSRect(x: (bounds.width - w) / 2, y: bounds.height - h - 22, width: w, height: h)
    }

    private func setupActionBar() {
        actionBar.material = .hudWindow
        actionBar.blendingMode = .withinWindow
        actionBar.state = .active
        actionBar.wantsLayer = true
        actionBar.layer?.cornerRadius = 9
        actionBar.layer?.masksToBounds = true
        actionBar.layer?.borderWidth = 0.8
        actionBar.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        actionBar.isHidden = true

        let t = L10n.shared.t
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let pinBtn = makeToolbarButton(title: t("贴图/标注", "Pin & Edit"), symbol: "pin.fill", primary: true, action: #selector(handlePinButton))
        let copyBtn = makeToolbarButton(title: t("复制", "Copy"), symbol: "doc.on.doc", primary: false, action: #selector(handleCopyButton))
        let ocrBtn = makeToolbarButton(title: "OCR", symbol: "text.viewfinder", primary: false, action: #selector(handleOCRButton))
        let saveBtn = makeToolbarButton(title: t("保存", "Save"), symbol: "square.and.arrow.down", primary: false, action: #selector(handleSaveButton))
        let cancelBtn = makeToolbarButton(title: "", symbol: "xmark", primary: false, action: #selector(handleCancelButton))

        for btn in [pinBtn, copyBtn, ocrBtn, saveBtn, cancelBtn] {
            stack.addArrangedSubview(btn)
        }
        actionBar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: actionBar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: actionBar.trailingAnchor),
            stack.topAnchor.constraint(equalTo: actionBar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: actionBar.bottomAnchor)
        ])
        addSubview(actionBar)
    }

    private func makeToolbarButton(title: String, symbol: String, primary: Bool, action: Selector) -> NSButton {
        let btn = NSButton(frame: .zero)
        btn.title = title
        btn.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        btn.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        btn.bezelStyle = .rounded
        btn.isBordered = false
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 6
        btn.layer?.backgroundColor = primary
            ? NSColor.systemBlue.cgColor
            : NSColor.white.withAlphaComponent(0.14).cgColor
        btn.contentTintColor = .white
        btn.font = NSFont.systemFont(ofSize: 11.5, weight: primary ? .semibold : .medium)
        btn.target = self
        btn.action = action
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.heightAnchor.constraint(equalToConstant: 26),
            btn.widthAnchor.constraint(greaterThanOrEqualToConstant: title.isEmpty ? 26 : 60)
        ])
        return btn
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
        onCancel?()
    }

    override func mouseDown(with event: NSEvent) {
        let pt = clampedToBounds(convert(event.locationInWindow, from: nil))
        hintBadge.isHidden = true
        crosshairLayer.path = nil

        if selectionRect.width >= 6 && selectionRect.height >= 6 {
            if event.clickCount == 2 && selectionRect.contains(pt) {
                handlePinButton()
                return
            }
            if let handle = hitTestHandle(at: pt) {
                activeHandle = handle
                dragOriginPoint = pt
                dragOriginRect = selectionRect
                actionBar.isHidden = true
                return
            }
        }

        // Clicking/dragging outside an existing selection starts a brand-new selection (Snipaste behavior)
        isCreatingSelection = true
        activeHandle = nil
        dragOriginPoint = pt
        selectionRect = NSRect(origin: pt, size: .zero)
        actionBar.isHidden = true
        updateVisualLayers(showHandles: false)
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = clampedToBounds(convert(event.locationInWindow, from: nil))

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
        isCreatingSelection = false
        activeHandle = nil

        if selectionRect.width < 6 || selectionRect.height < 6 {
            selectionRect = .zero
            actionBar.isHidden = true
            updateVisualLayers(showHandles: false)
            return
        }

        updateVisualLayers(showHandles: true)
        positionActionBar()
        actionBar.isHidden = false
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 53 { // Esc
            onCancel?()
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 49 { // Return / Enter / Space
            if selectionRect.width >= 6, selectionRect.height >= 6 {
                handlePinButton()
            }
            return
        }
        if let key = event.charactersIgnoringModifiers?.lowercased(), flags == .command {
            if key == "c", selectionRect.width >= 6, selectionRect.height >= 6 {
                handleCopyButton()
                return
            }
            if key == "s", selectionRect.width >= 6, selectionRect.height >= 6 {
                handleSaveButton()
                return
            }
        }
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
        actionBar.layoutSubtreeIfNeeded()
        let size = actionBar.fittingSize
        let bw = max(size.width, 320)
        let bh = max(size.height, 36)
        var bx = selectionRect.maxX - bw
        if bx < 10 { bx = max(10, selectionRect.minX) }
        if bx + bw > bounds.width - 10 { bx = bounds.width - bw - 10 }

        var by = selectionRect.minY - bh - 8
        if by < 10 {
            by = min(bounds.height - bh - 10, selectionRect.maxY + 8)
        }
        actionBar.frame = NSRect(x: bx, y: by, width: bw, height: bh)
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

    private func cropSelectedImage() -> CapturedScreenImage? {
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
        return DirectScreenCapturer.makeRetinaResult(from: cropped, screenRect: globalRect)
    }

    @objc private func handlePinButton() {
        guard let captured = cropSelectedImage() else { return }
        onPin?(captured)
    }

    @objc private func handleCopyButton() {
        guard let captured = cropSelectedImage() else { return }
        onCopy?(captured)
    }

    @objc private func handleOCRButton() {
        guard let captured = cropSelectedImage() else { return }
        onOCR?(captured)
    }

    @objc private func handleSaveButton() {
        guard let captured = cropSelectedImage() else { return }
        onSave?(captured)
    }

    @objc private func handleCancelButton() {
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
        self.overlayWindow = win

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        win.makeFirstResponder(view)
    }
}
