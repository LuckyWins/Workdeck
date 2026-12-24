import AppKit
import ServiceManagement
import SwiftUI
import Testing
@testable import Workdeck

/// Settings → Macs (other Macs spec §10), off every screen and with a pasteboard of its own.
@MainActor
@Suite(.serialized, .hangGuard)
final class MacsSettingsTests {
    private typealias Views = ControlRoomMarkdownViewTests
    private let pasteboard = NSPasteboard.withUniqueName()
    private let login = FakeLoginItem()
    private let book = MacID("5a1c2e3f-0b4d-4e6f-8a7b-9c0d1e2f3a4b")!

    isolated deinit { pasteboard.releaseGlobally() }

    private func settings() -> AppSettings { AppSettings(defaults: makeTestDefaults(), loginItem: login) }

    private func section(
        _ fake: FakeMacs, clock: ManualClock = ManualClock(), add: @escaping () -> Void = {}, remove: @escaping (MacID) -> Void = { _ in }
    ) -> MacsSettingsSection {
        MacsSettingsSection(macs: fake.macs, visitors: fake.visitors, settings: settings(), openAddMac: add, openRemoveMac: remove,
                            pasteboard: pasteboard, clock: clock)
    }

    /// Says it is key, as Settings in front is: a field takes the keyboard only then.
    private final class KeyWindow: OffscreenWindow {
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { true }
    }

    /// The section in a form of its own, in a window of Settings' width.
    private func show(_ section: MacsSettingsSection, _ body: (NSView) async throws -> Void) async throws {
        let host = NSHostingView(rootView: Form { section }.formStyle(.grouped).environment(\.openURL, OpenURLAction { _ in .handled }))
        host.sizingOptions = []
        let window = KeyWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 420, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer {
            window.close()
            window.contentView = nil
        }
        await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
        try await body(host)
    }

    private func words(_ host: NSView) -> [String] { Views.spoken(in: host).map(\.words) }

    private func expectSoon(_ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async {
        await ControlRoomGridViewsTests.expectSoon(comment, sourceLocation: sourceLocation, condition)
    }

    // MARK: The invitation

    @Test func aCopiedInvitationIsMarkedSecret() async throws {
        let fake = FakeMacs()
        try await show(section(fake)) { host in
            #expect(Views.press("Invite Another Mac…", in: host))
            await expectSoon("it is copied as it is made") { pasteboard.string(forType: .string) != nil }
            let invitation = try #require(fake.visitors.invitation)
            #expect(pasteboard.string(forType: .string) == invitation.text)
            #expect(pasteboard.types?.contains(.init("org.nspasteboard.ConcealedType")) == true)
            await expectSoon("it is shown") { words(host).contains("Invitation copied") }
            #expect(!words(host).contains { $0.contains("workdeck-invite-") }, "the invitation is read aloud")

            pasteboard.clearContents()
            #expect(Views.press("Copy Again", in: host))
            #expect(pasteboard.string(forType: .string) == invitation.text)
            #expect(pasteboard.types?.contains(CopiedInvitation.secret) == true)

            #expect(Views.press("Cancel Invitation", in: host))
            #expect(fake.visitors.invitation == nil)
            #expect(pasteboard.string(forType: .string) == nil, "it is still on the pasteboard")
            await expectSoon("it is gone from the section") { !words(host).contains("Invitation copied") }
        }
    }

    /// The other Mac may have none yet, and then no Macs to have a + beside.
    @Test func theInvitationSaysWhereItGoes() async throws {
        let fake = FakeMacs()
        _ = await fake.visitors.invite()
        try await show(section(fake)) { host in
            await expectSoon("\(words(host))") {
                words(host).contains { $0.hasPrefix("On the other Mac, open Control Room, choose Add a Mac and paste it. It works once.") }
            }
        }
    }

    /// The command prints the one it makes.
    @Test func onlyWhatWasCopiedSaysSo() async throws {
        let fake = FakeMacs()
        _ = try await fake.visitors.invite().get()
        try await show(section(fake)) { host in
            #expect(words(host).contains("Open invitation") && !words(host).contains("Invitation copied"))
            #expect(Views.press("Copy", in: host))
            await expectSoon("it is copied now") { words(host).contains("Invitation copied") }
        }
        // Settings was closed meanwhile.
        try await show(section(fake)) { host in
            #expect(words(host).contains("Invitation copied"))
            _ = try await fake.visitors.invite().get()
            await expectSoon("this one is not") { words(host).contains("Open invitation") }
        }
    }

    @Test func whatWasCopiedSinceStays() async throws {
        let fake = FakeMacs()
        CopiedInvitation(try await fake.visitors.invite().get(), of: fake.visitors, to: pasteboard)
        pasteboard.clearContents()
        pasteboard.setString("something else", forType: .string)
        // As Workdeck quits.
        fake.visitors.stop()
        #expect(pasteboard.string(forType: .string) == "something else")
    }

    @Test func theTimeLeftCountsDown() {
        let until = fixedNow + 600
        let left = [0, 19, 19.4, 541, 599, 600, 700].map { MacsText.timeLeft(until: until, now: fixedNow + $0) }
        #expect(left == ["10:00", "9:41", "9:41", "0:59", "0:01", "0:00", "0:00"])
    }

    @Test func withoutRemoteLoginThereIsNoInvite() async throws {
        let fake = FakeMacs(isRemoteLoginOn: false)
        try await show(section(fake)) { host in
            // Nobody asked: the section looks as it opens.
            await expectSoon("no word of Remote Login") {
                words(host).contains("Other Macs connect through Remote Login. Turn it on first.")
            }
            #expect(words(host).contains("Open Sharing…") && !words(host).contains("Invite Another Mac…"))
        }
        #expect(MacsSettingsSection.sharing.absoluteString == "x-apple.systempreferences:com.apple.Sharing-Settings.extension")
        try await show(section(FakeMacs())) { host in
            #expect(words(host).contains("Invite Another Mac…") && !words(host).contains("Open Sharing…"))
        }
    }

    /// Each look runs a program: with nobody to show one is enough, until the window is the one in use again.
    @Test func nobodyToShowIsNotLookedForAgainAndAgain() async throws {
        let looks = LookedFor()
        let fake = FakeMacs(hostKeys: looks), clock = ManualClock()
        try await show(section(fake, clock: clock)) { host in
            await expectSoon("it did not look") { looks.count == 1 && fake.visitors.isRemoteLoginOn == false }
            clock.advance(by: .seconds(60))
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(looks.count == 1)
            // Another window of the app does not count.
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: NSWindow())
            await ControlRoomHosting.poll(timeout: .milliseconds(100)) { false }
            #expect(looks.count == 1)
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: host.window)
            await expectSoon("back from System Settings it looks once more") { looks.count == 2 }
            clock.advance(by: .seconds(60))
            await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            #expect(looks.count == 2)
            // One that sees this Mac may go at any time.
            try fake.keys.add(book, name: "MacBook Pro", key: SSHKeyPair().publicKey)
            await fake.visitors.refresh()
            let before = looks.count
            #expect(await clock.holds([.seconds(10)]))
            clock.advance(by: .seconds(10))
            await expectSoon("it does not look again") { looks.count > before }
        }
    }

    // MARK: The lists

    @Test func launchAtLoginIsMentionedOnlyWhenItMatters() async throws {
        let text = "After a restart this Mac is offline for them until Workdeck is opened. Turn on Launch at login."
        let fake = FakeMacs()
        try await show(section(fake)) { #expect(!words($0).contains(text), "no Mac sees this one") }
        try await fake.letIn(book, "MacBook Pro")
        try await show(section(fake)) { #expect(words($0).contains(text)) }
        login.status = .enabled
        try await show(section(fake)) { #expect(!words($0).contains(text), "it opens by itself") }
    }

    /// The lines of `authorized_keys` are the list, whoever changes them.
    @Test func aLineTakenOutByHandIsGoneHereToo() async throws {
        let fake = FakeMacs(), clock = ManualClock()
        try await fake.letIn(book, "MacBook Pro")
        try await show(section(fake, clock: clock)) { host in
            #expect(words(host).contains("MacBook Pro"))
            try fake.keys.remove(book)
            #expect(await clock.holds([.seconds(10)]))
            #expect(words(host).contains("MacBook Pro"))
            clock.advance(by: .seconds(10))
            await expectSoon("it is still listed") { !words(host).contains("MacBook Pro") }
        }
    }

    @Test func aMacThatSeesThisOneSaysWhenItWasHere() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        // Noon on Oct 5.
        let said = [60.0, 3 * 24 * 3600].map {
            MacsText.visitor(isConnected: false, lastSeen: fixedNow, now: fixedNow + $0, calendar: calendar)
        }
        #expect(said == ["last seen 12:00", "last seen Oct 5"])
        #expect(MacsText.visitor(isConnected: true, lastSeen: fixedNow, now: fixedNow) == "connected now")
        #expect(MacsText.visitor(isConnected: false, lastSeen: nil, now: fixedNow) == "not connected")
    }

    @Test func aMacThatCannotBeRemovedIsSaid() async throws {
        let fake = FakeMacs()
        try await fake.letIn(book, "MacBook Pro")
        let visitor = try #require(fake.visitors.visitors.first)
        let ssh = fake.home.appending(path: ".ssh")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: ssh.appending(path: "authorized_keys").path)
        #expect(MacsSettingsSection.remove(visitor, from: fake.visitors) == "MacBook Pro could not be removed. Try again.")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: ssh.appending(path: "authorized_keys").path)
        #expect(MacsSettingsSection.remove(visitor, from: fake.visitors) == nil)
        #expect(fake.visitors.visitors.isEmpty)
    }

    @Test func aMacSeenFromHereIsRenamedInItsRow() async throws {
        let fake = FakeMacs([.made()])
        fake.ssh.answers = ["mac-mini.local": .mac(.made())]
        fake.macs.start()
        defer { fake.macs.stop() }
        var removed: [MacID] = [], added = 0
        try await show(section(fake, add: { added += 1 }, remove: { removed.append($0) })) { host in
            let window = try #require(host.window)
            await expectSoon("its state and Workdeck there") { ["Mac mini", "connected", "Workdeck 1.5.0"].allSatisfy(words(host).contains) }
            var field: NSTextField? { ControlRoomGridViewsTests.views(NSTextField.self, in: host).first { $0.isEditable } }
            var kept: String? { fake.macs.macs.first?.name }
            #expect(field?.stringValue == "mini" && field?.placeholderString == "mini")
            @MainActor func type(_ name: String) async {
                window.makeFirstResponder(field)
                await expectSoon("the field has the keyboard") { field?.currentEditor() != nil }
                field?.currentEditor()?.selectAll(nil)
                // SwiftUI hears of the focus some turns of the run loop after AppKit's field has it, and gives the row no Esc
                // before that.
                await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
                for letter in name { ControlRoomNewChatCardTests.type(letter, in: window) }
                await expectSoon("it is typed") { field?.stringValue == name }
            }
            @MainActor func leave() async {
                window.makeFirstResponder(nil)
                await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
            }
            await type("Attic")
            ControlRoomNewChatCardTests.escape(in: window)
            await expectSoon("Esc gives the name back") { field?.stringValue == "mini" }
            await leave()
            #expect(kept == "mini")
            await type("Office")
            ControlRoomNewChatCardTests.return(in: window)
            await expectSoon("Return keeps it") { kept == "Office" }
            await leave()
            await type("The big attic")
            await leave()
            await expectSoon("so does leaving the field, cut") { kept == "The big atti" && field?.stringValue == "The big atti" }
            // Changed elsewhere, it is not written back.
            fake.macs.rename(.mini, to: "Desk")
            await expectSoon("the new one shows") { field?.stringValue == "Desk" }
            await type(" ")
            await leave()
            await expectSoon("empty gives the suggestion back") { kept == "mini" && field?.stringValue == "mini" }
            #expect(words(host).contains("Mac mini"), "its own name stays")

            #expect(Views.press("Remove…", in: host) && Views.press("Add a Mac…", in: host))
            #expect(removed == [.mini] && added == 1)
        }
    }

    // MARK: Around it

    @Test func diagnosticsCountAndNameNoMac() {
        #expect(MacsDiagnostics.lines(macs: [], visitors: [], remoteLogin: nil)
            == ["Macs seen from here: 0", "Macs that see this one: 0; Remote Login: unknown"])
        let macs = [
            SeenMac(id: .studio, name: "Studio", fullName: "Studio", version: "1.5.0", status: .offline(.noAnswer, since: fixedNow)),
            SeenMac(id: .mini, name: "mini", fullName: "Mac mini", version: "1.5.0", status: .connected(since: fixedNow)),
        ]
        let visitors = [VisitorsController.Visitor(id: book, name: "MacBook Pro", connectedSince: fixedNow, lastSeen: fixedNow)]
        #expect(MacsDiagnostics.lines(macs: macs, visitors: visitors, remoteLogin: true)
            == ["Macs seen from here: 2 (1 connected, 1 no answer)", "Macs that see this one: 1 (1 connected); Remote Login: on"])
    }

    /// Both places asked for from outside Settings, each scrolled to in turn and once.
    @Test func hooksAreStillRevealed() async throws {
        final class Asked { var rows: [String] = [] }
        struct Form: View {
            @State var asked: Set<String>
            let shown: Asked
            var body: some View {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach([SettingsReveal.macs, SettingsReveal.hooks], id: \.self) { Color.clear.frame(height: 1000).id($0) }
                        Color.clear.frame(height: 1000)
                    }
                }
                .modifier(SettingsReveal(places: [SettingsReveal.hooks, SettingsReveal.macs].map { row in
                    .init(row: row, isAsked: asked.contains(row)) {
                        shown.rows.append(row)
                        asked.remove(row)
                    }
                }))
            }
        }
        for (asked, top) in [([SettingsReveal.hooks], 1000.0), ([SettingsReveal.macs], 0), ([SettingsReveal.hooks, SettingsReveal.macs], 0)] {
            let shown = Asked()
            let host = NSHostingView(rootView: Form(asked: Set(asked), shown: shown))
            let window = OffscreenWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 200, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.close() }
            await expectSoon("each is shown once") { shown.rows == asked }
            let offset = ControlRoomGridViewsTests.views(NSScrollView.self, in: host).first?.contentView.bounds.minY
            #expect(abs((offset ?? -1) - top) < 200, "\(asked): \(offset ?? -1)")
        }
    }
}
