import Foundation
import Testing
@testable import Workdeck

struct LimitsLevelTests {
    private func window(_ percent: Double) -> UsageWindow {
        UsageWindow(kind: .fiveHour, usedPercent: percent, resetsAt: Date(timeIntervalSince1970: 0))
    }

    @Test func levelsFollowThresholds() {
        #expect(LimitsLevel.of(window(79), thresholds: [80, 95]) == .normal)
        #expect(LimitsLevel.of(window(80), thresholds: [80, 95]) == .warning)
        #expect(LimitsLevel.of(window(95), thresholds: [80, 95]) == .critical)
        #expect(LimitsLevel.of(nil, thresholds: [80, 95]) == .noData)
    }

    @Test func readDefaultsToEightyAndNinetyFive() {
        #expect(LimitsThresholds.read(from: makeTestDefaults()) == [80, 95])
    }

    @Test func readReturnsStoredValues() {
        let defaults = makeTestDefaults()
        defaults.set(70, forKey: LimitsThresholds.firstKey)
        defaults.set(90, forKey: LimitsThresholds.secondKey)
        #expect(LimitsThresholds.read(from: defaults) == [70, 90])
    }

    @Test func readNormalizesLikeSettings() {
        let defaults = makeTestDefaults()
        defaults.set(97, forKey: LimitsThresholds.firstKey)
        defaults.set(50, forKey: LimitsThresholds.secondKey)
        #expect(LimitsThresholds.read(from: defaults) == [95, 100])
    }
}
