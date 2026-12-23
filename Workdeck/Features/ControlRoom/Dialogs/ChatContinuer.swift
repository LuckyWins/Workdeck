import Foundation
import OSLog

/// A Claude Code chat that ended, to go on (past chats spec §3), on an account that has it.
nonisolated struct ChatToContinue: Equatable, Sendable {
    var sessionID: String
    var account: String
}

/// Why a chat was not continued, in the card's words; the descriptions give the case only.
nonisolated enum ChatContinueError: Error, Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    case tmuxMissing
    /// Main's session hooks are not connected: Workdeck cannot tell what still runs, and offers no chat.
    case noHooks
    case accountMissing(String)
    case chatMissing
    /// The session hooks of an account that has the chat are not connected: it may run there, and Workdeck would not know.
    case hooksMissing(String)
    /// Another start of it, the Chats window's too, is under way or has not reported yet, or it runs by now.
    case beingOpened
    /// tmux has a session named for it, with this name, and no chat is known to run there: it may.
    case alreadyInTmux(String)
    /// A `claude` the store does not know may run it.
    case unknownProcess
    /// Its folder or its transcript is not as it should be.
    case notPrepared(ChatLaunchError)
    case notStarted
    /// tmux does not say whether the chat started.
    case startUnknown

    var message: String {
        switch self {
        case .tmuxMissing: ChatStartError.tmuxMissing.message
        case .noHooks: "Needs session hooks: connect them in Settings"
        case let .accountMissing(name): ChatStartError.accountMissing(name).message
        case .chatMissing: ControlRoomText.limitNoTranscript
        case let .hooksMissing(account):
            """
            Workdeck cannot tell whether this chat runs on \(account): its session hooks are not connected. \
            You can continue it from the Chats window.
            """
        case .beingOpened: "This chat is being opened already."
        case let .alreadyInTmux(session):
            "This chat may still run in Workdeck's tmux, so it was not started again. To see it: workdeck attach --session \(session)"
        case .unknownProcess:
            "A Claude Code that Workdeck does not know runs in this chat's folder and may be this chat. Quit it there, then try again."
        case let .notPrepared(error): error.message
        case .notStarted: "The chat did not start in Workdeck's tmux."
        case .startUnknown: "Workdeck does not know whether the chat started. Look for it in the list before you continue it again."
        }
    }

    var description: String {
        switch self {
        case .tmuxMissing: "tmuxMissing"
        case .noHooks: "noHooks"
        case .accountMissing: "accountMissing"
        case .chatMissing: "chatMissing"
        case .hooksMissing: "hooksMissing"
        case .beingOpened: "beingOpened"
        case .alreadyInTmux: "alreadyInTmux"
        case .unknownProcess: "unknownProcess"
        case .notPrepared: "notPrepared"
        case .notStarted: "notStarted"
        case .startUnknown: "startUnknown"
        }
    }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .enum) }
}

/// Continues chats that ended. `ChatContinuer`; tests use fakes.
@MainActor
protocol ChatContinuing: AnyObject {
    /// `takesKeyboard`: its pane gets the keyboard, unless the keyboard moves meanwhile.
    func continueChat(_ chat: ChatToContinue, in target: PaneTarget, takesKeyboard: Bool) async -> Result<Void, ChatContinueError>
}

/// Continues a chat that ended (past chats spec §3, "Continuing"): keeps its pane, checks its folder and transcript, and
/// starts `claude --resume` in a new session of Workdeck's tmux, whatever Run Terminal chats in tmux says. A chat that is
/// being started, runs by then or may run is not started beside itself. Once begun it runs to its end, whatever becomes of
/// the window. Titles, folders and the command are never logged.
@MainActor
final class ChatContinuer: ChatContinuing {
    /// For a `claude` the store does not know. Another chat's is one for a moment too, as it starts, until its hooks tell of
    /// it, and as it leaves.
    static let unknownWait: Duration = .seconds(3)

    private let tmux: any WorkdeckTmuxing
    private let controlRoom: ControlRoomController
    private let panes: any PaneReserving
    private let chats: any ChatMoving
    private let starts: ChatStartGuard
    /// The accounts that are on.
    private let accounts: () -> [ClaudeInstance]
    /// Those whose session hooks are not connected, on or off, read now.
    private let accountsWithoutHooks: () async -> Set<String>
    private let processes: any ClaudeProcessLooking
    private let sleep: (Duration) async -> Void
    private let log: (String) -> Void

    init(
        tmux: any WorkdeckTmuxing,
        controlRoom: ControlRoomController,
        panes: any PaneReserving,
        chats: any ChatMoving,
        starts: ChatStartGuard,
        accounts: @escaping () -> [ClaudeInstance],
        accountsWithoutHooks: @escaping () async -> Set<String>,
        processes: any ClaudeProcessLooking,
        sleep: @escaping (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        log: @escaping (String) -> Void = { WorkdeckLog.controlRoom.notice("\($0, privacy: .public)") }
    ) {
        self.tmux = tmux
        self.controlRoom = controlRoom
        self.panes = panes
        self.chats = chats
        self.starts = starts
        self.accounts = accounts
        self.accountsWithoutHooks = accountsWithoutHooks
        self.processes = processes
        self.sleep = sleep
        self.log = log
    }

    func continueChat(_ chat: ChatToContinue, in target: PaneTarget, takesKeyboard: Bool) async -> Result<Void, ChatContinueError> {
        // A task of its own, begun at once: a caller that is cancelled does not cut the start short.
        await Task.immediate {
            do throws(ChatContinueError) {
                try await run(chat, in: target, takesKeyboard: takesKeyboard)
                log("continued a chat on \(chat.account)")
                return .success(())
            } catch {
                log("continuing a chat on \(chat.account) stopped: \(error)")
                return .failure(error)
            }
        }.value
    }

    private func run(_ chat: ChatToContinue, in target: PaneTarget, takesKeyboard: Bool) async throws(ChatContinueError) {
        let id = chat.sessionID
        guard tmux.isAvailable else { throw .tmuxMissing }
        guard let account = accounts().first(where: { $0.name == chat.account }) else { throw .accountMissing(chat.account) }
        guard starts.begin(id, takesOver: false) else { throw .beingOpened }
        /// Set once the chat may run in a new session: whether tmux listed it last.
        var isListed: (() -> Bool)?
        defer {
            if let isListed {
                starts.finish(id, whenGone: isListed)
            } else {
                starts.cancel(id)
            }
        }
        panes.reserve(target, for: id, takesKeyboard: takesKeyboard)
        defer { panes.release(id) }

        // `claude` tells of its end before it has left: it may still write the last of its transcript.
        if let process = controlRoom.lastProcess(ofChat: id) {
            let limit = AccountSwitcher.endWait
            guard await AccountSwitcher.hasEnded(within: limit, sleep: sleep, isRunning: { controlRoom.isLeaving(process) })
            else { throw .beingOpened }
        }
        // The folder is the one the transcript is filed under: `--resume` looks for it there.
        guard let summary = await chats.chat(id, on: account.name), let cwd = summary.cwd else { throw .chatMissing }
        if let unseen = PastChatList.unseen(summary, on: await accountsWithoutHooks()) { throw .hooksMissing(unseen) }
        if let error = chats.prepare(summary, toContinueOn: account) { throw .notPrepared(error) }
        guard let command = ShellCommand.claude(account, in: URL(filePath: cwd), resuming: id, trueColorInTmux: true) else {
            throw .notPrepared(.unsafeID)
        }
        // Asked on a listing made now: another process may have taken the chat up meanwhile, from a terminal, or run it in tmux
        // since before Workdeck started. A listing that failed cannot tell. The server is started first, as the chat's start
        // would do: one whose socket's file is gone reads as none, and comes back with its sessions.
        guard await tmux.startServer() else { throw .notStarted }
        try await checkTmux(for: id)
        // Then the processes themselves: a `claude` from before its hooks were connected is in no store.
        var waited = false
        guard await AccountSwitcher.hasEnded(within: Self.unknownWait, sleep: sleep, isRunning: {
            let mayRun = await processes.mayRun(chat: id, in: cwd, besides: controlRoom.claudeProcesses, startedIn: tmux.unreportedPanes)
            waited = waited || mayRun
            return mayRun
        }) else { throw .unknownProcess }
        // The one waited for may be this chat, known by now. A `workdeck resume` begun meanwhile has its session, and may have no
        // `claude` yet.
        if waited { try await checkTmux(for: id) }
        // A worktree's folder has its branch's name, which tmux's arguments never hold: the command goes there itself.
        let directory = URL(filePath: ProjectFolder.repositoryPath(of: cwd))
        switch await ChatTerminalStart(tmux: tmux, panes: panes, sleep: sleep).run(command, baseName: id, in: directory) {
        case let .started(session):
            isListed = { [tmux] in tmux.isListed(session) }
            await controlRoom.chatMoved(id, to: session)
        case .notStarted:
            throw .notStarted
        case let .unknown(isListedNow):
            isListed = isListedNow
            // The card says to look for it in the list: if it did start, it is there from its first report, under its title.
            Task { await controlRoom.chatMoved(id, to: id) }
            throw .startUnknown
        }
    }

    /// Lists tmux anew, and stops at a chat that is known to run by now or may run in a session named for it.
    private func checkTmux(for id: String) async throws(ChatContinueError) {
        guard await tmux.refresh() else { throw .notStarted }
        guard !controlRoom.isRunning(chat: id) else { throw .beingOpened }
        if let session = controlRoom.unknownTmuxSession(ofChat: id) { throw .alreadyInTmux(session) }
    }
}
