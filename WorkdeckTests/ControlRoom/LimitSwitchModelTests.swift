import Foundation
import Testing
@testable import Workdeck

/// The limit card's model (dialogs spec §5): the accounts to continue with, what is said first, and one move.
@MainActor
final class LimitSwitchModelTests {
    private let switcher = FakeAccountSwitcher()
    private var chat: ChatToMove? = ChatToMove(
        sessionID: "c1", tmuxSession: "s1", slot: 0, account: "main", isMidTask: true, project: "Workdeck", title: "Review screen"
    )
    private var limit: ChatLimit? = ChatLimit(account: "main", window: .fiveHour, resetsAt: fixedNow.addingTimeInterval(4800), stoppedMidTask: true)
    private var accounts: [AccountUsage] = []
    private var pane: NewChatPane? = NewChatPane(number: 2, replaces: "api › Fix the limiter")
    private var caution: ControlRoomPaneClose.Reason?
    /// Holds the reading of the terminal until the test lets it go on.
    private var cautionGate: (() async -> Void)?
    private var cautionReads = 0
    private var now = fixedNow
    /// The Default Accounts set, with how many moves there were then.
    private var defaults: [String] = []

    init() {
        accounts = [usage("main", 100), usage("dev"), usage("work", 40), usage("home", 12), usage("spare", 100)]
    }

    private func usage(_ name: String, _ percent: Double? = nil) -> AccountUsage {
        AccountUsage(name: name, windows: percent.map {
            [UsageWindow(kind: .fiveHour, usedPercent: $0, resetsAt: fixedNow.addingTimeInterval(3600))]
        } ?? [])
    }

    private func model() async -> LimitSwitchModel {
        let model = LimitSwitchModel(sources: sources, chat: chat!, limit: limit!)
        await model.settle()
        return model
    }

    private var sources: LimitSwitchSources {
        LimitSwitchSources(
            chat: { [unowned self] in chat },
            limit: { [unowned self] in limit },
            accounts: { [unowned self] in accounts },
            now: { [unowned self] in now },
            pane: { [unowned self] in pane },
            caution: { [unowned self] _ in
                cautionReads += 1
                await cautionGate?()
                return caution
            },
            switcher: switcher,
            setDefaultAccount: { [unowned self] in defaults.append("\($0) for \($1.sessionID) after \(switcher.moves.count)") }
        )
    }

    // MARK: The accounts

    @Test func mostLeftComesFirstAndTheChatsOwnLast() async {
        let model = await model()
        #expect(model.choices.map(\.name) == ["home", "work", "dev", "spare", "main"])
        #expect(model.choices.map(\.isMostLeft) == [true, false, false, false, false])
        #expect(model.choices.map(model.canPick) == [true, true, true, false, false])
        #expect(model.picked == "home")
        #expect(model.canContinue)
        // The chat's own is never the one with the most left, whatever its usage reads.
        accounts[0] = usage("main", 1)
        #expect(model.choices.last?.name == "main" && model.choices.last?.isMostLeft == false)
        #expect(model.choices.first?.isMostLeft == true)
    }

    @Test func aFullAccountCannotBePicked() async {
        let model = await model()
        model.picked = "spare"
        #expect(model.picked == "home")
        model.picked = "main"
        #expect(model.picked == "home")
        model.picked = "gone"
        #expect(model.picked == "home")
        model.picked = nil
        #expect(model.picked == "home")
        model.picked = "work"
        #expect(model.picked == "work")
    }

    /// Nothing can go on there: after a full one, which can again once its limit resets. A sign-in that is not known counts
    /// as one.
    @Test func aSignedOutAccountCannotBePicked() async {
        accounts[3].isSignedIn = false
        let model = await model()
        #expect(model.choices.map(\.name) == ["work", "dev", "spare", "home", "main"])
        #expect(model.choices.map(model.canPick) == [true, true, false, false, false])
        #expect(model.picked == "work")
        model.picked = "home"
        #expect(model.picked == "work")
        accounts[2].isSignedIn = false
        #expect(model.picked == "dev", "signed out meanwhile")
        accounts[3].isSignedIn = true
        model.picked = "home"
        #expect(model.picked == "home")
    }

    @Test func theArrowsPassWhatCannotBePicked() async {
        let model = await model()
        for (offset, name) in [(-1, "home"), (1, "work"), (1, "dev"), (1, "dev"), (-1, "work")] {
            model.movePick(by: offset)
            #expect(model.picked == name)
        }
        accounts = [usage("main", 100), usage("work", 100)]
        model.movePick(by: 1)
        #expect(model.picked == nil && !model.canContinue)
    }

    /// It has reset only once its time passed, whether or not the next look came, or the account's usage shows the period
    /// after it. The chat can go on elsewhere all the same.
    @Test func aLimitResetsAtItsTime() async {
        let model = await model()
        #expect(model.ending == nil)
        now = fixedNow.addingTimeInterval(4799)
        #expect(model.ending == nil)
        now = fixedNow.addingTimeInterval(4800)
        #expect(model.ending == .reset)
        limit = nil
        #expect(model.ending == .reset && model.limit.account == "main" && model.canContinue)

        // Earlier than was said: the next period runs. Sources differ by minutes about one and the same.
        (now, limit) = (fixedNow, ChatLimit(account: "main", window: .fiveHour, resetsAt: fixedNow.addingTimeInterval(4800), stoppedMidTask: true))
        accounts[0].windows = [UsageWindow(kind: .fiveHour, usedPercent: 100, resetsAt: fixedNow.addingTimeInterval(4800 + 299))]
        #expect(model.ending == nil)
        accounts[0].windows = [UsageWindow(kind: .fiveHour, usedPercent: 2, resetsAt: fixedNow.addingTimeInterval(5 * 3600))]
        #expect(model.ending == .reset)
        limit = nil
        #expect(model.ending == .reset && model.canContinue)
        // Another window's, and another account's, say nothing of it.
        accounts[0].windows = [UsageWindow(kind: .sevenDay, usedPercent: 2, resetsAt: fixedNow.addingTimeInterval(90_000))]
        #expect(model.ending == .lifted)
    }

    /// Nothing says any more that the chat is at one, and its time has not come: another chat of the account works on past
    /// the full window, or what the chat said is over. It has not reset.
    @Test func aLimitIsLiftedBeforeItsTime() async {
        let model = await model()
        limit = nil
        #expect(model.ending == .lifted && model.limit.account == "main" && model.canContinue)
        let chat = chat
        self.chat = nil
        #expect(model.ending == nil, "a chat that is gone says nothing of its limit")
        self.chat = chat
        limit = ChatLimit(account: "main", window: .sevenDay, resetsAt: fixedNow.addingTimeInterval(90_000), stoppedMidTask: true)
        #expect(model.ending == nil && model.limit.window == .sevenDay)
        // The last one known counts, not the one the card opened with.
        now = fixedNow.addingTimeInterval(5000)
        limit = nil
        #expect(model.ending == .lifted && model.limit.window == .sevenDay)

        // Nothing known of when it resets.
        limit = ChatLimit(account: "main", window: nil, resetsAt: nil, stoppedMidTask: true)
        #expect(model.ending == nil && model.limit.window == nil)
        limit = nil
        #expect(model.ending == .lifted)
    }

    /// While the chat moves the card stays as it was.
    @Test func theEndingStaysWhileTheChatMoves() async {
        for ending in [ControlRoomText.LimitEnding.reset, .lifted] {
            (now, limit) = (fixedNow, ChatLimit(account: "main", window: .fiveHour, resetsAt: fixedNow.addingTimeInterval(4800), stoppedMidTask: true))
            let model = await model()
            limit = nil
            if ending == .reset { now = fixedNow.addingTimeInterval(4800) }
            let gate = TestGate()
            switcher.gate = { await gate.wait() }
            let (before, chat) = (switcher.moves.count, chat)
            let move = Task { await model.continue() }
            #expect(await yields { model.isMoving && self.switcher.moves.count == before + 1 })
            self.chat = nil
            #expect(model.ending == ending)
            gate.open()
            #expect(await move.value && model.ending == ending)
            self.chat = chat
        }
    }

    /// The pick stays while the usage moves; one that fills or is turned off meanwhile gives way to the best left.
    @Test func thePickHoldsUntilItCannot() async {
        let model = await model()
        accounts[2] = usage("work", 3)
        #expect(model.choices.first?.name == "work" && model.picked == "home")
        accounts[3] = usage("home", 100)
        #expect(model.picked == "work")
        accounts.remove(at: 2)
        #expect(model.picked == "dev")
    }

    @Test func withEveryOtherAccountFullNothingCanBeDone() async {
        accounts = [usage("main", 100), usage("work", 100)]
        let model = await model()
        #expect(model.choices.map(\.name) == ["work", "main"])
        #expect(model.picked == nil && !model.canContinue)
        #expect(await !model.continue())
        #expect(switcher.moves.isEmpty)
    }

    // MARK: The chat and its pane

    @Test func theCardFollowsTheChatUntilItMoves() async {
        let model = await model()
        #expect(model.pane == NewChatPane(number: 1, replaces: nil))
        chat?.slot = nil
        chat?.title = "Review"
        #expect(model.pane == pane && model.chat.title == "Review")
        limit = nil
        #expect(model.limit.account == "main", "its last limit is still what the card is about")

        #expect(await model.continue())
        #expect(switcher.moves.map(\.chat.title) == ["Review"])
        chat?.account = "home"
        pane = nil
        #expect(model.chat.account == "main" && model.pane == NewChatPane(number: 2, replaces: "api › Fix the limiter"))
    }

    @Test func aChatThatLeftTmuxIsNotMoved() async {
        let model = await model()
        chat = nil
        #expect(await !model.continue())
        #expect(model.error == "This chat no longer runs in Workdeck's tmux. The chat was not moved to home.")
        #expect(switcher.moves.isEmpty)
    }

    // MARK: Continue

    @Test func aSecondContinueDoesNothing() async throws {
        let model = await model()
        let gate = TestGate()
        switcher.gate = { await gate.wait() }
        let first = Task { await model.continue() }
        try #require(await yields { !switcher.moves.isEmpty })
        #expect(model.isMoving && !model.canContinue)
        // Nothing can be changed under the move.
        model.picked = "work"
        model.setsDefault = true
        #expect(model.picked == "home" && !model.setsDefault)
        let second = Task { await model.continue() }
        for _ in 0..<20 { await Task.yield() }
        gate.open()
        #expect(await first.value)
        #expect(await second.value, "the same move")
        #expect(await model.continue())
        #expect(switcher.moves.count == 1 && switcher.moves.first?.account == "home")
        #expect(!model.isMoving && !model.canContinue && model.error == nil)
        #expect(defaults.isEmpty)
    }

    @Test func theCheckboxSetsTheProjectsDefault() async {
        let model = await model()
        #expect(!model.setsDefault)
        model.setsDefault = true
        switcher.results = [.failure(.notEnded)]
        #expect(await !model.continue())
        #expect(defaults.isEmpty, "the chat still runs on main")
        #expect(model.setsDefault)
        #expect(await model.continue())
        #expect(defaults == ["home for c1 after 2"])
    }

    /// Nothing changed: the card says why, and Continue or another account may be tried.
    @Test func aRefusalCanBeTriedAgain() async {
        let model = await model()
        switcher.results = [.failure(.notLinked("home already has its own chat with this ID.")), .failure(.notEnded)]
        #expect(await !model.continue())
        #expect(model.error == "home already has its own chat with this ID. The chat was not moved to home.")
        #expect(model.command == nil && model.canContinue)
        model.picked = "work"
        #expect(model.error == nil)
        #expect(await !model.continue())
        #expect(model.error == "Workdeck could not end this chat's terminal, so it stays on main.")
        #expect(model.command == nil)
        #expect(await model.continue())
        #expect(model.error == nil)
        #expect(switcher.moves.map(\.account) == ["home", "work", "work"])
    }

    /// The chat has ended: a second Continue could only start it twice, so the command is what is left.
    @Test(arguments: [SwitchError.stillRunning(command: "claude --resume c1"), .notStarted(command: "claude --resume c1")])
    func pastTheEndOnlyTheCommandIsLeft(failure: SwitchError) async {
        let model = await model()
        model.setsDefault = true
        switcher.results = [.failure(failure)]
        #expect(await !model.continue())
        #expect(model.command == "claude --resume c1")
        #expect(model.error == ControlRoomText.limitSwitchError(failure, from: "main", to: "home"))
        #expect(model.error?.hasSuffix(":") == true)
        #expect(!model.canContinue && !model.isMoving)
        model.picked = "work"
        #expect(model.picked == "home" && model.error != nil)
        #expect(await !model.continue())
        #expect(switcher.moves.count == 1 && defaults.isEmpty)
    }

    /// Nobody knows whether it runs there: another Continue could start it twice, and so could a command.
    @Test func aStartNobodyKnowsOfIsTheEndToo() async {
        let model = await model()
        model.setsDefault = true
        switcher.results = [.failure(.startUnknown)]
        #expect(await !model.continue())
        #expect(model.error == ControlRoomText.limitSwitchError(.startUnknown, from: "main", to: "home") && model.command == nil)
        #expect(!model.canContinue && !model.isMoving)
        model.picked = "work"
        #expect(model.picked == "home" && model.error != nil)
        #expect(await !model.continue())
        #expect(switcher.moves.count == 1 && defaults.isEmpty)
        chat = nil
        #expect(model.chat.sessionID == "c1")
    }

    /// The card or the window goes: the move goes on, and the checkbox still counts.
    @Test func theMoveOutlivesTheCard() async throws {
        let gate = TestGate()
        switcher.gate = { await gate.wait() }
        weak var gone: LimitSwitchModel?
        do {
            let model = await model()
            model.setsDefault = true
            gone = model
            let press = Task { await model.continue() }
            try #require(await yields { !switcher.moves.isEmpty })
            press.cancel()
        }
        gate.open()
        try #require(await yields { !defaults.isEmpty })
        #expect(defaults == ["home for c1 after 1"])
        for _ in 0..<20 { await Task.yield() }
        #expect(gone == nil, "and then nothing keeps it")
    }

    // MARK: What is said first

    @Test(arguments: [ControlRoomPaneClose.Reason.draft, .sharedTerminal]) func aDraftOrASharedTerminalIsSaidFirst(reason: ControlRoomPaneClose.Reason) async {
        caution = reason
        let model = await model()
        #expect(model.caution == reason && model.canContinue)
        // Said already: Continue is the answer.
        #expect(await model.continue())
        #expect(switcher.moves.count == 1)
    }

    /// Typed since the card opened: said now, and only the next Continue moves the chat.
    @Test func whatCameSinceIsSaidBeforeAnythingEnds() async {
        let model = await model()
        #expect(model.caution == nil)
        caution = .draft
        #expect(await !model.continue())
        #expect(model.caution == .draft && model.error == nil && !model.isMoving && model.canContinue)
        #expect(switcher.moves.isEmpty)
        #expect(await model.continue())
        #expect(switcher.moves.count == 1)
    }

    /// In its first half minute at the limit a chat may still work: that is said, and Continue is the answer. It goes as the
    /// chat stops, and one that works again, or asks something, says so with no press.
    @Test func thatItWorksIsSaidWhileItDoes() async {
        chat?.isWorking = true
        caution = .working
        let model = await model()
        #expect(model.caution == .working)
        chat?.isWorking = false
        caution = nil
        #expect(model.caution == nil)
        chat?.isWaiting = true
        #expect(model.caution == .waitingForYou)
        chat?.isWaiting = false
        chat?.isWorking = true
        #expect(model.caution == .working)
        caution = .working
        #expect(await model.continue(), "said already")
        #expect(switcher.moves.map(\.chat.isWorking) == [true])
        #expect(model.caution == .working, "it stays as it was")
    }

    /// Another program in its terminal counts for more, and text in its box is said once it stopped.
    @Test func whatElseTheTerminalHoldsOutlastsTheWork() async {
        chat?.isWorking = true
        caution = .sharedTerminal
        let model = await model()
        #expect(model.caution == .sharedTerminal)
        chat?.isWorking = false
        #expect(model.caution == .sharedTerminal)
        caution = .draft
        #expect(await !model.continue())
        #expect(model.caution == .draft && switcher.moves.isEmpty)
    }

    /// It stopped as Continue was pressed: what was said holds no more, and nothing else is.
    @Test func aChatThatStopsAtThePressMoves() async {
        chat?.isWorking = true
        caution = .working
        let model = await model()
        cautionGate = { [unowned self] in
            chat?.isWorking = false
            caution = nil
        }
        #expect(await model.continue())
        #expect(model.caution == nil && switcher.moves.count == 1)
    }

    @Test func whatIsNotSoAnyMoreIsForgotten() async {
        caution = .draft
        let model = await model()
        caution = nil
        #expect(await model.continue())
        #expect(model.caution == nil && switcher.moves.count == 1)
    }

    /// Continue before the terminal was read: it waits for what there is to say.
    @Test func aPressBeforeTheReadingWaitsForIt() async throws {
        let gate = TestGate()
        cautionGate = { await gate.wait() }
        caution = .sharedTerminal
        let model = LimitSwitchModel(sources: sources, chat: chat!, limit: limit!)
        let press = Task { await model.continue() }
        try #require(await yields { cautionReads >= 2 })
        #expect(switcher.moves.isEmpty)
        gate.open()
        #expect(await !press.value)
        #expect(model.caution == .sharedTerminal && switcher.moves.isEmpty)
    }

    // MARK: Privacy

    @Test func theModelNeverPrintsWhatItHolds() async {
        let model = await model()
        switcher.results = [.failure(.notStarted(command: "cd '/p/secret' && claude --resume c1"))]
        _ = await model.continue()
        var text = ""
        dump(model, to: &text)
        for text in [text, "\(model)", String(reflecting: model)] {
            #expect(!text.contains("Review") && !text.contains("secret") && !text.contains("Workdeck ›"))
        }
    }

    @Test func theWordsSayWhatIsTrue() {
        let words = { ControlRoomText.limitSwitchError($0, from: "main", to: "work") }
        #expect(words(.notLinked("This chat's project folder no longer exists.")) == "This chat's project folder no longer exists. The chat was not moved to work.")
        #expect(words(.notEnded) == "Workdeck could not end this chat's terminal, so it stays on main.")
        #expect(words(.stillRunning(command: "x")) == "This chat's terminal is closed, but the chat still runs, so it was not started on work. Its history is safe. Once it has ended, continue it with:")
        #expect(words(.notStarted(command: "x")) == "This chat has ended on main, but could not be started on work. Its history is safe. Continue it with:")
        #expect(words(.startUnknown) == "This chat has ended on main, and Workdeck does not know whether it started on work. Its history is safe. Look in the Chats window before you continue it.")
    }
}
