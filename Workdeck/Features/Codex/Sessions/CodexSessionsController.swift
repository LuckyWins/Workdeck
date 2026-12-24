import AppKit
import OSLog
import Observation

/// Codex's live sessions: its hooks, the store of their events, alerts, keep-awake and windows (Codex spec §3.3).
@Observable
final class CodexSessionsController {
    let store: ClaudeSessionStore

    private(set) var hooksStatus: ClaudeConnectionStatus = .notConnected
    private(set) var hooksError: String?
    /// A Connect or Disconnect waiting in Settings for the user to confirm its diff.
    var hooksReview: SettingsReview?
    /// Settings is still to scroll to the hooks (`SettingsReveal`).
    private(set) var asksForHooksInSettings = false

    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var onAlerts: (([LimitsAlert]) -> Void)?
    /// Codex's switch in the popover: alerts show only while it is on.
    @ObservationIgnored var isEnabled: () -> Bool = { false }

    /// The listed chats' names, read from Codex's session index.
    @ObservationIgnored let titles: SessionTitles
    @ObservationIgnored private(set) lazy var alertNaming = SessionAlertNaming(titles: titles)
    @ObservationIgnored private let hooksConnector: any SessionHooksConnecting
    @ObservationIgnored private let activator: any WindowActivating
    @ObservationIgnored private let tmux: (any WorkdeckTmuxing)?
    /// The last click's work, for tests to await.
    @ObservationIgnored private(set) var openTask: Task<Void, Never>?
    @ObservationIgnored private let sleepPreventer: any SleepPreventing
    @ObservationIgnored private let notch: NotchSettings
    @ObservationIgnored private let frontmostBundleID: @MainActor () -> String?
    @ObservationIgnored private var previousSessions: [ClaudeSession] = []
    @ObservationIgnored private var isWatching = false

    init(
        store: ClaudeSessionStore,
        hooksConnector: any SessionHooksConnecting,
        activator: any WindowActivating,
        tmux: (any WorkdeckTmuxing)? = nil,
        sleepPreventer: any SleepPreventing,
        notch: NotchSettings,
        frontmostBundleID: @escaping @MainActor () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier },
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        let names = CodexThreadNames(indexFile: CodexThreadNames.standardIndex(home))
        titles = SessionTitles { names.name(of: $0.id) }
        self.store = store
        self.hooksConnector = hooksConnector
        self.activator = activator
        self.tmux = tmux
        self.sleepPreventer = sleepPreventer
        self.notch = notch
        self.frontmostBundleID = frontmostBundleID
    }

    var isHooksConnected: Bool {
        hooksStatus == .connected
    }

    /// The hooks as Codex's file has them now, whoever changed it.
    func readsHooksConnected() async -> Bool {
        await hooksConnector.readStatus() == .connected
    }

    var canConnectHooks: Bool {
        hooksConnector.canConnect
    }

    /// The store's sessions; none without hooks. Read again on each store change (an event, or the minute tick), not
    /// on every redraw.
    private(set) var listedSessions: [ClaudeSession] = []

    func start() {
        hooksConnector.repairPathIfNeeded(addingMissingEvents: false)
        hooksStatus = hooksConnector.status
        guard !isWatching else {
            // Started again, e.g. right after connecting: read what arrived meanwhile.
            store.reload()
            updateListedSessions()
            onChange?()
            return
        }
        isWatching = true
        store.onChange = { [weak self] in self?.sessionsChanged() }
        titles.onChange = { [weak self] in self?.onChange?() }
        store.startWatching()
    }

    func reviewHooksConnect() {
        openReview(.connect)
    }

    /// Connect… from outside Settings (Control Room's setup card): Settings, opened next, shows the review, or why there is
    /// none.
    func reviewHooksInSettings() {
        reviewHooksConnect()
        asksForHooksInSettings = true
    }

    /// Settings shows them now.
    func hooksShownInSettings() {
        asksForHooksInSettings = false
    }

    func reviewHooksDisconnect() {
        openReview(.disconnect)
    }

    func cancelHooksReview() {
        hooksReview = nil
    }

    /// Runs the reviewed action if the file is as its diff showed; otherwise shows the new diff.
    func confirmHooksReview() {
        guard let shown = hooksReview else { return }
        var current = makeReview(shown.action)
        guard current?.changes == shown.changes else {
            current?.changedSinceShown = true
            hooksReview = current
            onChange?()
            return
        }
        hooksReview = nil
        applyReview(shown.action, reviewed: shown.changes)
    }

    /// What the action would write to Codex's `hooks.json`. Never opens, replaces or closes the window's
    /// `hooksReview`; a planning error shows where the window shows it.
    func planReview(_ action: SettingsReviewAction) -> ReviewPlan {
        do {
            let change = try action == .connect ? hooksConnector.plannedConnect() : hooksConnector.plannedDisconnect()
            hooksError = nil
            return change.map { .changes([$0]) } ?? .nothingToWrite
        } catch {
            hooksError = error.localizedDescription
            // The file must be fixed before connecting; disconnecting still runs, as in the window, and reports it.
            return action == .connect ? .failed(error.localizedDescription) : .nothingToWrite
        }
    }

    /// What the window does when a plan has nothing to write (or could not be planned).
    func settleNothingToWrite(_ action: SettingsReviewAction) {
        switch action {
        case .connect: hooksStatus = hooksConnector.status
        case .disconnect: disconnect(reviewed: nil)
        }
        onChange?()
    }

    /// Writes a confirmed plan, only if the file is still as reviewed.
    func applyReview(_ action: SettingsReviewAction, reviewed: [SettingsChange]) {
        // Without a reviewed change the connector would write unreviewed.
        guard let change = reviewed.first else { return }
        switch action {
        case .connect: connect(reviewed: change)
        case .disconnect: disconnect(reviewed: change)
        }
    }

    /// Every file `planReview` may read.
    var reviewFiles: [URL] {
        hooksConnector.reviewFiles
    }

    func activateSession(id: String) {
        guard let session = store.session(id: id) else { return }
        open(session)
    }

    /// A session alert opens its own chat while it is live, else the project's first listed one.
    func activateProject(named name: String, sessionID: String?) {
        guard let session = sessionID.flatMap(store.session(id:))
                ?? SessionAlertNaming.session(named: name, sessionID: sessionID, in: store.sessions) else { return }
        open(session)
    }

    /// A chat in Workdeck's tmux is attached to; any other has its window brought forward.
    private func open(_ session: ClaudeSession) {
        guard let tmux, tmux.isAvailable else {
            activator.activate(session)
            return
        }
        // A click while one is being opened is ignored, so a chat is never attached to twice.
        guard openTask == nil else { return }
        let activator = activator
        openTask = Task {
            await SessionOpening.open(session, tmux: tmux, activator: activator)
            openTask = nil
        }
    }

    /// Holds a power assertion while a connected Codex session works, if the shared setting is on.
    func updateKeepAwake() {
        let busy = store.sessions.contains { $0.isBusy && store.now.timeIntervalSince($0.lastEventAt) < ClaudeSessionsController.keepAwakeActivityWindow }
        sleepPreventer.setPreventing(isHooksConnected && notch.keepAwakeWhileWorking && busy)
    }

    private func connect(reviewed: SettingsChange?) {
        do {
            try hooksConnector.connect(reviewed: reviewed)
            hooksError = nil
        } catch {
            hooksError = error.localizedDescription
        }
        hooksStatus = hooksConnector.status
        updateListedSessions()
        onChange?()
    }

    private func disconnect(reviewed: SettingsChange?) {
        alertNaming.cancel()
        do {
            try hooksConnector.disconnect(reviewed: reviewed)
            hooksError = nil
        } catch {
            hooksError = error.localizedDescription
        }
        hooksStatus = hooksConnector.status
        updateListedSessions()
        onChange?()
    }

    /// Sessions open, listed or still blank: "With sessions" keeps the notch while there is one.
    var openSessions: [ClaudeSession] {
        isHooksConnected ? store.sessions + store.blankSessions : []
    }

    private func updateListedSessions() {
        listedSessions = isHooksConnected ? store.sessions : []
        titles.update(listedSessions)
    }

    private func openReview(_ action: SettingsReviewAction) {
        hooksReview = makeReview(action)
        if hooksReview == nil {
            settleNothingToWrite(action)
        } else {
            onChange?()
        }
    }

    private func makeReview(_ action: SettingsReviewAction) -> SettingsReview? {
        guard case let .changes(changes) = planReview(action) else { return nil }
        return SettingsReview(kind: .hooks, action: action, changes: changes)
    }

    /// New session data: announce transitions, then redraw.
    private func sessionsChanged() {
        updateListedSessions()
        guard isHooksConnected else { return }
        let current = store.sessions
        defer { previousSessions = current }
        for line in SessionChangeLog.lines(previous: previousSessions, current: current) {
            WorkdeckLog.sessions.notice("Codex \(line, privacy: .public)")
        }
        let outcome = SessionAlertPolicy.evaluate(
            previous: previousSessions,
            current: current,
            notifyFinished: notch.notifyWhenFinished,
            finishedAfter: TimeInterval(notch.finishedAfterMinutes * 60),
            notifyNeedsYou: notch.notifyWhenNeedsYou,
            frontmostBundleID: frontmostBundleID()
        )
        for note in outcome.notes {
            WorkdeckLog.alerts.notice("Codex \(note, privacy: .public)")
        }
        if isEnabled(), !outcome.alerts.isEmpty {
            alertNaming.send(
                outcome.alerts, sessions: current, showsAccounts: false,
                isWanted: { [weak self] in self?.isEnabled() == true && self?.isHooksConnected == true },
                deliver: { [weak self] in self?.onAlerts?($0) },
                afterWait: { [weak self] in self?.onChange?() }
            )
        }
        onChange?()
    }
}
