import SwiftUI
import AppKit
import DeskPortalCore

// MARK: - Side-by-Side Dual Note Diff Window (Precomputed Off-Main-Thread Inline Diff)

@MainActor
final class DiffWindowController: NSObject, NSWindowDelegate {
    static let shared = DiffWindowController()
    private var panel: NSPanel?

    func show(initialLeftID: UUID? = nil, initialRightID: UUID? = nil) {
        if let existing = panel, existing.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let w: CGFloat = min(1060, screen.width * 0.82)
        let h: CGFloat = min(660, screen.height * 0.78)
        let rect = NSRect(x: screen.midX - w / 2, y: screen.midY - h / 2, width: w, height: h)

        let p = FloatingPinPanel(
            contentRect: rect,
            styleMask: [.borderless, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.minSize = NSSize(width: 640, height: 380)
        p.isMovableByWindowBackground = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.appearance = NSAppearance(named: .darkAqua)
        p.isReleasedWhenClosed = false
        p.delegate = self

        let view = SideBySideDiffView(
            initialLeftID: initialLeftID,
            initialRightID: initialRightID,
            onClose: { [weak p] in p?.close() }
        )
        let hosting = NSHostingView(rootView: view)
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = 14
        hosting.layer?.masksToBounds = true
        p.contentView = hosting
        panel = p

        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if let closing = notification.object as? NSPanel {
            closing.contentView = nil
        }
        panel = nil
    }
}

private struct SideBySideDiffView: View {
    let initialLeftID: UUID?
    let initialRightID: UUID?
    let onClose: () -> Void

    @ObservedObject private var editor = EditorStore.shared
    @ObservedObject private var l10n = L10n.shared
    @State private var leftID: UUID?
    @State private var rightID: UUID?
    @State private var onlyShowChanges = false
    @State private var cachedRows: [SideBySideDiffRow] = []
    @State private var diffTask: Task<Void, Never>?

    private var leftNote: ScratchNote? {
        editor.notes.first(where: { $0.id == leftID }) ?? editor.notes.first
    }

    private var rightNote: ScratchNote? {
        editor.notes.first(where: { $0.id == rightID }) ?? (editor.notes.count > 1 ? editor.notes[1] : editor.notes.first)
    }

    private var diffSignature: String {
        "\(leftNote?.id.uuidString ?? "")|\(leftNote?.updatedAt.timeIntervalSince1970 ?? 0)|\(rightNote?.id.uuidString ?? "")|\(rightNote?.updatedAt.timeIntervalSince1970 ?? 0)"
    }

    private var visibleRows: [SideBySideDiffRow] {
        onlyShowChanges ? cachedRows.filter { $0.kind != .unchanged } : cachedRows
    }

    private func recomputeDiffAsync() {
        diffTask?.cancel()
        let leftText = leftNote?.content ?? ""
        let rightText = rightNote?.content ?? ""
        diffTask = Task.detached(priority: .userInitiated) {
            let computed = TextDiffEngine.computeSideBySide(left: leftText, right: rightText)
            if !Task.isCancelled {
                await MainActor.run {
                    cachedRows = computed
                }
            }
        }
    }

    var body: some View {
        let rows = cachedRows
        let addedCnt = rows.filter { $0.kind == .added }.count
        let removedCnt = rows.filter { $0.kind == .removed }.count
        let modifiedCnt = rows.filter { $0.kind == .modified }.count

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.left.arrow.right.square")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.cyan)
                Text(l10n.t("双草稿差异对比 (Diff)", "Side-by-Side Diff"))
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)

                Spacer()

                Button {
                    if let lid = leftNote?.id { editor.formatJSON(noteID: lid) }
                    if let rid = rightNote?.id, rid != leftNote?.id { editor.formatJSON(noteID: rid) }
                } label: {
                    Label(l10n.t("格式化两侧 JSON", "Format Both JSON"), systemImage: "curlybraces")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(Color.white.opacity(0.09))
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)

                Toggle(l10n.t("仅看差异", "Changes only"), isOn: $onlyShowChanges)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.85))

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.08))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color(red: 0.14, green: 0.15, blue: 0.19))

            // Compact 36pt dual note pickers
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    Text(l10n.t("左侧 (旧):", "Left:"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Picker("Left", selection: Binding(
                        get: { leftNote?.id ?? UUID() },
                        set: { leftID = $0 }
                    )) {
                        ForEach(editor.notes) { n in
                            Text(n.title).tag(n.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 260)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity)

                Rectangle().fill(Color.white.opacity(0.12)).frame(width: 1, height: 18)

                HStack(spacing: 6) {
                    Text(l10n.t("右侧 (新):", "Right:"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Picker("Right", selection: Binding(
                        get: { rightNote?.id ?? UUID() },
                        set: { rightID = $0 }
                    )) {
                        ForEach(editor.notes) { n in
                            Text(n.title).tag(n.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 260)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity)
            }
            .frame(height: 36)
            .background(Color(red: 0.12, green: 0.13, blue: 0.17))

            Divider().opacity(0.2)

            if visibleRows.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 28))
                        .foregroundStyle(.green.opacity(0.8))
                    Text(l10n.t("两份文本内容完全一致", "Both notes are identical"))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visibleRows) { row in
                            diffRowView(row)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }

            HStack(spacing: 12) {
                Text("+\(addedCnt) \(l10n.t("新增", "added"))")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.green)
                Text("-\(removedCnt) \(l10n.t("删除", "removed"))")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.red.opacity(0.9))
                Text("~\(modifiedCnt) \(l10n.t("修改", "modified"))")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.orange)
                Spacer()
                Text("Esc \(l10n.t("关闭", "to close"))")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background(Color(red: 0.14, green: 0.15, blue: 0.19))
        }
        .background(Color(red: 0.11, green: 0.12, blue: 0.15))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        )
        .onAppear {
            if leftID == nil { leftID = initialLeftID ?? editor.notes.first?.id }
            if rightID == nil {
                rightID = initialRightID ?? (editor.notes.count > 1 ? editor.notes[1].id : editor.notes.first?.id)
            }
            recomputeDiffAsync()
        }
        .onChange(of: diffSignature) { _ in
            recomputeDiffAsync()
        }
        .onDisappear {
            diffTask?.cancel()
        }
        .background(
            Button("") { onClose() }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
        )
    }

    private func diffRowView(_ row: SideBySideDiffRow) -> some View {
        let leftBg: Color = {
            switch row.kind {
            case .removed, .modified: return Color.red.opacity(0.16)
            case .added: return Color.white.opacity(0.02)
            case .unchanged: return Color.clear
            }
        }()
        let rightBg: Color = {
            switch row.kind {
            case .added, .modified: return Color.green.opacity(0.16)
            case .removed: return Color.white.opacity(0.02)
            case .unchanged: return Color.clear
            }
        }()

        return HStack(spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                Text(row.leftLineNumber.map(String.init) ?? "")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.32))
                    .frame(width: 34, alignment: .trailing)
                Text(row.kind == .removed || row.kind == .modified ? "-" : " ")
                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.red.opacity(0.85))
                Text(attributedFromSegments(row.leftSegments, highlightBg: Color.red.opacity(0.58)))
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(leftBg)
            .frame(maxWidth: .infinity)

            Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)

            HStack(alignment: .top, spacing: 8) {
                Text(row.rightLineNumber.map(String.init) ?? "")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.32))
                    .frame(width: 34, alignment: .trailing)
                Text(row.kind == .added || row.kind == .modified ? "+" : " ")
                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.green.opacity(0.9))
                Text(attributedFromSegments(row.rightSegments, highlightBg: Color.green.opacity(0.55)))
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(rightBg)
            .frame(maxWidth: .infinity)
        }
    }

    private func attributedFromSegments(_ segments: [DiffSegment], highlightBg: Color) -> AttributedString {
        guard !segments.isEmpty else { return AttributedString(" ") }
        var result = AttributedString()
        for seg in segments {
            var part = AttributedString(seg.text.isEmpty ? " " : seg.text)
            part.foregroundColor = seg.isChanged ? .white : Color.white.opacity(0.86)
            if seg.isChanged {
                part.backgroundColor = highlightBg
                part.font = .system(size: 12, weight: .semibold, design: .monospaced)
            }
            result.append(part)
        }
        return result
    }
}
