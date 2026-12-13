//
//  YLTerminal.swift
//  Nally
//
//  Created by Yung-Luen Lan on 2006/9/10.
//  Copyright 2006 yllan.org. All rights reserved.
//

import Cocoa
import os

@MainActor
@objc(YLTerminal)
public final class YLTerminal: NSObject {
    private static let logger = Logger(subsystem: "org.yllan.Nally", category: "Terminal")
    private static let bellSound: NSSound? = NSSound(named: "Whit.aiff")
    private static let bellThrottleDuration: Duration = .milliseconds(150)

    @objc public var row: Int32 = 0 {
        didSet {
            if row != oldValue && isInitialized {
                resizeStorageIfNeeded()
            }
        }
    }
    @objc public var column: Int32 = 0 {
        didSet {
            if column != oldValue && isInitialized {
                resizeStorageIfNeeded()
            }
        }
    }

    @objc public var _cursorX: Int32 = 0
    @objc public var _cursorY: Int32 = 0

    private var _savedCursorX: Int32 = -1
    private var _savedCursorY: Int32 = -1

    private var _fgColor: Int = 7
    private var _bgColor: Int = 9
    private var _bold: Bool = false
    private var _underline: Bool = false
    private var _blink: Bool = false
    private var _reverse: Bool = false
    private var cachedAttrRaw: UInt16 = 0

    // Flat contiguous grid + O(1) row-index indirection table for zero-copy scrolling
    private var isInitialized: Bool = false
    private var rowStride: Int = 81
    private var cellsBuffer: ContiguousArray<cell> = []
    private var rowMap: ContiguousArray<Int> = []
    private var dirty: ContiguousArray<Bool> = []
    private var dirtyRows: ContiguousArray<Bool> = []

    // Coalesced scroll-region dirty bounds during a single feedBuffer pass
    private var isFeedingSpan: Bool = false
    private var pendingScrollDirtyTop: Int = Int.max
    private var pendingScrollDirtyBottom: Int = -1

    // Incremental blink & URL tracking for O(1) idle checks
    private var rowBlinkCount: ContiguousArray<Int> = []
    private var rowBlinkDirty: ContiguousArray<Bool> = []
    private var totalBlinkCount: Int = 0
    private var anyBlinkDirty: Bool = false
    private var rowHasURL: ContiguousArray<Bool> = []
    private var anyURL: Bool = false

    private enum ParserState {
        case normal
        case escape
        case control
        case scs
    }
    private var parserState: ParserState = .normal

    private enum EmulatorStandard {
        case vt100
        case vt102
    }
    private var emustd: EmulatorStandard = .vt102

    private var hasCSParam: Bool = false
    private var csArg: [Int] = []
    private var csTemp: Int = 0

    // Zero-allocation inline UTF-8 state machine
    private var utf8Scalar: UInt32 = 0
    private var utf8Remaining: UInt8 = 0
    private var utf8MinScalar: UInt32 = 0

    // Weak delegate & connection eliminate permanent tab retain cycles
    private weak var _delegate: YLView?
    private weak var _connection: YLConnection?

    private var _scrollBeginRow: Int32 = 0
    private var _scrollEndRow: Int32 = 0

    private var _hasMessage: Bool = false
    private var _gotWrapped: Bool = false

    private var _modeScreenReverse: Bool = false
    private var _modeOriginRelative: Bool = false
    private var _modeWraptext: Bool = true
    private var _modeLNM: Bool = true
    private var _modeIRM: Bool = false

    private var gEmptyAttr: UInt16 = 0
    private var lastBellTime: ContinuousClock.Instant?
    private var lastSyncedDoubleByteEncoding: YLEncoding = .YLBig5Encoding

    // Protocol byte patterns for first-byte-dispatched URL detection
    private static let protoHttp: [UInt8] = Array("http://".utf8)
    private static let protoHttps: [UInt8] = Array("https://".utf8)
    private static let protoFtp: [UInt8] = Array("ftp://".utf8)
    private static let protoTelnet: [UInt8] = Array("telnet://".utf8)
    private static let protoBbs: [UInt8] = Array("bbs://".utf8)
    private static let protoSsh: [UInt8] = Array("ssh://".utf8)
    private static let protoMailto: [UInt8] = Array("mailto:".utf8)

    // Constants
    private let ASC_NUL: UInt8 = 0x00
    private let ASC_ETX: UInt8 = 0x03
    private let ASC_EQT: UInt8 = 0x04
    private let ASC_ENQ: UInt8 = 0x05
    private let ASC_ACK: UInt8 = 0x06
    private let ASC_BEL: UInt8 = 0x07
    private let ASC_BS: UInt8  = 0x08
    private let ASC_HT: UInt8  = 0x09
    private let ASC_LF: UInt8  = 0x0A
    private let ASC_VT: UInt8  = 0x0B
    private let ASC_FF: UInt8  = 0x0C
    private let ASC_CR: UInt8  = 0x0D
    private let ASC_LS1: UInt8 = 0x0E
    private let ASC_LS0: UInt8 = 0x0F
    private let ASC_DLE: UInt8 = 0x10
    private let ASC_DC1: UInt8 = 0x11
    private let ASC_DC2: UInt8 = 0x12
    private let ASC_DC3: UInt8 = 0x13
    private let ASC_DC4: UInt8 = 0x14
    private let ASC_NAK: UInt8 = 0x15
    private let ASC_SYN: UInt8 = 0x16
    private let ASC_ETB: UInt8 = 0x17
    private let ASC_CAN: UInt8 = 0x18
    private let ASC_EM: UInt8  = 0x19
    private let ASC_SUB: UInt8 = 0x1A
    private let ASC_ESC: UInt8 = 0x1B
    private let ASC_FS: UInt8  = 0x1C
    private let ASC_GS: UInt8  = 0x1D
    private let ASC_RS: UInt8  = 0x1E
    private let ASC_US: UInt8  = 0x1F
    private let ASC_DEL: UInt8 = 0x7F

    private let ESC_HASH: UInt8  = 0x23
    private let ESC_sG0: UInt8   = 0x28
    private let ESC_sG1: UInt8   = 0x29
    private let ESC_APPK: UInt8  = 0x3D
    private let ESC_NUMK: UInt8  = 0x3E
    private let ESC_DECSC: UInt8 = 0x37
    private let ESC_DECRC: UInt8 = 0x38
    private let ESC_IND: UInt8   = 0x44
    private let ESC_NEL: UInt8   = 0x45
    private let ESC_RI: UInt8    = 0x4D
    private let ESC_RIS: UInt8   = 0x63
    private let ESC_CSI: UInt8   = 0x5B

    private let CSI_ICH: UInt8     = 0x40
    private let CSI_CUU: UInt8     = 0x41
    private let CSI_CUD: UInt8     = 0x42
    private let CSI_CUF: UInt8     = 0x43
    private let CSI_CUB: UInt8     = 0x44
    private let CSI_CNL: UInt8     = 0x45
    private let CSI_CPL: UInt8     = 0x46
    private let CSI_CHA: UInt8     = 0x47
    private let CSI_CUP: UInt8     = 0x48
    private let CSI_ED: UInt8      = 0x4A
    private let CSI_EL: UInt8      = 0x4B
    private let CSI_IL: UInt8      = 0x4C
    private let CSI_DL: UInt8      = 0x4D
    private let CSI_DCH: UInt8     = 0x50
    private let CSI_HPA: UInt8     = 0x60
    private let CSI_HPR: UInt8     = 0x61
    private let CSI_DA: UInt8      = 0x63
    private let CSI_VPA: UInt8     = 0x64
    private let CSI_VPR: UInt8     = 0x65
    private let CSI_HVP: UInt8     = 0x66
    private let CSI_TBC: UInt8     = 0x67
    private let CSI_SM: UInt8      = 0x68
    private let CSI_HPB: UInt8     = 0x6A
    private let CSI_VPB: UInt8     = 0x6B
    private let CSI_RM: UInt8      = 0x6C
    private let CSI_SGR: UInt8     = 0x6D
    private let CSI_DSR: UInt8     = 0x6E
    private let CSI_DECSTBM: UInt8 = 0x72
    private let CSI_SCP: UInt8     = 0x73
    private let CSI_RCP: UInt8     = 0x75
    private let CSI_CPR: UInt8     = 0x52

    public override init() {
        let config = YLLGlobalConfig.sharedInstance()
        self.row = max(1, Int32(config.row))
        self.column = max(1, Int32(config.column))
        self._scrollBeginRow = 0
        self._scrollEndRow = self.row - 1

        super.init()
        self.csArg.reserveCapacity(16)
        self.allocateStorage()
        self.isInitialized = true
        self.clearAll()
    }

    private func allocateStorage() {
        let rCount = max(1, Int(row))
        let cCount = max(1, Int(column))
        self.rowStride = cCount + 1
        let emptyCell = cell(byte: 0, unicodeScalar: 0, attr: attribute(v: 0))
        self.cellsBuffer = ContiguousArray(repeating: emptyCell, count: rCount * rowStride)
        self.rowMap = ContiguousArray(0..<rCount)
        self.dirty = ContiguousArray(repeating: false, count: rCount * cCount)
        self.dirtyRows = ContiguousArray(repeating: false, count: rCount)
        self.rowBlinkCount = ContiguousArray(repeating: 0, count: rCount)
        self.rowBlinkDirty = ContiguousArray(repeating: false, count: rCount)
        self.totalBlinkCount = 0
        self.anyBlinkDirty = false
        self.rowHasURL = ContiguousArray(repeating: false, count: rCount)
        self.anyURL = false
        self.pendingScrollDirtyTop = Int.max
        self.pendingScrollDirtyBottom = -1
        self._scrollBeginRow = 0
        self._scrollEndRow = Int32(rCount - 1)
    }

    private func resizeStorageIfNeeded() {
        let rCount = max(1, Int(row))
        let cCount = max(1, Int(column))
        let expectedStride = cCount + 1
        if rowMap.count != rCount || rowStride != expectedStride || cellsBuffer.count != rCount * expectedStride {
            allocateStorage()
            clearAll()
        }
    }

    @inline(__always)
    private func rowBase(_ r: Int) -> Int {
        rowMap[r] * rowStride
    }

    private static func approximateANSI8Index(r: Int, g: Int, b: Int) -> Int {
        let bitR = r >= 96 ? 1 : 0
        let bitG = g >= 96 ? 2 : 0
        let bitB = b >= 96 ? 4 : 0
        return bitR | bitG | bitB
    }

    private static func approximateANSI8Index(from256 idx: Int) -> Int {
        if idx >= 0 && idx <= 7 { return idx }
        if idx >= 8 && idx <= 15 { return idx - 8 }
        if idx >= 16 && idx <= 231 {
            let cube = idx - 16
            let r = (cube / 36) * 51
            let g = ((cube / 6) % 6) * 51
            let b = (cube % 6) * 51
            return approximateANSI8Index(r: r, g: g, b: b)
        }
        if idx >= 232 && idx <= 255 {
            return idx >= 244 ? 7 : 0
        }
        return 7
    }

    @inline(__always)
    private func isParameter(_ c: UInt8) -> Bool {
        return c >= 0x30 && c <= 0x3F
    }

    private func updateEmptyAttr() {
        let config = YLLGlobalConfig.sharedInstance()
        var attr = attribute(v: 0)
        attr.fgColor = Int(config.fgColorIndex)
        attr.bgColor = Int(config.bgColorIndex)
        self.gEmptyAttr = attr.v
    }

    @inline(__always)
    private func refreshCachedAttrRaw() {
        var v: UInt16 = UInt16(_fgColor & 0xF)
        v |= UInt16(_bgColor & 0xF) << 4
        if _bold { v |= 1 << 8 }
        if _underline { v |= 1 << 9 }
        if _blink { v |= 1 << 10 }
        if _reverse { v |= 1 << 11 }
        cachedAttrRaw = v
    }

    private func cursorMoveTo(_ x: Int32, _ y: Int32) {
        _cursorX = x
        _cursorY = y
        if _cursorX < 0 { _cursorX = 0 }
        if _cursorX >= column { _cursorX = column - 1 }
        if _cursorY < 0 { _cursorY = 0 }
        if _cursorY >= row { _cursorY = row - 1 }
    }

    // MARK: - Shared O(1) Zero-Copy Scroll Helpers
    private func markRowsDirty(from top: Int, to bottom: Int) {
        let clampedTop = max(0, top)
        let clampedBottom = min(Int(row) - 1, bottom)
        guard clampedTop <= clampedBottom else { return }
        let rowCount = clampedBottom - clampedTop + 1
        let cols = Int(column)
        if cols > 0 {
            let startCell = clampedTop * cols
            let cellCount = rowCount * cols
            dirty.withUnsafeMutableBufferPointer { buf in
                guard let ptr = buf.baseAddress, startCell + cellCount <= buf.count else { return }
                memset(ptr.advanced(by: startCell), 1, cellCount * MemoryLayout<Bool>.stride)
            }
        }
        dirtyRows.withUnsafeMutableBufferPointer { buf in
            guard let ptr = buf.baseAddress, clampedTop + rowCount <= buf.count else { return }
            memset(ptr.advanced(by: clampedTop), 1, rowCount * MemoryLayout<Bool>.stride)
        }
    }

    @inline(__always)
    private func recordScrollDirtyRegion(from top: Int, to bottom: Int) {
        guard top <= bottom else { return }
        if !isFeedingSpan {
            markRowsDirty(from: top, to: bottom)
            return
        }
        if pendingScrollDirtyBottom < 0 {
            pendingScrollDirtyTop = top
            pendingScrollDirtyBottom = bottom
        } else if top <= pendingScrollDirtyBottom + 1 && bottom >= pendingScrollDirtyTop - 1 {
            if top < pendingScrollDirtyTop { pendingScrollDirtyTop = top }
            if bottom > pendingScrollDirtyBottom { pendingScrollDirtyBottom = bottom }
        } else {
            markRowsDirty(from: pendingScrollDirtyTop, to: pendingScrollDirtyBottom)
            pendingScrollDirtyTop = top
            pendingScrollDirtyBottom = bottom
        }
    }

    @inline(__always)
    private func flushPendingScrollDirtyRegion() {
        guard pendingScrollDirtyBottom >= 0 else { return }
        let top = pendingScrollDirtyTop
        let bottom = pendingScrollDirtyBottom
        pendingScrollDirtyTop = Int.max
        pendingScrollDirtyBottom = -1
        markRowsDirty(from: top, to: bottom)
    }

    private func scrollUp(from top: Int, to bottom: Int, markRegionDirty: Bool = true) {
        guard top >= 0 && bottom < Int(row) && top <= bottom else { return }
        if top < bottom {
            let recycledSlot = rowMap[top]
            let removedBlink = rowBlinkCount[top]
            let removedURL = rowHasURL[top]
            let shiftCount = bottom - top
            rowMap.withUnsafeMutableBufferPointer { buf in
                guard let ptr = buf.baseAddress else { return }
                memmove(ptr.advanced(by: top), ptr.advanced(by: top + 1), shiftCount * MemoryLayout<Int>.stride)
                ptr[bottom] = recycledSlot
            }
            rowBlinkCount.withUnsafeMutableBufferPointer { buf in
                guard let ptr = buf.baseAddress else { return }
                memmove(ptr.advanced(by: top), ptr.advanced(by: top + 1), shiftCount * MemoryLayout<Int>.stride)
                ptr[bottom] = 0
            }
            rowBlinkDirty.withUnsafeMutableBufferPointer { buf in
                guard let ptr = buf.baseAddress else { return }
                memmove(ptr.advanced(by: top), ptr.advanced(by: top + 1), shiftCount * MemoryLayout<Bool>.stride)
                ptr[bottom] = false
            }
            rowHasURL.withUnsafeMutableBufferPointer { buf in
                guard let ptr = buf.baseAddress else { return }
                memmove(ptr.advanced(by: top), ptr.advanced(by: top + 1), shiftCount * MemoryLayout<Bool>.stride)
                ptr[bottom] = false
            }
            totalBlinkCount -= removedBlink
            if removedURL {
                recomputeAnyURL()
            }
        }
        clearRowInternal(Int32(bottom), fromStart: 0, toEnd: column - 1, markDirty: false)
        if markRegionDirty {
            recordScrollDirtyRegion(from: top, to: bottom)
        }
    }

    private func scrollDown(from top: Int, to bottom: Int, markRegionDirty: Bool = true) {
        guard top >= 0 && bottom < Int(row) && top <= bottom else { return }
        if top < bottom {
            let recycledSlot = rowMap[bottom]
            let removedBlink = rowBlinkCount[bottom]
            let removedURL = rowHasURL[bottom]
            let shiftCount = bottom - top
            rowMap.withUnsafeMutableBufferPointer { buf in
                guard let ptr = buf.baseAddress else { return }
                memmove(ptr.advanced(by: top + 1), ptr.advanced(by: top), shiftCount * MemoryLayout<Int>.stride)
                ptr[top] = recycledSlot
            }
            rowBlinkCount.withUnsafeMutableBufferPointer { buf in
                guard let ptr = buf.baseAddress else { return }
                memmove(ptr.advanced(by: top + 1), ptr.advanced(by: top), shiftCount * MemoryLayout<Int>.stride)
                ptr[top] = 0
            }
            rowBlinkDirty.withUnsafeMutableBufferPointer { buf in
                guard let ptr = buf.baseAddress else { return }
                memmove(ptr.advanced(by: top + 1), ptr.advanced(by: top), shiftCount * MemoryLayout<Bool>.stride)
                ptr[top] = false
            }
            rowHasURL.withUnsafeMutableBufferPointer { buf in
                guard let ptr = buf.baseAddress else { return }
                memmove(ptr.advanced(by: top + 1), ptr.advanced(by: top), shiftCount * MemoryLayout<Bool>.stride)
                ptr[top] = false
            }
            totalBlinkCount -= removedBlink
            if removedURL {
                recomputeAnyURL()
            }
        }
        clearRowInternal(Int32(top), fromStart: 0, toEnd: column - 1, markDirty: false)
        if markRegionDirty {
            recordScrollDirtyRegion(from: top, to: bottom)
        }
    }

    private func advanceLineWithScrollIfNeeded() {
        if _cursorY == _scrollEndRow {
            scrollUp(from: Int(_scrollBeginRow), to: Int(_scrollEndRow))
        } else {
            _cursorY += 1
            if _cursorY >= row { _cursorY = row - 1 }
        }
    }

    private func reverseLineWithScrollIfNeeded() {
        if _cursorY == _scrollBeginRow {
            scrollDown(from: Int(_scrollBeginRow), to: Int(_scrollEndRow))
        } else {
            _cursorY -= 1
            if _cursorY < 0 { _cursorY = 0 }
        }
    }

    private func setGridByte(_ c: UInt8) {
        if _cursorX <= column - 1 {
            let rIdx = Int(_cursorY)
            let base = rowBase(rIdx)
            if _modeIRM {
                for col in stride(from: Int(column) - 1, to: Int(_cursorX), by: -1) {
                    cellsBuffer[base + col] = cellsBuffer[base + col - 1]
                    setDirty(true, atRow: _cursorY, column: Int32(col))
                }
            }
            cellsBuffer[base + Int(_cursorX)] = cell(byte: c, unicodeScalar: 0, attr: attribute(v: cachedAttrRaw))
            setDirty(true, atRow: _cursorY, column: _cursorX)
            markRowBlinkDirty(rIdx)
            _cursorX += 1
        } else if _cursorX == column && _modeWraptext {
            _cursorX = 0
            _gotWrapped = true
            advanceLineWithScrollIfNeeded()
            let rIdx = Int(_cursorY)
            let base = rowBase(rIdx)
            cellsBuffer[base + Int(_cursorX)] = cell(byte: c, unicodeScalar: 0, attr: attribute(v: cachedAttrRaw))
            setDirty(true, atRow: _cursorY, column: _cursorX)
            markRowBlinkDirty(rIdx)
            _cursorX += 1
        }
    }

    private func setUTF8Scalar(_ scalar: UInt32) {
        guard column >= 2 && row > 0 else { return }
        let isWide = isEastAsianWideScalar(scalar)

        if !isWide {
            if _cursorX == column && _modeWraptext {
                _cursorX = 0
                _gotWrapped = true
                advanceLineWithScrollIfNeeded()
            }
            guard _cursorX < column else { return }
            let rIdx = Int(_cursorY)
            let base = rowBase(rIdx)
            if _modeIRM {
                for col in stride(from: Int(column) - 1, to: Int(_cursorX), by: -1) {
                    cellsBuffer[base + col] = cellsBuffer[base + col - 1]
                    setDirty(true, atRow: _cursorY, column: Int32(col))
                }
            }
            var attr = attribute(v: cachedAttrRaw)
            attr.doubleByte = 0
            cellsBuffer[base + Int(_cursorX)] = cell(byte: 0x80, unicodeScalar: scalar, attr: attr)
            setDirty(true, atRow: _cursorY, column: _cursorX)
            markRowBlinkDirty(rIdx)
            _cursorX += 1
            return
        }

        // Wide (2-column) character
        if _cursorX >= column - 1 {
            if !_modeWraptext { return }
            if _cursorX == column - 1 {
                clearRow(_cursorY, fromStart: column - 1, toEnd: column - 1)
            }
            _cursorX = 0
            _gotWrapped = true
            advanceLineWithScrollIfNeeded()
        }

        let rIdx = Int(_cursorY)
        let base = rowBase(rIdx)
        if _modeIRM && Int(column) - 1 >= Int(_cursorX) + 2 {
            for col in stride(from: Int(column) - 1, through: Int(_cursorX) + 2, by: -1) {
                cellsBuffer[base + col] = cellsBuffer[base + col - 2]
                setDirty(true, atRow: _cursorY, column: Int32(col))
            }
        }

        var leftAttr = attribute(v: cachedAttrRaw)
        leftAttr.doubleByte = 1
        var rightAttr = attribute(v: cachedAttrRaw)
        rightAttr.doubleByte = 2

        let cIdx = Int(_cursorX)
        cellsBuffer[base + cIdx] = cell(byte: 0xFF, unicodeScalar: scalar, attr: leftAttr)
        cellsBuffer[base + cIdx + 1] = cell(byte: 0xFF, unicodeScalar: scalar, attr: rightAttr)
        setDirty(true, atRow: _cursorY, column: _cursorX)
        setDirty(true, atRow: _cursorY, column: _cursorX + 1)
        markRowBlinkDirty(rIdx)
        _cursorX += 2
    }

    // MARK: - Input Interface
    @objc(feedData:connection:)
    public func feedData(_ data: Data, connection: Any) {
        data.withUnsafeBytes { rawBuffer in
            let byteBuffer = rawBuffer.assumingMemoryBound(to: UInt8.self)
            self.feedBuffer(byteBuffer)
        }
    }

    // MARK: - Start / Stop
    @objc public func startConnection() {
        self.clearAll()
        if let delegate = _delegate, delegate.frontMostTerminal() === self {
            delegate.scheduleDisplayLinkRender()
        }
    }

    @objc public func closeConnection() {
        if let delegate = _delegate, delegate.frontMostTerminal() === self {
            delegate.needsDisplay = true
        }
    }

    // MARK: - Clear
    @objc public func clearAll() {
        _cursorX = 0
        _cursorY = 0
        updateEmptyAttr()
        let config = YLLGlobalConfig.sharedInstance()
        _fgColor = Int(config.fgColorIndex)
        _bgColor = Int(config.bgColorIndex)
        _bold = false
        _underline = false
        _blink = false
        _reverse = false != _modeScreenReverse
        refreshCachedAttrRaw()

        for i in 0..<Int(row) {
            rowMap[i] = i
        }
        for i in 0..<Int(row) {
            clearRowInternal(Int32(i), fromStart: 0, toEnd: column - 1, markDirty: false)
        }
        setAllDirty()
        pendingScrollDirtyTop = Int.max
        pendingScrollDirtyBottom = -1
        hasCSParam = false
        csArg.removeAll(keepingCapacity: true)
        utf8Scalar = 0
        utf8Remaining = 0
        utf8MinScalar = 0
        csTemp = 0
        parserState = .normal
        totalBlinkCount = 0
        anyBlinkDirty = false
        anyURL = false
    }

    @objc(clearRow:)
    public func clearRow(_ r: Int32) {
        clearRowInternal(r, fromStart: 0, toEnd: column - 1, markDirty: true)
    }

    @objc(clearRow:fromStart:toEnd:)
    public func clearRow(_ r: Int32, fromStart s: Int32, toEnd e: Int32) {
        clearRowInternal(r, fromStart: s, toEnd: e, markDirty: true)
    }

    private func clearRowInternal(_ r: Int32, fromStart s: Int32, toEnd e: Int32, markDirty: Bool) {
        guard r >= 0 && r < row && s >= 0 && e < column && s <= e else { return }
        var emptyAttr = attribute(v: gEmptyAttr)
        emptyAttr.bgColor = _bgColor & 0xF
        emptyAttr.reverse = _reverse
        let emptyCell = cell(byte: 0, unicodeScalar: 0, attr: emptyAttr)

        let rIdx = Int(r)
        let base = rowBase(rIdx)
        let startCol = Int(s)
        let count = Int(e - s) + 1
        cellsBuffer.withUnsafeMutableBufferPointer { buf in
            guard let ptr = buf.baseAddress, base + startCol + count <= buf.count else { return }
            UnsafeMutableBufferPointer(start: ptr.advanced(by: base + startCol), count: count)
                .update(repeating: emptyCell)
        }

        if s == 0 && e == column - 1 {
            totalBlinkCount -= rowBlinkCount[rIdx]
            rowBlinkCount[rIdx] = 0
            rowBlinkDirty[rIdx] = false
            if rowHasURL[rIdx] {
                rowHasURL[rIdx] = false
                recomputeAnyURL()
            }
        } else {
            markRowBlinkDirty(rIdx)
        }

        if markDirty {
            let startIdx = rIdx * Int(column) + startCol
            dirty.withUnsafeMutableBufferPointer { buf in
                guard let ptr = buf.baseAddress, startIdx + count <= buf.count else { return }
                memset(ptr.advanced(by: startIdx), 1, count * MemoryLayout<Bool>.stride)
            }
            dirtyRows[rIdx] = true
        }
    }

    // MARK: - Dirty
    public var hasAnyDirtyRow: Bool {
        for r in 0..<dirtyRows.count {
            if dirtyRows[r] { return true }
        }
        return false
    }

    @objc public func setAllDirty() {
        let totalCells = Int(column * row)
        if totalCells > 0 {
            dirty.withUnsafeMutableBufferPointer { buf in
                guard let ptr = buf.baseAddress else { return }
                memset(ptr, 1, min(totalCells, buf.count) * MemoryLayout<Bool>.stride)
            }
        }
        let rCount = Int(row)
        if rCount > 0 {
            dirtyRows.withUnsafeMutableBufferPointer { buf in
                guard let ptr = buf.baseAddress else { return }
                memset(ptr, 1, min(rCount, buf.count) * MemoryLayout<Bool>.stride)
            }
        }
    }

    @objc(setDirtyForRow:)
    public func setDirtyForRow(_ r: Int32) {
        guard r >= 0 && r < row else { return }
        let cols = Int(column)
        let start = Int(r) * cols
        if cols > 0 {
            dirty.withUnsafeMutableBufferPointer { buf in
                guard let ptr = buf.baseAddress, start + cols <= buf.count else { return }
                memset(ptr.advanced(by: start), 1, cols * MemoryLayout<Bool>.stride)
            }
        }
        dirtyRows[Int(r)] = true
    }

    @objc(clearDirtyForRow:)
    public func clearDirty(forRow r: Int32) {
        guard r >= 0 && r < row else { return }
        let cols = Int(column)
        let start = Int(r) * cols
        if cols > 0 {
            dirty.withUnsafeMutableBufferPointer { buf in
                guard let ptr = buf.baseAddress, start + cols <= buf.count else { return }
                memset(ptr.advanced(by: start), 0, cols * MemoryLayout<Bool>.stride)
            }
        }
        dirtyRows[Int(r)] = false
    }

    @objc(isDirtyAtRow:column:)
    public func isDirty(atRow r: Int32, column c: Int32) -> Bool {
        guard r >= 0 && r < row && c >= 0 && c < column else { return false }
        return dirty[Int(r * column + c)]
    }

    @objc(setDirty:atRow:column:)
    public func setDirty(_ d: Bool, atRow r: Int32, column c: Int32) {
        guard r >= 0 && r < row && c >= 0 && c < column else { return }
        dirty[Int(r * column + c)] = d
        if d {
            dirtyRows[Int(r)] = true
        }
    }

    @objc(isRowDirty:)
    public func isRowDirty(_ r: Int32) -> Bool {
        guard r >= 0 && r < row else { return false }
        return dirtyRows[Int(r)]
    }

    @objc(clearRowDirty:)
    public func clearRowDirty(_ r: Int32) {
        guard r >= 0 && r < row else { return }
        dirtyRows[Int(r)] = false
    }

    // MARK: - Incremental Blink & URL Queries
    @inline(__always)
    private func markRowBlinkDirty(_ rIdx: Int) {
        rowBlinkDirty[rIdx] = true
        anyBlinkDirty = true
    }

    private func updateRowBlinkCount(_ rIdx: Int) {
        let base = rowBase(rIdx)
        let cols = Int(column)
        var count = 0
        for c in 0..<cols {
            if cellsBuffer[base + c].isBlink {
                count += 1
            }
        }
        totalBlinkCount += (count - rowBlinkCount[rIdx])
        rowBlinkCount[rIdx] = count
        rowBlinkDirty[rIdx] = false
    }

    public func hasBlinkCell() -> Bool {
        if anyBlinkDirty {
            let rCount = Int(row)
            for r in 0..<rCount where rowBlinkDirty[r] {
                updateRowBlinkCount(r)
            }
            anyBlinkDirty = false
        }
        return totalBlinkCount > 0
    }

    func hasBlinkCell(inRow r: Int32) -> Bool {
        let rIdx = Int(r)
        guard rIdx >= 0 && rIdx < Int(row) else { return false }
        if rowBlinkDirty[rIdx] {
            updateRowBlinkCount(rIdx)
        }
        return rowBlinkCount[rIdx] > 0
    }

    public var hasAnyURL: Bool {
        anyURL
    }

    func hasURL(inRow r: Int32) -> Bool {
        let rIdx = Int(r)
        guard rIdx >= 0 && rIdx < Int(row) else { return false }
        return rowHasURL[rIdx]
    }

    private func recomputeAnyURL() {
        for r in 0..<rowHasURL.count {
            if rowHasURL[r] {
                anyURL = true
                return
            }
        }
        anyURL = false
    }

    func syncEncodingIfNeeded() {
        let current = self.encoding
        if current != lastSyncedDoubleByteEncoding {
            lastSyncedDoubleByteEncoding = current
            for r in 0..<Int(row) {
                updateDoubleByteState(forRow: Int32(r), encoding: current)
                updateRowBlinkCount(r)
            }
            anyBlinkDirty = false
        }
    }

    // MARK: - Access Data
    public func attrAtRow(_ r: Int32, column c: Int32) -> attribute {
        guard r >= 0 && r < row && c >= 0 && c < column else {
            return attribute(v: gEmptyAttr)
        }
        return cellsBuffer[rowBase(Int(r)) + Int(c)].attr
    }

    @objc(stringFromIndex:length:)
    public func stringFromIndex(_ begin: Int32, length: Int32) -> String? {
        guard row > 0 && column > 0 else { return nil }
        let cols = Int(column)
        let maxCells = Int(row) * cols
        let start = max(0, Int(begin))
        let end = min(maxCells, Int(begin) + max(0, Int(length)))
        guard start < end else { return nil }

        var result = ""
        result.reserveCapacity(end - start)
        var firstByte: UInt8 = 0
        var spacebuf = 0

        let currentEncoding = self.encoding
        updateDoubleByteState(forRow: Int32(start / cols), encoding: currentEncoding)

        var currentRowIdx = start / cols
        var base = rowBase(currentRowIdx)

        for i in start..<end {
            let x = i % cols
            let y = i / cols
            if y != currentRowIdx {
                currentRowIdx = y
                base = rowBase(y)
            }
            if x == 0 && i != start && (i - 1) < end {
                updateDoubleByteState(forRow: Int32(y), encoding: currentEncoding)
                result.append("\r")
                spacebuf = 0
            }
            let c = cellsBuffer[base + x]
            let db = c.attr.doubleByte
            if currentEncoding == .YLUTF8Encoding {
                if db == 0 {
                    let scalar = c.unicodeScalar
                    if scalar != 0 {
                        if spacebuf > 0 {
                            result.append(String(repeating: " ", count: spacebuf))
                            spacebuf = 0
                        }
                        if let us = UnicodeScalar(scalar) {
                            result.unicodeScalars.append(us)
                        } else {
                            result.append("\u{FFFD}")
                        }
                    } else if c.byte == 0 || c.byte == 32 {
                        spacebuf += 1
                    } else {
                        if spacebuf > 0 {
                            result.append(String(repeating: " ", count: spacebuf))
                            spacebuf = 0
                        }
                        result.unicodeScalars.append(UnicodeScalar(c.byte))
                    }
                } else if db == 2 {
                    if spacebuf > 0 {
                        result.append(String(repeating: " ", count: spacebuf))
                        spacebuf = 0
                    }
                    let scalar = c.unicodeScalar
                    if scalar != 0, let us = UnicodeScalar(scalar) {
                        result.unicodeScalars.append(us)
                    } else {
                        result.append("\u{FFFD}")
                    }
                }
            } else if db == 0 {
                if c.byte == 0 || c.byte == 32 {
                    spacebuf += 1
                } else {
                    if spacebuf > 0 {
                        result.append(String(repeating: " ", count: spacebuf))
                        spacebuf = 0
                    }
                    result.unicodeScalars.append(UnicodeScalar(c.byte))
                }
            } else if db == 1 {
                firstByte = c.byte
            } else if db == 2 && firstByte != 0 {
                let index = (Int(firstByte) << 8) + Int(c.byte) - 0x8000
                if index >= 0 {
                    if spacebuf > 0 {
                        result.append(String(repeating: " ", count: spacebuf))
                        spacebuf = 0
                    }
                    let charVal = (currentEncoding == .YLBig5Encoding) ? lookupBig5(UInt16(index)) : lookupGBK(UInt16(index))
                    if let us = UnicodeScalar(charVal) {
                        result.unicodeScalars.append(us)
                    } else {
                        result.append("\u{FFFD}")
                    }
                }
            }
        }
        if result.isEmpty { return nil }
        return result
    }

    public func cells(ofRow r: Int32) -> [cell]? {
        let rIdx = Int(r)
        guard rIdx >= 0 && rIdx < Int(row) else { return nil }
        let base = rowBase(rIdx)
        return Array(cellsBuffer[base..<(base + rowStride)])
    }

    /// Zero-copy, zero-ARC direct row buffer access for rendering and selection hot paths.
    func withRowBuffer<R>(_ r: Int32, _ body: (UnsafeBufferPointer<cell>) -> R) -> R? {
        let rIdx = Int(r)
        guard rIdx >= 0 && rIdx < Int(row) else { return nil }
        let base = rowBase(rIdx)
        let stride = rowStride
        return cellsBuffer.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return nil }
            return body(UnsafeBufferPointer(start: ptr + base, count: stride))
        }
    }

    /// Full screen plain text for accessibility (rows separated by `\n`, trailing spaces trimmed).
    func accessibilityScreenText() -> String {
        guard row > 0 && column > 0 else { return "" }
        let cols = Int(column)
        var lines: [String] = []
        lines.reserveCapacity(Int(row))
        for r in 0..<Int(row) {
            let line = stringFromIndex(Int32(r * cols), length: column) ?? ""
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Update State
    @objc public func reverseAll() {
        let rCount = Int(row)
        let cCount = Int(column)
        for j in 0..<rCount {
            let base = rowBase(j)
            for i in 0..<cCount {
                let tmpBg = cellsBuffer[base + i].attr.bgColor
                cellsBuffer[base + i].attr.bgColor = cellsBuffer[base + i].attr.fgColor
                cellsBuffer[base + i].attr.fgColor = tmpBg
            }
            setDirtyForRow(Int32(j))
        }
    }

    @objc(updateDoubleByteStateForRow:)
    public func updateDoubleByteState(forRow r: Int32) {
        updateDoubleByteState(forRow: r, encoding: self.encoding)
    }

    private func updateDoubleByteState(forRow r: Int32, encoding currentEncoding: YLEncoding) {
        guard r >= 0 && r < row else { return }
        let rIdx = Int(r)
        let cols = Int(column)
        let base = rowBase(rIdx)

        if currentEncoding == .YLUTF8Encoding {
            // Sanitize any orphaned half-cells created by partial single-column overwrites
            for i in 0..<cols {
                let cellDb = cellsBuffer[base + i].attr.doubleByte
                if cellDb == 1 {
                    if i + 1 >= cols || cellsBuffer[base + i + 1].attr.doubleByte != 2 {
                        cellsBuffer[base + i].byte = 32
                        cellsBuffer[base + i].unicodeScalar = 0
                        cellsBuffer[base + i].attr.doubleByte = 0
                        setDirty(true, atRow: r, column: Int32(i))
                        markRowBlinkDirty(rIdx)
                    }
                } else if cellDb == 2 {
                    if i == 0 || cellsBuffer[base + i - 1].attr.doubleByte != 1 {
                        cellsBuffer[base + i].byte = 32
                        cellsBuffer[base + i].unicodeScalar = 0
                        cellsBuffer[base + i].attr.doubleByte = 0
                        setDirty(true, atRow: r, column: Int32(i))
                        markRowBlinkDirty(rIdx)
                    }
                }
            }
        } else {
            var db = 0
            for i in 0..<cols {
                if db == 0 || db == 2 {
                    db = cellsBuffer[base + i].byte > 0x7F ? 1 : 0
                } else {
                    db = 2
                }
                if cellsBuffer[base + i].attr.doubleByte != db {
                    cellsBuffer[base + i].attr.doubleByte = db
                    markRowBlinkDirty(rIdx)
                }
            }
        }

        // Keep double-byte cell pairs atomically dirty so partial overwrites never cut CJK glyphs in half
        if dirtyRows[rIdx] {
            let rowOffset = rIdx * cols
            for i in 0..<cols {
                let cellDb = cellsBuffer[base + i].attr.doubleByte
                if cellDb == 1 && i + 1 < cols && dirty[rowOffset + i] && !dirty[rowOffset + i + 1] {
                    dirty[rowOffset + i + 1] = true
                } else if cellDb == 2 && i > 0 && dirty[rowOffset + i] && !dirty[rowOffset + i - 1] {
                    dirty[rowOffset + i - 1] = true
                }
            }
        }
    }

    @inline(__always)
    private func matchesProtocol(_ pattern: [UInt8], base: Int, col: Int, cols: Int) -> Bool {
        let len = pattern.count
        guard col + len <= cols else { return false }
        for s in 0..<len {
            let cellItem = cellsBuffer[base + col + s]
            if cellItem.byte != pattern[s] || cellItem.attr.doubleByte != 0 {
                return false
            }
        }
        return true
    }

    @objc(updateURLStateForRow:)
    public func updateURLState(forRow r: Int32) {
        guard r >= 0 && r < row && column > 0 else { return }
        let rIdx = Int(r)
        let cols = Int(column)
        let base = rowBase(rIdx)
        var urlState = false
        if r > 0 {
            urlState = cellsBuffer[rowBase(rIdx - 1) + cols - 1].attr.url
        }

        var foundURLInRow = false
        for i in 0..<cols {
            let ch = cellsBuffer[base + i].byte
            if urlState {
                if ch < 0x21 || ch > 0x7E || ch == 41 {
                    urlState = false
                }
            } else if cellsBuffer[base + i].attr.doubleByte == 0 {
                // First-byte dispatch avoids scanning all 7 protocols at every column
                switch ch {
                case UInt8(ascii: "h"):
                    if matchesProtocol(Self.protoHttp, base: base, col: i, cols: cols) ||
                       matchesProtocol(Self.protoHttps, base: base, col: i, cols: cols) {
                        urlState = true
                    }
                case UInt8(ascii: "f"):
                    if matchesProtocol(Self.protoFtp, base: base, col: i, cols: cols) {
                        urlState = true
                    }
                case UInt8(ascii: "t"):
                    if matchesProtocol(Self.protoTelnet, base: base, col: i, cols: cols) {
                        urlState = true
                    }
                case UInt8(ascii: "b"):
                    if matchesProtocol(Self.protoBbs, base: base, col: i, cols: cols) {
                        urlState = true
                    }
                case UInt8(ascii: "s"):
                    if matchesProtocol(Self.protoSsh, base: base, col: i, cols: cols) {
                        urlState = true
                    }
                case UInt8(ascii: "m"):
                    if matchesProtocol(Self.protoMailto, base: base, col: i, cols: cols) {
                        urlState = true
                    }
                default:
                    break
                }
            }

            if urlState {
                foundURLInRow = true
            }

            if cellsBuffer[base + i].attr.url != urlState {
                cellsBuffer[base + i].attr.url = urlState
                setDirty(true, atRow: r, column: Int32(i))
            }
        }

        let prevRowHasURL = rowHasURL[rIdx]
        rowHasURL[rIdx] = foundURLInRow
        if foundURLInRow {
            anyURL = true
        } else if prevRowHasURL {
            recomputeAnyURL()
        }
    }

    @objc(urlStringAtRow:column:)
    public func urlString(atRow r: Int32, column c: Int32) -> String? {
        guard r >= 0 && r < row && c >= 0 && c < column else { return nil }
        var rowIdx = Int(r)
        var colIdx = Int(c)
        let cols = Int(column)

        if !cellsBuffer[rowBase(rowIdx) + colIdx].attr.url { return nil }

        while cellsBuffer[rowBase(rowIdx) + colIdx].attr.url {
            colIdx -= 1
            if colIdx < 0 {
                colIdx = cols - 1
                rowIdx -= 1
            }
            if rowIdx < 0 { break }
        }

        colIdx += 1
        if colIdx >= cols {
            colIdx = 0
            rowIdx += 1
        }

        var urlString = ""
        while rowIdx >= 0 && rowIdx < Int(row) && cellsBuffer[rowBase(rowIdx) + colIdx].attr.url {
            let charVal = Character(UnicodeScalar(cellsBuffer[rowBase(rowIdx) + colIdx].byte))
            urlString.append(charVal)
            colIdx += 1
            if colIdx >= cols {
                colIdx = 0
                rowIdx += 1
            }
        }
        return urlString
    }

    // MARK: - Accessors
    @objc public var delegate: Any? {
        get { return _delegate }
        set { _delegate = newValue as? YLView }
    }

    @objc public var cursorRow: Int32 {
        get { return _cursorY }
        set { cursorMoveTo(_cursorX, newValue) }
    }

    @objc public var cursorColumn: Int32 {
        get { return _cursorX }
        set { cursorMoveTo(newValue, _cursorY) }
    }

    private var _encoding: YLEncoding = .YLBig5Encoding

    @objc public var encoding: YLEncoding {
        get {
            return _connection?.site?.encoding ?? _encoding
        }
        set {
            _encoding = newValue
            _connection?.site?.encoding = newValue
            if isInitialized {
                lastSyncedDoubleByteEncoding = newValue
                for r in 0..<Int(row) {
                    updateDoubleByteState(forRow: Int32(r), encoding: newValue)
                    updateRowBlinkCount(r)
                }
                anyBlinkDirty = false
            }
        }
    }

    @objc public var hasMessage: Bool {
        get { return _hasMessage }
        set {
            if _hasMessage != newValue {
                _hasMessage = newValue
                let config = YLLGlobalConfig.sharedInstance()
                if _hasMessage {
                    NSApp.requestUserAttention(config.repeatBounce ? .criticalRequest : .informationalRequest)
                    if _connection !== _delegate?.selectedTabViewItem?.identifier as? YLConnection || !NSApp.isActive {
                        _connection?.icon = NSImage(named: "message.pdf")
                        config.messageCount = config.messageCount + 1
                    } else {
                        _hasMessage = false
                    }
                } else {
                    config.messageCount = max(0, config.messageCount - 1)
                    if let conn = _connection {
                        conn.icon = NSImage(named: conn.connected ? "connect.pdf" : "offline.pdf")
                    }
                }
            }
        }
    }

    @objc public var connection: YLConnection? {
        get { return _connection }
        set { _connection = newValue }
    }

    private func playThrottledBell() {
        let now = ContinuousClock.now
        if let last = lastBellTime, last.duration(to: now) < Self.bellThrottleDuration {
            return
        }
        lastBellTime = now
        if let sound = Self.bellSound, !sound.isPlaying {
            sound.play()
        }
    }
}

// MARK: - VT100/VT102 & UTF-8 Stream Parser
extension YLTerminal {
    @objc(feedBytes:length:connection:)
    public func feedBytes(_ bytes: UnsafePointer<UInt8>, length len: Int32, connection: Any) {
        guard len > 0 else { return }
        let buffer = UnsafeBufferPointer(start: bytes, count: Int(len))
        feedBuffer(buffer)
    }

    #if compiler(>=6.2)
    public func feedSpan(_ bytes: Span<UInt8>) {
        bytes.withUnsafeBufferPointer { feedBuffer($0) }
    }
    #endif

    public func feedBuffer(_ bytes: UnsafeBufferPointer<UInt8>) {
        let len = bytes.count
        guard len > 0 else { return }

        let currentEncoding = self.encoding
        let isUTF8 = (currentEncoding == .YLUTF8Encoding)
        lastSyncedDoubleByteEncoding = currentEncoding

        let config = YLLGlobalConfig.sharedInstance()
        let defaultFg = Int(config.fgColorIndex)
        let defaultBg = Int(config.bgColorIndex)

        let initialCursorX = _cursorX
        let initialCursorY = _cursorY

        isFeedingSpan = true
        defer {
            isFeedingSpan = false
            flushPendingScrollDirtyRegion()
        }

        var i = 0
        while i < len {
            let c = bytes[i]
            switch parserState {
            case .normal:
                if c >= 0x80 && isUTF8 {
                    if (c & 0xC0) == 0x80 {
                        if utf8Remaining > 0 {
                            utf8Scalar = (utf8Scalar << 6) | UInt32(c & 0x3F)
                            utf8Remaining -= 1
                            if utf8Remaining == 0 {
                                let valid = utf8Scalar >= utf8MinScalar &&
                                            utf8Scalar <= 0x10FFFF &&
                                            !(0xD800...0xDFFF).contains(utf8Scalar)
                                setUTF8Scalar(valid ? utf8Scalar : 0xFFFD)
                                utf8Scalar = 0
                                utf8MinScalar = 0
                            }
                        }
                    } else if (c & 0xE0) == 0xC0 && c >= 0xC2 {
                        utf8Scalar = UInt32(c & 0x1F)
                        utf8Remaining = 1
                        utf8MinScalar = 0x80
                    } else if (c & 0xF0) == 0xE0 {
                        utf8Scalar = UInt32(c & 0x0F)
                        utf8Remaining = 2
                        utf8MinScalar = 0x800
                    } else if (c & 0xF8) == 0xF0 && c <= 0xF4 {
                        utf8Scalar = UInt32(c & 0x07)
                        utf8Remaining = 3
                        utf8MinScalar = 0x10000
                    } else {
                        utf8Scalar = 0
                        utf8Remaining = 0
                        utf8MinScalar = 0
                    }
                } else {
                    if utf8Remaining > 0 {
                        utf8Scalar = 0
                        utf8Remaining = 0
                        utf8MinScalar = 0
                    }
                    if c >= 0x20 && c != ASC_DEL {
                        setGridByte(c)
                    } else {
                        switch c {
                        case ASC_NUL, ASC_ETX, ASC_EQT, ASC_ACK,
                             ASC_LS1, ASC_LS0, ASC_DLE, ASC_DC1, ASC_DC2, ASC_DC3, ASC_DC4,
                             ASC_NAK, ASC_SYN, ASC_ETB, ASC_CAN, ASC_SUB, ASC_EM,
                             ASC_FS, ASC_GS, ASC_RS, ASC_US, ASC_DEL:
                            break
                        case ASC_ENQ:
                            var nulByte: UInt8 = ASC_NUL
                            _connection?.sendBytes(&nulByte, length: 1)
                        case ASC_BEL:
                            playThrottledBell()
                            self.hasMessage = true
                        case ASC_BS:
                            if _cursorX > 0 {
                                if _cursorX == column && _modeWraptext {
                                    _cursorX -= 1
                                }
                                _cursorX -= 1
                            } else if _cursorX == 0 && _gotWrapped {
                                _cursorX = column - 1
                                reverseLineWithScrollIfNeeded()
                                _gotWrapped = false
                            }
                        case ASC_HT:
                            let curX = Int(_cursorX)
                            let nextTab = (curX / 8 + 1) * 8
                            _cursorX = min(column - 1, Int32(nextTab))
                        case ASC_LF, ASC_VT, ASC_FF:
                            if !_modeLNM { _cursorX = 0 }
                            advanceLineWithScrollIfNeeded()
                        case ASC_CR:
                            _cursorX = 0
                        case ASC_ESC:
                            parserState = .escape
                        default:
                            setGridByte(c)
                        }
                    }
                }

            case .escape:
                if c == ASC_ESC {
                    parserState = .escape
                } else if c == ESC_CSI {
                    hasCSParam = false
                    csArg.removeAll(keepingCapacity: true)
                    csTemp = 0
                    parserState = .control
                } else if c == ESC_RI {
                    reverseLineWithScrollIfNeeded()
                    parserState = .normal
                } else if c == ESC_IND {
                    advanceLineWithScrollIfNeeded()
                    parserState = .normal
                } else if c == ESC_DECSC {
                    _savedCursorX = _cursorX
                    _savedCursorY = _cursorY
                    parserState = .normal
                } else if c == ESC_DECRC {
                    if _savedCursorX >= 0 && _savedCursorY >= 0 {
                        cursorMoveTo(_savedCursorX, _savedCursorY)
                    }
                    parserState = .normal
                } else if c == ESC_HASH {
                    if i < len - 1 && bytes[i + 1] == 56 {
                        i += 1 // skip '8'
                        let decalnCell = cell(byte: 69, unicodeScalar: 0, attr: attribute(v: gEmptyAttr))
                        let rCount = Int(row)
                        let cCount = Int(column)
                        cellsBuffer.withUnsafeMutableBufferPointer { buf in
                            guard let ptr = buf.baseAddress else { return }
                            for y in 0..<rCount {
                                let base = rowBase(y)
                                if base + cCount <= buf.count {
                                    UnsafeMutableBufferPointer(start: ptr.advanced(by: base), count: cCount)
                                        .update(repeating: decalnCell)
                                }
                                rowBlinkCount[y] = 0
                                rowBlinkDirty[y] = false
                                rowHasURL[y] = false
                            }
                        }
                        setAllDirty()
                        pendingScrollDirtyTop = Int.max
                        pendingScrollDirtyBottom = -1
                        totalBlinkCount = 0
                        anyBlinkDirty = false
                        anyURL = false
                    } else {
                        Self.logger.debug("Unhandled <ESC># sequence")
                    }
                    parserState = .normal
                } else if c == ESC_sG0 || c == ESC_sG1 {
                    parserState = .scs
                } else if c == ESC_APPK || c == ESC_NUMK {
                    parserState = .normal
                } else if c == ESC_NEL {
                    _cursorX = 0
                    advanceLineWithScrollIfNeeded()
                    parserState = .normal
                } else if c == ESC_RIS {
                    self.clearAll()
                    _cursorX = 0
                    _cursorY = 0
                    parserState = .normal
                } else {
                    Self.logger.debug("Unprocessed ESC sequence: 0x\(String(c, radix: 16), privacy: .public)")
                    parserState = .normal
                }

            case .scs:
                parserState = .normal

            case .control:
                if isParameter(c) {
                    if c >= 48 && c <= 57 {
                        hasCSParam = true
                        csTemp = min(csTemp * 10 + Int(c - 48), 9999)
                    } else if c == 63 { // '?'
                        csArg.append(-1)
                        csTemp = 0
                        hasCSParam = false
                    } else {
                        // ';' or other parameter separator
                        csArg.append(csTemp)
                        csTemp = 0
                        hasCSParam = false
                    }
                } else if c == ASC_BS {
                    if hasCSParam {
                        _ = csArg.popLast()
                    }
                } else if c == ASC_VT {
                    if !_modeLNM { _cursorX = 0 }
                    advanceLineWithScrollIfNeeded()
                } else if c == ASC_CR {
                    _cursorX = 0
                } else {
                    if hasCSParam {
                        csArg.append(csTemp)
                        csTemp = 0
                        hasCSParam = false
                    }

                    if c == CSI_ICH {
                        if _cursorX < column {
                            let p = min(Int(column - _cursorX), !csArg.isEmpty ? max(1, csArg[0]) : 1)
                            let rIdx = Int(_cursorY)
                            let base = rowBase(rIdx)
                            if Int(column) - 1 >= Int(_cursorX) + p {
                                for col in stride(from: Int(column) - 1, through: Int(_cursorX) + p, by: -1) {
                                    cellsBuffer[base + col] = cellsBuffer[base + col - p]
                                    setDirty(true, atRow: _cursorY, column: Int32(col))
                                }
                            }
                            clearRow(_cursorY, fromStart: _cursorX, toEnd: min(column - 1, _cursorX + Int32(p) - 1))
                            markRowBlinkDirty(rIdx)
                        }
                    } else if c == CSI_CUU {
                        let p = !csArg.isEmpty ? max(1, csArg[0]) : 1
                        _cursorY -= Int32(p)
                        if _modeOriginRelative && _cursorY < _scrollBeginRow {
                            _cursorY = _scrollBeginRow
                        } else if _cursorY < 0 {
                            _cursorY = 0
                        }
                    } else if c == CSI_CUD {
                        let p = !csArg.isEmpty ? max(1, csArg[0]) : 1
                        _cursorY += Int32(p)
                        if _modeOriginRelative && _cursorY > _scrollEndRow {
                            _cursorY = _scrollEndRow
                        } else if _cursorY >= row {
                            _cursorY = row - 1
                        }
                    } else if c == CSI_CUF {
                        let p = !csArg.isEmpty ? max(1, csArg[0]) : 1
                        _cursorX += Int32(p)
                        if _cursorX >= column { _cursorX = column - 1 }
                    } else if c == CSI_CUB {
                        let p = !csArg.isEmpty ? max(1, csArg[0]) : 1
                        _cursorX -= Int32(p)
                        if _cursorX < 0 { _cursorX = 0 }
                    } else if c == CSI_CNL {
                        _cursorX = 0
                        let p = !csArg.isEmpty ? max(1, csArg[0]) : 1
                        _cursorY += Int32(p)
                        if _cursorY >= row { _cursorY = row - 1 }
                    } else if c == CSI_CPL {
                        _cursorX = 0
                        let p = !csArg.isEmpty ? max(1, csArg[0]) : 1
                        _cursorY -= Int32(p)
                        if _cursorY < 0 { _cursorY = 0 }
                    } else if c == CSI_CHA {
                        let p = !csArg.isEmpty ? max(1, csArg[0]) : 1
                        cursorMoveTo(Int32(p - 1), _cursorY)
                    } else if c == CSI_HVP || c == CSI_CUP {
                        if csArg.isEmpty {
                            _cursorX = 0
                            _cursorY = 0
                        } else if csArg.count == 1 {
                            var p = max(1, csArg[0])
                            if _modeOriginRelative && _scrollBeginRow > 0 {
                                p += Int(_scrollBeginRow)
                                if p > Int(_scrollEndRow) { p = Int(_scrollEndRow) + 1 }
                            }
                            cursorMoveTo(0, Int32(p - 1))
                        } else {
                            var p = max(1, csArg[0])
                            let q = max(1, csArg[1])
                            if _modeOriginRelative && _scrollBeginRow > 0 {
                                p += Int(_scrollBeginRow)
                                if p > Int(_scrollEndRow) { p = Int(_scrollEndRow) + 1 }
                            }
                            cursorMoveTo(Int32(q - 1), Int32(p - 1))
                        }
                    } else if c == CSI_ED {
                        let mode = !csArg.isEmpty ? csArg[0] : 0
                        let clampedX = min(_cursorX, column - 1)
                        if mode == 0 {
                            clearRow(_cursorY, fromStart: clampedX, toEnd: column - 1)
                            for j in (_cursorY + 1)..<row {
                                clearRow(j)
                            }
                        } else if mode == 1 {
                            clearRow(_cursorY, fromStart: 0, toEnd: clampedX)
                            for j in 0..<_cursorY {
                                clearRow(j)
                            }
                        } else if mode == 2 {
                            // VT100 ED 2 clears entire screen without resetting cursor or SGR state
                            for j in 0..<row {
                                clearRow(j)
                            }
                        }
                    } else if c == CSI_EL {
                        let mode = !csArg.isEmpty ? csArg[0] : 0
                        let clampedX = min(_cursorX, column - 1)
                        if mode == 0 {
                            clearRow(_cursorY, fromStart: clampedX, toEnd: column - 1)
                        } else if mode == 1 {
                            clearRow(_cursorY, fromStart: 0, toEnd: clampedX)
                        } else if mode == 2 {
                            clearRow(_cursorY)
                        }
                    } else if c == CSI_IL {
                        if _cursorY >= _scrollBeginRow && _cursorY <= _scrollEndRow {
                            let maxLines = Int(_scrollEndRow - _cursorY + 1)
                            let p = min(maxLines, !csArg.isEmpty ? max(1, csArg[0]) : 1)
                            for _ in 0..<p {
                                scrollDown(from: Int(_cursorY), to: Int(_scrollEndRow), markRegionDirty: false)
                            }
                            recordScrollDirtyRegion(from: Int(_cursorY), to: Int(_scrollEndRow))
                        }
                    } else if c == CSI_DL {
                        if _cursorY >= _scrollBeginRow && _cursorY <= _scrollEndRow {
                            let maxLines = Int(_scrollEndRow - _cursorY + 1)
                            let p = min(maxLines, !csArg.isEmpty ? max(1, csArg[0]) : 1)
                            for _ in 0..<p {
                                scrollUp(from: Int(_cursorY), to: Int(_scrollEndRow), markRegionDirty: false)
                            }
                            recordScrollDirtyRegion(from: Int(_cursorY), to: Int(_scrollEndRow))
                        }
                    } else if c == CSI_DCH {
                        if _cursorX < column {
                            let p = !csArg.isEmpty ? max(1, csArg[0]) : 1
                            let rIdx = Int(_cursorY)
                            let base = rowBase(rIdx)
                            var emptyAttr = attribute(v: gEmptyAttr)
                            emptyAttr.bgColor = _bgColor & 0xF
                            emptyAttr.reverse = _reverse
                            let emptyCell = cell(byte: 0, unicodeScalar: 0, attr: emptyAttr)
                            let cols = Int(column)
                            for j in Int(_cursorX)..<cols {
                                if j <= cols - 1 - p {
                                    cellsBuffer[base + j] = cellsBuffer[base + j + p]
                                } else {
                                    cellsBuffer[base + j] = emptyCell
                                }
                                setDirty(true, atRow: _cursorY, column: Int32(j))
                            }
                            markRowBlinkDirty(rIdx)
                        }
                    } else if c == CSI_HPA {
                        let p = !csArg.isEmpty ? max(1, csArg[0]) : 1
                        cursorMoveTo(Int32(p - 1), _cursorY)
                    } else if c == CSI_HPR {
                        let p = !csArg.isEmpty ? max(1, csArg[0]) : 1
                        cursorMoveTo(_cursorX + Int32(p), _cursorY)
                    } else if c == CSI_DA {
                        if csArg.isEmpty || (csArg.count == 1 && csArg[0] == 0) {
                            if emustd == .vt100 {
                                var reply: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (0x1B, 0x5B, 0x3F, 49, 0x3B, 48, 99)
                                withUnsafeBytes(of: &reply) { raw in
                                    if let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                                        _connection?.sendBytes(base, length: 7)
                                    }
                                }
                            } else if emustd == .vt102 {
                                var reply: (UInt8, UInt8, UInt8, UInt8, UInt8) = (0x1B, 0x5B, 0x3F, 54, 99)
                                withUnsafeBytes(of: &reply) { raw in
                                    if let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                                        _connection?.sendBytes(base, length: 5)
                                    }
                                }
                            }
                        }
                    } else if c == CSI_VPA {
                        let p = !csArg.isEmpty ? max(1, csArg[0]) : 1
                        cursorMoveTo(_cursorX, Int32(p - 1))
                    } else if c == CSI_VPR {
                        let p = !csArg.isEmpty ? max(1, csArg[0]) : 1
                        cursorMoveTo(_cursorX, _cursorY + Int32(p))
                    } else if c == CSI_TBC {
                        // Clear tab stop, ignored
                    } else if c == CSI_SM {
                        var doClear = false
                        var isPrivate = false
                        for p in csArg {
                            if p == -1 {
                                isPrivate = true
                                continue
                            }
                            if isPrivate {
                                if p == 3 {
                                    doClear = true
                                    _modeOriginRelative = false
                                    _scrollBeginRow = 0
                                    _scrollEndRow = row - 1
                                } else if p == 5 && !_modeScreenReverse {
                                    _modeScreenReverse = true
                                    _reverse = !_reverse
                                    refreshCachedAttrRaw()
                                    reverseAll()
                                } else if p == 6 {
                                    _modeOriginRelative = true
                                } else if p == 7 {
                                    _modeWraptext = true
                                }
                            } else if p == 20 {
                                _modeLNM = false
                            } else if p == 4 {
                                _modeIRM = true
                            }
                        }
                        if doClear && !_modeOriginRelative {
                            self.clearAll()
                            _cursorX = 0
                            _cursorY = 0
                        }
                    } else if c == CSI_HPB {
                        let p = !csArg.isEmpty ? max(1, csArg[0]) : 1
                        cursorMoveTo(_cursorX - Int32(p), _cursorY)
                    } else if c == CSI_VPB {
                        let p = !csArg.isEmpty ? max(1, csArg[0]) : 1
                        cursorMoveTo(_cursorX, _cursorY - Int32(p))
                    } else if c == CSI_RM {
                        var doClear = false
                        var isPrivate = false
                        for p in csArg {
                            if p == -1 {
                                isPrivate = true
                                continue
                            }
                            if isPrivate {
                                if p == 3 {
                                    doClear = true
                                    _modeOriginRelative = false
                                    _scrollBeginRow = 0
                                    _scrollEndRow = row - 1
                                } else if p == 5 && _modeScreenReverse {
                                    _modeScreenReverse = false
                                    _reverse = !_reverse
                                    refreshCachedAttrRaw()
                                    reverseAll()
                                } else if p == 6 {
                                    _modeOriginRelative = false
                                } else if p == 7 {
                                    _modeWraptext = false
                                }
                            } else if p == 20 {
                                _modeLNM = true
                            } else if p == 4 {
                                _modeIRM = false
                            }
                        }
                        if doClear {
                            self.clearAll()
                            _cursorX = 0
                            _cursorY = 0
                        }
                    } else if c == CSI_SGR {
                        if csArg.isEmpty {
                            _fgColor = defaultFg
                            _bgColor = defaultBg
                            _bold = false
                            _underline = false
                            _blink = false
                            _reverse = false != _modeScreenReverse
                        } else {
                            var argIdx = 0
                            while argIdx < csArg.count {
                                let p = csArg[argIdx]
                                switch p {
                                case 0:
                                    _fgColor = defaultFg
                                    _bgColor = defaultBg
                                    _bold = false
                                    _underline = false
                                    _blink = false
                                    _reverse = false != _modeScreenReverse
                                case 1:
                                    _bold = true
                                case 4:
                                    _underline = true
                                case 5, 6:
                                    _blink = true
                                case 7:
                                    _reverse = true != _modeScreenReverse
                                case 21, 22:
                                    _bold = false
                                case 24:
                                    _underline = false
                                case 25:
                                    _blink = false
                                case 27:
                                    _reverse = false != _modeScreenReverse
                                case 30...37:
                                    _fgColor = p - 30
                                case 38:
                                    if argIdx + 2 < csArg.count && csArg[argIdx + 1] == 5 {
                                        let colorIdx = csArg[argIdx + 2]
                                        if colorIdx >= 8 && colorIdx <= 15 {
                                            _fgColor = colorIdx - 8
                                            _bold = true
                                        } else {
                                            _fgColor = Self.approximateANSI8Index(from256: colorIdx)
                                        }
                                        argIdx += 2
                                    } else if argIdx + 4 < csArg.count && csArg[argIdx + 1] == 2 {
                                        _fgColor = Self.approximateANSI8Index(
                                            r: csArg[argIdx + 2],
                                            g: csArg[argIdx + 3],
                                            b: csArg[argIdx + 4]
                                        )
                                        argIdx += 4
                                    }
                                case 39:
                                    _fgColor = defaultFg
                                case 40...47:
                                    _bgColor = p - 40
                                case 48:
                                    if argIdx + 2 < csArg.count && csArg[argIdx + 1] == 5 {
                                        let colorIdx = csArg[argIdx + 2]
                                        _bgColor = Self.approximateANSI8Index(from256: colorIdx)
                                        argIdx += 2
                                    } else if argIdx + 4 < csArg.count && csArg[argIdx + 1] == 2 {
                                        _bgColor = Self.approximateANSI8Index(
                                            r: csArg[argIdx + 2],
                                            g: csArg[argIdx + 3],
                                            b: csArg[argIdx + 4]
                                        )
                                        argIdx += 4
                                    }
                                case 49:
                                    _bgColor = defaultBg
                                case 90...97:
                                    _fgColor = p - 90
                                    _bold = true
                                case 100...107:
                                    _bgColor = p - 100
                                default:
                                    break
                                }
                                argIdx += 1
                            }
                        }
                        refreshCachedAttrRaw()
                    } else if c == CSI_DSR {
                        if csArg.count == 1 {
                            if csArg[0] == 5 {
                                var reply: (UInt8, UInt8, UInt8, UInt8) = (0x1B, 0x5B, 0x30, CSI_DSR)
                                withUnsafeBytes(of: &reply) { raw in
                                    if let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                                        _connection?.sendBytes(base, length: 4)
                                    }
                                }
                            } else if csArg[0] == 6 {
                                let replyStr = "\u{1B}[\(_cursorY + 1);\(_cursorX + 1)R"
                                let replyBytes = Array(replyStr.utf8)
                                replyBytes.withUnsafeBufferPointer { buf in
                                    if let base = buf.baseAddress {
                                        _connection?.sendBytes(base, length: buf.count)
                                    }
                                }
                            }
                        }
                    } else if c == CSI_DECSTBM {
                        if csArg.isEmpty {
                            _scrollBeginRow = 0
                            _scrollEndRow = max(0, row - 1)
                        } else if csArg.count >= 2 && row > 0 {
                            let rawStart = csArg[0] <= 0 ? 1 : csArg[0]
                            let rawEnd = csArg[1] <= 0 ? Int(row) : csArg[1]
                            var s = Int32(max(1, min(Int(row), rawStart)))
                            var e = Int32(max(1, min(Int(row), rawEnd)))
                            if s > e { swap(&s, &e) }
                            _scrollBeginRow = s - 1
                            _scrollEndRow = e - 1
                        }
                        _cursorX = 0
                        _cursorY = _modeOriginRelative ? _scrollBeginRow : 0
                    } else if c == CSI_SCP {
                        _savedCursorX = _cursorX
                        _savedCursorY = _cursorY
                    } else if c == CSI_RCP {
                        if _savedCursorX >= 0 && _savedCursorY >= 0 {
                            cursorMoveTo(_savedCursorX, _savedCursorY)
                        }
                    } else {
                        Self.logger.debug("Unsupported control sequence: 0x\(String(c, radix: 16), privacy: .public)")
                    }
                    csArg.removeAll(keepingCapacity: true)
                    parserState = .normal
                }
            }
            i += 1
        }

        // Apply any coalesced scroll dirty bounds once before double-byte/URL passes
        isFeedingSpan = false
        flushPendingScrollDirtyRegion()

        var carryURLCheck = false
        var anyDirty = false
        let lastCol = max(0, Int(column) - 1)
        let rCount = Int(row)
        for rowIdx in 0..<rCount {
            let rowWasDirty = dirtyRows[rowIdx]
            if rowWasDirty || carryURLCheck {
                let base = rowBase(rowIdx)
                let prevEndUrl = column > 0 ? cellsBuffer[base + lastCol].attr.url : false
                updateDoubleByteState(forRow: Int32(rowIdx), encoding: currentEncoding)
                updateURLState(forRow: Int32(rowIdx))
                let newEndUrl = column > 0 ? cellsBuffer[base + lastCol].attr.url : false
                carryURLCheck = (prevEndUrl != newEndUrl)
                if dirtyRows[rowIdx] {
                    anyDirty = true
                    if !rowWasDirty {
                        updateDoubleByteState(forRow: Int32(rowIdx), encoding: currentEncoding)
                    }
                }
                if rowBlinkDirty[rowIdx] {
                    updateRowBlinkCount(rowIdx)
                }
            }
        }
        if anyBlinkDirty {
            var stillDirty = false
            for r in 0..<rCount where rowBlinkDirty[r] {
                stillDirty = true
                break
            }
            anyBlinkDirty = stillDirty
        }

        let cursorMoved = (_cursorX != initialCursorX || _cursorY != initialCursorY)
        if anyDirty || cursorMoved {
            scheduleTickIfNeeded()
        }
    }

    private func scheduleTickIfNeeded() {
        guard let delegate = _delegate, delegate.frontMostTerminal() === self else { return }
        delegate.scheduleDisplayLinkRender()
    }
}
