import Foundation
import Carbon
import AppKit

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

// MARK: - Live Drag Selection Overlay View

private final class SelectionOverlayView: NSView {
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
        addSubview(badgeLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var selectionRect: NSRect = .zero {
        didSet {
            updateBadge()
            needsDisplay = true
        }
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

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        bounds.fill()

        guard selectionRect.width > 1, selectionRect.height > 1 else { return }

        // Dim outside area subtly so selection stands out
        let dimPath = NSBezierPath(rect: bounds)
        dimPath.append(NSBezierPath(rect: selectionRect))
        dimPath.windingRule = .evenOdd
        NSColor(calibratedWhite: 0, alpha: 0.24).setFill()
        dimPath.fill()

        // Crisp selection border
        let border = NSBezierPath(rect: selectionRect.insetBy(dx: -0.5, dy: -0.5))
        NSColor.systemBlue.setStroke()
        border.lineWidth = 1.8
        border.stroke()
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
        if let g = globalMouseDownMonitor {
            NSEvent.removeMonitor(g)
            globalMouseDownMonitor = nil
        }
        if let l = localMouseDownMonitor {
            NSEvent.removeMonitor(l)
            localMouseDownMonitor = nil
        }

        guard isOptionLeftClickEnabled else { return }

        globalMouseDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard flags == .option else { return }
            let startPt = NSEvent.mouseLocation
            Task { @MainActor in
                self?.beginDragCapture(at: startPt)
            }
        }

        localMouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags == .option {
                let startPt = NSEvent.mouseLocation
                Task { @MainActor in
                    self?.beginDragCapture(at: startPt)
                }
                return nil
            }
            return event
        }
    }

    // MARK: - Single-Drag Option + Left Click Capture

    private func beginDragCapture(at startPoint: NSPoint) {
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

        // Convert Cocoa global screen coordinates (origin bottom-left of primary screen)
        // to CoreGraphics coordinates (origin top-left of primary screen) for screencapture -R
        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.main?.frame.height
            ?? 900
        let cgX = Int(round(cocoaRect.minX))
        let cgY = Int(round(primaryHeight - cocoaRect.maxY))
        let cgW = Int(round(cocoaRect.width))
        let cgH = Int(round(cocoaRect.height))

        // Wait one brief frame so overlay disappears completely before capture
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            self?.runScreenCapture(arguments: ["-x", "-c", "-R", "\(cgX),\(cgY),\(cgW),\(cgH)"])
        }
    }

    private func cancelDragCapture() {
        cleanupDragOverlay()
    }

    private func cleanupDragOverlay() {
        isDraggingCapture = false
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

    // MARK: - Option + A System Interactive Capture

    func triggerInteractiveCapture() {
        runScreenCapture(arguments: ["-i", "-x", "-c"])
    }

    private func runScreenCapture(arguments: [String]) {
        guard !isCapturing else { return }
        isCapturing = true

        let beforeChangeCount = NSPasteboard.general.changeCount

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = arguments
            do {
                try process.run()
                process.waitUntilExit()
            } catch {
                // Ignore launch error
            }

            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isCapturing = false

                let afterChangeCount = NSPasteboard.general.changeCount
                guard afterChangeCount != beforeChangeCount else { return }

                ClipboardStore.shared.pasteCurrentClipboard(silentIfDuplicate: false)

                if self.autoPinAfterCapture,
                   let img = NSImage(pasteboard: NSPasteboard.general) {
                    let pinKey = "capture-\(UUID().uuidString)"
                    ImagePreviewWindowController.shared.show(
                        key: pinKey,
                        title: L10n.shared.t("截屏贴图", "Screenshot Pin"),
                        image: img,
                        onCopy: {
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.writeObjects([img])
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
    }
}
