//
//  CommonType.swift
//  Nally
//
//  Created by Antigravity on 2026/7/14.
//  Copyright 2026 yllan.org. All rights reserved.
//

import Foundation

@objc(YLEncoding)
public enum YLEncoding: UInt16, Codable, Sendable {
    case YLBig5Encoding = 0
    case YLGBKEncoding = 1
    case YLUTF8Encoding = 2
}

@objc(YLANSIColorKey)
public enum YLANSIColorKey: UInt16, Codable, Sendable {
    case YLCtrlUANSIColorKey = 0
    case YLEscEscEscANSIColorKey = 1
}

public enum ASCII_CODE: Int, Sendable {
    case C0, INTERMEDIATE, ALPHABETIC, DELETE, C1, G1, SPECIAL, ERROR
}

// Simulating C union/struct attribute
public struct attribute: Equatable, Hashable, Sendable {
    public var v: UInt16 = 0

    public init(v: UInt16 = 0) {
        self.v = v
    }

    // Direct zero-overhead bit-access properties
    @inlinable
    public var fgColor: Int {
        get { Int(v & 0xF) }
        set { v = (v & ~0xF) | UInt16(newValue & 0xF) }
    }

    @inlinable
    public var bgColor: Int {
        get { Int((v >> 4) & 0xF) }
        set { v = (v & ~(0xF << 4)) | (UInt16(newValue & 0xF) << 4) }
    }

    @inlinable
    public var bold: Bool {
        get { (v & (1 << 8)) != 0 }
        set {
            if newValue { v |= (1 << 8) } else { v &= ~(1 << 8) }
        }
    }

    @inlinable
    public var underline: Bool {
        get { (v & (1 << 9)) != 0 }
        set {
            if newValue { v |= (1 << 9) } else { v &= ~(1 << 9) }
        }
    }

    @inlinable
    public var blink: Bool {
        get { (v & (1 << 10)) != 0 }
        set {
            if newValue { v |= (1 << 10) } else { v &= ~(1 << 10) }
        }
    }

    @inlinable
    public var reverse: Bool {
        get { (v & (1 << 11)) != 0 }
        set {
            if newValue { v |= (1 << 11) } else { v &= ~(1 << 11) }
        }
    }

    @inlinable
    public var doubleByte: Int {
        get { Int((v >> 12) & 3) }
        set { v = (v & ~(3 << 12)) | (UInt16(newValue & 3) << 12) }
    }

    @inlinable
    public var url: Bool {
        get { (v & (1 << 14)) != 0 }
        set {
            if newValue { v |= (1 << 14) } else { v &= ~(1 << 14) }
        }
    }

    @inlinable
    public var isHidden: Bool {
        !bold && (fgColor == bgColor || (fgColor == 0 && bgColor == 9))
    }

    @inlinable
    public var bgColorIndex: Int {
        reverse ? fgColor : bgColor
    }

    @inlinable
    public var fgColorIndex: Int {
        reverse ? bgColor : fgColor
    }

    @inlinable
    public var bgBold: Bool {
        reverse && bold
    }

    @inlinable
    public var fgBold: Bool {
        !reverse && bold
    }

    public struct Fields: Sendable {
        private var val: UInt16

        init(val: UInt16) {
            self.val = val
        }

        public var rawValue: UInt16 {
            return val
        }

        public var fgColor: UInt32 {
            get { UInt32(val & 0xF) }
            set { val = (val & ~0xF) | UInt16(newValue & 0xF) }
        }

        public var bgColor: UInt32 {
            get { UInt32((val >> 4) & 0xF) }
            set { val = (val & ~(0xF << 4)) | (UInt16(newValue & 0xF) << 4) }
        }

        public var bold: UInt32 {
            get { UInt32((val >> 8) & 1) }
            set { val = (val & ~(1 << 8)) | (UInt16(newValue & 1) << 8) }
        }

        public var underline: UInt32 {
            get { UInt32((val >> 9) & 1) }
            set { val = (val & ~(1 << 9)) | (UInt16(newValue & 1) << 9) }
        }

        public var blink: UInt32 {
            get { UInt32((val >> 10) & 1) }
            set { val = (val & ~(1 << 10)) | (UInt16(newValue & 1) << 10) }
        }

        public var reverse: UInt32 {
            get { UInt32((val >> 11) & 1) }
            set { val = (val & ~(1 << 11)) | (UInt16(newValue & 1) << 11) }
        }

        public var doubleByte: UInt32 {
            get { UInt32((val >> 12) & 3) }
            set { val = (val & ~(3 << 12)) | (UInt16(newValue & 3) << 12) }
        }

        public var url: UInt32 {
            get { UInt32((val >> 14) & 1) }
            set { val = (val & ~(1 << 14)) | (UInt16(newValue & 1) << 14) }
        }

        public var nothing: UInt32 {
            get { UInt32((val >> 15) & 1) }
            set { val = (val & ~(1 << 15)) | (UInt16(newValue & 1) << 15) }
        }
    }

    public var f: Fields {
        get { Fields(val: v) }
        set { v = newValue.rawValue }
    }
}

// Simulating C struct cell (8 bytes, 4-byte aligned, supports full non-BMP Unicode scalars)
public struct cell: Equatable, Hashable, Sendable {
    public var unicodeScalar: UInt32 = 0
    public var attr: attribute = attribute(v: 0)
    public var byte: UInt8 = 0

    public init(byte: UInt8 = 0, unicodeScalar: UInt32 = 0, attr: attribute = attribute(v: 0)) {
        self.byte = byte
        self.unicodeScalar = unicodeScalar
        self.attr = attr
    }

    @inlinable
    public var isBlink: Bool {
        attr.blink && (attr.doubleByte != 0 || unicodeScalar != 0 || (byte != 32 && byte != 0))
    }
}

public struct TerminalAttribute: Equatable, Hashable, Sendable {
    public var fgColor: Int      // 0..15
    public var bgColor: Int      // 0..15
    public var bold: Bool
    public var underline: Bool
    public var blink: Bool
    public var reverse: Bool
    public var doubleByte: Int   // 0: single-byte, 1: double-byte first, 2: double-byte second
    public var url: Bool

    public init(
        fgColor: Int = 0,
        bgColor: Int = 0,
        bold: Bool = false,
        underline: Bool = false,
        blink: Bool = false,
        reverse: Bool = false,
        doubleByte: Int = 0,
        url: Bool = false
    ) {
        self.fgColor = fgColor
        self.bgColor = bgColor
        self.bold = bold
        self.underline = underline
        self.blink = blink
        self.reverse = reverse
        self.doubleByte = doubleByte
        self.url = url
    }

    public init(rawValue: UInt16) {
        self.fgColor = Int(rawValue & 0xF)
        self.bgColor = Int((rawValue >> 4) & 0xF)
        self.bold = ((rawValue >> 8) & 1) != 0
        self.underline = ((rawValue >> 9) & 1) != 0
        self.blink = ((rawValue >> 10) & 1) != 0
        self.reverse = ((rawValue >> 11) & 1) != 0
        self.doubleByte = Int((rawValue >> 12) & 3)
        self.url = ((rawValue >> 14) & 1) != 0
    }

    public var rawValue: UInt16 {
        var v: UInt16 = 0
        v |= UInt16(fgColor & 0xF)
        v |= UInt16(bgColor & 0xF) << 4
        if bold { v |= 1 << 8 }
        if underline { v |= 1 << 9 }
        if blink { v |= 1 << 10 }
        if reverse { v |= 1 << 11 }
        v |= UInt16(doubleByte & 3) << 12
        if url { v |= 1 << 14 }
        return v
    }

    // Helper properties mapping to CommonType.m functions
    public var isHidden: Bool {
        return !bold && (fgColor == bgColor || (fgColor == 0 && bgColor == 9))
    }

    public var bgColorIndex: Int {
        return reverse ? fgColor : bgColor
    }

    public var fgColorIndex: Int {
        return reverse ? bgColor : fgColor
    }

    public var bgBold: Bool {
        return reverse && bold
    }

    public var fgBold: Bool {
        return !reverse && bold
    }
}

public struct TerminalCell: Equatable, Hashable, Sendable {
    public var byte: UInt8
    public var unicodeScalar: UInt32
    public var attr: TerminalAttribute

    public init(byte: UInt8 = 0, unicodeScalar: UInt32 = 0, attr: TerminalAttribute = TerminalAttribute()) {
        self.byte = byte
        self.unicodeScalar = unicodeScalar
        self.attr = attr
    }

    public var isBlink: Bool {
        return attr.blink && (attr.doubleByte != 0 || unicodeScalar != 0 || (byte != 32 && byte != 0))
    }
}

// MARK: - C Bridge Extensions
extension attribute {
    public var terminalAttribute: TerminalAttribute {
        return TerminalAttribute(rawValue: self.v)
    }

    public init(_ terminalAttribute: TerminalAttribute) {
        self.v = terminalAttribute.rawValue
    }
}

extension cell {
    public var terminalCell: TerminalCell {
        return TerminalCell(byte: self.byte, unicodeScalar: self.unicodeScalar, attr: self.attr.terminalAttribute)
    }

    public init(_ terminalCell: TerminalCell) {
        self.byte = terminalCell.byte
        self.unicodeScalar = terminalCell.unicodeScalar
        self.attr = attribute(terminalCell.attr)
    }
}

public func isEastAsianWideScalar(_ scalar: UInt32) -> Bool {
    switch scalar {
    case 0x1100...0x115F,
         0x2329...0x232A,
         0x2500...0x26FF, // BBS box-drawing, block elements, geometric shapes & symbols
         0x2E80...0x303E,
         0x3040...0x33FF,
         0x3400...0x4DBF,
         0x4E00...0xA4CF,
         0xA960...0xA97F,
         0xAC00...0xD7FF,
         0xF900...0xFAFF,
         0xFE10...0xFE6F,
         0xFF01...0xFF60,
         0xFFE0...0xFFE6,
         0x1F000...0x3FFFD:
        return true
    default:
        return false
    }
}

// MARK: - Legacy Global Helper Functions
@inlinable
public func isHiddenAttribute(_ a: attribute) -> Int32 {
    return a.isHidden ? 1 : 0
}

@inlinable
public func isBlinkCell(_ c: cell) -> Int32 {
    return c.isBlink ? 1 : 0
}

@inlinable
public func bgColorIndexOfAttribute(_ a: attribute) -> Int32 {
    return Int32(a.bgColorIndex)
}

@inlinable
public func fgColorIndexOfAttribute(_ a: attribute) -> Int32 {
    return Int32(a.fgColorIndex)
}

@inlinable
public func bgBoldOfAttribute(_ a: attribute) -> Int32 {
    return a.bgBold ? 1 : 0
}

@inlinable
public func fgBoldOfAttribute(_ a: attribute) -> Int32 {
    return a.fgBold ? 1 : 0
}

@inlinable
public func underlineOfAttribute(_ a: attribute) -> Int32 {
    return a.underline ? 1 : 0
}

@inlinable
public func doubleByteOfAttribute(_ a: attribute) -> Int32 {
    return Int32(a.doubleByte)
}

@inlinable
public func urlOfAttribute(_ a: attribute) -> Int32 {
    return a.url ? 1 : 0
}
