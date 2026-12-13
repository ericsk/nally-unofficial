import Foundation

public enum YLRunType: Int, Sendable {
    case string = 0
    case space
    case tab
    case newLine
}

public struct YLRun: Sendable, Equatable {
    private var _encoding: YLEncoding
    private var _type: YLRunType
    private var _string: String
    public private(set) var length: Int

    public var encoding: YLEncoding {
        get { _encoding }
        set {
            if _encoding != newValue {
                _encoding = newValue
                length = Self.computeLength(of: _string, type: _type, encoding: _encoding)
            }
        }
    }

    public var type: YLRunType {
        get { _type }
        set {
            if _type != newValue {
                _type = newValue
                length = Self.computeLength(of: _string, type: _type, encoding: _encoding)
            }
        }
    }

    public var string: String {
        get { _string }
        set {
            _string = newValue
            length = Self.computeLength(of: _string, type: _type, encoding: _encoding)
        }
    }

    public init(string: String, type: YLRunType, encoding: YLEncoding) {
        self._string = string
        self._type = type
        self._encoding = encoding
        self.length = Self.computeLength(of: string, type: type, encoding: encoding)
    }

    private init(string: String, type: YLRunType, encoding: YLEncoding, precomputedLength: Int) {
        self._string = string
        self._type = type
        self._encoding = encoding
        self.length = precomputedLength
    }

    public static func run(withString string: String, type: YLRunType, encoding: YLEncoding) -> YLRun {
        return YLRun(string: string, type: type, encoding: encoding)
    }

    private static func computeStringLength(_ text: String, encoding: YLEncoding) -> Int {
        var calculatedLength = 0
        if encoding == .YLUTF8Encoding {
            for scalar in text.unicodeScalars {
                if scalar.value > 0x0020 && scalar.value < 0x0080 {
                    calculatedLength += 1
                } else if scalar.value >= 0x0080 {
                    calculatedLength += isEastAsianWideScalar(scalar.value) ? 2 : 1
                }
            }
        } else {
            for char in text.utf16 {
                if char > 0x0020 && char < 0x0080 {
                    calculatedLength += 1
                } else if char >= 0x0080 {
                    let lookupVal = (encoding == .YLBig5Encoding) ? lookupU2B(char) : lookupU2G(char)
                    if lookupVal != 0x0000 {
                        calculatedLength += 2
                    }
                }
            }
        }
        return calculatedLength
    }

    private static func computeLength(of text: String, type: YLRunType, encoding: YLEncoding) -> Int {
        switch type {
        case .space, .tab:
            return 1
        case .newLine:
            return 0
        case .string:
            return computeStringLength(text, encoding: encoding)
        }
    }

    public mutating func appendString(_ addition: String) {
        assert(self._type == .string, "You can only append run to a string.")
        self.length += Self.computeStringLength(addition, encoding: _encoding)
        self._string.append(addition)
    }

    public mutating func appendCharacter(_ char: Character) {
        assert(self._type == .string, "You can only append run to a string.")
        self.length += Self.characterDisplayLength(char, encoding: _encoding)
        self._string.append(char)
    }

    private static func characterDisplayLength(_ char: Character, encoding: YLEncoding) -> Int {
        if encoding == .YLUTF8Encoding {
            var width = 0
            for scalar in char.unicodeScalars {
                if scalar.value > 0x0020 && scalar.value < 0x0080 {
                    width += 1
                } else if scalar.value >= 0x0080 {
                    width += isEastAsianWideScalar(scalar.value) ? 2 : 1
                }
            }
            return width
        } else {
            guard let utf16Val = char.utf16.first else { return 0 }
            if utf16Val > 0x0020 && utf16Val < 0x0080 {
                return 1
            } else if utf16Val >= 0x0080 {
                let lookupVal = (encoding == .YLBig5Encoding) ? lookupU2B(utf16Val) : lookupU2G(utf16Val)
                return lookupVal != 0x0000 ? 2 : 0
            }
            return 0
        }
    }

    public func forceSplitToMaxLength(_ maxLength: Int) -> [YLRun] {
        assert(self._type == .string, "You can only split a string.")
        var accumulatedLength = 0
        var firstLength = 0
        var secondLength = 0
        var firstString = ""
        var secondString = ""

        for char in _string {
            let charWidth = Self.characterDisplayLength(char, encoding: _encoding)
            accumulatedLength += charWidth

            if accumulatedLength <= maxLength {
                firstString.append(char)
                firstLength += charWidth
            } else {
                secondString.append(char)
                secondLength += charWidth
            }
        }

        if firstString.isEmpty || secondString.isEmpty {
            return [self]
        }

        return [
            YLRun(string: firstString, type: .string, encoding: _encoding, precomputedLength: firstLength),
            YLRun(string: secondString, type: .string, encoding: _encoding, precomputedLength: secondLength)
        ]
    }

    @inline(__always)
    private static func isForbiddenBeginScalar(_ v: UInt32) -> Bool {
        switch v {
        case 0xFF0C, 0x3002, 0x3001, 0xFF1A, 0xFF1B, 0xFF1F, 0xFF01,
             0x300D, 0x300F, 0x300B, 0x3009, 0x3011, 0x3015, 0xFF09,
             0x002C, 0x002E, 0x003A, 0x003B, 0x0021, 0x0029, 0x005D,
             0x007D, 0x002D, 0x2013:
            return true
        default:
            return false
        }
    }

    @inline(__always)
    private static func isForbiddenEndScalar(_ v: UInt32) -> Bool {
        switch v {
        case 0x300C, 0x300E, 0x300A, 0x3008, 0x3010, 0x3014, 0xFF08,
             0x0028, 0x005B, 0x007B, 0x0027, 0x0022:
            return true
        default:
            return false
        }
    }

    public func shouldBeAvoidAtBeginOfLine() -> Bool {
        if _type == .space || _type == .tab { return true }
        if _type != .string { return false }
        guard let first = _string.unicodeScalars.first else { return false }
        return Self.isForbiddenBeginScalar(first.value)
    }

    public func shouldBeAvoidAtEndOfLine() -> Bool {
        guard let last = _string.unicodeScalars.last else { return false }
        return Self.isForbiddenEndScalar(last.value)
    }
}
