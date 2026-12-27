import SwiftUI
import AppKit
import DeskPortalCore

/// A lightweight Zed-inspired native code editor with a line-number gutter,
/// live JSON/YAML/comment syntax highlighting, comfortable line height, and smooth scrolling.
struct ZedCodeEditor: NSViewRepresentable {
    @Binding var text: String
    var fontSize: CGFloat = 12.5
    var isDark: Bool = true
    var placeholder: String = ""
    var searchQuery: String = ""
    var activeMatchIndex: Int = 0
    var jumpTrigger: Int = 0

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let textView = ZedTextView()
        textView.delegate = context.coordinator
        textView.isEditable = true
        textView.isSelectable = true
        textView.allowsUndo = true
        textView.isRichText = false
        textView.usesFindBar = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 8, height: 10)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: scrollView.contentSize.width, height: CGFloat.greatestFiniteMagnitude)

        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        textView.font = font
        textView.insertionPointColor = isDark ? .white : .black
        textView.typingAttributes = Self.baseAttributes(font: font, isDark: isDark)

        scrollView.documentView = textView

        // Add Zed-style line number gutter
        let ruler = LineNumberRulerView(textView: textView, isDark: isDark)
        scrollView.verticalRulerView = ruler
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true

        context.coordinator.textView = textView
        context.coordinator.ruler = ruler

        textView.string = text
        context.coordinator.applyHighlighting(force: true)

        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let prevQuery = context.coordinator.parent.searchQuery
        let prevIndex = context.coordinator.parent.activeMatchIndex
        let prevJump = context.coordinator.parent.jumpTrigger
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView else { return }
        context.coordinator.ruler?.isDark = isDark
        textView.insertionPointColor = isDark ? .white : .black

        var needsRehighlight = false
        if textView.string != text && !context.coordinator.isUpdatingFromTextView {
            let selected = textView.selectedRanges
            let fullRange = NSRange(location: 0, length: (textView.string as NSString).length)
            // Use undo-preserving replacement so JSON format / Replace All can be undone with Cmd+Z
            if textView.shouldChangeText(in: fullRange, replacementString: text) {
                textView.textStorage?.replaceCharacters(in: fullRange, with: text)
                textView.didChangeText()
            } else {
                textView.string = text
            }
            needsRehighlight = true
            let maxLen = (text as NSString).length
            let clamped = selected.map { val -> NSValue in
                let r = val.rangeValue
                let loc = min(r.location, maxLen)
                let len = min(r.length, maxLen - loc)
                return NSValue(range: NSRange(location: loc, length: len))
            }
            if !clamped.isEmpty {
                textView.selectedRanges = clamped
            }
        }

        let searchChanged = (prevQuery != searchQuery || prevIndex != activeMatchIndex || prevJump != jumpTrigger)
        if needsRehighlight || searchChanged {
            context.coordinator.applyHighlighting(force: true, scrollToActiveMatch: searchChanged && !searchQuery.isEmpty)
        }
    }

    static func baseAttributes(font: NSFont, isDark: Bool) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.38
        return [
            .font: font,
            .foregroundColor: isDark
                ? NSColor(calibratedWhite: 0.91, alpha: 1.0)
                : NSColor(calibratedWhite: 0.14, alpha: 1.0),
            .paragraphStyle: style
        ]
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ZedCodeEditor
        weak var textView: ZedTextView?
        weak var ruler: LineNumberRulerView?
        var isUpdatingFromTextView = false
        private var highlightWorkItem: DispatchWorkItem?

        init(_ parent: ZedCodeEditor) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = textView else { return }
            isUpdatingFromTextView = true
            parent.text = tv.string
            isUpdatingFromTextView = false
            ruler?.needsDisplay = true
            scheduleHighlight()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            ruler?.needsDisplay = true
        }

        private func scheduleHighlight() {
            highlightWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.applyHighlighting(force: false)
            }
            highlightWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
        }

        func applyHighlighting(force: Bool, scrollToActiveMatch: Bool = false) {
            guard let tv = textView, let storage = tv.textStorage else { return }
            let raw = tv.string
            let nsStr = raw as NSString
            let fullRange = NSRange(location: 0, length: nsStr.length)
            let font = NSFont.monospacedSystemFont(ofSize: parent.fontSize, weight: .regular)
            let isDark = parent.isDark

            storage.beginEditing()
            storage.setAttributes(ZedCodeEditor.baseAttributes(font: font, isDark: isDark), range: fullRange)

            // Skip regex highlighting on huge files (>120 KB) to keep typing 120fps
            if nsStr.length > 0 && nsStr.length <= 120_000 {
                let keyColor = isDark
                    ? NSColor(calibratedRed: 0.93, green: 0.48, blue: 0.52, alpha: 1.0) // Zed coral-red keys
                    : NSColor(calibratedRed: 0.72, green: 0.20, blue: 0.26, alpha: 1.0)
                let stringColor = isDark
                    ? NSColor(calibratedRed: 0.56, green: 0.82, blue: 0.58, alpha: 1.0) // Zed sage green strings
                    : NSColor(calibratedRed: 0.14, green: 0.50, blue: 0.24, alpha: 1.0)
                let numberBoolColor = isDark
                    ? NSColor(calibratedRed: 0.88, green: 0.66, blue: 0.42, alpha: 1.0) // Warm amber numbers/bools
                    : NSColor(calibratedRed: 0.68, green: 0.36, blue: 0.08, alpha: 1.0)
                let commentColor = isDark
                    ? NSColor(calibratedRed: 0.54, green: 0.60, blue: 0.68, alpha: 0.9) // Soft slate comments
                    : NSColor(calibratedRed: 0.46, green: 0.50, blue: 0.56, alpha: 1.0)
                let punctColor = isDark
                    ? NSColor(calibratedWhite: 0.62, alpha: 1.0)
                    : NSColor(calibratedWhite: 0.45, alpha: 1.0)

                // 1. Punctuation / braces
                Self.apply(regex: Self.punctRegex, in: nsStr, range: fullRange, storage: storage, color: punctColor)
                // 2. Numbers & booleans & null
                Self.apply(regex: Self.numberBoolRegex, in: nsStr, range: fullRange, storage: storage, color: numberBoolColor)
                // 3. Double-quoted strings (values)
                Self.apply(regex: Self.stringRegex, in: nsStr, range: fullRange, storage: storage, color: stringColor)
                // 4. JSON keys ("key":)
                Self.apply(regex: Self.jsonKeyRegex, in: nsStr, range: fullRange, storage: storage, color: keyColor, captureGroup: 1)
                // 5. YAML keys (key:)
                Self.apply(regex: Self.yamlKeyRegex, in: nsStr, range: fullRange, storage: storage, color: keyColor, captureGroup: 1)
                // 6. Comments (# ... or // ...)
                Self.apply(regex: Self.commentRegex, in: nsStr, range: fullRange, storage: storage, color: commentColor)
            }

            // 7. Search match yellow/orange highlight overlay (unified with TextSearchEngine)
            var activeRangeToScroll: NSRange?
            let query = parent.searchQuery
            if !query.isEmpty && nsStr.length > 0 {
                let normalHighlight = NSColor.systemYellow.withAlphaComponent(isDark ? 0.34 : 0.45)
                let activeHighlight = NSColor.systemOrange.withAlphaComponent(isDark ? 0.72 : 0.78)
                let ranges = TextSearchEngine.matchRanges(in: raw, query: query, caseSensitive: false)
                if !ranges.isEmpty {
                    let safeIdx = ((parent.activeMatchIndex % ranges.count) + ranges.count) % ranges.count
                    for (idx, r) in ranges.enumerated() {
                        storage.addAttribute(.backgroundColor, value: idx == safeIdx ? activeHighlight : normalHighlight, range: r)
                        if idx == safeIdx {
                            storage.addAttribute(.foregroundColor, value: NSColor.black, range: r)
                            activeRangeToScroll = r
                        }
                    }
                }
            }

            storage.endEditing()
            ruler?.needsDisplay = true

            if scrollToActiveMatch, let target = activeRangeToScroll {
                tv.scrollRangeToVisible(target)
                tv.showFindIndicator(for: target)
            }
        }

        private static func apply(
            regex: NSRegularExpression?,
            in text: NSString,
            range: NSRange,
            storage: NSTextStorage,
            color: NSColor,
            captureGroup: Int = 0
        ) {
            guard let regex = regex else { return }
            regex.enumerateMatches(in: text as String, options: [], range: range) { match, _, _ in
                guard let m = match, captureGroup < m.numberOfRanges else { return }
                let r = m.range(at: captureGroup)
                if r.location != NSNotFound && r.length > 0 {
                    storage.addAttribute(.foregroundColor, value: color, range: r)
                }
            }
        }

        private static let punctRegex = try? NSRegularExpression(pattern: "[\\{\\}\\[\\],:]")
        private static let numberBoolRegex = try? NSRegularExpression(pattern: "\\b(true|false|null|-?\\d+(?:\\.\\d+)?)\\b")
        private static let stringRegex = try? NSRegularExpression(pattern: "\"(?:\\\\.|[^\"\\\\\\n])*\"")
        private static let jsonKeyRegex = try? NSRegularExpression(pattern: "(\"(?:\\\\.|[^\"\\\\\\n])*\")\\s*:")
        private static let yamlKeyRegex = try? NSRegularExpression(pattern: "(?m)^\\s*([A-Za-z0-9_.\\-]+)\\s*:(?=\\s|$)")
        // Avoid matching "//" inside http:// or https:// URLs as comments
        private static let commentRegex = try? NSRegularExpression(pattern: "(?m)(?:^|[ \\t])(#.*$|(?<!:)//.*$)")
    }
}

final class ZedTextView: NSTextView {
    override func didChangeText() {
        super.didChangeText()
        enclosingScrollView?.verticalRulerView?.needsDisplay = true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if let key = event.charactersIgnoringModifiers?.lowercased() {
            if flags == .command {
                switch key {
                case "v":
                    paste(nil)
                    return true
                case "c":
                    copy(nil)
                    return true
                case "x":
                    cut(nil)
                    return true
                case "a":
                    selectAll(nil)
                    return true
                case "z":
                    undoManager?.undo()
                    return true
                default:
                    break
                }
            } else if flags == [.command, .shift] && key == "z" {
                undoManager?.redo()
                return true
            } else if flags == .control && key == "v" {
                paste(nil)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Zed-style minimal line number gutter view
final class LineNumberRulerView: NSRulerView {
    weak var textView: NSTextView?
    var isDark: Bool {
        didSet { needsDisplay = true }
    }

    init(textView: NSTextView, isDark: Bool) {
        self.textView = textView
        self.isDark = isDark
        super.init(scrollView: textView.enclosingScrollView, orientation: .verticalRuler)
        self.clientView = textView
        self.ruleThickness = 36

        if let clip = textView.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(boundsDidChange),
                name: NSView.boundsDidChangeNotification,
                object: clip
            )
        }
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func boundsDidChange() {
        needsDisplay = true
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView = textView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else { return }

        // Match editor background cleanly instead of a harsh dark strip
        (isDark ? NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.15, alpha: 0.35)
                : NSColor(calibratedWhite: 0.96, alpha: 0.35)).setFill()
        rect.fill()

        // Subtle separator line on right edge of gutter
        let sepColor = isDark ? NSColor.white.withAlphaComponent(0.07) : NSColor.black.withAlphaComponent(0.08)
        sepColor.setFill()
        NSRect(x: bounds.maxX - 0.5, y: rect.minY, width: 0.5, height: rect.height).fill()

        let visibleRect = scrollView?.documentVisibleRect ?? textView.visibleRect
        let visibleGlyphRange = layoutManager.glyphRange(forBoundingRect: visibleRect, in: textContainer)
        let firstVisibleCharIndex = layoutManager.characterIndexForGlyph(at: visibleGlyphRange.location)

        let nsString = textView.string as NSString
        let totalLength = nsString.length

        // Count line number up to firstVisibleCharIndex
        var lineNumber = 1
        var idx = 0
        while idx < firstVisibleCharIndex && idx < totalLength {
            let lineRange = nsString.lineRange(for: NSRange(location: idx, length: 0))
            idx = NSMaxRange(lineRange)
            lineNumber += 1
        }

        // Determine active cursor line for subtle highlight
        let cursorLoc = textView.selectedRange().location
        let normalColor = isDark ? NSColor.white.withAlphaComponent(0.32) : NSColor.black.withAlphaComponent(0.34)
        let activeColor = isDark ? NSColor.white.withAlphaComponent(0.82) : NSColor.black.withAlphaComponent(0.82)
        let font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        let insetTop = textView.textContainerInset.height

        var charIndex = firstVisibleCharIndex
        let endCharIndex = min(totalLength, NSMaxRange(layoutManager.characterRange(forGlyphRange: visibleGlyphRange, actualGlyphRange: nil)))

        if totalLength == 0 {
            drawLineNumber(1, y: insetTop - visibleRect.origin.y, font: font, color: activeColor)
            return
        }

        while charIndex <= endCharIndex {
            let lineRange = nsString.lineRange(for: NSRange(location: min(charIndex, totalLength), length: 0))
            let glyphIndex = layoutManager.glyphIndexForCharacter(at: lineRange.location)
            if glyphIndex < layoutManager.numberOfGlyphs {
                let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil, withoutAdditionalLayout: true)
                let y = lineRect.minY + insetTop - visibleRect.origin.y + 1.5
                let isCurrentLine = cursorLoc >= lineRange.location && cursorLoc <= NSMaxRange(lineRange)
                drawLineNumber(lineNumber, y: y, font: font, color: isCurrentLine ? activeColor : normalColor)
            }
            let nextIndex = NSMaxRange(lineRange)
            if nextIndex == charIndex { break }
            charIndex = nextIndex
            lineNumber += 1
            if charIndex >= totalLength {
                // Handle trailing newline empty line
                if nsString.character(at: totalLength - 1) == 10 {
                    let extraRect = layoutManager.extraLineFragmentRect
                    if extraRect.height > 0 {
                        let y = extraRect.minY + insetTop - visibleRect.origin.y + 1.5
                        let isCurrentLine = (cursorLoc == totalLength)
                        drawLineNumber(lineNumber, y: y, font: font, color: isCurrentLine ? activeColor : normalColor)
                    }
                }
                break
            }
        }
    }

    private static let rightAlignedParagraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.alignment = .right
        return style
    }()

    private func drawLineNumber(_ number: Int, y: CGFloat, font: NSFont, color: NSColor) {
        let attrStr = NSAttributedString(
            string: "\(number)",
            attributes: [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: Self.rightAlignedParagraphStyle
            ]
        )
        attrStr.draw(in: NSRect(x: 0, y: y, width: ruleThickness - 8, height: 16))
    }
}
