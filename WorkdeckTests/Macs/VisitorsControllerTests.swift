import Foundation
import Synchronization
import Testing
@testable import Workdeck

/// `sshd`'s keys as the test has them.
private nonisolated final class FakeHostKeys: HostKeyReading {
    static let ed25519 = SSHKeyPair(seed: Data(64..<96))!.publicKey

    private let state = Mutex<(keys: [SSHPublicKey]?, count: Int, fails: Bool)>(([ed25519], 0, false))

    var count: Int { state.withLock { $0.count } }

    func set(_ keys: [SSHPublicKey]?) { state.withLock { ($0.keys, $0.fails) = (keys, false) } }
    /// Could not look.
    func fail() { state.withLock { $0.fails = true } }

    func read() async throws -> [SSHPublicKey]? {
        try state.withLock { state in
            state.count += 1
            if state.fails { throw HostKeysUnread() }
            return state.keys
        }
    }
}

/// What the Mac at the other end of a link was told.
@MainActor
private final class Told {
    var hellos: [MacHello] = []
    var ends: [LinkEnd] = []
}

/// The Macs that see this one (other Macs spec §4, §5), with `authorized_keys` in a temporary home folder and the links in
/// memory.
@MainActor
@Suite(.hangGuard)
struct VisitorsControllerTests {
    private struct Facts: MacFacts {
        var computerName = "Mac mini"
        var userName = "sam"
        var model = "Mac16,10"
        var chip = "M5 Pro"
        var hardwareID = "HARDWARE-ONE"
        var appVersion = "1.5.0"
        var addresses = ["mac-mini.local", "192.168.1.5"]
    }

    private let home: URL
    private let clock = ManualClock()
    private let hostKeys = FakeHostKeys()
    private let store: MacsStore
    private let keys: AuthorizedKeys
    private let controller: VisitorsController
    private let started: ContinuousClock.Instant
    private let activities = Activities()
    private let sessions = Sessions()
    private let book = MacID("5a1c2e3f-0b4d-4e6f-8a7b-9c0d1e2f3a4b")!
    private let studio = MacID("3d2c1b0a-52d4-4c1a-9f6e-2a8d7b1c4e50")!
    private var key: SSHPublicKey { key(book) }

    private final class Activities {
        var begun = 0
        var ended = 0
    }

    /// One that is let go ends, so they are kept as long as the test runs.
    private final class Sessions {
        var all: [LinkSession] = []
    }

    init() {
        home = makeTemporaryDirectory()
        store = MacsStore(folder: MacsFolder(supportDirectory: home), facts: Facts())
        keys = AuthorizedKeys(home: home, command: URL(filePath: "/Applications/Workdeck.app/Contents/Helpers/workdeck"))
        started = clock.now
        controller = VisitorsController(
            store: store, facts: Facts(), keys: keys, hostKeys: hostKeys, clock: clock,
            now: { [clock, started] in Self.date(clock.now - started) },
            beginActivity: { [activities] in
                activities.begun += 1
                return { activities.ended += 1 }
            })
        controller.start()
    }

    /// The controller's clock and its dates go together.
    private static func date(_ passed: Duration) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + passed / .seconds(1)) }

    private var file: URL { home.appending(path: ".ssh/authorized_keys") }

    private func waitFor(_ condition: () -> Bool) async -> Bool {
        var time = OwnTime(.seconds(10))
        while !condition() {
            guard time.isLeft() else { return false }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return true
    }

    /// Each Mac has one of its own.
    private func key(_ id: MacID) -> SSHPublicKey { SSHKeyPair(seed: Data(id.text.utf8.suffix(32)))!.publicKey }

    private func mayLink(_ id: MacID) -> LinkRefusal? { controller.mayLink(id, key: key(id).fingerprint) }

    @discardableResult
    private func pair(_ id: MacID, _ name: String = "MacBook Pro", invitation: String? = nil) async -> LinkRefusal? {
        await controller.pair(MacPairRequest(id: id, name: name, key: key(id)), invitation: invitation)
    }

    /// The end of a link at the other Mac, which has not said hello yet.
    private func session(_ id: MacID, key: SSHPublicKey? = nil, name: String? = nil) -> (LinkSession, Told) {
        let (there, here) = MemoryChannel.pair()
        let told = Told()
        let hello = MacHello(id: id, name: name ?? "", user: "sam", model: "Mac16,7", chip: "M5 Pro", version: "1.5.0",
                             oldest: 2, newest: 2, addresses: [], hostKeys: [])
        let session = LinkSession(channel: there, hello: hello, speaksFirst: false, expects: store.id, clock: clock)
        session.onReady = { told.hellos.append($0) }
        session.onEnd = { told.ends.append($0) }
        sessions.all.append(session)
        controller.open(id, key: (key ?? self.key(id)).fingerprint, over: here)
        return (session, told)
    }

    /// A link both sides are ready on.
    private func link(_ id: MacID, key: SSHPublicKey? = nil, name: String? = nil) async throws -> (LinkSession, Told) {
        let (session, told) = session(id, key: key, name: name)
        session.start()
        try #require(await waitFor { !told.hellos.isEmpty && controller.visitors.contains { $0.id == id && $0.connectedSince != nil } })
        return (session, told)
    }

    // MARK: Who may link

    @Test func aMacWithoutALineIsRefused() async throws {
        await pair(studio, "Studio")
        #expect(mayLink(book) == .notPaired)
        let (session, told) = session(book)
        session.start()
        #expect(await waitFor { !told.ends.isEmpty })
        // Not a word goes there, this Mac's name included.
        #expect(told.ends == [.closed] && told.hellos.isEmpty)
        #expect(mayLink(studio) == nil)

        // The line counts as it is now: one put back by hand lets in, one taken out does not.
        let lines = try Data(contentsOf: file)
        try Data().write(to: file)
        #expect(mayLink(studio) == .notPaired)
        try lines.write(to: file)
        #expect(mayLink(studio) == nil)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        #expect(mayLink(studio) == .failed)
    }

    @Test func itSaysWhoItIs() async throws {
        await pair(book)
        let (_, told) = try await link(book)
        let hello = MacHello(id: store.id, name: "Mac mini", user: "sam", model: "Mac16,10", chip: "M5 Pro", version: "1.5.0",
                             oldest: 2, newest: 2, addresses: ["mac-mini.local", "192.168.1.5"], hostKeys: [FakeHostKeys.ed25519])
        #expect(told.hellos == [hello])
        #expect(await controller.hello() == hello)
        hostKeys.set(nil)
        clock.advance(by: .seconds(60))
        #expect(await controller.hello().hostKeys.isEmpty)
    }

    @Test func aLinkOfTheSameMacReplacesTheOld() async throws {
        await pair(book)
        let (_, old) = try await link(book)
        clock.advance(by: .seconds(5))
        let (_, new) = try await link(book)
        #expect(await waitFor { !old.ends.isEmpty })
        #expect(old.ends == [.closed])
        #expect(controller.visitors == [.init(id: book, name: "MacBook Pro", connectedSince: Self.date(.seconds(5)), lastSeen: Self.date(.seconds(5)))])
        #expect(new.ends.isEmpty)
        #expect(activities.begun == activities.ended + 1)
    }

    @Test func aLinkForAnotherIDIsEnded() async throws {
        await pair(book)
        await pair(studio, "Studio")
        let (there, here) = MemoryChannel.pair()
        controller.open(book, key: key.fingerprint, over: here)
        var lines = there.lines.makeAsyncIterator()
        #expect(await lines.next(isolation: #isolation) != nil)
        var hello = FakeVisitors.hello
        hello.id = studio
        there.send(LinkMessage.hello(hello).line)
        #expect(await lines.next(isolation: #isolation) == nil)
        #expect(controller.visitors.isEmpty)
    }

    /// A Mac whose link broke is back before this side sees the old one end.
    @Test func theLimitCountsMacsNotLinks() async throws {
        let macs = (0..<9).map { MacID("0b7c3f1e-52d4-4c1a-9f6e-2a8d7b1c4e5\($0)")! }
        for id in macs { await pair(id) }
        let (_, old) = try await link(macs[0])
        for id in macs[1..<8] { _ = try await link(id) }
        #expect(mayLink(macs[0]) == nil)
        let (_, new) = try await link(macs[0])
        #expect(await waitFor { !old.ends.isEmpty })
        #expect(new.ends.isEmpty)

        #expect(mayLink(macs[8]) == .tooMany)
        let (ninth, told) = session(macs[8])
        ninth.start()
        #expect(await waitFor { !told.ends.isEmpty })
        #expect(told.hellos.isEmpty)
        #expect(controller.visitors.filter { $0.connectedSince != nil }.map(\.id) == Array(macs[..<8]))
        #expect(controller.remove(macs[1]))
        #expect(mayLink(macs[8]) == nil)
    }

    // MARK: This Mac's chats

    /// What the Macs there see, and a way to change it.
    private final class Chats {
        var state = MacState.made([.made()])
        var workedOut = 0
    }

    private func share(_ chats: Chats) -> MacStateSource {
        let source = MacStateSource(state: { chats.workedOut += 1; return chats.state }, clock: clock)
        controller.states = source
        return source
    }

    @Test func everyReadyLinkGetsTheState() async throws {
        await pair(book)
        await pair(studio, "Studio")
        let chats = Chats(), source = share(chats)
        source.changed()
        #expect(chats.workedOut == 0)
        var seen: [MacID: [MacState]] = [:]
        let (one, _) = session(book), (two, _) = session(studio)
        one.onState = { seen[book, default: []].append($0) }
        two.onState = { seen[studio, default: []].append($0) }
        one.start()
        #expect(await waitFor { seen[book] == [chats.state] })
        #expect(chats.workedOut == 1)
        two.start()
        #expect(await waitFor { seen[studio] == [chats.state] })
        let first = chats.state
        chats.state = .made([])
        source.changed()
        #expect(await waitFor { seen[book]?.count == 2 && seen[studio]?.count == 2 })
        #expect(seen == [book: [first, chats.state], studio: [first, chats.state]])
        // With the last link the work is over too.
        one.end()
        #expect(await waitFor { controller.visitors.contains { $0.connectedSince == nil } })
        #expect(source.isWatched)
        two.end()
        #expect(await waitFor { !source.isWatched })
    }

    /// All that `AppDelegate` hands over: what a Mac sees of this one is what its own notch has, and the blank chats after them,
    /// marked so.
    @Test func whatIsSharedIsWhatTheNotchHas() async throws {
        let defaults = makeTestDefaults(), tmux = FakeWorkdeckTmux()
        let (claudeEvents, codexEvents) = (makeTemporaryDirectory(), makeTemporaryDirectory())
        let (claudeHooks, codexHooks) = (FakeHooksConnector(), FakeHooksConnector())
        (claudeHooks.status, codexHooks.status) = (.connected, .connected)
        for (chat, folder) in [("chat-1", claudeEvents), ("blank", claudeEvents), ("chat-2", codexEvents)] {
            writeSessionEvent(hookEvent(.sessionStart, at: 0, session: chat) { ($0.cwd, $0.source) = ("/p/api-server", "startup") }, to: folder)
            if chat != "blank" { writeSessionEvent(hookEvent(.userPromptSubmit, at: 1, session: chat), to: folder) }
        }
        let settings = ClaudeCodeSettings(defaults: defaults), codexSettings = CodexSettings(defaults: defaults)
        (settings.isEnabled, codexSettings.isEnabled) = (true, true)
        let notch = NotchComposer(settings: settings.notch, presenter: FakePresenter(), cameraHousings: { [true] }, clock: { fixedNow })
        let claude = ClaudeCodeController(
            settings: settings,
            limits: ClaudeLimitsController(
                settings: settings, store: ClaudeUsageStore(fileURL: claudeEvents.appending(path: "usage.json")) { fixedNow },
                connector: FakeConnector(), poller: FakePoller(), activity: FakeActivity()),
            sessions: ClaudeSessionsController(
                settings: settings, store: ClaudeSessionStore(directory: claudeEvents, liveness: FakeLiveness()) { fixedNow },
                hooksConnector: claudeHooks, activator: FakeActivator(), sleepPreventer: FakeSleepPreventer(), frontmostBundleID: { nil },
                home: testTitleHome),
            composer: notch, clock: { fixedNow })
        let codex = CodexController(
            settings: codexSettings,
            limits: CodexLimitsSource(root: codexEvents.appending(path: "none"), watcher: FakeSessionsWatcher(), fetcher: FakeFetcher(.failed), clock: { fixedNow }),
            sessions: CodexSessionsController(
                store: ClaudeSessionStore(directory: codexEvents, liveness: FakeLiveness(), agent: .codex, oneSessionPerProcess: false) { fixedNow },
                hooksConnector: codexHooks, activator: FakeActivator(), sleepPreventer: FakeSleepPreventer(), notch: settings.notch,
                frontmostBundleID: { nil }, home: testTitleHome),
            composer: notch, clock: { fixedNow })
        claude.start()
        codex.start()
        #expect(claude.sessions.openSessions.count == 2 && codex.sessions.openSessions.count == 1)

        controller.share(claude: claude, codex: codex, notch: notch, tmux: tmux)
        await pair(book)
        var seen: [MacState] = []
        let (session, _) = session(book)
        session.onState = { seen.append($0) }
        session.start()
        #expect(await waitFor { !seen.isEmpty })
        #expect(seen.last?.chats.map(\.session) == ["chat-1", "chat-2", "blank"] && seen.last?.chats.map(\.isBlank) == [false, false, true])
        #expect(seen.last?.hasTmux == true && seen.last?.hasClaudeHooks == true && seen.last?.hasCodexHooks == true)
        // Turned off in the popover there, and on again: nobody has to ask.
        codex.setEnabled(false)
        #expect(await waitFor { seen.last?.chats.map(\.session) == ["chat-1", "blank"] })
        codex.setEnabled(true)
        claude.setEnabled(false)
        #expect(await waitFor { seen.last?.chats.map(\.session) == ["chat-2"] })

        // Its terminals are those of the tmux it was given.
        tmux.names = ["chat-1": "chat-1-2"]
        #expect(await mayAttach(book, "chat-1-2") == nil)
        #expect(await mayAttach(book, "other") == .noSession)
        tmux.refreshSucceeds = false
        #expect(await mayAttach(book, "chat-1-2") == .failed)
    }

    @Test func aLinkThatIsNotReadyGetsNone() async throws {
        await pair(book)
        let chats = Chats(), source = share(chats)
        let (there, here) = MemoryChannel.pair()
        controller.open(book, key: key.fingerprint, over: here)
        var lines = there.lines.makeAsyncIterator()
        let first = await lines.next(isolation: #isolation).flatMap(LinkMessage.init(line:))
        #expect(first?.type == "hello")
        source.changed()
        #expect(!source.isWatched && chats.workedOut == 0)
        controller.stop()
        // Its hello was all.
        #expect(await lines.next(isolation: #isolation) == nil)
    }

    /// Its line may go by hand, or a new key may take its place: what is told goes by the file as it is now.
    @Test func aRemovedMacGetsNoMore() async throws {
        await pair(book)
        let chats = Chats(), source = share(chats)
        var seen: [MacState] = []
        let (session, told) = session(book)
        session.onState = { seen.append($0) }
        session.start()
        #expect(await waitFor { seen.count == 1 })
        try Data().write(to: file)
        chats.state = .made([])
        source.changed()
        #expect(await waitFor { !told.ends.isEmpty })
        #expect(seen.count == 1 && told.ends == [.closed])
        #expect(!source.isWatched)
    }

    // MARK: Adding

    @Test func aKeyThatNeverLinkedIsTakenOut() async throws {
        var told: [String] = []
        controller.onNewVisitor = { told.append($0) }
        #expect(await pair(book) == nil)
        #expect(controller.visitors.isEmpty)
        #expect(try keys.entries().map(\.id) == [book])
        try #require(await clock.holds([.seconds(60)]))
        clock.advance(by: .seconds(59))
        // It asks for a link and says nothing.
        let (there, here) = MemoryChannel.pair()
        controller.open(book, key: key.fingerprint, over: here)
        var lines = there.lines.makeAsyncIterator()
        #expect(await lines.next(isolation: #isolation) != nil)
        #expect(try keys.entries().map(\.id) == [book])
        clock.advance(by: .seconds(1))
        #expect(await lines.next(isolation: #isolation) == nil)
        #expect(try keys.entries().isEmpty)
        #expect(controller.visitors.isEmpty && told.isEmpty)
    }

    @Test func aVisitorsNameShowsSomething() async throws {
        await pair(book, "\u{2800}")
        _ = try await link(book)
        #expect(controller.visitors.map(\.name) == ["Another Mac"])
    }

    @Test func aNewMacIsToldOnceAtItsFirstLink() async throws {
        var told: [String] = []
        controller.onNewVisitor = { told.append($0) }
        await pair(book, "Mac\nBook")
        #expect(told.isEmpty && controller.visitors.isEmpty)
        let (session, _) = try await link(book)
        #expect(told == ["MacBook"])
        #expect(controller.visitors.map(\.name) == ["MacBook"])
        session.end()
        #expect(await waitFor { controller.visitors.first?.connectedSince == nil })
        _ = try await link(book)
        #expect(told == ["MacBook"])
        // Proven: its minute does not run any more, only the link's own times do.
        #expect(await clock.holds([.seconds(10), .seconds(10), .seconds(30), .seconds(30)]))
    }

    /// The alert is how the user learns that a key was let in, so a crash before the first link does not lose it.
    @Test func aMacNeverSeenIsToldAfterACrashToo() async throws {
        var told: [String] = []
        controller.onNewVisitor = { told.append($0) }
        try keys.add(book, name: "MacBook Pro", key: key)
        controller.start()
        #expect(told.isEmpty)
        for _ in 0..<2 {
            _ = try await link(book)
            #expect(told == ["MacBook Pro"])
            controller.stop()
            controller.start()
        }
    }

    @Test func aMacRenamedThereIsRenamedHere() async throws {
        await pair(book)
        await pair(studio, "Studio")
        let (first, _) = try await link(book, name: "MacBook Pro")
        #expect(controller.visitors.map(\.name) == ["MacBook Pro"])
        first.end()
        #expect(await waitFor { controller.visitors.first?.connectedSince == nil })
        let (second, _) = try await link(book, name: "Büro\n\u{202E}")
        #expect(controller.visitors.map(\.name) == ["Büro"])
        #expect(try keys.entries() == [.init(id: book, name: "Büro"), .init(id: studio, name: "Studio")])
        // It is let in as before.
        #expect(mayLink(book) == nil)
        second.end()
        #expect(await waitFor { controller.visitors.first?.connectedSince == nil })
        _ = try await link(book, name: " ")
        #expect(controller.visitors.map(\.name) == ["Büro"])
    }

    /// Each new name is written to the file that `sshd` reads.
    @Test func aNameIsTakenOnceAMinute() async throws {
        await pair(book)
        for (wait, name, shown) in [(0, "One", "One"), (59, "Two", "One"), (1, "Two", "Two"), (30, "Two", "Two"), (30, "Three", "Three")] {
            clock.advance(by: .seconds(wait))
            let (session, _) = try await link(book, name: name)
            #expect(try keys.entries().map(\.name) == [shown])
            #expect(controller.visitors.map(\.name) == [shown])
            session.end()
            #expect(await waitFor { controller.visitors.first?.connectedSince == nil })
        }
    }

    @Test func aMacWithoutANameIsCalledSomething() async throws {
        var told: [String] = []
        controller.onNewVisitor = { told.append($0) }
        await pair(book, " \u{202E}\n ")
        _ = try await link(book)
        #expect(controller.visitors.map(\.name) == ["Another Mac"])
        #expect(told == ["Another Mac"])
    }

    @Test func aMacAddedAgainStartsOver() async throws {
        await pair(book)
        let (_, old) = try await link(book)
        let other = SSHKeyPair(seed: Data(32..<64))!.publicKey
        #expect(await controller.pair(MacPairRequest(id: book, name: "MacBook Air", key: other), invitation: nil) == nil)
        // The key that link came with is no longer let in.
        #expect(await waitFor { !old.ends.isEmpty })
        #expect(controller.visitors.isEmpty)
        #expect(try String(contentsOf: file, encoding: .utf8).contains(other.line))
        #expect(try !String(contentsOf: file, encoding: .utf8).contains(key.line))

        // Its connection may be open still, and asks again.
        #expect(mayLink(book) == .notPaired)
        let (late, toldLate) = session(book)
        late.start()
        #expect(await waitFor { !toldLate.ends.isEmpty })
        #expect(toldLate.hellos.isEmpty && controller.visitors.isEmpty)
        #expect(controller.mayLink(book, key: other.fingerprint) == nil)
        _ = try await link(book, key: other)
        #expect(controller.visitors.map(\.name) == ["MacBook Air"])
    }

    @Test func aKeyOfAnotherTypeIsRefused() async throws {
        let blob = Data([0, 0, 0, 7]) + Data("ssh-rsa".utf8) + Data([0, 0, 0, 1, 3])
        let rsa = try #require(SSHPublicKey(line: "ssh-rsa \(blob.base64EncodedString())"))
        #expect(await controller.pair(MacPairRequest(id: book, name: "MacBook Pro", key: rsa), invitation: nil) == .failed)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(mayLink(book) == .notPaired)
        #expect(await clock.holds([]))
    }

    /// Someone invited could have the user's own login run nothing but Workdeck.
    @Test func aLoginOfTheUsersIsNeverReplaced() async throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("\(key.line) sam@laptop\n".utf8).write(to: file)
        _ = await controller.invite()
        let before = try String(contentsOf: file, encoding: .utf8)
        #expect(await pair(book, invitation: try invitationID()) == .failed)
        #expect(await pair(book) == .failed)
        #expect(try String(contentsOf: file, encoding: .utf8) == before)
        #expect(mayLink(book) == .notPaired)
    }

    // MARK: Terminals

    private func mayAttach(_ id: MacID, key: SSHPublicKey? = nil, _ session: String = "chat") async -> LinkRefusal? {
        if case .failure(let refusal) = await controller.mayAttach(id, key: (key ?? self.key(id)).fingerprint, session: session) { refusal } else { nil }
    }

    private func place(_ id: MacID) async throws -> TerminalPlace {
        controller.hasSession = { _ in true }
        return try await controller.mayAttach(id, key: key(id).fingerprint, session: "chat").get()
    }

    /// The command's end of a terminal, and whether this Mac has closed it.
    private func terminal(_ place: TerminalPlace) -> (channel: MemoryChannel, isOver: LockedValue<Bool>) {
        let (there, here) = MemoryChannel.pair()
        let isOver = LockedValue(false)
        Task {
            for await _ in there.lines {}
            isOver.value = true
        }
        controller.openTerminal(place, over: here)
        return (there, isOver)
    }

    private func terminal(_ id: MacID) async throws -> (channel: MemoryChannel, isOver: LockedValue<Bool>) { terminal(try await place(id)) }

    @Test func aKeyThatIsGoneIsRefused() async throws {
        var asked = 0
        controller.hasSession = { _ in
            asked += 1
            return true
        }
        await pair(book)
        _ = try await link(book)
        let place = try await controller.mayAttach(book, key: key(book).fingerprint, session: "chat").get()
        #expect(asked == 1)
        // Replaced by hand while the link of the old one is still open: neither may, the new one having no link.
        let new = SSHKeyPair(seed: Data(32..<64))!.publicKey
        try keys.add(book, name: "MacBook Pro", key: new)
        #expect(await mayAttach(book) == .notPaired)
        #expect(await mayAttach(book, key: new) == .failed)
        try Data().write(to: file)
        #expect(await mayAttach(book) == .notPaired)
        // tmux is asked nothing for them.
        #expect(asked == 1)
        let late = terminal(place).isOver
        #expect(await waitFor { late.value })
    }

    /// The line goes while tmux lists its sessions.
    @Test func aKeyRemovedMeanwhileIsRefused() async throws {
        await pair(book)
        _ = try await link(book)
        controller.hasSession = { [controller, book] _ in
            _ = controller.remove(book)
            return true
        }
        #expect(await mayAttach(book) == .notPaired)
    }

    @Test func aMacWithoutALinkIsRefused() async throws {
        controller.hasSession = { _ in true }
        await pair(book)
        await pair(studio, "Studio")
        _ = try await link(studio)
        #expect(await mayAttach(book) == .failed)
        // One that has not said hello yet is no link either.
        let (session, _) = session(book)
        #expect(await mayAttach(book) == .failed)
        session.end()
        // Nor is one that ended since the answer, though the Mac is back.
        let (first, _) = try await link(book)
        let place = try await place(book)
        first.end()
        _ = try await link(book)
        let late = terminal(place).isOver
        #expect(await waitFor { late.value })
    }

    @Test func aSessionOutsideWorkdecksTmuxIsRefused() async throws {
        await pair(book)
        _ = try await link(book)
        var asked: [String] = []
        controller.hasSession = { name in
            asked.append(name)
            return name == "chat"
        }
        #expect(await mayAttach(book, "other") == .noSession)
        #expect(await mayAttach(book, "chat") == nil)
        #expect(asked == ["other", "chat"])
        // tmux does not answer: nobody can say that the chat is gone.
        controller.hasSession = { _ in nil }
        #expect(await mayAttach(book, "chat") == .failed)
    }

    @Test func theEleventhTerminalIsRefused() async throws {
        controller.hasSession = { _ in true }
        await pair(book)
        await pair(studio, "Studio")
        _ = try await link(book)
        _ = try await link(studio)
        var terminals: [(channel: MemoryChannel, isOver: LockedValue<Bool>)] = []
        for _ in 0..<9 { terminals.append(try await terminal(book)) }
        // The last place is taken with the answer, so of two at once the later one is told.
        var last: TerminalPlace? = try await place(book)
        #expect(await mayAttach(book) == .tooMany)
        // One that never opens gives it back.
        withExtendedLifetime(last) {}
        last = nil
        #expect(await mayAttach(book) == nil)
        terminals.append(try await terminal(book))
        #expect(await mayAttach(book) == .tooMany)
        #expect(terminals.allSatisfy { !$0.isOver.value })
        // Another Mac has its own ten.
        #expect(await mayAttach(studio) == nil)

        // One that ended makes room for one.
        terminals[3].channel.close()
        var refusal: LinkRefusal? = .tooMany
        var time = OwnTime(.seconds(10))
        while refusal != nil, time.isLeft() {
            refusal = await mayAttach(book)
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(refusal == nil)
        _ = try await terminal(book)
        #expect(await mayAttach(book) == .tooMany)
    }

    private enum LinkEnding: CaseIterable { case itself, newLink, newKey, byHand, forget, remove, silence, stop }

    @Test(arguments: LinkEnding.allCases) private func aLinksTerminalsEndWithIt(ending: LinkEnding) async throws {
        await pair(book)
        await pair(studio, "Studio")
        let (session, _) = try await link(book)
        let (other, _) = try await link(studio)
        let its = [try await terminal(book), try await terminal(book)], others = try await terminal(studio)
        #expect(!its.contains { $0.isOver.value })
        switch ending {
        case .itself: session.end()
        case .newLink: _ = try await link(book)
        case .newKey: _ = await controller.pair(MacPairRequest(id: book, name: "MacBook Pro", key: SSHKeyPair(seed: Data(32..<64))!.publicKey), invitation: nil)
        case .byHand:
            try keys.remove(book)
            await controller.refresh()
        case .forget: _ = await session.ask(.forget)
        case .remove: #expect(controller.remove(book))
        case .silence: clock.advance(by: .seconds(30))
        case .stop: controller.stop()
        }
        #expect(await waitFor { its.allSatisfy { $0.isOver.value } })
        // Another Mac's are its own. Silence and a stop end every link.
        if ![.silence, .stop].contains(ending) { #expect(!others.isOver.value) }
        withExtendedLifetime(other) {}
    }

    // MARK: Removing

    @Test func removeEndsTheLinkAtOnce() async throws {
        await pair(book)
        await pair(studio, "Studio")
        let (_, told) = try await link(book)
        let (_, other) = try await link(studio)
        #expect(controller.remove(book))
        #expect(controller.visitors.map(\.id) == [studio])
        #expect(try keys.entries().map(\.id) == [studio])
        #expect(Array(store.visitorsSeen.keys) == [studio])
        #expect(await waitFor { !told.ends.isEmpty })
        #expect(other.ends.isEmpty)

        // One that is only opening is ended too, before a word is said.
        await pair(book)
        let (there, here) = MemoryChannel.pair()
        controller.open(book, key: key.fingerprint, over: here)
        #expect(controller.remove(book))
        var lines = there.lines.makeAsyncIterator()
        #expect(await lines.next(isolation: #isolation) == nil)
        #expect(mayLink(book) == .notPaired)
    }

    @Test func aLineThatStaysIsSaid() async throws {
        await pair(book)
        let (_, told) = try await link(book)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        #expect(!controller.remove(book))
        // It still sees this Mac, and the list says so.
        #expect(controller.visitors.map(\.id) == [book])
        #expect(told.ends.isEmpty)
    }

    @Test func forgetTakesOutItsOwnLineOnly() async throws {
        await pair(book)
        await pair(studio, "Studio")
        let (session, told) = try await link(book)
        let (_, other) = try await link(studio)
        // No key comes in over a link.
        #expect(await session.ask(.pair(MacPairRequest(id: studio, name: "Studio", key: key))) == .unknownRequest)
        #expect(try keys.entries().map(\.id) == [book, studio])

        #expect(await session.ask(.forget) == .done)
        #expect(try keys.entries().map(\.id) == [studio])
        // This side ends it, whatever the other Mac does.
        #expect(await waitFor { !told.ends.isEmpty })
        #expect(told.ends == [.closed])
        #expect(controller.visitors.map(\.id) == [studio])
        #expect(Array(store.visitorsSeen.keys) == [studio])
        #expect(other.ends.isEmpty)
    }

    @Test func aForgetThatFailsIsSaid() async throws {
        await pair(book)
        let (session, told) = try await link(book)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        #expect(await session.ask(.forget) == .failed("Workdeck could not change authorized_keys."))
        #expect(told.ends.isEmpty)
    }

    /// One that came by an older key, also in the moment before its link is ended, has no say over the new key.
    @Test func aLinkUnderAReplacedKeyMayAskNothing() async throws {
        await pair(book)
        await pair(studio, "Studio")
        let (session, told) = try await link(book)
        let (_, other) = try await link(studio)
        let new = SSHKeyPair(seed: Data(32..<64))!.publicKey
        try keys.add(book, name: "MacBook Pro", key: new)
        let lines = try String(contentsOf: file, encoding: .utf8)
        #expect(await session.ask(.forget) == .failed("This Mac's key was replaced or removed."))
        #expect(try String(contentsOf: file, encoding: .utf8) == lines)
        #expect(await waitFor { !told.ends.isEmpty })
        #expect(controller.visitors.first { $0.id == book }?.connectedSince == nil)
        #expect(controller.mayLink(book, key: new.fingerprint) == nil)
        #expect(other.ends.isEmpty)
    }

    // MARK: Invitations

    /// What the invitation's line runs `workdeck remote --invitation` with.
    private func invitationID() throws -> String { try #require(keys.invitations().first) }

    @Test func anInvitationWorksOnce() async throws {
        let open = try await controller.invite().get()
        #expect(controller.invitation == open)
        #expect(open.until == Self.date(.seconds(600)))
        let read = try MacInvitation.read(open.text).get()
        #expect(read.mac == store.id && read.name == "Mac mini" && read.user == "sam" && read.until == open.until)
        #expect(read.addresses.map(\.text) == ["mac-mini.local", "192.168.1.5"])
        #expect(read.hostKey == FakeHostKeys.ed25519)
        #expect(try String(contentsOf: file, encoding: .utf8).contains(read.key.publicKey.line))
        for text in ["\(open)", String(reflecting: open), String(describing: controller.invitation)] { #expect(!text.contains(MacInvitation.prefix)) }

        let id = try invitationID()
        #expect(await pair(book, invitation: "0000000000000000") == .invitationEnded)
        #expect(await pair(book, invitation: id) == nil)
        #expect(controller.invitation == nil)
        #expect(try keys.invitations().isEmpty)
        #expect(try keys.entries().map(\.id) == [book])
        #expect(await pair(studio, invitation: id) == .invitationEnded)
        #expect(try keys.entries().map(\.id) == [book])
        #expect(await clock.holds([.seconds(60)]))
    }

    @Test func twoAtOnceWithOneInvitation() async throws {
        _ = await controller.invite()
        let id = try invitationID()
        async let first = pair(book, invitation: id)
        async let second = pair(studio, invitation: id)
        let answers = await [first, second]
        #expect(answers.filter { $0 == nil }.count == 1 && answers.contains(.invitationEnded))
        #expect(try keys.entries().map(\.id) == [answers[0] == nil ? book : studio])
        #expect(try keys.invitations().isEmpty)
    }

    /// The ID is only the other Mac's word, so its old key and link go.
    @Test func anInvitationUsedUnderAListedMacsID() async throws {
        await pair(book)
        let (_, old) = try await link(book)
        _ = await controller.invite()
        let other = SSHKeyPair(seed: Data(32..<64))!.publicKey
        let request = MacPairRequest(id: book, name: "MacBook Air", key: other)
        #expect(await controller.pair(request, invitation: try invitationID()) == nil)
        #expect(await waitFor { !old.ends.isEmpty })
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains(other.line) && !text.contains(key.line))
        #expect(try keys.entries() == [.init(id: book, name: "MacBook Air")])
        #expect(controller.visitors.isEmpty && controller.invitation == nil)
    }

    @Test func anInvitationEndsAfterTenMinutes() async throws {
        _ = await controller.invite()
        let id = try invitationID()
        try #require(await clock.holds([.seconds(600)]))
        clock.advance(by: .seconds(599))
        #expect(controller.invitation != nil)
        clock.advance(by: .seconds(1))
        // Its time counts, also when what takes it out has not run yet.
        #expect(await pair(book, invitation: id) == .invitationEnded)
        #expect(await waitFor { controller.invitation == nil })
        #expect(try keys.invitations().isEmpty)
        #expect(try keys.entries().isEmpty)
    }

    @Test func aNewInvitationReplacesTheLast() async throws {
        let first = try await controller.invite().get()
        let id = try invitationID()
        clock.advance(by: .seconds(60))
        let second = try await controller.invite().get()
        #expect(first.text != second.text)
        #expect(controller.invitation == second)
        #expect(try keys.invitations().count == 1)
        #expect(await clock.holds([.seconds(600)]))
        #expect(await pair(book, invitation: id) == .invitationEnded)

        let last = try invitationID()
        controller.cancelInvitation()
        #expect(controller.invitation == nil)
        #expect(try keys.invitations().isEmpty)
        #expect(await pair(book, invitation: last) == .invitationEnded)
        #expect(await clock.holds([]))
    }

    @Test func withoutRemoteLoginThereIsNoInvitation() async throws {
        #expect(controller.isRemoteLoginOn == nil)
        hostKeys.set(nil)
        #expect(await controller.invite() == .failure(.remoteLoginOff))
        #expect(controller.isRemoteLoginOn == false)
        // The invitation has room for an ed25519 key only.
        let blob = Data([0, 0, 0, 7]) + Data("ssh-rsa".utf8) + Data([0, 0, 0, 1, 3])
        hostKeys.set([try #require(SSHPublicKey(line: "ssh-rsa \(blob.base64EncodedString())"))])
        #expect(await controller.invite() == .failure(.failed))
        #expect(controller.isRemoteLoginOn == true)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    // MARK: Around it

    @Test func anOldInvitationsLineIsGoneAtLaunch() throws {
        let moved = AuthorizedKeys(home: home, command: URL(filePath: "/Users/sam/Downloads/Workdeck.app/Contents/Helpers/workdeck"))
        try moved.add(book, name: "MacBook Pro", key: key)
        try moved.addInvitation("0123456789abcdef", key: key(studio), until: .now)
        controller.start()
        #expect(try keys.invitations().isEmpty)
        #expect(controller.visitors == [.init(id: book, name: "MacBook Pro", connectedSince: nil, lastSeen: nil)])
        #expect(try String(contentsOf: file, encoding: .utf8).contains("'/Applications/Workdeck.app/Contents/Helpers/workdeck' remote --mac"))
    }

    /// macOS runs an app that was not moved to Applications from a path that is gone once it quits.
    @Test func aTranslocatedAppWritesNoPath() async throws {
        await pair(book)
        try keys.addInvitation("0123456789abcdef", key: SSHKeyPair().publicKey, until: .now)
        let command = URL(filePath: "/private/var/folders/x/AppTranslocation/ABC/d/Workdeck.app/Contents/Helpers/workdeck")
        let translocated = VisitorsController(
            store: store, facts: Facts(), keys: AuthorizedKeys(home: home, command: command), hostKeys: hostKeys, clock: clock)
        translocated.start()
        #expect(translocated.visitors.map(\.id) == [book])
        #expect(try keys.invitations().isEmpty)
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains("'/Applications/Workdeck.app/Contents/Helpers/workdeck' remote --mac"))
        #expect(await translocated.pair(MacPairRequest(id: studio, name: "Studio", key: key(studio)), invitation: nil) == .failed)
        #expect(await translocated.invite() == .failure(.failed))
        #expect(translocated.invitation == nil)
        #expect(try String(contentsOf: file, encoding: .utf8) == text)
        // Taking one out needs no path.
        #expect(translocated.remove(book))
        #expect(try keys.entries().isEmpty)
        translocated.stop()
    }

    @Test func aLineDeletedByHandIsGoneFromTheList() async throws {
        await pair(book)
        await pair(studio, "Studio")
        let (_, told) = try await link(book)
        let (_, other) = try await link(studio)
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        try Data((lines.filter { !$0.contains(book.text) }.joined(separator: "\n") + "\n").utf8).write(to: file)
        await controller.refresh()
        #expect(controller.visitors.map(\.id) == [studio])
        #expect(await waitFor { !told.ends.isEmpty })
        #expect(other.ends.isEmpty)
        #expect(Array(store.visitorsSeen.keys) == [studio])
    }

    @Test func aLinkWhoseKeyWasReplacedByHandIsEnded() async throws {
        await pair(book)
        let (_, told) = try await link(book)
        let other = SSHKeyPair(seed: Data(32..<64))!.publicKey
        try String(contentsOf: file, encoding: .utf8).replacing(key.line, with: other.line).write(to: file, atomically: true, encoding: .utf8)
        await controller.refresh()
        #expect(await waitFor { !told.ends.isEmpty })
        #expect(controller.visitors.map(\.id) == [book] && controller.visitors.first?.connectedSince == nil)
    }

    @Test func whenAMacWasLastHereIsKept() async throws {
        await pair(book)
        let (session, _) = try await link(book)
        clock.advance(by: .seconds(8))
        session.end()
        let gone = VisitorsController.Visitor(id: book, name: "MacBook Pro", connectedSince: nil, lastSeen: Self.date(.seconds(8)))
        #expect(await waitFor { controller.visitors == [gone] })
        let next = VisitorsController(
            store: MacsStore(folder: MacsFolder(supportDirectory: home), facts: Facts()), facts: Facts(), keys: keys, hostKeys: hostKeys)
        next.start()
        #expect(next.visitors == [gone])
        next.stop()
    }

    /// A Mac that comes and goes all the time keeps no disk busy.
    @Test func itIsWrittenAsALinkBeginsOnceAMinute() async throws {
        let list = MacsFolder(supportDirectory: home).listURL
        // Another one after each write, as the file is replaced whole.
        func written() throws -> Int? { try FileManager.default.attributesOfItem(atPath: list.path)[.systemFileNumber] as? Int }
        await pair(book)
        let (first, _) = try await link(book)
        #expect(store.visitorsSeen == [book: Self.date(.zero)])
        clock.advance(by: .seconds(5))
        first.end()
        #expect(await waitFor { store.visitorsSeen == [book: Self.date(.seconds(5))] })

        let before = try written()
        clock.advance(by: .seconds(5))
        let (second, _) = try await link(book)
        #expect(try written() == before)
        #expect(controller.visitors.first?.connectedSince == Self.date(.seconds(10)))
        second.end()
        #expect(await waitFor { store.visitorsSeen == [book: Self.date(.seconds(10))] })
        clock.advance(by: .seconds(60))
        _ = try await link(book)
        #expect(store.visitorsSeen == [book: Self.date(.seconds(70))])
        // Quitting writes it too.
        clock.advance(by: .seconds(5))
        controller.stop()
        #expect(store.visitorsSeen == [book: Self.date(.seconds(75))])
    }

    @Test func anOpenLinkHoldsAnActivity() async throws {
        await pair(book)
        await pair(studio, "Studio")
        #expect(activities.begun == 0)
        let (first, _) = try await link(book)
        let (second, _) = try await link(studio)
        #expect(activities.begun == 1)
        first.end()
        #expect(await waitFor { controller.visitors.first?.connectedSince == nil })
        #expect(activities.ended == 0)
        second.end()
        #expect(await waitFor { activities.ended == 1 })
        _ = try await link(book)
        #expect(activities.begun == 2 && activities.ended == 1)
    }

    @Test func stoppingEndsEverything() async throws {
        await pair(book)
        let (_, told) = try await link(book)
        await pair(studio, "Studio")
        _ = await controller.invite()
        for _ in 0..<2 {
            controller.stop()
            #expect(controller.invitation == nil)
            #expect(try keys.invitations().isEmpty)
            #expect(activities.begun == 1 && activities.ended == 1)
        }
        #expect(await waitFor { !told.ends.isEmpty })
        #expect(await clock.holds([]))
        // A key that was used stays, for after the restart. One that never was goes, as its minute ends here.
        #expect(try keys.entries().map(\.id) == [book])
        let (late, toldLate) = session(book)
        late.start()
        #expect(await waitFor { !toldLate.ends.isEmpty })
        #expect(toldLate.hellos.isEmpty)
        #expect(await controller.invite() == .failure(.failed))
        #expect(activities.begun == 1)
    }

    // MARK: The host's keys

    @Test func theHostsKeysAreKeptForAMinute() async {
        await controller.refresh()
        #expect(controller.isRemoteLoginOn == true)
        clock.advance(by: .seconds(59))
        await controller.refresh()
        _ = await controller.hello()
        #expect(hostKeys.count == 1)
        clock.advance(by: .seconds(1))
        hostKeys.set(nil)
        await controller.refresh()
        #expect(controller.isRemoteLoginOn == false)
        // Turned on a moment later, it is seen at the next look.
        hostKeys.set([FakeHostKeys.ed25519])
        await controller.refresh()
        #expect(controller.isRemoteLoginOn == true)
        #expect(hostKeys.count == 3)
    }

    /// Whoever asks what is so now, the setup card, gets no kept answer.
    @Test func aFreshLookPassesOverTheKeptKeys() async {
        await controller.refresh()
        hostKeys.set(nil)
        await controller.refresh(isFresh: true)
        #expect(controller.isRemoteLoginOn == false && hostKeys.count == 2)
    }

    /// Not off: only that nothing answers says so.
    @Test func aFailedLookSaysNothingOfRemoteLogin() async {
        await controller.refresh()
        hostKeys.fail()
        await controller.refresh(isFresh: true)
        #expect(controller.isRemoteLoginOn == nil)
        #expect(await controller.hello().hostKeys.isEmpty)
        #expect(await controller.invite() == .failure(.failed))
        hostKeys.set(nil)
        #expect(await controller.invite() == .failure(.remoteLoginOff))
    }

    /// The first look has macOS make the keys, and may come before they all are there. An invitation needs the ed25519 one.
    @Test func aScanWithoutTheEd25519KeyIsNotKept() async throws {
        let blob = Data([0, 0, 0, 7]) + Data("ssh-rsa".utf8) + Data([0, 0, 0, 1, 3])
        let rsa = try #require(SSHPublicKey(line: "ssh-rsa \(blob.base64EncodedString())"))
        hostKeys.set([rsa])
        #expect(await controller.hello().hostKeys == [rsa])
        #expect(controller.isRemoteLoginOn == true)
        hostKeys.set([rsa, FakeHostKeys.ed25519])
        #expect(await controller.hello().hostKeys == [rsa, FakeHostKeys.ed25519])
        _ = try await controller.invite().get()
        #expect(hostKeys.count == 2)
    }

    @Test func aScansLinesAreReadWithoutTheirHost() {
        let key = FakeHostKeys.ed25519
        let output = """
        # 127.0.0.1:22 SSH-2.0-OpenSSH_10.3
        127.0.0.1 \(key.line)
        # 127.0.0.1:22 SSH-2.0-OpenSSH_10.3
        127.0.0.1 ssh-rsa not-a-key
        [127.0.0.1]:22 \(key.line) comment

        """
        #expect(LoopbackHostKeys.keys(in: output) == [key, key])
        #expect(LoopbackHostKeys.keys(in: "") == nil)
        #expect(LoopbackHostKeys.keys(in: "# 127.0.0.1:22 SSH-2.0-OpenSSH_10.3\n") == nil)
    }

    /// Another user of this Mac may listen on the port while Remote Login is off.
    @Test func onlyAKeyOfThisMacsOwnCounts() async throws {
        let own = FakeHostKeys.ed25519, foreign = SSHKeyPair(seed: Data(96..<128))!.publicKey
        func scan(_ keys: [SSHPublicKey]) async throws -> [SSHPublicKey]? {
            let lines = keys.map { "127.0.0.1 \($0.line)\n" }.joined()
            let runner = FakeProcessRunner(ProcessResult(exitCode: 0, stdout: Data(lines.utf8), timedOut: false))
            return try await LoopbackHostKeys(runner: runner, folder: home, refuses: { false }).read()
        }
        await #expect(throws: HostKeysUnread.self) { try await scan([own]) }
        try Data((own.line + " \n").utf8).write(to: home.appending(path: "ssh_host_ed25519_key.pub"))
        // Not a host's key.
        try Data(foreign.line.utf8).write(to: home.appending(path: "id_ed25519.pub"))
        #expect(try await scan([own]) == [own])
        #expect(try await scan([foreign, own]) == [own])
        await #expect(throws: HostKeysUnread.self) { try await scan([foreign]) }
    }

    /// A scan that ran out of its time, or never began, has no keys either: it is off only when the port refuses.
    @Test func offIsAPortThatRefuses() async throws {
        for result in [ProcessResult(exitCode: 1, stdout: Data(), timedOut: false), ProcessResult(exitCode: -1, stdout: Data(), timedOut: false),
                       ProcessResult(exitCode: 15, stdout: Data(), timedOut: true)] {
            let runner = FakeProcessRunner(result)
            #expect(try await LoopbackHostKeys(runner: runner, folder: home, refuses: { true }).read() == nil)
            await #expect(throws: HostKeysUnread.self) { try await LoopbackHostKeys(runner: runner, folder: home, refuses: { false }).read() }
        }
    }

    /// A port that gives no answer holds whoever asks for a second: not the main actor.
    @MainActor @Test func thePortIsAskedOffTheMainThread() async throws {
        let runner = FakeProcessRunner(ProcessResult(exitCode: 1, stdout: Data(), timedOut: false)), onMain = Mutex<[Bool]>([])
        let keys = try await LoopbackHostKeys(runner: runner, folder: home, refuses: {
            onMain.withLock { $0.append(Thread.isMainThread) }
            return true
        }).read()
        #expect(keys == nil && onMain.withLock { $0 } == [false])
    }

    /// A port of the test's own: taken it answers, given back it refuses. One that is bound without listening gives no answer.
    @Test func aRefusalIsKnownFromAnAnswer() throws {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        var isOpen = true
        defer { if isOpen { close(listener) } }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, size) == 0 && getsockname(listener, $0, &size) == 0 }
        }
        try #require(bound)
        let port = UInt16(bigEndian: address.sin_port)
        #expect(!LoopbackHostKeys.refuses(port: port))
        try #require(listen(listener, 1) == 0)
        #expect(!LoopbackHostKeys.refuses(port: port))
        close(listener)
        isOpen = false
        #expect(LoopbackHostKeys.refuses(port: port))
    }

    @Test func theScanIsOfTheLoopbackOnly() async {
        let runner = FakeProcessRunner(ProcessResult(exitCode: 0, stdout: Data("127.0.0.1 \(FakeHostKeys.ed25519.line)\n".utf8), timedOut: false))
        _ = try? await LoopbackHostKeys(runner: runner, folder: home, refuses: { false }).read()
        #expect(runner.lastCall?.0.path == "/usr/bin/ssh-keyscan")
        #expect(runner.lastCall?.1 == ["-T", "3", "127.0.0.1"])
    }
}
