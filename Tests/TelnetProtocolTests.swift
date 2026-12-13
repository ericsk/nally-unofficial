import Testing
import Foundation
import AppKit
import os
@testable import Nally

@Suite("Telnet Protocol, Option Negotiation & Connection Lifecycle Tests", .serialized)
@MainActor
struct TelnetProtocolTests {

    private final class RecordingTelnet: YLTelnet {
        var sentPayloads: [[UInt8]] = []

        override func sendData(_ msg: Data) {
            sentPayloads.append(Array(msg))
            super.sendData(msg)
        }
    }

    private static let IAC: UInt8 = 255
    private static let DONT: UInt8 = 254
    private static let DO: UInt8 = 253
    private static let WONT: UInt8 = 252
    private static let WILL: UInt8 = 251
    private static let SB: UInt8 = 250
    private static let SE: UInt8 = 240
    private static let TELOPT_ECHO: UInt8 = 1
    private static let TELOPT_SGA: UInt8 = 3
    private static let TELOPT_TTYPE: UInt8 = 24
    private static let TELOPT_NAWS: UInt8 = 31
    private static let TELQUAL_IS: UInt8 = 0
    private static let TELQUAL_SEND: UInt8 = 1

    private func feed(_ bytes: [UInt8], into telnet: YLTelnet) {
        bytes.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                telnet.receiveBytes(base, length: bytes.count)
            }
        }
    }

    @Test("RFC 854 IAC IAC Escaped 0xFF Byte Is Preserved")
    func testIACIACPreservesLiteralFF() {
        let telnet = RecordingTelnet()
        let terminal = YLTerminal()
        terminal.encoding = .YLBig5Encoding
        telnet.terminal = terminal

        var decoded: [UInt8] = []
        telnet.onDecodedBytes = { decoded.append(contentsOf: $0) }

        // 'A', IAC IAC (literal 0xFF), 'B', IAC IAC, IAC IAC
        let input: [UInt8] = [0x41, Self.IAC, Self.IAC, 0x42, Self.IAC, Self.IAC, Self.IAC, Self.IAC]
        feed(input, into: telnet)

        #expect(decoded == [0x41, 0xFF, 0x42, 0xFF, 0xFF])
        let rowCells = terminal.cells(ofRow: 0)
        #expect(rowCells?[0].byte == 0x41)
        #expect(rowCells?[1].byte == 0xFF)
        #expect(rowCells?[2].byte == 0x42)
    }

    @Test("CR NUL Strips NUL While Preserving CR LF and CR Followed by Data")
    func testCRNULHandling() {
        let telnet = RecordingTelnet()
        var decoded: [UInt8] = []
        telnet.onDecodedBytes = { decoded.append(contentsOf: $0) }

        // "A\r\0B\r\nC\rX" -> NUL after CR dropped, LF and X kept
        let input: [UInt8] = [0x41, 0x0D, 0x00, 0x42, 0x0D, 0x0A, 0x43, 0x0D, 0x58]
        feed(input, into: telnet)

        #expect(decoded == [0x41, 0x0D, 0x42, 0x0D, 0x0A, 0x43, 0x0D, 0x58])
    }

    @Test("Subnegotiation Buffer Cap Prevents Unbounded Growth and Recovers Cleanly")
    func testSubnegotiationBufferCapAndTTYPE() {
        let telnet = RecordingTelnet()
        var decoded: [UInt8] = []
        telnet.onDecodedBytes = { decoded.append(contentsOf: $0) }

        // 1. Valid TTYPE SEND subnegotiation replies with vt100
        feed([Self.IAC, Self.SB, Self.TELOPT_TTYPE, Self.TELQUAL_SEND, Self.IAC, Self.SE], into: telnet)
        let expectedTTYPE: [UInt8] = [
            Self.IAC, Self.SB, Self.TELOPT_TTYPE, Self.TELQUAL_IS,
            UInt8(ascii: "v"), UInt8(ascii: "t"), UInt8(ascii: "1"), UInt8(ascii: "0"), UInt8(ascii: "0"),
            Self.IAC, Self.SE
        ]
        #expect(telnet.sentPayloads == [expectedTTYPE])

        // 2. Oversized subnegotiation (> 1024 bytes) without premature SE is capped and discarded on SE
        telnet.sentPayloads.removeAll()
        var flood: [UInt8] = [Self.IAC, Self.SB, Self.TELOPT_TTYPE, Self.TELQUAL_SEND]
        flood.append(contentsOf: repeatElement(UInt8(0x41), count: YLTelnet.maxSubnegotiationLength * 4))
        flood.append(contentsOf: [Self.IAC, Self.SE])
        flood.append(contentsOf: Array("OK".utf8))
        feed(flood, into: telnet)

        #expect(telnet.sentPayloads.isEmpty)
        #expect(decoded == Array("OK".utf8))
    }

    @Test("NAWS Negotiation Uses Dynamic Global Config Dimensions and Escapes 0xFF")
    func testNAWSDynamicDimensionsAndEscaping() {
        let config = YLLGlobalConfig.sharedInstance()
        let savedCols = config.column
        let savedRows = config.row
        defer {
            config.column = savedCols
            config.row = savedRows
        }

        config.column = 100
        config.row = 36

        let telnet = RecordingTelnet()
        feed([Self.IAC, Self.DO, Self.TELOPT_NAWS], into: telnet)

        #expect(telnet.sentPayloads.count == 2)
        #expect(telnet.sentPayloads[0] == [Self.IAC, Self.WILL, Self.TELOPT_NAWS])
        #expect(telnet.sentPayloads[1] == [Self.IAC, Self.SB, Self.TELOPT_NAWS, 0, 100, 0, 36, Self.IAC, Self.SE])

        // Verify RFC 1073 0xFF doubling when a dimension byte is 255
        let escapedPayload = YLTelnet.buildNAWSPayload(columns: 255, rows: 24)
        #expect(escapedPayload == [Self.IAC, Self.SB, Self.TELOPT_NAWS, 0, 255, 255, 0, 24, Self.IAC, Self.SE])
    }

    @Test("RFC 1143 Q-Method Prevents Telnet Option Negotiation Loops")
    func testRFC1143OptionLoopPrevention() {
        let telnet = RecordingTelnet()

        // 1. Supported remote option: WILL ECHO -> DO ECHO once; duplicate WILL ECHO ignored
        feed([Self.IAC, Self.WILL, Self.TELOPT_ECHO], into: telnet)
        feed([Self.IAC, Self.WILL, Self.TELOPT_ECHO], into: telnet)
        #expect(telnet.sentPayloads == [[Self.IAC, Self.DO, Self.TELOPT_ECHO]])

        // 2. Peer turns off enabled option: WONT ECHO -> DONT ECHO once; second WONT ignored
        telnet.sentPayloads.removeAll()
        feed([Self.IAC, Self.WONT, Self.TELOPT_ECHO], into: telnet)
        feed([Self.IAC, Self.WONT, Self.TELOPT_ECHO], into: telnet)
        #expect(telnet.sentPayloads == [[Self.IAC, Self.DONT, Self.TELOPT_ECHO]])

        // 3. Unsupported remote option: WILL 99 -> DONT 99; peer's WONT 99 acknowledgement sends NOTHING
        telnet.sentPayloads.removeAll()
        let unsupportedOpt: UInt8 = 99
        feed([Self.IAC, Self.WILL, unsupportedOpt], into: telnet)
        feed([Self.IAC, Self.WONT, unsupportedOpt], into: telnet)
        #expect(telnet.sentPayloads == [[Self.IAC, Self.DONT, unsupportedOpt]])

        // 4. Unsolicited DONT for disabled local option sends NOTHING
        telnet.sentPayloads.removeAll()
        feed([Self.IAC, Self.DONT, Self.TELOPT_NAWS], into: telnet)
        #expect(telnet.sentPayloads.isEmpty)

        // 5. Duplicate DO NAWS only sends WILL NAWS + NAWS once
        feed([Self.IAC, Self.DO, Self.TELOPT_NAWS, Self.IAC, Self.DO, Self.TELOPT_NAWS], into: telnet)
        #expect(telnet.sentPayloads.count == 2)
        #expect(telnet.sentPayloads[0] == [Self.IAC, Self.WILL, Self.TELOPT_NAWS])
    }

    @Test("Close Resets Parser and Option State for Clean Reconnect")
    func testCloseResetsParserState() {
        let telnet = RecordingTelnet()
        var decoded: [UInt8] = []
        telnet.onDecodedBytes = { decoded.append(contentsOf: $0) }

        // Negotiate ECHO and leave parser mid-subnegotiation without IAC SE
        feed([Self.IAC, Self.WILL, Self.TELOPT_ECHO, Self.IAC, Self.SB, Self.TELOPT_TTYPE, 0x41], into: telnet)
        #expect(telnet.sentPayloads == [[Self.IAC, Self.DO, Self.TELOPT_ECHO]])
        #expect(decoded.isEmpty)

        // Close must reset parser state & option states
        telnet.close()
        telnet.sentPayloads.removeAll()

        // Plain data immediately after reconnect must NOT be swallowed by stale .subnegotiation state
        feed(Array("Hello".utf8), into: telnet)
        #expect(decoded == Array("Hello".utf8))

        // Option state was reset, so WILL ECHO is negotiated cleanly again
        feed([Self.IAC, Self.WILL, Self.TELOPT_ECHO], into: telnet)
        #expect(telnet.sentPayloads == [[Self.IAC, Self.DO, Self.TELOPT_ECHO]])
    }

    @Test("Telnet Address Parser Rejects Control Characters, Queries, Fragments & Bad Ports")
    func testParseTelnetAddressValidation() {
        // Control characters & invalid forms rejected
        #expect(YLTelnet.parseTelnetAddress("") == nil)
        #expect(YLTelnet.parseTelnetAddress("   ") == nil)
        #expect(YLTelnet.parseTelnetAddress("ptt.cc\u{00}evil") == nil)
        #expect(YLTelnet.parseTelnetAddress("ptt\u{07}.cc") == nil)
        #expect(YLTelnet.parseTelnetAddress("ptt.cc\r\nevil") == nil)
        #expect(YLTelnet.parseTelnetAddress("telnet://ptt.cc?foo=bar") == nil)
        #expect(YLTelnet.parseTelnetAddress("telnet://ptt.cc#anchor") == nil)
        #expect(YLTelnet.parseTelnetAddress("ptt.cc:0") == nil)
        #expect(YLTelnet.parseTelnetAddress("ptt.cc:65536") == nil)
        #expect(YLTelnet.parseTelnetAddress("ptt.cc 0") == nil)
        #expect(YLTelnet.parseTelnetAddress("-badhost.cc") == nil)
        #expect(YLTelnet.parseTelnetAddress("[not::valid::ipv6::here]") == nil)

        // Valid forms accepted
        let plain = YLTelnet.parseTelnetAddress("ptt.cc")
        #expect(plain?.host == "ptt.cc")
        #expect(plain?.port == 23)

        let bbsScheme = YLTelnet.parseTelnetAddress("bbs://ptt.cc:443/")
        #expect(bbsScheme?.host == "ptt.cc")
        #expect(bbsScheme?.port == 443)

        let telnetScheme = YLTelnet.parseTelnetAddress("telnet://ptt.cc 2323")
        #expect(telnetScheme?.host == "ptt.cc")
        #expect(telnetScheme?.port == 2323)

        let ipv6Bracketed = YLTelnet.parseTelnetAddress("[2001:db8::1]:2323")
        #expect(ipv6Bracketed?.host == "2001:db8::1")
        #expect(ipv6Bracketed?.port == 2323)

        let ipv6Bare = YLTelnet.parseTelnetAddress("2001:db8::1")
        #expect(ipv6Bare?.host == "2001:db8::1")
        #expect(ipv6Bare?.port == 23)
    }

    @Test("YLConnection Deduplicates State Notifications and Preserves Sleep Icon on Anti-Idle Pulse")
    func testConnectionStateDeduplicationAndAntiIdleSleepIcon() {
        let conn = RecordingTelnet()
        let notificationCount = OSAllocatedUnfairLock(initialState: 0)
        let token = NotificationCenter.default.addObserver(
            forName: YLConnection.stateDidChangeNotification,
            object: conn,
            queue: nil
        ) { _ in
            notificationCount.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        // Transition false -> true posts exactly once
        conn.connected = true
        #expect(notificationCount.withLock { $0 } == 1)
        #expect(conn.icon?.name() == "connect")

        // Redundant true -> true posts zero notifications
        conn.connected = true
        #expect(notificationCount.withLock { $0 } == 1)

        // Setting sleep.pdf posts once; setting sleep.pdf again posts zero
        conn.icon = NSImage(named: "sleep.pdf")
        #expect(notificationCount.withLock { $0 } == 2)
        conn.icon = NSImage(named: "sleep.pdf")
        #expect(notificationCount.withLock { $0 } == 2)

        // Anti-idle pulse updates lastTouchDateValue but MUST preserve sleep.pdf
        conn.sendAntiIdlePulse()
        #expect(conn.sentPayloads.last == [0x00])
        #expect(conn.icon?.name() == "sleep")
        #expect(conn.lastTouchDateValue != nil)

        // Normal user sendData restores connect.pdf from sleep.pdf
        conn.sendData(Data([0x20]))
        #expect(conn.icon?.name() == "connect")
        #expect(notificationCount.withLock { $0 } == 3)

        // Transition true -> false posts exactly once
        conn.connected = false
        #expect(notificationCount.withLock { $0 } == 4)
        #expect(conn.icon?.name() == "offline")

        // Redundant false -> false posts zero notifications
        conn.connected = false
        #expect(notificationCount.withLock { $0 } == 4)
    }
}
