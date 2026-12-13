//
//  TerminalPerformanceTests.swift
//  Nally
//
//  Created by Antigravity on 2026/7/23.
//

import Testing
import Foundation
import Cocoa
@testable import Nally

@Suite("Terminal Rendering Performance & Selective Redraw Tests")
@MainActor
struct TerminalPerformanceTests {

    @Test("Row Dirty Tracking and Clearing Logic")
    func testRowDirtyTracking() {
        let term = YLTerminal()
        term.row = 24
        term.column = 80
        term.clearAll()

        // Initial state after clearAll should have dirty rows
        term.setAllDirty()
        #expect(term.isRowDirty(0) == true)
        #expect(term.isRowDirty(10) == true)

        // Clear dirty row 5
        term.clearRowDirty(5)
        #expect(term.isRowDirty(5) == false)
        #expect(term.isRowDirty(4) == true)

        // Mark cell on row 5 as dirty
        term.setDirty(true, atRow: 5, column: 10)
        #expect(term.isRowDirty(5) == true)
    }

    @Test("setDirtyForRow Precision and Bounds")
    func testSetDirtyForRowPrecision() {
        let term = YLTerminal()
        term.row = 24
        term.column = 80

        // Clear all dirty flags
        for r in 0..<24 {
            term.clearRowDirty(Int32(r))
            for c in 0..<80 {
                term.setDirty(false, atRow: Int32(r), column: Int32(c))
            }
        }

        #expect(term.isRowDirty(3) == false)
        #expect(term.isDirty(atRow: 3, column: 0) == false)

        // Set row 3 dirty
        term.setDirtyForRow(3)
        #expect(term.isRowDirty(3) == true)
        #expect(term.isDirty(atRow: 3, column: 0) == true)
        #expect(term.isDirty(atRow: 3, column: 79) == true)

        // Ensure adjacent row 4 was NOT marked dirty by range bug
        #expect(term.isRowDirty(4) == false)
        #expect(term.isDirty(atRow: 4, column: 0) == false)
    }

    @Test("Terminal Scrolling Decoupled from View Delegate")
    func testTerminalScrollingDecoupled() {
        let term = YLTerminal()
        term.row = 24
        term.column = 80
        term.clearAll()

        // Test ESC_IND scrolling at bottom line without delegate
        term._cursorX = 0
        term._cursorY = 23
        let lf: [UInt8] = [0x0A]
        lf.withUnsafeBufferPointer { buf in
            term.feedBytes(buf.baseAddress!, length: 1, connection: term)
        }
        #expect(term.row == 24)
        #expect(term.column == 80)
        #expect(term.isRowDirty(0) == true)
        #expect(term.isRowDirty(23) == true)

        // Test ESC_RI Reverse Index scrolling at top line without delegate
        term._cursorY = 0
        let ri: [UInt8] = [0x1B, 0x4D]
        ri.withUnsafeBufferPointer { buf in
            term.feedBytes(buf.baseAddress!, length: 2, connection: term)
        }
        #expect(term.isRowDirty(0) == true)
        #expect(term.isRowDirty(23) == true)
    }

    @Test("Row Dirty Batch Clear and Set")
    func testRowDirtyBatchClearAndSet() {
        let term = YLTerminal()
        term.row = 24
        term.column = 80
        term.clearAll()

        term.setAllDirty()
        #expect(term.isRowDirty(5) == true)
        #expect(term.isDirty(atRow: 5, column: 0) == true)
        #expect(term.isDirty(atRow: 5, column: 79) == true)

        term.clearDirty(forRow: 5)
        #expect(term.isRowDirty(5) == false)
        #expect(term.isDirty(atRow: 5, column: 0) == false)
        #expect(term.isDirty(atRow: 5, column: 79) == false)
        #expect(term.isRowDirty(4) == true)
        #expect(term.isRowDirty(6) == true)
    }

    @Test("Clear Row Optimization and Attribute Preserving")
    func testClearRowOptimization() {
        let term = YLTerminal()
        term.row = 24
        term.column = 80
        term.clearAll()

        // Clear dirty flags
        for r in 0..<24 {
            term.clearDirty(forRow: Int32(r))
        }

        term.clearRow(10, fromStart: 5, toEnd: 15)
        #expect(term.isRowDirty(10) == true)
        #expect(term.isDirty(atRow: 10, column: 4) == false)
        #expect(term.isDirty(atRow: 10, column: 5) == true)
        #expect(term.isDirty(atRow: 10, column: 15) == true)
        #expect(term.isDirty(atRow: 10, column: 16) == false)
    }

    @Test("Coalesced Scroll Dirty Tracking Preserves Exact Bounds Across Disjoint Regions")
    func testCoalescedScrollDirtyBoundsPrecision() {
        let term = YLTerminal()
        let conn = YLConnection()
        term.row = 24
        term.column = 80
        term.clearAll()

        for r in 0..<24 {
            term.clearDirty(forRow: Int32(r))
        }

        // Scroll region rows 2..5 (1-indexed: 3..6), then disjoint scroll region rows 18..21 (1-indexed: 19..22)
        // in a single feedData pass. Rows outside both regions must stay completely clean.
        let payload = "\u{1B}[3;6r\u{1B}[6;1H\n\n\n\u{1B}[19;22r\u{1B}[22;1H\n\n"
        term.feedData(Data(payload.utf8), connection: conn)

        #expect(term.isRowDirty(0) == false)
        #expect(term.isRowDirty(1) == false)
        for r in 2...5 {
            #expect(term.isRowDirty(Int32(r)) == true)
            #expect(term.isDirty(atRow: Int32(r), column: 0) == true)
            #expect(term.isDirty(atRow: Int32(r), column: 79) == true)
        }
        for r in 6...17 {
            #expect(term.isRowDirty(Int32(r)) == false)
            #expect(term.isDirty(atRow: Int32(r), column: 0) == false)
        }
        for r in 18...21 {
            #expect(term.isRowDirty(Int32(r)) == true)
            #expect(term.isDirty(atRow: Int32(r), column: 0) == true)
            #expect(term.isDirty(atRow: Int32(r), column: 79) == true)
        }
        #expect(term.isRowDirty(22) == false)
        #expect(term.isRowDirty(23) == false)
    }

    // MARK: - ContinuousClock Benchmarks
    @Test("Benchmark: ANSI/UTF-8 Parser Throughput (MB/s)")
    func benchmarkParserThroughput() {
        let term = YLTerminal()
        let conn = YLConnection()
        conn.terminal = term
        term.encoding = .YLUTF8Encoding

        // Build a realistic 4 KB BBS ANSI + UTF-8 CJK packet
        let line = "\u{1B}[1;37;44m[看板]\u{1B}[0m \u{1B}[32m批踢踢實業坊\u{1B}[0m 討論區熱門文章 https://www.ptt.cc/bbs/Mac/index.html\r\n"
        let packet = Data(String(repeating: line, count: 40).utf8)
        let iterations = 400
        let totalBytes = packet.count * iterations

        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for _ in 0..<iterations {
                term.feedData(packet, connection: conn)
            }
        }

        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        let mbPerSec = (Double(totalBytes) / (1024.0 * 1024.0)) / max(seconds, 1e-9)
        print(String(format: "[BENCH] Parser ANSI+UTF8: %.2f MB/s (%.2f ms for %d bytes)", mbPerSec, seconds * 1000.0, totalBytes))
        #if DEBUG
        #expect(mbPerSec > 0.5)
        #else
        #expect(mbPerSec > 2.0)
        #endif
    }

    @Test("Benchmark: Zero-Copy Scrolling Throughput")
    func benchmarkScrollingThroughput() {
        let term = YLTerminal()
        let conn = YLConnection()
        conn.terminal = term
        term.encoding = .YLUTF8Encoding

        // Populate all 24 rows so scrolling works on a non-empty grid
        for r in 0..<Int(term.row) {
            term.feedData(Data("\u{1B}[\(r + 1);1HRow \(r): 批踢踢實業坊 Terminal Scroll Benchmark Line\r".utf8), connection: conn)
        }

        let scrollChunk = Data(repeating: 0x0A, count: 100) // 100 LF scrolls per feed
        let iterations = 100 // 10,000 scrolled lines
        let totalLines = 100 * iterations

        term.cursorRow = term.row - 1
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for _ in 0..<iterations {
                term.feedData(scrollChunk, connection: conn)
            }
        }

        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        let linesPerSec = Double(totalLines) / max(seconds, 1e-9)
        print(String(format: "[BENCH] Scrolling: %.0f lines/s (%.2f ms for %d lines)", linesPerSec, seconds * 1000.0, totalLines))
        #expect(term.stringFromIndex((term.row - 1) * term.column, length: term.column) == nil)
        #if DEBUG
        #expect(linesPerSec > 10_000)
        #else
        #expect(linesPerSec > 50_000)
        #endif
    }

    @Test("Benchmark: Dirty-Row Rendering, Full-Screen Rendering & Zero-Dirty Early Return")
    func benchmarkRenderingLatency() {
        let view = YLView(frame: CGRect(x: 0, y: 0, width: 960, height: 576))
        let conn = YLConnection()
        let term = YLTerminal()
        term.encoding = .YLUTF8Encoding
        conn.terminal = term
        term.delegate = view

        let tabItem = NSTabViewItem(identifier: conn)
        view.addTabViewItem(tabItem)
        view.selectTabViewItem(tabItem)

        // Populate a realistic 24-row screen (ASCII + CJK + ANSI colors + URL)
        for r in 0..<Int(term.row) {
            let text = "\u{1B}[\(r + 1);1H\u{1B}[1;\(31 + (r % 7))m[\(r + 1)]\u{1B}[0m 批踢踢實業坊 Mac板 效能測試 Line \(r) https://ptt.cc/\(r)"
            term.feedData(Data(text.utf8), connection: conn)
        }
        view.updateBackedImage()

        let clock = ContinuousClock()

        // 1. Single dirty row render (100 iterations)
        let singleRowIters = 100
        let singleRowElapsed = clock.measure {
            for i in 0..<singleRowIters {
                term.setDirtyForRow(Int32(i % Int(term.row)))
                view.updateBackedImage()
            }
        }
        let singleRowMs = (Double(singleRowElapsed.components.seconds) * 1000.0 + Double(singleRowElapsed.components.attoseconds) / 1e15) / Double(singleRowIters)

        // 2. Full 24-row screen render (50 iterations)
        let fullScreenIters = 50
        let fullScreenElapsed = clock.measure {
            for _ in 0..<fullScreenIters {
                term.setAllDirty()
                view.updateBackedImage()
            }
        }
        let fullScreenMs = (Double(fullScreenElapsed.components.seconds) * 1000.0 + Double(fullScreenElapsed.components.attoseconds) / 1e15) / Double(fullScreenIters)

        // 3. Zero-dirty early-return ticks (1000 iterations)
        let idleIters = 1000
        let idleElapsed = clock.measure {
            for _ in 0..<idleIters {
                view.updateBackedImage()
            }
        }
        let idleUs = (Double(idleElapsed.components.seconds) * 1e6 + Double(idleElapsed.components.attoseconds) / 1e12) / Double(idleIters)

        print(String(format: "[BENCH] Render 1 dirty row: %.3f ms | Full 24-row: %.3f ms | 0-dirty tick: %.2f us", singleRowMs, fullScreenMs, idleUs))
        #expect(view._backedImageCG != nil)
        #if DEBUG
        #expect(singleRowMs < 25.0)
        #expect(idleUs < 500.0)
        #else
        #expect(singleRowMs < 10.0)
        #expect(idleUs < 200.0)
        #endif
    }
}
