import SwiftUI
import AppKit

// MARK: - Floating Pinned Text Note Window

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

private struct PinnedTextNoteView: View {
    let text: String
    let onCopy: () -> Void
    let onClose: () -> Void
    @ObservedObject private var l10n = L10n.shared
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                Text(l10n.t("贴图便签", "Pinned Note"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                Button {
                    onCopy()
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                } label: {
                    Text(copied ? l10n.t("已复制", "Copied") : l10n.t("复制", "Copy"))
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
        .background(Color(red: 0.08, green: 0.10, blue: 0.16).opacity(0.78))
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
