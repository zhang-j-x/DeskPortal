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
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var launchAtLoginItem: NSMenuItem?
    private var optionClickCaptureItem: NSMenuItem?
    private var autoPinCaptureItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusBar()
        PortalWindowManager.shared.start()

        // Option + D: quick peek / dismiss desktop panel
        GlobalHotKeyManager.shared.registerOptionD {
            Task { @MainActor in
                PortalWindowManager.shared.toggleQuickPeek()
            }
        }

        // Option + A: interactive region screenshot
        GlobalHotKeyManager.shared.registerOptionA {
            Task { @MainActor in
                ScreenCaptureManager.shared.triggerInteractiveCapture()
            }
        }

        // Initialize Option + Left Click capture monitor (prompt accessibility once if enabled)
        if ScreenCaptureManager.shared.isOptionLeftClickEnabled {
            _ = ScreenCaptureManager.shared.checkAccessibilityPermission(prompt: true)
            ScreenCaptureManager.shared.updateMouseMonitor()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        GlobalHotKeyManager.shared.unregisterAll()
    }

    private func setupStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "rectangle.grid.2x2.fill", accessibilityDescription: "DeskPortal")
        }

        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "框选截屏 (⌥A 或 ⌥+左键)", action: #selector(startCapture), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "一键呼出 / 退回底层 (⌥D)", action: #selector(toggleQuickPeek), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "显示 / 隐藏所有映射区", action: #selector(toggleAll), keyEquivalent: "h"))
        menu.addItem(NSMenuItem(title: "新建桌面映射区", action: #selector(newPortal), keyEquivalent: "n"))
        menu.addItem(NSMenuItem(title: "刷新所有目录", action: #selector(reloadAll), keyEquivalent: "r"))
        menu.addItem(NSMenuItem.separator())

        let optClickItem = NSMenuItem(title: "启用 Option + 左键快捷截屏", action: #selector(toggleOptionClickCapture), keyEquivalent: "")
        optClickItem.state = ScreenCaptureManager.shared.isOptionLeftClickEnabled ? .on : .off
        menu.addItem(optClickItem)
        self.optionClickCaptureItem = optClickItem

        let autoPinItem = NSMenuItem(title: "截屏后自动贴图到屏幕", action: #selector(toggleAutoPinCapture), keyEquivalent: "")
        autoPinItem.state = ScreenCaptureManager.shared.autoPinAfterCapture ? .on : .off
        menu.addItem(autoPinItem)
        self.autoPinCaptureItem = autoPinItem

        let loginItem = NSMenuItem(title: "开机自动启动", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        loginItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        menu.addItem(loginItem)
        self.launchAtLoginItem = loginItem

        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "退出 DeskPortal", action: #selector(quitApp), keyEquivalent: "q"))

        item.menu = menu
        statusItem = item
    }

    @objc private func startCapture() {
        ScreenCaptureManager.shared.triggerInteractiveCapture()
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
        optionClickCaptureItem?.state = next ? .on : .off
        if next {
            let trusted = ScreenCaptureManager.shared.checkAccessibilityPermission(prompt: true)
            if !trusted {
                let alert = NSAlert()
                alert.messageText = "需要「辅助功能」权限"
                alert.informativeText = "在任意应用中使用「Option + 鼠标左键」截屏，需要在「系统设置 → 隐私与安全性 → 辅助功能」中勾选 DeskPortal。\n\n（授权前你也可以直接使用 Option + A 截屏）"
                alert.runModal()
            }
        }
    }

    @objc private func toggleAutoPinCapture() {
        let next = !ScreenCaptureManager.shared.autoPinAfterCapture
        ScreenCaptureManager.shared.autoPinAfterCapture = next
        autoPinCaptureItem?.state = next ? .on : .off
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
                launchAtLoginItem?.state = .off
            } else {
                try SMAppService.mainApp.register()
                launchAtLoginItem?.state = .on
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "设置开机自启失败"
            alert.informativeText = "请先将 DeskPortal.app 拖入「应用程序」文件夹后再开启。\n(\(error.localizedDescription))"
            alert.runModal()
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
