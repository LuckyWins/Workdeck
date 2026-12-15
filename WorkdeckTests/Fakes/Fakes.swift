import Foundation
@testable import Workdeck

@MainActor
final class FakeHelperClient: HelperClientProtocol {
    var onInterruption: (() -> Void)?
    var sleepDisabled = false
    var versionString = "1.0 (1)"
    /// Errors thrown by successive `version()` calls before it starts succeeding.
    var versionErrors: [any Error] = []
    var setError: (any Error)?
    var readError: (any Error)?
    private(set) var setCalls: [Bool] = []
    private(set) var synchronousRestoreCount = 0
    private(set) var announceCount = 0

    func announceRestartSynchronously() {
        announceCount += 1
    }

    /// The next calls of `setSleepDisabled` that fail before it starts succeeding.
    var setFailures = 0
    /// The next calls of `isSleepDisabled` that fail before it starts succeeding.
    var readFailures = 0

    /// When set, `setSleepDisabled` suspends until `releaseHeldSets()` is called; every held call is released.
    var holdSets = false
    private var heldSets: [CheckedContinuation<Void, Never>] = []
    var isSetHeld: Bool { !heldSets.isEmpty }

    func releaseHeldSets() {
        let held = heldSets
        heldSets = []
        held.forEach { $0.resume() }
    }

    func setSleepDisabled(_ disabled: Bool) async throws {
        setCalls.append(disabled)
        if holdSets {
            await withCheckedContinuation { heldSets.append($0) }
        }
        if let setError { throw setError }
        if setFailures > 0 {
            setFailures -= 1
            throw HelperClientError.connectionFailed("busy")
        }
        sleepDisabled = disabled
    }

    /// When set, `isSleepDisabled()` suspends until `releaseHeldRead()` is called; every held read is released.
    var holdReads = false
    private var heldReads: [CheckedContinuation<Void, Never>] = []
    var isReadHeld: Bool { !heldReads.isEmpty }

    func releaseHeldRead() {
        let held = heldReads
        heldReads = []
        held.forEach { $0.resume() }
    }

    func isSleepDisabled() async throws -> Bool {
        if holdReads {
            await withCheckedContinuation { heldReads.append($0) }
        }
        if let readError { throw readError }
        if readFailures > 0 {
            readFailures -= 1
            throw HelperClientError.connectionFailed("starting")
        }
        return sleepDisabled
    }

    /// An XPC connection made before the helper was unregistered: calls fail until `resetConnection()`.
    var isConnectionStale = false
    private(set) var resetCount = 0

    func resetConnection() {
        resetCount += 1
        isConnectionStale = false
    }

    private(set) var versionCount = 0

    func version() async throws -> String {
        versionCount += 1
        if isConnectionStale { throw HelperClientError.connectionFailed("invalid destination port") }
        if !versionErrors.isEmpty { throw versionErrors.removeFirst() }
        return versionString
    }

    func restoreSleepSynchronously() {
        synchronousRestoreCount += 1
        sleepDisabled = false
    }

    /// Simulates the helper process crashing and launchd relaunching it. A helper started on a handover record keeps
    /// sleep disabled (`keepingSleepDisabled`) until a Workdeck takes the hold or its grace ends.
    func simulateRestart(keepingSleepDisabled: Bool = false) {
        if !keepingSleepDisabled {
            sleepDisabled = false
        }
        onInterruption?()
    }
}

@MainActor
final class FakeHelperInstaller: HelperInstallerProtocol {
    var status: HelperStatus
    /// Status the installer moves to when `register()` is called.
    var statusAfterRegister: HelperStatus = .enabled
    private(set) var registerCount = 0
    private(set) var unregisterCount = 0
    private(set) var openSettingsCount = 0

    init(status: HelperStatus = .enabled) {
        self.status = status
    }

    /// Register calls refused right after an unregister, while macOS still removes the old job
    /// ("Job is not allowed to bootstrap").
    var registerRefusalsAfterUnregister = 0
    private var pendingRefusals = 0

    func register() throws {
        registerCount += 1
        if pendingRefusals > 0 {
            pendingRefusals -= 1
            status = .notRegistered
            throw NSError(domain: "SMAppServiceErrorDomain", code: 1)
        }
        status = statusAfterRegister
        if status == .requiresApproval {
            throw NSError(domain: "SMAppServiceErrorDomain", code: 1)
        }
    }

    func unregister() async throws {
        unregisterCount += 1
        status = .notRegistered
        pendingRefusals = registerRefusalsAfterUnregister
    }

    func openApprovalSettings() {
        openSettingsCount += 1
    }
}

@MainActor
final class FakePowerSourceMonitor: PowerSourceMonitoring {
    var current: PowerSnapshot
    var onChange: ((PowerSnapshot) -> Void)?

    init(_ current: PowerSnapshot = PowerSnapshot(isOnBattery: false, batteryPercent: 80)) {
        self.current = current
    }

    func emit(_ snapshot: PowerSnapshot) {
        current = snapshot
        onChange?(snapshot)
    }
}

@MainActor
final class FakeThermalMonitor: ThermalMonitoring {
    var current: ProcessInfo.ThermalState = .nominal
    var onChange: ((ProcessInfo.ThermalState) -> Void)?

    func emit(_ state: ProcessInfo.ThermalState) {
        current = state
        onChange?(state)
    }
}
