import AppKit
import OSLog
import Observation

/// The Sessions part of the Claude Code tool: session hooks, live sessions, alerts, keep-awake.
@Observable
final class ClaudeSessionsController {
    /// A session that missed its last event (an agent's SubagentStop, an idle prompt) must not keep
    /// the Mac awake for days, so only work with events in the last hour counts.
    static let keepAwakeActivityWindow: TimeInterval = 60 * 60

    let settings: ClaudeCodeSettings
    let store: ClaudeSessionStore

    private(set) var hooksStatus: ClaudeConnectionStatus = .notConnected
    private(set) var hooksError: String?
    /// A Connect or Disconnect of the hooks waiting in Settings for the user to confirm its diff.
    var hooksReview: SettingsReview?
    /// Settings is still to scroll to the hooks (`SettingsReveal`).
    private(set) var asksForHooksInSettings = false

    struct InstanceHooks: Equatable {
        var status: ClaudeConnectionStatus
        var error: String?
    }

    /// Extra instances' hook connections, by instance name.
    private(set) var instanceHooks: [String: InstanceHooks] = [:]

    /// Sessions or their settings changed; the composer redraws.
    @ObservationIgnored var onChange: (() -> Void)?
    /// Alerts to show in the notch.
    @ObservationIgnored var onAlerts: (([LimitsAlert]) -> Void)?

    /// The listed chats' titles, read from their transcripts.
    @ObservationIgnored let titles: SessionTitles
    @ObservationIgnored private(set) lazy var alertNaming = SessionAlertNaming(titles: titles)
    @ObservationIgnored private let hooksConnector: any SessionHooksConnecting
    @ObservationIgnored private let activator: any WindowActivating
    @ObservationIgnored private let tmux: (any WorkdeckTmuxing)?
    /// The last click's work, for tests to await.
    @ObservationIgnored private(set) var openTask: Task<Void, Never>?
    @ObservationIgnored private let sleepPreventer: any SleepPreventing
    @ObservationIgnored private let frontmostBundleID: @MainActor () -> String?
    @ObservationIgnored private var previousSessions: [ClaudeSession] = []
    @ObservationIgnored private let makeHooksConnector: ((ClaudeInstance) -> any SessionHooksConnecting)?
    @ObservationIgnored private var extraConnectors: [String: (connector: any SessionHooksConnecting, directory: URL)] = [:] {
        // A title is read only from the main account's folder or a known instance's.
        didSet { titleReader.setInstances(extraConnectors.keys) }
    }
    @ObservationIgnored private let titleReader: ClaudeSessionTitleReader
    @ObservationIgnored private var isStarted = false
    /// The main instance's `settings.json`; an extra instance whose file is the same one is left alone.
    @ObservationIgnored private let mainSettingsURL: URL?

    init(
        settings: ClaudeCodeSettings,
        store: ClaudeSessionStore,
        hooksConnector: any SessionHooksConnecting,
        activator: any WindowActivating,
        tmux: (any WorkdeckTmuxing)? = nil,
        sleepPreventer: any SleepPreventing,
        frontmostBundleID: @escaping @MainActor () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier },
        makeHooksConnector: ((ClaudeInstance) -> any SessionHooksConnecting)? = nil,
        mainSettingsURL: URL? = nil,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        let reader = ClaudeSessionTitleReader(home: home)
        titleReader = reader
        titles = SessionTitles(read: { reader.title(of: $0) }, onListed: { reader.keep($0) })
        self.settings = settings
        self.store = store
        self.hooksConnector = hooksConnector
        self.activator = activator
        self.tmux = tmux
        self.sleepPreventer = sleepPreventer
        self.frontmostBundleID = frontmostBundleID
        self.makeHooksConnector = makeHooksConnector
        self.mainSettingsURL = mainSettingsURL
    }

    var isHooksConnected: Bool {
        hooksStatus == .connected
    }

    /// The accounts, main and extra, on or off, whose session hooks are not connected as their settings are now: what runs
    /// there reports nothing. One that shares main's file reports through main's hooks.
    func accountsWithoutHooks() async -> Set<String> {
        let isMainConnected = await hooksConnector.readStatus() == .connected
        var names: Set<String> = isMainConnected ? [] : [ClaudeInstance.mainName]
        for (name, entry) in extraConnectors {
            let isConnected = sharesMainSettings(entry.directory) ? isMainConnected : await entry.connector.readStatus() == .connected
            if !isConnected { names.insert(name) }
        }
        return names
    }

    var canConnectHooks: Bool {
        hooksConnector.canConnect
    }

    /// Sessions of the main instance and of known instances; one of an instance Workdeck does not know (an old hook
    /// entry) is not shown. Empty without hooks.
    var listedSessions: [ClaudeSession] {
        guard isHooksConnected else { return [] }
        return store.sessions.filter { $0.instance.map { extraConnectors[$0] != nil } ?? true }
    }

    /// Sessions open on a connected instance, listed or still blank: "With sessions" keeps the notch while there is one.
    var openSessions: [ClaudeSession] {
        guard isHooksConnected else { return [] }
        return (store.sessions + store.blankSessions).filter { $0.instance.map { extraConnectors[$0] != nil } ?? true }
    }

    /// Session rows carry the account tag once there is an extra instance.
    var showsAccounts: Bool {
        !extraConnectors.isEmpty
    }

    var viewState: SessionsViewState {
        guard isHooksConnected else { return .none }
        return SessionsPresentation.viewState(sessions: listedSessions, now: store.now, showsAccounts: showsAccounts, titles: titles.titles)
    }

    /// The account of the session with the latest event; `nil` (main) without sessions.
    var activeAccount: String? {
        store.sessions.max { $0.lastEventAt < $1.lastEventAt }?.instance
    }

    /// The latest session of an account, by label ("main", "personal").
    func latestSessionID(ofAccount label: String) -> String? {
        let instance = label == ClaudeInstance.mainName ? nil : label
        return store.sessions.filter { $0.instance == instance }.max { $0.lastEventAt < $1.lastEventAt }?.id
    }

    func start() {
        hooksConnector.repairPathIfNeeded(addingMissingEvents: settings.hookEventsVersion < SessionHooksConnector.events.count)
        hooksStatus = hooksConnector.status
        let addingEvents = settings.hookEventsVersion < SessionHooksConnector.events.count
        for (name, entry) in extraConnectors where !sharesMainSettings(entry.directory) {
            entry.connector.repairPathIfNeeded(addingMissingEvents: addingEvents)
            instanceHooks[name] = InstanceHooks(status: entry.connector.status, error: nil)
        }
        isStarted = true
        reconcile()
        titles.update(listedSessions)
        settings.hookEventsVersion = SessionHooksConnector.events.count
        store.onChange = { [weak self] in self?.sessionsChanged() }
        titles.onChange = { [weak self] in self?.onChange?() }
        store.startWatching()
    }

    /// A Settings control changed something the notch or keep-awake depends on.
    func settingsChanged() {
        onChange?()
    }

    /// With `reviewed`, writes only the reviewed files, each only if it is still as reviewed (settings diff spec §2.3).
    func connectHooks(reviewed: [SettingsChange]? = nil) {
        let hadHooks = hooksConnector.status == .connected
        do {
            if let reviewed {
                if let change = reviewed.first(where: { $0.account == ClaudeInstance.mainName }) {
                    try hooksConnector.connect(reviewed: change)
                }
            } else {
                try hooksConnector.connect()
            }
            hooksError = nil
            settings.isEnabled = true
        } catch {
            hooksError = error.localizedDescription
            WorkdeckLog.sessions.error("Session hooks: \(error.localizedDescription, privacy: .public)")
        }
        hooksStatus = hooksConnector.status
        if isHooksConnected {
            if !hadHooks { settings.hooksConnectedAt = store.now }
            tmux?.forgetUnreportedPanes()
            for name in extraConnectors.keys {
                if let reviewed {
                    if let change = reviewed.first(where: { $0.account == name }) {
                        connectExtra(name, reviewed: change)
                    }
                } else {
                    connectExtra(name)
                }
            }
        }
        titles.update(listedSessions)
        onChange?()
    }

    /// With `reviewed`, writes only the reviewed files, each only if it is still as reviewed (settings diff spec §2.3).
    func disconnectHooks(reviewed: [SettingsChange]? = nil) {
        alertNaming.cancel()
        do {
            if let reviewed {
                if let change = reviewed.first(where: { $0.account == ClaudeInstance.mainName }) {
                    try hooksConnector.disconnect(reviewed: change)
                }
            } else {
                try hooksConnector.disconnect()
            }
            hooksError = nil
        } catch {
            hooksError = error.localizedDescription
            WorkdeckLog.sessions.error("Session hooks: \(error.localizedDescription, privacy: .public)")
        }
        for (name, entry) in extraConnectors where !sharesMainSettings(entry.directory) {
            if let reviewed {
                guard let change = reviewed.first(where: { $0.account == name }) else { continue }
                try? entry.connector.disconnect(reviewed: change)
            } else {
                try? entry.connector.disconnect()
            }
            instanceHooks[name] = InstanceHooks(status: entry.connector.status, error: nil)
        }
        hooksStatus = hooksConnector.status
        if !isHooksConnected { settings.hooksConnectedAt = nil }
        titles.update(listedSessions)
        onChange?()
    }

    func reviewHooksConnect() {
        openHooksReview(.connect)
    }

    /// Connect… from outside Settings (Control Room's first run): Settings, opened next, shows the review, or why there is
    /// none.
    func reviewHooksInSettings() {
        reviewHooksConnect()
        asksForHooksInSettings = true
    }

    /// Why the last plan has nothing for this account: its own file or folder, or main's file, which every account waits for.
    func connectProblem(of account: String) -> String? {
        if let hooksError { return hooksError }
        guard let entry = extraConnectors[account], !sharesMainSettings(entry.directory) else { return nil }
        guard FileManager.default.fileExists(atPath: entry.directory.path) else { return Self.folderMissing }
        return instanceHooks[account]?.error
    }

    /// Settings shows them now.
    func hooksShownInSettings() {
        asksForHooksInSettings = false
    }

    func reviewHooksDisconnect() {
        openHooksReview(.disconnect)
    }

    func cancelHooksReview() {
        hooksReview = nil
    }

    /// Runs the reviewed action if every file is as its diff showed; otherwise shows the new diff (settings diff spec §2.3).
    func confirmHooksReview() {
        guard let shown = hooksReview else { return }
        var current = makeHooksReview(shown.action)
        guard current?.changes == shown.changes else {
            current?.changedSinceShown = true
            hooksReview = current
            onChange?()
            return
        }
        hooksReview = nil
        applyReview(shown.action, reviewed: shown.changes)
    }

    /// What the action would write for main and the extra instances, as `connectHooks()` and `disconnectHooks()` pick
    /// them. Never opens, replaces or closes the window's `hooksReview`; a planning error shows where the window
    /// shows it.
    func planReview(_ action: SettingsReviewAction) -> ReviewPlan {
        var changes: [SettingsChange] = []
        do {
            if let change = try action == .connect ? hooksConnector.plannedConnect() : hooksConnector.plannedDisconnect() {
                changes.append(change)
            }
            // The file reads fine now: an earlier error about it is out of date.
            hooksError = nil
        } catch {
            hooksError = error.localizedDescription
            // Main's file must be fixed before connecting; disconnecting still reviews the others, as
            // `disconnectHooks()` goes on with them.
            if action == .connect {
                return .failed(error.localizedDescription)
            }
        }
        for name in extraConnectors.keys {
            guard let entry = extraConnectors[name],
                  !sharesMainSettings(entry.directory),
                  FileManager.default.fileExists(atPath: entry.directory.path)
            else { continue }
            do {
                if let change = try action == .connect ? entry.connector.plannedConnect() : entry.connector.plannedDisconnect() {
                    changes.append(change)
                }
                instanceHooks[name]?.error = nil
            } catch {
                instanceHooks[name] = InstanceHooks(status: entry.connector.status, error: message(for: error, directory: entry.directory))
            }
        }
        return changes.isEmpty ? .nothingToWrite : .changes(SettingsReview.ordered(changes))
    }

    /// What the window does when a plan has nothing to write (or could not be planned).
    func settleNothingToWrite(_ action: SettingsReviewAction) {
        switch action {
        case .connect:
            // The file may already hold Workdeck's hooks, put there outside Workdeck.
            hooksStatus = hooksConnector.status
            tmux?.forgetUnreportedPanes()
            titles.update(listedSessions)
        case .disconnect:
            // Workdeck's hooks are already gone; disconnecting still updates the state.
            disconnectHooks()
        }
        onChange?()
    }

    /// Writes a confirmed plan: only the reviewed files, each only if it is still as reviewed.
    func applyReview(_ action: SettingsReviewAction, reviewed: [SettingsChange]) {
        switch action {
        case .connect: connectHooks(reviewed: reviewed)
        case .disconnect: disconnectHooks(reviewed: reviewed)
        }
    }

    /// Every file `planReview` may read, for either action.
    var reviewFiles: [URL] {
        hooksConnector.reviewFiles + extraConnectors.keys.sorted().flatMap { extraConnectors[$0]?.connector.reviewFiles ?? [] }
    }

    private func openHooksReview(_ action: SettingsReviewAction) {
        hooksReview = makeHooksReview(action)
        if hooksReview == nil {
            settleNothingToWrite(action)
        } else {
            onChange?()
        }
    }

    private func makeHooksReview(_ action: SettingsReviewAction) -> SettingsReview? {
        guard case let .changes(changes) = planReview(action) else { return nil }
        return SettingsReview(kind: .hooks, action: action, changes: changes)
    }

    private func message(for error: any Error, directory: URL) -> String {
        (error as? ClaudeConnectorError) == .invalidSettings
            ? ClaudeConnectorError.invalidSettingsMessage(directory: directory)
            : error.localizedDescription
    }

    /// Hook connectors for the extra instances that exist at launch; call before `start()`.
    func setInstances(_ instances: [ClaudeInstance]) {
        for instance in instances where !instance.isMain {
            addConnector(for: instance)
        }
    }

    func addInstance(_ instance: ClaudeInstance) {
        guard !instance.isMain else { return }
        addConnector(for: instance)
        if isStarted {
            reconcile()
        }
        titles.update(listedSessions)
        onChange?()
    }

    func removeInstance(named name: String) {
        guard let entry = extraConnectors.removeValue(forKey: name) else { return }
        if !sharesMainSettings(entry.directory) {
            try? entry.connector.disconnect()
        }
        instanceHooks[name] = nil
        titles.update(listedSessions)
        onChange?()
    }

    /// Connects every extra instance while the main one is connected (spec §3.2); no confirmation.
    func reconcile() {
        guard isHooksConnected else { return }
        for name in extraConnectors.keys where extraConnectors[name]?.connector.status != .connected {
            connectExtra(name)
        }
    }

    private func addConnector(for instance: ClaudeInstance) {
        guard extraConnectors[instance.name] == nil, let connector = makeHooksConnector?(instance) else { return }
        extraConnectors[instance.name] = (connector, instance.directory)
        instanceHooks[instance.name] = sharesMainSettings(instance.directory)
            ? InstanceHooks(status: .notConnected, error: ClaudeSettingsFile.sharedSettingsMessage)
            : InstanceHooks(status: connector.status, error: nil)
    }

    private static let folderMissing = "Folder missing"

    /// Writing `--instance` into the main file would tag every main session with this instance.
    private func sharesMainSettings(_ directory: URL) -> Bool {
        ClaudeSettingsFile.isSameFile(directory.appending(path: "settings.json"), as: mainSettingsURL)
    }

    private func connectExtra(_ name: String, reviewed: SettingsChange? = nil) {
        guard let entry = extraConnectors[name] else { return }
        guard !sharesMainSettings(entry.directory) else {
            instanceHooks[name] = InstanceHooks(status: .notConnected, error: ClaudeSettingsFile.sharedSettingsMessage)
            return
        }
        guard FileManager.default.fileExists(atPath: entry.directory.path) else {
            instanceHooks[name] = InstanceHooks(status: .notConnected, error: Self.folderMissing)
            return
        }
        do {
            try entry.connector.connect(reviewed: reviewed)
            tmux?.forgetUnreportedPanes()
            instanceHooks[name] = InstanceHooks(status: entry.connector.status, error: nil)
        } catch {
            instanceHooks[name] = InstanceHooks(status: entry.connector.status, error: message(for: error, directory: entry.directory))
            WorkdeckLog.sessions.error("Session hooks (\(name, privacy: .public)): \(error.localizedDescription, privacy: .public)")
        }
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

    /// Holds the power assertion while a connected session works, if the setting is on.
    func updateKeepAwake() {
        sleepPreventer.setPreventing(isHooksConnected && settings.keepAwakeWhileWorking && hasRecentlyBusySession)
    }

    private var hasRecentlyBusySession: Bool {
        store.sessions.contains { session in
            session.isBusy && store.now.timeIntervalSince(session.lastEventAt) < Self.keepAwakeActivityWindow
        }
    }

    /// New session data: announce transitions, then redraw.
    private func sessionsChanged() {
        titles.update(listedSessions)
        guard isHooksConnected else { return }
        let current = store.sessions
        defer { previousSessions = current }
        for line in SessionChangeLog.lines(previous: previousSessions, current: current) {
            WorkdeckLog.sessions.notice("\(line, privacy: .public)")
        }
        let outcome = SessionAlertPolicy.evaluate(
            previous: previousSessions,
            current: current,
            notifyFinished: settings.notifyWhenFinished,
            finishedAfter: TimeInterval(settings.finishedAfterMinutes * 60),
            notifyNeedsYou: settings.notifyWhenNeedsYou,
            frontmostBundleID: frontmostBundleID()
        )
        for note in outcome.notes {
            WorkdeckLog.alerts.notice("\(note, privacy: .public)\(self.settings.isEnabled ? "" : " (indicator off, nothing shown)", privacy: .public)")
        }
        if settings.isEnabled, !outcome.alerts.isEmpty {
            alertNaming.send(
                outcome.alerts, sessions: current, showsAccounts: showsAccounts,
                isWanted: { [weak self] in self?.settings.isEnabled == true && self?.isHooksConnected == true },
                deliver: { [weak self] in self?.onAlerts?($0) },
                afterWait: { [weak self] in self?.onChange?() }
            )
        }
        onChange?()
    }
}
