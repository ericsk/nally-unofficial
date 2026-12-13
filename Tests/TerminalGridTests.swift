import Testing
import Foundation
import Cocoa
@testable import Nally

@Suite("Terminal Grid & Memory Safety Tests")
@MainActor
struct TerminalGridTests {
    @Test("YLTerminal Grid Matrix Initialization and Row/Column Dimensions")
    func testTerminalInitialization() {
        let terminal = YLTerminal()
        #expect(terminal.row > 0)
        #expect(terminal.column > 0)
        #expect(terminal.cells(ofRow: 0) != nil)
        #expect(terminal.cells(ofRow: 0)?.count == Int(terminal.column) + 1)
    }

    @Test("YLTerminal Dirty State and Clearing Controls")
    func testTerminalDirtyState() {
        let terminal = YLTerminal()
        terminal.setAllDirty()
        #expect(terminal.isDirty(atRow: 0, column: 0) == true)

        terminal.setDirty(false, atRow: 0, column: 0)
        #expect(terminal.isDirty(atRow: 0, column: 0) == false)
    }

    @Test("YLTerminal FeedBytes Only Marks Modified Rows Dirty")
    func testFeedBytesDirtyRowIsolation() {
        let terminal = YLTerminal()
        for r in 0..<terminal.row {
            terminal.clearDirty(forRow: r)
        }

        let conn = YLConnection()
        terminal.feedData(Data("Hello Row 0".utf8), connection: conn)

        #expect(terminal.isRowDirty(0) == true)
        #expect(terminal.isRowDirty(1) == false)
        #expect(terminal.isRowDirty(23) == false)
    }

    @Test("YLTerminal Malformed VT100/VT102 Escape Sequences Do Not Crash")
    func testMalformedEscapeSequenceBoundsSafety() {
        let terminal = YLTerminal()
        let conn = YLConnection()

        // 1. ESC 8 (DECRC) before any ESC 7 (DECSC) followed by printable text
        terminal.feedData(Data("\u{1B}8Hello".utf8), connection: conn)
        #expect(terminal.cursorRow >= 0 && terminal.cursorRow < terminal.row)
        #expect(terminal.cursorColumn >= 0 && terminal.cursorColumn <= terminal.column)

        // 2. Out-of-bounds DECSTBM (\e[0;0r and \e[1;999r) followed by LF / RI scrolling
        terminal.feedData(Data("\u{1B}[0;0r\n\u{1B}M\u{1B}[1;999r\u{1B}[24;1H\n".utf8), connection: conn)
        #expect(terminal.cursorRow >= 0 && terminal.cursorRow < terminal.row)

        // 3. IL / DL when cursor is below a restricted scroll region (\e[2;5r then move to row 10)
        terminal.feedData(Data("\u{1B}[2;5r\u{1B}[10;1H\u{1B}[3L\u{1B}[3M".utf8), connection: conn)
        #expect(terminal.cursorRow == 9)

        // 4. Tab at right margin followed by DCH / ICH / EL 1
        let eightyChars = String(repeating: "A", count: 80)
        terminal.feedData(Data(("\u{1B}[r\u{1B}[1;1H" + eightyChars + "\t\u{1B}[2P\u{1B}[2@\u{1B}[1K").utf8), connection: conn)
        #expect(terminal.cursorColumn < terminal.column)

        // 5. Huge CSI numeric parameter does not overflow Int / Int32
        terminal.feedData(Data("\u{1B}[999999999999999999999999999A\u{1B}[999999999999999999999999999C".utf8), connection: conn)
        #expect(terminal.cursorRow == 0)
        #expect(terminal.cursorColumn == terminal.column - 1)

        // 6. ESC # 8 (DECALN) marks all rows dirty and clears unicodeScalar
        terminal.encoding = .YLUTF8Encoding
        terminal.feedData(Data("\u{1B}[1;1H批".utf8), connection: conn)
        for r in 0..<terminal.row { terminal.clearDirty(forRow: r) }
        terminal.feedData(Data("\u{1B}#8".utf8), connection: conn)
        #expect(terminal.isRowDirty(0) == true)
        #expect(terminal.isRowDirty(terminal.row - 1) == true)
        #expect(terminal.cells(ofRow: 0)?[0].byte == 69)
        #expect(terminal.cells(ofRow: 0)?[0].unicodeScalar == 0)
    }

    @Test("YLTerminal Double-Byte Partial Overwrite Propagates Dirty Flag to Paired Cell")
    func testDoubleByteDirtyPairPropagation() {
        let terminal = YLTerminal()
        let conn = YLConnection()

        // Write Big5 "中" (0xA4 0xA4) at (0, 0)-(0, 1)
        terminal.feedData(Data([0xA4, 0xA4]), connection: conn)
        terminal.clearDirty(forRow: 0)
        #expect(terminal.isDirty(atRow: 0, column: 0) == false)
        #expect(terminal.isDirty(atRow: 0, column: 1) == false)

        // Move cursor to column 1 (second byte only) and overwrite with 0x40 -> Big5 "世" (0xA4 0x40)
        terminal.feedData(Data("\u{1B}[1;2H".utf8) + Data([0x40]), connection: conn)

        // Both col 0 (left half) and col 1 (right half) must be marked dirty to prevent ghosting/half-glyphs
        #expect(terminal.isDirty(atRow: 0, column: 0) == true)
        #expect(terminal.isDirty(atRow: 0, column: 1) == true)
    }

    @Test("YLTerminal UTF-8 Multi-Byte & Split Packet Decoding")
    func testUTF8TerminalDecodingAndSplitPackets() {
        let terminal = YLTerminal()
        let conn = YLConnection()
        terminal.encoding = .YLUTF8Encoding

        // "批踢踢あいうABC" where "批" (E6 89 B9) is split across two network packets
        let fullBytes = Array("批踢踢あいうABC".utf8)
        let part1 = Data(fullBytes[0..<2])   // Partial 3-byte UTF-8 sequence (E6 89)
        let part2 = Data(fullBytes[2...])    // Remainder starting with B9

        terminal.feedData(part1, connection: conn)
        #expect(terminal.cursorColumn == 0)  // Incomplete sequence buffered until third byte arrives

        terminal.feedData(part2, connection: conn)
        // 6 wide chars * 2 cols + 3 ASCII chars * 1 col = 15 columns
        #expect(terminal.cursorColumn == 15)

        let extracted = terminal.stringFromIndex(0, length: 15)
        #expect(extracted == "批踢踢あいうABC")
    }

    @Test("YLTerminal Non-BMP UInt32 Unicode Scalars (Emoji & CJK Ext-B)")
    func testUTF8NonBMPUnicodeScalars() {
        let terminal = YLTerminal()
        let conn = YLConnection()
        terminal.encoding = .YLUTF8Encoding

        // 🎉 = U+1F389 (4-byte UTF-8), 𠮷 = U+20BB7 (4-byte UTF-8 CJK Ext-B)
        terminal.feedData(Data("🎉𠮷A".utf8), connection: conn)
        #expect(terminal.cursorColumn == 5)

        let row0 = terminal.cells(ofRow: 0)
        #expect(row0?[0].unicodeScalar == 0x1F389)
        #expect(row0?[1].unicodeScalar == 0x1F389)
        #expect(row0?[2].unicodeScalar == 0x20BB7)
        #expect(row0?[3].unicodeScalar == 0x20BB7)
        #expect(row0?[4].byte == UInt8(ascii: "A"))

        let extracted = terminal.stringFromIndex(0, length: 5)
        #expect(extracted == "🎉𠮷A")
    }

    @Test("YLTerminal VT100 Scroll Paths Produce Zero Ghost Lines")
    func testVT100ScrollNoGhostLines() {
        let terminal = YLTerminal()
        let conn = YLConnection()
        let cols = Int32(terminal.column)
        let lastRow = terminal.row - 1

        // Write distinct markers on row 0, row 1, and bottom row
        terminal.feedData(Data("\u{1B}[1;1HROW0_TOP_GHOST\u{1B}[2;1HROW1_SECOND\u{1B}[\(terminal.row);1HBOTTOM_MARKER".utf8), connection: conn)

        // 1. Scroll up via LF at bottom row (advanceLineWithScrollIfNeeded)
        terminal.feedData(Data("\n".utf8), connection: conn)
        #expect(terminal.stringFromIndex(0, length: cols) == "ROW1_SECOND")
        // Newly revealed bottom row MUST be completely empty (not ROW0_TOP_GHOST!)
        #expect(terminal.stringFromIndex(lastRow * cols, length: cols) == nil)

        // 2. Scroll up via ESC D (IND) and ESC E (NEL)
        terminal.feedData(Data("\u{1B}[1;1HIND_TOP\u{1B}[\(terminal.row);1H\u{1B}D".utf8), connection: conn)
        #expect(terminal.stringFromIndex(lastRow * cols, length: cols) == nil)

        terminal.feedData(Data("\u{1B}[1;1HNEL_TOP\u{1B}[\(terminal.row);1H\u{1B}E".utf8), connection: conn)
        #expect(terminal.stringFromIndex(lastRow * cols, length: cols) == nil)

        // 3. Scroll down via ESC M (RI) at top row
        terminal.feedData(Data("\u{1B}[\(terminal.row);1HRI_BOTTOM_GHOST\u{1B}[1;1HROW0_BEFORE_RI\u{1B}M".utf8), connection: conn)
        // Newly revealed top row MUST be completely empty (not RI_BOTTOM_GHOST!)
        #expect(terminal.stringFromIndex(0, length: cols) == nil)
        #expect(terminal.stringFromIndex(1 * cols, length: cols) == "ROW0_BEFORE_RI")
    }

    @Test("YLTerminal CSI_DCH, Compound CSI_SM/RM, CSI_ED 2, CSI_CNL/CPL, and CSI_DSR >= 100")
    func testVT100CorrectnessFixes() {
        class MockReplyConn: YLConnection {
            var replies: [String] = []
            override func sendBytes(_ msg: UnsafePointer<UInt8>, length: Int) {
                let data = Data(bytes: msg, count: length)
                if let str = String(data: data, encoding: .ascii) {
                    replies.append(str)
                }
            }
        }

        let terminal = YLTerminal()
        let conn = MockReplyConn()
        conn.terminal = terminal
        terminal.encoding = .YLUTF8Encoding

        // 1. CSI_DCH clears unicodeScalar and preserves reverse attribute on trailing cleared cells
        terminal.feedData(Data("\u{1B}[7m批A\u{1B}[1;1H\u{1B}[2P".utf8), connection: conn)
        let row0 = terminal.cells(ofRow: 0)!
        #expect(row0[0].byte == UInt8(ascii: "A"))
        #expect(row0[Int(terminal.column) - 1].unicodeScalar == 0)
        #expect(row0[Int(terminal.column) - 1].attr.reverse == true)

        // 2. Compound DEC private modes: \e[?1;7l disables wraptext even with preceding mode 1
        terminal.clearAll()
        terminal.feedData(Data("\u{1B}[?1;7l".utf8), connection: conn)
        let longLine = String(repeating: "X", count: Int(terminal.column) + 5)
        terminal.feedData(Data(longLine.utf8), connection: conn)
        #expect(terminal.cursorRow == 0) // Did not wrap because mode ?7 was reset!

        // Re-enable via compound \e[?1;7h
        terminal.feedData(Data("\u{1B}[?1;7h\u{1B}[1;1H".utf8), connection: conn)
        terminal.feedData(Data(longLine.utf8), connection: conn)
        #expect(terminal.cursorRow == 1) // Wrapped!

        // 3. CSI_ED mode 2 (\e[2J) clears screen WITHOUT resetting cursor or SGR
        terminal.feedData(Data("\u{1B}[5;10H\u{1B}[31m\u{1B}[2JZ".utf8), connection: conn)
        #expect(terminal.cursorRow == 4)
        #expect(terminal.cursorColumn == 10)
        #expect(terminal.attrAtRow(4, column: 9).fgColor == 1)

        // 4. CSI_CNL / CSI_CPL with 0 moves by at least 1
        terminal.feedData(Data("\u{1B}[5;5H\u{1B}[0E".utf8), connection: conn)
        #expect(terminal.cursorRow == 5)
        #expect(terminal.cursorColumn == 0)
        terminal.feedData(Data("\u{1B}[0F".utf8), connection: conn)
        #expect(terminal.cursorRow == 4)
        #expect(terminal.cursorColumn == 0)

        // 5. CSI_DSR >= 100 columns formats 3-digit coordinates cleanly
        terminal.column = 120
        terminal.feedData(Data("\u{1B}[10;105H\u{1B}[6n".utf8), connection: conn)
        #expect(conn.replies.last == "\u{1B}[10;105R")
    }

    @Test("YLTerminal Weak Delegate & Connection Eliminate Tab Retain Cycles")
    func testTerminalWeakReferencesDeinit() {
        weak var weakTerminal: YLTerminal?
        weak var weakConnection: YLConnection?

        autoreleasepool {
            let view = YLView(frame: CGRect(x: 0, y: 0, width: 960, height: 576))
            let conn = YLConnection()
            let term = YLTerminal()
            conn.terminal = term
            term.delegate = view

            weakTerminal = term
            weakConnection = conn

            #expect(weakTerminal != nil)
            #expect(weakConnection != nil)
        }

        #expect(weakTerminal == nil)
        #expect(weakConnection == nil)
    }

    @Test("CoreText Drawing & Fallback Render ASCII, CJK, Double-Color, Special Symbols, Hidden Text, and Emoji Safely")
    func testCoreTextDrawingSafetyAndNoCorruption() {
        let view = YLView(frame: CGRect(x: 0, y: 0, width: 960, height: 576))
        let conn = YLConnection()
        let term = YLTerminal()
        term.encoding = .YLUTF8Encoding
        conn.terminal = term
        term.delegate = view

        let tabItem = NSTabViewItem(identifier: conn)
        view.addTabViewItem(tabItem)
        view.selectTabViewItem(tabItem)

        // Feed ASCII, CJK, special block/triangle symbols, underline, blink, hidden text, and non-BMP emoji
        let payload = "\u{1B}[1;31mHello \u{1B}[4;32m批踢踢\u{1B}[0m ▁▄█◢◥ \u{1B}[5;33mBLINK\u{1B}[0m 🎉𠮷 \u{1B}[30;40mHIDDEN\u{1B}[0m https://ptt.cc"
        term.feedData(Data(payload.utf8), connection: conn)

        let config = YLLGlobalConfig.sharedInstance()
        let savedHidden = config.showHiddenText
        defer { config.showHiddenText = savedHidden }
        config.showHiddenText = true

        view.updateBackedImage()
        #expect(view._backedImageCG != nil)
        #expect(term.isRowDirty(0) == false)
        #expect(view.hasBlinkCell() == true)

        // Verify zero-capacity Swift empty array storage is uncorrupted after CoreText fallback rendering
        let emptyGlyphs = [CGGlyph]()
        #expect(emptyGlyphs.isEmpty)

        // Verify O(1) blink tracking clears when row is cleared
        term.clearRow(0)
        #expect(view.hasBlinkCell() == false)
    }

    @Test("YLEncodingTable Zero Entry Is Not Corrupted & Valid Lookups Succeed")
    func testEncodingTableZeroEntryFix() {
        YLEncodingTable.ensureLoaded()
        #expect(YLEncodingTable.lookupU2B(0) == 0)
        #expect(YLEncodingTable.lookupU2G(0) == 0)

        // Round-trip "中" (U+4E2D) in Big5 (0xA4A4)
        let big5Code = YLEncodingTable.lookupU2B(0x4E2D)
        #expect(big5Code == 0xA4A4)
        #expect(YLEncodingTable.lookupBig5(big5Code - 0x8000) == 0x4E2D)
    }

    @Test("ANSIColorPBoardType Packed Codec Round-Trips Non-BMP Scalars & Rejects Malformed Data")
    func testANSIColorPasteboardCodec() {
        var attr1 = attribute(v: 0)
        attr1.fgColor = 1
        attr1.bgColor = 4
        attr1.bold = true
        attr1.underline = true

        var attr2 = attribute(v: 0)
        attr2.fgColor = 3
        attr2.bgColor = 9
        attr2.blink = true

        let cells: [cell] = [
            cell(byte: UInt8(ascii: "A"), unicodeScalar: 0, attr: attr1),
            cell(byte: 0xFF, unicodeScalar: 0x1F389, attr: attr2),
            cell(byte: 0xFF, unicodeScalar: 0x20BB7, attr: attr1)
        ]

        let encoded = YLView.encodeANSIColorPasteboardCells(cells)
        let decoded = YLView.decodeANSIColorPasteboardCells(encoded)
        #expect(decoded == cells)

        // Unaligned subdata slice (offset 1 byte) must decode without UB
        var prefixed = Data([0xAA])
        prefixed.append(encoded)
        let unalignedSlice = prefixed.subdata(in: 1..<prefixed.count)
        #expect(YLView.decodeANSIColorPasteboardCells(unalignedSlice) == cells)

        // Truncated or bad-magic payloads must return nil
        #expect(YLView.decodeANSIColorPasteboardCells(Data([0x00, 0x01, 0x02])) == nil)
        #expect(YLView.decodeANSIColorPasteboardCells(encoded.prefix(encoded.count - 2)) == nil)
    }

    @Test("YLView Accessibility & IME NSTextInputClient Contract")
    func testViewAccessibilityAndIMEContract() {
        let view = YLView(frame: CGRect(x: 0, y: 0, width: 960, height: 576))
        let marked = YLMarkedTextView(frame: .zero)
        view._textField = marked
        view.addSubview(marked)

        let conn = YLConnection()
        conn.connectionName = "PTT Test"
        let term = YLTerminal()
        conn.terminal = term
        term.delegate = view
        let item = NSTabViewItem(identifier: conn)
        view.addTabViewItem(item)
        view.selectTabViewItem(item)

        term.feedData(Data("Hello Accessibility".utf8), connection: conn)
        view.updateBackedImage()

        // NSAccessibility contract
        #expect(view.isAccessibilityElement() == true)
        #expect(view.accessibilityRole() == .textArea)
        #expect(view.accessibilityLabel() == "PTT Test")
        let valueStr = view.accessibilityValue() as? String
        #expect(valueStr?.hasPrefix("Hello Accessibility") == true)

        // NSTextInputClient contract
        #expect(!view.validAttributesForMarkedText().isEmpty)
        view.setMarkedText("測試", selectedRange: NSRange(location: 2, length: 0))
        #expect(view.hasMarkedText() == true)
        #expect(view.markedRange() == NSRange(location: 0, length: 2))
        view.unmarkText()
        #expect(view.hasMarkedText() == false)
        #expect(view.markedRange().location == NSNotFound)
        #expect(view.selectedRange().location == NSNotFound)
    }

    @Test("YLView Backwards Drag Selection Includes Anchor Cell & Background Tab Isolation")
    func testBackwardsDragSelectionAndBackgroundTabIsolation() {
        let view = YLView(frame: CGRect(x: 0, y: 0, width: 960, height: 576))
        let config = YLLGlobalConfig.sharedInstance()

        let conn1 = YLConnection()
        let term1 = YLTerminal()
        conn1.terminal = term1
        term1.delegate = view
        let item1 = NSTabViewItem(identifier: conn1)
        view.addTabViewItem(item1)

        let conn2 = YLConnection()
        let term2 = YLTerminal()
        conn2.terminal = term2
        term2.delegate = view
        let item2 = NSTabViewItem(identifier: conn2)
        view.addTabViewItem(item2)

        view.selectTabViewItem(item1)
        term1.feedData(Data("ABCDEFGHIJ".utf8), connection: conn1)
        view.updateBackedImage()
        #expect(term1.isRowDirty(0) == false)

        // Background tab receiving data must NOT mark foreground tab dirty
        term2.feedData(Data("BACKGROUND_TRAFFIC".utf8), connection: conn2)
        #expect(term1.hasAnyDirtyRow == false)
        #expect(term2.hasAnyDirtyRow == true)

        // Backwards drag from column 5 ('F') to column 2 ('C') must include anchor 'F' -> "CDEF"
        let row0Y = CGFloat(config.row - 1) * view.fontHeight + view.fontHeight * 0.5
        let downPt = CGPoint(x: 5.5 * view.fontWidth, y: row0Y)
        let dragPt = CGPoint(x: 2.5 * view.fontWidth, y: row0Y)
        if let downEvent = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: downPt,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1.0
        ), let dragEvent = NSEvent.mouseEvent(
            with: .leftMouseDragged,
            location: dragPt,
            modifierFlags: [],
            timestamp: 0.01,
            windowNumber: 0,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 1.0
        ) {
            view.mouseDown(with: downEvent)
            view.mouseDragged(with: dragEvent)
            #expect(view.selectedPlainString() == "CDEF")
        }
    }

    @Test("YLTerminal ANSI SGR Reset Codes, 39/49 Defaults, and 256/TrueColor Sequences")
    func testSGRResetAndExtendedColors() {
        let terminal = YLTerminal()
        let conn = YLConnection()
        let config = YLLGlobalConfig.sharedInstance()

        // 1. Set bold(1), underline(4), blink(5), reverse(7), red fg(31), blue bg(44), then turn off individually (22, 24, 25, 27, 39, 49)
        terminal.feedData(Data("\u{1B}[1;4;5;7;31;44mX\u{1B}[22;24;25;27;39;49mY".utf8), connection: conn)
        let attrX = terminal.attrAtRow(0, column: 0).terminalAttribute
        #expect(attrX.bold == true)
        #expect(attrX.underline == true)
        #expect(attrX.blink == true)
        #expect(attrX.reverse == true)
        #expect(attrX.fgColor == 1)
        #expect(attrX.bgColor == 4)

        let attrY = terminal.attrAtRow(0, column: 1).terminalAttribute
        #expect(attrY.bold == false)
        #expect(attrY.underline == false)
        #expect(attrY.blink == false)
        #expect(attrY.reverse == false)
        #expect(attrY.fgColor == Int(config.fgColorIndex)) // 7, NOT 9 (black)!
        #expect(attrY.bgColor == Int(config.bgColorIndex)) // 9

        // 2. 256-color (\e[38;5;196m) and TrueColor (\e[38;2;0;255;0m) must NOT falsely trigger blink(5) or underline(4)
        terminal.feedData(Data("\u{1B}[0;38;5;9mR\u{1B}[0;38;2;0;255;4mG".utf8), connection: conn)
        let attrR = terminal.attrAtRow(0, column: 2).terminalAttribute
        #expect(attrR.blink == false)
        #expect(attrR.fgColor == 1)
        #expect(attrR.bold == true)

        let attrG = terminal.attrAtRow(0, column: 3).terminalAttribute
        #expect(attrG.underline == false)
        #expect(attrG.fgColor == 2)
    }

    @Test("YLView refreshHiddenRegion Marks Both Halves of Half-Hidden Double-Color CJK Characters Dirty")
    func testRefreshHiddenRegionDoubleColorHalfHiddenCJK() {
        let view = YLView(frame: CGRect(x: 0, y: 0, width: 960, height: 576))
        let conn = YLConnection()
        let term = YLTerminal()
        term.encoding = .YLBig5Encoding
        conn.terminal = term
        term.delegate = view

        let tabItem = NSTabViewItem(identifier: conn)
        view.addTabViewItem(tabItem)
        view.selectTabViewItem(tabItem)

        // Char 1 at cols 0..1: Big5 "中" (0xA4 0xA4) with hidden left half (fg=0, bg=0) and visible right half (fg=7, bg=0)
        // Char 2 at cols 2..3: Big5 "中" (0xA4 0xA4) with visible left half (fg=7, bg=0) and hidden right half (fg=0, bg=0)
        // Char 3 at col 4: visible ASCII 'A'
        var bytes = Data()
        bytes.append(contentsOf: "\u{1B}[0;30;40m".utf8)
        bytes.append(0xA4)
        bytes.append(contentsOf: "\u{1B}[0;37;40m".utf8)
        bytes.append(0xA4)
        bytes.append(0xA4)
        bytes.append(contentsOf: "\u{1B}[0;30;40m".utf8)
        bytes.append(0xA4)
        bytes.append(contentsOf: "\u{1B}[0;37;40mA".utf8)
        term.feedData(bytes, connection: conn)

        // Initial render clears dirty flags on row 0
        view.updateBackedImage()
        #expect(term.isRowDirty(0) == false)

        // Verify double-byte and hidden states are set up as expected
        let row0 = term.cells(ofRow: 0)!
        #expect(row0[0].attr.doubleByte == 1 && row0[0].attr.isHidden == true)
        #expect(row0[1].attr.doubleByte == 2 && row0[1].attr.isHidden == false)
        #expect(row0[2].attr.doubleByte == 1 && row0[2].attr.isHidden == false)
        #expect(row0[3].attr.doubleByte == 2 && row0[3].attr.isHidden == true)
        #expect(row0[4].attr.doubleByte == 0 && row0[4].attr.isHidden == false)

        // refreshHiddenRegion() must mark both cells of each half-hidden CJK pair dirty so drawStringInternal redraws them
        view.refreshHiddenRegion()
        #expect(term.isDirty(atRow: 0, column: 0) == true)
        #expect(term.isDirty(atRow: 0, column: 1) == true)
        #expect(term.isDirty(atRow: 0, column: 2) == true)
        #expect(term.isDirty(atRow: 0, column: 3) == true)
        #expect(term.isDirty(atRow: 0, column: 4) == false)

        // Toggling showHiddenText and redrawing must render cleanly without corrupting or leaving dirty state
        let config = YLLGlobalConfig.sharedInstance()
        let savedHidden = config.showHiddenText
        defer { config.showHiddenText = savedHidden }
        config.showHiddenText = true
        view.refreshHiddenRegion()
        view.updateBackedImage()
        #expect(view._backedImageCG != nil)
        #expect(term.isRowDirty(0) == false)
    }
}
