import Foundation
import ServiceManagement

/// Workdeck's own login item, behind a protocol so tests never register the real one.
protocol LoginItemControlling {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemControlling {}

/// Why Launch at login did not change (CLI settings spec §5.2). The window's switch shows only the new state.
nonisolated enum LoginItemText {
    static let needsApproval = "Approve Workdeck in System Settings › General › Login Items on this Mac."
    /// Registered without an error, yet not on.
    static let didNotTurnOn = "macOS didn't turn it on."
    /// Unregistered without an error, yet still on.
    static let didNotTurnOff = "macOS didn't turn it off."

    /// "macOS didn't allow it: <the error's description>." with one period at the end.
    static func refused(_ error: any Error) -> String {
        var description = error.localizedDescription
        while description.hasSuffix(".") {
            description.removeLast()
        }
        return "macOS didn't allow it: \(description)."
    }
}
