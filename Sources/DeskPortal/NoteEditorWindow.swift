import SwiftUI
import AppKit
import DeskPortalCore

// MARK: - Large Floating Text / JSON Editor Window

@MainActor
final class NoteEditorWindowController: NSObject, NSWindowDelegate {
    static let shared = NoteEditorWindowController()
    private var panels: [UUID: NSPanel] = [:]
    private var cascadeIndex: Int = 0

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(
            forName: .deskPortalNoteDeleted,
            object: nil,
            queue: .main
        ) { [weak self] note in
            if let deletedID = note.object as? UUID {
                Task { @MainActor in
                    self?.closeIfOpen(noteID: deletedID)
                }
            }
        }
    }

    func closeIfOpen(noteID: UUID) {
        if let p = panels[noteID] {
            p.close()
        }
    }

    func show(noteID: UUID, onRequestSave: @escaping (ScratchNote) -> Void) {
        if let existing = panels[noteID], existing.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let w: CGFloat = min(760, screen.width * 0.65)
        let h: CGFloat = min(560, screen.height * 0.72)
        let offset = CGFloat((cascadeIndex % 5) * 30)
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
        p.minSize = NSSize(width: 440, height: 320)
        p.isMovableByWindowBackground = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.appearance = NSAppearance(named: .darkAqua)
        p.isReleasedWhenClosed = false
        p.delegate = self

        let view = LargeNoteEditorView(
            noteID: noteID,
            onRequestSave: onRequestSave,
            onClose: { [weak p] in p?.close() }
        )
        let hosting = NSHostingView(rootView: view)
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = 14
        hosting.layer?.masksToBounds = true
        p.contentView = hosting
        panels[noteID] = p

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

private struct LargeNoteEditorView: View {
    let noteID: UUID
    let onRequestSave: (ScratchNote) -> Void
    let onClose: () -> Void

    @ObservedObject private var editor = EditorStore.shared
    @ObservedObject private var l10n = L10n.shared
    @State private var findText = ""
    @State private var replaceText = ""
    @State private var showFindBar = false
    @State private var activeMatchIndex = 0
    @State private var jumpTrigger = 0

    private var currentNote: ScratchNote? {
        editor.notes.first(where: { $0.id == noteID })
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top bar (Zed One Dark minimal style)
            HStack(spacing: 8) {
                Image(systemName: "doc.text")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))

                if let note = currentNote {
                    TextField(l10n.t("标题", "Title"), text: Binding(
                        get: { note.title },
                        set: { editor.updateTitle(noteID: noteID, newTitle: $0) }
                    ))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                }

                Spacer()

                Button {
                    showFindBar.toggle()
                } label: {
                    Label(l10n.t("查找替换", "Find"), systemImage: "magnifyingglass")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(showFindBar ? Color.white.opacity(0.2) : Color.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .keyboardShortcut("f", modifiers: .command)

                Button {
                    editor.formatJSON(noteID: noteID)
                } label: {
                    Label("JSON", systemImage: "curlybraces")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(Color.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(l10n.t("格式化 JSON", "Pretty-print JSON"))

                Button {
                    editor.minifyJSON(noteID: noteID)
                } label: {
                    Text(l10n.t("压缩", "Minify"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(Color.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    editor.copyNoteContent(noteID: noteID)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 26, height: 24)
                        .background(Color.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(l10n.t("复制全文", "Copy all"))

                if let note = currentNote, note.linkedFileURL != nil {
                    Button {
                        editor.saveBackToLinkedFile(noteID: noteID)
                    } label: {
                        Label(l10n.t("回写", "Write"), systemImage: "arrow.down.doc")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.95))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4.5)
                            .background(Color.green.opacity(0.32))
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help(l10n.t("直接回写原文件：\(note.linkedFilePath ?? "")", "Save back to original file"))
                }

                if let note = currentNote {
                    Button {
                        onRequestSave(note)
                    } label: {
                        Label(l10n.t("保存", "Save"), systemImage: "square.and.arrow.down")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4.5)
                            .background(Color.accentColor)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.07))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(red: 0.14, green: 0.15, blue: 0.19))

            if showFindBar {
                let count = editor.matchCount(in: noteID, query: findText)
                HStack(spacing: 6) {
                    TextField(l10n.t("查找内容（回车跳下一个）…", "Find (Enter for next)…"), text: $findText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                        .onChange(of: findText) { _ in
                            activeMatchIndex = 0
                            jumpTrigger += 1
                        }
                        .onSubmit {
                            guard count > 0 else { return }
                            activeMatchIndex = (activeMatchIndex + 1) % count
                            jumpTrigger += 1
                        }

                    Text(findText.isEmpty ? "" : (count > 0 ? "\(((activeMatchIndex % count) + count) % count + 1)/\(count)" : "0/0"))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(count > 0 ? Color.cyan : .secondary)
                        .frame(minWidth: 36)

                    Button {
                        guard count > 0 else { return }
                        activeMatchIndex = (activeMatchIndex - 1 + count) % count
                        jumpTrigger += 1
                    } label: {
                        Image(systemName: "chevron.up")
                    }
                    .controlSize(.small)
                    .disabled(count == 0)

                    Button {
                        guard count > 0 else { return }
                        activeMatchIndex = (activeMatchIndex + 1) % count
                        jumpTrigger += 1
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .controlSize(.small)
                    .disabled(count == 0)

                    TextField(l10n.t("替换为…", "Replace with…"), text: $replaceText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))

                    Button(l10n.t("替换", "Replace")) {
                        editor.replaceMatch(in: noteID, find: findText, at: activeMatchIndex, replaceWith: replaceText)
                        jumpTrigger += 1
                    }
                    .controlSize(.small)
                    .disabled(findText.isEmpty)

                    Button(l10n.t("全部替换", "All")) {
                        editor.replaceAll(in: noteID, find: findText, replaceWith: replaceText)
                    }
                    .controlSize(.small)
                    .disabled(findText.isEmpty)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.black.opacity(0.25))
            }

            Divider().opacity(0.2)

            ZedCodeEditor(
                text: Binding(
                    get: { editor.bindingForContent(noteID: noteID) },
                    set: { editor.updateContent(noteID: noteID, newContent: $0) }
                ),
                fontSize: 13.0,
                isDark: true,
                searchQuery: showFindBar ? findText : "",
                activeMatchIndex: activeMatchIndex,
                jumpTrigger: jumpTrigger
            )
            .padding(.horizontal, 4)
            .padding(.vertical, 4)

            HStack {
                if let msg = editor.statusMessage {
                    Text(msg)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                } else if let note = currentNote {
                    Text(l10n.t("共 \(note.content.count) 字符 · \(note.lineCount) 行 · 实时自动保存", "\(note.content.count) chars · \(note.lineCount) lines · Auto-saved"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("Esc \(l10n.t("关闭", "to close"))")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color(red: 0.14, green: 0.15, blue: 0.19))
        }
        .background(Color(red: 0.11, green: 0.12, blue: 0.15))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        )
        .background(
            // Esc closes find bar first; only closes window when find bar is already closed
            Button("") {
                if showFindBar {
                    showFindBar = false
                } else {
                    onClose()
                }
            }
            .keyboardShortcut(.cancelAction)
            .opacity(0)
        )
    }
}
