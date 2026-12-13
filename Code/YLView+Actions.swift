import Cocoa
import CoreText

extension YLView {
    // MARK: - Explicit Packed Little-Endian Pasteboard Codec (Zero Alignment UB / Zero Padding Leak)
    // Wire format ("NAL1"):
    //   [0..3]  ASCII magic "NAL1" (0x4E, 0x41, 0x4C, 0x31)
    //   [4..7]  UInt32 little-endian cell count
    //   [8..]   count * 7 bytes:
    //             [0]    byte: UInt8
    //             [1..4] unicodeScalar: UInt32 little-endian
    //             [5..6] attr.v: UInt16 little-endian
    private static let ansiColorMagic: (UInt8, UInt8, UInt8, UInt8) = (0x4E, 0x41, 0x4C, 0x31)
    private static let ansiColorHeaderSize = 8
    private static let ansiColorRecordSize = 7

    static func encodeANSIColorPasteboardCells(_ cells: [cell]) -> Data {
        var data = Data()
        data.reserveCapacity(ansiColorHeaderSize + cells.count * ansiColorRecordSize)
        data.append(ansiColorMagic.0)
        data.append(ansiColorMagic.1)
        data.append(ansiColorMagic.2)
        data.append(ansiColorMagic.3)

        let count = UInt32(cells.count)
        data.append(UInt8(truncatingIfNeeded: count))
        data.append(UInt8(truncatingIfNeeded: count >> 8))
        data.append(UInt8(truncatingIfNeeded: count >> 16))
        data.append(UInt8(truncatingIfNeeded: count >> 24))

        for item in cells {
            data.append(item.byte)
            let scalar = item.unicodeScalar
            data.append(UInt8(truncatingIfNeeded: scalar))
            data.append(UInt8(truncatingIfNeeded: scalar >> 8))
            data.append(UInt8(truncatingIfNeeded: scalar >> 16))
            data.append(UInt8(truncatingIfNeeded: scalar >> 24))
            let attrV = item.attr.v
            data.append(UInt8(truncatingIfNeeded: attrV))
            data.append(UInt8(truncatingIfNeeded: attrV >> 8))
        }
        return data
    }

    static func decodeANSIColorPasteboardCells(_ data: Data) -> [cell]? {
        guard data.count >= ansiColorHeaderSize else { return nil }
        return data.withUnsafeBytes { rawBuffer -> [cell]? in
            guard rawBuffer.count >= ansiColorHeaderSize else { return nil }
            guard rawBuffer[0] == ansiColorMagic.0,
                  rawBuffer[1] == ansiColorMagic.1,
                  rawBuffer[2] == ansiColorMagic.2,
                  rawBuffer[3] == ansiColorMagic.3 else {
                return nil
            }
            let count = Int(UInt32(rawBuffer[4]) |
                            (UInt32(rawBuffer[5]) << 8) |
                            (UInt32(rawBuffer[6]) << 16) |
                            (UInt32(rawBuffer[7]) << 24))
            let availableRecords = (rawBuffer.count - ansiColorHeaderSize) / ansiColorRecordSize
            guard count >= 0, count <= availableRecords else { return nil }

            var cells: [cell] = []
            cells.reserveCapacity(count)
            var offset = ansiColorHeaderSize
            for _ in 0..<count {
                let b = rawBuffer[offset]
                let scalar = UInt32(rawBuffer[offset + 1]) |
                             (UInt32(rawBuffer[offset + 2]) << 8) |
                             (UInt32(rawBuffer[offset + 3]) << 16) |
                             (UInt32(rawBuffer[offset + 4]) << 24)
                let attrV = UInt16(rawBuffer[offset + 5]) |
                            (UInt16(rawBuffer[offset + 6]) << 8)
                cells.append(cell(byte: b, unicodeScalar: scalar, attr: attribute(v: attrV)))
                offset += ansiColorRecordSize
            }
            return cells
        }
    }

    // MARK: - Actions (Copy, Paste, Select)
    @IBAction public func copy(_ sender: Any?) {
        guard let ds = frontMostTerminal(), _selectionLength != 0 else { return }

        let config = YLLGlobalConfig.sharedInstance()
        let gColumn = Int(config.column)
        let gRow = Int(config.row)
        guard gColumn > 0 && gRow > 0 else { return }

        let plainText = selectedPlainString()

        var location: Int
        var length: Int
        if _selectionLength >= 0 {
            location = Int(_selectionLocation)
            length = Int(_selectionLength)
        } else {
            location = Int(_selectionLocation + _selectionLength)
            length = 0 - Int(_selectionLength)
        }
        let maxCells = gRow * gColumn
        location = max(0, min(location, maxCells))
        length = max(0, min(length, maxCells - location))
        guard length > 0 else { return }

        var buffer = [cell]()
        buffer.reserveCapacity(length)
        var emptyCount = 0
        let isUTF8 = (ds.encoding == .YLUTF8Encoding)

        let end = location + length
        var currentIndex = location
        while currentIndex < end {
            let rowIdx = currentIndex / gColumn
            let colStart = currentIndex % gColumn
            let rowEnd = min(end, (rowIdx + 1) * gColumn)
            let colEnd = rowEnd - rowIdx * gColumn

            ds.withRowBuffer(Int32(rowIdx)) { currentRow in
                for colIndex in colStart..<min(colEnd, currentRow.count) {
                    let index = rowIdx * gColumn + colIndex
                    if colIndex == 0 && index != location {
                        var cCell = cell(byte: UInt8(ascii: "\n"), unicodeScalar: 0, attr: attribute(v: 0))
                        if let last = buffer.last {
                            cCell.attr = last.attr
                        }
                        buffer.append(cCell)
                        emptyCount = 0
                    }

                    let srcCell = currentRow[colIndex]
                    if isUTF8 && srcCell.attr.doubleByte == 1 {
                        continue
                    }
                    if srcCell.byte != 0 || srcCell.unicodeScalar != 0 {
                        var cleanAttr = srcCell.attr
                        cleanAttr.doubleByte = 0
                        cleanAttr.url = false

                        if emptyCount > 0 {
                            let spaceCell = cell(byte: UInt8(ascii: " "), unicodeScalar: 0, attr: cleanAttr)
                            for _ in 0..<emptyCount {
                                buffer.append(spaceCell)
                            }
                            emptyCount = 0
                        }

                        var charCell = srcCell
                        charCell.attr = cleanAttr
                        buffer.append(charCell)
                    } else {
                        emptyCount += 1
                    }
                }
            }

            currentIndex = rowEnd
        }

        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(plainText ?? "", forType: .string)
        if !buffer.isEmpty {
            let encoded = Self.encodeANSIColorPasteboardCells(buffer)
            pb.setData(encoded, forType: YLView.ANSIColorPBoardType)
        }
    }

    @IBAction public func pasteColor(_ sender: Any?) {
        guard connected() else { return }
        let pb = NSPasteboard.general
        guard let types = pb.types, types.contains(YLView.ANSIColorPBoardType) else {
            paste(sender)
            return
        }

        guard let data = pb.data(forType: YLView.ANSIColorPBoardType),
              let cells = Self.decodeANSIColorPasteboardCells(data),
              !cells.isEmpty else {
            paste(sender)
            return
        }

        let config = YLLGlobalConfig.sharedInstance()
        let colorKey = frontMostConnection()?.site?.ansiColorKey ?? config.defaultANSIColorKey
        var escBytes = Data()
        switch colorKey {
        case .YLCtrlUANSIColorKey:
            escBytes.append(0x15)
        case .YLEscEscEscANSIColorKey:
            escBytes.append(contentsOf: [0x1B, 0x1B])
        @unknown default:
            escBytes.append(0x1B)
        }

        let defaultFg = Int(config.fgColorIndex)
        let defaultBg = Int(config.bgColorIndex)
        let defaultANSI = TerminalAttribute(
            fgColor: defaultFg,
            bgColor: defaultBg,
            bold: false,
            underline: false,
            blink: false,
            reverse: false,
            doubleByte: 0,
            url: false
        )

        var previousANSI = defaultANSI
        var writeBuffer = Data()
        writeBuffer.reserveCapacity(cells.count * 4)
        let activeEncoding = frontMostConnection()?.site?.encoding ?? frontMostTerminal()?.encoding ?? config.defaultEncoding

        let appendCellPayload = { (item: cell) in
            if activeEncoding == .YLUTF8Encoding, item.unicodeScalar != 0, let scalar = UnicodeScalar(item.unicodeScalar) {
                writeBuffer.append(contentsOf: String(scalar).utf8)
            } else {
                writeBuffer.append(item.byte)
            }
        }

        for cellItem in cells {
            if cellItem.byte == UInt8(ascii: "\n") && cellItem.unicodeScalar == 0 {
                previousANSI = defaultANSI
                writeBuffer.append(escBytes)
                writeBuffer.append(contentsOf: "[m\r".utf8)
                continue
            }

            let currentANSI = cellItem.attr.terminalAttribute

            if currentANSI.blink == previousANSI.blink &&
                currentANSI.bold == previousANSI.bold &&
                currentANSI.underline == previousANSI.underline &&
                currentANSI.reverse == previousANSI.reverse &&
                currentANSI.bgColor == previousANSI.bgColor &&
                currentANSI.fgColor == previousANSI.fgColor {
                appendCellPayload(cellItem)
                continue
            }

            var tmp = ""
            // Clear / Reset
            if (!currentANSI.blink && previousANSI.blink) ||
                (!currentANSI.bold && previousANSI.bold) ||
                (!currentANSI.underline && previousANSI.underline) ||
                (!currentANSI.reverse && previousANSI.reverse) ||
                (currentANSI.bgColor == defaultBg && previousANSI.bgColor != defaultBg) {

                tmp += "[0"
                if currentANSI.blink { tmp += ";5" }
                if currentANSI.bold { tmp += ";1" }
                if currentANSI.underline { tmp += ";4" }
                if currentANSI.reverse { tmp += ";7" }
                if currentANSI.fgColor != defaultFg {
                    tmp += ";\(currentANSI.fgColor + 30)"
                }
                if currentANSI.bgColor != defaultBg {
                    tmp += ";\(currentANSI.bgColor + 40)"
                }
                tmp += "m"
                writeBuffer.append(escBytes)
                writeBuffer.append(contentsOf: tmp.utf8)
                appendCellPayload(cellItem)
                previousANSI = currentANSI
                continue
            }

            // Add attribute
            tmp += "["
            if currentANSI.blink && !previousANSI.blink { tmp += "5;" }
            if currentANSI.bold && !previousANSI.bold { tmp += "1;" }
            if currentANSI.underline && !previousANSI.underline { tmp += "4;" }
            if currentANSI.reverse && !previousANSI.reverse { tmp += "7;" }
            if currentANSI.fgColor != previousANSI.fgColor {
                tmp += "\(currentANSI.fgColor + 30);"
            }
            if currentANSI.bgColor != previousANSI.bgColor {
                tmp += "\(currentANSI.bgColor + 40);"
            }
            if tmp.hasSuffix(";") {
                tmp.removeLast()
            }
            tmp += "m"
            writeBuffer.append(escBytes)
            writeBuffer.append(contentsOf: tmp.utf8)
            appendCellPayload(cellItem)
            previousANSI = currentANSI
        }

        writeBuffer.append(escBytes)
        writeBuffer.append(contentsOf: "[m".utf8)

        if let conn = frontMostConnection() {
            sendDataChunked(writeBuffer, to: conn, microsecondDelay: 100)
        }
    }

    @IBAction public func paste(_ sender: Any?) {
        guard connected() else { return }
        let pb = NSPasteboard.general
        if let str = pb.string(forType: .string) {
            insertText(str, withDelay: 100)
        }
    }

    @objc public func pasteWrap(_ sender: Any?) {
        guard connected() else { return }
        let pb = NSPasteboard.general
        guard let text = pb.string(forType: .string), !text.isEmpty else { return }

        let lineWidth: Int32 = 66
        let lPadding: Int32 = 4

        guard let conn = frontMostConnection() else { return }
        let encoding = conn.site?.encoding ?? conn.terminal?.encoding ?? YLLGlobalConfig.sharedInstance().defaultEncoding

        // Offload large paste wrapping off MainActor now that YLTextSuite is Sendable
        if text.count > 4096 {
            YLEncodingTable.ensureLoaded()
            Task { @MainActor [weak self, weak conn] in
                let padded = await Task.detached(priority: .userInitiated) {
                    let textSuite = YLTextSuite()
                    let wrapped = textSuite.wrapText(text, withLength: lineWidth, encoding: encoding)
                    return textSuite.paddingText(wrapped, withLeftPadding: lPadding)
                }.value
                guard let self, let conn, conn.connected, self.frontMostConnection() === conn else { return }
                self.insertText(padded, withDelay: 50)
            }
        } else {
            let textSuite = YLTextSuite()
            let wrappedText = textSuite.wrapText(text, withLength: lineWidth, encoding: encoding)
            let paddedText = textSuite.paddingText(wrappedText, withLeftPadding: lPadding)
            insertText(paddedText, withDelay: 50)
        }
    }

    @IBAction public override func selectAll(_ sender: Any?) {
        guard frontMostTerminal() != nil else { return }
        let config = YLLGlobalConfig.sharedInstance()
        let gRow = Int(config.row)
        let gColumn = Int(config.column)

        _selectionAnchor = 0
        _selectionLocation = 0
        _selectionLength = Int32(gRow * gColumn)
    }
}
