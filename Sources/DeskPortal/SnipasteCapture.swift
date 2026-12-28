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
        // Preserve full pixel buffer (cgImage.width x cgImage.height) while setting logical point size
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
            let center = NSPoint(x: cocoaRect.midX, y: cocoaRect.midY)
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
            _ = center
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

// MARK: - Snipaste-Style Frozen-Screen Instant Capture Overlay

private final class SnipasteOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class SnipasteOverlayView: NSView {
    let frozenImage: CGImage
    let screenFrame: NSRect
    let screenScale: CGFloat

    var onCaptureCompleted: ((CapturedScreenImage) -> Void)?
    var onCancel: (() -> Void)?

    // GPU-accelerated layers (zero full-screen CPU redraws -> silky 120fps)
    private let bgLayer = CALayer()
    private let dimLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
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

    private var selectionRect: NSRect = .zero
    private var isDragging: Bool = false
    private var dragOriginPoint: NSPoint = .zero
    private var trackingAreaRef: NSTrackingArea?

    init(frame: NSRect, screenFrame: NSRect, frozenImage: CGImage, screenScale: CGFloat) {
        self.screenFrame = screenFrame
        self.frozenImage = frozenImage
        self.screenScale = screenScale
        super.init(frame: frame)
        wantsLayer = true
        setupLayers()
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

        addSubview(sizeBadge)
        addSubview(hintBadge)
    }

    private func setupHintBadge() {
        let t = L10n.shared.t
        hintBadge.stringValue = t(
            "  按住左键拖拽框选，松开即固定在原位并显示编辑栏 · 右键 / Esc 取消  ",
            "  Drag to select, release to pin in place with edit bar · Right-click / Esc to cancel  "
        )
        hintBadge.sizeToFit()
        let w = hintBadge.frame.width + 12
        let h = hintBadge.frame.height + 8
        hintBadge.frame = NSRect(x: (bounds.width - w) / 2, y: bounds.height - h - 22, width: w, height: h)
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
        guard !isDragging else { return }
        let pt = convert(event.locationInWindow, from: nil)
        updateCrosshair(at: pt)
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
    }

    override func mouseDown(with event: NSEvent) {
        let pt = clampedToBounds(convert(event.locationInWindow, from: nil))
        hintBadge.isHidden = true
        crosshairLayer.path = nil
        isDragging = true
        dragOriginPoint = pt
        selectionRect = NSRect(origin: pt, size: .zero)
        updateVisualLayers()
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        let pt = clampedToBounds(convert(event.locationInWindow, from: nil))
        selectionRect = NSRect(
            x: min(dragOriginPoint.x, pt.x),
            y: min(dragOriginPoint.y, pt.y),
            width: abs(pt.x - dragOriginPoint.x),
            height: abs(pt.y - dragOriginPoint.y)
        )
        updateVisualLayers()
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false

        // Ignore tiny accidental clicks (< 8x8 pt)
        guard selectionRect.width >= 8, selectionRect.height >= 8 else {
            onCancel?()
            return
        }

        if let captured = cropSelectedImage() {
            onCaptureCompleted?(captured)
        } else {
            onCancel?()
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            onCancel?()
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

    private func updateVisualLayers() {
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

    func startInteractiveCapture(onCaptureCompleted: @escaping (CapturedScreenImage) -> Void) {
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
                onCaptureCompleted: onCaptureCompleted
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
        // Auto-dismiss if a system alert or Cmd+Tab steals focus so fullscreen overlay never gets stuck
        dismiss()
    }

    private func presentOverlay(
        on screen: NSScreen,
        frozenImage: CGImage,
        onCaptureCompleted: @escaping (CapturedScreenImage) -> Void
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
        view.onCaptureCompleted = { [weak self] captured in
            self?.dismiss()
            onCaptureCompleted(captured)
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
