import Foundation
import UniformTypeIdentifiers

// MARK: - Path Safety Validator

public enum PathValidator {
    /// Rejects empty names, `.`, `..`, `/` and `:` to prevent path traversal or invalid macOS filenames.
    public static func validatedChildName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed != ".",
              trimmed != "..",
              !trimmed.contains("/"),
              !trimmed.contains(":") else {
            return nil
        }
        return trimmed
    }

    /// Confirms `child` resolves directly inside `parent` (preventing traversal outside workspace).
    public static func isDirectChild(_ child: URL, of parent: URL) -> Bool {
        child.standardizedFileURL.deletingLastPathComponent().path == parent.standardizedFileURL.path
    }
}

// MARK: - JSON Formatting & Minification

public enum JSONToolError: LocalizedError, Equatable {
    case emptyInput
    case invalidSyntax(String)

    public var errorDescription: String? {
        switch self {
        case .emptyInput: return "Empty content"
        case .invalidSyntax(let msg): return msg
        }
    }
}

public enum JSONTool {
    public static func isLikelyJSON(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) ||
               (trimmed.hasPrefix("[") && trimmed.hasSuffix("]"))
    }

    public static func format(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            throw JSONToolError.emptyInput
        }
        do {
            let obj = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            let pretty = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            return String(data: pretty, encoding: .utf8) ?? trimmed
        } catch {
            throw JSONToolError.invalidSyntax(error.localizedDescription)
        }
    }

    public static func minify(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            throw JSONToolError.emptyInput
        }
        do {
            let obj = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            let compact = try JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes])
            return String(data: compact, encoding: .utf8) ?? trimmed
        } catch {
            throw JSONToolError.invalidSyntax(error.localizedDescription)
        }
    }
}

// MARK: - Unified Text Search & Replace Engine

public enum TextSearchEngine {
    /// Returns all UTF-16 NSRanges matching `query` in `text` (consistent between count, highlight, and replace).
    public static func matchRanges(
        in text: String,
        query: String,
        caseSensitive: Bool = false,
        limit: Int = 2000
    ) -> [NSRange] {
        guard !query.isEmpty, !text.isEmpty else { return [] }
        let nsStr = text as NSString
        let options: NSString.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        var ranges: [NSRange] = []
        var loc = 0
        while loc < nsStr.length && ranges.count < limit {
            let r = nsStr.range(of: query, options: options, range: NSRange(location: loc, length: nsStr.length - loc))
            if r.location == NSNotFound || r.length == 0 { break }
            ranges.append(r)
            loc = r.location + r.length
        }
        return ranges
    }

    /// Replaces the specific match at `matchIndex` (wrapping safely) rather than always replacing the first occurrence.
    public static func replacingMatch(
        in text: String,
        query: String,
        at matchIndex: Int,
        with replacement: String,
        caseSensitive: Bool = false
    ) -> (newText: String, replacedRange: NSRange)? {
        let ranges = matchRanges(in: text, query: query, caseSensitive: caseSensitive)
        guard !ranges.isEmpty else { return nil }
        let safeIdx = ((matchIndex % ranges.count) + ranges.count) % ranges.count
        let targetRange = ranges[safeIdx]
        let mutable = NSMutableString(string: text)
        mutable.replaceCharacters(in: targetRange, with: replacement)
        return (mutable as String, targetRange)
    }

    public static func replacingAll(
        in text: String,
        query: String,
        with replacement: String,
        caseSensitive: Bool = false
    ) -> (newText: String, count: Int) {
        let ranges = matchRanges(in: text, query: query, caseSensitive: caseSensitive, limit: 100_000)
        guard !ranges.isEmpty else { return (text, 0) }
        let options: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        let updated = text.replacingOccurrences(of: query, with: replacement, options: options)
        return (updated, ranges.count)
    }

    /// Fast O(N) line count without allocating an array of substrings.
    public static func lineCount(of text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        var count = 1
        for byte in text.utf8 where byte == 0x0A { // '\n'
            count += 1
        }
        return count
    }
}

// MARK: - Side-by-Side Line & Precomputed Inline Character Diff Engine

public enum DiffLineKind: Sendable, Equatable {
    case unchanged
    case removed
    case added
    case modified
}

public struct DiffSegment: Sendable, Equatable {
    public let text: String
    public let isChanged: Bool

    public init(text: String, isChanged: Bool) {
        self.text = text
        self.isChanged = isChanged
    }
}

public struct SideBySideDiffRow: Identifiable, Sendable, Equatable {
    /// Stable row index ID (prevents SwiftUI from destroying/recreating rows and losing scroll state)
    public let id: Int
    public let leftLineNumber: Int?
    public let leftText: String
    public let leftSegments: [DiffSegment]
    public let rightLineNumber: Int?
    public let rightText: String
    public let rightSegments: [DiffSegment]
    public let kind: DiffLineKind
}

public enum TextDiffEngine {
    public static func normalizeLineEndings(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    public static func computeSideBySide(left rawLeft: String, right rawRight: String) -> [SideBySideDiffRow] {
        let left = normalizeLineEndings(rawLeft)
        let right = normalizeLineEndings(rawRight)

        let leftLines = left.isEmpty ? [] : left.components(separatedBy: "\n")
        let rightLines = right.isEmpty ? [] : right.components(separatedBy: "\n")
        let diff = rightLines.difference(from: leftLines)

        var removedOffsets = Set<Int>()
        var insertedByOffset: [Int: String] = [:]
        for change in diff {
            switch change {
            case .remove(let offset, _, _):
                removedOffsets.insert(offset)
            case .insert(let offset, let element, _):
                insertedByOffset[offset] = element
            }
        }

        var rows: [SideBySideDiffRow] = []
        var li = 0
        var ri = 0
        var rowIndex = 0

        while li < leftLines.count || ri < rightLines.count {
            var pendingRemoved: [(Int, String)] = []
            while li < leftLines.count && removedOffsets.contains(li) {
                pendingRemoved.append((li + 1, leftLines[li]))
                li += 1
            }

            var pendingAdded: [(Int, String)] = []
            while ri < rightLines.count && insertedByOffset[ri] != nil {
                pendingAdded.append((ri + 1, rightLines[ri]))
                ri += 1
            }

            if !pendingRemoved.isEmpty || !pendingAdded.isEmpty {
                let count = max(pendingRemoved.count, pendingAdded.count)
                for k in 0..<count {
                    let lItem = k < pendingRemoved.count ? pendingRemoved[k] : nil
                    let rItem = k < pendingAdded.count ? pendingAdded[k] : nil
                    let lText = lItem?.1 ?? ""
                    let rText = rItem?.1 ?? ""
                    let kind: DiffLineKind
                    let lSegs: [DiffSegment]
                    let rSegs: [DiffSegment]

                    if lItem != nil && rItem != nil {
                        kind = .modified
                        let pair = computeInlineSegments(left: lText, right: rText)
                        lSegs = pair.left
                        rSegs = pair.right
                    } else if lItem != nil {
                        kind = .removed
                        lSegs = [DiffSegment(text: lText, isChanged: false)]
                        rSegs = []
                    } else {
                        kind = .added
                        lSegs = []
                        rSegs = [DiffSegment(text: rText, isChanged: false)]
                    }

                    rows.append(SideBySideDiffRow(
                        id: rowIndex,
                        leftLineNumber: lItem?.0,
                        leftText: lText,
                        leftSegments: lSegs,
                        rightLineNumber: rItem?.0,
                        rightText: rText,
                        rightSegments: rSegs,
                        kind: kind
                    ))
                    rowIndex += 1
                }
            } else if li < leftLines.count && ri < rightLines.count {
                let txt = leftLines[li]
                let seg = [DiffSegment(text: txt, isChanged: false)]
                rows.append(SideBySideDiffRow(
                    id: rowIndex,
                    leftLineNumber: li + 1,
                    leftText: txt,
                    leftSegments: seg,
                    rightLineNumber: ri + 1,
                    rightText: rightLines[ri],
                    rightSegments: seg,
                    kind: .unchanged
                ))
                rowIndex += 1
                li += 1
                ri += 1
            } else {
                break
            }
        }
        return rows
    }

    /// Computes both left and right inline character diff segments in a SINGLE Myers diff pass.
    public static func computeInlineSegments(left: String, right: String) -> (left: [DiffSegment], right: [DiffSegment]) {
        guard left.count <= 1000 && right.count <= 1000 else {
            return ([DiffSegment(text: left, isChanged: false)], [DiffSegment(text: right, isChanged: false)])
        }
        let lChars = Array(left)
        let rChars = Array(right)
        let diff = rChars.difference(from: lChars)

        var removedIdx = Set<Int>()
        var insertedIdx = Set<Int>()
        for change in diff {
            switch change {
            case .remove(let offset, _, _): removedIdx.insert(offset)
            case .insert(let offset, _, _): insertedIdx.insert(offset)
            }
        }
        return (buildSegments(lChars, changed: removedIdx), buildSegments(rChars, changed: insertedIdx))
    }

    private static func buildSegments(_ chars: [Character], changed: Set<Int>) -> [DiffSegment] {
        guard !chars.isEmpty else { return [] }
        var result: [DiffSegment] = []
        var i = 0
        while i < chars.count {
            let flag = changed.contains(i)
            var j = i + 1
            while j < chars.count && changed.contains(j) == flag {
                j += 1
            }
            result.append(DiffSegment(text: String(chars[i..<j]), isChanged: flag))
            i = j
        }
        return result
    }
}

// MARK: - Drag & Drop File Item Provider

public enum FileDragItemProvider {
    /// Creates an `NSItemProvider` that exposes a local file or directory strictly via
    /// `UTType.fileURL` with `suggestedName` preserved.
    ///
    /// Using `NSItemProvider(contentsOf:)` registers the content UTI (e.g. `net.daringfireball.markdown`)
    /// ahead of `public.file-url` with `suggestedName == nil`, causing Finder/Desktop drops to rename
    /// files to localized type descriptions such as `"Markdown 文本文件.md"`.
    public static func make(for url: URL) -> NSItemProvider {
        let standardized = url.standardizedFileURL
        let provider = NSItemProvider(
            item: standardized as NSURL,
            typeIdentifier: UTType.fileURL.identifier
        )
        provider.suggestedName = standardized.lastPathComponent
        return provider
    }
}
