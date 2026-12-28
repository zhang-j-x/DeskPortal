import Foundation
import Carbon
import AppKit
import QuartzCore

final class GlobalHotKeyManager {
    static let shared = GlobalHotKeyManager()

    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var handlers: [UInt32: () -> Void] = [:]
    private var eventHandlerRef: EventHandlerRef?

    private init() {}

    private func ensureEventHandlerInstalled() {
        guard eventHandlerRef == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let callback: EventHandlerUPP = { _, eventRef, _ in
            guard let eventRef = eventRef else { return noErr }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                eventRef,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            if status == noErr {
                let id = hotKeyID.id
                DispatchQueue.main.async {
                    GlobalHotKeyManager.shared.handlers[id]?()
                }
            }
            return noErr
        }
        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventType,
            nil,
            &eventHandlerRef
        )
    }

    func register(id: UInt32, keyCode: UInt32, modifiers: UInt32, onTrigger: @escaping () -> Void) {
        ensureEventHandlerInstalled()
        if let existing = hotKeyRefs[id] {
            UnregisterEventHotKey(existing)
            hotKeyRefs.removeValue(forKey: id)
        }
        handlers[id] = onTrigger
        let hotKeyID = EventHotKeyID(signature: OSType(0x44504F52), id: id)
        var ref: EventHotKeyRef?
        RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        if let ref = ref {
            hotKeyRefs[id] = ref
        }
    }

    /// Option + D -> Quick peek DeskPortal
    func registerOptionD(onTrigger: @escaping () -> Void) {
        register(id: 1, keyCode: UInt32(kVK_ANSI_D), modifiers: UInt32(optionKey), onTrigger: onTrigger)
    }

    /// Option + A -> Interactive system region screenshot
    func registerOptionA(onTrigger: @escaping () -> Void) {
        register(id: 2, keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(optionKey), onTrigger: onTrigger)
    }

    func unregisterAll() {
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        handlers.removeAll()
        if let eh = eventHandlerRef {
            RemoveEventHandler(eh)
            eventHandlerRef = nil
        }
    }
}

// MARK: - Live Drag Selection Overlay View (GPU CAShapeLayer, 120fps)

private final class SelectionOverlayView: NSView {
    private let dimLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()

    private let badgeLabel: NSTextField = {
        let tf = NSTextField(labelWithString: "")
        tf.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        tf.textColor = .white
        tf.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 0.85)
        tf.drawsBackground = true
        tf.alignment = .center
        tf.wantsLayer = true
        tf.layer?.cornerRadius = 5
        tf.layer?.masksToBounds = true
        tf.isHidden = true
        return tf
    }()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        dimLayer.frame = bounds
        dimLayer.fillRule = .evenOdd
        dimLayer.fillColor = NSColor(calibratedWhite: 0, alpha: 0.24).cgColor
        layer?.addSublayer(dimLayer)

        borderLayer.frame = bounds
        borderLayer.fillColor = nil
        borderLayer.strokeColor = NSColor.systemBlue.cgColor
        borderLayer.lineWidth = 1.8
        layer?.addSublayer(borderLayer)

        addSubview(badgeLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var selectionRect: NSRect = .zero {
        didSet {
            updateLayers()
            updateBadge()
        }
    }

    private func updateLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if selectionRect.width > 1, selectionRect.height > 1 {
            let dimPath = CGMutablePath()
            dimPath.addRect(bounds)
            dimPath.addRect(selectionRect)
            dimLayer.path = dimPath
            borderLayer.path = CGPath(rect: selectionRect.insetBy(dx: -0.5, dy: -0.5), transform: nil)
        } else {
            dimLayer.path = nil
            borderLayer.path = nil
        }
        CATransaction.commit()
    }

    private func updateBadge() {
        guard selectionRect.width > 1, selectionRect.height > 1 else {
            badgeLabel.isHidden = true
            return
        }
        badgeLabel.stringValue = " \(Int(selectionRect.width)) × \(Int(selectionRect.height)) "
        badgeLabel.sizeToFit()
        let badgeW = badgeLabel.frame.width + 8
        let badgeH = badgeLabel.frame.height + 4

        var badgeX = selectionRect.minX
        var badgeY = selectionRect.maxY + 6
        if badgeY + badgeH > bounds.maxY - 6 {
            badgeY = max(bounds.minY + 6, selectionRect.minY - badgeH - 6)
        }
        if badgeX + badgeW > bounds.maxX - 6 {
            badgeX = bounds.maxX - badgeW - 6
        }
        badgeLabel.frame = NSRect(x: badgeX, y: badgeY, width: badgeW, height: badgeH)
        badgeLabel.isHidden = false
    }
}

// MARK: - Option + Left Click Drag Capture & Interactive Screen Capture

@MainActor
final class ScreenCaptureManager {
    static let shared = ScreenCaptureManager()

    private let optionClickKey = "DeskPortal.Capture.OptionLeftClick.v1"
    private let autoPinKey = "DeskPortal.Capture.AutoPin.v1"

    var isOptionLeftClickEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isOptionLeftClickEnabled, forKey: optionClickKey)
            updateMouseMonitor()
        }
    }

    var autoPinAfterCapture: Bool {
        didSet {
            UserDefaults.standard.set(autoPinAfterCapture, forKey: autoPinKey)
        }
    }

    private var eventTap: CFMachPort?
    private var eventTapRunLoopSource: CFRunLoopSource?
    private var isTapInterceptingDrag: Bool = false
    private var tapRetryTimer: Timer?

    /// True when the active CGEventTap is installed and swallowing Option+Left-Drag events.
    var isActiveInterceptionEnabled: Bool {
        eventTap != nil
    }

    private var globalMouseDownMonitor: Any?
    private var localMouseDownMonitor: Any?

    // Active drag-to-capture state
    private var isDraggingCapture: Bool = false
    private var dragStartScreenPoint: NSPoint = .zero
    private var overlayWindow: NSWindow?
    private var overlayView: SelectionOverlayView?
    private var dragGlobalMonitor: Any?
    private var dragLocalMonitor: Any?
    private var upGlobalMonitor: Any?
    private var upLocalMonitor: Any?
    private var escGlobalMonitor: Any?
    private var escLocalMonitor: Any?
    private var dragTimeoutWorkItem: DispatchWorkItem?

    private var isCapturing: Bool = false

    private init() {
        self.isOptionLeftClickEnabled = UserDefaults.standard.object(forKey: optionClickKey) as? Bool ?? true
        self.autoPinAfterCapture = UserDefaults.standard.object(forKey: autoPinKey) as? Bool ?? true
        updateMouseMonitor()
    }

    func checkAccessibilityPermission(prompt: Bool) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    func updateMouseMonitor() {
        tearDownEventTap()
        tapRetryTimer?.invalidate()
        tapRetryTimer = nil

        if let g = globalMouseDownMonitor {
            NSEvent.removeMonitor(g)
            globalMouseDownMonitor = nil
        }
        if let l = localMouseDownMonitor {
            NSEvent.removeMonitor(l)
            localMouseDownMonitor = nil
        }

        guard isOptionLeftClickEnabled else { return }

        // Prefer active CGEventTap so Option+Left-Drag events are swallowed and
        // never leak to underlying apps (preventing accidental text selection / clicks).
        if installActiveEventTap() {
            return
        }

        // Fallback when Accessibility permission is not yet granted:
        // keep passive NSEvent monitors working and auto-upgrade once granted.
        globalMouseDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard flags == .option else { return }
            let startPt = NSEvent.mouseLocation
            Task { @MainActor in
                self?.beginDragCapture(at: startPt, drivenByEventTap: false)
            }
        }

        localMouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags == .option {
                let startPt = NSEvent.mouseLocation
                Task { @MainActor in
                    self?.beginDragCapture(at: startPt, drivenByEventTap: false)
                }
                return nil
            }
            return event
        }

        tapRetryTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isOptionLeftClickEnabled, self.eventTap == nil else { return }
                if AXIsProcessTrusted() {
                    self.updateMouseMonitor()
                }
            }
        }
    }

    private func installActiveEventTap() -> Bool {
        let mask: CGEventMask =
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.keyDown.rawValue)

        let callback: CGEventTapCallBack = { proxy, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let manager = Unmanaged<ScreenCaptureManager>.fromOpaque(userInfo).takeUnretainedValue()
            return MainActor.assumeIsolated {
                manager.handleEventTap(proxy: proxy, type: type, event: event)
            }
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.eventTap = tap
        self.eventTapRunLoopSource = source
        return true
    }

    private func tearDownEventTap() {
        isTapInterceptingDrag = false
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        if let source = eventTapRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            eventTapRunLoopSource = nil
        }
    }

    private func cocoaPoint(from cgPoint: CGPoint) -> NSPoint {
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        return NSPoint(x: cgPoint.x, y: primaryHeight - cgPoint.y)
    }

    private func handleEventTap(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        switch type {
        case .leftMouseDown:
            guard !isTapInterceptingDrag, !isCapturing, !SnipasteOverlayController.shared.isActive else {
                return Unmanaged.passUnretained(event)
            }
            let relevantMask: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand]
            guard event.flags.intersection(relevantMask) == .maskAlternate else {
                return Unmanaged.passUnretained(event)
            }
            isTapInterceptingDrag = true
            let pt = cocoaPoint(from: event.location)
            DispatchQueue.main.async { [weak self] in
                self?.beginDragCapture(at: pt, drivenByEventTap: true)
            }
            return nil

        case .leftMouseDragged:
            guard isTapInterceptingDrag else {
                return Unmanaged.passUnretained(event)
            }
            let pt = cocoaPoint(from: event.location)
            DispatchQueue.main.async { [weak self] in
                self?.updateDragCapture(to: pt)
            }
            return nil

        case .leftMouseUp:
            guard isTapInterceptingDrag else {
                return Unmanaged.passUnretained(event)
            }
            isTapInterceptingDrag = false
            let pt = cocoaPoint(from: event.location)
            DispatchQueue.main.async { [weak self] in
                self?.finishDragCapture(at: pt)
            }
            return nil

        case .keyDown:
            guard isTapInterceptingDrag else {
                return Unmanaged.passUnretained(event)
            }
            if event.getIntegerValueField(.keyboardEventKeycode) == 53 { // Esc
                isTapInterceptingDrag = false
                DispatchQueue.main.async { [weak self] in
                    self?.cancelDragCapture()
                }
                return nil
            }
            return Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    // MARK: - Single-Drag Option + Left Click Capture

    private func beginDragCapture(at startPoint: NSPoint, drivenByEventTap: Bool) {
        guard !isDraggingCapture, !isCapturing else { return }
        isDraggingCapture = true
        dragStartScreenPoint = startPoint

        // Find the screen where the mouse clicked
        let targetScreen = NSScreen.screens.first(where: { NSMouseInRect(startPoint, $0.frame, false) })
            ?? NSScreen.main
        let screenFrame = targetScreen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let win = NSWindow(
            contentRect: screenFrame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = false
        win.ignoresMouseEvents = true
        win.level = .screenSaver
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let view = SelectionOverlayView(frame: NSRect(origin: .zero, size: screenFrame.size))
        win.contentView = view
        win.orderFrontRegardless()

        self.overlayWindow = win
        self.overlayView = view

        if !drivenByEventTap {
            dragGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] _ in
                let pt = NSEvent.mouseLocation
                Task { @MainActor in self?.updateDragCapture(to: pt) }
            }
            dragLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDragged) { [weak self] event in
                let pt = NSEvent.mouseLocation
                Task { @MainActor in self?.updateDragCapture(to: pt) }
                return event
            }

            upGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
                let pt = NSEvent.mouseLocation
                Task { @MainActor in self?.finishDragCapture(at: pt) }
            }
            upLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
                let pt = NSEvent.mouseLocation
                Task { @MainActor in self?.finishDragCapture(at: pt) }
                return event
            }

            escGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == 53 { // Esc
                    Task { @MainActor in self?.cancelDragCapture() }
                }
            }
            escLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == 53 {
                    Task { @MainActor in self?.cancelDragCapture() }
                    return nil
                }
                return event
            }
        }
        // Safety timeout in case mouseUp is swallowed by a space switch or secure prompt
        let timeout = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.cancelDragCapture() }
        }
        dragTimeoutWorkItem = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 20.0, execute: timeout)
    }

    private func updateDragCapture(to currentPoint: NSPoint) {
        guard isDraggingCapture, let win = overlayWindow, let view = overlayView else { return }
        let globalRect = makeRect(from: dragStartScreenPoint, to: currentPoint)
        let localRect = NSRect(
            x: globalRect.origin.x - win.frame.origin.x,
            y: globalRect.origin.y - win.frame.origin.y,
            width: globalRect.width,
            height: globalRect.height
        )
        view.selectionRect = localRect
    }

    private func finishDragCapture(at endPoint: NSPoint) {
        guard isDraggingCapture else { return }
        let cocoaRect = makeRect(from: dragStartScreenPoint, to: endPoint)
        cleanupDragOverlay()

        // Ignore tiny accidental clicks (< 8x8 px)
        guard cocoaRect.width >= 8, cocoaRect.height >= 8 else { return }
        guard !isCapturing else { return }
        isCapturing = true

        // Wait one brief frame so overlay disappears completely before capturing
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 35_000_000)
            guard let self else { return }
            let image = await DirectScreenCapturer.captureRegion(cocoaRect: cocoaRect)
            self.isCapturing = false
            if let img = image {
                self.deliverCapturedImage(img, shouldPin: self.autoPinAfterCapture)
            }
        }
    }

    private func cancelDragCapture() {
        cleanupDragOverlay()
    }

    private func cleanupDragOverlay() {
        isDraggingCapture = false
        isTapInterceptingDrag = false
        dragTimeoutWorkItem?.cancel()
        dragTimeoutWorkItem = nil
        overlayWindow?.orderOut(nil)
        overlayWindow = nil
        overlayView = nil
        for monitor in [dragGlobalMonitor, dragLocalMonitor, upGlobalMonitor, upLocalMonitor, escGlobalMonitor, escLocalMonitor] {
            if let m = monitor { NSEvent.removeMonitor(m) }
        }
        dragGlobalMonitor = nil
        dragLocalMonitor = nil
        upGlobalMonitor = nil
        upLocalMonitor = nil
        escGlobalMonitor = nil
        escLocalMonitor = nil
    }

    private func makeRect(from a: NSPoint, to b: NSPoint) -> NSRect {
        NSRect(
            x: min(a.x, b.x),
            y: min(a.y, b.y),
            width: abs(b.x - a.x),
            height: abs(b.y - a.y)
        )
    }

    // MARK: - Option + A Snipaste-Style Frozen-Screen Capture

    func triggerInteractiveCapture() {
        SnipasteOverlayController.shared.startInteractiveCapture(
            onPin: { [weak self] img in
                self?.deliverCapturedImage(img, shouldPin: true)
            },
            onCopy: { [weak self] img in
                self?.deliverCapturedImage(img, shouldPin: false)
            },
            onOCR: { img in
                OCRService.recognizeText(from: img) { result in
                    Task { @MainActor in
                        if case .success(let text) = result {
                            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty {
                                let pb = NSPasteboard.general
                                pb.clearContents()
                                pb.setString(trimmed, forType: .string)
                                ClipboardStore.shared.addText(trimmed, silentIfDuplicate: true)
                            }
                        }
                    }
                }
            },
            onSave: { img in
                guard let tiff = img.tiffRepresentation,
                      let rep = NSBitmapImageRep(data: tiff),
                      let pngData = rep.representation(using: .png, properties: [:]) else { return }
                let f = DateFormatter()
                f.dateFormat = "yyyyMMdd-HHmmss"
                let panel = NSSavePanel()
                panel.nameFieldStringValue = "Screenshot-\(f.string(from: Date())).png"
                panel.canCreateDirectories = true
                panel.prompt = L10n.shared.t("保存截图", "Save Screenshot")
                NSApp.activate(ignoringOtherApps: true)
                if panel.runModal() == .OK, let url = panel.url {
                    try? pngData.write(to: url)
                }
            }
        )
    }

    /// Directly writes the freshly captured image to pasteboard, adds to ClipboardStore, and optionally pins it.
    /// Never reads back from pasteboard, making "previous screenshot" bugs impossible.
    private func deliverCapturedImage(_ img: NSImage, shouldPin: Bool) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([img])
        ClipboardStore.shared.addImage(img, silentIfDuplicate: false)

        if shouldPin {
            let pinKey = "capture-\(UUID().uuidString)"
            ImagePreviewWindowController.shared.show(
                key: pinKey,
                title: L10n.shared.t("截屏贴图", "Screenshot Pin"),
                image: img,
                onCopy: {
                    let p = NSPasteboard.general
                    p.clearContents()
                    p.writeObjects([img])
                },
                onRequestSave: {
                    if let latest = ClipboardStore.shared.entries.first, latest.kind == .image {
                        PortalWindowManager.shared.saveClipboardImageQuickly(latest)
                    }
                }
            )
        }
    }
}
