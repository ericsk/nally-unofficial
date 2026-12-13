import Foundation

public struct YLLine: Sendable, CustomStringConvertible {
    public var width: Int
    public private(set) var runs: [YLRun] = []
    public private(set) var length: Int = 0

    private let tabSize = 4

    public init(width: Int) {
        self.width = width
    }

    public static func line(withWidth width: Int) -> YLLine {
        return YLLine(width: width)
    }

    public func hasRoomForRun(_ run: YLRun) -> Bool {
        if run.type == .space { return true }
        if run.type == .tab { return true }
        if run.type == .newLine { return false }

        return run.length + self.length <= self.width
    }

    public mutating func addRun(_ run: YLRun) {
        runs.append(run)
        if length >= width && run.type == .space {
            return
        }
        if run.type == .tab {
            length += (tabSize - (length % tabSize))
            if length >= width {
                length = width
            }
            return
        }
        length += run.length
    }

    private mutating func recomputeLength() {
        var computed = 0
        for run in runs {
            if computed >= width && run.type == .space { continue }
            if run.type == .tab {
                computed += (tabSize - (computed % tabSize))
                if computed >= width {
                    computed = width
                }
                continue
            }
            computed += run.length
        }
        length = computed
    }

    public func lastStringRun() -> YLRun? {
        for run in runs.reversed() {
            if run.type == .string {
                return run
            }
        }
        return nil
    }

    public mutating func popRunsToWrapLine() -> [YLRun]? {
        guard runs.count >= 2 else { return nil }
        for splitIndex in stride(from: runs.count - 1, through: 1, by: -1) {
            if !runs[splitIndex - 1].shouldBeAvoidAtEndOfLine() &&
               !runs[splitIndex].shouldBeAvoidAtBeginOfLine() {
                let poppedRuns = Array(runs[splitIndex...])
                runs.removeSubrange(splitIndex...)
                recomputeLength()
                return poppedRuns
            }
        }
        return nil
    }

    public var description: String {
        var result = ""
        var currentLength = 0

        for run in runs {
            if currentLength >= width && run.type == .space { continue }

            if run.type == .tab {
                var numberOfSpaces = (tabSize - (currentLength % tabSize))
                while numberOfSpaces > 0 {
                    if currentLength >= width { break }
                    result.append(" ")
                    numberOfSpaces -= 1
                    currentLength += 1
                }
                continue
            }

            result.append(run.string)
            currentLength += run.length
        }
        return result
    }
}
