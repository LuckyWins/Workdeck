import Foundation
import OSLog

/// A Claude Code chat in Workdeck's tmux to continue on another account (dialogs spec §5). The title and the project are
/// for the card's words only: the descriptions leave them out.
nonisolated struct ChatToMove: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    var sessionID: String
    /// The tmux session it runs in.
    var tmuxSession: String
    /// The pane that shows it, counted from 0; `nil` when none does.
    var slot: Int?
    /// The account it runs on.
    var account: String
    /// Its turn has not ended: it goes on with "Continue." there.
    var isMidTask: Bool
    var project: String
    var title: String?
    /// It waits for an answer, which its terminal takes along.
    var isWaiting = false
    /// It works still, as a chat may for a moment at its limit: its terminal stops it.
    var isWorking = false

    var description: String { "ChatToMove(\(sessionID))" }
    var customMirror: Mirror {
        Mirror(self, children: [
            "sessionID": sessionID, "slot": slot as Any, "account": account, "isMidTask": isMidTask, "isWaiting": isWaiting, "isWorking": isWorking,
        ], displayStyle: .struct)
    }
}

/// Where a move stopped, and so what is true now. The words and the command can name a folder: they are for the card only,
/// and the descriptions leave them out.
nonisolated enum SwitchError: Error, Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// A check or the link failed, for the reason given: the chat was left as it was.
    case notLinked(String)
    /// Its terminal did not end: the chat goes on where it was.
    case notEnded
    /// Its terminal is gone, and a process still runs the chat: nothing was started. `command` continues it once that one
    /// has ended.
    case stillRunning(command: String)
    /// The chat has ended, and did not start on the other account. `command` starts it there.
    case notStarted(command: String)
    /// The chat has ended, and tmux does not say whether it started on the other account. No command: run beside a chat
    /// that did start, it would be a second writer.
    case startUnknown

    /// The chat goes on where it was, so the move can be tried again. After any other a second try could start it twice.
    var leavesChatWhereItWas: Bool {
        switch self {
        case .notLinked, .notEnded: true
        case .stillRunning, .notStarted, .startUnknown: false
        }
    }

    /// The command to offer for copying.
    var command: String? {
        switch self {
        case .notLinked, .notEnded, .startUnknown: nil
        case let .stillRunning(command), let .notStarted(command): command
        }
    }

    var description: String {
        switch self {
        case .notLinked: "notLinked"
        case .notEnded: "notEnded"
        case .stillRunning: "stillRunning"
        case .notStarted: "notStarted"
        case .startUnknown: "startUnknown"
        }
    }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .enum) }
}

/// A process as told from a later one that took its PID.
nonisolated struct ChatProcess: Equatable, Sendable {
    let pid: Int32
    let startedAt: Date
}

/// Moves a chat to another account. `AccountSwitcher`; tests use fakes.
@MainActor
protocol AccountSwitching: AnyObject {
    func move(_ chat: ChatToMove, to account: String) async -> Result<Void, SwitchError>
}

/// The chats on disk as the Chats window knows them, for a move. `ChatsController`; tests use fakes.
@MainActor
protocol ChatMoving: AnyObject {
    /// The chat `id` as the account `account` has it, its own or linked there; read from the disk now.
    func chat(_ id: String, on account: String) async -> ChatSummary?
    /// Checks the chat's folder and transcript as they are now, and links it into `target` unless it is there already;
    /// what kept it from it, else `nil`.
    func prepare(_ chat: ChatSummary, toContinueOn target: ClaudeInstance) -> ChatLaunchError?
    /// Keeps the Chats window from opening the chat until `finishMoving`. `false`, and nothing is kept, while the window is
    /// opening it.
    func beginMoving(_ id: String) -> Bool
    func finishMoving(_ id: String)
}

/// Continues a chat on another account, in its pane (dialogs spec §5): links it there, ends its terminal, waits until
/// its process is gone, and only then starts `claude --resume` in a new session of Workdeck's tmux. Two processes that
/// write one transcript would spoil it, so each step waits for the one before, and a doubt starts nothing. A process is
/// never killed: ending its terminal asks it to leave, and one that stays keeps its chat. A move runs to its end once
/// begun, whatever becomes of the card or the window. Titles, folders and the command are never logged.
@MainActor
final class AccountSwitcher: AccountSwitching {
    /// `kill-session` answers before `claude` has left: it writes the last of its transcript first.
    static let endWait: Duration = .seconds(10)
    static let endCheckInterval: Duration = .milliseconds(100)
    /// For a terminal tmux does not say it ended.
    static let refusedWait: Duration = .seconds(2)
    /// Between two looks for the new process of a chat that moved; after a minute they are rare.
    static let reportInterval: Duration = .seconds(1)
    static let lateReportInterval: Duration = .seconds(30)

    private let tmux: any WorkdeckTmuxing
    private let controlRoom: ControlRoomController
    private let grid: ControlRoomGridController
    private let chats: any ChatMoving
    /// The accounts that are on.
    private let accounts: () -> [ClaudeInstance]
    private let sleep: (Duration) async -> Void
    private let log: (String) -> Void
    /// The chats that moved and have not reported from their new process, by ID (`release`).
    private var releases: [String: Task<Void, Never>] = [:]

    init(
        tmux: any WorkdeckTmuxing,
        controlRoom: ControlRoomController,
        grid: ControlRoomGridController,
        chats: any ChatMoving,
        accounts: @escaping () -> [ClaudeInstance],
        sleep: @escaping (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        log: @escaping (String) -> Void = { WorkdeckLog.controlRoom.notice("\($0, privacy: .public)") }
    ) {
        self.tmux = tmux
        self.controlRoom = controlRoom
        self.grid = grid
        self.chats = chats
        self.accounts = accounts
        self.sleep = sleep
        self.log = log
    }

    func move(_ chat: ChatToMove, to account: String) async -> Result<Void, SwitchError> {
        // A task of its own, begun at once: a caller that is cancelled does not cut the move short.
        await Task.immediate {
            do throws(SwitchError) {
                try await run(chat, to: account)
                log("moved a chat to another account")
                return .success(())
            } catch {
                log("moving a chat to another account stopped: \(error)")
                return .failure(error)
            }
        }.value
    }

    private func run(_ chat: ChatToMove, to account: String) async throws(SwitchError) {
        guard tmux.isAvailable else { throw .notLinked(TmuxSettingText.caption(tmuxAvailable: false)) }
        guard let target = accounts().first(where: { $0.name == account }) else {
            throw .notLinked(ChatStartError.accountMissing(account).message)
        }
        // Only a known process can be seen to be gone. The chat may also have ended since the card opened.
        guard let process = controlRoom.process(ofChat: chat.sessionID, inTmuxSession: chat.tmuxSession) else {
            throw .notLinked(controlRoom.isWithoutProcess(chat: chat.sessionID) ? ControlRoomText.limitNoProcess : ControlRoomText.limitNotInTmux)
        }
        if let refusal = grid.beginMove(of: chat.tmuxSession, in: chat.slot, as: chat.sessionID) {
            throw .notLinked(ControlRoomText.limitRefusal(refusal))
        }
        defer { grid.finishMove(of: chat.tmuxSession) }
        guard chats.beginMoving(chat.sessionID) else { throw .notLinked(ControlRoomText.limitBeingOpened) }
        releases.removeValue(forKey: chat.sessionID)?.cancel()
        /// Set once the chat may run in a new session: whether tmux listed it last.
        var isListed: (() -> Bool)?
        defer {
            if let isListed {
                release(chat.sessionID, whenGone: isListed)
            } else {
                chats.finishMoving(chat.sessionID)
            }
        }

        // The folder is the one the transcript is filed under, not the one the chat may have gone to since: `--resume`
        // looks for it there.
        guard let summary = await chats.chat(chat.sessionID, on: chat.account), let cwd = summary.cwd else {
            throw .notLinked(ControlRoomText.limitNoTranscript)
        }
        if let error = chats.prepare(summary, toContinueOn: target) { throw .notLinked(error.message) }
        let folder = URL(filePath: cwd)
        let prompt = chat.isMidTask ? "Continue." : nil
        guard let command = ShellCommand.claude(target, in: folder, resuming: chat.sessionID),
              let tmuxCommand = ShellCommand.claude(target, in: folder, resuming: chat.sessionID, prompt: prompt, trueColorInTmux: true)
        else { throw .notLinked(ChatLaunchError.unsafeID.message) }

        // The chat may have ended since, or its terminal run another one (`/clear`).
        guard controlRoom.process(ofChat: chat.sessionID, inTmuxSession: chat.tmuxSession) == process else {
            throw .notLinked(ControlRoomText.limitNotInTmux)
        }
        // tmux can end a terminal and not say so: whether the chat stays, its process tells.
        let isClosed = await grid.endForMove(chat.tmuxSession)
        guard await hasEnded(process, within: isClosed ? Self.endWait : Self.refusedWait) else {
            throw isClosed ? .stillRunning(command: command) : .notEnded
        }
        grid.dropQuestion(about: chat.tmuxSession)
        // Another process may have taken the chat up meanwhile, from a terminal.
        guard !controlRoom.isRunning(chat: chat.sessionID) else { throw .stillRunning(command: command) }
        // A worktree's folder has its branch's name, which tmux's arguments never hold: the command goes there itself.
        let directory = URL(filePath: GitCheckout.repositoryPath(of: cwd))
        let start = ChatTerminalStart(tmux: tmux, panes: grid, sleep: sleep)
        switch await start.run(tmuxCommand, baseName: chat.sessionID, in: directory) {
        case let .started(session):
            isListed = { [tmux] in tmux.isListed(session) }
            await controlRoom.chatMoved(chat.sessionID, to: session)
        case .notStarted:
            throw .notStarted(command: command)
        case let .unknown(isListedNow):
            isListed = isListedNow
            throw .startUnknown
        }
    }

    /// Lets the Chats window open the chat again once its new process reported, which makes it open there, or its new
    /// session is gone. `claude` takes a moment to report, and until then the chat reads as not open: a click would start
    /// it a second time.
    private func release(_ id: String, whenGone isListed: @escaping () -> Bool) {
        releases[id] = Task {
            var checks = 0
            while !Task.isCancelled, !controlRoom.isRunning(chat: id) {
                if await tmux.refresh(), !isListed() { break }
                await sleep(checks < 60 ? Self.reportInterval : Self.lateReportInterval)
                checks += 1
            }
            // The chat's next move took it over.
            guard !Task.isCancelled else { return }
            releases[id] = nil
            chats.finishMoving(id)
        }
    }

    /// Whether the process left within `limit`. Counted in checks, so a Mac that sleeps meanwhile does not use the time
    /// up.
    private func hasEnded(_ process: ChatProcess, within limit: Duration) async -> Bool {
        for _ in 0..<Int(limit / Self.endCheckInterval) {
            if !controlRoom.isRunning(process) { return true }
            await sleep(Self.endCheckInterval)
        }
        return !controlRoom.isRunning(process)
    }
}
