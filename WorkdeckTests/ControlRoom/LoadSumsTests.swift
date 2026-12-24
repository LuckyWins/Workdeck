import Foundation
import Testing
@testable import Workdeck

/// Whose load it is (load bar spec §3), on made-up readings two seconds apart on ten cores.
struct LoadSumsTests {
    private static let start = ContinuousClock.now

    /// Times in seconds. A process started at `start`, its PID unless told, so later ones have higher ones.
    private func process(_ pid: Int32, under parent: Int32 = 1, _ file: String? = "/usr/bin/tool", start: UInt64? = nil,
                         time: Double = 0, ended: Double = 0, memory: UInt64 = 1, responsible: Int32? = nil) -> LoadProcess {
        LoadProcess(id: .init(pid: pid, start: start ?? UInt64(pid)), parent: parent, time: UInt64(time * 1e9),
                    endedChildrenTime: UInt64(ended * 1e9), memory: memory, file: file, responsible: responsible)
    }

    /// The tick between the two; the processor's use is `processor`.
    private func tick(_ old: [LoadProcess], _ new: [LoadProcess], processor: Double = 1, chats: [Int32: [String]] = [:],
                      seconds: Double = 2, ticks: UInt64 = 2000) -> LoadTick? {
        func reading(_ processes: [LoadProcess], at: Double, busy: UInt64, all: UInt64) -> LoadReading {
            LoadReading(at: Self.start + .seconds(at), busyTicks: busy, allTicks: all, cores: 10, pressure: .short, swap: 7,
                        processes: processes)
        }
        return LoadSums.tick(from: reading(old, at: 0, busy: 500, all: 9000),
                             to: reading(new, at: seconds, busy: 500 + UInt64(processor * Double(ticks)), all: 9000 + ticks), chats: chats)
    }

    private func row(_ owner: LoadOwner, in tick: LoadTick?, fromBuild: Bool = false) -> LoadRow? {
        tick?.rows.first { $0.owner == owner && $0.isFromBuild == fromBuild }
    }

    private func isClose(_ value: Double?, _ other: Double) -> Bool { value.map { abs($0 - other) < 0.000_001 } ?? false }

    // MARK: Whose

    @Test func aBuildCountsForItsChat() throws {
        func processes(_ time: Double) -> [LoadProcess] {
            [process(100, "/opt/claude"), process(101, under: 100, "/bin/zsh"), process(102, under: 101, "/usr/bin/xcodebuild")]
                + (103...110).map { process($0, under: 102, "/usr/bin/swift-frontend", time: time) }
        }
        let tick = tick(processes(1), processes(3), chats: [100: ["build"]])
        let chat = try #require(row(.chat("build"), in: tick))
        #expect(isClose(chat.processor, 0.8))
        #expect(chat.heaviest == "swift-frontend")
        #expect(chat.processes == 11)
        #expect(chat.memory == 11)
        #expect(tick?.rows.map(\.owner) == [.chat("build"), .others])
        #expect(tick?.pressure == .short)
        #expect(tick?.swap == 7)
    }

    @Test func theNearestChatCounts() {
        func processes(_ time: Double) -> [LoadProcess] {
            [process(100, time: time), process(101, under: 100, time: time), process(102, under: 101, time: time),
             process(103, under: 102, time: time)]
        }
        let tick = tick(processes(0), processes(1), chats: [100: ["outer"], 102: ["inner"]])
        #expect(isClose(row(.chat("outer"), in: tick)?.processor, 0.1))
        #expect(isClose(row(.chat("inner"), in: tick)?.processor, 0.1))
        #expect(row(.chat("inner"), in: tick)?.processes == 2)
    }

    @Test func aProcessOfSeveralChatsIsAProgram() {
        // Whatever macOS holds responsible: tmux, or the editor it was started from.
        for (file, name) in [("/opt/bin/codex", "codex"), ("/Applications/Codex.app/Contents/Resources/codex", "Codex")] {
            func processes(_ time: Double) -> [LoadProcess] {
                [process(98, "/Applications/Editor.app/Contents/MacOS/Editor"), process(99, "/opt/bin/tmux"),
                 process(100, under: 99, file, time: time, responsible: 98), process(101, under: 100, "/bin/zsh", time: time, responsible: 99),
                 process(102, under: 101, "/usr/bin/cc", time: time, responsible: 98)]
            }
            // Also when it runs under a chat.
            let tick = tick(processes(0), processes(1), chats: [99: ["above"], 100: ["one", "two"]])
            #expect(isClose(row(.program(name), in: tick)?.processor, 0.15))
            #expect(row(.program(name), in: tick)?.processes == 3)
            #expect(isClose(row(.chat("above"), in: tick)?.processor, 0))
            #expect(tick?.rows.count == 4)
        }
    }

    @Test func aVersionIsNoName() {
        let claude = "/Users/me/.local/share/claude/versions/2.1.357", other = "/Users/me/.local/share/claude/versions/2.2.0-beta.1"
        let processes = [process(10, claude), process(11, other), process(12, claude), process(13, "/opt/tool/1.2/bin/python3.12"), process(14, "/1.0")]
        let tick = tick(processes, processes, chats: [12: ["chat"]])
        #expect(Set(tick?.rows.map(\.owner) ?? []) == [.program("claude"), .program("python3.12"), .program("1.0"), .chat("chat"), .others])
        #expect(row(.program("claude"), in: tick)?.processes == 2)
        #expect(row(.chat("chat"), in: tick)?.heaviest == "claude")
    }

    @Test func theLargestIsNotTheHeaviest() {
        func processes(_ time: Double) -> [LoadProcess] {
            [process(10, "/opt/claude", memory: 5), process(11, under: 10, "/bin/zsh", time: time), process(12, under: 10, "/usr/bin/node", memory: 9)]
        }
        let chat = row(.chat("chat"), in: tick(processes(0), processes(1), chats: [10: ["chat"]]))
        #expect(chat?.heaviest == "zsh")
        #expect(chat?.largest == "node")
    }

    @Test func helpersCountForTheirApp() {
        let page = "/System/Library/Frameworks/WebKit.framework/com.apple.WebKit.WebContent"
        let safari = "/Applications/Safari.app/Contents/MacOS/Safari"
        func programs(_ processes: [LoadProcess], chats: [Int32: [String]] = [:]) -> Set<LoadOwner> {
            Set(tick(processes, processes, chats: chats)?.rows.dropLast().map(\.owner) ?? [])
        }
        #expect(programs([process(10, safari), process(11, page, responsible: 10)]) == [.program("Safari")])
        #expect(programs([process(11, page)]) == [.program("com.apple.WebKit.WebContent")])
        #expect(programs([process(11, "/Applications/A.app/Contents/Helpers/B.app/Contents/MacOS/B")]) == [.program("A")])
        // Nobody to name it by: with the others.
        #expect(programs([process(11, nil)]) == [])
        // tmux and an agent answer for what they started, but it is not theirs.
        #expect(programs([process(10, "/opt/bin/tmux"), process(11, "/bin/zsh", responsible: 10)]) == [.program("tmux"), .program("zsh")])
        #expect(programs([process(10, "/opt/claude"), process(11, "/usr/bin/server", responsible: 10)], chats: [10: ["chat"]])
            == [.chat("chat"), .program("server")])
    }

    @Test func aTestedAppIsNotTheInstalledOne() {
        func processes(_ time: Double) -> [LoadProcess] {
            [process(10, "/Applications/Workdeck.app/Contents/MacOS/Workdeck", time: time),
             process(11, "/Users/me/DerivedData/Workdeck-abc/Build/Products/Debug/Workdeck.app/Contents/MacOS/Workdeck", time: 2 * time)]
        }
        let tick = tick(processes(0), processes(1))
        #expect(isClose(row(.program("Workdeck"), in: tick)?.processor, 0.05))
        #expect(isClose(row(.program("Workdeck"), in: tick, fromBuild: true)?.processor, 0.1))
    }

    @Test(.hangGuard) func aLoopOfParentsEnds() {
        let processes = [process(10, under: 11), process(11, under: 10), process(12, under: 12)]
        #expect(row(.program("tool"), in: tick(processes, processes))?.processes == 3)
        // Also when they are gone.
        #expect(tick(processes, [process(13)]) != nil)
    }

    // MARK: How much

    @Test func aShortLivedProcessCountsForItsParentOnce() {
        func share(_ old: [LoadProcess], _ new: [LoadProcess]) -> Double? {
            row(.program("make"), in: tick(old, new))?.processor
        }
        func make(_ ended: Double) -> LoadProcess { process(10, "/usr/bin/make", ended: ended) }
        let child = process(11, under: 10, time: 0.75, ended: 0.25)
        #expect(isClose(share([make(3), child], [make(4.4)]), 0.02))
        // One that no reading had.
        #expect(isClose(share([make(3)], [make(3.5)]), 0.025))
        // Its parent did not wait for it.
        #expect(isClose(share([make(3), child], [make(3)]), 0))
    }

    @Test func aWholeBranchThatEndedCountsOnce() {
        let old = [process(10, "/usr/bin/make"), process(11, under: 10, time: 1), process(12, under: 11, time: 5)]
        // The shell in the middle ended too: what it had from its child went on with it, 6 s of it counted before.
        let tick = tick(old, [process(10, "/usr/bin/make", ended: 6.4)])
        #expect(isClose(row(.program("make"), in: tick)?.processor, 0.02))
    }

    @Test func theLifeOfAnUnreadableOneIsNotOfThisMoment() {
        // Root's `login` ended, with the hours of the shell under it.
        let tick = tick([process(10, "/usr/bin/terminal")], [process(10, "/usr/bin/terminal", time: 1, ended: 7200)])
        #expect(isClose(row(.program("terminal"), in: tick)?.processor, 0.05))
        // A little over what the Mac can do is enough to know; what it can do counts.
        func children(_ ended: Double) -> Double? { row(.program("make"), in: self.tick([process(10, "/usr/bin/make")], [process(10, "/usr/bin/make", ended: ended)]))?.processor }
        #expect(isClose(children(25), 0))
        #expect(isClose(children(19), 0.95))
    }

    @Test func anIDUsedAgainIsAnother() {
        let old = [process(9, "/bin/zsh", ended: 1), process(10, under: 9, "/usr/bin/old", time: 50), process(11, under: 10, time: 1)]
        let new = [process(9, "/bin/zsh", ended: 1), process(10, "/usr/bin/new", start: 900, time: 1, ended: 1)]
        let tick = tick(old, new)
        #expect(isClose(row(.program("new"), in: tick)?.processor, 0.1))
        #expect(isClose(row(.program("zsh"), in: tick)?.processor, 0))

        // What ended under the old one went on to the shell above, not to the new one of its ID.
        let ended = self.tick([process(9, "/bin/zsh"), process(10, under: 9, time: 5), process(11, under: 10, time: 3)],
                              [process(9, "/bin/zsh", ended: 8.4), process(10, under: 9, "/usr/bin/new", start: 900)])
        #expect(isClose(row(.program("zsh"), in: ended)?.processor, 0.02))
    }

    @Test func aLateReadableProcessWaitsForTheNextReading() {
        let known = process(20, "/usr/bin/known"), late = process(10, "/usr/bin/late", time: 500)
        #expect(row(.program("late"), in: tick([known], [known, late])) == nil)
        let next = tick([known, late], [known, process(10, "/usr/bin/late", time: 501)])
        #expect(isClose(row(.program("late"), in: next)?.processor, 0.05))
        // Nothing to compare with.
        #expect(row(.program("late"), in: tick([], [late])) == nil)
    }

    @Test func theSumsNeverPassTheWhole() {
        func processes(_ time: Double) -> [LoadProcess] {
            [process(10, "/usr/bin/a", time: time), process(11, "/usr/bin/b", time: time)]
        }
        let over = tick(processes(0), processes(13), processor: 0.9)
        #expect(isClose(row(.program("a"), in: over)?.processor, 0.45))
        #expect(isClose(over?.rows.map(\.processor).reduce(0, +), 0.9))
        #expect(isClose(over?.rows.last?.processor, 0))

        let under = tick(processes(0), processes(6), processor: 0.9)
        #expect(isClose(under?.processor, 0.9))
        #expect(isClose(row(.program("a"), in: under)?.processor, 0.3))
        #expect(under?.rows.last?.owner == .others)
        #expect(isClose(under?.rows.last?.processor, 0.3))
        #expect(under?.rows.last?.memory == nil)
    }

    @Test func readingsTooCloseGiveNothing() {
        #expect(tick([], [], seconds: 0.9) == nil)
        #expect(tick([], [], ticks: 0) == nil)
        #expect(tick([], [], seconds: 1) != nil)
    }

    // MARK: Privacy

    @Test func descriptionsTellNothing() throws {
        let secret = process(10, "/usr/bin/secret"), tick = try #require(tick([secret], [secret], chats: [10: ["secret"]]))
        let reading = LoadReading(at: Self.start, busyTicks: 1, allTicks: 2, cores: 10, pressure: .short, swap: 7, processes: [secret])
        for value: Any in [secret, reading, tick, tick.rows[0], tick.rows[0].owner] {
            var dumped = ""
            dump(value, to: &dumped)
            #expect(!(dumped + String(describing: value) + String(reflecting: value)).contains("secret"))
        }
    }

    /// A file's name is worked out once, and forgotten with the last process that has it.
    @Test func namesGoWithTheirProcesses() {
        func process(_ pid: Int32, _ file: String) -> LoadProcess {
            LoadProcess(id: .init(pid: pid, start: 1), parent: 1, time: 0, endedChildrenTime: 0, memory: 0, file: file, responsible: nil)
        }
        var names = LoadNames()
        names.read([process(10, "/bin/zsh"), process(11, "/bin/zsh"), process(12, "/opt/claude/versions/2.1.357")])
        #expect(names.count == 2 && names.of("/bin/zsh")?.file == "zsh" && names.of("/opt/claude/versions/2.1.357")?.file == "claude")
        names.read([process(11, "/bin/zsh")])
        #expect(names.count == 1 && names.of("/bin/zsh")?.file == "zsh")
        #expect("\(names) \(String(reflecting: names))".contains("zsh") == false)
    }
}
