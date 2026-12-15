import Foundation
import ServiceManagement
import Testing
@testable import Workdeck

@MainActor
struct AppSettingsTests {
    private func makeDefaults() -> UserDefaults {
        makeTestDefaults()
    }

    @Test func theChoiceIsStored() {
        let defaults = makeDefaults()
        #expect(!AppSettings(defaults: defaults).closedLidModeWanted)
        AppSettings(defaults: defaults).closedLidModeWanted = true
        #expect(AppSettings(defaults: defaults).closedLidModeWanted)
    }

    @Test func defaultsToTwentyPercent() {
        #expect(AppSettings(defaults: makeDefaults()).batteryThreshold == 20)
    }

    @Test func persistsThreshold() {
        let defaults = makeDefaults()
        AppSettings(defaults: defaults).batteryThreshold = 35
        #expect(AppSettings(defaults: defaults).batteryThreshold == 35)
    }

    @Test func normalizesOutOfRangeStoredValue() {
        let defaults = makeDefaults()
        defaults.set(90, forKey: "batteryThreshold")
        #expect(AppSettings(defaults: defaults).batteryThreshold == 50)
    }

    @Test(arguments: [(3, 10), (10, 10), (22, 20), (23, 25), (50, 50), (99, 50)])
    func normalizedThreshold(input: Int, expected: Int) {
        #expect(AppSettings.normalizedThreshold(input) == expected)
    }

    @Test func offersTenToFiftyInStepsOfFive() {
        #expect(AppSettings.thresholdOptions == [10, 15, 20, 25, 30, 35, 40, 45, 50])
    }

    // MARK: Launch at login (CLI settings spec §5.2)

    @Test func launchAtLoginStartsFromTheLoginItem() {
        let item = FakeLoginItem()
        item.status = .enabled
        #expect(AppSettings(defaults: makeDefaults(), loginItem: item).launchAtLogin)
        item.status = .requiresApproval
        #expect(!AppSettings(defaults: makeDefaults(), loginItem: item).launchAtLogin)
    }

    @Test func launchAtLoginRegistersAndUnregisters() {
        let item = FakeLoginItem()
        let settings = AppSettings(defaults: makeDefaults(), loginItem: item)
        #expect(settings.setLaunchAtLogin(true) == nil)
        #expect(settings.launchAtLogin)
        #expect(settings.setLaunchAtLogin(false) == nil)
        #expect(!settings.launchAtLogin)
        #expect(item.registers == 1)
        #expect(item.unregisters == 1)
    }

    /// macOS may throw as it asks for approval; the approval is what the user can act on.
    @Test func approvalAfterRegisteringIsARefusal() {
        let item = FakeLoginItem()
        item.statusAfterRegister = .requiresApproval
        item.error = NSError(domain: "SMAppServiceErrorDomain", code: 1)
        let settings = AppSettings(defaults: makeDefaults(), loginItem: item)
        #expect(settings.setLaunchAtLogin(true) == "Approve Workdeck in System Settings › General › Login Items on this Mac.")
        #expect(!settings.launchAtLogin)
    }

    @Test func aThrowingRegisterSaysWhy() {
        let item = FakeLoginItem()
        item.statusAfterRegister = .notRegistered
        item.error = NSError(domain: "SMAppServiceErrorDomain", code: 1, userInfo: [NSLocalizedDescriptionKey: "Operation not permitted."])
        let settings = AppSettings(defaults: makeDefaults(), loginItem: item)
        // One period, also when the description ends with one.
        #expect(settings.setLaunchAtLogin(true) == "macOS didn't allow it: Operation not permitted.")
    }

    @Test func registeringThatLeavesItOffSaysSo() {
        let item = FakeLoginItem()
        item.statusAfterRegister = .notRegistered
        let settings = AppSettings(defaults: makeDefaults(), loginItem: item)
        #expect(settings.setLaunchAtLogin(true) == "macOS didn't turn it on.")
        #expect(!settings.launchAtLogin)
    }

    @Test func unregisteringThatLeavesItOnSaysSo() {
        let item = FakeLoginItem()
        item.status = .enabled
        item.statusAfterUnregister = .enabled
        let settings = AppSettings(defaults: makeDefaults(), loginItem: item)
        #expect(settings.setLaunchAtLogin(false) == "macOS didn't turn it off.")
        #expect(settings.launchAtLogin)
    }

    @Test func turningOffAnItemThatIsOffIsNoRefusal() {
        let item = FakeLoginItem()
        item.error = NSError(domain: "SMAppServiceErrorDomain", code: 1)
        let settings = AppSettings(defaults: makeDefaults(), loginItem: item)
        #expect(settings.setLaunchAtLogin(false) == nil)
        #expect(!settings.launchAtLogin)
    }

    @Test func anUnregisterThatFailsSaysWhy() {
        let item = FakeLoginItem()
        item.status = .enabled
        item.error = NSError(domain: "SMAppServiceErrorDomain", code: 1, userInfo: [NSLocalizedDescriptionKey: "Operation not permitted"])
        let settings = AppSettings(defaults: makeDefaults(), loginItem: item)
        #expect(settings.setLaunchAtLogin(false) == "macOS didn't allow it: Operation not permitted.")
        #expect(settings.launchAtLogin)
    }
}
