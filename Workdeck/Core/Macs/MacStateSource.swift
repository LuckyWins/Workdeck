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

    /// `nil` while it cannot be told yet: `changed` once it can.
    private let state: () -> MacState?
    private let clock: any Clock<Duration>
    /// Runs for `pause` after each sending.
    private var resting: Task<Void, Never>?
    /// Something changed meanwhile.
    private var isLate = false

    init(state: @escaping () -> MacState?, clock: any Clock<Duration> = ContinuousClock()) {
        (self.state, self.clock) = (state, clock)
    }

    /// The sessions, their titles or tmux may have changed.
    func changed() {
        guard isWatched else { return }
        guard let new = state(), new != sent else { return }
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
    /// A server that is gone may fail every listing, and each asks tmux twice.
    static let failurePause: Duration = .seconds(10)

    /// tmux was listed again.
    var onListed: (() -> Void)?

    private let sessions: () -> [ClaudeSession]
    private let titles: () -> [String: String]
    private let hooks: () -> (claude: Bool, codex: Bool)
    private let tmux: any WorkdeckTmuxing
    private let clock: any Clock<Duration>
    /// A chat that goes on in another process may be in another session.
    private struct Run: Hashable {
        var session: String
        var pid: Int32?
    }
    /// Those in no tmux session of a listing made since they came.
    private var outside: Set<Run> = []
    private var isListing = false
    /// A listing since the launch succeeded or failed.
    private var wasListed = false

    init(sessions: @escaping () -> [ClaudeSession], titles: @escaping () -> [String: String],
         hooks: @escaping () -> (claude: Bool, codex: Bool), tmux: any WorkdeckTmuxing, clock: any Clock<Duration> = ContinuousClock()) {
        (self.sessions, self.titles, self.hooks, self.tmux, self.clock) = (sessions, titles, hooks, tmux, clock)
    }

    /// `nil` before tmux was listed once, or failed to be: chats without their session would read as gone from tmux there.
    func state() -> MacState? {
        let titles = titles(), hooks = hooks(), hasTmux = tmux.isAvailable
        var unnamed: Set<Run> = []
        let chats = sessions().map { session in
            let name = hasTmux ? tmux.sessionName(for: session) : nil
            if name == nil { unnamed.insert(Run(session: session.id, pid: session.pid)) }
            return MacChat(session, title: titles[session.id], tmuxSession: name)
        }
        outside.formIntersection(unnamed)
        if hasTmux, !wasListed || !unnamed.isSubset(of: outside) { list(for: unnamed) }
        guard wasListed || !hasTmux else { return nil }
        return MacState(chats: chats, hasTmux: hasTmux, hasClaudeHooks: hooks.claude, hasCodexHooks: hooks.codex)
    }

    private func list(for unnamed: Set<Run>) {
        guard !isListing else { return }
        isListing = true
        Task {
            // One that failed tells nothing: the next change asks again, after a while.
            let isKnown = await tmux.refresh(), isFirst = !wasListed
            wasListed = true
            if isKnown {
                isListing = false
                outside.formUnion(unnamed)
            }
            if isKnown || isFirst { onListed?() }
            guard !isKnown else { return }
            try? await clock.sleep(for: Self.failurePause)
            isListing = false
        }
    }
}

extension VisitorsController {
    /// What the Macs that see this one get of it (other Macs spec §4): the chats its own notch has, so none of an agent that is
    /// off, told again as the notch's change, and a terminal for each in Workdeck's tmux. The blank ones go last and bare: a pane
    /// there keeps its place by them, and the list names them; the notch and its alerts leave them out.
    func share(claude: ClaudeCodeController, codex: CodexController, notch: NotchComposer, tmux: any WorkdeckTmuxing) {
        hasSession = { name in await tmux.refresh() ? tmux.isListed(name) : nil }
        let (claudeChats, codexChats) = (claude.sessions, codex.sessions)
        let reader = MacStateReader(
            sessions: {
                let open = (claude.settings.isEnabled ? claudeChats.openSessions : []) + (codex.settings.isEnabled ? codexChats.openSessions : [])
                return open.filter { !$0.isBlank } + open.filter(\.isBlank)
            },
            titles: { claudeChats.titles.titles.merging(codexChats.titles.titles) { first, _ in first } },
            hooks: { (claudeChats.isHooksConnected, codexChats.isHooksConnected) },
            tmux: tmux)
        let source = MacStateSource(state: { reader.state() })
        reader.onListed = { [weak source] in source?.changed() }
        states = source
        notch.onSessionsMayHaveChanged = { source.changed() }
    }
}
