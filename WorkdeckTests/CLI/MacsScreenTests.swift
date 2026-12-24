import Foundation
import Testing
@testable import Workdeck

/// `/macs` as artboard 0S draws it, 58 columns wide.
struct MacsScreenTests {
    private typealias F = InteractiveFixtures
    /// 190 characters, as drawn.
    static let invitation = "workdeck-invite-qSyY3v6ysjB6f2RsDLHZg8RakGnRAxPcTM82aLz4EJqqeJJA8AP2PL8LUWNk9urPMvNaVBZcLKSEXV5poApuwXEV"
        + "Y5VgvWMggwMDSByY7bBm3cZao6AeCwMqNHzR5fYiYjS2fGoy24Z8UCdFPXiqZKXTvkFVuWVM4FrKxvVgLxDF"
    static let candidates = [
        MacCandidate(id: "network/studio.local", name: "Studio", detail: "studio.local", kind: .network),
        MacCandidate(id: "config/office-mini", name: "office-mini", detail: "through gate.example.com", kind: .config),
    ]
    /// 18:20 of `fixedNow`'s day: Office mini was last seen at 18:04.
    static let evening = fixedNow.addingTimeInterval(6 * 3600 + 20 * 60)

    @MainActor static func report(invited: Bool = false, candidates: [MacCandidate] = []) -> MacsReport {
        var report = FakeMacsControl.sample
        report.invitation = invited ? .init(text: invitation, until: evening.addingTimeInterval(9 * 60 + 41)) : nil
        report.candidates = candidates
        return report
    }

    static func state(_ load: MacsLoad?) -> InteractiveState {
        var state = F.state()
        #expect(InteractiveModel.runCommand("macs", &state) == [.loadMacs])
        var data = state.data
        data.macs = load
        InteractiveModel.replaceData(data, &state)
        return state
    }

    static func lines(_ state: InteractiveState, width: Int = 58, height: Int = 40) -> [StyledLine] {
        var state = state
        state.now = evening
        return InteractiveModel.lines(state, width: width, height: height, now: evening, calendar: F.utc)
    }

    static func text(_ state: InteractiveState, width: Int = 58, height: Int = 40) -> [String] { lines(state, width: width, height: height).map(\.plainText) }

    @discardableResult
    private func press(_ keys: [TerminalKey], _ state: inout InteractiveState) -> [InteractiveEffect] {
        keys.flatMap { InteractiveModel.handle($0, &state, now: Self.evening) }
    }

    private func typed(_ text: String) -> [TerminalKey] { text.map(TerminalKey.character) }

    @MainActor static func invited() -> InteractiveState {
        var state = state(.report(report(invited: true)))
        state.selection = 1
        return state
    }

    @MainActor static func signingIn() -> InteractiveState {
        var state = state(.report(report(candidates: candidates)))
        InteractiveModel.push(.addMac, &state)
        state.macs.signIn = MacSignIn(target: "network/studio.local", name: "Studio", user: "sam")
        state.macs.signIn?.password = "password"
        return state
    }

    @MainActor @Test func theScreenIsAsDrawn() throws {
        let list = Self.lines(Self.invited())
        #expect(list.map(\.plainText) == [
            " Macs",
            "",
            " See this one",
            "   MacBook Pro        ● connected  since today",
            " › + Invite another Mac…",
            "",
            " Seen from here",
            "   Office mini        ○ offline · 18:04",
            "   + Add a Mac…",
            "",
            " Invitation · works once, for 9:41 more",
            " workdeck-invite-qSyY3v6ysjB6f2RsDLHZg8RakGnRAxPcTM82",
            " aLz4EJqqeJJA8AP2PL8LUWNk9urPMvNaVBZcLKSEXV5poApuwXEV",
            " Y5VgvWMggwMDSByY7bBm3cZao6AeCwMqNHzR5fYiYjS2fGoy24Z8",
            " UCdFPXiqZKXTvkFVuWVM4FrKxvVgLxDF",
            " Paste it in Add a Mac on the other Mac.",
            "",
            " ⏎ done · x cancel the invitation",
        ])
        #expect(try #require(list.line(containing: "MacBook Pro")).role(of: "● connected") == .level(.normal))
        #expect(try #require(list.line(containing: "Office mini")).role(of: "○ offline · 18:04") == .dim)
        #expect(try #require(list.line(containing: "Invite another")).role(of: "+ Invite another Mac…") == .bold)

        #expect(Self.text(Self.signingIn()) == [
            " Add a Mac",
            "",
            " On this network",
            " › Studio             studio.local",
            "",
            " From your SSH config",
            "   office-mini        through gate.example.com",
            "",
            " Not in the list",
            "   Paste an invitation, or type user@host",
            "",
            "",
            " ╭─ Sign in to Studio ──────────────────────────────╮",
            " │ User name  sam                                   │",
            " │ Password   ••••••••▍                             │",
            " │ The short one. `whoami` in Terminal there prints │",
            " │ it.                                              │",
            " │ Used once, not saved.                            │",
            " ╰──────────────────────────────────────────────────╯",
            "",
            " ⏎ add · esc back",
        ])
    }

    @MainActor @Test func anInvitationIsNotShownWhileTyped() {
        var state = Self.state(.report(Self.report()))
        press([.down, .down, .down, .enter], &state)
        #expect(state.screen == .addMac)
        press(typed("workdeck-invite-"), &state)
        press(typed("qSyY"), &state)
        #expect(Self.text(state).contains(" › " + String(repeating: "•", count: 20) + "▍"))
        // A paste with the breaks its terminal made: the first ⏎ sends nothing, and the rest goes on.
        let whole = MacInvitation(mac: .mini, name: "Mac mini", user: "sam", addresses: [], hostKey: SSHKeyPair().publicKey, key: SSHKeyPair(), until: Self.evening).text
        press([.escape], &state)
        #expect(press(typed(String(whole.prefix(52))) + [.enter], &state).isEmpty)
        #expect(Self.text(state).last == " This invitation is not complete. Copy it again.")
        #expect(press(typed(" " + whole.dropFirst(52)) + [.enter], &state) == [.addMac(MacToAdd(target: whole, name: "Mac mini"))])
        #expect(!Self.text(state).joined().contains("workdeck-invite"))
        var dumped = "\(state) "
        dump(state, to: &dumped)
        #expect(!dumped.contains(whole.prefix(30)))
        // It goes with the screen.
        press([.escape, .escape, .escape], &state)
        #expect(state.screen == .home && state.macs == MacsEntry() && state.data.macs == nil)
    }

    /// A space is not dropped unseen: "SamRivers" would be tried.
    @MainActor @Test func aNameWithASpaceIsToldInTheLine() {
        var state = Self.state(.report(Self.report()))
        press([.down, .down, .down, .enter] + typed("Sam Rivers@studio.local"), &state)
        #expect(Self.text(state).contains(" › Sam Rivers@studio.local▍"))
        #expect(press([.enter], &state).isEmpty)
        #expect(state.message?.plainText.replacing("\n", with: " ") == "A user name has no spaces. It is the short one, like “sam”.")
        // One around it is no part of it.
        press([.escape] + typed(" sam@studio.local "), &state)
        #expect(press([.enter], &state) == [.addMac(MacToAdd(target: "sam@studio.local", name: "studio.local", user: "sam"))])
    }

    /// Either name is one `workdeck macs remove` takes, so both show, as there.
    @MainActor @Test func theShortNameShowsToo() {
        var report = Self.report()
        report.macs[0].shortName = "Attic"
        var state = Self.state(.report(report))
        #expect(Self.text(state).contains { $0.contains("Office mini · Attic") && $0.contains("offline") })
        press([.down, .down, .enter], &state)
        #expect(Self.text(state).contains { $0.contains("Office mini · Attic") })
        press([.character("2")], &state)
        #expect(Self.text(state).contains { $0.contains("Remove Office mini · Attic?") })
    }

    @MainActor @Test func thePasswordLeavesTheStateAsItIsSent() throws {
        var state = Self.signingIn()
        var dumped = "\(state) "
        dump(state, to: &dumped)
        #expect(!dumped.contains("password: \"password"))
        let effects = press([.enter], &state)
        #expect(effects == [.addMac(MacToAdd(target: "network/studio.local", name: "Studio", user: "sam", password: "password"))])
        #expect(state.macs.signIn?.password == "")
        #expect("\(effects)" == "[Workdeck.InteractiveEffect.addMac(MacToAdd)]")
        // The name can be changed; without a password nothing is sent.
        press([.tab, .backspace] + typed("x"), &state)
        #expect(state.macs.signIn?.user == "sax")
        #expect(press([.enter, .enter], &state).isEmpty)
        #expect(state.macs.signIn?.isOnPassword == true)
        press([.escape], &state)
        #expect(state.macs.signIn == nil && state.screen == .addMac)
    }

    @Test func aSignInIsInNoDescription() {
        var signIn = MacSignIn(target: "workdeck-invite-abc", name: "Studio", user: "sam")
        signIn.password = "s3cret"
        var dumped = "\(signIn) \(String(reflecting: signIn)) "
        dump(signIn, to: &dumped)
        #expect(!dumped.contains("s3cret") && !dumped.contains("workdeck-invite"))
    }

    @MainActor static func runner(_ link: FakeAppLinking, _ environment: CLIEnvironment) -> EffectRunner {
        EffectRunner(environment: environment, terminal: SystemTerminal(calls: .none), launcher: HereLauncher(),
                     linkStore: ChatLinkStore(defaults: environment.appDefaults), appLink: link)
    }

    /// Studio's box after a password did not add it: every step is the view's own.
    @MainActor static func refused(by error: MacAddError = .wrongPassword(user: "sam")) async throws -> InteractiveState {
        let link = FakeAppLinking(timeline: TmuxTimeline(tmux: try FakeTmux()))
        let (runner, listed) = (runner(link, .test()), report(candidates: candidates))
        var (state, renderer) = (state(.report(listed)), FrameRenderer())
        InteractiveModel.push(.addMac, &state)
        state.viewWidth = 58
        let text = error.message("Studio").replacing("\n", with: " ")
        let failure = error == .wrongPassword(user: "sam") ? AppLinkError.passwordRefused(text) : .failed(text)
        let typed = "sam".map(TerminalKey.character) + [.tab] + "password".map(TerminalKey.character)
        for (keys, error) in [([], .failed(AppLink.needsPassword)), (typed, failure)] {
            link.respond = { $0 == .macAdd ? .failure(error) : .success(AppLinkResponse(macs: listed)) }
            for effect in (keys + [.enter]).flatMap({ InteractiveModel.handle($0, &state, now: evening) }) {
                _ = await runner.perform(effect, state: &state, renderer: &renderer)
            }
        }
        return state
    }

    @MainActor @Test func aRefusedPasswordStaysInItsBox() async throws {
        let lines = Self.text(try await Self.refused())
        #expect(lines.contains(" │ Password   ••••••••▍                             │"))
        #expect(lines.suffix(3) == [
            " Studio did not let “sam” in. Check the name: `whoami` in", " Terminal there prints it. System Settings → General →",
            " Sharing → Remote Login → ⓘ: this user is allowed.",
        ])
    }

    /// The name is asked for first, as nothing is known of it, and one that cannot be a user's goes nowhere.
    @MainActor @Test func theNameIsAskedFor() {
        var state = Self.signingIn()
        state.macs.signIn = MacSignIn(target: "network/studio.local", name: "Studio", user: "")
        #expect(state.macs.signIn?.isOnPassword == false)
        #expect(Self.text(state).contains(" │ User name  ▍                                     │"))
        #expect(press(typed("Sam Rivers") + [.enter], &state).isEmpty)
        #expect(state.macs.signIn?.isOnPassword == false)
        #expect(state.message?.plainText.replacing("\n", with: " ") == "A user name has no spaces. It is the short one, like “sam”.")
        #expect(press([.tab] + typed("password") + [.enter], &state).isEmpty)
        #expect(state.macs.signIn?.password == "password" && state.macs.signIn?.isOnPassword == false)
    }

    /// It is shown as dots: nobody would see that the old one is still before what they type.
    @MainActor @Test func whatIsTypedNextReplacesARefusedPassword() async throws {
        let refused = try await Self.refused()
        for (keys, password) in [(typed("new"), "new"), ([.backspace], ""), ([.backspace] + typed("n"), "n"), ([.tab, .backspace, .tab] + typed("n"), "n")] {
            var state = refused
            #expect(press(keys, &state).isEmpty)
            #expect(state.macs.signIn?.password == password)
        }
        // Sent again it is the same.
        var state = refused
        #expect(press([.enter], &state) == [.addMac(MacToAdd(target: "network/studio.local", name: "Studio", user: "sam", password: "password"))])
        // Another error says nothing against it.
        state = try await Self.refused(by: .noAnswer)
        press([.backspace] + typed("x"), &state)
        #expect(state.macs.signIn?.password == "passworx")
    }

    @MainActor @Test func theInvitationsKeys() {
        var state = Self.invited()
        #expect(press([.character("x")], &state) == [.cancelMacInvitation])
        #expect(press([.enter], &state).isEmpty)
        #expect(!Self.text(state).joined().contains("workdeck-invite"))
        // It is still good: Invite shows it again instead of ending it with a new one.
        #expect(press([.enter], &state).isEmpty)
        #expect(Self.text(state).joined().contains("workdeck-invite"))
        // Over, it is gone, whatever the last answer had.
        state.data.macs = .report({ var report = Self.report(invited: true); report.invitation?.until = Self.evening; return report }())
        #expect(!Self.text(state).joined().contains("workdeck-invite"))
        #expect(press([.enter], &state) == [.inviteMac])
    }

    @MainActor @Test func aMacsBoxFitsItsState() {
        var state = Self.state(.report(Self.report()))
        press([.enter], &state)
        #expect(Self.text(state).contains { $0.contains("❯ 1. Remove…") })
        #expect(!Self.text(state).joined().contains("Try Now"))
        press([.escape, .down, .down, .enter], &state)
        let id = "seen/" + MacID.studio.text
        var other = state
        #expect(press([.enter], &other) == [.tryMac(id)])
        #expect(press([.character("2")], &state).isEmpty)
        let question = Self.text(state).joined(separator: "\n")
        #expect(question.contains("Remove Office mini?") && question.contains("Office mini is offline, so this Mac's key"))
        #expect(press([.character("1")], &state) == [.removeMac(id, wasConnected: false)])
        #expect(state.screen == .macs)
    }

    @MainActor @Test func itFitsAnyTerminal() {
        for state in [Self.invited(), Self.signingIn(), Self.state(.report(Self.report())), Self.state(nil), Self.state(.unreachable(AppLinkError.nobodyLoggedIn.message))] {
            for width in [20, 40, 58, 120] {
                for height in [10, 24] {
                    let lines = Self.text(state, width: width, height: height)
                    #expect(lines.count < height && lines.allSatisfy { CLIText.displayWidth($0) < width })
                }
            }
        }
        // The box and what the keys do stay.
        let short = Self.text(Self.signingIn(), height: 12)
        #expect(short.last == " ⏎ add · esc back" && short.contains { $0.contains("Password") } && short.contains { $0.contains("› Studio") })
    }

    @MainActor @Test func withoutRemoteLoginThereIsNoInvite() {
        var report = Self.report()
        report.isRemoteLoginOn = false
        let state = Self.state(.report(report))
        #expect(Self.text(state).contains { $0.contains("Other Macs connect through Remote Login.") })
        #expect(!InteractiveModel.itemKeys(state).contains(MacsScreen.inviteKey))
    }

    /// The pictures of the report: only where the variable names a file.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKDECK_MACS_SCREENS"] != nil)) func printTheScreens() async throws {
        var typing = Self.state(.report(Self.report()))
        press([.down, .down, .down, .enter] + typed("sam@studio.local"), &typing)
        let failed = try await Self.refused()
        var remove = Self.state(.report(Self.report()))
        press([.down, .down, .enter, .character("2")], &remove)
        let remoteOff = MacsReport(visitors: [], macs: [], isRemoteLoginOn: false, candidates: [])
        let screens: [(String, [String])] = [
            ("/macs with an invitation, 58 columns", Self.text(Self.invited())), ("Add a Mac, signing in, 58 columns", Self.text(Self.signingIn())),
            ("Empty lists", Self.text(Self.state(.report(MacsReport(visitors: [], macs: [], candidates: []))))),
            ("Remote Login off", Self.text(Self.state(.report(remoteOff)))), ("Typing an address", Self.text(typing)),
            ("An error, 58 columns", Self.text(failed)), ("Remove, offline", Self.text(remove)),
            ("No one logged in", Self.text(Self.state(.unreachable(AppLinkError.nobodyLoggedIn.message)))),
            ("/macs, 32 columns", Self.text(Self.invited(), width: 32)), ("Signing in, 32 columns and 14 rows", Self.text(Self.signingIn(), width: 32, height: 14)),
        ]
        let path = try #require(ProcessInfo.processInfo.environment["WORKDECK_MACS_SCREENS"])
        try screens.map { "== \($0) ==\n" + $1.joined(separator: "\n") + "\n" }.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }
}
