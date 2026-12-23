import Foundation
import Testing
@testable import Workdeck

/// The Add a Mac card's Mac, the way in there and adding it (other Macs spec §5).
@MainActor
struct AddMacModelTests {
    private let macs: ControlRoomMacsFixture
    private var adder: FakeMacAdder { macs.adder }

    init() throws {
        macs = try ControlRoomMacsFixture()
    }

    /// A card that just opened, with every Mac there is.
    private func opened() async -> AddMacModel {
        let model = AddMacModel(sources: macs.sources)
        macs.announce()
        #expect(await yields { model.finder.candidates.count == 3 })
        return model
    }

    /// Mac mini picked, which asks for a password.
    private func askedForPassword() async -> AddMacModel {
        let model = await opened()
        adder.refusals = [.needsPassword]
        model.picked = ControlRoomMacsFixture.mini
        #expect(await yields { model.way == .password("Mac mini") })
        return model
    }

    private static func found(_ name: String, _ host: String) -> MacTarget { .found(name: name, address: SSHAddress(host)!) }

    // MARK: Which Mac

    @Test func aPickLooksWithYourKeysFirst() async throws {
        let model = await opened()
        #expect(model.way == .nothing && !model.canAdd && model.picked == nil)
        adder.refusals = [.needsPassword]
        let answer = TestGate()
        adder.gate = answer.wait
        model.picked = ControlRoomMacsFixture.mini
        #expect(model.way == .looking && !model.canAdd)
        answer.open()
        #expect(await yields { model.way == .password("Mac mini") })
        #expect(adder.calls == [.look(Self.found("Mac mini", "mac-mini.local"))])
        #expect(model.user == "sam" && !model.canAdd && model.error == nil)

        adder.through = "gate.example.com"
        model.picked = ControlRoomMacsFixture.office
        #expect(await yields { model.way == .key("office-mini", through: "gate.example.com") })
        #expect(adder.calls.last == .look(.configHost("office-mini")))
        #expect(model.canAdd && adder.openLogins == 1)
        #expect(await model.add())
        #expect(adder.calls.last == .add(.mini) && adder.calls.count == 3 && adder.openLogins == 0)
    }

    @Test func anotherPickEndsTheFirst() async throws {
        let model = await opened()
        let gates = TestGates()
        adder.gate = gates.wait
        model.picked = ControlRoomMacsFixture.mini
        #expect(await yields { gates.count == 1 })
        model.picked = ControlRoomMacsFixture.studio
        #expect(await yields { gates.count == 2 })
        gates[1].open()
        #expect(await yields { model.way == .key("Studio", through: nil) })
        // The first one's login came all the same.
        gates[0].open()
        #expect(await yields { adder.openLogins == 1 })
        #expect(model.way == .key("Studio", through: nil))

        // Its password is not one for the next Mac.
        adder.gate = {}
        adder.refusals = [.needsPassword, .needsPassword]
        model.picked = ControlRoomMacsFixture.mini
        #expect(await yields { model.way == .password("Mac mini") })
        #expect(adder.openLogins == 0)
        (model.user, model.password) = ("kim", "hunter2")
        model.picked = ControlRoomMacsFixture.studio
        #expect(await yields { model.way == .password("Studio") })
        #expect(model.password.isEmpty && model.user == "sam")
    }

    /// It went to sleep, or its row is gone for another reason.
    @Test func aPickedMacStaysWhenItsRowGoes() async throws {
        let model = await askedForPassword()
        macs.announce(["Studio"])
        #expect(model.finder.target(ControlRoomMacsFixture.mini) == nil)
        model.password = "hunter2"
        #expect(await model.add())
        #expect(adder.calls.dropFirst() == [.signIn(Self.found("Mac mini", "mac-mini.local"), user: "sam", password: "hunter2"), .add(.mini)])
    }

    @Test func aTypedMacIsLookedForOnceTypingRests() async throws {
        let model = await opened()
        adder.refusals = [.needsPassword]
        model.picked = ControlRoomMacsFixture.mini
        #expect(await yields { model.way == .password("Mac mini") })
        adder.refusals = [.needsPassword]
        model.line = " kim@10.0"
        #expect(model.picked == nil && model.way == .nothing)
        #expect(await macs.clock.holds([AddMacModel.rest]))
        macs.clock.advance(by: .milliseconds(400))
        model.line = " kim@10.0.0.2 "
        #expect(await macs.clock.holds([AddMacModel.rest]))
        macs.clock.advance(by: .milliseconds(400))
        #expect(adder.calls.count == 1 && model.way == .nothing)
        macs.clock.advance(by: .milliseconds(200))
        #expect(await yields { model.way == .password("10.0.0.2") })
        #expect(adder.calls.dropFirst() == [.look(.address(user: "kim", SSHAddress("10.0.0.2")!))])
        #expect(model.user == "kim")

        // Return does not wait for that.
        model.line = "studio.local"
        let answer = TestGate()
        adder.gate = answer.wait
        model.tryAgain()
        #expect(model.way == .looking)
        answer.open()
        #expect(await yields { model.way == .key("studio.local", through: nil) })
        // A row takes the line's place.
        model.picked = ControlRoomMacsFixture.studio
        #expect(model.line.isEmpty && model.picked == ControlRoomMacsFixture.studio)
        #expect(await yields { model.way == .key("Studio", through: nil) })
        #expect(adder.openLogins == 1)
    }

    // MARK: Invitations

    @Test func aPastedInvitationIsKnown() async throws {
        let model = await opened()
        let text = ControlRoomMacsFixture.invitation()
        model.line = "\n\(text.prefix(60))\n  \(text.dropFirst(60)) "
        #expect(model.way == .invitation("Mac mini", minutes: 9) && model.canAdd && !model.isInvitationCut)
        // Nothing goes there before Add Mac.
        #expect(await macs.clock.holds([]))
        #expect(adder.calls.isEmpty)
        for (seconds, minutes) in [(3600, 10), (59, 1), (-300, 1)] {
            model.line = ControlRoomMacsFixture.invitation(for: TimeInterval(seconds))
            #expect(model.way == .invitation("Mac mini", minutes: minutes))
        }
        #expect(await model.add())
        #expect(adder.calls == [.redeem(.mini), .add(.mini)])
    }

    /// It is as secret as a whole one: `ssh` and name servers get nothing of it.
    @Test func aCutOneSaysSo() async throws {
        let model = await opened()
        let text = ControlRoomMacsFixture.invitation()
        for cut in [String(text.dropLast(20)), " \(text.prefix(30))", MacInvitation.prefix] {
            model.line = cut
            #expect(model.isInvitationCut && model.way == .nothing && !model.canAdd)
            // Return, which looks at once for what can be looked for.
            model.tryAgain()
            #expect(adder.calls.isEmpty)
        }
        model.line = String(text.dropFirst(MacInvitation.prefix.count + 3))
        #expect(!model.isInvitationCut && model.way == .nothing)
        model.tryAgain()
        #expect(adder.calls.isEmpty)
        model.line = text
        #expect(!model.isInvitationCut && model.canAdd)
    }

    // MARK: Adding

    @Test func whatWasTypedStaysAfterAnError() async throws {
        let model = await askedForPassword()
        (model.user, model.password) = (" kim ", "hunter1")
        adder.refusals = [.wrongPassword]
        #expect(await !model.add())
        #expect(model.error == .wrongPassword && !model.isAdding && model.canAdd)
        #expect(model.user == " kim " && model.password == "hunter1" && model.way == .password("Mac mini"))
        model.password = "hunter2"
        #expect(model.error == nil)
        #expect(await model.add())
        let target = Self.found("Mac mini", "mac-mini.local")
        #expect(adder.calls.dropFirst() == [.signIn(target, user: "kim", password: "hunter1"), .signIn(target, user: "kim", password: "hunter2"),
                                            .add(.mini)])

        // One that is not there: the line stays, and Try Again looks for it anew.
        adder.refusals = [.noAnswer]
        model.line = "10.0.0.2"
        model.tryAgain()
        #expect(await yields { model.error == .noAnswer })
        #expect(model.line == "10.0.0.2" && model.way == .nothing && model.name == "10.0.0.2")
        model.tryAgain()
        #expect(model.error == nil)
        #expect(await yields { model.way == .key("10.0.0.2", through: nil) })
    }

    /// A login is good for one try.
    @Test func afterAFailedAddItSignsInAnew() async throws {
        let model = await opened()
        model.picked = ControlRoomMacsFixture.mini
        #expect(await yields { model.canAdd })
        adder.addRefusals = [.keysRefused]
        #expect(await !model.add())
        #expect(model.error == .keysRefused && adder.openLogins == 0 && model.canAdd)
        #expect(await model.add())
        let look = FakeMacAdder.Call.look(Self.found("Mac mini", "mac-mini.local"))
        #expect(adder.calls == [look, .add(.mini), look, .add(.mini)])
    }

    @Test func addingTwiceIsOneAdd() async throws {
        let model = await opened()
        model.picked = ControlRoomMacsFixture.mini
        #expect(await yields { model.canAdd })
        let gate = TestGate()
        adder.addGate = gate.wait
        let first = Task { await model.add() }
        #expect(await yields { adder.calls.last == .add(.mini) })
        #expect(model.isAdding && !model.canAdd)
        #expect(await !model.add())
        gate.open()
        #expect(await first.value)
        #expect(adder.calls.count == 2)
    }

    // MARK: Closing

    @Test func closingForgetsThePassword() async throws {
        let model = await askedForPassword()
        #expect(macs.isLooking)
        model.password = "hunter2"
        var shown = ""
        dump(model, to: &shown)
        #expect(!(shown + "\(model)" + String(reflecting: model)).contains("hunter2"))
        model.close()
        #expect(model.password.isEmpty && model.line.isEmpty && model.picked == nil && model.way == .nothing)
        #expect(!macs.isLooking && model.finder.candidates.isEmpty)

        // An open login and an invitation go with it.
        let other = await opened()
        other.picked = ControlRoomMacsFixture.mini
        #expect(await yields { adder.openLogins == 1 })
        other.close()
        #expect(adder.openLogins == 0 && !other.canAdd)
        let invited = await opened()
        invited.line = ControlRoomMacsFixture.invitation()
        invited.close()
        #expect(invited.line.isEmpty && !invited.canAdd)
    }

    /// `workdeck /macs` has the finder too: it is not ended under it.
    @Test func theCommandGoesOnLooking() async throws {
        let model = await opened()
        macs.isCommandLooking = true
        model.close()
        #expect(macs.isLooking)
        macs.isCommandLooking = false
        await opened().close()
        #expect(!macs.isLooking)
    }

    @Test func aClosedCardAddsNothing() async throws {
        let model = await askedForPassword()
        model.password = "hunter2"
        let gate = TestGate()
        adder.gate = gate.wait
        let adding = Task { await model.add() }
        #expect(await yields { adder.calls.count == 2 })
        model.close()
        gate.open()
        #expect(await !adding.value)
        #expect(await yields { adder.openLogins == 0 })
        #expect(adder.calls.count == 2, "It was added after the card closed")
        #expect(await !model.add())
    }
}
