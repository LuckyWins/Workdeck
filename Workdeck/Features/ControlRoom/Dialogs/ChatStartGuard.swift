import Foundation
import Observation
import OSLog

/// Keeps a chat from being started twice: two processes that write one transcript would spoil it. The one holder of
/// `ChatMoving.beginMoving`, shared by everything in Control Room that starts a chat again, so each sees the others'
/// starts, and the Chats window leaves those chats alone too, as `workdeck resume` does by the chat's lock. Observable: an
/// ended chat's bar shows its start until it is over.
@MainActor @Observable
final class ChatStartGuard {
    /// Between two looks for the new process of a chat that started; after a minute they are rare.
    static let reportInterval: Duration = .seconds(1)
    static let lateReportInterval: Duration = .seconds(30)

    private let tmux: any WorkdeckTmuxing
    private let controlRoom: ControlRoomController
    private let chats: any ChatMoving
    /// Those `workdeck resume` takes too; `nil` in tests that need none.
    private let locks: ChatStartLocks?
    private let sleep: (Duration) async -> Void
    /// The chats whose start is under way, by ID.
    private var starting: Set<String> = []
    /// The chats that started and have not reported from their new process, by ID (`finish`).
    private var releases: [String: Task<Void, Never>] = [:]
    /// The locks of those chats, by ID.
    @ObservationIgnored private var held: [String: ChatStartLock] = [:]

    init(
        tmux: any WorkdeckTmuxing,
        controlRoom: ControlRoomController,
        chats: any ChatMoving,
        locks: ChatStartLocks? = nil,
        sleep: @escaping (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.tmux = tmux
        self.controlRoom = controlRoom
        self.chats = chats
        self.locks = locks
        self.sleep = sleep
    }

    /// Whether Control Room is starting the chat, or has and its process has not reported yet.
    func isStarting(_ id: String) -> Bool {
        starting.contains(id) || releases[id] != nil
    }

    /// Every chat `isStarting` is `true` of.
    var startingIDs: Set<String> { starting.union(releases.keys) }

    /// Takes the chat for one start, until `cancel` or `finish`. `false`, and nothing is taken, while another start of it, the
    /// Chats window's or `workdeck resume`'s, is under way or has not reported yet. `takesOver` is for a move, which knows a
    /// process of the chat: a start of Control Room's has most likely reported then. The look for it goes on, in case the
    /// move starts nothing.
    func begin(_ id: String, takesOver: Bool) -> Bool {
        guard !starting.contains(id), takesOver || releases[id] == nil, lock(id) else { return false }
        guard chats.beginMoving(id) else {
            if releases[id] == nil { held[id] = nil }
            return false
        }
        starting.insert(id)
        return true
    }

    private func lock(_ id: String) -> Bool {
        // That of the start that is taken over goes on.
        guard held[id] == nil, let locks else { return true }
        switch locks.take(id) {
        case let .taken(lock): held[id] = lock
        case .busy: return false
        case .unavailable: WorkdeckLog.controlRoom.error("a chat is started without its lock")
        }
        return true
    }

    private func giveBack(_ id: String) {
        chats.finishMoving(id)
        held.removeValue(forKey: id)?.release()
    }

    /// Nothing was started: the chat may be opened again, once the start taken over, if one was, has reported.
    func cancel(_ id: String) {
        starting.remove(id)
        if releases[id] == nil { giveBack(id) }
    }

    /// The chat runs in a new session now, or may. It may be opened again once its new process reported, which makes it
    /// open there, or that session is gone (`isListed`: whether tmux listed it last). `claude` takes a moment to report,
    /// and until then the chat reads as not open: a click would start it a second time.
    func finish(_ id: String, whenGone isListed: @escaping () -> Bool) {
        starting.remove(id)
        releases[id]?.cancel()
        releases[id] = Task {
            var checks = 0
            while !Task.isCancelled, !controlRoom.isRunning(chat: id) {
                if await tmux.refresh(), !isListed() { break }
                await sleep(checks < 60 ? Self.reportInterval : Self.lateReportInterval)
                checks += 1
            }
            // The chat was started again since.
            guard !Task.isCancelled else { return }
            releases[id] = nil
            // A move that took it over has it until its own end.
            if !starting.contains(id) { giveBack(id) }
        }
    }
}
