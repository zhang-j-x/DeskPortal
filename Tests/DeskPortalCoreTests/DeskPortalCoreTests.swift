import XCTest
@testable import DeskPortalCore

final class DeskPortalCoreTests: XCTestCase {

    // MARK: - PathValidator Tests (P0 Security)

    func testPathValidatorRejectsTraversalAndInvalidNames() {
        XCTAssertNil(PathValidator.validatedChildName(""))
        XCTAssertNil(PathValidator.validatedChildName("   "))
        XCTAssertNil(PathValidator.validatedChildName("."))
        XCTAssertNil(PathValidator.validatedChildName(".."))
        XCTAssertNil(PathValidator.validatedChildName("../etc/passwd"))
        XCTAssertNil(PathValidator.validatedChildName("a/b"))
        XCTAssertNil(PathValidator.validatedChildName("foo:bar"))

        XCTAssertEqual(PathValidator.validatedChildName("  default  "), "default")
        XCTAssertEqual(PathValidator.validatedChildName("kmc-docs.md"), "kmc-docs.md")
    }

    func testIsDirectChildEnforcesContainment() {
        let root = URL(fileURLWithPath: "/tmp/LocalDesk")
        let validChild = root.appendingPathComponent("work")
        let escapedChild = root.appendingPathComponent("../other")
        let nestedChild = root.appendingPathComponent("work/sub")

        XCTAssertTrue(PathValidator.isDirectChild(validChild, of: root))
        XCTAssertFalse(PathValidator.isDirectChild(escapedChild, of: root))
        XCTAssertFalse(PathValidator.isDirectChild(nestedChild, of: root))
    }

    // MARK: - JSONTool Tests

    func testJSONFormatAndMinify() throws {
        let messy = "{\"b\":2,\"a\":\"https://example.com/path\"}"
        XCTAssertTrue(JSONTool.isLikelyJSON(messy))

        let formatted = try JSONTool.format(messy)
        XCTAssertTrue(formatted.contains("\n"))
        XCTAssertTrue(formatted.contains("https://example.com/path")) // withoutEscapingSlashes

        let minified = try JSONTool.minify(formatted)
        XCTAssertFalse(minified.contains("\n"))
        XCTAssertEqual(minified, "{\"a\":\"https://example.com/path\",\"b\":2}")
    }

    func testJSONInvalidSyntaxThrows() {
        XCTAssertThrowsError(try JSONTool.format(""))
        XCTAssertThrowsError(try JSONTool.format("{broken json"))
    }

    // MARK: - TextSearchEngine Tests

    func testSearchAndReplaceSpecificMatchIndex() {
        let text = "apple banana apple cherry apple"
        let ranges = TextSearchEngine.matchRanges(in: text, query: "apple")
        XCTAssertEqual(ranges.count, 3)

        // Replace specifically the 2nd match (index 1), NOT the first!
        let replaced = TextSearchEngine.replacingMatch(in: text, query: "apple", at: 1, with: "MANGO")
        XCTAssertEqual(replaced?.newText, "apple banana MANGO cherry apple")

        // Replace All
        let all = TextSearchEngine.replacingAll(in: text, query: "APPLE", with: "X", caseSensitive: false)
        XCTAssertEqual(all.count, 3)
        XCTAssertEqual(all.newText, "X banana X cherry X")
    }

    func testFastLineCount() {
        XCTAssertEqual(TextSearchEngine.lineCount(of: ""), 0)
        XCTAssertEqual(TextSearchEngine.lineCount(of: "single"), 1)
        XCTAssertEqual(TextSearchEngine.lineCount(of: "a\nb\nc"), 3)
        XCTAssertEqual(TextSearchEngine.lineCount(of: "a\nb\n"), 3)
    }

    // MARK: - TextDiffEngine Tests (CRLF + Stable ID + Inline Char Diff)

    func testDiffNormalizesCRLFAndIdenticalContent() {
        let unix = "line1\nline2\nline3"
        let win = "line1\r\nline2\r\nline3"
        let rows = TextDiffEngine.computeSideBySide(left: unix, right: win)
        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(rows.allSatisfy { $0.kind == .unchanged })
        XCTAssertEqual(rows.map(\.id), [0, 1, 2]) // stable integer IDs
    }

    func testDiffInlineCharacterSegmentsHighlightExactDelta() {
        let left = "# true: 分发响应包含医生免登链接"
        let right = "# true: 分发接口响应包含医生免登链接"
        let rows = TextDiffEngine.computeSideBySide(left: left, right: right)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].kind, .modified)

        // Right side should specifically mark "接口" as changed
        let changedRight = rows[0].rightSegments.filter(\.isChanged).map(\.text).joined()
        XCTAssertEqual(changedRight, "接口")
        XCTAssertEqual(rows[0].rightSegments.map(\.text).joined(), right)
        XCTAssertEqual(rows[0].leftSegments.map(\.text).joined(), left)
    }

    func testDiffAdditionsAndRemovals() {
        let left = "a\nb\nc"
        let right = "a\nc\nd"
        let rows = TextDiffEngine.computeSideBySide(left: left, right: right)
        XCTAssertEqual(rows.filter { $0.kind == .removed }.count, 1)
        XCTAssertEqual(rows.filter { $0.kind == .added }.count, 1)
        XCTAssertEqual(rows.filter { $0.kind == .unchanged }.count, 2)
    }
}
