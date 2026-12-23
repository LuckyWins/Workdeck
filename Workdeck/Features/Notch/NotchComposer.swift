import AppKit
import OSLog
import Observation

/// Owns the notch: merges what every agent tool shows, decides whether the notch shows, and hands alerts to the
/// presenter (Codex spec §4). Moved here from `ClaudeCodeController.refresh()`.
@Observable
final class NotchComposer {
    let settings: NotchSettings
    private(set) var state = LimitsViewState.hidden

    @ObservationIgnored let presenter: any LimitsPresenting
    /// Held weakly: a tool owns the composer it feeds, not the other way round.
    @ObservationIgnored private var sourceBoxes: [WeakSource] = []
    /// Whether each connected display has a camera housing; with the setting it decides between a real or virtual
    /// notch and the menu bar text.
    @ObservationIgnored private let cameraHousings: @MainActor () -> [Bool]
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let linger: TimeInterval
    /// When the last session that kept the notch stopped keeping it; the notch stays `linger` seconds after it.
    @ObservationIgnored private var workEndedAt: Date?
    @ObservationIgnored private var wasActive = false
    @ObservationIgnored private var lingerTask: Task<Void, Never>?
    @ObservationIgnored private var isPeeking = false
    @ObservationIgnored private var screenObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var isStarted = false
    /// The recap records on every refresh and handles its card's buttons (Codex recap spec §5).
    @ObservationIgnored var onRefresh: (() -> Void)?
    /// The sessions, their titles or their hooks may have changed: the Macs that see this one are told.
    @ObservationIgnored var onSessionsMayHaveChanged: (() -> Void)?
    @ObservationIgnored var onRecapDismiss: (() -> Void)?
    @ObservationIgnored var onRecapDetails: (() -> Void)?
    /// `Details…` on the Stats tab (notch tabs spec §5).
    @ObservationIgnored var onStatsDetails: (() -> Void)?
    /// The Notes icon in the expanded notch (notch tabs spec §4).
    @ObservationIgnored var onOpenNotes: (() -> Void)?
    /// Hover on a picked Notes tab: the notes panel opens without the keyboard; false when it cannot (polish batch
    /// spec §4.2).
    @ObservationIgnored var onHoverNotes: (() -> Bool)?
    /// An alert came while the quick notes panel holds the notch: the panel closes for it unless Notes has the
    /// keyboard (notch tabs spec §6).
    @ObservationIgnored var onSuspendedAlert: (() -> Void)?
    /// A click on the update alert: open Release Notes on that version (in-app updates spec §2.3).
    @ObservationIgnored var onOpenReleaseNotes: ((String) -> Void)?
    /// A click on a new Mac's alert: Settings at the Macs (other Macs spec §5).
    @ObservationIgnored var onOpenMacsSettings: (() -> Void)?
    /// The chats of the added Macs, for the rows and the counts alone (other Macs spec §9).
    @ObservationIgnored var otherMacs: () -> OtherMacsPart = { .none }
    /// A click on a chat of another Mac, by its `MacChatID`: nothing on this Mac is looked up with it.
    @ObservationIgnored var onOpenOtherMacsChat: ((String) -> Void)?
    /// Whether a Mac of this name still sees this one: it may have been removed while its alert waited.
    @ObservationIgnored var isMacListed: (String) -> Bool = { _ in true }
    /// Every alert as it comes, with its time: Control Room keeps the limit alerts for its feed (control room spec §5).
    @ObservationIgnored var onAlert: ((LimitsAlert, Date) -> Void)?
    /// A recap card waits for Got it: the notch stays up whatever the mode.
    @ObservationIgnored var recapKeepsVisible = false
    /// The quick notes panel is open where the notch is: the notch hides and alerts wait (quick notes spec §3).
    @ObservationIgnored private(set) var isSuspended = false
    @ObservationIgnored private var suspendedAlerts: [LimitsAlert] = []
    /// A new Mac is told of once: it waits for the demo's end.
    @ObservationIgnored private var alertsAfterDemo: [LimitsAlert] = []
    /// The limits' level while the menu bar text would show them but the mode hides it; `.noData` otherwise.
    private(set) var iconLevel = LimitsLevel.noData

    /// Alerts wait for the quick notes panel to close.
    var hasWaitingAlerts: Bool {
        !suspendedAlerts.isEmpty
    }

    init(
        settings: NotchSettings,
        presenter: any LimitsPresenting,
        cameraHousings: @escaping @MainActor () -> [Bool] = { NSScreen.screens.map { $0.safeAreaInsets.top > 0 } },
        clock: @escaping () -> Date = { Date() },
        linger: TimeInterval = 60
    ) {
        self.settings = settings
        self.presenter = presenter
        self.cameraHousings = cameraHousings
        self.clock = clock
        self.linger = linger
    }

    func register(_ source: any AgentSource) {
        sourceBoxes.append(WeakSource(source: source))
    }

    private var sources: [any AgentSource] {
        sourceBoxes.compactMap(\.source)
    }

    /// A display shows the notch: a camera housing, or the virtual notch.
    var hasNotchScreen: Bool {
        NotchPresenter.targetIndex(cameraHousings: cameraHousings(), notchless: settings.notchlessDisplay) != nil
    }

    /// Text next to the Workdeck icon when no notch screen is available.
    var menuBarText: String? {
        if case let .menuBar(text, _) = state.display { text } else { nil }
    }

    /// The icon's level where the menu bar text stands in for the notch: it warns of a limit past its threshold even
    /// while "With sessions" hides the text (polish batch spec §3).
    var menuBarLevel: LimitsLevel {
        if case let .menuBar(_, level) = state.display { level } else { iconLevel }
    }

    /// What each agent tool reports to the recap.
    var recapSamples: [AgentRecapSample] {
        sources.map(\.recapSample)
    }

    /// An agent tool is switched on in the popover: the recap card may show.
    var isAnyAgentEnabled: Bool {
        sources.contains { $0.notchPart.isEnabled }
    }

    /// Wires the presenter's actions to the sources; safe to call from every source's `start()`. The screen observer,
    /// the linger timer, peek and the accounts toggle refresh only the notch: what the sources record or keep awake
    /// changes with their own data, which refreshes them in full.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        presenter.setSessionAction { [weak self] id in
            guard let self, !openedOnOtherMac(id) else { return }
            sources.forEach { $0.activateSession(id: id) }
        }
        presenter.setProjectAction { [weak self] name, sessionID, agent in
            // A session alert opens a window of its own agent only (Codex spec §3.1).
            guard let self, !openedOnOtherMac(sessionID) else { return }
            sources.filter { $0.agent == agent }.forEach { $0.activateProject(named: name, sessionID: sessionID) }
        }
        presenter.setRefreshAction { [weak self] in
            self?.sources.forEach { $0.refreshNow() }
        }
        presenter.setToggleAccountsAction { [weak self] in
            guard let self else { return }
            settings.collapsesOtherAccounts.toggle()
            refresh()
        }
        presenter.setPeekAction { [weak self] peeking in
            guard let self else { return }
            isPeeking = peeking
            refresh()
        }
        presenter.setChatsAction { [weak self] account in
            self?.sources.forEach { $0.openChats(account: account) }
        }
        presenter.setReleaseNotesAction { [weak self] version in
            self?.onOpenReleaseNotes?(version)
        }
        presenter.setMacsSettingsAction { [weak self] in
            self?.onOpenMacsSettings?()
        }
        presenter.setRecapDismissAction { [weak self] in
            self?.onRecapDismiss?()
        }
        presenter.setRecapDetailsAction { [weak self] in
            self?.onRecapDetails?()
        }
        presenter.setStatsDetailsAction { [weak self] in
            self?.onStatsDetails?()
        }
        presenter.setOpenNotesAction { [weak self] in
            self?.onOpenNotes?()
        }
        presenter.setHoverNotesAction { [weak self] in
            self?.onHoverNotes?() ?? false
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { @Sendable [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// One of another Mac's never reaches the sources, which look for a window, a folder or a tmux session here.
    private func openedOnOtherMac(_ id: String?) -> Bool {
        guard let id, MacChatID.split(id) != nil else { return false }
        onOpenOtherMacsChat?(id)
        return true
    }

    /// An alert restarts the linger, as if work had just ended (flash spec §2.3).
    func noteAlerts() {
        workEndedAt = clock()
        lingerTask?.cancel()
        lingerTask = nil
    }

    func flash(_ alerts: [LimitsAlert]) {
        guard !alerts.isEmpty else { return }
        // This Mac's session alerts are logged by their policy; the presenter decides whether anything shows.
        for alert in alerts where LimitsText.alertProject(alert) == nil || alert.mac != nil {
            WorkdeckLog.alerts.notice("\(LimitsText.alertLogText(alert), privacy: .public), alert")
        }
        if let onAlert {
            let now = clock()
            for alert in alerts {
                onAlert(alert, now)
            }
        }
        guard !isSuspended else {
            suspendedAlerts += alerts
            onSuspendedAlert?()
            return
        }
        presenter.flash(alerts)
    }

    /// Recomposes the notch from every source; `alerts` happened just now and flash after it shows. Limit alerts come
    /// first: in "With sessions" an alert counts as activity, so a hidden notch shows (flash spec §2.3).
    func refresh(alerts: [LimitsAlert] = []) {
        onRefresh?()
        onSessionsMayHaveChanged?()
        let parts = sources.map(\.notchPart)
        guard !parts.isEmpty else { return }
        // The demo shows only itself: other agents and their real alerts wait (demo mode spec §2.3).
        let demoParts = parts.filter(\.isDemo)
        let isNewMac = { (alert: LimitsAlert) in if case .macConnected = alert { true } else { false } }
        let waited = alertsAfterDemo.filter { if case let .macConnected(name) = $0 { isMacListed(name) } else { true } }
        alertsAfterDemo = demoParts.isEmpty ? [] : waited + alerts.filter(isNewMac)
        let alerts = demoParts.isEmpty ? waited + alerts : []
        if !alerts.isEmpty {
            noteAlerts()
        }
        let enabled = demoParts.isEmpty ? parts.filter(\.isEnabled) : demoParts
        // With every agent off the notch hides; the state still describes the agents for the popover and tests.
        let shown = enabled.isEmpty ? parts : enabled
        let compact = Self.compactPart(among: shown)
        // Marks tell agents apart only when more than one is on (Codex spec §3.1).
        let showsMarks = Set(shown.filter { ($0.isEnabled || $0.isDemo) && $0.hasSource }.flatMap { part in
            [part.agent] + part.accounts.map(\.agent) + part.sessions.map(\.agent)
        }).count > 1
        // The menu bar text keeps its glyph; the notch draws the icon (agent marks spec §2).
        let menuBarLabel: String? = showsMarks ? compact.agent.menuBarMark + (compact.compactLabel ?? "") : compact.compactLabel
        let block = compact.compactBlock
        let pressing = UsageFormatting.mostPressing((block?.windows ?? []).filter { $0.resetsAt > compact.now })
        let hasData = block?.age != nil
        let thresholds = settings.thresholds
        let isDemo = shown.contains(where: \.isDemo)
        let isEnabled = parts.contains(where: \.isEnabled)
        let others = isEnabled && demoParts.isEmpty ? otherMacs() : .none
        // "With sessions" keeps the notch while any session is open, idle ones too (polish batch spec §3).
        let keepsShowing = settings.mode == .withSessions
            ? shown.contains { $0.openCount > 0 } || !others.sessions.isEmpty
            : shown.contains { $0.activeCount > 0 } || others.sessions.contains { $0.status != .idle }
        let isLingering = lingers(isActive: keepsShowing)
        let showsLimits = shown.contains(where: \.showsLimits)
        let hasNotchScreen = hasNotchScreen
        // A disabled agent adds nothing, not even a reason to show or to peek (Codex spec §3.4).
        let keepsVisible = recapKeepsVisible
        func decide() -> LimitsDisplay {
            LimitsPresentation.display(
                isEnabled: isEnabled,
                isConnected: showsLimits,
                mode: settings.mode,
                hasNotchScreen: hasNotchScreen,
                pressing: pressing,
                hasData: hasData,
                thresholds: thresholds,
                hasSessions: keepsShowing || (settings.mode == .withSessions && isLingering) || keepsVisible,
                isPeeking: isPeeking,
                label: menuBarLabel
            )
        }
        // Without a notch screen the icon keeps warning while "With sessions" hides the text.
        iconLevel = !isDemo && isEnabled && showsLimits && !hasNotchScreen
            ? LimitsPresentation.displayLevel(pressing: pressing, hasData: hasData, thresholds: thresholds)
            : .noData
        var display: LimitsDisplay
        var isPeekable = false
        if isDemo {
            display = .notch(LimitsPresentation.displayLevel(pressing: pressing, hasData: true, thresholds: thresholds))
        } else {
            display = decide()
            let canPeek = settings.mode == .withSessions && isEnabled && hasNotchScreen && shown.contains(where: \.hasSource)
            if !canPeek {
                isPeeking = false
            }
            // A notch the pointer is on stays until the pointer leaves, even when its reason to show ends (spec §7).
            if canPeek, display == .hidden, !isPeeking, presenter.isPointerOnNotch() {
                isPeeking = true
                display = decide()
            }
            isPeekable = canPeek && display == .hidden
        }
        let sessionParts = shown.filter(\.sessionsConnected)
        var sessions = sessionParts.isEmpty && others.sessions.isEmpty
            ? SessionsViewState.none
            : SessionsPresentation.viewState(
                sessions: Self.merged(sessionParts.map(\.sessions)),
                now: sessionParts.map(\.sessionsNow).max() ?? clock(),
                showsAccounts: sessionParts.contains(where: \.showsAccounts),
                titles: sessionParts.reduce(into: [:]) { $0.merge($1.sessionTitles) { first, _ in first } },
                others: others
            )
        // With no session anywhere, only the compact notch's block is full (accounts spec §4.2, across agents).
        let anySession = shown.contains { !$0.sessions.isEmpty }
        let accounts = shown.flatMap { part in
            part.accounts.enumerated().map { index, block in
                var block = block
                if !anySession {
                    block.isActive = part.agent == compact.agent && index == compact.compactIndex
                }
                return block
            }
        }
        // Another agent's chats on another Mac need marks to tell the rows apart; the limits are this Mac's.
        let hereAgents = shown.filter { $0.isEnabled && $0.hasSource }.map(\.agent)
        sessions.showsAgentMarks = showsMarks
            || (!others.sessions.isEmpty && Set(hereAgents + others.sessions.map(\.agent)).count > 1)
        state = LimitsViewState(
            display: display,
            windows: block?.windows ?? [],
            now: compact.now,
            age: block?.age,
            thresholds: thresholds,
            forecasts: block?.forecasts ?? [:],
            refresh: block?.refresh ?? .hidden,
            showsLimits: showsLimits,
            isPeekable: isPeekable,
            isPeeking: isDemo ? false : isPeeking,
            sessions: sessions,
            accounts: accounts,
            compactLabel: compact.compactLabel,
            compactAgent: showsMarks ? compact.agent : nil,
            collapsesOtherAccounts: settings.collapsesOtherAccounts,
            showsAgentMarks: showsMarks
        )
        state.hasEnabledAgent = isEnabled || isDemo
        if isSuspended {
            var hidden = state
            hidden.display = .hidden
            hidden.isPeekable = false
            hidden.isPeeking = false
            presenter.show(hidden)
        } else {
            presenter.show(state)
        }
        flash(alerts)
    }

    /// Hides the notch while the quick notes panel is open: an alert on screen collapses and waits with the ones that
    /// come meanwhile; all of them show again when the panel closes. `state` keeps describing the notch for the popover.
    func setSuspended(_ suspended: Bool) {
        guard suspended != isSuspended else { return }
        isSuspended = suspended
        if suspended {
            suspendedAlerts = presenter.takeAlerts() + suspendedAlerts
        }
        refresh()
        if !suspended, !suspendedAlerts.isEmpty {
            let waiting = suspendedAlerts
            suspendedAlerts = []
            // Already logged when they first came.
            presenter.flash(waiting)
        }
    }

    /// The agent whose session had the latest event; without sessions, the agent whose limits changed last
    /// (Codex spec §3.1). An agent with no limit blocks shows no percent, so it takes the compact notch only when no
    /// agent has blocks.
    static func compactPart(among parts: [AgentNotchPart]) -> AgentNotchPart {
        let withBlocks = parts.filter { !$0.accounts.isEmpty }
        let candidates = withBlocks.isEmpty ? parts : withBlocks
        if let latest = candidates.filter({ $0.lastSessionEvent != nil }).max(by: { ($0.lastSessionEvent ?? .distantPast) < ($1.lastSessionEvent ?? .distantPast) }) {
            return latest
        }
        // Ties (no dates at all) keep the first agent.
        return candidates.reduce(candidates[0]) { ($1.limitsChangedAt ?? .distantPast) > ($0.limitsChangedAt ?? .distantPast) ? $1 : $0 }
    }

    /// One agent's list keeps its order; several are merged in the order one store keeps (waiting, working, idle;
    /// newest first).
    static func merged(_ lists: [[ClaudeSession]]) -> [ClaudeSession] {
        guard lists.count > 1 else { return lists.first ?? [] }
        return lists.flatMap { $0 }.sorted(by: ClaudeSessionStore.displayOrder)
    }

    /// "With sessions" keeps the notch `linger` seconds after the last session closes (spec §3, polish batch spec §3).
    private func lingers(isActive: Bool) -> Bool {
        let now = clock()
        if isActive {
            wasActive = true
            lingerTask?.cancel()
            lingerTask = nil
            return false
        }
        if wasActive {
            wasActive = false
            workEndedAt = now
        }
        guard let workEndedAt else { return false }
        let remaining = linger - now.timeIntervalSince(workEndedAt)
        guard remaining > 0 else { return false }
        if lingerTask == nil {
            lingerTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(remaining))
                guard !Task.isCancelled, let self else { return }
                lingerTask = nil
                refresh()
            }
        }
        return true
    }
}

/// A source the composer does not keep alive.
private struct WeakSource {
    weak var source: (any AgentSource)?
}
