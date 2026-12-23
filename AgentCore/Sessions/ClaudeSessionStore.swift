import Foundation
import Observation
import OSLog

/// Live Claude Code sessions, read from the event files `workdeck-hook` writes (spec §5.4).
@Observable
final class ClaudeSessionStore {
    static let checkInterval: TimeInterval = 10
    static let expiryWithoutPID: TimeInterval = 24 * 60 * 60
    /// Process start times have microsecond precision but hook events are stamped a moment later.
    static let startTimeTolerance: TimeInterval = 1
    /// Async hooks finish out of order by seconds; events older than this are folded and dropped from memory.
    static let reorderWindow: TimeInterval = 60
    /// Codex: a chat closed in a window whose app-server keeps running sends nothing more. Work silent this long is
    /// over, and a chat silent this long is gone (Codex spec §3.3).
    static let silentWorkLimit: TimeInterval = 30 * 60
    static let silentIdleLimit: TimeInterval = 3 * 60 * 60
    /// A busy session silent this long has its transcript checked for an interrupt; while hooks speak, it is working.
    static let interruptCheckDelay: TimeInterval = 3

    /// Live sessions: waiting first, then working, then idle; the newest state change first within a group.
    private(set) var sessions: [ClaudeSession] = []
    /// Live sessions not listed yet: started, cleared or resumed, waiting for their first prompt. Open all the same,
    /// so "With sessions" keeps the notch for them (polish batch spec §3).
    private(set) var blankSessions: [ClaudeSession] = []
    /// A live session, listed or not yet: Control Room shows those too, and one can turn blank after an alert named it (a
    /// chat moved to another account).
    func session(id: String) -> ClaudeSession? {
        sessions.first { $0.id == id } ?? blankSessions.first { $0.id == id }
    }

    private(set) var now: Date

    @ObservationIgnored var onChange: (() -> Void)?
    /// Gets each batch of raw events in file order as `reload()` reads it, and the interrupt the store adds itself.
    @ObservationIgnored var onEvents: (([HookEvent]) -> Void)?
    /// Events still held in memory, across sessions.
    var retainedEventCount: Int {
        events.values.reduce(0) { $0 + $1.count }
    }
    @ObservationIgnored let directory: URL
    @ObservationIgnored private let liveness: any ProcessLiveness
    @ObservationIgnored private let clock: () -> Date
    /// Each session's state from events older than the reorder window, and the recent events on top of it.
    @ObservationIgnored private var settled: [String: ClaudeSession] = [:]
    @ObservationIgnored private var events: [String: [HookEvent]] = [:]
    @ObservationIgnored private var offsets: [String: UInt64] = [:]
    /// A file deleted and recreated between reads gets a new file number, so it is read from the start.
    @ObservationIgnored private var fileNumbers: [String: Int] = [:]
    @ObservationIgnored private var lastNotifiedMinute: Int?
    /// Full model IDs read from agent transcripts, and how often each was looked for without success.
    @ObservationIgnored private var agentModels: [String: String] = [:]
    @ObservationIgnored private var agentModelMisses: [String: Int] = [:]
    static let maxModelLookups = 30
    /// How long an ended session's event file stays in the archive.
    static let archiveLifetime: TimeInterval = 7 * 86_400
    static let archiveSweepInterval: TimeInterval = 3600
    @ObservationIgnored private var source: (any DispatchSourceFileSystemObject)?
    /// One source per event file: appending to a file does not change its directory.
    @ObservationIgnored private var fileSources: [String: any DispatchSourceFileSystemObject] = [:]
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let maxFileSize: Int
    /// Stamped on every session; Codex's store holds Codex's.
    @ObservationIgnored private let agent: AgentKind
    @ObservationIgnored private let oneSessionPerProcess: Bool
    @ObservationIgnored private let keptFileSize: Int
    @ObservationIgnored private let interrupts: (any SessionInterruptSource)?
    /// Whether this store may delete and trim event files; the command line tool's store leaves them alone.
    @ObservationIgnored private let ownsFiles: Bool
    /// Where an ended session's event file goes instead of being deleted; nil deletes it. Never read back.
    @ObservationIgnored private let archiveDirectory: URL?
    @ObservationIgnored private var lastArchiveSweep: Date?
    /// The interrupt last added to each session, so one interrupt is added once.
    @ObservationIgnored private var addedInterrupts: [String: Date] = [:]

    init(
        directory: URL,
        liveness: any ProcessLiveness,
        maxFileSize: Int = SessionFileTrimmer.maxFileSize,
        keptFileSize: Int = SessionFileTrimmer.keptFileSize,
        agent: AgentKind = .claudeCode,
        oneSessionPerProcess: Bool = true,
        interrupts: (any SessionInterruptSource)? = nil,
        ownsFiles: Bool = true,
        archiveDirectory: URL? = nil,
        clock: @escaping () -> Date = { Date() }
    ) {
        self.agent = agent
        self.interrupts = interrupts
        self.ownsFiles = ownsFiles
        self.archiveDirectory = archiveDirectory
        self.oneSessionPerProcess = oneSessionPerProcess
        self.directory = directory
        self.liveness = liveness
        self.maxFileSize = maxFileSize
        self.keptFileSize = keptFileSize
        self.clock = clock
        now = clock()
    }

    /// A source that is only released never closes its descriptor, and the run loop keeps the timer.
    isolated deinit {
        source?.cancel()
        fileSources.values.forEach { $0.cancel() }
        timer?.invalidate()
    }

    /// The sibling folder `<name>-ended` that keeps the event files of ended sessions.
    static func archiveDirectory(for directory: URL) -> URL {
        directory.deletingLastPathComponent().appending(path: directory.lastPathComponent + "-ended", directoryHint: .isDirectory)
    }

    /// Deletes archived files last modified more than `archiveLifetime` ago.
    func removeExpiredArchives(now: Date) {
        guard ownsFiles, let archiveDirectory, archiveDirectory != directory else { return }
        let manager = FileManager.default
        let files = (try? manager.contentsOfDirectory(at: archiveDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        // Whatever its name: a crash may have left one that was being written.
        for file in files {
            guard let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                  now.timeIntervalSince(modified) > Self.archiveLifetime else { continue }
            try? manager.removeItem(at: file)
        }
    }

    func startWatching() {
        guard source == nil else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let descriptor = open(directory.path, O_EVTONLY)
        if descriptor >= 0 {
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .rename, .delete], queue: .main)
            source.setEventHandler { @Sendable [weak self] in
                MainActor.assumeIsolated { self?.reload() }
            }
            source.setCancelHandler { close(descriptor) }
            source.resume()
            self.source = source
        }
        // Dead processes send no events.
        timer = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { @Sendable [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        reload()
    }

    /// Reads appended lines, drops ended and dead sessions with their files, and notifies.
    func reload() {
        now = clock()
        if ownsFiles, archiveDirectory != nil, lastArchiveSweep.map({ now.timeIntervalSince($0) >= Self.archiveSweepInterval }) ?? true {
            lastArchiveSweep = now
            removeExpiredArchives(now: now)
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var present = Set<String>()
        for file in files where file.pathExtension == "jsonl" {
            let id = file.deletingPathExtension().lastPathComponent
            guard HookPayloadFilter.isSafeIdentifier(id) else { continue }
            present.insert(id)
            let fileNumber = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.systemFileNumber] as? Int
            if let fileNumber, let known = fileNumbers[id], known != fileNumber {
                forget(id)
            }
            fileNumbers[id] = fileNumber
            let previous = offsets[id] ?? 0
            guard let result = try? HookEventFile.read(from: file, offset: previous) else { continue }
            if result.offset < previous {
                events[id] = []
                settled[id] = nil
            }
            events[id, default: []] += result.events
            if !result.events.isEmpty {
                onEvents?(result.events)
            }
            offsets[id] = result.offset
            watchFile(id, at: file)
        }
        for id in Array(events.keys) where !present.contains(id) {
            forget(id)
        }

        var live: [ClaudeSession] = []
        for id in Array(events.keys) {
            guard var session = currentSession(id)?.withoutStoppedAgents(now: now) else { continue }
            if let time = interruptTime(of: session) {
                // Claude Code sends no hook when the user interrupts a turn; it ends here as Codex's `Interrupt` does.
                addedInterrupts[id] = time
                let interrupt = HookEvent(time: time, name: .interrupt, sessionID: id)
                events[id, default: []].append(interrupt)
                onEvents?([interrupt])
                session = currentSession(id)?.withoutStoppedAgents(now: now) ?? session
            }
            session.agent = agent
            resolveModels(of: &session)
            if !oneSessionPerProcess {
                let silence = now.timeIntervalSince(session.lastEventAt)
                // The state is rebuilt from events on every read, so silence alone decides, whatever the status.
                if silence >= Self.silentIdleLimit {
                    remove(id)
                    continue
                }
                if session.status != .idle, silence >= Self.silentWorkLimit {
                    // No Stop came; it did not finish, so no "finished" alert either.
                    session.status = .idle
                    session.since = session.lastEventAt.addingTimeInterval(Self.silentWorkLimit)
                    session.action = nil
                    session.agents = []
                }
            }
            if isAlive(session) {
                live.append(session)
            } else {
                remove(id)
            }
        }
        // One Claude Code process runs one session; an in-process /resume may not end the previous one. Codex's
        // app-server runs every chat of a window, so its sessions share a process.
        if oneSessionPerProcess {
            let byPID = Dictionary(grouping: live.filter { $0.pid != nil }, by: \.pid)
            for group in byPID.values where group.count > 1 {
                let newest = group.max { $0.lastEventAt < $1.lastEventAt }
                for session in group where session.id != newest?.id {
                    remove(session.id)
                    live.removeAll { $0.id == session.id }
                }
            }
        }

        if ownsFiles {
            for session in live {
                trimIfLarge(session)
            }
        }

        // A blank session stays tracked and is listed with its first prompt.
        let sorted = live.filter { !$0.isBlank }.sorted(by: Self.displayOrder)
        let blank = live.filter(\.isBlank).sorted(by: Self.displayOrder)
        // Durations are shown in minutes, so a new minute is worth a redraw even without new events.
        let minute = Int(now.timeIntervalSince1970 / 60)
        guard sorted != sessions || blank != blankSessions || minute != lastNotifiedMinute else { return }
        if sorted != sessions {
            sessions = sorted
        }
        if blank != blankSessions {
            blankSessions = blank
        }
        lastNotifiedMinute = minute
        onChange?()
    }

    /// When the user interrupted the current turn of a busy session that went quiet, if they did.
    private func interruptTime(of session: ClaudeSession) -> Date? {
        guard let interrupts, session.status == .working || session.status == .waiting,
              now.timeIntervalSince(session.lastEventAt) >= Self.interruptCheckDelay,
              let time = interrupts.lastInterrupt(of: session),
              time >= session.turn.startedAt, time <= now,
              time > addedInterrupts[session.id] ?? .distantPast
        else { return nil }
        return time
    }

    /// Folds events older than the reorder window into the settled state and keeps the rest.
    private func currentSession(_ id: String) -> ClaudeSession? {
        var recent = (events[id] ?? []).sorted { $0.time < $1.time }
        guard let newest = recent.last?.time else { return settled[id] }
        let cutoff = newest.addingTimeInterval(-Self.reorderWindow)
        let old = recent.prefix { $0.time < cutoff }
        if !old.isEmpty {
            settled[id] = old.reduce(settled[id]) { SessionReducer.apply($1, to: $0) }
            recent.removeFirst(old.count)
        }
        events[id] = recent
        return recent.reduce(settled[id]) { SessionReducer.apply($1, to: $0) }
    }

    /// Fills in each agent's full model ID from its transcript's first answer, once.
    private func resolveModels(of session: inout ClaudeSession) {
        for index in session.agents.indices {
            let agent = session.agents[index]
            if let model = agentModels[agent.id] {
                session.agents[index].modelID = model
                continue
            }
            guard let path = agent.transcriptPath, agentModelMisses[agent.id, default: 0] < Self.maxModelLookups else { continue }
            if let model = AgentTranscript.firstModel(at: URL(filePath: path)) {
                agentModels[agent.id] = model
                session.agents[index].modelID = model
            } else {
                agentModelMisses[agent.id, default: 0] += 1
            }
        }
    }

    /// Cuts a large event file down to its newest events (spec §15). The state in memory stays as it is; only a
    /// relaunch reads the trimmed file. Lines appended since the last read are kept, and reading goes on from them.
    private func trimIfLarge(_ session: ClaudeSession) {
        guard let offset = offsets[session.id], offset > maxFileSize else { return }
        var unread = 0
        let url = HookEventFile.url(for: session.id, in: directory)
        guard let sizes = try? HookEventFile.rewrite(url, keep: { lines in
            unread = max(0, lines.reduce(0) { $0 + $1.count } - Int(offset))
            return SessionFileTrimmer.kept(lines, session: session, tailSize: max(keptFileSize, unread))
        }) else { return }
        offsets[session.id] = sizes.after - UInt64(unread)
        let label = SessionChangeLog.label(session)
        WorkdeckLog.sessions.notice("\(label, privacy: .public): trimmed its event file from \(sizes.before / 1024) KB to \(sizes.after / 1024) KB")
    }

    private func remove(_ id: String) {
        if ownsFiles {
            let url = HookEventFile.url(for: id, in: directory)
            if let archiveDirectory, archiveDirectory != directory {
                let manager = FileManager.default
                let target = HookEventFile.url(for: id, in: archiveDirectory)
                try? manager.createDirectory(at: archiveDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                // `claude --resume` keeps the session ID: a chat that ended before has its earlier days there already.
                let archived = manager.fileExists(atPath: target.path)
                    ? appendLines(of: url, to: target)
                    : (try? manager.moveItem(at: url, to: target)) != nil
                if !archived {
                    try? manager.removeItem(at: url)
                }
            } else {
                try? FileManager.default.removeItem(at: url)
            }
        }
        forget(id)
    }

    /// Appends the live file's lines to the session's archived file (each line is a whole JSON line, so the archive
    /// is made to end with a newline first) and deletes the live file; the archive takes the live file's modification
    /// time, its last event's. The lines older than `archiveLifetime` leave it, or the file of a chat resumed every few
    /// days would only grow. Reads and deletes under the lock appends take, so no line is cut, and replaces the archive
    /// whole, so a crash leaves the old one or the new one. `false` when the archive could not be written: the live file
    /// is then left to the caller.
    private func appendLines(of url: URL, to archive: URL) -> Bool {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        _ = flock(descriptor, LOCK_EX)
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let newline = UInt8(ascii: "\n")
        guard let live = try? FileHandle(fileDescriptor: descriptor, closeOnDealloc: false).readToEnd() ?? Data(),
              var lines = try? Data(contentsOf: archive) else { return false }
        if let last = lines.last, last != newline {
            lines.append(newline)
        }
        lines += live
        // The oldest come first, so only what leaves is decoded, and the line that stays.
        let decoder = HookEventFile.decoder()
        let cutoff = now.addingTimeInterval(-Self.archiveLifetime)
        while let end = lines.firstIndex(of: newline) {
            if let event = try? decoder.decode(HookEvent.self, from: lines[..<end]), event.time >= cutoff { break }
            lines = lines[(end + 1)...]
        }
        guard (try? PrivateFile.write(lines, to: archive)) != nil else { return false }
        if let modified {
            try? FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: archive.path)
        }
        try? FileManager.default.removeItem(at: url)
        return true
    }

    static func displayOrder(_ lhs: ClaudeSession, _ rhs: ClaudeSession) -> Bool {
        func rank(_ status: SessionStatus) -> Int {
            switch status {
            case .waiting: 0
            case .working, .compacting: 1
            case .idle: 2
            }
        }
        if rank(lhs.status) != rank(rhs.status) {
            return rank(lhs.status) < rank(rhs.status)
        }
        if lhs.since != rhs.since {
            return lhs.since > rhs.since
        }
        return lhs.id < rhs.id
    }

    private func isAlive(_ session: ClaudeSession) -> Bool {
        if session.hasEnded {
            return false
        }
        guard let pid = session.pid else {
            return now.timeIntervalSince(session.lastEventAt) < Self.expiryWithoutPID
        }
        guard let started = liveness.startTime(of: pid) else { return false }
        return Self.isOwnProcess(startedAt: started, of: session)
    }

    /// Whether a process that started at `started` is the session's own, not a later one that took its PID: it started
    /// no later than the PID was reported.
    static func isOwnProcess(startedAt started: Date, of session: ClaudeSession) -> Bool {
        isOwnProcess(startedAt: started, reportedAt: session.pidSince ?? session.lastEventAt)
    }

    static func isOwnProcess(startedAt started: Date, reportedAt: Date) -> Bool {
        started <= reportedAt.addingTimeInterval(startTimeTolerance)
    }

    private func forget(_ id: String) {
        events[id] = nil
        settled[id] = nil
        offsets[id] = nil
        fileNumbers[id] = nil
        addedInterrupts[id] = nil
        interrupts?.forget(id)
        fileSources.removeValue(forKey: id)?.cancel()
    }

    private func watchFile(_ id: String, at url: URL) {
        guard source != nil, fileSources[id] == nil else { return }
        let descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let fileSource = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename], queue: .main)
        fileSource.setEventHandler { @Sendable [weak self] in
            MainActor.assumeIsolated { self?.reload() }
        }
        fileSource.setCancelHandler { close(descriptor) }
        fileSource.resume()
        fileSources[id] = fileSource
    }
}
