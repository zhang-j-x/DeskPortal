import SwiftUI
import AppKit
import Carbon

// MARK: - Configurable Global Shortcut Model

struct HotKeyBinding: Codable, Equatable {
    var keyCode: UInt32
    var carbonModifiers: UInt32

    static let defaultQuickPeek = HotKeyBinding(keyCode: UInt32(kVK_ANSI_D), carbonModifiers: UInt32(optionKey))
    static let defaultCapture = HotKeyBinding(keyCode: UInt32(kVK_ANSI_A), carbonModifiers: UInt32(optionKey))

    var displayString: String {
        var parts: [String] = []
        if (carbonModifiers & UInt32(controlKey)) != 0 { parts.append("⌃") }
        if (carbonModifiers & UInt32(optionKey)) != 0 { parts.append("⌥") }
        if (carbonModifiers & UInt32(shiftKey)) != 0 { parts.append("⇧") }
        if (carbonModifiers & UInt32(cmdKey)) != 0 { parts.append("⌘") }
        parts.append(Self.keyCodeToString(keyCode))
        return parts.joined()
    }

    static func from(event: NSEvent) -> HotKeyBinding? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var carbonMods: UInt32 = 0
        if flags.contains(.command) { carbonMods |= UInt32(cmdKey) }
        if flags.contains(.option) { carbonMods |= UInt32(optionKey) }
        if flags.contains(.control) { carbonMods |= UInt32(controlKey) }
        if flags.contains(.shift) { carbonMods |= UInt32(shiftKey) }

        // Require at least one non-shift modifier (Cmd/Option/Ctrl) or a Function key (F1-F12)
        let code = UInt32(event.keyCode)
        let isFunctionKey = Self.functionKeyCodes.contains(code)
        let hasPrimaryMod = (carbonMods & UInt32(cmdKey | optionKey | controlKey)) != 0
        guard hasPrimaryMod || isFunctionKey else { return nil }
        // Ignore pure modifier keys
        guard !Self.modifierOnlyKeyCodes.contains(code) else { return nil }

        return HotKeyBinding(keyCode: code, carbonModifiers: carbonMods)
    }

    private static let modifierOnlyKeyCodes: Set<UInt32> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]
    private static let functionKeyCodes: Set<UInt32> = [
        UInt32(kVK_F1), UInt32(kVK_F2), UInt32(kVK_F3), UInt32(kVK_F4),
        UInt32(kVK_F5), UInt32(kVK_F6), UInt32(kVK_F7), UInt32(kVK_F8),
        UInt32(kVK_F9), UInt32(kVK_F10), UInt32(kVK_F11), UInt32(kVK_F12)
    ]

    private static func keyCodeToString(_ code: UInt32) -> String {
        switch Int(code) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Grave: return "`"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        default: return "Key(\(code))"
        }
    }
}

extension Notification.Name {
    static let deskPortalHotKeysChanged = Notification.Name("DeskPortalHotKeysChanged")
}

// MARK: - Shortcut Settings Panel

@MainActor
final class ShortcutSettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = ShortcutSettingsWindowController()
    private var panel: NSPanel?

    private override init() { super.init() }

    func show() {
        if let existing = panel, existing.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let rect = NSRect(x: 0, y: 0, width: 420, height: 265)
        let p = NSPanel(
            contentRect: rect,
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.title = L10n.shared.t("快捷键设置", "Shortcut Settings")
        p.titlebarAppearsTransparent = true
        p.isMovableByWindowBackground = true
        p.level = .floating
        p.isReleasedWhenClosed = false
        p.delegate = self
        p.center()

        let hosting = NSHostingView(rootView: ShortcutSettingsView(onClose: { [weak p] in
            p?.close()
        }))
        p.contentView = hosting
        self.panel = p

        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        panel?.contentView = nil
        panel = nil
    }
}

private struct ShortcutSettingsView: View {
    let onClose: () -> Void
    @ObservedObject private var hotKeys = GlobalHotKeyManager.shared
    @ObservedObject private var l10n = L10n.shared
    @State private var recordingTarget: RecordingTarget?
    @State private var keyMonitor: Any?
    @State private var conflictHint: String?

    enum RecordingTarget {
        case capture
        case quickPeek
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "keyboard")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text(l10n.t("全局快捷键设置", "Global Shortcut Settings"))
                        .font(.system(size: 14, weight: .semibold))
                    Text(l10n.t("点击右侧按钮后直接按下新的组合键（如 ⌘⇧A / F1），按 Esc 取消", "Click a recorder and press your new shortcut (e.g. ⌘⇧A / F1); Esc to cancel"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            VStack(spacing: 10) {
                shortcutRow(
                    title: l10n.t("冻屏框选截屏（Snipaste 模式）", "Freeze & Region Screenshot"),
                    subtitle: l10n.t("松开左键即原位贴图并弹出标注栏", "Release left click to pin in place with edit bar"),
                    binding: hotKeys.captureBinding,
                    target: .capture
                )

                Divider().opacity(0.35)

                shortcutRow(
                    title: l10n.t("一键呼出 / 退回桌面底层", "Quick Peek / Dismiss Portal"),
                    subtitle: l10n.t("随时将桌面门户置顶或退回底层", "Bring DeskPortal to front or send back to desktop"),
                    binding: hotKeys.quickPeekBinding,
                    target: .quickPeek
                )
            }
            .padding(12)
            .background(Color.primary.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            if let hint = conflictHint {
                Text(hint)
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
            }

            HStack {
                Button(l10n.t("恢复默认", "Reset Defaults")) {
                    stopRecording()
                    hotKeys.resetToDefaults()
                    conflictHint = nil
                }
                .controlSize(.small)

                Spacer()

                Button(l10n.t("完成", "Done")) {
                    stopRecording()
                    onClose()
                }
                .keyboardShortcut(.defaultAction)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 34)
        .padding(.bottom, 16)
        .frame(width: 420)
        .onDisappear {
            stopRecording()
        }
    }

    private func shortcutRow(
        title: String,
        subtitle: String,
        binding: HotKeyBinding?,
        target: RecordingTarget
    ) -> some View {
        let isRecording = (recordingTarget == target)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()

            Button {
                if isRecording {
                    stopRecording()
                } else {
                    startRecording(for: target)
                }
            } label: {
                Text(isRecording
                     ? l10n.t("请按键…", "Press keys…")
                     : (binding?.displayString ?? l10n.t("未设置", "Disabled")))
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isRecording ? .white : (binding == nil ? .secondary : .primary))
                    .frame(minWidth: 78)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(isRecording ? Color.accentColor : Color.primary.opacity(0.08))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(isRecording ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: 0.8)
                    )
            }
            .buttonStyle(.plain)

            if binding != nil && !isRecording {
                Button {
                    switch target {
                    case .capture: hotKeys.setCaptureBinding(nil)
                    case .quickPeek: hotKeys.setQuickPeekBinding(nil)
                    }
                    conflictHint = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(l10n.t("清除快捷键", "Clear shortcut"))
            }
        }
    }

    private func startRecording(for target: RecordingTarget) {
        stopRecording()
        recordingTarget = target
        conflictHint = nil

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Esc cancels recording
                Task { @MainActor in
                    stopRecording()
                }
                return nil
            }
            if let binding = HotKeyBinding.from(event: event) {
                Task { @MainActor in
                    applyRecorded(binding, for: target)
                    stopRecording()
                }
                return nil
            } else {
                Task { @MainActor in
                    conflictHint = l10n.t("请包含 ⌘ / ⌥ / ⌃ 修饰键，或使用 F1–F12 功能键", "Include ⌘ / ⌥ / ⌃ modifier, or use F1–F12")
                }
                return nil
            }
        }
    }

    private func applyRecorded(_ binding: HotKeyBinding, for target: RecordingTarget) {
        switch target {
        case .capture:
            if hotKeys.quickPeekBinding == binding {
                conflictHint = l10n.t("该快捷键与「一键呼出」冲突，请换一个组合", "Conflicts with Quick Peek shortcut")
                return
            }
            hotKeys.setCaptureBinding(binding)
        case .quickPeek:
            if hotKeys.captureBinding == binding {
                conflictHint = l10n.t("该快捷键与「冻屏截屏」冲突，请换一个组合", "Conflicts with Screenshot shortcut")
                return
            }
            hotKeys.setQuickPeekBinding(binding)
        }
        conflictHint = nil
    }

    private func stopRecording() {
        recordingTarget = nil
        if let m = keyMonitor {
            NSEvent.removeMonitor(m)
            keyMonitor = nil
        }
    }
}
