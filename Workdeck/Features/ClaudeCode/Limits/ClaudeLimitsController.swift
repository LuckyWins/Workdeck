import AppKit
import OSLog
import Observation

/// The Limits part of the Claude Code tool: one `AccountLimits` per Claude Code instance and their alerts (spec §3).
@Observable
final class ClaudeLimitsController {
    let settings: ClaudeCodeSettings
    /// The main account (`~/.claude`).
    let main: AccountLimits
    /// Extra instances, in the order they were added.
    private(set) var extras: [AccountLimits] = []
    /// A Connect or Disconnect of the status line waiting in Settings for the user to confirm its diff.
    var review: SettingsReview?

    /// Limits data or their settings changed; the composer redraws.
    @ObservationIgnored var onChange: (() -> Void)?
    /// An instance was found signed in to another account; its labels need reading again, except the accounts held
    /// back meanwhile (the app link's, CLI settings spec §6.3), which the refresh it starts skips too.
    @ObservationIgnored var onAccountChanged: ((Set<String>) -> Void)?
    /// Accounts whose files are not read while `skippingAccounts` runs, by label.
    @ObservationIgnored private var heldBack: Set<String> = []
    /// The screen became active (unlocked, displays awake) or not.

    /// Whether an account is on (`nil` is main). An account that is off shows no block, fires no alert and is not
    /// polled; its status line and files stay as they are.
    @ObservationIgnored var isAccountOn: (String?) -> Bool = { _ in true }

    @ObservationIgnored private let activity: any SessionActivityMonitoring
    @ObservationIgnored private let makeAccount: ((ClaudeInstance) -> AccountLimits)?
    @ObservationIgnored private var isStarted = false

    init(
        settings: ClaudeCodeSettings,
        store: ClaudeUsageStore,
        connector: any ClaudeCodeConnecting,
        poller: any UsagePolling,
        activity: any SessionActivityMonitoring,
        makeAccount: ((ClaudeInstance) -> AccountLimits)? = nil
    ) {
        self.settings = settings
        main = AccountLimits(name: nil, store: store, connector: connector, poller: poller)
        self.activity = activity
        self.makeAccount = makeAccount
    }

    var accounts: [AccountLimits] {
        [main] + extras
    }

    /// The accounts that are on, in the same order.
    var accountsOn: [AccountLimits] {
        accounts.filter { isAccountOn($0.name) }
    }

    /// An account was turned on or off: every poller is set to match its account, and the notch redraws. Starting a
    /// running poller or stopping a stopped one does nothing, so an account that was off at launch or when Fetch usage
    /// was turned on starts too.
    func accountPowerChanged() {
        if isStarted, settings.fetchFromAPI {
            for account in accounts {
                if isAccountOn(account.name) {
                    account.poller.start()
                } else {
                    account.poller.stop()
                }
            }
        }
        onChange?()
    }

    /// `nil` or "main" is the main account.
    func account(named name: String?) -> AccountLimits? {
        guard let name, name != ClaudeInstance.mainName else { return main }
        return extras.first { $0.name == name }
    }

    var store: ClaudeUsageStore {
        main.store
    }

    var connectionStatus: ClaudeConnectionStatus {
        main.connectionStatus
    }

    var connectError: String? {
        main.connectError
    }

    var isConnected: Bool {
        main.isConnected
    }

    /// Data can arrive from the status line, the usage API, or both.
    var hasDataSource: Bool {
        isConnected || settings.fetchFromAPI
    }

    var pollerStatus: UsagePollerStatus {
        main.poller.status
    }

    var refreshState: LimitsRefreshState {
        refreshState(for: main)
    }

    /// The notch's refresh control: only for the usage API, off while a fetch runs or Anthropic asked us to wait.
    func refreshState(for account: AccountLimits) -> LimitsRefreshState {
        guard settings.fetchFromAPI else { return .hidden }
        if account.poller.isFetching {
            return .fetching
        }
        if case let .rateLimited(until) = account.poller.status, until > account.store.now {
            return .unavailable
        }
        return .ready
    }

    var canConnect: Bool {
        main.connector.canConnect
    }

    var backupPath: String {
        main.connector.backupPath
    }

    /// The limits part of the popover subtitle; about the main account while it is on, else the first account on
    /// (an account that is off has no limits in the popover, accounts turned off spec §3).
    var subtitle: String {
        let account = accountsOn.first ?? main
        // With a working status line, its data matters more than a usage API problem (spec §10.4).
        if !account.isConnected, settings.fetchFromAPI, account.poller.status.isProblem,
           let problem = LimitsText.pollerStatusText(account.poller.status, now: account.store.now) {
            return problem
        }
        return LimitsText.rowSubtitle(
            isConnected: hasDataSource,
            currentWindows: account.store.currentWindows,
            age: account.store.age,
            connectedAt: settings.connectedAt,
            now: account.store.now
        )
    }

    var forecasts: [UsageWindowKind: Date] {
        forecasts(for: main)
    }

    func forecasts(for account: AccountLimits) -> [UsageWindowKind: Date] {
        guard settings.showForecast else { return [:] }
        var forecasts: [UsageWindowKind: Date] = [:]
        for window in account.store.currentWindows {
            forecasts[window.kind] = UsageForecast.exhaustion(window: window, now: account.store.now)
        }
        return forecasts
    }

    /// Accounts for the extra instances that exist at launch; call before `start()`.
    func setInstances(_ instances: [ClaudeInstance]) {
        for instance in instances where !instance.isMain && account(named: instance.name) == nil {
            if let account = makeAccount?(instance) {
                extras.append(account)
            }
        }
    }

    func start() {
        isStarted = true
        activity.onChange = { [weak self] active in self?.sessionActivityChanged(active) }
        activity.start()
        for account in accounts {
            begin(account)
        }
        reconcile()
    }

    /// A new instance gets an account, connected like the main one.
    func addAccount(for instance: ClaudeInstance) {
        guard !instance.isMain, account(named: instance.name) == nil, let account = makeAccount?(instance) else { return }
        extras.append(account)
        if isStarted {
            begin(account)
            reconcile()
        }
        onChange?()
    }

    /// Before an instance is forgotten: disconnect it, stop polling, delete its snapshot and alert memory.
    func removeAccount(named name: String) {
        guard let index = extras.firstIndex(where: { $0.name == name }) else { return }
        let account = extras.remove(at: index)
        account.disconnect()
        account.poller.stop()
        try? FileManager.default.removeItem(at: account.store.fileURL)
        settings.setFiredAlertKeys([], for: name)
        onChange?()
    }

    /// Connects every extra account that lacks what the main one has (spec §3.2); no confirmation.
    func reconcile() {
        guard main.isConnected else { return }
        for account in extras where !account.isConnected {
            account.connect()
        }
    }

    /// Reads every instance's account again, as Settings → Instances does when it shows them, except the accounts
    /// labelled in `skipped` or held back.
    func checkAccounts(skipping skipped: Set<String> = []) {
        skippingAccounts(skipped) {
            for account in accounts where !heldBack.contains(account.label) {
                account.store.checkAccount()
            }
        }
    }

    /// Runs `work` with the accounts labelled in `names` held back: `checkAccounts` skips them, and a move to another
    /// account noticed meanwhile hands them on with `onAccountChanged`.
    func skippingAccounts<Value>(_ names: Set<String>, _ work: () -> Value) -> Value {
        let previous = heldBack
        heldBack.formUnion(names)
        defer { heldBack = previous }
        return work()
    }

    /// A Settings control changed something the notch shows.
    func settingsChanged() {
        onChange?()
    }

    /// Called when the popover opens: refresh API data if it is more than a minute old.
    func popoverOpened() {
        guard settings.fetchFromAPI else { return }
        for account in accountsOn {
            account.poller.pollIfStale()
        }
    }

    func refreshNow() {
        guard settings.fetchFromAPI else { return }
        for account in accountsOn {
            account.poller.refreshNow()
        }
    }

    func setFetchFromAPI(_ enabled: Bool) {
        settings.fetchFromAPI = enabled
        for account in accounts {
            if enabled, isAccountOn(account.name) {
                account.poller.start()
            } else {
                account.poller.stop()
            }
        }
        onChange?()
    }

    /// With `reviewed`, writes only the reviewed files, each only if it is still as reviewed (settings diff spec §2.3).
    func connect(reviewed: [SettingsChange]? = nil) {
        func connect(_ account: AccountLimits) -> Bool {
            guard let reviewed else { return account.connect() }
            guard let change = reviewed.first(where: { $0.account == account.label }) else {
                // Nothing to write for this account: its file may already hold Workdeck's command.
                account.refreshStatus()
                return account.isConnected
            }
            return account.connect(reviewed: change)
        }
        if connect(main) {
            settings.connectedAt = store.now
            settings.isEnabled = true
            for account in extras where !account.isConnected {
                _ = connect(account)
            }
        }
        onChange?()
    }

    /// With `reviewed`, writes only the reviewed files, each only if it is still as reviewed (settings diff spec §2.3).
    func disconnect(reviewed: [SettingsChange]? = nil) {
        for account in accounts {
            if let reviewed {
                if let change = reviewed.first(where: { $0.account == account.label }) {
                    account.disconnect(reviewed: change)
                } else {
                    account.refreshStatus()
                }
            } else {
                account.disconnect()
            }
        }
        if main.connectError == nil {
            settings.connectedAt = nil
        }
        onChange?()
    }

    func reviewConnect() {
        openReview(.connect)
    }

    func reviewDisconnect() {
        openReview(.disconnect)
    }

    func cancelReview() {
        review = nil
    }

    /// Runs the reviewed action if every file is as its diff showed; otherwise shows the new diff (settings diff spec §2.3).
    func confirmReview() {
        guard let shown = review else { return }
        var current = makeReview(shown.action)
        guard current?.changes == shown.changes else {
            current?.changedSinceShown = true
            review = current
            onChange?()
            return
        }
        review = nil
        applyReview(shown.action, reviewed: shown.changes)
    }

    /// What the action would write for main and the extra accounts it changes, as `connect()` and `disconnect()` pick
    /// them. Never opens, replaces or closes the window's `review`; a planning error shows where the window shows it.
    func planReview(_ action: SettingsReviewAction) -> ReviewPlan {
        let candidates = action == .connect ? [main] + extras.filter { !$0.isConnected } : accounts
        var changes: [SettingsChange] = []
        for account in candidates {
            do {
                if let change = try account.plannedChange(action) {
                    changes.append(change)
                }
            } catch {
                account.report(error)
                // Main's file must be fixed before connecting; disconnecting still reviews the others, as
                // `disconnect()` goes on with them. An extra's error shows in Instances.
                if account === main, action == .connect {
                    return .failed(main.connectError ?? error.localizedDescription)
                }
            }
        }
        return changes.isEmpty ? .nothingToWrite : .changes(SettingsReview.ordered(changes))
    }

    /// What the window does when a plan has nothing to write (or could not be planned).
    func settleNothingToWrite(_ action: SettingsReviewAction) {
        switch action {
        case .connect:
            // The files may already hold Workdeck's command, put there outside Workdeck.
            for account in accounts {
                account.refreshStatus()
            }
        case .disconnect:
            // Workdeck's entries are already gone; disconnecting still updates the state.
            disconnect()
        }
        onChange?()
    }

    /// Writes a confirmed plan: only the reviewed files, each only if it is still as reviewed.
    func applyReview(_ action: SettingsReviewAction, reviewed: [SettingsChange]) {
        switch action {
        case .connect: connect(reviewed: reviewed)
        case .disconnect: disconnect(reviewed: reviewed)
        }
    }

    /// Every file `planReview` may read, for either action.
    var reviewFiles: [URL] {
        accounts.flatMap(\.connector.reviewFiles)
    }

    private func openReview(_ action: SettingsReviewAction) {
        review = makeReview(action)
        if review == nil {
            settleNothingToWrite(action)
        } else {
            onChange?()
        }
    }

    private func makeReview(_ action: SettingsReviewAction) -> SettingsReview? {
        guard case let .changes(changes) = planReview(action) else { return nil }
        return SettingsReview(kind: .statusLine, action: action, changes: changes)
    }

    /// Threshold and reset alerts since the previous call, per account and labeled with it; none while the
    /// indicator or every source is off.
    func takeAlerts() -> [LimitsAlert] {
        var alerts: [LimitsAlert] = []
        for account in accounts {
            let current = account.store.currentWindows
            defer { account.previousWindows = current }
            guard settings.isEnabled, hasDataSource, isAccountOn(account.name) else { continue }
            let fired = settings.firedAlertKeys(for: account.name)
            let result = LimitsAlertPolicy.evaluate(
                previous: account.previousWindows,
                current: current,
                thresholds: settings.thresholds,
                notifyOnReset: settings.notifyOnReset,
                firedKeys: fired,
                now: account.store.now
            )
            if result.firedKeys != fired {
                settings.setFiredAlertKeys(result.firedKeys, for: account.name)
            }
            // The main account's alerts keep no label: `LimitsText.alertAccount` reads that as "main".
            alerts += result.alerts.map { alert in account.name.map { alert.forAccount($0) } ?? alert }
        }
        return alerts
    }

    private func begin(_ account: AccountLimits) {
        account.start(
            onChange: { [weak self] in self?.onChange?() },
            onAccountChange: { [weak self] in
                guard let self else { return }
                onAccountChanged?(heldBack)
            }
        )
        account.poller.setPaused(!activity.isActive)
        if settings.fetchFromAPI, isAccountOn(account.name) {
            account.poller.start()
        }
    }

    /// No polling while the screen is locked or asleep; catch up as soon as someone is back.
    private func sessionActivityChanged(_ active: Bool) {
        for account in accounts {
            account.poller.setPaused(!active)
            if active, settings.fetchFromAPI, isAccountOn(account.name) {
                account.poller.pollIfStale()
            }
        }
    }
}
