import Foundation
import Testing
@testable import Workdeck

/// When the bar is colored, and whom it names (load bar spec §1–§3), on made-up ticks two seconds apart.
struct LoadStateTests {
    private static let start = ContinuousClock.now

    /// A state and the time its ticks come at.
    private struct Run {
        var state = LoadState()
        var time = 0.0

        /// Ticks for `seconds`, all alike.
        mutating func take(_ processor: Double = 0.2, _ pressure: LoadReading.Pressure = .enough, rows: [LoadRow] = [], for seconds: Double = 2) {
            for _ in 0..<Int(seconds / 2) {
                state.take(LoadTick(processor: processor, pressure: pressure, swap: 5, rows: rows), at: LoadStateTests.start + .seconds(time))
                time += 2
            }
        }

        mutating func miss() {
            state.missed(at: LoadStateTests.start + .seconds(time))
            time += 2
        }
    }

    private func row(_ owner: LoadOwner, _ processor: Double, _ memory: UInt64? = 0) -> LoadRow {
        LoadRow(owner: owner, processor: processor, memory: memory, heaviest: "tool", largest: "tool", processes: 1, isFromBuild: false)
    }

    // MARK: Colors

    @Test func aShortPeakChangesNothing() {
        var run = Run()
        run.take(for: 20)
        run.take(0.95, for: 8)
        #expect(run.state.level == .calm)
        run.take(0.84)
        run.take(0.95, for: 8)
        #expect(run.state.level == .calm)
        #expect(run.state.reason == nil)
    }

    @Test func tenSecondsColorTheProcessor() {
        var run = Run()
        run.take(for: 20)
        run.take(0.85, for: 12)
        #expect(run.state.processorLevel == .high)
        #expect(run.state.level == .high)
        #expect(run.state.reason == .processor)
        #expect(run.state.memoryLevel == .calm)
        // Never red.
        run.take(1, for: 60)
        #expect(run.state.level == .high)
    }

    @Test func aSwingDoesNotBlink() {
        var run = Run()
        run.take(0.95, for: 12)
        #expect(run.state.level == .high)
        for _ in 0..<20 {
            run.take(0.95)
            #expect(run.state.level == .high)
            run.take(0.7)
            #expect(run.state.level == .high)
        }
    }

    @Test func itIsGrayTenSecondsAfter() {
        var run = Run()
        run.take(0.95, for: 12)
        run.take(0.5, for: 10)
        #expect(run.state.level == .high)
        run.take(0.5)
        #expect(run.state.level == .calm)
    }

    @Test func criticalMemoryIsRedAndFallsToOrange() {
        var run = Run()
        run.take(0.2, .veryShort, for: 12)
        #expect(run.state.memoryLevel == .critical)
        run.take(0.2, .short, for: 10)
        #expect(run.state.memoryLevel == .critical)
        run.take(0.2, .short)
        #expect(run.state.memoryLevel == .high)
        run.take(for: 12)
        #expect(run.state.memoryLevel == .calm)
        // Short by turns: orange for the least it was.
        for _ in 0..<3 {
            run.take(0.2, .veryShort)
            run.take(0.2, .short)
        }
        #expect(run.state.memoryLevel == .high)
    }

    // MARK: Who

    @Test func theWorseReasonNames() {
        let rows = [row(.chat("busy"), 0.7, 1), row(.program("Big"), 0.1, 9), row(.others, 0.15, nil)]
        var run = Run()
        run.take(0.95, .veryShort, rows: rows, for: 12)
        #expect(run.state.level == .critical)
        #expect(run.state.reason == .memory)
        #expect(run.state.most?.owner == .program("Big"))
        #expect(run.state.most?.memory == 9)
        run = Run()
        run.take(0.95, .short, rows: rows, for: 12)
        #expect(run.state.reason == .processor)
        #expect(run.state.memoryLevel == .high)
        #expect(run.state.most?.owner == .chat("busy"))
        run = Run()
        run.take(rows: rows, for: 12)
        #expect(run.state.most == nil)
    }

    @Test func mostIsOverTenSeconds() {
        var run = Run()
        run.take(0.95, rows: [row(.chat("a"), 0.6), row(.chat("b"), 0.2)], for: 12)
        run.take(0.95, rows: [row(.chat("b"), 0.8), row(.chat("a"), 0.1)])
        #expect(run.state.most?.owner == .chat("a"))
        #expect(run.state.most.map { abs($0.processor - 0.5) < 0.001 } == true)
        // Gone: the bar cannot lead to it.
        run.take(0.95, rows: [row(.chat("b"), 0.3), row(.others, 0.6, nil)])
        #expect(run.state.most?.owner == .chat("b"))
        run.take(0.95, rows: [row(.chat("b"), 0.1), row(.others, 0.8, nil)], for: 10)
        #expect(run.state.most?.owner == .others)
    }

    @Test func sixRowsAndOthers() {
        let programs = (1...8).map { row(.program("\($0)"), Double($0) / 100, UInt64(100 - $0)) }
        var run = Run()
        run.take(rows: programs + [row(.others, 0.5, nil)])
        #expect(run.state.rows().map(\.owner) == ["8", "7", "6", "5", "4", "3"].map { .program($0) } + [.others])
        run.take(0.2, .short, rows: programs + [row(.others, 0.5, nil)], for: 12)
        #expect(run.state.rows().map(\.owner) == ["1", "2", "3", "4", "5", "6"].map { .program($0) } + [.others])
        #expect(LoadState().rows().isEmpty)
    }

    // MARK: Numbers

    @Test func theGraphHasFourMinutes() {
        var run = Run()
        run.take(0.1)
        #expect(run.state.graph == [0.1])
        run.take(0.2)
        run.take(0.6)
        #expect(run.state.graph.count == 1)
        #expect(abs(run.state.graph[0] - 0.3) < 0.001)
        run.take(0.5, for: 6)
        #expect(run.state.graph.count == 2)
        run.take(0.7, for: 234)
        #expect(run.state.graph.count == 40)
        #expect(abs(run.state.graph[0] - 0.5) < 0.001)
        run.take(0.7)
        #expect(run.state.graph.count == 40)
        #expect(abs(run.state.graph[0] - 0.7) < 0.001)
    }

    @Test func aFailedReadingKeepsTheNumbersForTenSeconds() {
        var run = Run()
        run.take(0.95, .short, for: 12)
        for _ in 0..<4 { run.miss() }
        #expect(run.state.processor == 0.95)
        #expect(run.state.pressure == .short)
        #expect(run.state.swap == 5)
        #expect(run.state.level == .high)
        run.miss()
        #expect(run.state.processor == nil)
        #expect(run.state.pressure == nil)
        #expect(run.state.swap == nil)
        #expect(run.state.level == .calm)
    }

    @Test func aGapColorsNothing() {
        var run = Run()
        run.take(0.95, for: 4)
        run.time += 3600
        run.take(0.95)
        #expect(run.state.level == .calm)
        #expect(run.state.graph.count == 1)
    }
}
