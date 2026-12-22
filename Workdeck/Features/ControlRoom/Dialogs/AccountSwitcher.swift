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

    var description: String { "ChatToMove(\(sessionID))" }
    var customMirror: Mirror {
        Mirror(self, children: ["sessionID": sessionID, "slot": slot as Any, "account": account, "isMidTask": isMidTask],
               displayStyle: .struct)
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

    /// The command to offer for copying.
    var command: String? {
        switch self {
        case .notLinked, .notEnded: nil
        case let .stillRunning(command), let .notStarted(command): command
        }
    }

    var description: String {
        switch self {
        case .notLinked: "notLinked"
        case .notEnded: "notEnded"
        case .stillRunning: "stillRunning"
        case .notStarted: "notStarted"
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
    /// While a chat moves the Chats window does not open it.
    func setMoving(_ isMoving: Bool, chat id: String)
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

    private let tmux: any WorkdeckTmuxing
    private let controlRoom: ControlRoomController
    private let grid: ControlRoomGridController
    private let chats: any ChatMoving
    /// The accounts that are on.
    private let accounts: () -> [ClaudeInstance]
    private let sleep: (Duration) async -> Void
    private let log: (String) -> Void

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
        // Only a known process can be seen to be gone.
        guard let process = controlRoom.process(ofChat: chat.sessionID, inTmuxSession: chat.tmuxSession) else {
            throw .notLinked(ControlRoomText.limitNoProcess)
        }
        guard grid.beginMove(of: chat.tmuxSession, in: chat.slot, as: chat.sessionID) else {
            throw .notLinked(ControlRoomText.limitPaneBusy)
        }
        defer { grid.finishMove(of: chat.tmuxSession) }
        chats.setMoving(true, chat: chat.sessionID)
        defer { chats.setMoving(false, chat: chat.sessionID) }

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

        // The terminal may run another chat since (`/clear`), or this one another process.
        guard controlRoom.process(ofChat: chat.sessionID, inTmuxSession: chat.tmuxSession) == process,
              await grid.endForMove(chat.tmuxSession) else { throw .notEnded }
        // Another one may have taken the chat up meanwhile, from a terminal.
        guard await hasEnded(process), !controlRoom.isRunning(chat: chat.sessionID) else {
            throw .stillRunning(command: command)
        }
        // A worktree's folder has its branch's name, which tmux's arguments never hold: the command goes there itself.
        let directory = URL(filePath: GitCheckout.repositoryPath(of: cwd))
        guard let session = await tmux.run(tmuxCommand, baseName: chat.sessionID, in: directory) else {
            throw .notStarted(command: command)
        }
        await controlRoom.chatMoved(chat.sessionID, to: session)
    }

    /// Whether the process left within `endWait`. Counted in checks, so a Mac that sleeps meanwhile does not use the time
    /// up.
    private func hasEnded(_ process: ChatProcess) async -> Bool {
        for _ in 0..<Int(Self.endWait / Self.endCheckInterval) {
            if !controlRoom.isRunning(process) { return true }
            await sleep(Self.endCheckInterval)
        }
        return !controlRoom.isRunning(process)
    }
}
