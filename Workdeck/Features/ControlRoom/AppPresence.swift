import AppKit
import Carbon.HIToolbox

/// How the app was started, read from its arguments and its launch Apple event (control room spec §3).
nonisolated enum LaunchKind: String, Equatable, Sendable {
    /// Started as a login item: nothing opens.
    case login
    /// Started with a flag other than login: Control Room opens.
    case byHand
    /// macOS gave no flag: Spotlight, Finder and `open` launch this way; the window opens.
    case unknown
    /// Another Mac asked for it (other Macs spec §4): nothing opens.
    case background

    /// The argument first: `open` gives such a launch no flag of its own. Then `keyAEPropData` of the launch event. Only a
    /// login flag and a different, present flag are told apart; an event without the parameter is `.unknown`, since a login
    /// launch may arrive that way too.
    static func detect(arguments: [String], event: NSAppleEventDescriptor?) -> LaunchKind {
        if arguments.dropFirst().contains(AppLink.backgroundArgument) { return .background }
        guard let flag = event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData)) else { return .unknown }
        if flag.enumCodeValue == OSType(keyAELaunchedAsLogInItem) { return .login }
        return .byHand
    }
}

/// The app's activation policy, behind a protocol so the presence can be tested.
protocol ActivationPolicySetting {
    func set(_ policy: NSApplication.ActivationPolicy)
    /// Brings the app forward; after `.regular`, so the window is not left behind other apps.
    func activate()
}

struct SystemActivationPolicy: ActivationPolicySetting {
    func set(_ policy: NSApplication.ActivationPolicy) {
        NSApp.setActivationPolicy(policy)
    }

    func activate() {
        NSApp.activate()
    }
}

/// Workdeck shows in the Dock and ⌘Tab while Control Room is open and goes back to the menu bar when it closes; it
/// opens the window when the app is reopened or started any way but as a login item or for another Mac (spec §12.1).
final class ControlRoomPresence {
    private let policy: any ActivationPolicySetting
    private let openWindow: () -> Void

    init(policy: any ActivationPolicySetting, openWindow: @escaping () -> Void) {
        self.policy = policy
        self.openWindow = openWindow
    }

    /// The controller's `onOpenChange`.
    func windowOpenChanged(_ isOpen: Bool) {
        policy.set(isOpen ? .regular : .accessory)
        if isOpen { policy.activate() }
    }

    func shouldOpenAtLaunch(_ kind: LaunchKind) -> Bool {
        kind != .login && kind != .background
    }

    func launched(_ kind: LaunchKind) {
        if shouldOpenAtLaunch(kind) { openWindow() }
    }

    /// Spotlight, Launchpad, Finder or the Dock while Workdeck runs.
    func reopened() {
        openWindow()
    }
}
