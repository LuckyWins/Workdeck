import Foundation
import Observation

/// What the limit card reads and moves the chat with. The app's come from the grid, the accounts, their limits and the
/// Chats window's settings; tests make them up.
struct LimitSwitchSources {
    /// The chat as it is now; `nil` once it runs in Workdeck's tmux no more.
    var chat: () -> ChatToMove?
    /// The limit it is at now.
    var limit: () -> ChatLimit?
    /// The accounts that are on.
    var accounts: () -> [AccountUsage]
    var now: () -> Date
    /// The pane a chat that no pane shows would go to; `nil`: it opens in Terminal.
    var pane: () -> NewChatPane?
    /// What the card says before the chat's terminal ends; read from the terminal now.
    var caution: (ChatToMove) async -> ControlRoomPaneClose.Reason?
    var switcher: any AccountSwitching
    /// Opens new chats of the chat's project on the account from now on.
    var setDefaultAccount: (_ account: String, _ chat: ChatToMove) async -> Void
}

/// The limit card (dialogs spec §5): the accounts to continue a chat with, which is picked, what to know first, and the
/// move. The chat's title and the command are in memory only, while the card is open; the descriptions leave them out. A
/// move runs to its end even when the card goes away meanwhile, and until then nothing here can be changed.
@MainActor @Observable
final class LimitSwitchModel: CustomStringConvertible, CustomReflectable {
    // MARK: The chat

    /// As it is now, until it moves; then as it was.
    var chat: ChatToMove { (isSettled ? nil : sources.chat()) ?? lastChat }
    /// The limit it reached, as it was last known: another window may hold it since the card opened.
    var limit: ChatLimit {
        if !isSettled, let limit = sources.limit() { lastLimit = limit }
        return lastLimit
    }
    /// How the limit ended while the card is open; `nil` while the chat is at it. That nothing says any more that it is at
    /// one is no reset: another chat of the account may work on past the full window.
    var ending: ControlRoomText.LimitEnding? {
        if isSettled, let lastEnding { return lastEnding }
        if hasReset { return .reset }
        return !isSettled && sources.limit() == nil && sources.chat() != nil ? .lifted : nil
    }
    /// Its time passed, or the account's usage shows the period after it.
    private var hasReset: Bool {
        let limit = limit
        guard let resetsAt = limit.resetsAt else { return false }
        // Sources differ by minutes about when one period ends.
        let next = resetsAt.addingTimeInterval(UsageSnapshot.samePeriodTolerance)
        let windows = sources.accounts().first { $0.name == limit.account }?.windows ?? []
        return resetsAt <= now || windows.contains { $0.kind == limit.window && $0.resetsAt > next }
    }
    /// Where it goes on: in its own pane, else the one Open would take, with the chat that gives way; `nil`: in Terminal.
    var pane: NewChatPane? { isSettled ? lastPane : currentPane }
    /// What the limits' resets count from.
    var now: Date { sources.now() }

    private var lastChat: ChatToMove
    /// Kept as it is read, and drawn as the sources change: nothing to redraw for.
    @ObservationIgnored private var lastLimit: ChatLimit
    private var lastEnding: ControlRoomText.LimitEnding?
    private var lastPane: NewChatPane?
    /// The move began, and did not leave the chat as it was: what the card shows is what it was about.
    private var isSettled: Bool { isMoving || hasMoved || hasEnded }

    private var currentPane: NewChatPane? {
        chat.slot.map { NewChatPane(number: $0 + 1, replaces: nil) } ?? sources.pane()
    }

    // MARK: The accounts

    /// The accounts that are on: those to pick from, the most left first and one whose limits are not known last; then a
    /// full one, one nobody is signed in to, and the chat's own.
    var choices: [AccountChoice] {
        let accounts = sources.accounts()
        let own = chat.account
        // The chat's own is left out of the comparison: none can be continued with it.
        let others = AccountChoice.all(accounts: accounts.filter { $0.name != own }, now: sources.now())
        let known = others.filter { $0.level != .full && $0.usedPercent != nil }.sorted { ($0.usedPercent ?? 0) < ($1.usedPercent ?? 0) }
        return known + others.filter { $0.usedPercent == nil && $0.isSignedIn } + others.filter { $0.level == .full }
            + others.filter { !$0.isSignedIn }
            + AccountChoice.all(accounts: accounts.filter { $0.name == own }, now: sources.now())
    }

    func canPick(_ choice: AccountChoice) -> Bool {
        choice.name != chat.account && choice.level != .full && choice.isSignedIn
    }

    /// The one with the most left at first; it stays while its usage changes, until it is full, signed out or off. `nil` when none can
    /// be picked.
    var picked: String? {
        get {
            if isSettled { return pickedAccount }
            let free = choices.filter(canPick)
            return free.contains { $0.name == pickedAccount } ? pickedAccount : AccountChoice.firstPick(in: free)
        }
        set {
            guard !isSettled, choices.contains(where: { $0.name == newValue && canPick($0) }) else { return }
            pickedAccount = newValue
            error = nil
        }
    }
    private var pickedAccount: String?

    /// ↑↓: picks the account `offset` from the picked one among those that can be, held at both ends.
    func movePick(by offset: Int) {
        let free = choices.filter(canPick)
        guard let index = free.firstIndex(where: { $0.name == picked }) else { return }
        let next = free[min(max(index + offset, 0), free.count - 1)].name
        if next != picked { picked = next }
    }

    /// "Open Workdeck's new chats on work from now on".
    var setsDefault: Bool {
        get { wantsDefault }
        set {
            guard !isSettled else { return }
            wantsDefault = newValue
        }
    }
    private var wantsDefault = false

    // MARK: The move

    /// What ends with the chat's terminal beside the chat, or is lost: said before Continue. That it works or asks something
    /// goes as the chat does; the rest is as its terminal was last read.
    var caution: ControlRoomPaneClose.Reason? {
        if isSettled || readCaution == .sharedTerminal { return readCaution }
        let chat = chat
        if chat.isWaiting { return .waitingForYou }
        if chat.isWorking { return .working }
        return readCaution == .working || readCaution == .waitingForYou ? nil : readCaution
    }
    private var readCaution: ControlRoomPaneClose.Reason?
    /// Why the last Continue did not move the chat, and what is true now, until another one or another pick.
    private(set) var error: String?
    /// With `error`, once the chat has ended: what continues it by hand.
    private(set) var command: String?
    private(set) var isMoving = false
    private var hasMoved = false
    /// The chat ended where it was, and is not known to run on the other account: only closing the card is left.
    private(set) var hasEnded = false

    var canContinue: Bool { !isSettled && picked != nil }

    @ObservationIgnored private let sources: LimitSwitchSources
    @ObservationIgnored private var moving: Task<Bool, Never>?
    @ObservationIgnored private var reading: Task<Void, Never>?

    init(sources: LimitSwitchSources, chat: ChatToMove, limit: ChatLimit) {
        self.sources = sources
        lastChat = chat
        lastLimit = limit
        pickedAccount = AccountChoice.firstPick(in: choices.filter(canPick))
        reading = Task { [weak self] in
            let caution = await sources.caution(chat)
            // Continue reads it again, and counts.
            guard let self, moving == nil else { return }
            readCaution = caution
        }
    }

    /// Moves the chat to the picked account and answers whether it runs there. One move at a time and one from a card:
    /// pressed again, it is the same move. `false` as well when the terminal holds something the card has not said yet:
    /// it says so now (`caution`), nothing has changed, and the next press moves the chat. After an `error` that
    /// left the chat where it was (`canContinue`) it can be tried again.
    @discardableResult
    func `continue`() async -> Bool {
        if let moving { return await moving.value }
        guard canContinue, let target = picked else { return false }
        guard let chat = sources.chat() else {
            error = ControlRoomText.limitSwitchError(.notLinked(ControlRoomText.limitNotInTmux), from: self.chat.account, to: target)
            return false
        }
        // As the card shows it now, whatever comes while the chat moves.
        (lastChat, lastLimit, lastEnding, lastPane) = (chat, limit, ending, currentPane)
        pickedAccount = target
        error = nil
        let told = caution
        readCaution = told
        isMoving = true
        // Holds the model: the card or the window may go meanwhile.
        let task = Task { await move(chat, to: target, told: told) }
        moving = task
        return await task.value
    }

    /// `told`: the caution the card showed as Continue was pressed.
    private func move(_ chat: ChatToMove, to target: String, told: ControlRoomPaneClose.Reason?) async -> Bool {
        readCaution = await sources.caution(chat)
        var failure: SwitchError?
        if readCaution == nil || readCaution == told {
            switch await sources.switcher.move(chat, to: target) {
            case .success:
                if wantsDefault { await sources.setDefaultAccount(target, chat) }
                hasMoved = true
                isMoving = false
                return true
            case let .failure(error):
                failure = error
            }
        }
        error = failure.map { ControlRoomText.limitSwitchError($0, from: chat.account, to: target) }
        command = failure?.command
        hasEnded = failure?.leavesChatWhereItWas == false
        isMoving = false
        moving = nil
        return false
    }

    /// Waits for the reading of the terminal the card opened with; for tests.
    func settle() async { await reading?.value }

    nonisolated var description: String { "LimitSwitchModel" }
    nonisolated var customMirror: Mirror { Mirror(self, children: []) }
}
