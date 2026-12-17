import Foundation

/// The titles of the listed chats, for the notch's rows and alerts. Memory only: a title is display-only and never
/// stored or logged. Reads are blocking file reads, so they run in a detached task, one at a time per session.
@MainActor
final class SessionTitles: CustomStringConvertible, CustomReflectable {
    /// New events re-read a title at most this often.
    static let minimumInterval: TimeInterval = 5
    /// How long a chat without a title is read again on the list's changes (the store's minute tick among them) after
    /// its last event: Claude Code writes the title after the answer, maybe after the turn's last hook.
    static let untitledRetryWindow: TimeInterval = 5 * 60
    /// How long an alert waits for a title that is not read yet.
    static let alertWait: Duration = .milliseconds(500)

    private struct Entry {
        var lastReadAt: Date?
        var readEventAt: Date?
        var isReading = false
        /// Tells this read from an earlier one of the same session that finishes late.
        var token = UUID()
    }

    private struct Waiter {
        let continuation: CheckedContinuation<Void, Never>
        let timeout: Task<Void, Never>
    }

    private let clock: () -> Date
    private let read: @Sendable (ClaudeSession) -> String?
    private let onListed: (Set<String>) -> Void
    private var entries: [String: Entry] = [:]
    private var waiters: [String: [UUID: Waiter]] = [:]
    /// Every read still running, by its token: also those of sessions that left, so `settle` waits for them too.
    private var tasks: [UUID: Task<Void, Never>] = [:]

    /// Titles are display-only: the description and the mirror leave them out.
    var description: String { "SessionTitles(\(titles.count))" }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .class) }

    /// A title was found, changed or dropped.
    var onChange: (() -> Void)?
    private(set) var titles: [String: String] = [:]

    /// `onListed` hears the listed sessions' IDs on every update, so the reader can forget the others.
    init(
        clock: @escaping () -> Date = Date.init,
        read: @escaping @Sendable (ClaudeSession) -> String?,
        onListed: @escaping (Set<String>) -> Void = { _ in }
    ) {
        self.clock = clock
        self.read = read
        self.onListed = onListed
    }

    func update(_ sessions: [ClaudeSession]) {
        let ids = Set(sessions.map(\.id))
        for id in entries.keys where !ids.contains(id) {
            entries[id] = nil
            wake(id)
        }
        titles = titles.filter { ids.contains($0.key) }
        onListed(ids)
        for session in sessions where isDue(session) {
            startRead(session)
        }
    }

    /// The cached title, else the read in flight (or a new one) for up to `limit`, then what is cached.
    func title(waitingFor session: ClaudeSession, upTo limit: Duration = alertWait) async -> String? {
        if let title = titles[session.id] { return title }
        if entries[session.id]?.isReading != true {
            startRead(session)
        }
        await wait(for: session.id, upTo: limit)
        return titles[session.id]
    }

    /// Returns when no read is running, those of sessions that left included (for tests).
    func settle() async {
        while let task = tasks.values.first {
            await task.value
        }
    }

    /// A new session; after the interval, one with new events, or one still without a title shortly after its last
    /// event.
    private func isDue(_ session: ClaudeSession) -> Bool {
        guard let entry = entries[session.id] else { return true }
        guard !entry.isReading, let lastReadAt = entry.lastReadAt, let readEventAt = entry.readEventAt else { return false }
        let now = clock()
        guard now.timeIntervalSince(lastReadAt) >= Self.minimumInterval else { return false }
        if session.lastEventAt > readEventAt { return true }
        return titles[session.id] == nil && now.timeIntervalSince(session.lastEventAt) <= Self.untitledRetryWindow
    }

    private func startRead(_ session: ClaudeSession) {
        let id = session.id
        let token = UUID()
        entries[id] = Entry(lastReadAt: clock(), readEventAt: session.lastEventAt, isReading: true, token: token)
        let read = read
        // Runs on the main actor after this returns, so it is in `tasks` before it can leave it.
        tasks[token] = Task { [weak self] in
            let title = await Task.detached { read(session) }.value
            self?.finishRead(of: id, token: token, title: title)
        }
    }

    private func finishRead(of id: String, token: UUID, title: String?) {
        tasks[token] = nil
        // A read of a session that left (and maybe came back) is not this one's.
        guard entries[id]?.token == token else { return }
        entries[id]?.isReading = false
        if titles[id] != title {
            titles[id] = title
            onChange?()
        }
        wake(id)
    }

    private func wait(for id: String, upTo limit: Duration) async {
        guard entries[id]?.isReading == true else { return }
        let key = UUID()
        await withCheckedContinuation { continuation in
            let timeout = Task { [weak self] in
                try? await Task.sleep(for: limit)
                guard !Task.isCancelled else { return }
                self?.waiters[id]?.removeValue(forKey: key)?.continuation.resume()
            }
            waiters[id, default: [:]][key] = Waiter(continuation: continuation, timeout: timeout)
        }
    }

    private func wake(_ id: String) {
        let pending = waiters.removeValue(forKey: id) ?? [:]
        for waiter in pending.values {
            waiter.timeout.cancel()
            waiter.continuation.resume()
        }
    }
}
