import Foundation
import OSLog

/// Why a message did not go to a chat (control room part 3 spec §3, §4, §6a). The `Not sent:` line words them.
nonisolated enum NotSentReason: Equatable, Sendable, CaseIterable {
    /// Its session waits for an answer: typed text would land in its menu.
    case waitingForYou
    /// It does not run in Workdeck's tmux (or tmux is not installed), or its tmux session shows a newer chat now.
    case notInTmux
    /// It is no live chat any more.
    case ended
    /// Its pane could not be found, its mode or screen could not be read, or tmux failed while writing.
    case couldNotBeReached
    /// Its screen is not the empty prompt box: a menu, a screen caught changing, copy mode, anything not recognized.
    case busy
    /// Text is typed in its own prompt box; Workdeck leaves it as it is.
    case somethingTyped
}

/// Which chats a message went to, and why the others did not get it, in the order they were asked for. Its description
/// and mirror carry session IDs and reasons only.
nonisolated struct SendResult: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// Session IDs.
    var sent: [String] = []
    var notSent: [(String, NotSentReason)] = []

    static func == (lhs: SendResult, rhs: SendResult) -> Bool {
        lhs.sent == rhs.sent && lhs.notSent.elementsEqual(rhs.notSent) { $0.0 == $1.0 && $0.1 == $1.1 }
    }

    var description: String {
        "SendResult(sent: \(sent), notSent: \(notSent.map { "\($0.0): \($0.1)" }))"
    }

    var customMirror: Mirror {
        Mirror(self, children: ["sent": sent, "notSent": notSent.map { "\($0.0): \($0.1)" }], displayStyle: .struct)
    }
}

/// What the writer needs to know of a live chat right before it writes to it.
nonisolated struct WritableChat: Equatable, Sendable {
    var agent: AgentKind
    /// The chat's process, which finds its pane; `nil` when not known.
    var pid: Int32?
    /// Its session needs you: a permission prompt or a question is open, as the hooks last said.
    var isWaiting: Bool
    /// It is the chat one of Workdeck's tmux sessions shows now.
    var isInTmux: Bool
    /// The processes of the other live chats, of both agents (its own PID left out: Codex runs several chats in one
    /// process). One that runs in this chat's pane is a nested agent (`claude -p`, `codex exec` started from its
    /// terminal) or the chat that started it: the screen cannot tell which of them a write reaches.
    var otherProcesses: [Int32] = []
}

/// Writes into the chats that run in Workdeck's tmux (control room part 3 spec §6, §6a): a message pasted into an empty
/// prompt box, and an answer's keys, each only once the chat's screen shows what the write expects; on any doubt
/// nothing is written. A screen counts when two captures `captureGap` apart are recognized as the same screen (a
/// single one can catch a redraw; a working chat's spinner moves between them, its prompt box does not). A paste's
/// Enter waits for its own check (C47): two such captures that show the text where it should be, no menu over it;
/// else no Enter, and the text stays where it was pasted (never pasted again). A pane in tmux's copy mode is busy and
/// is left in it. One write runs at a time, a message going to its chats one after another;
/// tmux runs off the main actor (`TmuxChatTerminal`). The text and the screens live in memory for the call only: the
/// log names the action with counts and reasons, never text, screen lines, titles, names or session IDs.
@MainActor
final class ControlRoomWriter {
    /// Two captures this far apart must agree.
    static let captureGap: Duration = .milliseconds(100)
    /// How long a check after keys or a paste waits for the screen it expects (the screen redraws after a key).
    static let stepWait: Duration = .seconds(3)
    /// How long the check before a paste's Enter waits for the screen to show the text where it should be.
    static let enterWait: Duration = .seconds(2)
    /// The pause between two writes of an answer with no check between them (a several-choice answer's digits, the
    /// Enter after "Other"'s paste): Claude Code 2.1.352 takes keys that reach it together, as a busy chat reads them,
    /// as typed text, and a digit among them marks nothing.
    static let keyGap: Duration = .milliseconds(90)

    /// The live chat with this session ID; `nil` once it ended. Set by the controller that owns the writer.
    var chat: (String) -> WritableChat?
    private let terminal: () -> (any ChatTerminal)?
    private let sleep: @Sendable (Duration) async -> Void
    /// Seconds on a clock that only moves forward, for how long a check waits.
    private let uptime: () -> TimeInterval
    private let log: (String) -> Void
    /// The newest write asked for: the next one starts once it ends.
    private var lastWrite: Task<Void, Never>?

    /// `terminal`: Workdeck's tmux, or `nil` without tmux (every chat is then `notInTmux`), looked up at each write.
    init(
        chat: @escaping (String) -> WritableChat? = { _ in nil },
        terminal: @escaping () -> (any ChatTerminal)?,
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        log: @escaping (String) -> Void = { WorkdeckLog.controlRoom.notice("\($0, privacy: .public)") }
    ) {
        self.chat = chat
        self.terminal = terminal
        self.sleep = sleep
        self.uptime = uptime
        self.log = log
    }

    // MARK: Messages

    /// Pastes `text` and presses Enter in each chat, in the order given (a session ID given twice gets it once), when
    /// its prompt box is empty; skips a chat that waits for you, is not in Workdeck's tmux or ended. Enter goes once the
    /// box shows the text with no menu (`PasteField.promptBox`) and the chat still may be written to; otherwise the
    /// text stays in the box and the chat is `couldNotBeReached`. Never retried.
    /// `onEach` is called on the main actor as each chat is done, in that order, with its reason (`nil`: sent), so the
    /// `Not sent:` line fills in as answers come (spec §6a); the result holds them all.
    ///
    /// A blank text (nothing but whitespace once control characters are removed; the composer never sends one) reaches
    /// no chat and reads no screen: each chat is listed with the reason it is skipped for, else `couldNotBeReached`.
    func send(
        _ text: String, to sessionIDs: [String], onEach: @escaping @MainActor (String, NotSentReason?) -> Void = { _, _ in }
    ) async -> SendResult {
        await oneAtATime { [self] in
            let result = await deliver(text, to: sessionIDs, onEach: onEach)
            log(Self.logLine(result))
            return result
        }
    }

    private func deliver(
        _ text: String, to sessionIDs: [String], onEach: @MainActor (String, NotSentReason?) -> Void
    ) async -> SendResult {
        var seen: Set<String> = []
        let ids = sessionIDs.filter { seen.insert($0).inserted }
        let hasText = Self.hasText(text)
        let terminal = terminal()
        var result = SendResult()
        for id in ids {
            let reason = await deliver(text, hasText: hasText, to: id, terminal: terminal)
            if let reason {
                result.notSent.append((id, reason))
            } else {
                result.sent.append(id)
            }
            onEach(id, reason)
        }
        return result
    }

    /// `nil` once sent. The chat is read before anything, right before the paste, and once more before its Enter.
    private func deliver(_ text: String, hasText: Bool, to id: String, terminal: (any ChatTerminal)?) async -> NotSentReason? {
        let chat = chat(id)
        if let reason = Self.skipReason(chat, hasTerminal: terminal != nil) { return reason }
        guard hasText else { return .couldNotBeReached }
        guard let terminal, let chat, let pid = chat.pid else { return .notInTmux }
        guard let pane = await terminal.pane(forProcess: pid), await !sharesPane(pane, chat, terminal) else {
            return .couldNotBeReached
        }
        if let reason = await modeReason(pane, terminal) { return reason }
        guard let screen = await steadyScreen(pane, agent: chat.agent, terminal) else { return .couldNotBeReached }
        switch screen {
        case .promptEmpty: break
        case .promptWithDraft: return .somethingTyped
        default: return .busy
        }
        // While the screen was read the pane may have gone into copy mode, and the chat may have ended or come to wait:
        // the state is read last, so only the paste's own tmux calls come after it.
        if let reason = await modeReason(pane, terminal) { return reason }
        if let reason = Self.skipReason(self.chat(id), hasTerminal: true) { return reason }
        let agent = chat.agent
        let outcome = await terminal.paste(text, pane: pane) { [self] in
            await readyForEnter(message: id, pane: pane, agent: agent, terminal)
        }
        switch outcome {
        case .sent: return nil
        // Pasted but not submitted stays in the box: never pasted again. A text of control characters only is nothing.
        case .pastedNotSubmitted, .failed, .empty: return .couldNotBeReached
        }
    }

    /// The check before a message's Enter: the box holds it with no menu, and the chat may still be written to (a hook
    /// may have come since the paste: it ended or waits for you).
    private func readyForEnter(message id: String, pane: String, agent: AgentKind, _ terminal: any ChatTerminal) async -> Bool {
        guard await readyForEnter(.promptBox, pane: pane, agent: agent, terminal) else { return false }
        return Self.skipReason(chat(id), hasTerminal: true) == nil
    }

    /// Why a chat is skipped as it stands: ended, waiting, or not in Workdeck's tmux (or no tmux at all).
    private static func skipReason(_ chat: WritableChat?, hasTerminal: Bool) -> NotSentReason? {
        guard let chat else { return .ended }
        if chat.isWaiting { return .waitingForYou }
        guard chat.isInTmux, chat.pid != nil, hasTerminal else { return .notInTmux }
        return nil
    }

    /// Something but whitespace is left once control characters are removed.
    private static func hasText(_ text: String) -> Bool {
        ChatTerminalCommands.pasteable(text).contains { !$0.isWhitespace }
    }

    // MARK: Answers

    /// Runs `steps` in a Claude Code chat in Workdeck's tmux: the first check must hold on the screen as it is, each
    /// check after keys or a paste waits up to `stepWait` for its screen, and a paste's Enter waits for its own check
    /// (its `PasteField`). Stops at the first check that fails, a key or a paste that fails, a paste's Enter not
    /// pressed, copy mode or a pane not found, and answers `false`; nothing is written after a failed check.
    /// Steps that do not start with a check of a named screen (`notPermission` is not one), and a paste of a blank text
    /// (as `send` has it), are refused before anything is read or written; no steps is `false`. The chat's waiting state is not asked: the screen decides (the words
    /// after `No…` go to a chat the hooks may still say waits).
    func answer(_ steps: [ChatStep], sessionID: String) async -> Bool {
        guard !steps.isEmpty else { return false }
        return await oneAtATime { [self] in
            let stop = await run(steps, sessionID: sessionID)
            if let stop {
                log("answer: stopped at step \(stop.step + 1) of \(steps.count): \(stop.reason.rawValue)")
            } else {
                log("answer: \(steps.count) steps done")
            }
            return stop == nil
        }
    }

    /// Why an answer stopped, for the log.
    private enum AnswerStop: String {
        case unchecked = "no check first"
        case blank = "blank text"
        case unreachable = "not a Claude Code chat in Workdeck's tmux"
        case noPane = "no pane"
        case sharedPane = "pane shared with another chat"
        case screen
        case copyMode = "copy mode"
        case unknownMode = "mode unknown"
        case keys = "keys failed"
        case paste = "paste failed"
        case unsubmitted = "not submitted"
    }

    /// `nil` when every step ran.
    private func run(_ steps: [ChatStep], sessionID: String) async -> (step: Int, reason: AnswerStop)? {
        // The first check must name the screen it expects: "anything but this menu" holds almost anywhere.
        guard case .expect(let first)? = steps.first else { return (0, .unchecked) }
        if case .notPermission = first { return (0, .unchecked) }
        for (index, step) in steps.enumerated() {
            if case .paste(let text, _) = step, !Self.hasText(text) { return (index, .blank) }
        }
        guard let chat = chat(sessionID), chat.agent == .claudeCode, chat.isInTmux, let pid = chat.pid,
              let terminal = terminal() else { return (0, .unreachable) }
        guard let pane = await terminal.pane(forProcess: pid) else { return (0, .noPane) }
        if await sharesPane(pane, chat, terminal) { return (0, .sharedPane) }
        var hasWritten = false
        // The step before was a write: the next one waits `keyGap`, so the two never reach the chat together.
        var wroteLast = false
        for (index, step) in steps.enumerated() {
            switch step {
            case .expect(let expectation):
                guard await waitFor(expectation, pane: pane, agent: chat.agent, terminal,
                                    within: hasWritten ? Self.stepWait : .zero) else { return (index, .screen) }
                wroteLast = false
            case .keys(let keys):
                if wroteLast { await sleep(Self.keyGap) }
                if let reason = await modeStop(pane, terminal) { return (index, reason) }
                guard await terminal.send(keys: keys, pane: pane) else { return (index, .keys) }
                hasWritten = true
                wroteLast = true
            case .paste(let text, let field):
                if wroteLast { await sleep(Self.keyGap) }
                wroteLast = true
                if let reason = await modeStop(pane, terminal) { return (index, reason) }
                let agent = chat.agent
                let outcome = await terminal.paste(text, pane: pane) { [self] in
                    await readyForEnter(field, pane: pane, agent: agent, terminal)
                }
                switch outcome {
                case .sent: break
                case .pastedNotSubmitted: return (index, .unsubmitted)
                case .failed, .empty: return (index, .paste)
                }
                hasWritten = true
            }
        }
        return nil
    }

    private func modeStop(_ pane: String, _ terminal: any ChatTerminal) async -> AnswerStop? {
        switch await terminal.isInMode(pane: pane) {
        case false?: nil
        case true?: .copyMode
        case nil: .unknownMode
        }
    }

    /// Whether two captures `captureGap` apart read as the same screen and it is the one expected.
    private func waitFor(
        _ expectation: ScreenExpectation, pane: String, agent: AgentKind, _ terminal: any ChatTerminal, within budget: Duration
    ) async -> Bool {
        await waitFor(pane, terminal, within: budget) { lines in
            let screen = ChatScreen.recognize(lines, agent: agent)
            return expectation.matches(screen) ? screen : nil
        }
    }

    /// The check before a paste's Enter (C47): the pane is in no mode, and within `enterWait` two captures agree that
    /// the text waits in `field` (`ChatScreen.holdingPaste`).
    private func readyForEnter(_ field: PasteField, pane: String, agent: AgentKind, _ terminal: any ChatTerminal) async -> Bool {
        guard await modeReason(pane, terminal) == nil else { return false }
        return await waitFor(pane, terminal, within: Self.enterWait) { ChatScreen.holdingPaste($0, agent: agent, in: field) }
    }

    /// Whether two captures `captureGap` apart are both accepted (`accepts` gives the screen, `nil` for one that is not)
    /// as the same screen; the screen redraws after a write, so captures go on, each against the one before, until
    /// `budget` is spent on the uptime clock or as many captures were made as fit in it (`budget / captureGap + 1`),
    /// whichever comes first. At least two are made; a capture that fails ends the check.
    private func waitFor(
        _ pane: String, _ terminal: any ChatTerminal, within budget: Duration, accepts: ([String]) -> ChatScreen?
    ) async -> Bool {
        let deadline = uptime() + Self.seconds(budget)
        let captures = Self.captures(within: budget)
        guard let first = await terminal.capture(pane: pane) else { return false }
        var previous = accepts(first)
        for made in 2...captures {
            await sleep(Self.captureGap)
            guard let lines = await terminal.capture(pane: pane) else { return false }
            let current = accepts(lines)
            if let current, current == previous { return true }
            guard made < captures, uptime() < deadline else { return false }
            previous = current
        }
        return false
    }

    /// The most captures a check makes within `budget`: two for a check of the screen as it is.
    static func captures(within budget: Duration) -> Int {
        max(2, Int(budget / captureGap) + 1)
    }

    // MARK: Permission menus

    /// The permission menu a Claude Code chat in Workdeck's tmux shows now, when it asks about the call given (its tool,
    /// and a `Bash` command's text or an `Edit`/`Write` file's name; `PermissionMenu.shows`); `nil` on any doubt. Reads
    /// only: two captures that agree.
    func readPermission(sessionID: String, tool: String, command: String?, fileName: String?) async -> PermissionMenu? {
        guard let chat = chat(sessionID), chat.agent == .claudeCode, chat.isInTmux, let pid = chat.pid,
              let terminal = terminal(), let pane = await terminal.pane(forProcess: pid),
              await !sharesPane(pane, chat, terminal),
              case .permission(let menu)? = await steadyScreen(pane, agent: chat.agent, terminal),
              menu.shows(tool: tool, command: command, fileName: fileName) else { return nil }
        return menu
    }

    /// The prompt screen a chat in Workdeck's tmux shows now (two captures that agree, `.unknown` when they differ);
    /// `nil` on any doubt, a pane in copy mode included. Reads only, and not one at a time with the writes: a reading
    /// during a paste sees a draft, which only makes closing ask.
    func readComposer(sessionID: String) async -> ChatScreen? {
        guard let chat = chat(sessionID), let (pane, terminal) = await paneToRead(chat, while: { true }) else { return nil }
        return await steadyScreen(pane, agent: chat.agent, terminal)
    }

    /// The pane of a chat in Workdeck's tmux that runs no other chat and is in no mode; `nil` on any doubt, and as soon
    /// as it is not wanted any more, asked before each call.
    private func paneToRead(_ chat: WritableChat, while isWanted: () -> Bool) async -> (pane: String, terminal: any ChatTerminal)? {
        guard chat.isInTmux, let pid = chat.pid, let terminal = terminal(),
              isWanted(), let pane = await terminal.pane(forProcess: pid),
              isWanted(), await !sharesPane(pane, chat, terminal),
              isWanted(), await terminal.isInMode(pane: pane) == .some(false) else { return nil }
        return (pane, terminal)
    }

    // MARK: A reached plan limit

    /// Whether a Claude Code chat in Workdeck's tmux shows that it waits at its plan limit (`UsageLimitLine`; dialogs
    /// spec §5): two captures `captureGap` apart both show the line; `false` on any doubt. Reads only, and like
    /// `readComposer` not one at a time with the writes, so it never holds one up. Once `isWanted` says no (the window
    /// closed) no further call is made. The screen's lines stay here.
    func showsUsageLimit(sessionID: String, while isWanted: () -> Bool = { true }) async -> Bool {
        guard let chat = chat(sessionID), chat.agent == .claudeCode,
              let (pane, terminal) = await paneToRead(chat, while: isWanted),
              isWanted(), let first = await terminal.capture(pane: pane), UsageLimitLine.isShown(in: first) else { return false }
        await sleep(Self.captureGap)
        guard isWanted(), let second = await terminal.capture(pane: pane) else { return false }
        return UsageLimitLine.isShown(in: second)
    }

    // MARK: Reading the screen

    /// Whether another live chat's process runs in `pane` too (`WritableChat.otherProcesses`: a nested agent, or the
    /// chat that started it), so the screen cannot tell which of them a write reaches; `true` when the panes cannot be
    /// listed. Asked once the chat's pane is found, before its screen is read.
    private func sharesPane(_ pane: String, _ chat: WritableChat, _ terminal: any ChatTerminal) async -> Bool {
        guard !chat.otherProcesses.isEmpty else { return false }
        guard let panes = await terminal.panes(forProcesses: chat.otherProcesses) else { return true }
        return panes.values.contains(pane)
    }

    /// The screen two captures `captureGap` apart agree on; `.unknown` when they differ, `nil` when one failed.
    private func steadyScreen(_ pane: String, agent: AgentKind, _ terminal: any ChatTerminal) async -> ChatScreen? {
        guard let first = await screen(pane, agent: agent, terminal) else { return nil }
        await sleep(Self.captureGap)
        guard let second = await screen(pane, agent: agent, terminal) else { return nil }
        return first == second ? first : .unknown
    }

    private func screen(_ pane: String, agent: AgentKind, _ terminal: any ChatTerminal) async -> ChatScreen? {
        guard let lines = await terminal.capture(pane: pane) else { return nil }
        return ChatScreen.recognize(lines, agent: agent)
    }

    /// `busy` in copy mode, `couldNotBeReached` when the mode cannot be told.
    private func modeReason(_ pane: String, _ terminal: any ChatTerminal) async -> NotSentReason? {
        switch await terminal.isInMode(pane: pane) {
        case false?: nil
        case true?: .busy
        case nil: .couldNotBeReached
        }
    }

    // MARK: One at a time

    /// Runs `work` once every write asked for before it has ended: a message's paste, its check and its Enter, or an
    /// answer's keys, are never interleaved with another write.
    private func oneAtATime<T: Sendable>(_ work: @escaping @MainActor () async -> T) async -> T {
        let previous = lastWrite
        let task = Task { @MainActor in
            await previous?.value
            return await work()
        }
        lastWrite = Task { @MainActor in _ = await task.value }
        return await task.value
    }

    // MARK: Log

    /// `send: sent to 2 of 4 chats; not sent: waitingForYou 1, busy 1`: counts and reasons only.
    static func logLine(_ result: SendResult) -> String {
        let total = result.sent.count + result.notSent.count
        var line = "send: sent to \(result.sent.count) of \(total) chats"
        let counts = NotSentReason.allCases.compactMap { reason -> String? in
            let count = result.notSent.count { $0.1 == reason }
            return count > 0 ? "\(reason) \(count)" : nil
        }
        if !counts.isEmpty {
            line += "; not sent: " + counts.joined(separator: ", ")
        }
        return line
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}
