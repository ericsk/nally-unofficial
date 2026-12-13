import Cocoa
import CoreText
import CoreGraphics

// MARK: - Cached Render Style Snapshot
@MainActor
final class RenderStyleCache {
    var cgColors: ContiguousArray<CGColor> = ContiguousArray(repeating: CGColor(gray: 0, alpha: 1), count: 20)
    var englishCTFont: CTFont?
    var chineseCTFont: CTFont?
    var englishDescent: CGFloat = 0
    var chineseDescent: CGFloat = 0
    var englishPaddingLeft: CGFloat = 1.0
    var englishPaddingBottom: CGFloat = 2.0
    var chinesePaddingLeft: CGFloat = 1.0
    var chinesePaddingBottom: CGFloat = 1.0
    var shouldSmoothFonts: Bool = false
    var showHiddenText: Bool = false
    var fontWidth: CGFloat = 12.0
    var fontHeight: CGFloat = 24.0
    var row: Int = 24
    var column: Int = 80

    // Pre-cached 128-entry ASCII glyph table for zero-CoreText-shaping fast path
    var asciiGlyphs: ContiguousArray<CGGlyph> = ContiguousArray(repeating: 0, count: 128)
    private var cachedASCIIFont: CTFont?

    // Pre-cached triangle CGPaths (rebuilt only on fontWidth / fontHeight change)
    var trianglePaths: [CGPath] = []
    var triangleDoubleColorPaths: [(CGPath, CGPath)] = []
    private var cachedGeometryWidth: CGFloat = -1
    private var cachedGeometryHeight: CGFloat = -1

    func refresh(from config: YLLGlobalConfig, fontWidth: CGFloat, fontHeight: CGFloat) {
        self.fontWidth = fontWidth
        self.fontHeight = fontHeight
        self.row = Int(config.row)
        self.column = Int(config.column)
        self.englishPaddingLeft = config.englishFontPaddingLeft
        self.englishPaddingBottom = config.englishFontPaddingBottom
        self.chinesePaddingLeft = config.chineseFontPaddingLeft
        self.chinesePaddingBottom = config.chineseFontPaddingBottom
        self.shouldSmoothFonts = config.shouldSmoothFonts
        self.showHiddenText = config.showHiddenText

        for i in 0..<10 {
            cgColors[i] = config.colorAtIndex(Int32(i), hilite: false).cgColor
            cgColors[10 + i] = config.colorAtIndex(Int32(i), hilite: true).cgColor
        }

        if let eFont = config.englishCTFont {
            if cachedASCIIFont !== eFont {
                englishCTFont = eFont
                englishDescent = CTFontGetDescent(eFont)
                cachedASCIIFont = eFont
                let asciiUnits = ContiguousArray<UniChar>(0..<128)
                for idx in 0..<128 { asciiGlyphs[idx] = 0 }
                asciiGlyphs.withUnsafeMutableBufferPointer { glyphBuf in
                    asciiUnits.withUnsafeBufferPointer { unitBuf in
                        if let uPtr = unitBuf.baseAddress, let gPtr = glyphBuf.baseAddress {
                            _ = CTFontGetGlyphsForCharacters(eFont, uPtr, gPtr, 128)
                        }
                    }
                }
            }
        }

        if let cFont = config.chineseCTFont {
            if chineseCTFont !== cFont {
                chineseCTFont = cFont
                chineseDescent = CTFontGetDescent(cFont)
            }
        }

        if cachedGeometryWidth != fontWidth || cachedGeometryHeight != fontHeight || trianglePaths.count != 4 {
            rebuildTrianglePaths(fontWidth: fontWidth, fontHeight: fontHeight)
            cachedGeometryWidth = fontWidth
            cachedGeometryHeight = fontHeight
        }
    }

    @inline(__always)
    func cgColor(index: Int, hilite: Bool) -> CGColor {
        let clamped = (index >= 0 && index < 10) ? index : 9
        return cgColors[(hilite ? 10 : 0) + clamped]
    }

    private func rebuildTrianglePaths(fontWidth: CGFloat, fontHeight: CGFloat) {
        let pts = [
            CGPoint(x: fontWidth, y: 0.0),
            CGPoint(x: 0.0, y: 0.0),
            CGPoint(x: 0.0, y: fontHeight),
            CGPoint(x: fontWidth, y: fontHeight),
            CGPoint(x: fontWidth * 2, y: fontHeight),
            CGPoint(x: fontWidth * 2, y: 0.0)
        ]

        let singleIndices = [[1, 4, 5], [1, 2, 5], [1, 2, 4], [2, 4, 5]]
        var singles: [CGPath] = []
        singles.reserveCapacity(4)
        for indices in singleIndices {
            let path = CGMutablePath()
            path.move(to: pts[indices[0]])
            path.addLine(to: pts[indices[1]])
            path.addLine(to: pts[indices[2]])
            path.closeSubpath()
            singles.append(path)
        }
        self.trianglePaths = singles

        let doubleIndices1 = [[0, 1, -1], [0, 1, 2], [1, 2, 3], [2, 3, -1]]
        let doubleIndices2 = [[4, 5, 0], [5, 0, -1], [3, 4, -1], [3, 4, 5]]
        var doubles: [(CGPath, CGPath)] = []
        doubles.reserveCapacity(4)
        let center = CGPoint(x: fontWidth, y: fontHeight / 2.0)
        for t in 0..<4 {
            let p1 = CGMutablePath()
            p1.move(to: center)
            for idx in doubleIndices1[t] where idx >= 0 {
                p1.addLine(to: pts[idx])
            }
            p1.closeSubpath()

            let p2 = CGMutablePath()
            p2.move(to: center)
            for idx in doubleIndices2[t] where idx >= 0 {
                p2.addLine(to: pts[idx])
            }
            p2.closeSubpath()

            doubles.append((p1, p2))
        }
        self.triangleDoubleColorPaths = doubles
    }
}

// MARK: - Zero-Allocation Reusable Row Drawing Scratch Buffers
@MainActor
private final class RowDrawingBuffer {
    struct DoubleColorFastDraw {
        let glyph: CGGlyph
        let leftCol: Int
        let origin: CGPoint
        let leftAttr: attribute
    }

    struct FallbackEntry {
        let cellCol: Int
        let origin: CGPoint
        let isDoubleByte: Bool
        let isDoubleColor: Bool
        let isHiddenStroke: Bool
        let attr: attribute
        let leftAttr: attribute
    }

    // Fast-path ASCII batch buffers
    var asciiGlyphs: [CGGlyph] = []
    var asciiPositions: [CGPoint] = []

    // Fast-path BMP CJK batch buffers
    var cjkGlyphs: [CGGlyph] = []
    var cjkPositions: [CGPoint] = []
    var cjkDoubleColorDraws: [DoubleColorFastDraw] = []

    // Fallback CTLine buffers (only populated when font cascade / non-BMP is needed)
    var fallbackUTF16: [UniChar] = []
    var fallbackEntries: [FallbackEntry] = []
    var utf16ToEntry: [Int] = []
    var runGlyphs: [CGGlyph] = []
    var runPositions: [CGPoint] = []
    var runStringIndices: [CFIndex] = []

    func prepareForRow(columns: Int) {
        let cap = max(columns, 16)
        if asciiGlyphs.capacity < cap {
            asciiGlyphs.reserveCapacity(cap)
            asciiPositions.reserveCapacity(cap)
            cjkGlyphs.reserveCapacity(cap)
            cjkPositions.reserveCapacity(cap)
        }
        asciiGlyphs.removeAll(keepingCapacity: true)
        asciiPositions.removeAll(keepingCapacity: true)
        cjkGlyphs.removeAll(keepingCapacity: true)
        cjkPositions.removeAll(keepingCapacity: true)
        cjkDoubleColorDraws.removeAll(keepingCapacity: true)
        fallbackUTF16.removeAll(keepingCapacity: true)
        fallbackEntries.removeAll(keepingCapacity: true)
        utf16ToEntry.removeAll(keepingCapacity: true)
    }

    func ensureRunCapacity(_ count: Int) {
        if runGlyphs.count < count {
            runGlyphs = [CGGlyph](repeating: 0, count: count)
            runPositions = [CGPoint](repeating: .zero, count: count)
            runStringIndices = [CFIndex](repeating: 0, count: count)
        }
    }

    func enqueueFallback(scalar: UInt32, entry: FallbackEntry) {
        guard let us = UnicodeScalar(scalar) else { return }
        let entryIdx = fallbackEntries.count
        fallbackEntries.append(entry)
        for unit in us.utf16 {
            fallbackUTF16.append(unit)
            utf16ToEntry.append(entryIdx)
        }
    }
}

@MainActor
private let sharedRowDrawingBuffer = RowDrawingBuffer()

// MARK: - CoreText & Fast-Path Drawing
extension YLView {

    @inline(__always)
    private func isSpecialSymbol(_ scalar: UInt32) -> Bool {
        if scalar == 0x25FC { return true } // ◼ BLACK SQUARE
        if scalar >= 0x2581 && scalar <= 0x2588 { return true } // BLOCK ▁▂▃▄▅▆▇█
        if scalar >= 0x2589 && scalar <= 0x258F { return true } // BLOCK ▉▊▋▌▍▎▏
        if scalar >= 0x25E2 && scalar <= 0x25E5 { return true } // TRIANGLE ◢◣◤◥
        return false
    }

    private nonisolated static func drawGlyphBatch(
        font: CTFont,
        context: CGContext,
        fgColor: CGColor,
        hiddenStroke: Bool,
        glyphs: inout [CGGlyph],
        positions: inout [CGPoint]
    ) {
        let count = min(glyphs.count, positions.count)
        guard count > 0 else { return }
        context.setFillColor(fgColor)
        context.setTextDrawingMode(hiddenStroke ? .stroke : .fill)
        glyphs.withUnsafeBufferPointer { gBuf in
            positions.withUnsafeBufferPointer { pBuf in
                if let gPtr = gBuf.baseAddress, let pPtr = pBuf.baseAddress {
                    CTFontDrawGlyphs(font, gPtr, pPtr, count, context)
                }
            }
        }
        glyphs.removeAll(keepingCapacity: true)
        positions.removeAll(keepingCapacity: true)
    }

    @objc(drawStringForRow:context:)
    public func drawString(forRow r: Int32, context myCGContext: CGContext) {
        guard let ds = self.frontMostTerminal() else { return }
        let config = YLLGlobalConfig.sharedInstance()
        renderStyleCache.refresh(from: config, fontWidth: _fontWidth, fontHeight: _fontHeight)
        let rowOriginY = CGFloat(renderStyleCache.row - 1 - Int(r)) * _fontHeight
        drawStringInternal(forRow: r, context: myCGContext, rowOriginY: rowOriginY, terminal: ds, style: renderStyleCache)
    }

    func drawStringInternal(
        forRow r: Int32,
        context myCGContext: CGContext,
        rowOriginY: CGFloat,
        terminal ds: YLTerminal,
        style: RenderStyleCache
    ) {
        let gColumn = style.column
        guard gColumn > 0 else { return }

        let termEncoding = ds.encoding
        let showHiddenText = style.showHiddenText
        let ePaddingLeft = style.englishPaddingLeft
        let eBaselineY = rowOriginY + style.englishDescent + style.englishPaddingBottom
        let cPaddingLeft = style.chinesePaddingLeft
        let cBaselineY = rowOriginY + style.chineseDescent + style.chinesePaddingBottom

        guard let englishFont = style.englishCTFont, let chineseFont = style.chineseCTFont else { return }

        ds.withRowBuffer(r) { currRow in
            let safeCols = min(gColumn, currRow.count)

            // Find first dirty column
            var x = 0
            while x < safeCols && !ds.isDirty(atRow: r, column: Int32(x)) {
                x += 1
            }
            if x == safeCols { return }

            let start = x
            var end = x
            let buffer = sharedRowDrawingBuffer
            buffer.prepareForRow(columns: safeCols)

            myCGContext.textMatrix = .identity
            myCGContext.setStrokeColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
            myCGContext.setLineWidth(1.0)

            // Active batch style tracking for ASCII fast path
            var asciiFgIdx = -1
            var asciiFgBold = false
            var asciiHiddenStroke = false

            // Active batch style tracking for BMP CJK fast path
            var cjkFgIdx = -1
            var cjkFgBold = false
            var cjkHiddenStroke = false

            // Scan dirty cells in row
            x = start
            while x < safeCols {
                if !ds.isDirty(atRow: r, column: Int32(x)) {
                    x += 1
                    continue
                }
                end = x
                let cellItem = currRow[x]
                let attr = cellItem.attr
                let db = attr.doubleByte

                if db == 0 {
                    let scalar: UInt32
                    if termEncoding == .YLUTF8Encoding && cellItem.unicodeScalar != 0 {
                        scalar = cellItem.unicodeScalar
                    } else {
                        let b = cellItem.byte
                        if b == 0 || b == 0x20 {
                            x += 1
                            continue
                        }
                        scalar = UInt32(b)
                    }

                    let pos = CGPoint(x: CGFloat(x) * fontWidth + ePaddingLeft, y: eBaselineY)
                    let fgIdx = attr.fgColorIndex
                    let fgBold = attr.fgBold
                    let hiddenStroke = showHiddenText && attr.isHidden

                    if scalar < 128 {
                        let glyph = style.asciiGlyphs[Int(scalar)]
                        if glyph != 0 {
                            if !buffer.asciiGlyphs.isEmpty &&
                               (fgIdx != asciiFgIdx || fgBold != asciiFgBold || hiddenStroke != asciiHiddenStroke) {
                                Self.drawGlyphBatch(
                                    font: englishFont,
                                    context: myCGContext,
                                    fgColor: style.cgColor(index: asciiFgIdx, hilite: asciiFgBold),
                                    hiddenStroke: asciiHiddenStroke,
                                    glyphs: &buffer.asciiGlyphs,
                                    positions: &buffer.asciiPositions
                                )
                            }
                            asciiFgIdx = fgIdx
                            asciiFgBold = fgBold
                            asciiHiddenStroke = hiddenStroke
                            buffer.asciiGlyphs.append(glyph)
                            buffer.asciiPositions.append(pos)
                            x += 1
                            continue
                        }
                    }

                    // Single-column BMP character lookup in English font before falling back to CTLine
                    if scalar <= 0xFFFF {
                        var unit = UniChar(scalar)
                        var glyph: CGGlyph = 0
                        if CTFontGetGlyphsForCharacters(englishFont, &unit, &glyph, 1), glyph != 0 {
                            if !buffer.asciiGlyphs.isEmpty &&
                               (fgIdx != asciiFgIdx || fgBold != asciiFgBold || hiddenStroke != asciiHiddenStroke) {
                                Self.drawGlyphBatch(
                                    font: englishFont,
                                    context: myCGContext,
                                    fgColor: style.cgColor(index: asciiFgIdx, hilite: asciiFgBold),
                                    hiddenStroke: asciiHiddenStroke,
                                    glyphs: &buffer.asciiGlyphs,
                                    positions: &buffer.asciiPositions
                                )
                            }
                            asciiFgIdx = fgIdx
                            asciiFgBold = fgBold
                            asciiHiddenStroke = hiddenStroke
                            buffer.asciiGlyphs.append(glyph)
                            buffer.asciiPositions.append(pos)
                            x += 1
                            continue
                        }
                    }

                    buffer.enqueueFallback(
                        scalar: scalar,
                        entry: RowDrawingBuffer.FallbackEntry(
                            cellCol: x,
                            origin: pos,
                            isDoubleByte: false,
                            isDoubleColor: false,
                            isHiddenStroke: hiddenStroke,
                            attr: attr,
                            leftAttr: attr
                        )
                    )
                } else if db == 2 && x > 0 {
                    let leftCell = currRow[x - 1]
                    let attrLeft = leftCell.attr
                    let attrRight = attr

                    let scalar: UInt32
                    if termEncoding == .YLUTF8Encoding && cellItem.unicodeScalar != 0 {
                        scalar = cellItem.unicodeScalar
                    } else {
                        let leftByte = UInt16(leftCell.byte)
                        let rightByte = UInt16(cellItem.byte)
                        let rawCode = (Int(leftByte) << 8) + Int(rightByte) - 0x8000
                        if rawCode >= 0 && rawCode < 32768 {
                            let mapped = (termEncoding == .YLBig5Encoding) ? lookupBig5(UInt16(rawCode)) : lookupGBK(UInt16(rawCode))
                            scalar = UInt32(mapped)
                        } else {
                            scalar = 0
                        }
                    }

                    if scalar == 0 {
                        x += 1
                        continue
                    }

                    if isSpecialSymbol(scalar) {
                        if !buffer.asciiGlyphs.isEmpty {
                            Self.drawGlyphBatch(
                                font: englishFont,
                                context: myCGContext,
                                fgColor: style.cgColor(index: asciiFgIdx, hilite: asciiFgBold),
                                hiddenStroke: asciiHiddenStroke,
                                glyphs: &buffer.asciiGlyphs,
                                positions: &buffer.asciiPositions
                            )
                        }
                        if !buffer.cjkGlyphs.isEmpty {
                            Self.drawGlyphBatch(
                                font: chineseFont,
                                context: myCGContext,
                                fgColor: style.cgColor(index: cjkFgIdx, hilite: cjkFgBold),
                                hiddenStroke: cjkHiddenStroke,
                                glyphs: &buffer.cjkGlyphs,
                                positions: &buffer.cjkPositions
                            )
                        }
                        drawSpecialSymbolInternal(
                            scalar,
                            column: Int32(x - 1),
                            rowOriginY: rowOriginY,
                            leftAttribute: attrLeft,
                            rightAttribute: attrRight,
                            context: myCGContext,
                            style: style
                        )
                    } else {
                        let pos = CGPoint(x: CGFloat(x - 1) * fontWidth + cPaddingLeft, y: cBaselineY)
                        let isDoubleColor = (attrLeft.fgColorIndex != attrRight.fgColorIndex ||
                                             attrLeft.fgBold != attrRight.fgBold ||
                                             (showHiddenText && attrLeft.isHidden != attrRight.isHidden))
                        let fgIdx = attrRight.fgColorIndex
                        let fgBold = attrRight.fgBold
                        let hiddenStroke = showHiddenText && attrRight.isHidden

                        var drewFast = false
                        if scalar <= 0xFFFF {
                            var unit = UniChar(scalar)
                            var glyph: CGGlyph = 0
                            if CTFontGetGlyphsForCharacters(chineseFont, &unit, &glyph, 1), glyph != 0 {
                                if !buffer.cjkGlyphs.isEmpty &&
                                   (fgIdx != cjkFgIdx || fgBold != cjkFgBold || hiddenStroke != cjkHiddenStroke) {
                                    Self.drawGlyphBatch(
                                        font: chineseFont,
                                        context: myCGContext,
                                        fgColor: style.cgColor(index: cjkFgIdx, hilite: cjkFgBold),
                                        hiddenStroke: cjkHiddenStroke,
                                        glyphs: &buffer.cjkGlyphs,
                                        positions: &buffer.cjkPositions
                                    )
                                }
                                cjkFgIdx = fgIdx
                                cjkFgBold = fgBold
                                cjkHiddenStroke = hiddenStroke
                                buffer.cjkGlyphs.append(glyph)
                                buffer.cjkPositions.append(pos)
                                if isDoubleColor {
                                    buffer.cjkDoubleColorDraws.append(
                                        RowDrawingBuffer.DoubleColorFastDraw(
                                            glyph: glyph,
                                            leftCol: x - 1,
                                            origin: pos,
                                            leftAttr: attrLeft
                                        )
                                    )
                                }
                                drewFast = true
                            }
                        }

                        if !drewFast {
                            buffer.enqueueFallback(
                                scalar: scalar,
                                entry: RowDrawingBuffer.FallbackEntry(
                                    cellCol: x,
                                    origin: pos,
                                    isDoubleByte: true,
                                    isDoubleColor: isDoubleColor,
                                    isHiddenStroke: hiddenStroke,
                                    attr: attrRight,
                                    leftAttr: attrLeft
                                )
                            )
                        }
                    }
                }
                x += 1
            }

            // Flush batched fast-path glyphs
            if !buffer.asciiGlyphs.isEmpty {
                Self.drawGlyphBatch(
                    font: englishFont,
                    context: myCGContext,
                    fgColor: style.cgColor(index: asciiFgIdx, hilite: asciiFgBold),
                    hiddenStroke: asciiHiddenStroke,
                    glyphs: &buffer.asciiGlyphs,
                    positions: &buffer.asciiPositions
                )
            }
            if !buffer.cjkGlyphs.isEmpty {
                Self.drawGlyphBatch(
                    font: chineseFont,
                    context: myCGContext,
                    fgColor: style.cgColor(index: cjkFgIdx, hilite: cjkFgBold),
                    hiddenStroke: cjkHiddenStroke,
                    glyphs: &buffer.cjkGlyphs,
                    positions: &buffer.cjkPositions
                )
            }

            // Paint clipped left-half glyphs for fast-path double-color CJK characters
            if !buffer.cjkDoubleColorDraws.isEmpty {
                for dc in buffer.cjkDoubleColorDraws {
                    myCGContext.saveGState()
                    let cellRect = CGRect(
                        x: CGFloat(dc.leftCol) * fontWidth,
                        y: rowOriginY,
                        width: fontWidth,
                        height: fontHeight
                    )
                    myCGContext.clip(to: cellRect)
                    myCGContext.setFillColor(style.cgColor(index: dc.leftAttr.bgColorIndex, hilite: dc.leftAttr.bgBold))
                    myCGContext.fill(cellRect)

                    myCGContext.setFillColor(style.cgColor(index: dc.leftAttr.fgColorIndex, hilite: dc.leftAttr.fgBold))
                    myCGContext.setTextDrawingMode((showHiddenText && dc.leftAttr.isHidden) ? .stroke : .fill)
                    myCGContext.textMatrix = .identity
                    var glyph = dc.glyph
                    var origin = dc.origin
                    CTFontDrawGlyphs(chineseFont, &glyph, &origin, 1, myCGContext)
                    myCGContext.restoreGState()
                }
            }

            // Fallback CTLine path for font cascade / non-BMP emoji / rare scripts
            if !buffer.fallbackUTF16.isEmpty {
                drawFallbackCTLine(
                    buffer: buffer,
                    context: myCGContext,
                    rowOriginY: rowOriginY,
                    style: style
                )
            }

            // Underline pass (zero NSColor/TerminalAttribute overhead)
            var underlineX = start
            while underlineX <= end {
                let uAttr = currRow[underlineX].attr
                if uAttr.underline {
                    let beginColor = uAttr.fgColorIndex
                    let beginBold = uAttr.fgBold
                    let begin = underlineX

                    underlineX += 1
                    while underlineX <= end {
                        let nextAttr = currRow[underlineX].attr
                        if !nextAttr.underline || nextAttr.fgColorIndex != beginColor || nextAttr.fgBold != beginBold {
                            break
                        }
                        underlineX += 1
                    }

                    myCGContext.setStrokeColor(style.cgColor(index: beginColor, hilite: beginBold))
                    myCGContext.setLineWidth(1.0)
                    myCGContext.beginPath()
                    myCGContext.move(to: CGPoint(x: CGFloat(begin) * fontWidth, y: rowOriginY + 0.5))
                    myCGContext.addLine(to: CGPoint(x: CGFloat(underlineX) * fontWidth, y: rowOriginY + 0.5))
                    myCGContext.strokePath()
                    continue
                }
                underlineX += 1
            }
        }
    }

    /// Safe, bounds-checked CoreText fallback path for font-cascade & non-BMP glyphs (e.g. emoji).
    /// Eliminates the P0 CTRunGetGlyphs(length == 0) corruption and all per-run heap allocations.
    private func drawFallbackCTLine(
        buffer: RowDrawingBuffer,
        context myCGContext: CGContext,
        rowOriginY: CGFloat,
        style: RenderStyleCache
    ) {
        let utf16Count = buffer.fallbackUTF16.count
        guard utf16Count > 0 else { return }

        let config = YLLGlobalConfig.sharedInstance()
        let str = String(utf16CodeUnits: buffer.fallbackUTF16, count: utf16Count)
        let mutableAttributedString = NSMutableAttributedString(string: str)

        // Apply font + color runs across UTF-16 ranges safely (clamped 0..<10, no force-unwraps)
        var uIdx = 0
        while uIdx < utf16Count {
            let startU = uIdx
            let firstEntry = buffer.fallbackEntries[buffer.utf16ToEntry[uIdx]]
            let db = firstEntry.isDoubleByte
            let firstAttrV = firstEntry.attr.v

            uIdx += 1
            while uIdx < utf16Count {
                let e = buffer.fallbackEntries[buffer.utf16ToEntry[uIdx]]
                if e.isDoubleByte != db || e.attr.v != firstAttrV {
                    break
                }
                uIdx += 1
            }

            let fgIdx = firstEntry.attr.fgColorIndex
            let clampedIdx = (fgIdx >= 0 && fgIdx < 10) ? fgIdx : 9
            let hilite = firstEntry.attr.fgBold ? 1 : 0
            let attrDict: CFDictionary? = db
                ? config.chineseAttribute(withHilite: hilite, index: clampedIdx)
                : config.englishAttribute(withHilite: hilite, index: clampedIdx)
            if let attrDict {
                CFAttributedStringSetAttributes(mutableAttributedString, CFRangeMake(startU, uIdx - startU), attrDict, true)
            }
        }

        let line = CTLineCreateWithAttributedString(mutableAttributedString)
        let totalGlyphs = CTLineGetGlyphCount(line)
        guard totalGlyphs > 0 else { return }

        let runArray = CTLineGetGlyphRuns(line)
        let runCount = CFArrayGetCount(runArray)
        let showHiddenText = style.showHiddenText

        for runIndex in 0..<runCount {
            guard let rawRun = CFArrayGetValueAtIndex(runArray, runIndex) else { continue }
            let run = unsafeBitCast(rawRun, to: CTRun.self)
            let runGlyphCount = CTRunGetGlyphCount(run)
            guard runGlyphCount > 0 else { continue }

            let attrDict = CTRunGetAttributes(run)
            guard let rawFont = CFDictionaryGetValue(attrDict, Unmanaged.passUnretained(kCTFontAttributeName).toOpaque()) else {
                continue
            }
            let runFont = unsafeBitCast(rawFont, to: CTFont.self)

            let runColor: CGColor
            if let rawColor = CFDictionaryGetValue(attrDict, Unmanaged.passUnretained(kCTForegroundColorAttributeName).toOpaque()) {
                runColor = unsafeBitCast(rawColor, to: CGColor.self)
            } else {
                runColor = style.cgColor(index: 7, hilite: false)
            }

            buffer.ensureRunCapacity(runGlyphCount)

            // Fetch all glyphs and string indices once into reusable buffers (runGlyphCount > 0 guaranteed!)
            buffer.runGlyphs.withUnsafeMutableBufferPointer { gBuf in
                if let gPtr = gBuf.baseAddress {
                    CTRunGetGlyphs(run, CFRangeMake(0, runGlyphCount), gPtr)
                }
            }
            buffer.runStringIndices.withUnsafeMutableBufferPointer { iBuf in
                if let iPtr = iBuf.baseAddress {
                    CTRunGetStringIndices(run, CFRangeMake(0, runGlyphCount), iPtr)
                }
            }

            // Populate exact cell positions using bounds-checked string indices
            for g in 0..<runGlyphCount {
                let strIdx = buffer.runStringIndices[g]
                if strIdx >= 0 && strIdx < buffer.utf16ToEntry.count {
                    let entry = buffer.fallbackEntries[buffer.utf16ToEntry[strIdx]]
                    buffer.runPositions[g] = entry.origin
                } else {
                    buffer.runPositions[g] = .zero
                }
            }

            var textMatrix = CTRunGetTextMatrix(run)
            textMatrix.tx = 0
            textMatrix.ty = 0
            myCGContext.textMatrix = textMatrix
            myCGContext.setFillColor(runColor)
            myCGContext.setStrokeColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
            myCGContext.setLineWidth(1.0)

            let firstStrIdx = buffer.runStringIndices[0]
            var currentHiddenStroke = (firstStrIdx >= 0 && firstStrIdx < buffer.utf16ToEntry.count)
                ? buffer.fallbackEntries[buffer.utf16ToEntry[firstStrIdx]].isHiddenStroke
                : false

            // Start at runGlyphIndex = 1 and guard len > 0 so zero-length slices are impossible
            var location = 0
            var runGlyphIndex = 1
            while runGlyphIndex <= runGlyphCount {
                let isAtEnd = (runGlyphIndex == runGlyphCount)
                let nextHiddenStroke: Bool
                if !isAtEnd {
                    let strIdx = buffer.runStringIndices[runGlyphIndex]
                    nextHiddenStroke = (strIdx >= 0 && strIdx < buffer.utf16ToEntry.count)
                        ? buffer.fallbackEntries[buffer.utf16ToEntry[strIdx]].isHiddenStroke
                        : false
                } else {
                    nextHiddenStroke = currentHiddenStroke
                }

                if isAtEnd || nextHiddenStroke != currentHiddenStroke {
                    let len = runGlyphIndex - location
                    if len > 0 {
                        myCGContext.setTextDrawingMode(currentHiddenStroke ? .stroke : .fill)
                        buffer.runGlyphs.withUnsafeBufferPointer { gBuf in
                            buffer.runPositions.withUnsafeBufferPointer { pBuf in
                                if let gPtr = gBuf.baseAddress, let pPtr = pBuf.baseAddress {
                                    CTFontDrawGlyphs(runFont, gPtr + location, pPtr + location, len, myCGContext)
                                }
                            }
                        }
                    }
                    location = runGlyphIndex
                    currentHiddenStroke = nextHiddenStroke
                }
                runGlyphIndex += 1
            }

            // Double-color left-half clip redraws using already-fetched runGlyphs (zero heap alloc)
            for g in 0..<runGlyphCount {
                let strIdx = buffer.runStringIndices[g]
                guard strIdx >= 0 && strIdx < buffer.utf16ToEntry.count else { continue }
                let entry = buffer.fallbackEntries[buffer.utf16ToEntry[strIdx]]
                guard entry.isDoubleColor && entry.cellCol > 0 else { continue }

                let leftCol = entry.cellCol - 1
                let leftAttr = entry.leftAttr

                myCGContext.saveGState()
                let cellRect = CGRect(
                    x: CGFloat(leftCol) * fontWidth,
                    y: rowOriginY,
                    width: fontWidth,
                    height: fontHeight
                )
                myCGContext.clip(to: cellRect)
                myCGContext.setFillColor(style.cgColor(index: leftAttr.bgColorIndex, hilite: leftAttr.bgBold))
                myCGContext.fill(cellRect)

                myCGContext.setFillColor(style.cgColor(index: leftAttr.fgColorIndex, hilite: leftAttr.fgBold))
                myCGContext.setTextDrawingMode((showHiddenText && leftAttr.isHidden) ? .stroke : .fill)
                myCGContext.textMatrix = textMatrix
                var glyph = buffer.runGlyphs[g]
                var origin = entry.origin
                CTFontDrawGlyphs(runFont, &glyph, &origin, 1, myCGContext)
                myCGContext.restoreGState()
            }
        }
    }

    @objc(updateBackgroundForRow:from:to:context:)
    public func updateBackground(forRow r: Int32, from start: Int32, to end: Int32, context: CGContext) {
        guard let ds = self.frontMostTerminal() else { return }
        let config = YLLGlobalConfig.sharedInstance()
        renderStyleCache.refresh(from: config, fontWidth: _fontWidth, fontHeight: _fontHeight)
        let rowOriginY = CGFloat(renderStyleCache.row - 1 - Int(r)) * _fontHeight
        updateBackgroundInternal(forRow: r, from: start, to: end, context: context, rowOriginY: rowOriginY, terminal: ds, style: renderStyleCache)
    }

    func updateBackgroundInternal(
        forRow r: Int32,
        from start: Int32,
        to end: Int32,
        context: CGContext,
        rowOriginY: CGFloat,
        terminal ds: YLTerminal,
        style: RenderStyleCache
    ) {
        let startCol = max(0, Int(start))
        let endCol = min(Int(end), style.column)
        guard startCol < endCol else { return }

        ds.withRowBuffer(r) { currRow in
            let clampedEnd = min(endCol, currRow.count)
            guard startCol < clampedEnd else { return }

            var runStart = startCol
            var lastBg = currRow[runStart].attr.bgColorIndex
            var lastBold = currRow[runStart].attr.bgBold

            var c = runStart + 1
            while c < clampedEnd {
                let currAttr = currRow[c].attr
                let currentBg = currAttr.bgColorIndex
                let currentBold = currAttr.bgBold
                if currentBg != lastBg || currentBold != lastBold {
                    let rect = CGRect(
                        x: CGFloat(runStart) * fontWidth,
                        y: rowOriginY,
                        width: fontWidth * CGFloat(c - runStart),
                        height: fontHeight
                    )
                    context.setFillColor(style.cgColor(index: lastBg, hilite: lastBold))
                    context.fill(rect)

                    runStart = c
                    lastBg = currentBg
                    lastBold = currentBold
                }
                c += 1
            }

            let rect = CGRect(
                x: CGFloat(runStart) * fontWidth,
                y: rowOriginY,
                width: fontWidth * CGFloat(clampedEnd - runStart),
                height: fontHeight
            )
            context.setFillColor(style.cgColor(index: lastBg, hilite: lastBold))
            context.fill(rect)
        }
    }

    public func drawSpecialSymbol(
        _ ch: unichar,
        forRow r: Int32,
        column c: Int32,
        leftAttribute attr1: attribute,
        rightAttribute attr2: attribute,
        context: CGContext
    ) {
        let config = YLLGlobalConfig.sharedInstance()
        renderStyleCache.refresh(from: config, fontWidth: _fontWidth, fontHeight: _fontHeight)
        let rowOriginY = CGFloat(renderStyleCache.row - 1 - Int(r)) * _fontHeight
        drawSpecialSymbolInternal(
            UInt32(ch),
            column: c,
            rowOriginY: rowOriginY,
            leftAttribute: attr1,
            rightAttribute: attr2,
            context: context,
            style: renderStyleCache
        )
    }

    private func drawSpecialSymbolInternal(
        _ ch: UInt32,
        column c: Int32,
        rowOriginY: CGFloat,
        leftAttribute attr1: attribute,
        rightAttribute attr2: attribute,
        context: CGContext,
        style: RenderStyleCache
    ) {
        let colorIndex1 = attr1.fgColorIndex
        let colorIndex2 = attr2.fgColorIndex
        let bold1 = attr1.fgBold
        let bold2 = attr2.fgBold

        context.saveGState()
        context.translateBy(x: CGFloat(c) * fontWidth, y: rowOriginY)

        if colorIndex1 == colorIndex2 && bold1 == bold2 {
            context.setFillColor(style.cgColor(index: colorIndex1, hilite: bold1))

            if ch == 0x25FC { // ◼ BLACK SQUARE
                context.fill(CGRect(x: 1.0, y: 1.0, width: fontWidth * 2 - 2, height: fontHeight - 2))
            } else if ch >= 0x2581 && ch <= 0x2588 { // BLOCK ▁▂▃▄▅▆▇█
                let idx = Int(ch - 0x2581)
                context.fill(CGRect(x: 0.0, y: 0.0, width: fontWidth * 2, height: fontHeight * CGFloat(idx + 1) / 8.0))
            } else if ch >= 0x2589 && ch <= 0x258F { // BLOCK ▉▊▋▌▍▎▏
                let idx = Int(ch - 0x2589)
                context.fill(CGRect(x: 0.0, y: 0.0, width: fontWidth * CGFloat(7 - idx) / 4.0, height: fontHeight))
            } else if ch >= 0x25E2 && ch <= 0x25E5 { // TRIANGLE ◢◣◤◥
                let idx = Int(ch - 0x25E2)
                if idx < style.trianglePaths.count {
                    context.addPath(style.trianglePaths[idx])
                    context.fillPath()
                }
            }
        } else { // double color
            let cgColor1 = style.cgColor(index: colorIndex1, hilite: bold1)
            let cgColor2 = style.cgColor(index: colorIndex2, hilite: bold2)

            if ch == 0x25FC { // ◼ BLACK SQUARE
                context.setFillColor(cgColor1)
                context.fill(CGRect(x: 1.0, y: 1.0, width: fontWidth - 1, height: fontHeight - 2))
                context.setFillColor(cgColor2)
                context.fill(CGRect(x: fontWidth, y: 1.0, width: fontWidth - 1, height: fontHeight - 2))
            } else if ch >= 0x2581 && ch <= 0x2588 { // BLOCK ▁▂▃▄▅▆▇█
                let idx = Int(ch - 0x2581)
                let h = fontHeight * CGFloat(idx + 1) / 8.0
                context.setFillColor(cgColor1)
                context.fill(CGRect(x: 0.0, y: 0.0, width: fontWidth, height: h))
                context.setFillColor(cgColor2)
                context.fill(CGRect(x: fontWidth, y: 0.0, width: fontWidth, height: h))
            } else if ch >= 0x2589 && ch <= 0x258F { // BLOCK ▉▊▋▌▍▎▏
                let idx = Int(ch - 0x2589)
                let w1 = (7 - idx >= 4) ? fontWidth : (fontWidth * CGFloat(7 - idx) / 4.0)
                let w2 = (7 - idx <= 4) ? 0.0 : (fontWidth * CGFloat(3 - idx) / 4.0)
                context.setFillColor(cgColor1)
                context.fill(CGRect(x: 0.0, y: 0.0, width: w1, height: fontHeight))
                if w2 > 0 {
                    context.setFillColor(cgColor2)
                    context.fill(CGRect(x: fontWidth, y: 0.0, width: w2, height: fontHeight))
                }
            } else if ch >= 0x25E2 && ch <= 0x25E5 { // TRIANGLE ◢◣◤◥
                let idx = Int(ch - 0x25E2)
                if idx < style.triangleDoubleColorPaths.count {
                    let (path1, path2) = style.triangleDoubleColorPaths[idx]
                    context.setFillColor(cgColor1)
                    context.addPath(path1)
                    context.fillPath()
                    context.setFillColor(cgColor2)
                    context.addPath(path2)
                    context.fillPath()
                }
            }
        }

        context.restoreGState()
    }
}
