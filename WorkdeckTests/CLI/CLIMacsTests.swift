import Darwin
import Foundation
import Testing
@testable import Workdeck

/// `workdeck macs` (other Macs spec §5), with the app and the terminal in memory.
@MainActor
@Suite(.hangGuard)
struct CLIMacsTests {
    private nonisolated final class Typist: TerminalAsking {
        var isTerminal = true
        var lines: [String] = []
        /// Which were asked for unseen.
        var secrets: [String] = []
        /// `true` while nothing typed shows, and whether that was so at each secret's start.
        var isHidden = false
        var wasHidden: [Bool] = []
        func line() -> String? { lines.isEmpty ? nil : lines.removeFirst() }
        func secret(isUnfinished: (String) -> Bool) -> String? {
            wasHidden.append(isHidden)
            var text = line()
            while let typed = text, isUnfinished(typed), let more = line() { text = typed + more }
            secrets.append(text ?? "")
            return text
        }
        func hide() { isHidden = true }
        func show() { isHidden = false }
    }

    private final class Printed { var (out, err) = ("", "") }

    private var environment = CLIEnvironment.test()
    private let link: FakeAppLinking
    private let typist = Typist()
    private let printed = Printed()

    init() throws {
        link = FakeAppLinking(timeline: TmuxTimeline(tmux: try FakeTmux()))
        link.answer = .success(AppLinkResponse(macs: MacsScreenTests.report()))
        environment.now = { MacsScreenTests.evening }
        environment.variables = ["TERM": "dumb"]
    }

    private func run(_ action: MacsAction, isTerminal: Bool = true) async -> CLIResult {
        var environment = environment
        environment.isTerminal = isTerminal
        let streams = CLIStreams(out: { printed.out += $0 }, err: { printed.err += $0 })
        return await CLIMacs(environment: environment, link: link, questions: typist, streams: streams, calendar: InteractiveFixtures.utc).run(action)
    }

    private func row(_ name: String, isSeen: Bool, isConnected: Bool = true, id: MacID = .mini) -> MacsReport.Row {
        MacsReport.Row(id: isSeen ? MacsReport.Row.id(ofSeen: id) : MacsReport.Row.id(ofVisitor: id), name: name,
                       state: isConnected ? "connected" : "offline", isConnected: isConnected)
    }

    private func answer(_ rows: MacsReport.Row...) {
        link.answer = .success(AppLinkResponse(macs: MacsReport(visitors: rows.filter { !$0.isSeen }, macs: rows.filter(\.isSeen), candidates: [])))
    }

    @Test func commandsParse() {
        for (arguments, action) in [
            ([], .list), (["invite"], .invite), (["add"], .add), (["remove", "Mac mini"], .remove(name: "Mac mini")), (["remove"], .usage),
            (["remove", "Mac", "mini"], .usage), (["add", "sam@studio.local"], .usage), (["pair"], .usage), (["remove", "--all"], .usage),
        ] as [([String], MacsAction)] {
            #expect(CLICommand.parse(["macs"] + arguments) == .success(.macs(action)))
        }
        #expect(CLICommand.parse(["macs", "add", "--help"]) == .success(.help))
        #expect(CLIHelp.text.contains("workdeck macs [invite|add|remove NAME]"))
    }

    @Test func wrongUsageExitsTwoAndAsksNothing() async {
        #expect(await run(.usage) == CLIResult(out: "", err: CLIMacs.usage, code: 2))
        #expect(link.timeline.events.isEmpty)
    }

    @Test func theListIsAsDrawn() async {
        #expect(await run(.list) == CLIResult(out: """
            See this one
              MacBook Pro   connected     since today
            Seen from here
              Office mini   offline       last seen 18:04

            """, err: "", code: 0))
        #expect(await run(.list, isTerminal: false).out
            == "See this one\tMacBook Pro\tconnected\tsince today\nSeen from here\tOffice mini\toffline\tlast seen 18:04\n")
        answer()
        #expect(await run(.list).out == "See this one\n  None.\nSeen from here\n  None.\n")
        #expect(await run(.list, isTerminal: false).out == "")
    }

    @Test func aPipedInviteIsTheInvitationAlone() async {
        link.answer = .success(AppLinkResponse(macs: MacsScreenTests.report(invited: true)))
        #expect(await run(.invite, isTerminal: false) == CLIResult(out: MacsScreenTests.invitation + "\n", err: "", code: 0))
        #expect(await run(.invite).out
            == MacsScreenTests.invitation + "\nWorks once, for 10 minutes. Paste it in Add a Mac on the other Mac.\n")
        link.answer = .failure(.failed("Other Macs connect through Remote Login. Turn it on first."))
        #expect(await run(.invite) == CLIResult(out: "", err: "Other Macs connect through Remote Login. Turn it on first.\n", code: 1))
    }

    @Test func withNoOneLoggedInItSaysSo() async {
        link.ensured = .failure(.nobodyLoggedIn)
        for action in [MacsAction.list, .invite, .add, .remove(name: "x")] {
            #expect(await run(action) == CLIResult(out: "", err: AppLinkError.nobodyLoggedIn.message + "\n", code: 1))
        }
        #expect(link.calls.isEmpty && typist.secrets.isEmpty)
    }

    @Test func addAsksForThePasswordOnlyWhenNeeded() async {
        link.answer = .success(AppLinkResponse(note: "Added Studio.", macs: MacsScreenTests.report()))
        typist.lines = ["sam@studio.local"]
        #expect(await run(.add) == CLIResult(out: "Added Studio.\n", err: "", code: 0))
        #expect(printed.out == "Invitation or user@host: (not shown)\n")
        #expect(link.calls.map(\.mac) == [MacCall(target: "sam@studio.local", user: "sam")])

        var asked = 0
        link.respond = { _ in
            asked += 1
            return asked % 2 == 1 ? .failure(.failed(AppLink.needsPassword)) : .success(AppLinkResponse(note: "Added Studio.", macs: MacsScreenTests.report()))
        }
        printed.out = ""
        // One that cannot be a user's name is said so, and nothing is sent.
        typist.lines = ["studio.local", "Sam Rivers", "sam", "s3cret"]
        #expect(await run(.add).out == "Added Studio.\n")
        #expect(printed.out == "Invitation or user@host: (not shown)\nThe short one. `whoami` in Terminal there prints it.\nUser name: "
            + "A user name has no spaces. It is the short one, like “sam”.\nUser name: \(CLIMacs.onlyTrusted)\nPassword: (not shown)\n")
        #expect(link.calls.count == 3)
        #expect(link.calls.last?.mac == MacCall(target: "studio.local", user: "sam", password: "s3cret"))
        // A name typed with the address is not asked for again.
        typist.lines = ["sam@studio.local", "s3cret"]
        #expect(await run(.add).code == 0)
        #expect(typist.secrets.suffix(2) == ["sam@studio.local", "s3cret"])
    }

    /// A password typed while the first request still runs shows no more than one typed at its question.
    @Test func nothingTypedShowsUntilTheAnswer() async {
        link.respond = { [typist] request in
            #expect(typist.isHidden == (request == .macAdd))
            return .failure(.failed(AppLink.needsPassword))
        }
        typist.lines = ["sam@studio.local", "s3cret"]
        #expect(await run(.add).code == 1)
        #expect(typist.wasHidden == [true, true] && !typist.isHidden)
        typist.lines = [""]
        _ = await run(.add)
        #expect(!typist.isHidden)
    }

    @Test func anInvitationTheTerminalWrappedIsJoined() async {
        let whole = MacInvitation(mac: .mini, name: "Mac mini", user: "sam", addresses: [], hostKey: SSHKeyPair().publicKey, key: SSHKeyPair(), until: MacsScreenTests.evening).text
        link.answer = .success(AppLinkResponse(note: "Added Mac mini.", macs: MacsScreenTests.report()))
        typist.lines = [String(whole.prefix(52)), " " + whole.dropFirst(52).prefix(52), String(whole.dropFirst(104)), "left alone"]
        #expect(await run(.add).out == "Added Mac mini.\n")
        #expect(link.calls.map(\.mac?.target) == [whole])
        #expect(typist.lines == ["left alone"])
    }

    /// The app may be past the point where the Mac is added all the same.
    @Test func atItsLimitAnAddSaysItMayStillHappen() async {
        #expect(AppLinkClient.macAddTimeout >= PairingSSH.limit * (MacInvitation.maxAddresses + 2))
        link.answer = .failure(AppLinkClient.timedOut)
        typist.lines = ["sam@studio.local"]
        #expect(await run(.add) == CLIResult(out: "", err: CLIMacs.mayBeAdded + "\n", code: 1))
    }

    @Test func aNewInvitationNamesTheEarlier() async {
        link.answer = .success(AppLinkResponse(note: "The earlier invitation no longer works.", macs: MacsScreenTests.report(invited: true)))
        let result = await run(.invite, isTerminal: false)
        #expect(result.out == MacsScreenTests.invitation + "\n")
        #expect(result.err == "The earlier invitation no longer works.\n")
    }

    @Test func whatCannotBeAddedIsSaidWithoutTheApp() async {
        for (line, text) in [("workdeck-invite-abc", "This invitation is not complete. Copy it again."), ("a b", "This is neither"), ("", "Nothing was added.")] {
            typist.lines = [line == "a b" ? "a/b" : line]
            let result = await run(.add)
            #expect(result.code == 1 && result.err.hasPrefix(text))
        }
        typist.lines = ["Sam Rivers@studio.local"]
        #expect(await run(.add).err == "A user name has no spaces. It is the short one, like “sam”.\n")
        #expect(link.calls.isEmpty)
    }

    /// Whoever was tried is in the text the user reads, and in no description of what carries it.
    @Test func theTriedNameIsInNoDescription() {
        let text = MacAddError.wrongPassword(user: "sam.rivers").message("Studio")
        for value in [AppLinkResponse(error: text, isPasswordRefused: true), AppLinkError.passwordRefused(text), AppLinkError.failed(text),
                      MacsRefusal(text: text, isPasswordRefused: true), PairingSSH.Means.password(user: "sam.rivers")] as [Any] {
            var dumped = "\(value) \(String(reflecting: value)) \([value])"
            dump(value, to: &dumped)
            #expect(!dumped.contains("sam.rivers"), "\(type(of: value))")
        }
    }

    @Test func addWithoutATerminalIsRefused() async {
        typist.isTerminal = false
        #expect(await run(.add) == CLIResult(out: "", err: "workdeck macs add needs a terminal.\n", code: 2))
        #expect(link.timeline.events.isEmpty)
    }

    @Test func removeAsksAndNIsNo() async {
        for no in ["n", "", "maybe"] {
            typist.lines = [no]
            #expect(await run(.remove(name: "MacBook Pro")).code == 0)
        }
        #expect(await run(.remove(name: "MacBook Pro")).code == 0)
        #expect(link.calls.allSatisfy { $0.request == .macs })
        printed.out = ""
        typist.lines = ["y"]
        _ = await run(.remove(name: "macbook pro"))
        #expect(printed.out == "MacBook Pro will no longer see this Mac's chats.\nRemove MacBook Pro? [y/N] Removed.\n")
        #expect(link.calls.last == AppLinkCall(request: .macRemove, mac: MacCall(id: "visitor/" + MacID.mini.text)))
        #expect(await run(.remove(name: "Studio")) == CLIResult(out: "", err: "No Mac named \"Studio\". See workdeck macs.\n", code: 1))
    }

    @Test func aNameInBothListsIsAskedTwice() async {
        answer(row("Mac mini", isSeen: false), row("Mac mini", isSeen: true, isConnected: false))
        typist.lines = ["n", "yes"]
        _ = await run(.remove(name: "Mac mini"))
        #expect(printed.out == """
            Mac mini will no longer see this Mac's chats.
            Remove Mac mini? [y/N] Its chats leave this Mac. Chats there keep running.
            Mac mini is offline, so this Mac's key stays there. Take it out there too, in Workdeck's Settings → Macs.
            Remove Mac mini? [y/N] Removed.

            """)
        #expect(link.calls.compactMap(\.mac?.id) == ["seen/" + MacID.mini.text])
    }

    /// The exact name is the one meant; two that cannot be told apart are not guessed between.
    @Test func whichMacIsMeant() async {
        let (lower, upper) = (row("mini", isSeen: true), row("Mini", isSeen: true, id: .studio))
        let both = MacsReport(visitors: [], macs: [lower, upper], candidates: [])
        #expect(CLIMacs.matches("mini", in: both) == [lower])
        #expect(CLIMacs.matches("MINI", in: both).isEmpty)
        answer(row("Mini", isSeen: true), row("Mini", isSeen: true, id: .studio))
        #expect(await run(.remove(name: "Mini")).err.hasPrefix("Two Macs are named \"Mini\"."))
        #expect(link.calls.map(\.request) == [.macs])
        // One sees this Mac, the other is seen from here: two Macs all the same.
        var studio = row("Studio", isSeen: true, id: .studio)
        studio.shortName = "Mini"
        for name in ["Mini", "mini"] {
            answer(row("Mini", isSeen: false), studio)
            printed.out = ""
            typist.lines = ["y", "y"]
            let result = await run(.remove(name: name))
            #expect(result.code == 1 && printed.out.isEmpty, "\(name)")
        }
        #expect(await run(.remove(name: "Mini")).err.hasPrefix("Two Macs are named \"Mini\"."))
        #expect(!link.calls.contains { $0.request == .macRemove })
    }

    /// Whichever name was typed, the question has both.
    @Test func aQuestionNamesTheMac() async {
        var mini = row("Mac mini", isSeen: true)
        mini.shortName = "Attic"
        answer(mini)
        typist.lines = ["n"]
        _ = await run(.remove(name: "attic"))
        #expect(printed.out.hasSuffix("Chats there keep running.\nRemove Mac mini · Attic? [y/N] "))
    }

    @Test func aMacWhoseNamesDifferByCaseOnlyIsFound() {
        var mini = row("Studio", isSeen: true)
        mini.shortName = "studio"
        #expect(CLIMacs.matches("STUDIO", in: MacsReport(visitors: [], macs: [mini], candidates: [])) == [mini])
    }

    @Test func aMacsShortNameIsItsNameToo() async throws {
        var (mini, studio) = (row("Mac mini", isSeen: true), row("Studio", isSeen: true, id: .studio))
        (mini.shortName, studio.shortName) = ("Attic", "Mac Mini")
        answer(mini, studio)
        #expect(await run(.list).out.contains("  Mac mini · Attic    connected"))
        #expect(await run(.list, isTerminal: false).out.contains("Seen from here\tMac mini\tconnected\t\tAttic\n"))
        for (name, id) in [("Attic", MacID.mini), ("attic", .mini), ("Mac mini", .mini), ("Mac Mini", .studio), ("studio", .studio)] {
            typist.lines = ["y"]
            _ = await run(.remove(name: name))
            #expect(link.calls.last == AppLinkCall(request: .macRemove, mac: MacCall(id: MacsReport.Row.id(ofSeen: id))), "\(name)")
        }
        // One's own name and the other's short one.
        studio.shortName = "Mac mini"
        answer(mini, studio)
        #expect(await run(.remove(name: "Mac mini")).err.hasPrefix("Two Macs are named \"Mac mini\"."))
        #expect(link.calls.last?.request == .macs)
        // An older app says no short name.
        let old = #"{"id":"seen/x","name":"Studio","state":"offline","isConnected":false}"#
        #expect(try JSONDecoder().decode(MacsReport.Row.self, from: Data(old.utf8)).shortName == nil)
    }

    @Test func namesAreSanitized() async {
        answer(row("Mac\u{1B}]0;x\u{07} mini\u{202E}", isSeen: true))
        #expect(await run(.list).out.contains("Mac]0;x mini   connected"))
        var named = row("Mac mini", isSeen: true)
        named.shortName = "At\u{1B}tic"
        answer(named)
        #expect(await run(.list).out.contains("Mac mini · Attic"))
        link.answer = .success(AppLinkResponse(note: "Added \u{1B}[2JStudio.", macs: MacsScreenTests.report()))
        typist.lines = ["studio.local"]
        #expect(await run(.add).out == "Added [2JStudio.\n")
    }

    // MARK: The terminal

    /// A terminal of the test's own; what is typed goes to `keyboard`.
    private func terminal() throws -> (keyboard: Int32, screen: Int32) {
        var (keyboard, screen): (Int32, Int32) = (0, 0)
        try #require(openpty(&keyboard, &screen, nil, nil, nil) == 0)
        return (keyboard, screen)
    }

    private nonisolated static func flags(_ terminal: Int32) -> tcflag_t {
        var attributes = termios()
        return tcgetattr(terminal, &attributes) == 0 ? attributes.c_lflag & tcflag_t(ECHO | ICANON | ISIG) : 0
    }

    @Test func theTerminalEchoesAgainAfterEveryExit() async throws {
        let all = tcflag_t(ECHO | ICANON | ISIG)
        for (typed, expected) in [("s3cret\u{7F}T\n", "s3creT"), ("\u{04}", nil), ("\n", "")] as [(String, String?)] {
            let (keyboard, screen) = try terminal()
            defer { [keyboard, screen].forEach { _ = close($0) } }
            #expect(Self.flags(screen) == all)
            let armed = Armed()
            let reading = Task.detached {
                TerminalQuestions(input: screen, arm: { armed.note($0, during: Self.flags(screen)) }).secret { _ in false }
            }
            var time = OwnTime(.seconds(10))
            while Self.flags(screen) != tcflag_t(ISIG), time.isLeft() { try await Task.sleep(for: .milliseconds(2)) }
            // Hidden, and Ctrl-C still ends the command.
            #expect(Self.flags(screen) == tcflag_t(ISIG))
            typed.withCString { _ = write(keyboard, $0, strlen($0)) }
            #expect(await reading.value == expected)
            #expect(Self.flags(screen) == all)
            // The signal handlers had the attributes before echo went off, and until it was back.
            #expect(armed.notes == [true, false] && armed.flags == [all, all])
        }
    }

    /// Hidden from the first question to the answer, but for the user's name.
    @Test func onlyTheNameIsSeenBetweenQuestions() async throws {
        let (all, hidden) = (tcflag_t(ECHO | ICANON | ISIG), tcflag_t(ISIG))
        let (keyboard, screen) = try terminal()
        defer { [keyboard, screen].forEach { _ = close($0) } }
        func type(_ text: String) { text.withCString { _ = write(keyboard, $0, strlen($0)) } }
        // Asked by one at a time.
        nonisolated(unsafe) let questions = TerminalQuestions(input: screen, arm: { _ in })
        questions.hide()
        #expect(Self.flags(screen) == hidden)
        type("studio.local\n")
        #expect(questions.secret { _ in false } == "studio.local")
        #expect(Self.flags(screen) == hidden)
        // Typed too early, it would show with the name.
        type("s3cret")
        let reading = Task.detached { questions.line() }
        var time = OwnTime(.seconds(10))
        while Self.flags(screen) != all, time.isLeft() { try await Task.sleep(for: .milliseconds(2)) }
        #expect(Self.flags(screen) == all)
        type("sam\n")
        #expect(await reading.value == "sam")
        #expect(Self.flags(screen) == hidden)
        questions.show()
        #expect(Self.flags(screen) == all)
    }

    /// As a shell may leave a command that was stopped and goes on.
    @Test func aSecretIsHiddenWhateverWasDoneToTheTerminal() async throws {
        let (keyboard, screen) = try terminal()
        defer { [keyboard, screen].forEach { _ = close($0) } }
        nonisolated(unsafe) let questions = TerminalQuestions(input: screen, arm: { _ in })
        var attributes = termios()
        #expect(tcgetattr(screen, &attributes) == 0)
        questions.hide()
        #expect(tcsetattr(screen, TCSANOW, &attributes) == 0)
        let reading = Task.detached { questions.secret { _ in false } }
        var time = OwnTime(.seconds(3))
        while Self.flags(screen) != tcflag_t(ISIG), time.isLeft() { try await Task.sleep(for: .milliseconds(2)) }
        #expect(Self.flags(screen) == tcflag_t(ISIG))
        "s3cret\n".withCString { _ = write(keyboard, $0, strlen($0)) }
        #expect(await reading.value == "s3cret")
        questions.show()
    }

    /// The shell would run it.
    @Test func theRestOfASlowPasteIsDropped() throws {
        let (keyboard, screen) = try terminal()
        defer { [keyboard, screen].forEach { _ = close($0) } }
        let questions = TerminalQuestions(input: screen, arm: { _ in })
        questions.hide()
        "one\n".withCString { _ = write(keyboard, $0, strlen($0)) }
        #expect(questions.secret { _ in true } == "one")
        "two\nthree\n".withCString { _ = write(keyboard, $0, strlen($0)) }
        questions.show()
        var waiting = pollfd(fd: screen, events: Int16(POLLIN), revents: 0)
        #expect(poll(&waiting, 1, 100) == 0)
    }

    /// What `/macs` or a terminal wrapped is one invitation.
    @Test func aPasteWithLineBreaksIsOne() async throws {
        let (keyboard, screen) = try terminal()
        defer { [keyboard, screen].forEach { _ = close($0) } }
        "one\ntwo\nthree\n".withCString { _ = write(keyboard, $0, strlen($0)) }
        let questions = TerminalQuestions(input: screen, arm: { _ in })
        #expect(questions.isTerminal)
        #expect(questions.secret { $0 != "onetwothree" } == "onetwothree")
        "n\n".withCString { _ = write(keyboard, $0, strlen($0)) }
        #expect(questions.line() == "n")
    }

    private nonisolated final class Armed: @unchecked Sendable {
        private(set) var notes: [Bool] = []
        private(set) var flags: [tcflag_t] = []
        func note(_ attributes: termios?, during flags: tcflag_t) {
            notes.append(attributes != nil)
            self.flags.append(flags)
        }
    }

    // MARK: The view

    /// The real loop, socket and handler; the Mac being added never answers.
    @Test func ctrlCDoesNotWaitForAMacBeingAdded() async throws {
        final class Screen: TerminalDevice {
            var text = ""
            func enterRawMode() {}
            func restore() {}
            func flushInput() -> Bool { false }
            func write(_ text: String) { self.text += text }
            var size: (columns: Int, rows: Int) { (80, 30) }
            func cursorColumn(timeout milliseconds: Int32) -> Int? { nil }
        }
        let folder = URL(filePath: "/tmp").appending(path: "wd-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: folder) }
        let (socket, macs, trusted) = (AppLink.socketURL(supportDirectory: folder), FakeMacsControl(), FakePeerVerifier(trusted: true))
        macs.addsForever = true
        let server = AppLinkServer(socketURL: socket, verifier: trusted, handler: AppLinkHandler(
            lid: FakeLidControl(), tmux: FakeTmuxStart().closure, settings: FakeSettingsControl(), visitors: FakeVisitors(), macs: macs))
        try server.start()
        defer { server.stop() }
        var keys: [Int32] = [0, 0]
        try #require(pipe(&keys) == 0)
        defer { keys.forEach { _ = close($0) } }
        let loop = InteractiveLoop(environment: environment, terminal: Screen(), launcher: HereLauncher(), input: keys[0],
                                   appLink: AppLinkClient(socketURL: socket, environment: environment, verifier: trusted))
        func type(_ text: String) { text.withCString { _ = write(keys[1], $0, strlen($0)) } }
        func waitFor(_ condition: () -> Bool) async -> Bool {
            var time = OwnTime(.seconds(10))
            while !condition() {
                guard time.isLeft() else { return false }
                try? await Task.sleep(for: .milliseconds(5))
            }
            return true
        }
        let running = Task { await loop.run() }
        #expect(await waitFor { loop.state.data.chatsScanned })
        type("/macs\r")
        #expect(await waitFor { loop.state.data.macs?.report != nil })
        type("\u{1B}[B\u{1B}[B\u{1B}[B\r")
        #expect(await waitFor { macs.calls.contains(.look) })
        type("studio.local\r")
        #expect(await waitFor { macs.calls.contains(.add("studio.local", nil, nil)) })
        type("\u{03}")
        #expect(await running.value == 0)
        #expect(!macs.wasCancelled)
    }

    /// As the command gets it: on one line.
    private static let refused = MacAddError.wrongPassword(user: "sam").message("Studio").replacing("\n", with: " ")

    /// The mark is beside the text, which a command that does not know of it shows as it is.
    @Test func aRefusedPasswordIsKnownByItsMark() throws {
        struct Older: Decodable { var error: String? }
        let answer = try JSONEncoder().encode(AppLinkResponse(error: Self.refused, isPasswordRefused: true))
        #expect(try JSONDecoder().decode(Older.self, from: answer).error == Self.refused)
        #expect(AppLinkError(try JSONDecoder().decode(AppLinkResponse.self, from: answer)) == .passwordRefused(Self.refused))
        #expect(AppLinkError.passwordRefused(Self.refused).message == Self.refused)
        // From an older app, or of another kind.
        #expect(AppLinkError(try JSONDecoder().decode(AppLinkResponse.self, from: Data(#"{"error":"No."}"#.utf8))) == .failed("No."))
        #expect(AppLinkError(AppLinkResponse()) == nil)
    }

    @Test func theViewAsksForThePasswordThenShowsTheMac() async {
        let runner = MacsScreenTests.runner(link, environment)
        var state = MacsScreenTests.state(.report(MacsScreenTests.report(candidates: MacsScreenTests.candidates)))
        InteractiveModel.push(.addMac, &state)
        var renderer = FrameRenderer()
        link.answer = .failure(.failed(AppLink.needsPassword))
        await runner.perform(.addMac(MacToAdd(target: "network/studio.local", name: "Studio")), state: &state, renderer: &renderer)
        #expect(state.macs.signIn == MacSignIn(target: "network/studio.local", name: "Studio", user: ""))
        #expect(state.message == nil)
        let mac = MacToAdd(target: "network/studio.local", name: "Studio", user: "sam", password: "s3cret")
        link.answer = .failure(.passwordRefused(Self.refused))
        state.macs.signIn?.password = ""
        await runner.perform(.addMac(mac), state: &state, renderer: &renderer)
        #expect(state.message?.plainText.replacing("\n", with: " ") == Self.refused)
        // What was typed stays, the password too.
        #expect(state.macs.signIn?.password == "s3cret" && state.macs.signIn?.isRefused == true && state.screen == .addMac)
        #expect(!"\(state)".contains("s3cret"))
        var left = state
        for _ in 0..<2 { _ = InteractiveModel.handle(.escape, &left, now: MacsScreenTests.evening) }
        #expect(left.macs.signIn == nil && left.screen == .macs)
        link.respond = { $0 == .macAdd ? .failure(AppLinkClient.timedOut) : .success(AppLinkResponse(macs: MacsScreenTests.report())) }
        await runner.perform(.addMac(mac), state: &state, renderer: &renderer)
        #expect(state.message?.plainText.replacing("\n", with: " ") == CLIMacs.mayBeAdded)
        link.respond = nil
        link.answer = .success(AppLinkResponse(note: "Added Studio.", macs: MacsScreenTests.report()))
        await runner.perform(.addMac(mac), state: &state, renderer: &renderer)
        #expect(state.screen == .macs && state.macs == MacsEntry())
        #expect(state.message?.plainText == "Added Studio.")
    }
}

extension CLIMacsTests {
    /// The question before said that the key stays; only one that was connected and did not confirm is news. It may have gone
    /// offline, or come back, while the question was open.
    @Test func whatStaysThereIsSaidOnce() async {
        let (runner, id) = (viewRunner(), MacsReport.Row.id(ofSeen: .mini))
        for (wasConnected, message) in [(false, nil), (true, "Mac mini is offline.")] as [(Bool, String?)] {
            var renderer = FrameRenderer()
            var state = MacsScreenTests.state(.report(MacsReport(visitors: [], macs: [MacsReport.Row(id: id, name: "Mac mini", state: "", isConnected: !wasConnected)], candidates: [])))
            link.answer = .success(AppLinkResponse(note: "Mac mini is offline.", macs: MacsScreenTests.report()))
            await runner.perform(.removeMac(id, wasConnected: wasConnected), state: &state, renderer: &renderer)
            #expect(state.message?.plainText == message)
        }
    }

    private func viewRunner() -> EffectRunner { MacsScreenTests.runner(link, environment) }
}

extension SystemTerminal.Calls {
    /// No terminal at all.
    static var none: Self {
        Self(getAttributes: { nil }, setAttributes: { _ in true }, flushInput: {}, write: { _ in }, windowSize: { (80, 24) }, read: { _ in nil }, rawModeChanged: { _ in })
    }
}
