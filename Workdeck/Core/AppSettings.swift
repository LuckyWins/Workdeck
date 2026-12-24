import Foundation
import Observation
import ServiceManagement

@Observable
final class AppSettings {
    static let thresholdRange = BatteryFloor.range
    static let thresholdStep = BatteryFloor.step
    static let defaultThreshold = 20
    static let thresholdOptions = BatteryFloor.options

    private enum Keys {
        static let batteryThreshold = "batteryThreshold"
        static let closedLidModeWanted = "closedLidMode.wanted"
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let loginItem: any LoginItemControlling

    /// Battery percentage below which Closed-Lid Mode turns itself off while on battery.
    var batteryThreshold: Int {
        didSet {
            let normalized = Self.normalizedThreshold(batteryThreshold)
            if normalized != batteryThreshold {
                batteryThreshold = normalized
            }
            defaults.set(batteryThreshold, forKey: Keys.batteryThreshold)
        }
    }

    /// The user wants Closed-Lid Mode: kept across restarts of Workdeck and the Mac until the user turns it off or a
    /// safeguard does (closed-lid persistence spec §3.1).
    var closedLidModeWanted: Bool {
        didSet { defaults.set(closedLidModeWanted, forKey: Keys.closedLidModeWanted) }
    }

    private(set) var launchAtLogin: Bool

    init(defaults: UserDefaults = .standard, loginItem: any LoginItemControlling = SMAppService.mainApp) {
        self.defaults = defaults
        self.loginItem = loginItem
        let stored = defaults.object(forKey: Keys.batteryThreshold) as? Int
        batteryThreshold = Self.normalizedThreshold(stored ?? Self.defaultThreshold)
        closedLidModeWanted = defaults.bool(forKey: Keys.closedLidModeWanted)
        launchAtLogin = loginItem.status == .enabled
    }

    /// `nil` once the login item is as asked, else why not (CLI settings spec §5.2); the switch shows the new state
    /// either way.
    @discardableResult
    func setLaunchAtLogin(_ enabled: Bool) -> String? {
        var failure: (any Error)?
        do {
            if enabled {
                try loginItem.register()
            } else {
                try loginItem.unregister()
            }
        } catch {
            failure = error
        }
        // The status reflects what actually happened.
        let status = loginItem.status
        launchAtLogin = status == .enabled
        guard launchAtLogin != enabled else { return nil }
        if enabled, status == .requiresApproval {
            return LoginItemText.needsApproval
        }
        if let failure {
            return LoginItemText.refused(failure)
        }
        return enabled ? LoginItemText.didNotTurnOn : LoginItemText.didNotTurnOff
    }

    /// The login item as it is now: System Settings changes it too.
    func refreshLaunchAtLogin() {
        let isOn = loginItem.status == .enabled
        if isOn != launchAtLogin { launchAtLogin = isOn }
    }

    /// Clamps to `thresholdRange` and rounds to the nearest `thresholdStep`.
    static func normalizedThreshold(_ value: Int) -> Int {
        let clamped = min(max(value, thresholdRange.lowerBound), thresholdRange.upperBound)
        let steps = (Double(clamped) / Double(thresholdStep)).rounded()
        return Int(steps) * thresholdStep
    }
}
