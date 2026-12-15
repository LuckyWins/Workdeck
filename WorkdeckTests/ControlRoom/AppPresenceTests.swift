import AppKit
import Carbon.HIToolbox
import Testing
@testable import Workdeck

@MainActor
final class FakeActivationPolicy: ActivationPolicySetting {
    var policies: [NSApplication.ActivationPolicy] = []
    var calls: [String] = []
    func set(_ policy: NSApplication.ActivationPolicy) { policies.append(policy); calls.append("\(policy.rawValue)") }
    func activate() { calls.append("activate") }
}

@MainActor
struct AppPresenceTests {
    private func event(flag: OSType?) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication),
            targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
        )
        if let flag { event.setParam(NSAppleEventDescriptor(enumCode: flag), forKeyword: AEKeyword(keyAEPropData)) }
        return event
    }

    private func presence(opened: @escaping () -> Void = {}) -> (ControlRoomPresence, FakeActivationPolicy) {
        let policy = FakeActivationPolicy()
        return (ControlRoomPresence(policy: policy, openWindow: opened), policy)
    }

    @Test func aLoginLaunchOpensNothing() {
        let kind = LaunchKind.detect(event: event(flag: OSType(keyAELaunchedAsLogInItem)))
        #expect(kind == .login)
        var opened = 0
        let (presence, _) = presence { opened += 1 }
        presence.launched(kind)
        #expect(!presence.shouldOpenAtLaunch(kind))
        #expect(opened == 0)
    }

    /// A launch event carrying a flag other than the login item's is taken as by hand. A launch from Spotlight or Finder
    /// usually carries no flag at all and logs `unknown`, which opens nothing: the rule for it is decided after the
    /// manual pass (`docs/testing.md` CR4, CR5).
    @Test func aLaunchWithAFlagOtherThanLoginOpensTheWindow() {
        let kind = LaunchKind.detect(event: event(flag: OSType(keyAELaunchedAsServiceItem)))
        #expect(kind == .byHand)
        var opened = 0
        let (presence, _) = presence { opened += 1 }
        presence.launched(kind)
        #expect(opened == 1)
    }

    @Test func anUnknownLaunchOpensNothing() {
        #expect(LaunchKind.detect(event: event(flag: nil)) == .unknown)
        #expect(LaunchKind.detect(event: nil) == .unknown)
        var opened = 0
        let (presence, _) = presence { opened += 1 }
        presence.launched(.unknown)
        #expect(opened == 0)
    }

    @Test func reopenOpensTheWindow() {
        var opened = 0
        let (presence, _) = presence { opened += 1 }
        presence.reopened()
        #expect(opened == 1)
    }

    @Test func thePolicyFollowsTheWindow() {
        let (presence, policy) = presence()
        presence.windowOpenChanged(true)
        presence.windowOpenChanged(false)
        #expect(policy.policies == [.regular, .accessory])
    }

    @Test func openingActivatesAfterTheDockPolicy() {
        let (presence, policy) = presence()
        presence.windowOpenChanged(true)
        presence.windowOpenChanged(false)
        #expect(policy.calls == ["\(NSApplication.ActivationPolicy.regular.rawValue)", "activate", "\(NSApplication.ActivationPolicy.accessory.rawValue)"])
    }

    @Test func anOpenBeforeTheMenuBarIsReadyRunsLater() {
        var activated = 0
        let opener = WindowOpener(activate: { activated += 1 })
        opener.open("control-room")
        var opened: [String] = []
        opener.setPerform { opened.append($0) }
        #expect(opened == ["control-room"])
        #expect(activated == 1)
        opener.open("chats")
        #expect(opened == ["control-room", "chats"])
    }
}
