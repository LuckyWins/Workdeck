import Foundation

/// The titles of the listed chats, for the notch's rows and alerts. Memory only: a title is display-only and never
/// stored or logged. Reads are blocking file reads, so they run in a detached task, one at a time per session.
@MainActor
final class SessionTitles: CustomStringConvertible, CustomReflectable {
    /// New events re-read a title at most this often.
    static let minimumInterval: TimeInterval = 5
    /// How long an alert waits for a title that is not read yet.
    static let alertWait: Duration = .milliseconds(500)

    private struct Entry {
        var lastReadAt: Date?
        var readEventAt: Date?
        var isReading = false
        /// Tells this read from an earlier one of the same session that finishes late.
        var token = UUID()
    }

    private let clock: () -> Date
    private let read: @Sendable (ClaudeSession) -> String?
    private var entries: [String: Entry] = [:]
    private var waiters: [String: [UUID: CheckedContinuation<Void, Never>]] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]

    /// Titles are display-only: the description and the mirror leave them out.
    var description: String { "SessionTitles(\(titles.count))" }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .class) }

    /// A title was found, changed or dropped.
    var onChange: (() -> Void)?
    private(set) var titles: [String: String] = [:]

    init(clock: @escaping () -> Date = Date.init, read: @escaping @Sendable (ClaudeSession) -> String?) {
        self.clock = clock
        self.read = read
    }

    func update(_ sessions: [ClaudeSession]) {
        let ids = Set(sessions.map(\.id))
        for id in entries.keys where !ids.contains(id) {
            entries[id] = nil
            tasks[id] = nil
            wake(id)
        }
        titles = titles.filter { ids.contains($0.key) }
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

    /// Returns when no read is in flight (for tests).
    func settle() async {
        while let task = tasks.values.first {
            await task.value
        }
    }

    private func isDue(_ session: ClaudeSession) -> Bool {
        guard let entry = entries[session.id] else { return true }
        guard !entry.isReading, let lastReadAt = entry.lastReadAt, let readEventAt = entry.readEventAt else { return false }
        return session.lastEventAt > readEventAt && clock().timeIntervalSince(lastReadAt) >= Self.minimumInterval
    }

    private func startRead(_ session: ClaudeSession) {
        let id = session.id
        let token = UUID()
        entries[id] = Entry(lastReadAt: clock(), readEventAt: session.lastEventAt, isReading: true, token: token)
        let read = read
        tasks[id] = Task { [weak self] in
            let title = await Task.detached { read(session) }.value
            self?.finishRead(of: id, token: token, title: title)
        }
    }

    private func finishRead(of id: String, token: UUID, title: String?) {
        // A read of a session that left (and maybe came back) is not this one's.
        guard entries[id]?.token == token else { return }
        tasks[id] = nil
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
            waiters[id, default: [:]][key] = continuation
            Task { [weak self] in
                try? await Task.sleep(for: limit)
                self?.waiters[id]?.removeValue(forKey: key)?.resume()
            }
        }
    }

    private func wake(_ id: String) {
        let pending = waiters.removeValue(forKey: id) ?? [:]
        for continuation in pending.values {
            continuation.resume()
        }
    }
}

extension SessionTitles {
    /// The alerts with their cached titles and accounts, or `nil` when a session alert's title is not cached yet.
    func named(_ alerts: [LimitsAlert], sessions: [ClaudeSession], showsAccounts: Bool) -> [LimitsAlert]? {
        var result: [LimitsAlert] = []
        for alert in alerts {
            guard let id = alert.sessionID else {
                result.append(alert)
                continue
            }
            guard let title = titles[id] else { return nil }
            result.append(alert.named(title: title, account: Self.account(of: alert, in: sessions, showsAccounts: showsAccounts)))
        }
        return result
    }

    /// Like `named`, waiting together for every missing title, at most `alertWait`; an alert still without one goes
    /// without.
    func namedWaiting(_ alerts: [LimitsAlert], sessions: [ClaudeSession], showsAccounts: Bool) async -> [LimitsAlert] {
        let missing = Set(alerts.compactMap(\.sessionID).filter { titles[$0] == nil })
        let waiting = sessions.filter { missing.contains($0.id) }
        await withTaskGroup(of: Void.self) { group in
            for session in waiting {
                group.addTask { _ = await self.title(waitingFor: session) }
            }
        }
        return alerts.map { alert in
            guard let id = alert.sessionID else { return alert }
            return alert.named(title: titles[id], account: Self.account(of: alert, in: sessions, showsAccounts: showsAccounts))
        }
    }

    private static func account(of alert: LimitsAlert, in sessions: [ClaudeSession], showsAccounts: Bool) -> String? {
        guard showsAccounts, case .sessionNeedsYou = alert, let id = alert.sessionID else { return nil }
        return sessions.first { $0.id == id }.map { $0.instance ?? ClaudeInstance.mainName }
    }
}
