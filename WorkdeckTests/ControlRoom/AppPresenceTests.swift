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

    private func detect(event: NSAppleEventDescriptor?, arguments: [String] = []) -> LaunchKind {
        LaunchKind.detect(arguments: ["/Applications/Workdeck.app/Contents/MacOS/Workdeck"] + arguments, event: event)
    }

    private func presence(opened: @escaping () -> Void = {}) -> (ControlRoomPresence, FakeActivationPolicy) {
        let policy = FakeActivationPolicy()
        return (ControlRoomPresence(policy: policy, openWindow: opened), policy)
    }

    @Test func aLoginLaunchOpensNothing() {
        let kind = detect(event: event(flag: OSType(keyAELaunchedAsLogInItem)))
        #expect(kind == .login)
        var opened = 0
        let (presence, _) = presence { opened += 1 }
        presence.launched(kind)
        #expect(!presence.shouldOpenAtLaunch(kind))
        #expect(opened == 0)
    }

    /// A launch event carrying a flag other than the login item's is taken as by hand. Spotlight (through
    /// CoreServicesUIAgent) and `open` launch with no flag and log `unknown` (manual pass, 2026-12-15), which opens the
    /// window too.
    @Test func aLaunchWithAFlagOtherThanLoginOpensTheWindow() {
        let kind = detect(event: event(flag: OSType(keyAELaunchedAsServiceItem)))
        #expect(kind == .byHand)
        var opened = 0
        let (presence, _) = presence { opened += 1 }
        presence.launched(kind)
        #expect(opened == 1)
    }

    @Test func anUnknownLaunchOpensTheWindow() {
        #expect(detect(event: event(flag: nil)) == .unknown)
        #expect(detect(event: nil) == .unknown)
        var opened = 0
        let (presence, _) = presence { opened += 1 }
        presence.launched(.unknown)
        #expect(opened == 1)
    }

    /// Another Mac's Try Now starts Workdeck so: whoever works at this Mac sees nothing of it.
    @Test func aBackgroundLaunchOpensNoWindow() {
        // `open` gives it no flag, and a flag would not count either.
        for flag in [nil, OSType(keyAELaunchedAsServiceItem), OSType(keyAELaunchedAsLogInItem)] {
            #expect(detect(event: event(flag: flag), arguments: ["--background"]) == .background)
        }
        #expect(detect(event: nil, arguments: ["--background"]) == .background)
        var opened = 0
        let (presence, policy) = presence { opened += 1 }
        presence.launched(.background)
        #expect(!presence.shouldOpenAtLaunch(.background))
        #expect(opened == 0)
        #expect(policy.calls.isEmpty)

        // Any other argument changes nothing, nor does where the app is.
        #expect(detect(event: event(flag: nil), arguments: ["-ApplePersistenceIgnoreState", "YES"]) == .unknown)
        #expect(LaunchKind.detect(arguments: ["--background"], event: nil) == .unknown)
        // It counts for the launch alone: a click on Workdeck opens the window as ever.
        presence.reopened()
        #expect(opened == 1)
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
