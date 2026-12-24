import Foundation
import Synchronization
import Testing
@testable import Workdeck

/// When the load is read and what the list holds (load bar spec §4, §5), with made-up readings on a clock the test turns.
@MainActor
struct LoadModelTests {
    @MainActor private final class Chats {
        var live: [Int32: [String]] = [:]
    }

    private let mac = FakeLoad()
    private let chats = Chats()
    private let model: LoadModel

    init() {
        model = LoadModel(read: { [mac] in mac.read() }, clock: mac.clock, chats: { [chats] in chats.live })
    }

    @Test func nothingIsReadWhileHidden() async {
        await Task.yield()
        #expect(mac.reads == 0)
        model.isShown = true
        await mac.pass(2)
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
        await mac.pass(6)
        #expect(model.state.level == .high)
        model.isShown = false
        #expect(await mac.clock.holds([]))
        mac.clock.advance(by: .seconds(3600))
        mac.set([10: 1])
        model.isShown = true
        await mac.pass(0)
        #expect(model.state.processor == nil)
        await mac.pass(1)
        #expect(model.state.processor.map { abs($0 - 0.1) < 0.01 } == true)
        #expect(model.state.level == .calm)
        #expect(model.state.graph.count == 1)
        model.isShown = false
    }

    /// The window was open all the while: the clock went on, and an hour of sleep is no load of now.
    @Test func aSleepStartsAnew() async {
        mac.set([10: 9.5])
        model.isShown = true
        await mac.pass(6)
        #expect(model.state.level == .high)
        mac.clock.advance(by: .seconds(3600))
        await mac.pass(0)
        #expect(model.state == LoadState())
        #expect(model.listRows.isEmpty)
        await mac.pass(1)
        #expect(model.state.processor.map { $0 > 0.9 } == true)
        #expect(model.state.level == .calm)
        model.isShown = false
    }

    @Test func readingIsOffTheMainActor() async {
        model.isShown = true
        await mac.pass(2)
        #expect(mac.state.withLock(\.readsOnMain) == 0)
        model.isShown = false
    }

    @Test func numbersStandAWhileWithoutAReading() async {
        mac.set([10: 5])
        model.isShown = true
        await mac.pass(1)
        mac.state.withLock { $0.fails = true }
        await mac.pass(4)
        #expect(model.state.processor != nil)
        await mac.pass(1)
        #expect(model.state.processor == nil)
        #expect(model.listRows.isEmpty)
        model.isShown = false
    }

    @Test func rowsHoldUnderThePointer() async {
        func owners() -> [LoadOwner] { model.listRows.map(\.owner) }
        mac.set([10: 3, 11: 2, 12: 1])
        model.isShown = true
        await mac.pass(1)
        model.toggleList()
        #expect(owners() == [.program("10"), .program("11"), .program("12"), .others])
        model.holdsRows = true
        // Another order, one that is gone and one that is new: no row moves.
        mac.set([10: 1, 12: 4, 13: 5])
        await mac.pass(1)
        #expect(owners() == [.program("10"), .program("11"), .program("12"), .others])
        #expect(model.goneRows == [LoadRow.ID(owner: .program("11"), isFromBuild: false)])
        #expect(model.listRows.map { ($0.processor * 10).rounded() }.prefix(3) == [1, 2, 4])
        // All are gone when nothing can be read, and those that are back have numbers again.
        mac.state.withLock { $0.fails = true }
        await mac.pass(5)
        #expect(owners() == [.program("10"), .program("11"), .program("12"), .others] && model.goneRows.count == 4)
        mac.state.withLock { $0.fails = false }
        await mac.pass(2)
        #expect(model.goneRows.map(\.owner) == [.program("11")])
        // It all settles at once as the pointer leaves.
        model.holdsRows = false
        #expect(owners() == [.program("13"), .program("12"), .program("10"), .others] && model.goneRows.isEmpty)
        // Closing lets go.
        model.holdsRows = true
        model.closeList()
        #expect(!model.holdsRows)
        model.isShown = false
    }

    /// Opened before the first numbers were there, with the pointer on it.
    @Test func aHeldListWithoutRowsTakesTheFirst() async {
        mac.set([10: 3])
        model.isShown = true
        await mac.pass(0)
        model.toggleList()
        model.holdsRows = true
        #expect(model.listRows.isEmpty)
        await mac.pass(1)
        #expect(model.listRows.map(\.owner) == [.program("10"), .others])
        model.isShown = false
    }

    /// The app's lives as long as the app; one that goes reads no more.
    @Test func aModelThatIsLetGoReadsNoMore() async {
        var model: LoadModel? = LoadModel(read: { [mac] in mac.read() }, clock: mac.clock, chats: { [:] })
        model?.isShown = true
        await mac.pass(1)
        let reads = mac.reads
        model = nil
        mac.clock.advance(by: .seconds(2))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await mac.clock.holds([]))
        #expect(mac.reads == reads)
    }

    @Test func anEndedChatIsNoLongerNamed() async {
        mac.set([10: 9, 11: 0.5])
        chats.live = [10: ["chat"], 11: ["other"]]
        model.isShown = true
        await mac.pass(6)
        #expect(model.state.most?.owner == .chat("chat"))
        chats.live = [11: ["other"]]
        mac.set([11: 0.5])
        await mac.pass(1)
        #expect(model.state.most?.owner == .chat("other"))
        #expect(!model.listRows.contains { $0.owner == .chat("chat") })
        model.isShown = false
    }

    /// Gray, then orange by Photos, then gray again, in a minute; the real source is back after it.
    @Test func theDemoGoesOrangeAndBack() async {
        let start = ContinuousClock.now
        var state = LoadState(), old = LoadDemo.reading(at: start, since: start), colored: [Int: String] = [:]
        for second in stride(from: 2, through: 58, by: 2) {
            let new = LoadDemo.reading(at: start + .seconds(second), since: start)
            if let tick = LoadSums.tick(from: old, to: new, chats: [:]) { state.take(tick, at: new.at) }
            if state.level > .calm, let most = state.most { colored[second] = "\(most.owner == .program("Photos"))" }
            old = new
        }
        #expect(colored[6] == nil && colored[30] == "true" && colored[58] == nil)

        let mac = FakeLoad()
        let model = LoadModel(read: { mac.read() }, clock: mac.clock, chats: { [:] })
        let demo = LoadDemo(load: model)
        demo.demoDidStart()
        #expect(model.read()?.processes.count == 4 && mac.reads == 0)
        demo.demoDidStop()
        #expect(model.read()?.processes.isEmpty == true && mac.reads == 1)
    }
}
