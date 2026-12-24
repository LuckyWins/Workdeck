import Foundation
import Testing
@testable import Workdeck

/// Other Macs as the command asks the app for them (other Macs spec §5). No network, no `ssh`, no `authorized_keys` of the user.
@MainActor
@Suite(.hangGuard)
struct AppMacsLinkTests {
    private struct Facts: MacFacts {
        var computerName = "MacBook Pro"
        var userName = "sam"
        var model = "Mac16,7"
        var chip = "M5 Pro"
        var hardwareID = "HARDWARE-ONE"
        var appVersion = "1.5.0"
        var addresses = ["macbook-pro.local"]
    }

    private final class Network: NetworkChanges {
        var onChange: (() -> Void)?
        func start() {}
    }

    private final class Browser: ServiceBrowsing {
        var onChange: (@MainActor ([FoundService], Bool) -> Void)?
        func start(_ onChange: @escaping @MainActor ([FoundService], _ refused: Bool) -> Void) { self.onChange = onChange }
        func stop() { onChange = nil }
    }

    private nonisolated final class HostKeys: HostKeyReading, @unchecked Sendable {
        var isOn: Bool
        private(set) var reads = 0
        init(isOn: Bool) { self.isOn = isOn }
        func read() async -> [SSHPublicKey]? {
            reads += 1
            return isOn ? [SSHKeyPair(seed: Data(64..<96))!.publicKey] : nil
        }
    }

    private final class Dates { var now = fixedNow }

    /// Signs in and adds in memory.
    private final class Adder: MacAdding {
        var asked: [String] = []
        var refusals: [MacAddError] = []
        var addRefusal: MacAddError?
        var whileLooking: () -> Void = {}
        /// What goes on until `ssh` is through.
        var signingIn: () async -> Void = {}
        var logins: [FakeSSH.Process] = []

        func look(_ target: MacTarget) async -> Result<MacLogin, MacAddError> {
            await signingIn()
            return login("look \(target)")
        }
        func signIn(_ target: MacTarget, user: String, password: String) async -> Result<MacLogin, MacAddError> { login("\(user) \(password)") }
        func redeem(_ invitation: MacInvitation) async -> Result<MacLogin, MacAddError> { login("redeem \(invitation.mac.text)") }
        func add(_ login: MacLogin) async -> Result<AddedMac, MacAddError> {
            defer { login.close() }
            asked.append("add")
            return addRefusal.map { .failure($0) } ?? .success(login.mac)
        }

        func configuredUser(of target: MacTarget) async -> String? { nil }

        private func login(_ call: String) -> Result<MacLogin, MacAddError> {
            asked.append(call)
            whileLooking()
            guard refusals.isEmpty else { return .failure(refusals.removeFirst()) }
            let process = FakeSSH.Process(read: -1, write: -1) {}
            logins.append(process)
            let ssh = PairingSSH(process: process, channel: MemoryChannel.pair().0, clock: ManualClock(), means: .keys)
            return .success(MacLogin(hello: .made("Studio"), through: nil, mac: .made("Studio"), ssh: ssh))
        }
    }

    private let clock = ManualClock()
    private let browser = Browser()
    private let adder = Adder()
    private let visitors: VisitorsController
    private let macs: MacsController
    private let finder: MacFinder
    private let keys: AuthorizedKeys
    private let hostKeys: HostKeys
    private let dates = Dates()

    init() throws {
        try self.init(isRemoteLoginOn: true)
    }

    private init(isRemoteLoginOn: Bool) throws {
        let (home, ssh) = (makeTemporaryDirectory(), FakeSSH())
        let folder = MacsFolder(supportDirectory: home)
        let store = MacsStore(folder: folder, facts: Facts())
        let resolver = SSHResolver(ssh: ssh, configuration: nil)
        keys = AuthorizedKeys(home: home, command: URL(filePath: "/Applications/Workdeck.app/Contents/Helpers/workdeck"))
        hostKeys = HostKeys(isOn: isRemoteLoginOn)
        visitors = VisitorsController(store: store, facts: Facts(), keys: keys, hostKeys: hostKeys, clock: clock, now: { fixedNow },
                                      beginActivity: { {} })
        macs = MacsController(store: store, folder: folder, facts: Facts(), ssh: ssh, resolver: resolver, network: Network(), clock: clock, now: { fixedNow })
        finder = MacFinder(browser: browser, resolver: resolver, facts: Facts(), home: home)
        visitors.start()
    }

    private func link(isCardLooking: Bool = false) -> AppMacsLink {
        AppMacsLink(visitors: visitors, macs: macs, adder: adder, finder: finder, added: { [] }, isCardLooking: { isCardLooking }, clock: clock, now: { [dates] in dates.now })
    }

    private func handler(_ macs: any MacsControlling) -> AppLinkHandler {
        AppLinkHandler(lid: FakeLidControl(), tmux: FakeTmuxStart().closure, settings: FakeSettingsControl(), visitors: FakeVisitors(), macs: macs)
    }

    private func line(_ request: AppLinkRequest, _ mac: MacCall? = nil) throws -> String {
        String(decoding: try JSONEncoder().encode(AppLinkCall(request: request, mac: mac)), as: UTF8.self)
    }

    private static let secret = "s3cret pass"

    @Test func eachRequestAnswersWithTheReport() async throws {
        let fake = FakeMacsControl()
        let handler = handler(fake)
        let requests: [(AppLinkRequest, MacCall?)] = [
            (.macs, nil), (.macInvite, nil), (.macInviteCancel, nil), (.macLook, nil), (.macTry, MacCall(id: "seen/" + MacID.studio.text)),
            (.macRemove, MacCall(id: "seen/" + MacID.studio.text)), (.macRemove, MacCall(id: "visitor/" + MacID.mini.text)),
        ]
        for (request, mac) in requests {
            #expect(await handler.response(to: try line(request, mac)) == AppLinkResponse(macs: FakeMacsControl.sample))
        }
        let add = try line(.macAdd, MacCall(target: "sam@studio.local", user: "sam", password: Self.secret))
        #expect(await handler.response(to: add) == AppLinkResponse(note: "Added Studio.", macs: FakeMacsControl.sample))
        #expect(fake.calls == [.invite, .cancel, .look, .tryNow(.studio), .removeSeen(.studio), .removeVisitor(.mini), .add("sam@studio.local", "sam", Self.secret)])
        fake.inviteResult = .failure(MacsRefusal(text: "No."))
        #expect(await handler.response(to: try line(.macInvite)) == AppLinkResponse(error: "No.", macs: FakeMacsControl.sample))
    }

    @Test func aRequestWithoutItsMacDoesNothing() async throws {
        let fake = FakeMacsControl()
        for (request, mac) in [(AppLinkRequest.macAdd, nil), (.macRemove, nil), (.macRemove, MacCall(id: MacID.mini.text)),
                               (.macRemove, MacCall(id: "seen/../x")), (.macTry, MacCall(id: "visitor/" + MacID.mini.text))] as [(AppLinkRequest, MacCall?)] {
            #expect(await handler(fake).response(to: try line(request, mac)) == AppLinkResponse(error: "Bad request."))
        }
        #expect(fake.calls.isEmpty)
    }

    @Test func thePasswordIsInNoAnswerOrLog() async throws {
        adder.refusals = [.wrongPassword(user: "sam")]
        let call = AppLinkCall(request: .macAdd, mac: MacCall(target: "sam@studio.local", user: "sam", password: Self.secret))
        let answers = [await handler(link()).response(to: try line(.macAdd, call.mac)), await handler(link()).response(to: try line(.macAdd, call.mac))]
        #expect(adder.asked == ["sam \(Self.secret)", "sam \(Self.secret)", "add"])
        #expect(answers.map(\.error) == [MacAddError.wrongPassword(user: "sam").message("studio.local"), nil])
        // The command's mark; one from before it has the text.
        #expect(answers.map(\.isPasswordRefused) == [true, nil])
        #expect(answers[1].note == "Added Studio.")
        for answer in answers { #expect(!String(decoding: try JSONEncoder().encode(answer), as: UTF8.self).contains("s3cret")) }
        #expect(AppLinkHandler.logDescription(of: call) == "request mac-add")
        var dumped = "\(call) "
        dump(call, to: &dumped)
        #expect(!dumped.contains("s3cret") && !dumped.contains("studio"))
    }

    @Test func theInvitationIsInNoDescription() async throws {
        let handler = handler(link())
        let answer = await handler.response(to: try line(.macInvite))
        let invitation = try #require(answer.macs?.invitation)
        #expect(try MacInvitation.read(invitation.text).get().name == "MacBook Pro")
        #expect(invitation.until == fixedNow.addingTimeInterval(600))
        var dumped = "\(answer) "
        dump(answer, to: &dumped)
        #expect(!dumped.contains(MacInvitation.prefix))
        #expect(await handler.response(to: try line(.macs)).macs?.invitation == invitation)
        #expect(await handler.response(to: try line(.macInviteCancel)).macs?.invitation == nil)
    }

    @Test func aNewInvitationSaysThatTheEarlierIsOver() async throws {
        let link = link()
        #expect(await link.invite() == .success(nil))
        let first = visitors.invitation
        #expect(await link.invite() == .success("The earlier invitation no longer works."))
        #expect(visitors.invitation != nil && visitors.invitation != first)
        link.cancelInvitation()
        #expect(await link.invite() == .success(nil))
    }

    /// Its look runs a program, and `/macs` asks every two seconds.
    @Test func remoteLoginIsLookedAtEveryTenSecondsAtMost() async throws {
        let off = try Self(isRemoteLoginOn: false), link = off.link()
        _ = await link.report()
        let first = off.hostKeys.reads
        for seconds in [2.0, 4, 9.9] {
            off.dates.now = fixedNow.addingTimeInterval(seconds)
            _ = await link.report()
        }
        #expect(off.hostKeys.reads == first)
        off.hostKeys.isOn = true
        off.dates.now = fixedNow.addingTimeInterval(10)
        #expect(await link.report().isRemoteLoginOn == true)
        #expect(off.hostKeys.reads == first + 1)
    }

    /// What macOS keeps Workdeck from is known only while the finder runs, and `workdeck macs add` never looks.
    @Test func addingKnowsWhetherTheNetworkIsRefused() async throws {
        let link = link()
        var wasRefused = false
        adder.signingIn = { [browser, finder] in
            browser.onChange?([], true)
            wasRefused = finder.isRefused
        }
        _ = await link.add("sam@studio.local", user: nil, password: nil)
        #expect(wasRefused)
        #expect(await clock.holds([.seconds(10)]))
        #expect(await stops(after: .seconds(10)))
    }

    /// Longer than the looking needs to stop once its time is over. A handful of turns while all the tests share the main
    /// actor and each takes most of a second: fifty would take the test over its limit.
    private static func timeToStop() async {
        var time = OwnTime(.milliseconds(250))
        while time.isLeft() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// Signing in takes longer than the looking: the list stays for the retry.
    @Test func theListStaysWhileAMacIsAdded() async throws {
        let link = link()
        link.look()
        browser.onChange?([FoundService(name: "Studio", address: SSHAddress("studio.local")!)], false)
        #expect(await clock.holds([.seconds(10)]))
        var stayed = false
        adder.signingIn = { [browser, clock] in
            clock.advance(by: .seconds(11))
            await Self.timeToStop()
            stayed = browser.onChange != nil
        }
        adder.refusals = [.noAnswer]
        #expect(await link.add("network/studio.local", user: nil, password: nil) != .success("Added Studio."))
        #expect(stayed)
        #expect(await link.report().candidates.map(\.name) == ["Studio"])
        // "This Mac" would be the one the command runs on.
        adder.refusals = [.nobodyLoggedIn]
        #expect(await link.add("network/studio.local", user: nil, password: nil)
            == .failure(MacsRefusal(text: "Workdeck's chats need someone logged in at Studio's screen (or automatic login).")))
        adder.signingIn = {}
        #expect(await link.add("network/studio.local", user: nil, password: nil) == .success("Added Studio."))
    }

    @Test func withoutRemoteLoginThereIsNoInvitation() async throws {
        let off = try Self(isRemoteLoginOn: false)
        let answer = await off.handler(off.link()).response(to: try line(.macInvite))
        #expect(answer.error == "Other Macs connect through Remote Login. Turn it on first.")
        #expect(answer.macs?.isRemoteLoginOn == false)
        #expect(answer.macs?.invitation == nil)
    }

    /// The request has room for 1 KB: a name of 63 emoji, a long user name and four addresses at their longest fit.
    @Test func theLongestInvitationFitsARequest() throws {
        let address = "fd00:1111:2222:3333:4444:5555:6666:7777"
        let host = String(repeating: "m", count: 63) + ".local"
        let invitation = MacInvitation(
            mac: .mini, name: String(repeating: "\u{1F5A5}", count: 80), user: String(repeating: "u", count: 64),
            addresses: [host, address, address, address].map { SSHAddress($0)! }, hostKey: SSHKeyPair().publicKey, key: SSHKeyPair(), until: fixedNow)
        #expect(try line(.macAdd, MacCall(target: invitation.text)).utf8.count <= AppLink.maxRequestBytes - 100)
    }

    @Test func aLoginIsClosedWhateverHappens() async throws {
        #expect(try await link().add("sam@studio.local", user: nil, password: nil).get() == "Added Studio.")
        adder.addRefusal = .alreadyHere
        #expect(await link().add("sam@studio.local", user: nil, password: nil) == .failure(MacsRefusal(text: "studio.local is already here.")))
        // The command goes away while `ssh` signs in.
        let link = link()
        let adding = Task { await link.add("sam@studio.local", user: nil, password: nil) }
        adder.whileLooking = { adding.cancel() }
        _ = await adding.value
        #expect(adder.asked == ["look address", "add", "look address", "add", "look address"])
        #expect(adder.logins.count == 3 && adder.logins.allSatisfy(\.hasEnded))
    }

    @Test func whatIsTypedIsReadAsAStrangers() async throws {
        let whole = MacInvitation(mac: .mini, name: "Mac mini", user: "sam", addresses: [], hostKey: SSHKeyPair().publicKey, key: SSHKeyPair(), until: fixedNow).text
        adder.refusals = [.invitationEnded, .needsPassword]
        #expect(await link().add(whole, user: nil, password: nil) == .failure(MacsRefusal(text: "This invitation has ended. Make a new one on Mac mini.")))
        #expect(await link().add("studio.local", user: nil, password: nil) == .failure(MacsRefusal(text: AppLink.needsPassword)))
        #expect(await link().add(String(whole.dropLast(9)), user: nil, password: nil) == .failure(MacsRefusal(text: "This invitation is not complete. Copy it again.")))
        for bad in ["-oProxyCommand=id", "network/nowhere.local", "a b;c", ""] {
            #expect(await link().add(bad, user: nil, password: nil) == .failure(MacsRefusal(text: "This Mac is not in the list any more. Try again.")))
        }
        #expect(adder.asked == ["redeem \(MacID.mini.text)", "look address"])
    }

    /// From any command, an older one too: the name is told to be none, and the password goes nowhere.
    @Test func aNameThatIsNoneSendsNothing() async throws {
        let problem = "A user name has no spaces. It is the short one, like “sam”."
        #expect(await link().add("studio.local", user: "Sam Rivers", password: Self.secret) == .failure(MacsRefusal(text: problem)))
        #expect(await link().add("Sam Rivers@studio.local", user: nil, password: nil) == .failure(MacsRefusal(text: problem)))
        #expect(await link().add("studio.local", user: nil, password: Self.secret) == .failure(MacsRefusal(text: AppLink.needsPassword)))
        #expect(adder.asked.isEmpty)
    }

    /// One that sees this Mac too is called the same in both lists.
    @Test func aMacInBothListsHasItsShortNameInBoth() async throws {
        try keys.add(.studio, name: "Studio", key: SSHKeyPair().publicKey)
        try macs.add(.made("Studio", id: .studio))
        defer { macs.stop() }
        #expect(await link().report().macs.map(\.shortName) == [nil])
        macs.rename(.studio, to: "Attic")
        let report = await link().report()
        #expect((report.visitors + report.macs).map(\.shortName) == ["Attic", "Attic"])
    }

    @Test func lookingStopsByItself() async throws {
        let link = link()
        let handler = handler(link)
        #expect(await handler.response(to: try line(.macs)).macs?.candidates == [])
        #expect(browser.onChange == nil)
        _ = await handler.response(to: try line(.macLook))
        browser.onChange?([FoundService(name: "Studio\u{1B}[2J", address: SSHAddress("studio.local")!)], false)
        #expect(await clock.holds([.seconds(10)]))
        clock.advance(by: .seconds(6))
        let candidates = try #require(await handler.response(to: try line(.macLook)).macs?.candidates)
        #expect(candidates == [MacCandidate(id: "network/studio.local", name: "Studio[2J", detail: "studio.local", kind: .network)])
        #expect(await link.add(candidates[0].id, user: nil, password: nil) == .success("Added Studio."))
        // The first ask's end is off, the second's runs.
        #expect(await clock.holds([.seconds(10)]))
        clock.advance(by: .seconds(6))
        #expect(browser.onChange != nil)
        #expect(await stops(after: .seconds(5)))
        #expect(await handler.response(to: try line(.macs)).macs?.candidates == [])
    }

    /// Control Room's card has the finder: it is not ended under it.
    @Test func theCardGoesOnLooking() async throws {
        let link = link(isCardLooking: true)
        link.look()
        #expect(await clock.holds([.seconds(10)]))
        clock.advance(by: .seconds(11))
        await Self.timeToStop()
        #expect(browser.onChange != nil)
    }

    @Test func theListsAreTheControllers() async throws {
        try keys.add(.mini, name: "MacBook Pro", key: SSHKeyPair().publicKey)
        try macs.add(.made("Office mini", id: .studio))
        // The command names it by its own name, whatever it is called here.
        macs.rename(.studio, to: "Attic")
        defer { macs.stop() }
        let report = await link().report()
        #expect(report.visitors == [MacsReport.Row(id: "visitor/" + MacID.mini.text, name: "MacBook Pro", state: "offline", isConnected: false)])
        #expect(report.macs.map(\.id) == ["seen/" + MacID.studio.text])
        #expect(report.macs.map(\.name) == ["Office mini"] && report.macs.map(\.shortName) == ["Attic"] && report.visitors.map(\.shortName) == [nil])
        #expect(try link().remove(visitor: .mini).get() == nil)
        // It never connected, so its key could not be taken out there.
        #expect(try await link().remove(seen: .studio).get() == MacsReport.keyStays("Office mini"))
        let after = await link().report()
        #expect(after.visitors.isEmpty && after.macs.isEmpty)
    }

    private func stops(after duration: Duration) async -> Bool {
        clock.advance(by: duration)
        var time = OwnTime(.seconds(10))
        while browser.onChange != nil {
            guard time.isLeft() else { return false }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return true
    }
}
