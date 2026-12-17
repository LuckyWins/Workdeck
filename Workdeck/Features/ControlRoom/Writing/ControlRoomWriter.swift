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
}

/// Writes into the chats that run in Workdeck's tmux (control room part 3 spec §6, §6a): a message pasted into an empty
/// prompt box, and an answer's keys, each only once the chat's screen shows what the write expects; on any doubt
/// nothing is written. A screen counts when two captures `captureGap` apart are recognized as the same screen (a
/// single one can catch a redraw; a working chat's spinner moves between them, its prompt box does not). A pane in tmux's
/// copy mode is busy and is left in it. One write runs at a time, a message going to its chats one after another;
/// tmux runs off the main actor (`TmuxChatTerminal`). The text and the screens live in memory for the call only: the
/// log names the action with counts and reasons, never text, screen lines, titles, names or session IDs.
@MainActor
final class ControlRoomWriter {
    /// Two captures this far apart must agree.
    static let captureGap: Duration = .milliseconds(100)
    /// How long a check after keys or a paste waits for the screen it expects (the screen redraws after a key).
    static let stepWait: Duration = .seconds(3)

    /// The live chat with this session ID; `nil` once it ended. Set by the controller that owns the writer.
    var chat: (String) -> WritableChat?
    private let terminal: () -> (any ChatTerminal)?
    private let sleep: @Sendable (Duration) async -> Void
    private let now: () -> Date
    private let log: (String) -> Void
    /// The newest write asked for: the next one starts once it ends.
    private var lastWrite: Task<Void, Never>?

    /// `terminal`: Workdeck's tmux, or `nil` without tmux (every chat is then `notInTmux`), looked up at each write.
    init(
        chat: @escaping (String) -> WritableChat? = { _ in nil },
        terminal: @escaping () -> (any ChatTerminal)?,
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        now: @escaping () -> Date = { Date() },
        log: @escaping (String) -> Void = { WorkdeckLog.controlRoom.notice("\($0, privacy: .public)") }
    ) {
        self.chat = chat
        self.terminal = terminal
        self.sleep = sleep
        self.now = now
        self.log = log
    }

    // MARK: Messages

    /// Pastes `text` and presses Enter in each chat, in the order given (a session ID given twice gets it once), when
    /// its prompt box is empty; skips a chat that waits for you, is not in Workdeck's tmux or ended. Never retried.
    func send(_ text: String, to sessionIDs: [String]) async -> SendResult {
        await oneAtATime { [self] in
            let result = await deliver(text, to: sessionIDs)
            log(Self.logLine(result))
            return result
        }
    }

    private func deliver(_ text: String, to sessionIDs: [String]) async -> SendResult {
        var seen: Set<String> = []
        let ids = sessionIDs.filter { seen.insert($0).inserted }
        var result = SendResult()
        // The composer never sends a blank message: nothing reaches a chat, and no screen is read.
        guard ChatTerminalCommands.pasteable(text).contains(where: { !$0.isWhitespace }) else {
            result.notSent = ids.map { ($0, .couldNotBeReached) }
            return result
        }
        let terminal = terminal()
        for id in ids {
            if let reason = await deliver(text, to: id, terminal: terminal) {
                result.notSent.append((id, reason))
            } else {
                result.sent.append(id)
            }
        }
        return result
    }

    /// `nil` once sent.
    private func deliver(_ text: String, to id: String, terminal: (any ChatTerminal)?) async -> NotSentReason? {
        if let reason = skipReason(id) { return reason }
        guard let terminal, let chat = chat(id), let pid = chat.pid else { return .notInTmux }
        guard let pane = await terminal.pane(forProcess: pid) else { return .couldNotBeReached }
        if let reason = await modeReason(pane, terminal) { return reason }
        guard let screen = await steadyScreen(pane, agent: chat.agent, terminal) else { return .couldNotBeReached }
        switch screen {
        case .promptEmpty: break
        case .promptWithDraft: return .somethingTyped
        default: return .busy
        }
        // The chat may have ended, or come to wait, while its screen was read; the pane may have gone into copy mode.
        if let reason = skipReason(id) { return reason }
        if let reason = await modeReason(pane, terminal) { return reason }
        switch await terminal.paste(text, pane: pane) {
        case .sent: return nil
        // Pasted but not submitted stays in the box: never pasted again. A text of control characters only is nothing.
        case .pastedNotSubmitted, .failed, .empty: return .couldNotBeReached
        }
    }

    /// Why a chat is skipped as it stands: ended, waiting, or not in Workdeck's tmux.
    private func skipReason(_ id: String) -> NotSentReason? {
        guard let chat = chat(id) else { return .ended }
        if chat.isWaiting { return .waitingForYou }
        guard chat.isInTmux, chat.pid != nil else { return .notInTmux }
        return nil
    }

    // MARK: Answers

    /// Runs `steps` in a Claude Code chat in Workdeck's tmux: the first check must hold on the screen as it is, each
    /// check after keys or a paste waits up to `stepWait` for its screen. Stops at the first check that fails, a key or
    /// a paste that fails, copy mode or a pane not found, and answers `false`; nothing is written after a failed check.
    /// Steps that do not start with a check are refused. The chat's waiting state is not asked: the screen decides
    /// (the words after `No…` go to a chat the hooks may still say waits).
    func answer(_ steps: [ChatStep], sessionID: String) async -> Bool {
        await oneAtATime { [self] in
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
        case unreachable = "not a Claude Code chat in Workdeck's tmux"
        case noPane = "no pane"
        case screen
        case copyMode = "copy mode"
        case unknownMode = "mode unknown"
        case keys = "keys failed"
        case paste = "paste failed"
    }

    /// `nil` when every step ran.
    private func run(_ steps: [ChatStep], sessionID: String) async -> (step: Int, reason: AnswerStop)? {
        guard case .expect? = steps.first else { return (0, .unchecked) }
        guard let chat = chat(sessionID), chat.agent == .claudeCode, chat.isInTmux, let pid = chat.pid,
              let terminal = terminal() else { return (0, .unreachable) }
        guard let pane = await terminal.pane(forProcess: pid) else { return (0, .noPane) }
        var hasWritten = false
        for (index, step) in steps.enumerated() {
            switch step {
            case .expect(let expectation):
                guard await waitFor(expectation, pane: pane, agent: chat.agent, terminal,
                                    within: hasWritten ? Self.stepWait : .zero) else { return (index, .screen) }
            case .keys(let keys):
                if let reason = await modeStop(pane, terminal) { return (index, reason) }
                guard await terminal.send(keys: keys, pane: pane) else { return (index, .keys) }
                hasWritten = true
            case .paste(let text):
                if let reason = await modeStop(pane, terminal) { return (index, reason) }
                guard await terminal.paste(text, pane: pane) == .sent else { return (index, .paste) }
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

    /// Whether two captures `captureGap` apart read as the same screen and it is the one expected; after keys the
    /// screen redraws, so captures go on, each against the one before, until `budget` is spent. At least two are made.
    private func waitFor(
        _ expectation: ScreenExpectation, pane: String, agent: AgentKind, _ terminal: any ChatTerminal, within budget: Duration
    ) async -> Bool {
        let deadline = now().addingTimeInterval(Self.seconds(budget))
        guard var previous = await screen(pane, agent: agent, terminal) else { return false }
        while true {
            await sleep(Self.captureGap)
            guard let current = await screen(pane, agent: agent, terminal) else { return false }
            if current == previous, expectation.matches(current) { return true }
            guard now() < deadline else { return false }
            previous = current
        }
    }

    // MARK: Permission menus

    /// The permission menu a Claude Code chat in Workdeck's tmux shows now, when it asks about the call given (its tool,
    /// and a `Bash` command's text or an `Edit`/`Write` file's name; `PermissionMenu.shows`); `nil` on any doubt. Reads
    /// only: two captures that agree.
    func readPermission(sessionID: String, tool: String, command: String?, fileName: String?) async -> PermissionMenu? {
        guard let chat = chat(sessionID), chat.agent == .claudeCode, chat.isInTmux, let pid = chat.pid,
              let terminal = terminal(), let pane = await terminal.pane(forProcess: pid),
              case .permission(let menu)? = await steadyScreen(pane, agent: chat.agent, terminal),
              menu.shows(tool: tool, command: command, fileName: fileName) else { return nil }
        return menu
    }

    // MARK: Reading the screen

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

    /// Runs `work` once every write asked for before it has ended: a message's paste and its Enter, or an answer's
    /// keys, are never interleaved with another write.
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
