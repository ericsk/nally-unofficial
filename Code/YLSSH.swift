import Cocoa
import Darwin
import OSLog

private let sshLogger = Logger(subsystem: "org.yllan.Nally", category: "SSH")

internal final class SSHChildProcess: Sendable {
    let pid: pid_t

    private struct State: Sendable {
        var hasExited: Bool = false
        var escalationTask: Task<Void, Never>?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private static let reaperQueue = DispatchQueue(label: "org.yllan.nally.ssh.reaper", qos: .utility)

    init(pid: pid_t, onExit: (@Sendable () -> Void)? = nil) {
        self.pid = pid

        let exitSource = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: Self.reaperQueue)
        exitSource.setEventHandler {
            self.reapIfExited(source: exitSource, onExit: onExit)
        }
        exitSource.resume()

        // Handle case where child exited before exitSource was resumed
        Self.reaperQueue.async {
            self.reapIfExited(source: exitSource, onExit: onExit)
        }
    }

    private func reapIfExited(source: DispatchSourceProcess, onExit: (@Sendable () -> Void)?) {
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        if result > 0 || (result < 0 && errno == ECHILD) {
            let (newlyExited, pendingEscalation) = state.withLock { s -> (Bool, Task<Void, Never>?) in
                guard !s.hasExited else { return (false, nil) }
                s.hasExited = true
                let task = s.escalationTask
                s.escalationTask = nil
                return (true, task)
            }
            pendingEscalation?.cancel()
            source.cancel()
            if newlyExited {
                onExit?()
            }
        }
    }

    var isRunning: Bool {
        state.withLock { !$0.hasExited }
    }

    func terminateWithEscalation(gracePeriod: Duration = .seconds(2)) {
        let alreadyExited = state.withLock { $0.hasExited }
        guard !alreadyExited else { return }

        // Signal the child's session process group (created by POSIX_SPAWN_SETSID), falling back to pid
        if kill(-pid, SIGTERM) != 0 && errno == ESRCH {
            _ = kill(pid, SIGTERM)
        }

        let childPid = pid
        let escalation = Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(for: gracePeriod)
            guard !Task.isCancelled else { return }
            if let self {
                let stillRunning = self.state.withLock { !$0.hasExited }
                guard stillRunning else { return }
            }
            var status: Int32 = 0
            let reaped = waitpid(childPid, &status, WNOHANG)
            if reaped == 0 {
                if kill(-childPid, SIGKILL) != 0 && errno == ESRCH {
                    _ = kill(childPid, SIGKILL)
                }
            }
        }

        let previousTask: Task<Void, Never>? = state.withLock { s in
            if s.hasExited {
                return escalation
            }
            let old = s.escalationTask
            s.escalationTask = escalation
            return old
        }
        previousTask?.cancel()
    }
}

private final class PTYReadController: Sendable {
    private let readQueue = DispatchQueue(label: "org.yllan.nally.ssh.read", qos: .userInitiated)
    private let lowWaterMark: Int

    private struct State: Sendable {
        var pendingChunks: Int = 0
        var isSuspended: Bool = false
        var isCancelled: Bool = false
        var isCleanedUp: Bool = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let readSource: DispatchSourceRead

    init(
        fd: Int32,
        packetMode: Bool,
        highWaterMark: Int = 32,
        lowWaterMark: Int = 8,
        continuation: AsyncStream<Data>.Continuation
    ) {
        self.lowWaterMark = lowWaterMark
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: readQueue)
        self.readSource = source

        let bufferCapacity = 4096
        let stateLock = self.state
        let hwm = highWaterMark

        source.setEventHandler {
            withUnsafeTemporaryAllocation(of: UInt8.self, capacity: bufferCapacity) { buffer in
                guard let baseAddress = buffer.baseAddress else { return }
                let readRes = Darwin.read(fd, baseAddress, bufferCapacity)
                if readRes > 0 {
                    let data: Data?
                    if packetMode {
                        if readRes > 1 && baseAddress[0] == 0 { // TIOCPKT_DATA
                            data = Data(bytes: baseAddress.advanced(by: 1), count: readRes - 1)
                        } else {
                            data = nil
                        }
                    } else {
                        data = Data(bytes: baseAddress, count: readRes)
                    }

                    if let data {
                        continuation.yield(data)
                        let shouldSuspend = stateLock.withLock { s -> Bool in
                            s.pendingChunks += 1
                            if s.pendingChunks >= hwm && !s.isSuspended && !s.isCancelled {
                                s.isSuspended = true
                                return true
                            }
                            return false
                        }
                        if shouldSuspend {
                            source.suspend()
                        }
                    }
                } else if readRes == 0 {
                    let shouldCancel = stateLock.withLock { s -> Bool in
                        guard !s.isCancelled else { return false }
                        s.isCancelled = true
                        return true
                    }
                    if shouldCancel {
                        source.cancel()
                    }
                } else {
                    let err = errno
                    if err != EAGAIN && err != EWOULDBLOCK && err != EINTR {
                        let shouldCancel = stateLock.withLock { s -> Bool in
                            guard !s.isCancelled else { return false }
                            s.isCancelled = true
                            return true
                        }
                        if shouldCancel {
                            source.cancel()
                        }
                    }
                }
            }
        }

        source.setCancelHandler {
            let shouldClose = stateLock.withLock { s -> Bool in
                guard !s.isCleanedUp else { return false }
                s.isCleanedUp = true
                return true
            }
            if shouldClose {
                Darwin.close(fd)
            }
            continuation.finish()
        }

        source.resume()
    }

    func didConsumeChunk() {
        let lwm = lowWaterMark
        let stateLock = state
        let source = readSource
        readQueue.async {
            let shouldResume = stateLock.withLock { s -> Bool in
                s.pendingChunks = max(0, s.pendingChunks - 1)
                if s.isSuspended && !s.isCancelled && s.pendingChunks <= lwm {
                    s.isSuspended = false
                    return true
                }
                return false
            }
            if shouldResume {
                source.resume()
            }
        }
    }

    func cancel() {
        let stateLock = state
        let source = readSource
        readQueue.async {
            let (shouldCancel, shouldResume) = stateLock.withLock { s -> (Bool, Bool) in
                guard !s.isCancelled else { return (false, false) }
                s.isCancelled = true
                let wasSuspended = s.isSuspended
                s.isSuspended = false
                return (true, wasSuspended)
            }
            if shouldCancel {
                source.cancel()
                if shouldResume {
                    source.resume()
                }
            }
        }
    }
}

internal actor SSHWriteChannel {
    private nonisolated let inputContinuation: AsyncStream<Data>.Continuation
    private nonisolated let closedFlag = OSAllocatedUnfairLock(initialState: false)
    private static let writeSourceQueue = DispatchQueue(label: "org.yllan.nally.ssh.write", qos: .userInitiated)

    private var fd: Int32
    private var isClosed: Bool = false
    private var activeWriteSource: DispatchSourceWrite?
    private var drainTask: Task<Void, Never>?

    init(fd: Int32, onError: @escaping @Sendable (SSHWriteChannel) -> Void) {
        self.fd = fd
        let (stream, continuation) = AsyncStream.makeStream(of: Data.self)
        self.inputContinuation = continuation
        Task {
            await self.startDrain(stream: stream, onError: onError)
        }
    }

    deinit {
        inputContinuation.finish()
        activeWriteSource?.cancel()
        if fd >= 0 {
            Darwin.close(fd)
        }
    }

    nonisolated func enqueue(_ data: Data) {
        guard !data.isEmpty else { return }
        let alreadyClosed = closedFlag.withLock { $0 }
        guard !alreadyClosed else { return }
        inputContinuation.yield(data)
    }

    nonisolated func requestClose() {
        closedFlag.withLock { $0 = true }
        inputContinuation.finish()
        Task {
            await self.close()
        }
    }

    private func startDrain(stream: AsyncStream<Data>, onError: @escaping @Sendable (SSHWriteChannel) -> Void) {
        guard !isClosed else {
            if fd >= 0 {
                Darwin.close(fd)
                fd = -1
            }
            return
        }
        drainTask = Task { [weak self] in
            for await data in stream {
                guard let self, !Task.isCancelled else { break }
                let ok = await self.writeAll(data)
                if !ok {
                    let wasExplicitlyClosed = self.closedFlag.withLock { $0 }
                    await self.close()
                    if !wasExplicitlyClosed {
                        onError(self)
                    }
                    break
                }
            }
        }
    }

    private func writeAll(_ data: Data) async -> Bool {
        var offset = 0
        let total = data.count

        while offset < total {
            guard !isClosed, fd >= 0, !Task.isCancelled else { return false }

            let currentFd = fd
            let remaining = total - offset
            let written = data.withUnsafeBytes { rawBuffer -> Int in
                guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return -1
                }
                return Darwin.write(currentFd, base.advanced(by: offset), remaining)
            }

            if written > 0 {
                offset += written
            } else if written < 0 {
                let err = errno
                if err == EINTR {
                    continue
                } else if err == EAGAIN || err == EWOULDBLOCK {
                    let ready = await waitUntilWritable()
                    guard ready, !isClosed, fd >= 0 else { return false }
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let pollRes = Darwin.poll(&pfd, 1, 0)
                    if pollRes > 0 && (pfd.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 {
                        sshLogger.error("PTY write poll failure revents=\(pfd.revents, privacy: .public)")
                        return false
                    }
                } else {
                    sshLogger.error("PTY write error errno=\(err, privacy: .public)")
                    return false
                }
            } else {
                sshLogger.error("PTY write returned 0 bytes")
                return false
            }
        }
        return true
    }

    private func waitUntilWritable() async -> Bool {
        guard !isClosed, fd >= 0 else { return false }
        let currentFd = fd
        let writable = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let source = DispatchSource.makeWriteSource(fileDescriptor: currentFd, queue: Self.writeSourceQueue)
            let becameWritable = OSAllocatedUnfairLock(initialState: false)

            source.setEventHandler {
                becameWritable.withLock { $0 = true }
                source.cancel()
            }

            source.setCancelHandler {
                let ok = becameWritable.withLock { $0 }
                continuation.resume(returning: ok)
            }

            self.activeWriteSource = source
            source.resume()
        }

        self.activeWriteSource = nil
        if isClosed && fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
        return writable && !isClosed
    }

    func updateWindowSize(columns: UInt16, rows: UInt16) {
        guard !isClosed, fd >= 0, columns > 0, rows > 0 else { return }
        var size = winsize()
        size.ws_col = columns
        size.ws_row = rows
        size.ws_xpixel = 0
        size.ws_ypixel = 0
        _ = ioctl(fd, TIOCSWINSZ, &size)
    }

    func close() {
        closedFlag.withLock { $0 = true }
        isClosed = true
        inputContinuation.finish()
        drainTask?.cancel()
        drainTask = nil

        if let source = activeWriteSource {
            activeWriteSource = nil
            source.cancel()
        } else if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
    }
}

@objc(YLSSH)
public class YLSSH: YLConnection {
    private var childProcess: SSHChildProcess?
    private var writeChannel: SSHWriteChannel?
    private var readController: PTYReadController?
    private var loginAsBBS: Bool = false
    private var usePacketMode: Bool = true
    private var ioTask: Task<Void, Never>?
    private var sessionGeneration: UInt64 = 0

    deinit {
        ioTask?.cancel()
        readController?.cancel()
        childProcess?.terminateWithEscalation()
        writeChannel?.requestClose()
    }

    private func teardownActiveSession(notifyTerminal: Bool) {
        sessionGeneration &+= 1
        isProcessing = false

        if let task = ioTask {
            task.cancel()
            ioTask = nil
        }

        if let reader = readController {
            readController = nil
            reader.cancel()
        }

        if let proc = childProcess {
            childProcess = nil
            proc.terminateWithEscalation()
        }

        if let channel = writeChannel {
            writeChannel = nil
            channel.requestClose()
        }

        connected = false
        if notifyTerminal {
            terminal?.closeConnection()
        }
    }

    @objc public override func close() {
        sshLogger.debug("Closing SSH session")
        teardownActiveSession(notifyTerminal: true)
    }

    @objc public override func reconnect() {
        let savedAddress = connectionAddress
        close()
        if let address = savedAddress, !address.isEmpty {
            _ = connect(toAddress: address)
        }
    }

    // MARK: - Address Validation & Security

    internal static func isValidSSHUsername(_ user: String) -> Bool {
        guard !user.isEmpty, user.count <= 128, !user.hasPrefix("-") else { return false }
        return user.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x41 && v <= 0x5A) // A-Z
                || (v >= 0x61 && v <= 0x7A) // a-z
                || (v >= 0x30 && v <= 0x39) // 0-9
                || v == 0x2E // .
                || v == 0x5F // _
                || v == 0x2D // -
        }
    }

    internal static func isValidIPv6Address(_ host: String) -> Bool {
        guard !host.isEmpty, host.contains(":") else { return false }
        let allowedChars = host.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x30 && v <= 0x39) // 0-9
                || (v >= 0x41 && v <= 0x46) // A-F
                || (v >= 0x61 && v <= 0x66) // a-f
                || v == 0x3A // :
                || v == 0x2E // . (IPv4-mapped)
        }
        guard allowedChars else { return false }
        var addr = in6_addr()
        return host.withCString { cStr in
            inet_pton(AF_INET6, cStr, &addr) == 1
        }
    }

    internal static func isValidHostname(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253 else { return false }
        guard !host.hasPrefix("-"), !host.hasSuffix("-"), !host.hasPrefix(".") else { return false }

        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty else { return false }

        for (index, label) in labels.enumerated() {
            // Allow single trailing dot for FQDN only if there is at least one preceding label
            if label.isEmpty {
                if index == labels.count - 1 && labels.count > 1 {
                    continue
                }
                return false
            }
            guard label.count <= 63 else { return false }
            guard !label.hasPrefix("-"), !label.hasSuffix("-") else { return false }
            let validScalars = label.unicodeScalars.allSatisfy { scalar in
                let v = scalar.value
                return (v >= 0x41 && v <= 0x5A) // A-Z
                    || (v >= 0x61 && v <= 0x7A) // a-z
                    || (v >= 0x30 && v <= 0x39) // 0-9
                    || v == 0x2D // -
            }
            guard validScalars else { return false }
        }
        return true
    }

    internal static func isValidSSHHost(_ host: String) -> Bool {
        return isValidHostname(host) || isValidIPv6Address(host)
    }

    static func parseSSHAddress(_ addr: String) -> (target: String, port: UInt32, loginAsBBS: Bool)? {
        var cleanAddr = addr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanAddr.isEmpty else { return nil }

        if cleanAddr.lowercased().hasPrefix("ssh://") {
            cleanAddr = String(cleanAddr.dropFirst(6))
        }

        // Reject query strings, fragments, whitespace, and control characters before stripping trailing slash
        guard !cleanAddr.contains("?"), !cleanAddr.contains("#") else { return nil }
        guard cleanAddr.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F }) else {
            return nil
        }

        if let slashIdx = cleanAddr.firstIndex(of: "/") {
            let pathRemainder = cleanAddr[cleanAddr.index(after: slashIdx)...]
            // Allow only an optional empty trailing slash (e.g. "ssh://bbs@ptt.cc/")
            guard pathRemainder.isEmpty else { return nil }
            cleanAddr = String(cleanAddr[..<slashIdx])
        }
        guard !cleanAddr.isEmpty, !cleanAddr.hasPrefix("-") else { return nil }

        let userPart: String?
        let hostPortPart: Substring
        if let atIdx = cleanAddr.lastIndex(of: "@") {
            let u = String(cleanAddr[..<atIdx])
            guard isValidSSHUsername(u) else { return nil }
            userPart = u
            hostPortPart = cleanAddr[cleanAddr.index(after: atIdx)...]
        } else {
            userPart = nil
            hostPortPart = cleanAddr[...]
        }

        let host: String
        let port: UInt32

        if hostPortPart.hasPrefix("[") {
            guard let closeIdx = hostPortPart.firstIndex(of: "]") else { return nil }
            host = String(hostPortPart[hostPortPart.index(after: hostPortPart.startIndex)..<closeIdx])
            guard isValidIPv6Address(host) else { return nil }
            let remainder = hostPortPart[hostPortPart.index(after: closeIdx)...]
            if remainder.isEmpty {
                port = 22
            } else if remainder.hasPrefix(":") {
                let portStr = String(remainder.dropFirst())
                if portStr.isEmpty {
                    port = 22
                } else {
                    guard let p = UInt16(portStr), p > 0 else { return nil }
                    port = UInt32(p)
                }
            } else {
                return nil
            }
        } else {
            let parts = hostPortPart.components(separatedBy: ":")
            if parts.count == 1 {
                host = parts[0]
                guard isValidHostname(host) else { return nil }
                port = 22
            } else if parts.count == 2 {
                host = parts[0]
                guard isValidHostname(host) else { return nil }
                if parts[1].isEmpty {
                    port = 22
                } else {
                    guard let p = UInt16(parts[1]), p > 0 else { return nil }
                    port = UInt32(p)
                }
            } else {
                // Unbracketed IPv6 address
                host = String(hostPortPart)
                guard isValidIPv6Address(host) else { return nil }
                port = 22
            }
        }

        let target = userPart != nil ? "\(userPart!)@\(host)" : host
        guard !target.hasPrefix("-") else { return nil }

        let lowerUser = userPart?.lowercased() ?? ""
        let isBBS = (lowerUser == "bbs" || lowerUser == "bbsu")
        return (target, port, isBBS)
    }

    static func sshArguments(target: String, port: UInt32, loginAsBBS: Bool) -> [String] {
        let portStr = String(port)
        return ["-e", "none", "-x", "-a", "-o", "ClearAllForwardings=yes", "-p", portStr, "--", target]
    }

    internal static func sanitizedEnvironment(
        from sourceEnv: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var env: [String: String] = [
            "TERM": "vt102"
        ]
        if let path = sourceEnv["PATH"], !path.isEmpty {
            env["PATH"] = path
        } else {
            env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        }
        if let home = sourceEnv["HOME"], !home.isEmpty {
            env["HOME"] = home
        }
        if let lang = sourceEnv["LANG"], !lang.isEmpty {
            env["LANG"] = lang
        }
        return env
    }

    private static func isValidSSHTarget(_ target: String) -> Bool {
        guard !target.isEmpty, !target.hasPrefix("-") else { return false }
        if let atIdx = target.lastIndex(of: "@") {
            let user = String(target[..<atIdx])
            let host = String(target[target.index(after: atIdx)...])
            return isValidSSHUsername(user) && isValidSSHHost(host)
        } else {
            return isValidSSHHost(target)
        }
    }

    // MARK: - PTY & Process Spawning

    internal struct SpawnedPTYProcess {
        let masterFd: Int32
        let writeFd: Int32
        let childProcess: SSHChildProcess
        let usePacketMode: Bool
    }

    internal static func spawnWithPTY(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        columns: UInt16,
        rows: UInt16,
        enablePacketMode: Bool = true
    ) -> SpawnedPTYProcess? {
        // 1. Open master PTY with FD_CLOEXEC
        let fd = posix_openpt(O_RDWR | O_NOCTTY)
        guard fd >= 0 else {
            sshLogger.error("posix_openpt failed errno=\(errno, privacy: .public)")
            return nil
        }

        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else {
            sshLogger.error("Failed to set FD_CLOEXEC on master PTY errno=\(errno, privacy: .public)")
            Darwin.close(fd)
            return nil
        }

        guard grantpt(fd) == 0 else {
            sshLogger.error("grantpt failed errno=\(errno, privacy: .public)")
            Darwin.close(fd)
            return nil
        }

        guard unlockpt(fd) == 0 else {
            sshLogger.error("unlockpt failed errno=\(errno, privacy: .public)")
            Darwin.close(fd)
            return nil
        }

        var slaveNameBuf = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard ptsname_r(fd, &slaveNameBuf, slaveNameBuf.count) == 0 else {
            sshLogger.error("ptsname_r failed errno=\(errno, privacy: .public)")
            Darwin.close(fd)
            return nil
        }

        let nulIndex = slaveNameBuf.firstIndex(of: 0) ?? slaveNameBuf.endIndex
        let slavePath = String(decoding: slaveNameBuf[..<nulIndex].map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let slaveFd = Darwin.open(slavePath, O_RDWR | O_NOCTTY | O_CLOEXEC)
        guard slaveFd >= 0 else {
            sshLogger.error("Failed to open slave PTY at \(slavePath, privacy: .private) errno=\(errno, privacy: .public)")
            Darwin.close(fd)
            return nil
        }

        // 2. Configure slave PTY terminal attributes and window size
        var term = termios()
        tcgetattr(slaveFd, &term)

        term.c_iflag = tcflag_t(ICRNL | IXON | IXANY | IMAXBEL | BRKINT)
        term.c_oflag = tcflag_t(OPOST | ONLCR)
        term.c_cflag = tcflag_t(CREAD | CS8 | HUPCL)
        term.c_lflag = tcflag_t(ICANON | ISIG | IEXTEN | ECHO | ECHOE | ECHOK | ECHOKE | ECHOCTL)

        let ctrlKey = { (c: Unicode.Scalar) -> Int32 in
            return Int32(c.value) - Int32(Unicode.Scalar("A").value) + 1
        }
        let vdisableRaw = fpathconf(slaveFd, _PC_VDISABLE)
        let vdisable = vdisableRaw >= 0 ? cc_t(truncatingIfNeeded: vdisableRaw) : cc_t(0xFF)

        withUnsafeMutableBytes(of: &term.c_cc) { bytes in
            guard let cc = bytes.baseAddress?.assumingMemoryBound(to: cc_t.self) else { return }
            cc[Int(VEOF)] = cc_t(ctrlKey("D"))
            cc[Int(VEOL)] = vdisable
            cc[Int(VEOL2)] = vdisable
            cc[Int(VERASE)] = 0x7f
            cc[Int(VWERASE)] = cc_t(ctrlKey("W"))
            cc[Int(VKILL)] = cc_t(ctrlKey("U"))
            cc[Int(VREPRINT)] = cc_t(ctrlKey("R"))
            cc[Int(VINTR)] = cc_t(ctrlKey("C"))
            cc[Int(VQUIT)] = 0x1c
            cc[Int(VSUSP)] = cc_t(ctrlKey("Z"))
            cc[Int(VDSUSP)] = cc_t(ctrlKey("Y"))
            cc[Int(VSTART)] = cc_t(ctrlKey("Q"))
            cc[Int(VSTOP)] = cc_t(ctrlKey("S"))
            cc[Int(VLNEXT)] = vdisable
            cc[Int(VDISCARD)] = vdisable
            cc[Int(VMIN)] = 1
            cc[Int(VTIME)] = 0
            cc[Int(VSTATUS)] = vdisable
        }

        term.c_ispeed = speed_t(B38400)
        term.c_ospeed = speed_t(B38400)
        tcsetattr(slaveFd, TCSANOW, &term)

        var size = winsize()
        size.ws_col = max(1, columns)
        size.ws_row = max(1, rows)
        size.ws_xpixel = 0
        size.ws_ypixel = 0
        _ = ioctl(slaveFd, TIOCSWINSZ, &size)

        // 3. Enable Packet Mode on master PTY if requested
        var packetMode = false
        if enablePacketMode {
            var one: Int32 = 1
            let ioctlRet = ioctl(fd, UInt(TIOCPKT), &one)
            packetMode = (ioctlRet >= 0)
        }

        // 4. Duplicate dedicated write FD with F_DUPFD_CLOEXEC
        let dupWriteFd = fcntl(fd, F_DUPFD_CLOEXEC, 0)
        guard dupWriteFd >= 0 else {
            sshLogger.error("F_DUPFD_CLOEXEC failed errno=\(errno, privacy: .public)")
            Darwin.close(slaveFd)
            Darwin.close(fd)
            return nil
        }

        // 5. Spawn child with POSIX_SPAWN_SETSID + POSIX_SPAWN_CLOEXEC_DEFAULT
        // Opening slavePath without O_NOCTTY after setsid() gives the child a proper controlling TTY (/dev/tty).
        var fileActions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&fileActions) == 0 else {
            Darwin.close(slaveFd)
            Darwin.close(dupWriteFd)
            Darwin.close(fd)
            return nil
        }
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        guard posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, slavePath, O_RDWR, 0) == 0,
              posix_spawn_file_actions_adddup2(&fileActions, STDIN_FILENO, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&fileActions, STDIN_FILENO, STDERR_FILENO) == 0 else {
            Darwin.close(slaveFd)
            Darwin.close(dupWriteFd)
            Darwin.close(fd)
            return nil
        }

        var attrs: posix_spawnattr_t?
        guard posix_spawnattr_init(&attrs) == 0 else {
            Darwin.close(slaveFd)
            Darwin.close(dupWriteFd)
            Darwin.close(fd)
            return nil
        }
        defer { posix_spawnattr_destroy(&attrs) }

        let spawnFlags = Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT)
        guard posix_spawnattr_setflags(&attrs, spawnFlags) == 0 else {
            Darwin.close(slaveFd)
            Darwin.close(dupWriteFd)
            Darwin.close(fd)
            return nil
        }

        var argvPtrs: [UnsafeMutablePointer<CChar>?] = ([executablePath] + arguments).map { strdup($0) }
        argvPtrs.append(nil)
        defer {
            for ptr in argvPtrs {
                free(ptr)
            }
        }

        var envpPtrs: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") }
        envpPtrs.append(nil)
        defer {
            for ptr in envpPtrs {
                free(ptr)
            }
        }

        var pid: pid_t = 0
        let spawnResult = posix_spawn(&pid, executablePath, &fileActions, &attrs, &argvPtrs, &envpPtrs)

        // Close slaveFd in parent immediately after spawn
        Darwin.close(slaveFd)

        guard spawnResult == 0, pid > 0 else {
            sshLogger.error("posix_spawn failed status=\(spawnResult, privacy: .public)")
            Darwin.close(dupWriteFd)
            Darwin.close(fd)
            return nil
        }

        // Set non-blocking mode on master PTY open file description (shared by fd and dupWriteFd)
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        return SpawnedPTYProcess(
            masterFd: fd,
            writeFd: dupWriteFd,
            childProcess: SSHChildProcess(pid: pid),
            usePacketMode: packetMode
        )
    }

    // MARK: - Connection Lifecycle

    @objc(connectToAddress:)
    public override func connect(toAddress addr: String) -> Bool {
        guard let parsed = Self.parseSSHAddress(addr) else {
            sshLogger.warning("Rejected invalid or unsafe SSH address: \(addr, privacy: .private)")
            return false
        }
        self.loginAsBBS = parsed.loginAsBBS
        self.connectionAddress = addr.trimmingCharacters(in: .whitespacesAndNewlines)
        return connect(toAddress: parsed.target, port: parsed.port)
    }

    @objc(connectToAddress:port:)
    public override func connect(toAddress addr: String, port: UInt32) -> Bool {
        sshLogger.info("Connecting SSH target: \(addr, privacy: .private) port: \(port, privacy: .public)")
        let trimmedTarget = addr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidSSHTarget(trimmedTarget),
              let validPort = UInt16(exactly: port),
              validPort > 0 else {
            sshLogger.warning("Rejected invalid SSH target or port: \(trimmedTarget, privacy: .private)")
            return false
        }

        // Cleanly tear down any existing active session before creating a new one
        teardownActiveSession(notifyTerminal: false)
        let generation = sessionGeneration

        if (connectionAddress ?? "").isEmpty {
            connectionAddress = validPort == 22 ? "ssh://\(trimmedTarget)" : "ssh://\(trimmedTarget):\(validPort)"
        }

        terminal?.clearAll()

        let config = YLLGlobalConfig.sharedInstance()
        let cols = UInt16(clamping: max(1, config.column))
        let rows = UInt16(clamping: max(1, config.row))
        let args = Self.sshArguments(target: trimmedTarget, port: UInt32(validPort), loginAsBBS: loginAsBBS)
        let env = Self.sanitizedEnvironment()

        guard let spawned = Self.spawnWithPTY(
            executablePath: "/usr/bin/ssh",
            arguments: args,
            environment: env,
            columns: cols,
            rows: rows,
            enablePacketMode: true
        ) else {
            return false
        }

        self.usePacketMode = spawned.usePacketMode
        self.childProcess = spawned.childProcess

        let channel = SSHWriteChannel(fd: spawned.writeFd) { [weak self] failedChannel in
            Task { @MainActor [weak self] in
                guard let self,
                      self.sessionGeneration == generation,
                      self.writeChannel === failedChannel else { return }
                self.close()
            }
        }
        self.writeChannel = channel

        let (dataStream, continuation) = AsyncStream.makeStream(of: Data.self)
        let controller = PTYReadController(
            fd: spawned.masterFd,
            packetMode: spawned.usePacketMode,
            continuation: continuation
        )
        continuation.onTermination = { @Sendable _ in
            controller.cancel()
        }
        self.readController = controller

        ioTask = Task { [weak self] in
            for await data in dataStream {
                guard let self, !Task.isCancelled, self.sessionGeneration == generation else { break }
                self.receiveData(data)
                controller.didConsumeChunk()
            }
            guard let self, !Task.isCancelled, self.sessionGeneration == generation else { return }
            self.close()
        }

        self.connected = true
        self.terminal?.startConnection()
        return true
    }

    public func updateWindowSize(columns: Int32, rows: Int32) {
        guard let channel = writeChannel else { return }
        let cols = UInt16(clamping: max(1, columns))
        let rowsU16 = UInt16(clamping: max(1, rows))
        Task {
            await channel.updateWindowSize(columns: cols, rows: rowsU16)
        }
    }

    @objc private func receiveData(_ data: Data) {
        data.withUnsafeBytes { rawBuffer in
            if let baseAddress = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                self.terminal?.feedBytes(baseAddress, length: Int32(data.count), connection: self)
            }
        }
    }

    @objc(receiveBytes:length:)
    public override func receiveBytes(_ bytes: UnsafePointer<UInt8>, length: Int) {
        terminal?.feedBytes(bytes, length: Int32(length), connection: self)
    }

    @objc(sendBytes:length:)
    public override func sendBytes(_ msg: UnsafePointer<UInt8>, length: Int) {
        guard writeChannel != nil, length > 0 else { return }
        let data = Data(bytes: msg, count: length)
        enqueueWrite(data)
    }

    @objc(sendData:)
    public override func sendData(_ msg: Data) {
        enqueueWrite(msg)
    }

    private func enqueueWrite(_ data: Data) {
        guard let channel = self.writeChannel, !data.isEmpty else { return }
        recordOutboundActivity()
        channel.enqueue(data)
    }
}
