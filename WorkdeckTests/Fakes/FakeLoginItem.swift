import Foundation
import ServiceManagement
@testable import Workdeck

/// The app's login item as the test sets it; the real one is never registered.
@MainActor
final class FakeLoginItem: LoginItemControlling {
    var status: SMAppService.Status = .notRegistered
    /// The status `register()` leaves, also when it throws.
    var statusAfterRegister: SMAppService.Status = .enabled
    /// The status `unregister()` leaves when it does not throw.
    var statusAfterUnregister: SMAppService.Status = .notRegistered
    /// Thrown by `register()` and `unregister()`.
    var error: (any Error)?
    private(set) var registers = 0
    private(set) var unregisters = 0

    func register() throws {
        registers += 1
        status = statusAfterRegister
        if let error { throw error }
    }

    func unregister() throws {
        unregisters += 1
        if let error { throw error }
        status = statusAfterUnregister
    }
}
