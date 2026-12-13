import Foundation
import os

@objc(YLEncodingTable)
@objcMembers
public final class YLEncodingTable: NSObject {
    private static let logger = Logger(subsystem: "org.yllan.Nally", category: "EncodingTable")

    // Split static ContiguousArray tables eliminate multi-array struct copy / ARC traffic per lookup
    private static let g2uTable: ContiguousArray<UInt16> = loadForwardTable(name: "g2u")
    private static let b2uTable: ContiguousArray<UInt16> = loadForwardTable(name: "b2u")
    private static let u2bTable: ContiguousArray<UInt16> = buildReverseTable(from: b2uTable)
    private static let u2gTable: ContiguousArray<UInt16> = buildReverseTable(from: g2uTable)

    private static func loadForwardTable(name: String) -> ContiguousArray<UInt16> {
        var table = ContiguousArray<UInt16>(repeating: 0, count: 32768)
        if let url = Bundle.main.url(forResource: name, withExtension: "bin") {
            loadTableAtUrl(url, into: &table)
        } else {
            let classBundle = Bundle(for: YLEncodingTable.self)
            if let testUrl = classBundle.url(forResource: name, withExtension: "bin") {
                loadTableAtUrl(testUrl, into: &table)
            } else {
                logger.error("Failed to locate \(name, privacy: .public).bin in any bundle")
            }
        }
        return table
    }

    private static func buildReverseTable(from forward: ContiguousArray<UInt16>) -> ContiguousArray<UInt16> {
        var reverse = ContiguousArray<UInt16>(repeating: 0, count: 65536)
        for i in 0..<forward.count {
            let unicodeVal = Int(forward[i])
            if unicodeVal != 0 {
                reverse[unicodeVal] = UInt16(i + 0x8000)
            }
        }
        return reverse
    }

    private static func loadTableAtUrl(_ url: URL, into table: inout ContiguousArray<UInt16>) {
        do {
            let data = try Data(contentsOf: url)
            let maxBytes = table.count * MemoryLayout<UInt16>.stride
            let byteCount = min(maxBytes, data.count - (data.count % MemoryLayout<UInt16>.stride))
            guard byteCount > 0 else { return }
            table.withUnsafeMutableBytes { dst in
                guard let dstBase = dst.baseAddress else { return }
                data.withUnsafeBytes { src in
                    guard let srcBase = src.baseAddress else { return }
                    memcpy(dstBase, srcBase, byteCount)
                }
            }
        } catch {
            logger.error("Failed to load encoding table \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    public static func ensureLoaded() {
        _ = g2uTable.count
        _ = b2uTable.count
        _ = u2bTable.count
        _ = u2gTable.count
    }

    public static func lookupBig5(_ index: UInt16) -> UInt16 {
        let idx = Int(index)
        return idx < b2uTable.count ? b2uTable[idx] : 0
    }

    public static func lookupGBK(_ index: UInt16) -> UInt16 {
        let idx = Int(index)
        return idx < g2uTable.count ? g2uTable[idx] : 0
    }

    public static func lookupU2B(_ val: UInt16) -> UInt16 {
        let idx = Int(val)
        return idx < u2bTable.count ? u2bTable[idx] : 0
    }

    public static func lookupU2G(_ val: UInt16) -> UInt16 {
        let idx = Int(val)
        return idx < u2gTable.count ? u2gTable[idx] : 0
    }

    public static func initTable() {
        ensureLoaded()
    }
}

// Global functions for Swift code
public func lookupBig5(_ index: UInt16) -> UInt16 {
    return YLEncodingTable.lookupBig5(index)
}

public func lookupGBK(_ index: UInt16) -> UInt16 {
    return YLEncodingTable.lookupGBK(index)
}

public func lookupU2B(_ val: UInt16) -> UInt16 {
    return YLEncodingTable.lookupU2B(val)
}

public func lookupU2G(_ val: UInt16) -> UInt16 {
    return YLEncodingTable.lookupU2G(val)
}
