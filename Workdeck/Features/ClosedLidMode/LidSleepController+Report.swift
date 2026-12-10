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

    func set(_ on: Bool) async {
        await setEnabled(on)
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
