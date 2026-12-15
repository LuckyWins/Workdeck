import Foundation

/// What the `workdeck` command reads and switches over the app's socket (CLI spec §7.3): the switch's own path.
extension LidSleepController: LidControlling {
    var report: LidReport {
        var unavailable: String?
        if case let .unavailable(message) = helperStatus {
            unavailable = message
        }
        // The subtitle's text, only when it explains a refusal, a cut-off or an error.
        var noticeText: String?
        if lastError != nil || notice != nil || unavailable != nil {
            noticeText = ClosedLidModeSubtitle.make(
                helperStatus: helperStatus,
                isActive: isActive,
                isWanted: isWanted,
                isRestartingHelper: isRestartingHelper,
                power: power,
                threshold: threshold,
                notice: notice,
                lastError: lastError
            ).text
        }
        return LidReport(
            isActive: isActive,
            isWanted: isWanted,
            needsApproval: helperStatus == .requiresApproval,
            unavailable: unavailable,
            onBattery: power.isOnBattery,
            batteryPercent: power.batteryPercent,
            threshold: threshold,
            thermal: Self.thermalName(thermalState),
            notice: noticeText
        )
    }

    func set(_ on: Bool) async -> String? {
        await set(on, settle: Self.settleWait)
    }

    /// How long a request waits for the controller to finish what it is doing.
    static let settleWait: Duration = .seconds(10)
    static let busyText = "Closed-Lid Mode is changing right now. Try again in a moment."
    static let approvalText = "Approve Workdeck's helper in System Settings › General › Login Items on this Mac."

    /// Applies `on` through the switch's path, only where the switch could (`canToggle`). The switch is disabled while
    /// the controller is busy, so a request waits for it: a change called meanwhile would be dropped (`disable` forgets
    /// the choice but leaves the mode on, and the call in flight then carries on with the old choice).
    func set(_ on: Bool, settle: Duration) async -> String? {
        let deadline = ContinuousClock.now + settle
        while isBusy {
            guard ContinuousClock.now < deadline else { return Self.busyText }
            do {
                try await Task.sleep(for: .milliseconds(50))
            } catch {
                return Self.busyText
            }
        }
        // Already off: nothing to change, whatever the helper's state.
        if !on, !isActive, !isWanted {
            return nil
        }
        // With the helper not ready, the switch shows a remembered choice on and can only turn it off.
        let helperReady = helperStatus == .enabled || helperStatus == .notRegistered
        guard canToggle, helperReady || !on else {
            switch helperStatus {
            case .requiresApproval: return Self.approvalText
            case let .unavailable(message): return message
            case .notRegistered, .enabled: return Self.busyText
            }
        }
        // No suspension between these checks and `setEnabled` marking the controller busy.
        await setEnabled(on)
        return nil
    }

    nonisolated static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        // A state added later never reads as normal.
        @unknown default: "serious"
        }
    }
}
