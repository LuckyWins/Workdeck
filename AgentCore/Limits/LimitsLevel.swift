import Foundation

nonisolated enum LimitsLevel: Equatable, Sendable {
    case noData
    case normal
    case warning
    case critical

    static func of(_ window: UsageWindow?, thresholds: [Int]) -> LimitsLevel {
        guard let window else { return .noData }
        let sorted = thresholds.sorted()
        if let second = sorted.last, sorted.count > 1, window.usedPercent >= Double(second) {
            return .critical
        }
        if let first = sorted.first, window.usedPercent >= Double(first) {
            return .warning
        }
        return .normal
    }
}

/// The warning and critical percentages the notch and the command share (Settings → Notch).
nonisolated enum LimitsThresholds {
    static let firstKey = "claudeLimits.firstThreshold"
    static let secondKey = "claudeLimits.secondThreshold"

    static func normalizedFirst(_ value: Int) -> Int {
        roundedToStep(min(max(value, 50), 95))
    }

    /// Above `first`, up to 100, in steps of 5.
    static func normalizedSecond(_ value: Int, above first: Int) -> Int {
        roundedToStep(min(max(value, first + 5), 100))
    }

    /// The stored thresholds, normalized; 80 and 95 when nothing is stored.
    static func read(from defaults: UserDefaults) -> [Int] {
        let first = normalizedFirst(defaults.object(forKey: firstKey) as? Int ?? 80)
        let second = normalizedSecond(defaults.object(forKey: secondKey) as? Int ?? 95, above: first)
        return [first, second]
    }

    private static func roundedToStep(_ value: Int) -> Int {
        Int((Double(value) / 5).rounded()) * 5
    }
}
