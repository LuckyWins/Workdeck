import Foundation
import Synchronization
import Testing
@testable import Workdeck

/// When the load is read and what the list holds (load bar spec §4, §5), with made-up readings on a clock the test turns.
@MainActor
struct LoadModelTests {
    /// The Mac as the test has it: each process's use of one of ten cores, from 0 to 10.
    nonisolated private final class FakeMac: Sendable {
        struct State {
            var cores: [Int32: Double] = [:]
            var spent: [Int32: Double] = [:]
            var busy: Double = 0
            var last: ContinuousClock.Instant?
            var reads = 0
            var readsOnMain = 0
            var fails = false
        }

        let state = Mutex(State())
        let clock = ManualClock()

        func set(_ cores: [Int32: Double]) { state.withLock { $0.cores = cores } }

        func read() -> LoadReading? {
            let now = clock.now
            return state.withLock { state in
                state.reads += 1
                if Thread.isMainThread { state.readsOnMain += 1 }
                if state.fails { return nil }
                let seconds = state.last.map { (now - $0) / .seconds(1) } ?? 0
                state.last = now
                for (pid, cores) in state.cores {
                    state.spent[pid, default: 0] += cores * seconds
                    state.busy += cores * seconds
                }
                let all = (now - Self.start) / .seconds(1) * 10
                return LoadReading(
                    at: now, busyTicks: UInt64(state.busy * 100), allTicks: UInt64(all * 100) + 1, cores: 10, pressure: .enough, swap: 0,
                    processes: state.cores.keys.sorted().map { pid in
                        LoadProcess(id: .init(pid: pid, start: 1), parent: 1, time: UInt64(state.spent[pid, default: 0] * 1e9), endedChildrenTime: 0,
                                    memory: 1, file: "/usr/bin/\(pid)", responsible: nil)
                    }
                )
            }
        }

        private static let start = ContinuousClock.now - .seconds(3600)
        var reads: Int { state.withLock(\.reads) }
    }

    @MainActor private final class Chats {
        var live: [Int32: [String]] = [:]
    }

    private let mac = FakeMac()
    private let chats = Chats()
    private let model: LoadModel

    init() {
        model = LoadModel(read: { [mac] in mac.read() }, clock: mac.clock, chats: { [chats] in chats.live })
    }

    /// Waits for the reading that was due, then lets `readings` more come, two seconds apart.
    private func pass(_ readings: Int) async {
        for _ in 0..<readings {
            #expect(await mac.clock.holds([.seconds(2)]))
            mac.clock.advance(by: .seconds(2))
        }
        #expect(await mac.clock.holds([.seconds(2)]))
    }

    @Test func nothingIsReadWhileHidden() async {
        await Task.yield()
        #expect(mac.reads == 0)
        model.isShown = true
        await pass(2)
        #expect(mac.reads == 3)
        model.toggleList()
        model.isShown = false
        #expect(await mac.clock.holds([]))
        mac.clock.advance(by: .seconds(20))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(mac.reads == 3)
        #expect(model.state == LoadState())
        #expect(!model.isListOpen)
        #expect(model.listRows.isEmpty)
    }

    @Test func aPauseStartsAnew() async {
        mac.set([10: 9.5])
        model.isShown = true
        await pass(6)
        #expect(model.state.level == .high)
        model.isShown = false
        #expect(await mac.clock.holds([]))
        mac.clock.advance(by: .seconds(3600))
        mac.set([10: 1])
        model.isShown = true
        await pass(0)
        #expect(model.state.processor == nil)
        await pass(1)
        #expect(model.state.processor.map { abs($0 - 0.1) < 0.01 } == true)
        #expect(model.state.level == .calm)
        #expect(model.state.graph.count == 1)
        model.isShown = false
    }

    /// The window was open all the while: the clock went on, and an hour of sleep is no load of now.
    @Test func aSleepStartsAnew() async {
        mac.set([10: 9.5])
        model.isShown = true
        await pass(6)
        #expect(model.state.level == .high)
        mac.clock.advance(by: .seconds(3600))
        await pass(0)
        #expect(model.state == LoadState())
        #expect(model.listRows.isEmpty)
        await pass(1)
        #expect(model.state.processor.map { $0 > 0.9 } == true)
        #expect(model.state.level == .calm)
        model.isShown = false
    }

    @Test func readingIsOffTheMainActor() async {
        model.isShown = true
        await pass(2)
        #expect(mac.state.withLock(\.readsOnMain) == 0)
        model.isShown = false
    }

    @Test func numbersStandAWhileWithoutAReading() async {
        mac.set([10: 5])
        model.isShown = true
        await pass(1)
        mac.state.withLock { $0.fails = true }
        await pass(4)
        #expect(model.state.processor != nil)
        await pass(1)
        #expect(model.state.processor == nil)
        #expect(model.listRows.isEmpty)
        model.isShown = false
    }

    @Test func rowsHoldUnderThePointer() async {
        func owners() -> [LoadOwner] { model.listRows.map(\.owner) }
        mac.set([10: 3, 11: 2, 12: 1])
        model.isShown = true
        await pass(1)
        model.toggleList()
        #expect(owners() == [.program("10"), .program("11"), .program("12"), .others])
        model.holdsRows = true
        // Another order, one that is gone and one that is new.
        mac.set([10: 1, 12: 4, 13: 5])
        await pass(1)
        #expect(owners() == [.program("10"), .program("12"), .others])
        #expect(model.listRows.map { ($0.processor * 10).rounded() }.prefix(2) == [1, 4])
        model.holdsRows = false
        await pass(1)
        #expect(owners() == [.program("13"), .program("12"), .program("10"), .others])
        // Closing lets go.
        model.holdsRows = true
        model.closeList()
        #expect(!model.holdsRows)
        model.isShown = false
    }

    @Test func anEndedChatIsNoLongerNamed() async {
        mac.set([10: 9, 11: 0.5])
        chats.live = [10: ["chat"], 11: ["other"]]
        model.isShown = true
        await pass(6)
        #expect(model.state.most?.owner == .chat("chat"))
        chats.live = [11: ["other"]]
        mac.set([11: 0.5])
        await pass(1)
        #expect(model.state.most?.owner == .chat("other"))
        #expect(!model.listRows.contains { $0.owner == .chat("chat") })
        model.isShown = false
    }
}
