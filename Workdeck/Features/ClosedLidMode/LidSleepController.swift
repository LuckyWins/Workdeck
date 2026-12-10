import Foundation
import Observation

/// Owns Closed-Lid Mode: talks to the helper, applies safeguards, and exposes state to the UI.
@Observable
final class LidSleepController {
    enum Notice: Equatable {
        /// A safeguard or helper restart turned the mode off.
        case cutoff(CutoffReason)
        /// Enabling was refused because a safeguard condition already holds.
        case refused(CutoffReason)
    }

    private(set) var helperStatus: HelperStatus
    private(set) var isActive = false
    private(set) var isBusy = false
    private(set) var notice: Notice?
    private(set) var lastError: String?
    private(set) var power: PowerSnapshot
    /// macOS refused the replaced helper's registration at first; Workdeck keeps trying in the background.
    private(set) var isRestartingHelper = false

    /// Latest safeguard check started by a monitor event; exposed so tests can await it.
    @ObservationIgnored private(set) var safeguardTask: Task<Void, Never>?
    /// Latest resync started by a helper interruption; exposed so tests can await it.
    @ObservationIgnored private(set) var interruptionTask: Task<Void, Never>?
    /// The background restart of a helper macOS would not register at once; exposed so tests can await it.
    @ObservationIgnored private(set) var helperRestartTask: Task<Void, Never>?

    @ObservationIgnored private let helper: any HelperClientProtocol
    @ObservationIgnored private let installer: any HelperInstallerProtocol
    @ObservationIgnored private let powerMonitor: any PowerSourceMonitoring
    @ObservationIgnored private let thermalMonitor: any ThermalMonitoring
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let appVersion: String
    @ObservationIgnored private var helperVersionChecked = false
    @ObservationIgnored private let takeoverRetryDelay: Duration
    @ObservationIgnored private let registerRetryDelay: Duration
    @ObservationIgnored private let helperRestartDelays: [Duration]
    @ObservationIgnored private let reconnectDelays: [Duration]
    /// Register attempts after an unregister: macOS refuses them until it has removed the old job.
    static let registerAttempts = 12
    /// The pauses before each background register attempt once the quick ones failed: about three minutes in all.
    /// After an update macOS kept refusing the new helper for minutes (accepted 3.5 and 6 minutes after the unregister).
    static let helperRestartDelays: [Duration] = [1, 2, 4, 8, 16, 30, 30, 30, 30, 30].map { .seconds($0) }
    /// The pauses before each fresh connection to a helper that runs an older build: one that notices its executable
    /// was replaced refuses once and exits, and launchd starts the new one (helper self-replace spec §3).
    /// About 12 s in all, past launchd's 10 s `ThrottleInterval` for a helper started just before it left.
    static let reconnectDelays: [Duration] = [.milliseconds(250), .milliseconds(500), .seconds(1), .seconds(2), .seconds(4), .seconds(4)]
    /// This Workdeck turned sleep off itself, so the helper counts it as the holder.
    @ObservationIgnored private var holdsHelper = false
    /// Set when a safeguard check arrived while another helper call was in flight.
    @ObservationIgnored private var safeguardCheckPending = false

    init(
        helper: any HelperClientProtocol,
        installer: any HelperInstallerProtocol,
        powerMonitor: any PowerSourceMonitoring,
        thermalMonitor: any ThermalMonitoring,
        settings: AppSettings,
        appVersion: String,
        takeoverRetryDelay: Duration = .seconds(1),
        registerRetryDelay: Duration = .milliseconds(250),
        helperRestartDelays: [Duration] = LidSleepController.helperRestartDelays,
        reconnectDelays: [Duration] = LidSleepController.reconnectDelays
    ) {
        self.reconnectDelays = reconnectDelays
        self.takeoverRetryDelay = takeoverRetryDelay
        self.registerRetryDelay = registerRetryDelay
        self.helperRestartDelays = helperRestartDelays
        self.helper = helper
        self.installer = installer
        self.powerMonitor = powerMonitor
        self.thermalMonitor = thermalMonitor
        self.settings = settings
        self.appVersion = appVersion
        helperStatus = installer.status
        power = powerMonitor.current

        powerMonitor.onChange = { [weak self] snapshot in
            self?.power = snapshot
            self?.scheduleSafeguardCheck()
        }
        thermalMonitor.onChange = { [weak self] _ in
            self?.scheduleSafeguardCheck()
        }
        helper.onInterruption = { [weak self] in
            self?.handleHelperInterruption()
        }
    }

    var threshold: Int {
        settings.batteryThreshold
    }

    /// The Mac's heat as the safeguard reads it; for the command's report.
    var thermalState: ProcessInfo.ThermalState {
        thermalMonitor.current
    }

    /// The remembered choice: on until the user turns it off or a safeguard does (closed-lid persistence spec §3.1).
    var isWanted: Bool {
        settings.closedLidModeWanted
    }

    /// A remembered choice can always be turned off, also while the helper waits for approval.
    var canToggle: Bool {
        !isBusy && (helperStatus == .enabled || helperStatus == .notRegistered || (isWanted && !isActive))
    }

    func setEnabled(_ enabled: Bool) async {
        if enabled {
            await enable()
        } else {
            await disable(reason: nil)
        }
    }

    func enable() async {
        guard !isBusy, !isActive else { return }
        isBusy = true
        defer { endBusy() }
        notice = nil
        lastError = nil

        power = powerMonitor.current
        let decision = SafeguardPolicy.evaluate(power: power, thermal: thermalMonitor.current, threshold: threshold)
        if case let .cutoff(reason) = decision {
            notice = .refused(reason)
            settings.closedLidModeWanted = false
            return
        }
        // Remembered even while the helper waits for approval: it turns on once the helper is ready.
        settings.closedLidModeWanted = true
        guard await prepareHelper(registerIfNeeded: true) else { return }

        do {
            try await helper.setSleepDisabled(true)
            isActive = true
            holdsHelper = true
        } catch {
            lastError = error.localizedDescription
            await syncState()
        }
    }

    /// Turns the mode off. `reason` is set when a safeguard, not the user, triggered it.
    func disable(reason: CutoffReason?) async {
        // The user's switch or a safeguard: either way the choice is forgotten (closed-lid persistence spec §3.1).
        settings.closedLidModeWanted = false
        guard isActive, !isBusy else { return }
        isBusy = true
        defer { endBusy() }
        lastError = nil

        do {
            try await helper.setSleepDisabled(false)
            isActive = false
            holdsHelper = false
            notice = reason.map(Notice.cutoff)
        } catch {
            lastError = error.localizedDescription
            await syncState()
        }
    }

    /// Re-reads helper status and the real system setting. Called on launch and whenever the popover opens.
    func refresh() async {
        guard !isBusy else { return }
        isBusy = true
        // An error left by an earlier call must not stop the mode from coming back.
        lastError = nil
        power = powerMonitor.current
        _ = await prepareHelper(registerIfNeeded: false)
        await syncState()
        endBusy()
        await resumeRememberedMode()
    }

    /// Sleep already off (a Workdeck that restarted within the grace period, or the first launch of this version) is
    /// taken over and remembered; a remembered choice turns the mode on (closed-lid persistence spec §3.1, §3.3).
    private func resumeRememberedMode() async {
        // An error in this refresh (a helper just replaced and not up yet) must not stop the mode from coming back.
        guard helperStatus == .enabled else { return }
        if isActive {
            // A Workdeck that comes back applies the safeguards before it keeps the Mac awake (spec §3.1, §3.5).
            power = powerMonitor.current
            if case let .cutoff(reason) = SafeguardPolicy.evaluate(power: power, thermal: thermalMonitor.current, threshold: threshold) {
                await disable(reason: reason)
                return
            }
            settings.closedLidModeWanted = true
            await takeOverHold()
        } else if isWanted {
            // A helper the new build just replaced may need a moment to start: try a few times, 1, 2, 4, 8 s apart.
            for attempt in 0..<5 where isWanted && !isActive {
                if attempt > 0 {
                    try? await Task.sleep(for: takeoverRetryDelay * (1 << (attempt - 1)))
                    // Check the helper's version again: the last attempt may have reinstalled it.
                    helperVersionChecked = false
                }
                await enable()
            }
        }
    }

    /// Become the holder in the helper once, so its grace period ends and a later crash starts a new one. A helper that
    /// was just replaced may not answer at once: retry before its grace runs out.
    private func takeOverHold() async {
        for attempt in 0..<3 where !holdsHelper {
            if attempt > 0 {
                try? await Task.sleep(for: takeoverRetryDelay)
                // Turned off during the wait: never turn sleep off again behind the user's back. Turned off and on
                // again: `enable` holds the helper already.
                guard isActive, isWanted, !holdsHelper else { return }
            }
            if (try? await helper.setSleepDisabled(true)) != nil {
                holdsHelper = true
            }
        }
    }

    /// Re-checks safeguards, e.g. after the battery threshold changed.
    func scheduleSafeguardCheck() {
        safeguardTask = Task { await evaluateSafeguards() }
    }

    func openApprovalSettings() {
        installer.openApprovalSettings()
    }

    /// Terminated by a signal (a restart, `make install`): tells the helper Workdeck will be back, so the mode survives
    /// (closed-lid persistence spec §3.4).
    func announceRestart() {
        if isActive {
            helper.announceRestartSynchronously()
        }
    }

    /// Restores sleep before the app exits; the helper also does this when the connection drops.
    func prepareForTermination() {
        if isActive {
            helper.restoreSleepSynchronously()
        }
    }

    private func evaluateSafeguards() async {
        guard !isBusy else {
            // Thermal notifications fire only on change, so a skipped check must be retried.
            safeguardCheckPending = true
            return
        }
        guard isActive else { return }
        let decision = SafeguardPolicy.evaluate(power: power, thermal: thermalMonitor.current, threshold: threshold)
        if case let .cutoff(reason) = decision {
            await disable(reason: reason)
        }
    }

    private func endBusy() {
        isBusy = false
        if safeguardCheckPending {
            safeguardCheckPending = false
            scheduleSafeguardCheck()
        }
    }

    private func syncState() async {
        helperStatus = installer.status
        guard helperStatus == .enabled else {
            isActive = false
            holdsHelper = false
            return
        }
        do {
            isActive = try await helper.isSleepDisabled()
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Registers the helper if requested and replaces it when its version differs from the app's.
    private func prepareHelper(registerIfNeeded: Bool) async -> Bool {
        helperStatus = installer.status
        if helperStatus != .enabled, registerIfNeeded {
            do {
                try installer.register()
            } catch {
                // Registration "fails" while approval is pending; only surface other failures.
                if installer.status == .notRegistered {
                    lastError = error.localizedDescription
                }
            }
            // A connection made before this registration points nowhere.
            helper.resetConnection()
            helperStatus = installer.status
        }
        guard helperStatus == .enabled else { return false }
        guard !helperVersionChecked else { return true }

        do {
            let helperVersion = try await currentHelperVersion()
            helperVersionChecked = true
            if helperVersion != appVersion {
                // It answered, so it accepted the connection: a helper that can leave on its own would have refused.
                // An older one (1.1.3 and before) stays until it is reinstalled.
                await reinstallHelper()
            }
        } catch HelperClientError.connectionFailed {
            // A running helper whose binary was replaced (app update or rebuild) refuses the connection and exits, or
            // (1.1.3 and older) fails the code-signing check; a fresh connection reaches the new binary, otherwise
            // reinstalling makes launchd start it.
            helperVersionChecked = true
            if await !reconnectToReplacedHelper() {
                await reinstallHelper()
            }
        } catch {
            lastError = error.localizedDescription
            return false
        }
        return helperStatus == .enabled
    }

    /// The helper's version; a failed connection is tried once more on a fresh one, since a connection made before
    /// the helper was (re)registered fails without saying anything about the helper.
    private func currentHelperVersion() async throws -> String {
        do {
            return try await helper.version()
        } catch HelperClientError.connectionFailed {
            helper.resetConnection()
            return try await helper.version()
        }
    }

    /// Fresh connections, a little apart, until one answers this build's version: no unregister needed.
    private func reconnectToReplacedHelper() async -> Bool {
        for delay in reconnectDelays {
            try? await Task.sleep(for: delay)
            helper.resetConnection()
            if (try? await helper.version()) == appVersion {
                return true
            }
        }
        return false
    }

    /// Replaces the running helper with this build's. macOS refuses a register while it still removes the old job
    /// ("Job is not allowed to bootstrap"): registering is retried for a few seconds, then in the background for about
    /// three minutes (`restartHelperInBackground`).
    private func reinstallHelper() async {
        try? await installer.unregister()
        helper.resetConnection()
        for attempt in 0..<Self.registerAttempts {
            if attempt > 0 {
                try? await Task.sleep(for: registerRetryDelay)
            }
            try? installer.register()
            if installer.status == .enabled || installer.status == .requiresApproval {
                break
            }
        }
        helper.resetConnection()
        helperStatus = installer.status
        if helperStatus == .notRegistered {
            restartHelperInBackground()
        }
    }

    /// Keeps registering a helper macOS refused right after its unregister, with growing pauses; once it is registered
    /// the remembered mode turns on again (`refresh`). A helper still missing after all of them is reported instead of
    /// leaving the mode silently off.
    private func restartHelperInBackground() {
        guard helperRestartTask == nil else { return }
        isRestartingHelper = true
        helperRestartTask = Task { [weak self, helperRestartDelays] in
            for delay in helperRestartDelays {
                try? await Task.sleep(for: delay)
                guard let self, !Task.isCancelled else { return }
                // `enable` may have registered it meanwhile.
                if installer.status == .notRegistered {
                    try? installer.register()
                }
                guard installer.status == .notRegistered else {
                    helper.resetConnection()
                    finishHelperRestart()
                    await refresh()
                    return
                }
            }
            guard let self else { return }
            finishHelperRestart()
            helperStatus = installer.status
            lastError = "Workdeck could not restart its helper. Turn Closed-Lid Mode off and on again."
        }
    }

    private func finishHelperRestart() {
        isRestartingHelper = false
        helperRestartTask = nil
    }

    private func handleHelperInterruption() {
        let wasActive = isActive
        isActive = false
        holdsHelper = false
        helperVersionChecked = false
        // The relaunched helper resets sleep on startup; resync to confirm.
        interruptionTask = Task {
            await syncState()
            guard wasActive else { return }
            if isActive {
                // A replaced helper handed the hold over: the new one keeps sleep off only until its grace ends, unless
                // this Workdeck takes the hold (helper self-replace spec §2.3).
                if isWanted {
                    await takeOverHold()
                }
                return
            }
            // The remembered choice survives the helper's restart: turn the mode on again once it answers.
            if isWanted {
                // Not when the user turned the helper off (Login Items): that would register it again.
                if helperStatus == .enabled {
                    await enable()
                }
            } else {
                notice = .cutoff(.helperRestarted)
            }
        }
    }
}
