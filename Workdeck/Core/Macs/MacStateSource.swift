import Foundation

/// When this Mac's chats go out to the Macs that see it (other Macs spec §4): at once when a chat comes, goes, or changes its
/// status, title or tmux session, else once in `pause` at most.
final class MacStateSource {
    static let pause: Duration = .seconds(1)

    /// A state to send.
    var onState: ((MacState) -> Void)?
    /// A link is ready. Without one nothing is worked out.
    var isWatched = false {
        didSet {
            guard isWatched != oldValue else { return }
            if isWatched {
                changed()
            } else {
                (sent, isLate) = (nil, false)
                resting?.cancel()
                resting = nil
            }
        }
    }
    /// The last one, while watched. A link that gets ready later begins with it.
    private(set) var sent: MacState?

    private let state: () -> MacState
    private let clock: any Clock<Duration>
    /// Runs for `pause` after each sending.
    private var resting: Task<Void, Never>?
    /// Something changed meanwhile.
    private var isLate = false

    init(state: @escaping () -> MacState, clock: any Clock<Duration> = ContinuousClock()) {
        (self.state, self.clock) = (state, clock)
    }

    /// The sessions, their titles or tmux may have changed.
    func changed() {
        guard isWatched else { return }
        let new = state()
        guard new != sent else { return }
        guard resting == nil || Self.marks(new) != sent.map(Self.marks) else {
            isLate = true
            return
        }
        (sent, isLate) = (new, false)
        rest()
        // Last: whoever hears it may end the watching.
        onState?(new)
    }

    private func rest() {
        resting?.cancel()
        resting = Task { [weak self, clock] in
            guard (try? await clock.sleep(for: Self.pause)) != nil, !Task.isCancelled, let self else { return }
            resting = nil
            // Read anew, so what goes out is how it is now.
            if isLate { changed() }
        }
    }

    /// What does not wait.
    private struct Mark: Hashable, DescribedByType {
        var type: String { "mark" }
        var session: String
        var status: SessionStatus
        var title: String?
        var tmuxSession: String?
    }

    private static func marks(_ state: MacState) -> Set<Mark> {
        Set(state.chats.map { Mark(session: $0.session, status: $0.status, title: $0.title, tmuxSession: $0.tmuxSession) })
    }
}

/// Puts this Mac's state together. Which tmux session a chat runs in is known from the last listing, which may be older than the
/// chat: for a chat that is in none tmux is listed once more.
final class MacStateReader {
    /// tmux was listed again.
    var onListed: (() -> Void)?

    private let sessions: () -> [ClaudeSession]
    private let titles: () -> [String: String]
    private let hooks: () -> (claude: Bool, codex: Bool)
    private let tmux: any WorkdeckTmuxing
    /// A chat that goes on in another process may be in another session.
    private struct Run: Hashable {
        var session: String
        var pid: Int32?
    }
    /// Those in no tmux session of a listing made since they came.
    private var outside: Set<Run> = []
    private var isListing = false

    init(sessions: @escaping () -> [ClaudeSession], titles: @escaping () -> [String: String],
         hooks: @escaping () -> (claude: Bool, codex: Bool), tmux: any WorkdeckTmuxing) {
        (self.sessions, self.titles, self.hooks, self.tmux) = (sessions, titles, hooks, tmux)
    }

    func state() -> MacState {
        let titles = titles(), hooks = hooks(), hasTmux = tmux.isAvailable
        var unnamed: Set<Run> = []
        let chats = sessions().map { session in
            let name = hasTmux ? tmux.sessionName(for: session) : nil
            if name == nil { unnamed.insert(Run(session: session.id, pid: session.pid)) }
            return MacChat(session, title: titles[session.id], tmuxSession: name)
        }
        outside.formIntersection(unnamed)
        if hasTmux, !unnamed.isSubset(of: outside) { list(for: unnamed) }
        return MacState(chats: chats, hasTmux: hasTmux, hasClaudeHooks: hooks.claude, hasCodexHooks: hooks.codex)
    }

    private func list(for unnamed: Set<Run>) {
        guard !isListing else { return }
        isListing = true
        Task {
            // One that failed tells nothing: the next change asks again.
            let isKnown = await tmux.refresh()
            isListing = false
            guard isKnown else { return }
            outside.formUnion(unnamed)
            onListed?()
        }
    }
}
