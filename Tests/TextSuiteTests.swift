import Testing
import Foundation
@testable import Nally

@Suite("Text Suite & Line Wrapping Tests")
@MainActor
struct TextSuiteTests {
    init() {
        YLEncodingTable.initTable()
    }

    struct TestCase: Sendable {
        let input: String
        let length: Int32
        let expected: String
        let comment: String
    }

    @Test("Big5 Line Wrapping Rules", arguments: [
        TestCase(input: "aaaaa", length: 5, expected: "aaaaa", comment: "No Wrap"),
        TestCase(input: "aaaaaa", length: 5, expected: "aaaaa\na", comment: "Force Wrap"),
        TestCase(input: "aaa aaa", length: 5, expected: "aaa \naaa", comment: "Simple Wrap"),
        TestCase(input: "中文字", length: 5, expected: "中文\n字", comment: "Chinese Wrap"),
        TestCase(input: "中文字", length: 4, expected: "中文\n字", comment: "Chinese Wrap"),
        TestCase(input: "中a文字", length: 3, expected: "中a\n文\n字", comment: "Chinese Wrap"),
        TestCase(input: "aa aa ,aa", length: 6, expected: "aa \naa ,aa", comment: "Prohibit Head"),
        TestCase(input: "aa ,aa", length: 5, expected: "aa ,a\na", comment: "Prohibit Head Pull All Line"),
        TestCase(input: "aaa(aa", length: 5, expected: "aaa\n(aa", comment: "Prohibit Tail"),
        TestCase(input: "aaa)aa", length: 5, expected: "aaa)\naa", comment: "Prohibit Head"),
        TestCase(input: "你好不好。", length: 8, expected: "你好不\n好。", comment: "Prohibit Head"),
        TestCase(input: "中文", length: 1, expected: "中\n文", comment: "Force Add"),
        TestCase(input: "(((((((((。", length: 10, expected: "(((((((((\n。", comment: "Unsplittable Prohibit Head After All Prohibit Tail Does Not Hang"),
        TestCase(input: "Line1\r\nLine2", length: 20, expected: "Line1\nLine2", comment: "CRLF Deduplication")
    ])
    func testWrapLine(testCase: TestCase) {
        let t = YLTextSuite()
        let result = t.wrapText(testCase.input, withLength: testCase.length, encoding: .YLBig5Encoding)
        #expect(result == testCase.expected, "Failed on: \(testCase.comment)")
    }

    @Test("YLRun Length Caching and Invalidation")
    func testRunLengthCaching() {
        var run = YLRun(string: "Hello", type: .string, encoding: .YLBig5Encoding)
        #expect(run.length == 5)
        // Access again to hit cached value
        #expect(run.length == 5)

        // Append string updates length incrementally
        run.appendString("World")
        #expect(run.length == 10)

        let chineseRun = YLRun(string: "批踢踢", type: .string, encoding: .YLBig5Encoding)
        #expect(chineseRun.length == 6)
        #expect(chineseRun.length == 6)

        let spaceRun = YLRun(string: " ", type: .space, encoding: .YLBig5Encoding)
        #expect(spaceRun.length == 1)
    }

    @Test("YLLine Cached O(1) Length Tracking and Pop Consistency")
    func testLineCachedLengthTracking() {
        var line = YLLine(width: 10)
        #expect(line.length == 0)

        line.addRun(YLRun(string: "ab", type: .string, encoding: .YLBig5Encoding))
        #expect(line.length == 2)

        line.addRun(YLRun(string: "\t", type: .tab, encoding: .YLBig5Encoding))
        #expect(line.length == 4)

        line.addRun(YLRun(string: "中文", type: .string, encoding: .YLBig5Encoding))
        #expect(line.length == 8)

        let popped = line.popRunsToWrapLine()
        #expect(popped?.count == 1)
        #expect(line.length == 4)
    }

    @Test("Text Suite Large Text Wrapping Consistency & Off-Main-Thread Sendable Safety")
    func testLargeTextWrapping() async {
        let paragraph = "批踢踢實業坊（PTT）是台灣最具代表性的BBS站台之一。各看板熱門討論持續熱烈！ "
        let largeInput = String(repeating: paragraph, count: 200)

        let (wrapped, elapsed) = await Task.detached {
            let suite = YLTextSuite()
            let clock = ContinuousClock()
            var output = ""
            let duration = clock.measure {
                output = suite.wrapText(largeInput, withLength: 78, encoding: .YLBig5Encoding)
            }
            return (output, duration)
        }.value

        let ms = Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15
        print(String(format: "[BENCH] TextSuite wrapText (200x paragraph): %.2f ms", ms))

        #expect(!wrapped.isEmpty)
        let lines = wrapped.components(separatedBy: "\n")
        #expect(lines.count > 1)
        for line in lines {
            #expect(!line.contains("\r"))
        }
    }

    @Test("Text Suite Left Padding Functionality & Negative Padding Safety")
    func testPaddingText() {
        let suite = YLTextSuite()
        let input = "Line1\nLine2\nLine3"
        let padded = suite.paddingText(input, withLeftPadding: 4)
        #expect(padded == "    Line1\n    Line2\n    Line3")

        // Negative or zero leftPadding must not trap
        #expect(suite.paddingText(input, withLeftPadding: -5) == input)
        #expect(suite.paddingText(input, withLeftPadding: 0) == input)
        #expect(suite.paddingText("", withLeftPadding: 4) == "")
    }

    @Test("UTF-8 Line Wrapping Supports CJK, Japanese Kana, and Narrow Accents")
    func testUTF8LineWrapping() {
        let suite = YLTextSuite()
        // "あいう" = 6 cols, "é" = 1 col -> fits 6 on line 1 ("あいう"), "é" on line 2 when width = 6
        let wrapped = suite.wrapText("あいうé", withLength: 6, encoding: .YLUTF8Encoding)
        #expect(wrapped == "あいう\né")
    }
}
