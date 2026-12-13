//
//  YLTelnet.swift
//  Nally
//
//  Created by Yung-Luen Lan on 2006/9/10.
//  Copyright 2006 yllan.org. All rights reserved.
//

import Cocoa
import Network
import OSLog

private let telnetLogger = Logger(subsystem: "org.yllan.Nally", category: "Telnet")

@objc(YLTelnet)
public class YLTelnet: YLConnection {
    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "org.yllan.nally.telnet")
    private var readTask: Task<Void, Never>?
    private var waitingTimeoutTask: Task<Void, Never>?
    private var sessionGeneration: UInt64 = 0

    private var port: Int = 0
    private var hostName: String = ""

    private var synch: Bool = false
    private var sbOption: UInt8 = 0
    private var sbBuffer: [UInt8] = []
    private var sbOverflowed: Bool = false
    private var reusableReadBuffer: [UInt8] = []
    private var isSendingProtocolData: Bool = false
    internal var onDecodedBytes: (([UInt8]) -> Void)?

    internal static let maxSubnegotiationLength = 1024
    private static let waitingTimeoutDuration: Duration = .seconds(15)

    private enum TelnetState {
        case topLevel
        case seenIAC
        case seenWILL
        case seenWONT
        case seenDO
        case seenDONT
        case seenSB
        case subnegotiation
        case subnegotiationIAC
        case seenCR
    }
    private var state: TelnetState = .topLevel

    /// RFC 1143 Q-method option negotiation state.
    private enum OptionNegotiationState {
        case no
        case yes
        case wantNoEmpty
        case wantNoOpposite
        case wantYesEmpty
        case wantYesOpposite
    }

    private var localOptionStates: [UInt8: OptionNegotiationState] = [:]
    private var remoteOptionStates: [UInt8: OptionNegotiationState] = [:]

    private let IAC: UInt8 = 255
    private let DONT: UInt8 = 254
    private let DO: UInt8 = 253
    private let WONT: UInt8 = 252
    private let WILL: UInt8 = 251
    private let SB: UInt8 = 250
    private let SE: UInt8 = 240
    private let DM: UInt8 = 242
    private let NUL: UInt8 = 0
    private let CR: UInt8 = 13

    private let TELOPT_BINARY: UInt8 = 0
    private let TELOPT_ECHO: UInt8 = 1
    private let TELOPT_SGA: UInt8 = 3
    private let TELOPT_TTYPE: UInt8 = 24
    private let TELOPT_NAWS: UInt8 = 31

    private let TELQUAL_IS: UInt8 = 0
    private let TELQUAL_SEND: UInt8 = 1

    private struct ReceiveResult: Sendable {
        let data: Data?
        let isComplete: Bool
        let error: NWError?
    }

    deinit {
        waitingTimeoutTask?.cancel()
        readTask?.cancel()
        if let conn = connection {
            conn.stateUpdateHandler = nil
            conn.cancel()
        }
    }

    private func resetParserState() {
        state = .topLevel
        synch = false
        sbOption = 0
        sbBuffer.removeAll(keepingCapacity: false)
        sbOverflowed = false
        localOptionStates.removeAll()
        remoteOptionStates.removeAll()
    }

    private func teardownActiveSession(notifyTerminal: Bool) {
        sessionGeneration &+= 1
        isProcessing = false

        waitingTimeoutTask?.cancel()
        waitingTimeoutTask = nil

        readTask?.cancel()
        readTask = nil

        if let conn = connection {
            conn.stateUpdateHandler = nil
            conn.cancel()
        }
        connection = nil
        resetParserState()
        connected = false

        if notifyTerminal {
            terminal?.closeConnection()
        }
    }

    @objc public override func close() {
        telnetLogger.debug("Closing Telnet connection")
        teardownActiveSession(notifyTerminal: true)
    }

    @objc public override func reconnect() {
        guard !hostName.isEmpty, port > 0, port <= 65535 else { return }
        let savedHost = hostName
        let savedPort = UInt32(port)
        close()
        _ = connect(toAddress: savedHost, port: savedPort)
    }

    static func parseTelnetAddress(_ addr: String) -> (host: String, port: UInt32)? {
        var clean = addr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }

        // Reject ASCII/C1 control characters (including embedded CR/LF/NUL/BEL/DEL)
        guard clean.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value < 0x7F }) else {
            return nil
        }

        if clean.lowercased().hasPrefix("telnet://") {
            clean = String(clean.dropFirst(9))
        } else if clean.lowercased().hasPrefix("bbs://") {
            clean = String(clean.dropFirst(6))
        }

        // Reject query/fragment components
        guard !clean.contains("?"), !clean.contains("#") else { return nil }

        if let slashIdx = clean.firstIndex(of: "/") {
            clean = String(clean[..<slashIdx])
        }
        guard !clean.isEmpty else { return nil }

        if clean.hasPrefix("[") {
            guard let closeIdx = clean.firstIndex(of: "]") else { return nil }
            let host = String(clean[clean.index(after: clean.startIndex)..<closeIdx])
            guard !host.isEmpty, !host.contains(" "), YLSSH.isValidIPv6Address(host) else { return nil }
            let remainder = clean[clean.index(after: closeIdx)...].trimmingCharacters(in: .whitespaces)
            if remainder.isEmpty {
                return (host, 23)
            } else if remainder.hasPrefix(":") {
                let portStr = String(remainder.dropFirst())
                if portStr.isEmpty { return (host, 23) }
                guard let p = UInt16(portStr), p > 0 else { return nil }
                return (host, UInt32(p))
            } else if let p = UInt16(remainder), p > 0 {
                return (host, UInt32(p))
            }
            return nil
        }

        if clean.contains(" ") {
            let spaceParts = clean.split(separator: " ", omittingEmptySubsequences: true)
            guard spaceParts.count == 2 else { return nil }
            let host = String(spaceParts[0])
            guard !host.isEmpty, YLSSH.isValidSSHHost(host), let p = UInt16(spaceParts[1]), p > 0 else { return nil }
            return (host, UInt32(p))
        }

        let colonParts = clean.components(separatedBy: ":")
        if colonParts.count == 1 {
            guard YLSSH.isValidHostname(clean) else { return nil }
            return (clean, 23)
        } else if colonParts.count == 2 {
            let host = colonParts[0]
            guard !host.isEmpty, YLSSH.isValidHostname(host) else { return nil }
            if colonParts[1].isEmpty {
                return (host, 23)
            }
            guard let p = UInt16(colonParts[1]), p > 0 else { return nil }
            return (host, UInt32(p))
        } else {
            // Unbracketed IPv6 address (e.g. 2001:db8::1)
            guard YLSSH.isValidIPv6Address(clean) else { return nil }
            return (clean, 23)
        }
    }

    @objc(connectToAddress:)
    public override func connect(toAddress addr: String) -> Bool {
        guard let parsed = Self.parseTelnetAddress(addr) else {
            telnetLogger.warning("Rejected invalid Telnet address: \(addr, privacy: .private)")
            return false
        }
        return connect(toAddress: parsed.host, port: parsed.port)
    }

    @objc(connectToAddress:port:)
    public override func connect(toAddress addr: String, port: UInt32) -> Bool {
        telnetLogger.info("Connecting Telnet host: \(addr, privacy: .private) port: \(port, privacy: .public)")
        let trimmedHost = addr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty,
              trimmedHost.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F }),
              YLSSH.isValidSSHHost(trimmedHost),
              let validPort = UInt16(exactly: port),
              validPort > 0,
              let nwPort = NWEndpoint.Port(rawValue: validPort) else {
            isProcessing = false
            return false
        }

        teardownActiveSession(notifyTerminal: false)
        let generation = sessionGeneration

        isProcessing = true
        let displayHost = trimmedHost.contains(":") ? "[\(trimmedHost)]" : trimmedHost
        if validPort == 23 {
            connectionAddress = displayHost
        } else {
            connectionAddress = "\(displayHost):\(validPort)"
        }
        self.port = Int(validPort)
        self.hostName = trimmedHost

        self.terminal?.clearAll()

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 60
        tcpOptions.keepaliveInterval = 15
        tcpOptions.keepaliveCount = 4
        tcpOptions.connectionTimeout = 15

        let parameters = NWParameters(tls: nil, tcp: tcpOptions)
        let nwHost = NWEndpoint.Host(trimmedHost)
        let conn = NWConnection(host: nwHost, port: nwPort, using: parameters)
        self.connection = conn

        conn.stateUpdateHandler = { [weak self, weak conn] state in
            switch state {
            case .ready:
                telnetLogger.info("NWConnection ready")
                Task { @MainActor [weak self, weak conn] in
                    guard let self, let conn,
                          self.sessionGeneration == generation,
                          self.connection === conn else { return }
                    self.waitingTimeoutTask?.cancel()
                    self.waitingTimeoutTask = nil
                    self.connected = true
                    self.isProcessing = false
                    self.terminal?.startConnection()
                    self.startReceiveLoop(for: conn, generation: generation)
                }
            case .failed(let error):
                telnetLogger.error("NWConnection failed: \(error.localizedDescription, privacy: .public)")
                Task { @MainActor [weak self, weak conn] in
                    guard let self, let conn,
                          self.sessionGeneration == generation,
                          self.connection === conn else { return }
                    self.close()
                }
            case .cancelled:
                telnetLogger.debug("NWConnection cancelled")
                Task { @MainActor [weak self, weak conn] in
                    guard let self, let conn,
                          self.sessionGeneration == generation,
                          self.connection === conn else { return }
                    self.close()
                }
            case .waiting(let error):
                telnetLogger.warning("NWConnection waiting: \(error.localizedDescription, privacy: .public)")
                Task { @MainActor [weak self, weak conn] in
                    guard let self, let conn,
                          self.sessionGeneration == generation,
                          self.connection === conn else { return }
                    self.scheduleWaitingTimeout(for: conn, generation: generation)
                }
            default:
                break
            }
        }

        conn.start(queue: queue)
        return true
    }

    private func scheduleWaitingTimeout(for conn: NWConnection, generation: UInt64) {
        guard waitingTimeoutTask == nil else { return }
        waitingTimeoutTask = Task { [weak self, weak conn] in
            try? await Task.sleep(for: Self.waitingTimeoutDuration)
            guard let self, let conn,
                  !Task.isCancelled,
                  self.sessionGeneration == generation,
                  self.connection === conn,
                  !self.connected else { return }
            telnetLogger.warning("NWConnection timed out while waiting; closing")
            self.close()
        }
    }

    private nonisolated static func receiveOnce(from conn: NWConnection) async -> ReceiveResult {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, isComplete, error in
                    continuation.resume(returning: ReceiveResult(data: data, isComplete: isComplete, error: error))
                }
            }
        } onCancel: {
            conn.cancel()
        }
    }

    private func startReceiveLoop(for conn: NWConnection, generation: UInt64) {
        readTask?.cancel()
        readTask = Task { [weak self] in
            while !Task.isCancelled {
                let result = await Self.receiveOnce(from: conn)
                guard let self,
                      !Task.isCancelled,
                      self.sessionGeneration == generation,
                      self.connection === conn else { return }

                if let data = result.data, !data.isEmpty {
                    data.withUnsafeBytes { rawBuffer in
                        if let baseAddress = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                            self.receiveBytes(baseAddress, length: rawBuffer.count)
                        }
                    }
                }

                if result.isComplete || result.error != nil {
                    break
                }
            }

            guard let self,
                  !Task.isCancelled,
                  self.sessionGeneration == generation,
                  self.connection === conn else { return }
            self.close()
        }
    }

    private func sendProtocolData(_ data: Data) {
        isSendingProtocolData = true
        defer { isSendingProtocolData = false }
        sendData(data)
    }

    private func sendCommand(_ command: UInt8, option: UInt8) {
        sendProtocolData(Data([IAC, command, option]))
    }

    private func isSupportedRemoteOption(_ option: UInt8) -> Bool {
        option == TELOPT_ECHO || option == TELOPT_SGA || option == TELOPT_BINARY
    }

    private func isSupportedLocalOption(_ option: UInt8) -> Bool {
        option == TELOPT_TTYPE || option == TELOPT_NAWS || option == TELOPT_BINARY
    }

    internal static func buildNAWSPayload(columns: Int32, rows: Int32) -> [UInt8] {
        let cols = UInt16(clamping: max(1, columns))
        let rowsU16 = UInt16(clamping: max(1, rows))
        let rawDimensions: [UInt8] = [
            UInt8((cols >> 8) & 0xFF),
            UInt8(cols & 0xFF),
            UInt8((rowsU16 >> 8) & 0xFF),
            UInt8(rowsU16 & 0xFF)
        ]

        var payload: [UInt8] = [255, 250, 31] // IAC SB TELOPT_NAWS
        payload.reserveCapacity(11)
        for byte in rawDimensions {
            payload.append(byte)
            if byte == 255 {
                // RFC 1073 / RFC 854: double literal 0xFF inside subnegotiation payload
                payload.append(255)
            }
        }
        payload.append(255) // IAC
        payload.append(240) // SE
        return payload
    }

    private func sendNAWS() {
        let config = YLLGlobalConfig.sharedInstance()
        let payload = Self.buildNAWSPayload(columns: config.column, rows: config.row)
        sendProtocolData(Data(payload))
    }

    private func handleIncomingWill(_ option: UInt8) {
        let current = remoteOptionStates[option] ?? .no
        switch current {
        case .no:
            if isSupportedRemoteOption(option) {
                remoteOptionStates[option] = .yes
                sendCommand(DO, option: option)
            } else {
                sendCommand(DONT, option: option)
            }
        case .yes:
            break
        case .wantNoEmpty:
            remoteOptionStates[option] = .no
        case .wantNoOpposite:
            remoteOptionStates[option] = .yes
        case .wantYesEmpty:
            remoteOptionStates[option] = .yes
        case .wantYesOpposite:
            remoteOptionStates[option] = .wantNoEmpty
            sendCommand(DONT, option: option)
        }
    }

    private func handleIncomingWont(_ option: UInt8) {
        let current = remoteOptionStates[option] ?? .no
        switch current {
        case .no:
            break
        case .yes:
            remoteOptionStates[option] = .no
            sendCommand(DONT, option: option)
        case .wantNoEmpty:
            remoteOptionStates[option] = .no
        case .wantNoOpposite:
            remoteOptionStates[option] = .wantYesEmpty
            sendCommand(DO, option: option)
        case .wantYesEmpty, .wantYesOpposite:
            remoteOptionStates[option] = .no
        }
    }

    private func handleIncomingDo(_ option: UInt8) {
        let current = localOptionStates[option] ?? .no
        switch current {
        case .no:
            if isSupportedLocalOption(option) {
                localOptionStates[option] = .yes
                sendCommand(WILL, option: option)
                if option == TELOPT_NAWS {
                    sendNAWS()
                }
            } else {
                sendCommand(WONT, option: option)
            }
        case .yes:
            break
        case .wantNoEmpty:
            localOptionStates[option] = .no
        case .wantNoOpposite:
            localOptionStates[option] = .yes
        case .wantYesEmpty:
            localOptionStates[option] = .yes
            if option == TELOPT_NAWS {
                sendNAWS()
            }
        case .wantYesOpposite:
            localOptionStates[option] = .wantNoEmpty
            sendCommand(WONT, option: option)
        }
    }

    private func handleIncomingDont(_ option: UInt8) {
        let current = localOptionStates[option] ?? .no
        switch current {
        case .no:
            break
        case .yes:
            localOptionStates[option] = .no
            sendCommand(WONT, option: option)
        case .wantNoEmpty:
            localOptionStates[option] = .no
        case .wantNoOpposite:
            localOptionStates[option] = .wantYesEmpty
            sendCommand(WILL, option: option)
        case .wantYesEmpty, .wantYesOpposite:
            localOptionStates[option] = .no
        }
    }

    private func appendSubnegotiationByte(_ byte: UInt8) {
        if sbBuffer.count < Self.maxSubnegotiationLength {
            sbBuffer.append(byte)
        } else {
            sbOverflowed = true
        }
    }

    @objc(receiveBytes:length:)
    public override func receiveBytes(_ bytes: UnsafePointer<UInt8>, length: Int) {
        reusableReadBuffer.removeAll(keepingCapacity: true)
        reusableReadBuffer.reserveCapacity(length)

        for i in 0..<length {
            let c = bytes[i]
            switch state {
            case .topLevel, .seenCR:
                if c == NUL && state == .seenCR {
                    state = .topLevel
                } else if c == IAC {
                    state = .seenIAC
                } else {
                    if !synch {
                        reusableReadBuffer.append(c)
                    } else if c == DM {
                        synch = false
                    }

                    if c == CR {
                        state = .seenCR
                    } else {
                        state = .topLevel
                    }
                }

            case .seenIAC:
                if c == IAC {
                    // RFC 854: escaped literal 0xFF data byte
                    if !synch {
                        reusableReadBuffer.append(IAC)
                    }
                    state = .topLevel
                } else if c == DO {
                    state = .seenDO
                } else if c == DONT {
                    state = .seenDONT
                } else if c == WILL {
                    state = .seenWILL
                } else if c == WONT {
                    state = .seenWONT
                } else if c == SB {
                    state = .seenSB
                } else if c == DM {
                    synch = false
                    state = .topLevel
                } else {
                    state = .topLevel
                }

            case .seenWILL:
                handleIncomingWill(c)
                state = .topLevel

            case .seenWONT:
                handleIncomingWont(c)
                state = .topLevel

            case .seenDO:
                handleIncomingDo(c)
                state = .topLevel

            case .seenDONT:
                handleIncomingDont(c)
                state = .topLevel

            case .seenSB:
                sbOption = c
                sbBuffer.removeAll(keepingCapacity: true)
                sbOverflowed = false
                state = .subnegotiation

            case .subnegotiation:
                if c == IAC {
                    state = .subnegotiationIAC
                } else {
                    appendSubnegotiationByte(c)
                }

            case .subnegotiationIAC:
                if c == SE {
                    if !sbOverflowed && sbOption == TELOPT_TTYPE && sbBuffer.count == 1 && sbBuffer[0] == TELQUAL_SEND {
                        let b: [UInt8] = [
                            IAC, SB, TELOPT_TTYPE, TELQUAL_IS,
                            UInt8(ascii: "v"), UInt8(ascii: "t"), UInt8(ascii: "1"), UInt8(ascii: "0"), UInt8(ascii: "0"),
                            IAC, SE
                        ]
                        sendProtocolData(Data(b))
                    }
                    state = .topLevel
                    sbBuffer.removeAll(keepingCapacity: true)
                    sbOverflowed = false
                } else if c == IAC {
                    appendSubnegotiationByte(IAC)
                    state = .subnegotiation
                } else {
                    appendSubnegotiationByte(c)
                    state = .subnegotiation
                }
            }
        }

        if !reusableReadBuffer.isEmpty {
            onDecodedBytes?(reusableReadBuffer)
            reusableReadBuffer.withUnsafeBufferPointer { bufferPtr in
                if let baseAddress = bufferPtr.baseAddress {
                    self.terminal?.feedBytes(baseAddress, length: Int32(reusableReadBuffer.count), connection: self)
                }
            }
        }
    }

    @objc(sendBytes:length:)
    public override func sendBytes(_ msg: UnsafePointer<UInt8>, length: Int) {
        guard length > 0 else { return }
        let data = Data(bytes: msg, count: length)
        sendData(data)
    }

    @objc(sendData:)
    public override func sendData(_ msg: Data) {
        guard !msg.isEmpty else { return }
        if !isSendingProtocolData {
            recordOutboundActivity()
        }
        guard let conn = connection else { return }
        let generation = sessionGeneration
        conn.send(content: msg, completion: .contentProcessed { [weak self, weak conn] error in
            if let error {
                telnetLogger.error("NWConnection send error: \(error.localizedDescription, privacy: .public)")
                Task { @MainActor [weak self, weak conn] in
                    guard let self, let conn,
                          self.sessionGeneration == generation,
                          self.connection === conn else { return }
                    self.close()
                }
            }
        })
    }
}
