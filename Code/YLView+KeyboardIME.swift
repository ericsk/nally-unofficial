import Cocoa
import CoreText
import os

private let imeLogger = Logger(subsystem: "org.yllan.Nally", category: "KeyboardIME")

extension YLView: @preconcurrency NSTextInputClient {
    public override func keyDown(with event: NSEvent) {
        clearSelection()

        guard let characters = event.characters, let c = characters.utf16.first else {
            super.keyDown(with: event)
            return
        }

        frontMostTerminal()?.hasMessage = false

        let modifierFlags = event.modifierFlags

        // Only send single-byte Ctrl sequences for ASCII range (< 0x80);
        // do NOT truncate AppKit function keys (0xF700...0xF8FF) to low byte!
        if modifierFlags.contains(.control) && !modifierFlags.contains(.command) && c < 0x80 {
            var byte = UInt8(c)
            frontMostConnection()?.sendBytes(&byte, length: 1)
            return
        } else if modifierFlags.contains(.command) {
            let codeByte: UInt8
            switch c {
            case UInt16(NSUpArrowFunctionKey):
                codeByte = 0x35
            case UInt16(NSDownArrowFunctionKey):
                codeByte = 0x36
            case UInt16(NSLeftArrowFunctionKey):
                codeByte = 0x31
            case UInt16(NSRightArrowFunctionKey):
                codeByte = 0x34
            default:
                codeByte = 0x00
            }

            if codeByte != 0x00 {
                var seq: (UInt8, UInt8, UInt8, UInt8) = (0x1B, 0x5B, codeByte, 0x7E)
                withUnsafeBytes(of: &seq) { raw in
                    if let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                        frontMostConnection()?.sendBytes(base, length: 4)
                    }
                }
            } else {
                super.keyDown(with: event)
            }
            return
        }

        let isArrow = c == NSUpArrowFunctionKey ||
                      c == NSDownArrowFunctionKey ||
                      c == NSRightArrowFunctionKey ||
                      c == NSLeftArrowFunctionKey

        if isArrow {
            let arrowChar: UInt8
            switch c {
            case UInt16(NSUpArrowFunctionKey):
                arrowChar = UInt8(ascii: "A")
            case UInt16(NSDownArrowFunctionKey):
                arrowChar = UInt8(ascii: "B")
            case UInt16(NSRightArrowFunctionKey):
                arrowChar = UInt8(ascii: "C")
            case UInt16(NSLeftArrowFunctionKey):
                arrowChar = UInt8(ascii: "D")
            default:
                arrowChar = 0
            }

            guard let ds = frontMostTerminal() else { return }

            if !hasMarkedText() {
                ds.updateDoubleByteState(forRow: ds.cursorRow)
                let col = Int(ds.cursorColumn)

                let isDoubleStepCell: Bool = ds.withRowBuffer(ds.cursorRow) { rowCells in
                    if c == NSRightArrowFunctionKey, col >= 0 && col < rowCells.count {
                        return rowCells[col].attr.doubleByte == 1
                    }
                    if c == NSLeftArrowFunctionKey, col > 0 && (col - 1) < rowCells.count {
                        return rowCells[col - 1].attr.doubleByte == 2
                    }
                    return false
                } ?? false

                let detectDoubleByte = frontMostConnection()?.site?.detectDoubleByte ?? YLLGlobalConfig.sharedInstance().detectDoubleByte
                let shouldDoubleStep = (ds.encoding != .YLUTF8Encoding) && detectDoubleByte

                var arrowSeq: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (0x1B, 0x4F, arrowChar, 0x1B, 0x4F, arrowChar)
                let byteLen = (isDoubleStepCell && shouldDoubleStep) ? 6 : 3
                withUnsafeBytes(of: &arrowSeq) { raw in
                    if let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                        frontMostConnection()?.sendBytes(base, length: byteLen)
                    }
                }
                return
            }
        }

        if !hasMarkedText() && c == 0x7F {
            guard let ds = frontMostTerminal() else { return }
            let detectDoubleByte = frontMostConnection()?.site?.detectDoubleByte ?? YLLGlobalConfig.sharedInstance().detectDoubleByte
            let shouldDoubleStep = (ds.encoding != .YLUTF8Encoding) && detectDoubleByte
            let col = Int(ds.cursorColumn)

            let isDeleteDoubleByte: Bool = shouldDoubleStep && (ds.withRowBuffer(ds.cursorRow) { rowCells in
                col > 0 && (col - 1) < rowCells.count && rowCells[col - 1].attr.doubleByte == 2
            } ?? false)

            var bsSeq: (UInt8, UInt8) = (0x08, 0x08)
            withUnsafeBytes(of: &bsSeq) { raw in
                if let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                    frontMostConnection()?.sendBytes(base, length: isDeleteDoubleByte ? 2 : 1)
                }
            }
            return
        }

        interpretKeyEvents([event])
    }

    public override func flagsChanged(with event: NSEvent) {
        let currentFlags = event.modifierFlags
        let viewCursor: NSCursor
        if currentFlags.contains(.command) {
            viewCursor = YLView.initializeCursor
            if let win = self.window {
                let pt = convert(win.mouseLocationOutsideOfEventStream, from: nil)
                evaluateCmdHoverPreview(at: pt, modifierFlags: currentFlags)
            }
        } else {
            viewCursor = NSCursor.arrow
            cancelPendingHoverPreview()
        }
        viewCursor.set()
        super.flagsChanged(with: event)
    }

    @objc public func clearSelection() {
        if _selectionLength != 0 {
            _selectionLength = 0
        }
    }

    // MARK: - NSTextInputClient Protocol
    public func insertText(_ string: Any, replacementRange: NSRange) {
        insertText(string, withDelay: 0)
    }

    @objc(insertText:withDelay:)
    public func insertText(_ string: Any, withDelay microsecond: Int32) {
        _textField?.isHidden = true
        _markedText = nil
        _markedRange = NSRange(location: NSNotFound, length: 0)
        _selectedRange = NSRange(location: NSNotFound, length: 0)

        let str: String
        if let nsStr = string as? NSAttributedString {
            str = nsStr.string
        } else if let s = string as? String {
            str = s
        } else {
            return
        }

        guard !str.isEmpty, let conn = frontMostConnection() else { return }
        let encoding = conn.site?.encoding ?? conn.terminal?.encoding ?? .YLBig5Encoding

        var data = Data()
        if encoding == .YLUTF8Encoding {
            let utf8View = str.utf8
            data.reserveCapacity(utf8View.count)
            for b in utf8View {
                data.append(b == 0x0A ? 0x0D : b)
            }
        } else {
            let utf16View = str.utf16
            data.reserveCapacity(utf16View.count * 2)
            for unit in utf16View {
                let ch = (unit == 0x000A) ? 0x000D : unit
                if ch < 0x007F {
                    data.append(UInt8(ch))
                } else {
                    let code: UInt16 = (encoding == .YLBig5Encoding) ? lookupU2B(ch) : lookupU2G(ch)
                    if code != 0 {
                        data.append(UInt8(code >> 8))
                        data.append(UInt8(code & 0xFF))
                    }
                }
            }
        }

        guard !data.isEmpty else { return }
        sendDataChunked(data, to: conn, microsecondDelay: microsecond)
    }

    @objc(sendDataChunked:toConnection:microsecondDelay:)
    public func sendDataChunked(_ data: Data, to connection: YLConnection, microsecondDelay: Int32) {
        cancelCurrentPaste()

        if microsecondDelay == 0 || data.count <= 32 {
            connection.sendData(data)
            return
        }

        let chunkSize = 32
        let chunkDelayMicros = max(Int(microsecondDelay) * chunkSize, 2_000)
        let currentGen = pasteGeneration

        activePasteTask = Task { @MainActor [weak self, weak connection] in
            guard let conn = connection else { return }
            let total = data.count
            var offset = 0

            while offset < total {
                if Task.isCancelled || !conn.connected {
                    break
                }
                let nextOffset = min(offset + chunkSize, total)
                let chunk = data.subdata(in: offset..<nextOffset)
                conn.sendData(chunk)
                offset = nextOffset

                if offset < total {
                    try? await Task.sleep(for: .microseconds(chunkDelayMicros))
                }
            }

            if let self, self.pasteGeneration == currentGen {
                self.activePasteTask = nil
            }
        }
    }

    public override func doCommand(by aSelector: Selector) {
        if aSelector == #selector(NSResponder.insertNewline(_:)) {
            var ch: UInt8 = 0x0D
            frontMostConnection()?.sendBytes(&ch, length: 1)
        } else if aSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelCurrentPaste()
            var ch: UInt8 = 0x1B
            frontMostConnection()?.sendBytes(&ch, length: 1)
        } else if aSelector == #selector(NSResponder.scrollToBeginningOfDocument(_:)) {
            var seq: (UInt8, UInt8, UInt8, UInt8) = (0x1B, 0x5B, 0x31, 0x7E)
            withUnsafeBytes(of: &seq) { raw in
                if let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                    frontMostConnection()?.sendBytes(base, length: 4)
                }
            }
        } else if aSelector == #selector(NSResponder.scrollToEndOfDocument(_:)) {
            var seq: (UInt8, UInt8, UInt8, UInt8) = (0x1B, 0x5B, 0x34, 0x7E)
            withUnsafeBytes(of: &seq) { raw in
                if let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                    frontMostConnection()?.sendBytes(base, length: 4)
                }
            }
        } else if aSelector == #selector(NSResponder.scrollPageUp(_:)) {
            var seq: (UInt8, UInt8, UInt8, UInt8) = (0x1B, 0x5B, 0x35, 0x7E)
            withUnsafeBytes(of: &seq) { raw in
                if let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                    frontMostConnection()?.sendBytes(base, length: 4)
                }
            }
        } else if aSelector == #selector(NSResponder.scrollPageDown(_:)) {
            var seq: (UInt8, UInt8, UInt8, UInt8) = (0x1B, 0x5B, 0x36, 0x7E)
            withUnsafeBytes(of: &seq) { raw in
                if let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                    frontMostConnection()?.sendBytes(base, length: 4)
                }
            }
        } else if aSelector == #selector(NSResponder.insertTab(_:)) {
            var ch: UInt8 = 0x09
            frontMostConnection()?.sendBytes(&ch, length: 1)
        } else if aSelector == #selector(NSResponder.deleteForward(_:)) {
            var len = 4
            let config = YLLGlobalConfig.sharedInstance()
            let detectDoubleByte = frontMostConnection()?.site?.detectDoubleByte ?? config.detectDoubleByte
            if let ds = frontMostTerminal(),
               ds.encoding != .YLUTF8Encoding,
               detectDoubleByte,
               ds.cursorColumn < (Int32(config.column) - 1) {
                let nextCol = Int(ds.cursorColumn) + 1
                let isDouble = ds.withRowBuffer(ds.cursorRow) { rowCells in
                    nextCol < rowCells.count && rowCells[nextCol].attr.doubleByte == 2
                } ?? false
                if isDouble {
                    len = 8
                }
            }
            var seq: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
                (0x1B, 0x5B, 0x33, 0x7E, 0x1B, 0x5B, 0x33, 0x7E)
            withUnsafeBytes(of: &seq) { raw in
                if let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                    frontMostConnection()?.sendBytes(base, length: len)
                }
            }
        } else {
            imeLogger.debug("Unprocessed selector: \(NSStringFromSelector(aSelector), privacy: .public)")
        }
    }

    @objc(setMarkedText:selectedRange:)
    public func setMarkedText(_ string: Any, selectedRange: NSRange) {
        guard let ds = frontMostTerminal() else { return }

        let attrString: NSAttributedString
        if let str = string as? NSAttributedString {
            attrString = str
        } else if let str = string as? String {
            attrString = NSAttributedString(string: str)
        } else {
            return
        }

        if attrString.length == 0 {
            unmarkText()
            return
        }

        _markedText = attrString
        _selectedRange = selectedRange
        _markedRange = NSRange(location: 0, length: attrString.length)

        _textField?.string = attrString
        _textField?.selectedRange = selectedRange
        _textField?.markedRange = _markedRange

        let config = YLLGlobalConfig.sharedInstance()
        let gRow = Int(config.row)

        var o = CGPoint(
            x: CGFloat(ds.cursorColumn) * _fontWidth,
            y: CGFloat(gRow - 1 - Int(ds.cursorRow)) * _fontHeight + 5.0
        )
        let dy: CGFloat
        if let tf = _textField {
            if o.x + tf.frame.size.width > CGFloat(config.column) * _fontWidth {
                o.x = max(0, CGFloat(config.column) * _fontWidth - tf.frame.size.width)
            }
            if o.y + tf.frame.size.height > CGFloat(gRow) * _fontHeight {
                o.y = CGFloat(gRow - Int(ds.cursorRow)) * _fontHeight - 5.0 - tf.frame.size.height
                dy = o.y + tf.frame.size.height
            } else {
                dy = o.y
            }
            tf.setFrameOrigin(o)
            tf.destination = tf.convert(CGPoint(x: (CGFloat(ds.cursorColumn) + 0.5) * _fontWidth, y: dy), from: self)
            tf.isHidden = false
        }
    }

    public func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        setMarkedText(string, selectedRange: selectedRange)
    }

    public func unmarkText() {
        _textField?.isHidden = true
        _markedText = nil
        _markedRange = NSRange(location: NSNotFound, length: 0)
        _selectedRange = NSRange(location: NSNotFound, length: 0)
    }

    public func selectedRange() -> NSRange {
        return _selectedRange
    }

    public func markedRange() -> NSRange {
        return _markedRange
    }

    public func hasMarkedText() -> Bool {
        return _markedText != nil
    }

    public func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard let markedText = _markedText, range.location != NSNotFound else { return nil }
        var theRange = range
        if theRange.location >= markedText.length { return nil }
        if theRange.location + theRange.length > markedText.length {
            theRange.length = markedText.length - theRange.location
        }
        actualRange?.pointee = theRange
        return markedText.attributedSubstring(from: theRange)
    }

    public func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        return [.underlineStyle, .underlineColor, .backgroundColor, .markedClauseSegment]
    }

    public func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        if let markedText = _markedText, range.location != NSNotFound {
            let loc = min(range.location, markedText.length)
            let len = min(range.length, markedText.length - loc)
            actualRange?.pointee = NSRange(location: loc, length: len)
        } else {
            actualRange?.pointee = NSRange(location: 0, length: 0)
        }

        guard let window = self.window else { return .zero }

        let rectInSelf: CGRect
        if let textField = _textField, !textField.isHidden {
            rectInSelf = textField.frame
        } else if let ds = frontMostTerminal() {
            let gRow = Int(YLLGlobalConfig.sharedInstance().row)
            rectInSelf = CGRect(
                x: CGFloat(ds.cursorColumn) * _fontWidth,
                y: CGFloat(gRow - 1 - Int(ds.cursorRow)) * _fontHeight,
                width: _fontWidth,
                height: _fontHeight
            )
        } else {
            rectInSelf = CGRect(x: 0, y: 0, width: _fontWidth, height: _fontHeight)
        }

        let rectInWindow = self.convert(rectInSelf, to: nil)
        return window.convertToScreen(rectInWindow)
    }

    public func characterIndex(for point: NSPoint) -> Int {
        return 0
    }

    public func attributedString() -> NSAttributedString {
        return NSAttributedString()
    }

    public func fractionOfDistanceThroughGlyph(for point: NSPoint) -> CGFloat {
        return 0
    }

    public func baselineDeltaForCharacter(at index: Int) -> CGFloat {
        return 0
    }
}
