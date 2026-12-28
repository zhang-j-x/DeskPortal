import AppKit
import SwiftUI
import ServiceManagement

@main
struct DeskPortalMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory) // Menu bar + desktop windows only (no Dock clutter)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private weak var loginMenuItem: NSMenuItem?
    private weak var optClickMenuItem: NSMenuItem?
    private weak var autoPinMenuItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenuForStandardShortcuts()
        setupStatusBar()
        PortalWindowManager.shared.start()

        NotificationCenter.default.addObserver(
            forName: .deskPortalLanguageChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.rebuildMenu()
            }
        }

        NotificationCenter.default.addObserver(
            forName: .deskPortalHotKeysChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.rebuildMenu()
            }
        }

        // Quick peek / dismiss desktop panel (default Option + D)
        GlobalHotKeyManager.shared.registerOptionD {
            Task { @MainActor in
                PortalWindowManager.shared.toggleQuickPeek()
            }
        }

        // Snipaste-style freeze-screen screenshot (default Option + A)
        GlobalHotKeyManager.shared.registerOptionA {
            Task { @MainActor in
                ScreenCaptureManager.shared.triggerInteractiveCapture()
            }
        }

        // Touch shared singleton once to initialize Option + Left-Drag monitor (avoid duplicate updateMouseMonitor)
        if ScreenCaptureManager.shared.isOptionLeftClickEnabled {
            _ = ScreenCaptureManager.shared.checkAccessibilityPermission(prompt: false)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        GlobalHotKeyManager.shared.unregisterAll()
    }

    /// Accessory (LSUIElement) apps still need a mainMenu with App menu at index 0 and Edit menu at index 1
    /// so every NSTextField / NSTextView across all windows/panels responds to Cmd+C/V/X/A/Z.
    private func setupMainMenuForStandardShortcuts() {
        let mainMenu = NSMenu()

        // Index 0: Application menu (required by macOS so Edit menu at index 1 routes key equivalents)
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "DeskPortal")
        appMenu.addItem(withTitle: "Quit DeskPortal", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Index 1: Edit menu
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "rectangle.grid.2x2.fill", accessibilityDescription: "DeskPortal")
        }
        statusItem = item
        rebuildMenu()
    }

    private func rebuildMenu() {
        let t = L10n.shared.t
        let menu = NSMenu()
        let capKey = GlobalHotKeyManager.shared.captureBinding?.displayString ?? t("未设置", "Off")
        let peekKey = GlobalHotKeyManager.shared.quickPeekBinding?.displayString ?? t("未设置", "Off")
        menu.addItem(NSMenuItem(title: t("冻屏框选截屏 (\(capKey))", "Freeze & Capture (\(capKey))"), action: #selector(startCapture), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: t("一键呼出 / 退回底层 (\(peekKey))", "Quick Peek / Dismiss (\(peekKey))"), action: #selector(toggleQuickPeek), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: t("显示 / 隐藏所有映射区", "Show / Hide All Portals"), action: #selector(toggleAll), keyEquivalent: "h"))
        menu.addItem(NSMenuItem(title: t("新建桌面映射区", "New Desktop Portal"), action: #selector(newPortal), keyEquivalent: "n"))
        menu.addItem(NSMenuItem(title: t("刷新所有目录", "Reload All Folders"), action: #selector(reloadAll), keyEquivalent: "r"))
        menu.addItem(NSMenuItem.separator())

        menu.addItem(NSMenuItem(title: t("快捷键设置…", "Shortcut Settings…"), action: #selector(openShortcutSettings), keyEquivalent: ","))

        let optClickItem = NSMenuItem(title: t("启用 Option + 左键拖拽截屏", "Option + Left-Drag Screenshot"), action: #selector(toggleOptionClickCapture), keyEquivalent: "")
        optClickItem.state = ScreenCaptureManager.shared.isOptionLeftClickEnabled ? .on : .off
        menu.addItem(optClickItem)
        self.optClickMenuItem = optClickItem

        let autoPinItem = NSMenuItem(title: t("截屏后自动贴图到屏幕", "Auto-Pin After Screenshot"), action: #selector(toggleAutoPinCapture), keyEquivalent: "")
        autoPinItem.state = ScreenCaptureManager.shared.autoPinAfterCapture ? .on : .off
        menu.addItem(autoPinItem)
        self.autoPinMenuItem = autoPinItem

        let loginItem = NSMenuItem(title: t("开机自动启动", "Launch at Login"), action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        loginItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        menu.addItem(loginItem)
        self.loginMenuItem = loginItem

        // Language submenu
        let langParent = NSMenuItem(title: t("语言 / Language", "Language / 语言"), action: nil, keyEquivalent: "")
        let langSub = NSMenu()
        for lang in AppLanguage.allCases {
            let item = NSMenuItem(title: lang.displayName, action: #selector(selectLanguage(_:)), keyEquivalent: "")
            item.representedObject = lang.rawValue
            item.state = (L10n.shared.language == lang) ? .on : .off
            langSub.addItem(item)
        }
        langParent.submenu = langSub
        menu.addItem(langParent)

        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: t("退出 DeskPortal", "Quit DeskPortal"), action: #selector(quitApp), keyEquivalent: "q"))

        menu.delegate = self
        statusItem?.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        let t = L10n.shared.t
        let optEnabled = ScreenCaptureManager.shared.isOptionLeftClickEnabled
        if optEnabled && !ScreenCaptureManager.shared.isActiveInterceptionEnabled {
            ScreenCaptureManager.shared.updateMouseMonitor()
        }
        optClickMenuItem?.state = optEnabled ? .on : .off
        if optEnabled && !ScreenCaptureManager.shared.isActiveInterceptionEnabled {
            optClickMenuItem?.title = t("启用 Option + 左键拖拽截屏（需重新授权辅助功能防误选）", "Option + Left-Drag Screenshot (Re-grant Accessibility)")
        } else {
            optClickMenuItem?.title = t("启用 Option + 左键拖拽截屏", "Option + Left-Drag Screenshot")
        }
        autoPinMenuItem?.state = ScreenCaptureManager.shared.autoPinAfterCapture ? .on : .off
        loginMenuItem?.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
    }

    @objc private func selectLanguage(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let lang = AppLanguage(rawValue: raw) {
            L10n.shared.language = lang
        }
    }

    @objc private func startCapture() {
        ScreenCaptureManager.shared.triggerInteractiveCapture()
    }

    @objc private func openShortcutSettings() {
        ShortcutSettingsWindowController.shared.show()
    }

    @objc private func toggleQuickPeek() {
        PortalWindowManager.shared.toggleQuickPeek()
    }

    @objc private func newPortal() {
        PortalWindowManager.shared.createNewPortal()
    }

    @objc private func toggleAll() {
        PortalWindowManager.shared.toggleAllVisibility()
    }

    @objc private func reloadAll() {
        PortalWindowManager.shared.reloadAll()
    }

    @objc private func toggleOptionClickCapture() {
        let next = !ScreenCaptureManager.shared.isOptionLeftClickEnabled
        ScreenCaptureManager.shared.isOptionLeftClickEnabled = next
        rebuildMenu()
        if next {
            let trusted = ScreenCaptureManager.shared.checkAccessibilityPermission(prompt: true)
            if !trusted {
                let alert = NSAlert()
                alert.messageText = L10n.shared.t("需要「辅助功能」权限", "Accessibility Permission Required")
                alert.informativeText = L10n.shared.t(
                    "在任意应用中使用「Option + 鼠标左键」拖拽截屏，需要在「系统设置 → 隐私与安全性 → 辅助功能」中勾选 DeskPortal。",
                    "To use Option + Left-Drag screenshot globally, please enable DeskPortal in System Settings → Privacy & Security → Accessibility."
                )
                alert.runModal()
            }
        }
    }

    @objc private func toggleAutoPinCapture() {
        ScreenCaptureManager.shared.autoPinAfterCapture.toggle()
        rebuildMenu()
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            switch SMAppService.mainApp.status {
            case .enabled:
                try SMAppService.mainApp.unregister()
            case .requiresApproval:
                SMAppService.openSystemSettingsLoginItems()
            default:
                try SMAppService.mainApp.register()
                if SMAppService.mainApp.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
            rebuildMenu()
        } catch {
            let alert = NSAlert()
            alert.messageText = L10n.shared.t("设置开机自启失败", "Failed to Update Launch at Login")
            alert.informativeText = L10n.shared.t(
                "请先将 DeskPortal.app 拖入「应用程序」文件夹后再开启。\n(\(error.localizedDescription))",
                "Please move DeskPortal.app into /Applications first.\n(\(error.localizedDescription))"
            )
            alert.runModal()
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
