import Foundation

public struct YLTextSuite: Sendable {
    public init() {}

    @inline(__always)
    private func isGluingCharacter(_ c: Character) -> Bool {
        let scalars = c.unicodeScalars
        guard let first = scalars.first, scalars.index(after: scalars.startIndex) == scalars.endIndex else {
            return false
        }
        let v = first.value
        if (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || (v >= 48 && v <= 57) {
            return true
        }
        switch v {
        case 0x27, 0x22, 0x2E, 0x2C, 0x3B, 0x3A, 0x2A, 0x26, 0x5E, 0x23, 0x40, 0x7E, 0x60, 0x3D:
            return true
        default:
            return false
        }
    }

    public func wrapText(_ text: String, withLength length: Int32, encoding: YLEncoding) -> String {
        let spaceRun = YLRun(string: " ", type: .space, encoding: encoding)
        let tabRun = YLRun(string: "\t", type: .tab, encoding: encoding)
        let lineRun = YLRun(string: "\n", type: .newLine, encoding: encoding)

        var bufferRun = YLRun(string: "", type: .string, encoding: encoding)
        var runs: [YLRun] = []
        runs.reserveCapacity(text.count)

        let commitBufferRun = {
            if !bufferRun.string.isEmpty {
                runs.append(bufferRun)
                bufferRun = YLRun(string: "", type: .string, encoding: encoding)
            }
        }

        /* Create runs from the text */
        for char in text {
            if char == "\r\n" || char == "\r" || char == "\n" {
                commitBufferRun()
                runs.append(lineRun)
                continue
            }
            if char == " " {
                commitBufferRun()
                runs.append(spaceRun)
                continue
            }
            if char == "\t" {
                commitBufferRun()
                runs.append(tabRun)
                continue
            }

            if !isGluingCharacter(char) {
                commitBufferRun()
                runs.append(YLRun(string: String(char), type: .string, encoding: encoding))
            } else {
                bufferRun.appendCharacter(char)
            }
        }
        commitBufferRun()

        var result: [String] = []
        let len = max(1, Int(length))
        var line = YLLine(width: len)
        var queue = RunQueue(runs: runs)

        /* Layout the runs */
        while !queue.isEmpty {
            guard let run = queue.popFirst() else { break }

            if run.type == .newLine {
                result.append(line.description)
                line = YLLine(width: len)
                continue
            }

            if line.hasRoomForRun(run) {
                line.addRun(run)
                continue
            }

            // if the line is empty, split the run
            if line.runs.isEmpty {
                let splittedRuns = run.forceSplitToMaxLength(len)
                if splittedRuns.count > 1 {
                    queue.prepend(contentsOf: splittedRuns)
                } else {
                    line.addRun(run)
                }
                continue
            }

            // create a new line
            queue.prepend(run)
            if run.shouldBeAvoidAtBeginOfLine() || (line.lastStringRun()?.shouldBeAvoidAtEndOfLine() ?? false) {
                if let poppedRuns = line.popRunsToWrapLine(), !poppedRuns.isEmpty {
                    queue.prepend(contentsOf: poppedRuns)
                } else if line.length < line.width, let first = queue.popFirst() {
                    let splittedRuns = first.forceSplitToMaxLength(line.width - line.length)
                    queue.prepend(contentsOf: splittedRuns)
                    if splittedRuns.count > 1 {
                        continue
                    }
                }
            }

            result.append(line.description)
            line = YLLine(width: len)
        }

        if !line.runs.isEmpty {
            result.append(line.description)
        }

        return result.joined(separator: "\n")
    }

    public func paddingText(_ text: String, withLeftPadding leftPadding: Int32) -> String {
        let padCount = max(0, Int(leftPadding))
        guard padCount > 0, !text.isEmpty else { return text }

        let paddingString = String(repeating: " ", count: padCount)
        var result = ""
        result.reserveCapacity(text.count + padCount * 8)

        var isFirst = true
        for char in text {
            if char == "\n" || char == "\r\n" {
                result.append(char)
                result.append(paddingString)
                isFirst = false
            } else if isFirst {
                result.append(paddingString)
                result.append(char)
                isFirst = false
            } else {
                result.append(char)
            }
        }

        return result
    }
}

private struct RunQueue {
    private let originalRuns: [YLRun]
    private var headIndex: Int = 0
    private var prependStack: [YLRun] = []

    init(runs: [YLRun]) {
        self.originalRuns = runs
    }

    var isEmpty: Bool {
        return prependStack.isEmpty && headIndex >= originalRuns.count
    }

    mutating func popFirst() -> YLRun? {
        if let run = prependStack.popLast() {
            return run
        }
        if headIndex < originalRuns.count {
            let run = originalRuns[headIndex]
            headIndex += 1
            return run
        }
        return nil
    }

    mutating func prepend(_ run: YLRun) {
        prependStack.append(run)
    }

    mutating func prepend(contentsOf runs: [YLRun]) {
        for run in runs.reversed() {
            prependStack.append(run)
        }
    }
}
