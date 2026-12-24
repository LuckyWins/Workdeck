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
        // This Mac's user is most often not the one there.
        #expect(model.user == "" && !model.canAdd && model.error == nil)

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
        #expect(model.password.isEmpty && model.user == "")
    }

    /// It went to sleep, or its row is gone for another reason.
    @Test func aPickedMacStaysWhenItsRowGoes() async throws {
        let model = await askedForPassword()
        macs.announce(["Studio"])
        #expect(model.finder.target(ControlRoomMacsFixture.mini) == nil)
        model.password = "hunter2"
        #expect(!model.canAdd)
        model.user = "sam"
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

    @Test func aNameWithASpaceIsToldAtTheLine() async throws {
        let model = await opened()
        for (line, problem) in [("Sam Rivers", nil), ("Sam Rivers@studio.local", "A user name has no spaces. It is the short one, like “sam”."),
                                (" sam@studio.local ", nil)] as [(String, String?)] {
            model.line = line
            #expect(model.lineProblem == problem)
            guard problem != nil else { continue }
            model.tryAgain()
            #expect(!model.canAdd && adder.calls.isEmpty)
        }
    }

    // MARK: Adding

    @Test func whatWasTypedStaysAfterAnError() async throws {
        let model = await askedForPassword()
        (model.user, model.password) = (" kim ", "hunter1")
        adder.refusals = [.wrongPassword(user: "kim")]
        #expect(await !model.add())
        #expect(model.error == .wrongPassword(user: "kim") && !model.isAdding && model.canAdd)
        #expect(model.user == " kim " && model.password == "hunter1" && model.way == .password("Mac mini"))
        // One press was one try.
        #expect(adder.calls.count == 2)
        model.user = "sam"
        #expect(model.error == nil && model.password == "hunter1" && model.way == .password("Mac mini"))
        adder.refusals = [.wrongPassword(user: "sam")]
        #expect(await !model.add())
        (model.user, model.password) = ("kim", "hunter2")
        #expect(model.error == nil)
        #expect(await model.add())
        let target = Self.found("Mac mini", "mac-mini.local")
        #expect(adder.calls.dropFirst() == [.signIn(target, user: "kim", password: "hunter1"), .signIn(target, user: "sam", password: "hunter1"),
                                            .signIn(target, user: "kim", password: "hunter2"),
                                            .add(.mini)])

        // One that is not there: the line stays, and Try Again looks for it anew.
        let another = await opened()
        await expectTheLineToStay(another)
    }

    private func expectTheLineToStay(_ model: AddMacModel) async {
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

    // MARK: The name there

    @Test func theNameComesOnlyFromTheLineOrTheConfiguration() async throws {
        let model = await opened()
        #expect(model.user == "")
        adder.refusals = [.needsPassword, .needsPassword, .needsPassword]
        model.line = "sam@10.0.0.7"
        model.tryAgain()
        #expect(await yields { model.way == .password("10.0.0.7") })
        #expect(model.user == "sam")
        adder.configuredUser = "kim"
        model.picked = ControlRoomMacsFixture.office
        #expect(await yields { model.way == .password("office-mini") })
        #expect(model.user == "kim")
        // What was typed with the address counts more.
        model.line = "sam@10.0.0.7"
        model.tryAgain()
        #expect(await yields { model.way == .password("10.0.0.7") })
        #expect(model.user == "sam")
    }

    @Test(arguments: [
        ("Sam Rivers", "A user name has no spaces. It is the short one, like “sam”."), ("sam/rivers", "This is not a user name. It is the short one, like “sam”."),
        ("-oProxyCommand=id", "This is not a user name. It is the short one, like “sam”."), (" sam.rivers ", nil), ("", nil),
    ] as [(String, String?)]) func aNameThatCannotBeOneIsSaidBefore(name: String, problem: String?) async throws {
        let model = await askedForPassword()
        (model.user, model.password) = (name, "hunter2")
        #expect(model.userProblem == problem && model.canAdd == (problem == nil && !name.isEmpty))
        guard !model.canAdd else { return }
        #expect(await !model.add())
        #expect(adder.calls.count == 1 && model.password == "hunter2")
    }

    // MARK: Added

    /// Mac mini added and connected, in the list under `mini`.
    private func added() async -> AddMacModel {
        macs.addsForReal()
        let model = await opened()
        model.picked = ControlRoomMacsFixture.mini
        #expect(await yields { model.canAdd })
        #expect(await model.add())
        return model
    }

    @Test func theLastStepNamesIt() async throws {
        let model = await added()
        defer { macs.controller.stop() }
        #expect(model.step == .added(.made()) && model.naming?.text == "mini" && model.naming?.fullName == "Mac mini")
        #expect(!model.canAdd && model.way == .nothing && !macs.isLooking)
        #expect(!String(reflecting: model.step).contains("mini"))
        model.naming?.text = "Attic"
        model.close()
        #expect(macs.controller.macs.map(\.name) == ["Attic"] && macs.stored.map(\.givenName) == ["Attic"])
        // It is saved once: a name given since stays.
        macs.controller.rename(.mini, to: "Cellar")
        model.close()
        #expect(macs.controller.macs.map(\.name) == ["Cellar"])
    }

    @Test func theSuggestionIsNotSavedAsAGivenName() async throws {
        let model = await added()
        defer { macs.controller.stop() }
        model.close()
        #expect(macs.controller.macs.map(\.name) == ["mini"] && macs.stored.map(\.givenName) == [nil])
    }

    @Test func whatIsMissingThereIsSaidOnceItIsKnown() async throws {
        let model = await added()
        defer { macs.controller.stop() }
        #expect(model.there == nil && model.isAwaitingState)
        await macs.says(hooks: false, tmux: true)
        #expect(model.there?.hasClaudeHooks == false && !model.isAwaitingState)
        // They were turned on while the card shows.
        macs.clock.advance(by: OtherMacs.pause)
        await macs.says(hooks: true, tmux: true)
        #expect(await yields { model.there?.hasClaudeHooks == true })
    }

    @Test func withoutAStateNothingIsClaimed() async throws {
        let model = await added()
        defer { macs.controller.stop() }
        #expect(await yields { macs.clock.left.contains(AddMacModel.stateLimit) })
        macs.clock.advance(by: AddMacModel.stateLimit)
        #expect(await yields { !model.isAwaitingState })
        #expect(model.there == nil)
    }

    @Test func whatIsMissingInWords() {
        func rows(_ claude: Bool, _ codex: Bool, _ tmux: Bool) -> [String] {
            ControlRoomText.addMacThere(MacState(chats: [], hasTmux: tmux, hasClaudeHooks: claude, hasCodexHooks: codex)).map(\.title)
        }
        #expect(rows(true, false, true) == ["Its chats are in the list."])
        #expect(rows(false, true, true) == ["Its chats are in the list."])
        let (noTmux, hooksOff) = (ControlRoomMacNote.noTmux.text, ControlRoomMacNote.hooksOff.text)
        #expect(rows(false, false, true) == ["tmux", hooksOff])
        #expect(rows(true, false, false) == [noTmux, "Session hooks"])
        #expect(rows(false, false, false) == [noTmux, hooksOff])
        // What to do there is How to…'s, word for word.
        let missing = ControlRoomText.addMacThere(MacState(chats: [], hasTmux: false, hasClaudeHooks: false, hasCodexHooks: false))
        #expect(missing.map(\.note) == [.noTmux, .hooksOff].map { ControlRoomMacHelp(name: "that Mac", note: $0).steps })
    }

    // MARK: Closing

    @Test func closingForgetsThePassword() async throws {
        let model = await askedForPassword()
        #expect(macs.isLooking)
        (model.user, model.password) = ("kimberly", "hunter2")
        adder.refusals = [.wrongPassword(user: "kimberly")]
        #expect(await !model.add())
        var shown = ""
        dump(model, to: &shown)
        dump(model.error, to: &shown)
        shown += "\(model)" + String(reflecting: model) + "\(String(describing: model.error))" + String(reflecting: model.error)
        #expect(!shown.contains("hunter2") && !shown.contains("kimberly") && shown.contains("wrongPassword"))
        model.close()
        #expect(model.user.isEmpty && model.password.isEmpty && model.line.isEmpty && model.picked == nil && model.way == .nothing)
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
        (model.user, model.password) = ("sam", "hunter2")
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
