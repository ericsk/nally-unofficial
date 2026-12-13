import Testing
import Foundation
import Darwin
@testable import Nally

@Suite("SSH Security, PTY Controlling TTY & Lifecycle Tests")
@MainActor
struct SSHSecurityTests {

    @Test("SSH Address Parser Rejects Shell Metacharacters, Option Injection, Queries & Fragments")
    func testSSHAddressMetacharacterAndInjectionRejection() {
        let unsafeAddresses = [
            "",
            "   ",
            "ssh://",
            "-oProxyCommand=calc",
            "ssh://-oProxyCommand=calc",
            "ssh://-user@ptt.cc",
            "ssh://bbs@-host.cc",
            "ssh://bbs;id@ptt.cc",
            "ssh://bbs|id@ptt.cc",
            "ssh://bbs$USER@ptt.cc",
            "ssh://bbs`id`@ptt.cc",
            "ssh://bbs(a)@ptt.cc",
            "ssh://bbs'x'@ptt.cc",
            "ssh://bbs\"x\"@ptt.cc",
            "ssh://bbs\\x@ptt.cc",
            "ssh://bbs@ptt.cc;id",
            "ssh://bbs@ptt.cc|cat",
            "ssh://bbs@ptt.cc$(id)",
            "ssh://bbs@ptt.cc`id`",
            "ssh://bbs@ptt.cc?ProxyCommand=id",
            "ssh://bbs@ptt.cc/?ProxyCommand=id",
            "ssh://bbs@ptt.cc#fragment",
            "ssh://bbs@ptt.cc/extra/path",
            "ssh://bbs@ptt.cc:0",
            "ssh://bbs@ptt.cc:65536",
            "ssh://bbs@ptt.cc:abc",
            "ssh://bbs@[::1",
            "ssh://bbs@[not::valid::ipv6::here]",
            "ssh://bbs@[fe80::1%en0]",
            "ssh://bbs@ptt.cc\u{00}",
            "ssh://bbs@ptt.cc\nid",
            "ssh://bbs@ptt..cc",
            "ssh://bbs@ptt.cc-"
        ]

        for addr in unsafeAddresses {
            #expect(YLSSH.parseSSHAddress(addr) == nil, "Expected unsafe SSH address to be rejected: \(addr)")
        }
    }

    @Test("SSH Address Parser Accepts Valid Users, Hostnames, Trailing Slash & IPv6")
    func testSSHAddressValidInputs() {
        let ptt = YLSSH.parseSSHAddress("ssh://bbs@ptt.cc/")
        #expect(ptt?.target == "bbs@ptt.cc")
        #expect(ptt?.port == 22)
        #expect(ptt?.loginAsBBS == true)

        let customUser = YLSSH.parseSSHAddress("ssh://user_1.name-2@sub.example.org:2222")
        #expect(customUser?.target == "user_1.name-2@sub.example.org")
        #expect(customUser?.port == 2222)
        #expect(customUser?.loginAsBBS == false)

        let ipv6Bracketed = YLSSH.parseSSHAddress("ssh://bbsu@[2001:db8::1]:2200")
        #expect(ipv6Bracketed?.target == "bbsu@2001:db8::1")
        #expect(ipv6Bracketed?.port == 2200)
        #expect(ipv6Bracketed?.loginAsBBS == true)

        let ipv6Bare = YLSSH.parseSSHAddress("ssh://::1")
        #expect(ipv6Bare?.target == "::1")
        #expect(ipv6Bare?.port == 22)
        #expect(ipv6Bare?.loginAsBBS == false)
    }

    @Test("SSH Arguments Always Harden Forwarding and Escape Sequences")
    func testSSHArgumentsAlwaysHardened() {
        let bbsArgs = YLSSH.sshArguments(target: "bbs@ptt.cc", port: 22, loginAsBBS: true)
        #expect(bbsArgs == [
            "-e", "none",
            "-x",
            "-a",
            "-o", "ClearAllForwardings=yes",
            "-p", "22",
            "--",
            "bbs@ptt.cc"
        ])

        let nonBBSArgs = YLSSH.sshArguments(target: "alice@example.com", port: 2222, loginAsBBS: false)
        #expect(nonBBSArgs == [
            "-e", "none",
            "-x",
            "-a",
            "-o", "ClearAllForwardings=yes",
            "-p", "2222",
            "--",
            "alice@example.com"
        ])
    }

    @Test("SSH Environment Is Minimally Sanitized")
    func testSanitizedEnvironmentStripsSensitiveVariables() {
        let dirtyEnv: [String: String] = [
            "PATH": "/usr/local/bin:/usr/bin:/bin",
            "HOME": "/Users/tester",
            "LANG": "zh_TW.UTF-8",
            "TERM": "xterm-256color",
            "SSH_AUTH_SOCK": "/tmp/agent.sock",
            "SSH_ASKPASS": "/tmp/evil-askpass",
            "SSH_ASKPASS_REQUIRE": "force",
            "DYLD_INSERT_LIBRARIES": "/tmp/evil.dylib",
            "DYLD_LIBRARY_PATH": "/tmp/evil",
            "AWS_SECRET_ACCESS_KEY": "super-secret"
        ]

        let clean = YLSSH.sanitizedEnvironment(from: dirtyEnv)
        #expect(clean["PATH"] == "/usr/local/bin:/usr/bin:/bin")
        #expect(clean["HOME"] == "/Users/tester")
        #expect(clean["LANG"] == "zh_TW.UTF-8")
        #expect(clean["TERM"] == "vt102")
        #expect(clean["SSH_AUTH_SOCK"] == nil)
        #expect(clean["SSH_ASKPASS"] == nil)
        #expect(clean["SSH_ASKPASS_REQUIRE"] == nil)
        #expect(clean["DYLD_INSERT_LIBRARIES"] == nil)
        #expect(clean["DYLD_LIBRARY_PATH"] == nil)
        #expect(clean["AWS_SECRET_ACCESS_KEY"] == nil)
        #expect(Set(clean.keys) == Set(["PATH", "HOME", "LANG", "TERM"]))

        // Empty PATH falls back to safe system PATH
        let fallback = YLSSH.sanitizedEnvironment(from: [:])
        #expect(fallback["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin")
        #expect(fallback["TERM"] == "vt102")
    }

    @Test("Direct connect(toAddress:port:) Enforces Target and Port Validation")
    func testDirectConnectRejectsUnsafeTarget() {
        let ssh = YLSSH()
        #expect(ssh.connect(toAddress: "-oProxyCommand=calc", port: 22) == false)
        #expect(ssh.connect(toAddress: "bbs@ptt.cc;id", port: 22) == false)
        #expect(ssh.connect(toAddress: "bbs@ptt.cc?q=1", port: 22) == false)
        #expect(ssh.connect(toAddress: "bbs@ptt.cc", port: 0) == false)
        #expect(ssh.connect(toAddress: "bbs@ptt.cc", port: 70000) == false)
        #expect(ssh.connected == false)
    }

    @Test("PTY Spawn Provides Controlling TTY, Prevents FD Leaks & Reaps Child Process")
    func testPTYSpawnControllingTTYAndNoFDLeaks() async throws {
        let script = """
        if [ -r /dev/tty ] && [ -w /dev/tty ]; then
            echo "TTY_OK"
        else
            echo "TTY_FAIL"
        fi
        """

        let spawned = try #require(
            YLSSH.spawnWithPTY(
                executablePath: "/bin/sh",
                arguments: ["-c", script],
                environment: YLSSH.sanitizedEnvironment(),
                columns: 80,
                rows: 24,
                enablePacketMode: false
            )
        )

        // Verify master and write FDs both carry FD_CLOEXEC
        let masterFlags = fcntl(spawned.masterFd, F_GETFD)
        let writeFlags = fcntl(spawned.writeFd, F_GETFD)
        #expect((masterFlags & FD_CLOEXEC) != 0)
        #expect((writeFlags & FD_CLOEXEC) != 0)

        // Close unused write FD and read output from master PTY until EOF
        Darwin.close(spawned.writeFd)

        var outputBytes: [UInt8] = []
        var buf = [UInt8](repeating: 0, count: 512)
        let deadline = ContinuousClock.now + .seconds(3)

        while ContinuousClock.now < deadline {
            var pfd = pollfd(fd: spawned.masterFd, events: Int16(POLLIN), revents: 0)
            let pr = Darwin.poll(&pfd, 1, 50)
            if pr > 0 {
                let n = Darwin.read(spawned.masterFd, &buf, buf.count)
                if n > 0 {
                    outputBytes.append(contentsOf: buf[0..<n])
                } else if n == 0 {
                    break
                } else if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {
                    break
                }
            }
            if !spawned.childProcess.isRunning && outputBytes.count >= 6 {
                break
            }
        }
        Darwin.close(spawned.masterFd)

        // Wait briefly for reaper to mark process exited
        for _ in 0..<40 where spawned.childProcess.isRunning {
            try? await Task.sleep(for: .milliseconds(25))
        }

        let output = String(decoding: outputBytes, as: UTF8.self)
        #expect(output.contains("TTY_OK"))
        #expect(spawned.childProcess.isRunning == false)
    }

    @Test("SSHWriteChannel Actor Enqueues In FIFO Order and Closes Cleanly Without Starvation")
    func testSSHWriteChannelFIFOAndCleanClose() async throws {
        var pipeFds: [Int32] = [-1, -1]
        #expect(Darwin.pipe(&pipeFds) == 0)
        let readFd = pipeFds[0]
        let writeFd = pipeFds[1]
        defer { Darwin.close(readFd) }

        let flags = fcntl(writeFd, F_GETFL, 0)
        _ = fcntl(writeFd, F_SETFL, flags | O_NONBLOCK)

        let channel = SSHWriteChannel(fd: writeFd) { _ in }
        channel.enqueue(Data("FIRST-".utf8))
        channel.enqueue(Data("SECOND-".utf8))
        channel.enqueue(Data("THIRD".utf8))

        // Wait briefly for async drain to flush to pipe
        var received: [UInt8] = []
        var buf = [UInt8](repeating: 0, count: 64)
        let deadline = ContinuousClock.now + .seconds(2)
        while received.count < 18 && ContinuousClock.now < deadline {
            var pfd = pollfd(fd: readFd, events: Int16(POLLIN), revents: 0)
            if Darwin.poll(&pfd, 1, 20) > 0 {
                let n = Darwin.read(readFd, &buf, buf.count)
                if n > 0 {
                    received.append(contentsOf: buf[0..<n])
                }
            } else {
                try? await Task.sleep(for: .milliseconds(10))
            }
        }

        await channel.close()
        #expect(String(decoding: received, as: UTF8.self) == "FIRST-SECOND-THIRD")
    }
}
