import Foundation
import Synchronization
import Testing
@testable import Workdeck

/// A Mac of ten cores whose load the test sets, read on a clock the test turns.
nonisolated final class FakeLoad: Sendable {
    struct Program {
        var cores: Double
        var file: String
        var gigabytes = 1.0
    }

    struct State {
        /// By process.
        var programs: [Int32: Program] = [:]
        /// What macOS itself uses, in cores.
        var others = 0.0
        var pressure = LoadReading.Pressure.enough
        var swap: UInt64 = 0
        var fails = false
        fileprivate(set) var reads = 0
        fileprivate(set) var readsOnMain = 0
        fileprivate var spent: [Int32: Double] = [:]
        fileprivate var busy = 0.0
        fileprivate var last: ContinuousClock.Instant?
    }

    let state = Mutex(State())
    let clock = ManualClock()
    private let start = ContinuousClock.now - .seconds(3600)

    var reads: Int { state.withLock(\.reads) }

    /// The programs by process, each with its cores; its file's name is its process's.
    func set(_ cores: [Int32: Double]) {
        state.withLock { $0.programs = Dictionary(uniqueKeysWithValues: cores.map { ($0, Program(cores: $1, file: "/usr/bin/\($0)")) }) }
    }

    func read() -> LoadReading? {
        let now = clock.now
        return state.withLock { state in
            state.reads += 1
            if Thread.isMainThread { state.readsOnMain += 1 }
            if state.fails { return nil }
            let seconds = state.last.map { (now - $0) / .seconds(1) } ?? 0
            state.last = now
            state.busy += state.others * seconds
            for (pid, program) in state.programs {
                state.spent[pid, default: 0] += program.cores * seconds
                state.busy += program.cores * seconds
            }
            return LoadReading(
                at: now, busyTicks: UInt64(state.busy * 100), allTicks: UInt64((now - start) / .seconds(1) * 1000), cores: 10,
                pressure: state.pressure, swap: state.swap,
                processes: state.programs.sorted { $0.key < $1.key }.map { pid, program in
                    LoadProcess(id: .init(pid: pid, start: 1), parent: 1, time: UInt64(state.spent[pid, default: 0] * 1e9), endedChildrenTime: 0,
                                memory: UInt64(program.gigabytes * 1_073_741_824), file: program.file, responsible: nil)
                }
            )
        }
    }

    /// Waits for the reading that was due, then lets `readings` more come, two seconds apart.
    @MainActor func pass(_ readings: Int) async {
        for _ in 0..<readings {
            #expect(await clock.holds([.seconds(2)]))
            clock.advance(by: .seconds(2))
        }
        #expect(await clock.holds([.seconds(2)]))
    }
}
