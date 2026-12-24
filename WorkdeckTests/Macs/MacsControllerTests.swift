import AppKit
import Testing
@testable import Workdeck

/// The Macs seen from here: what is kept of them, their names, adding and removing (other Macs spec §4, §5).
@MainActor
@Suite(.hangGuard)
final class MacsControllerTests {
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
        var isStarted = false
        func start() { isStarted = true }
    }

    private final class Activities {
        var begun = 0
        var ended = 0
    }

    private final class Dates {
        var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    }

    private let clock = ManualClock()
    private let ssh = FakeSSH()
    private let folder = MacsFolder.made()
    private let network = Network()
    private let dates = Dates()
    private let activities = Activities()

    deinit { try? FileManager.default.removeItem(at: folder.url) }

    private func store() -> MacsStore { MacsStore(folder: folder, facts: Facts()) }

    /// Over the Macs in the folder.
    private func controller(_ macs: AddedMac...) throws -> MacsController {
        let store = store()
        try macs.forEach(store.save)
        return MacsController(store: store, folder: folder, facts: Facts(), ssh: ssh, resolver: SSHResolver(ssh: ssh, configuration: nil),
                              network: network, clock: clock, now: { [dates] in dates.now },
                              beginActivity: { [activities] in
                                  activities.begun += 1
                                  return { activities.ended += 1 }
                              })
    }

    private func waitFor(_ condition: () -> Bool) async -> Bool {
        var time = OwnTime(.seconds(10))
        while !condition() {
            guard time.isLeft() else { return false }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return true
    }

    /// Lets what should not happen happen.
    private func aMoment() async { try? await Task.sleep(for: .milliseconds(30)) }

    private func isConnected(_ macs: MacsController, _ id: MacID = .mini) -> Bool {
        macs.macs.contains { if $0.id == id, case .connected = $0.status { true } else { false } }
    }

    private var files: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.url.path)) ?? []).filter { !["id_ed25519", "identity.json", "macs.json"].contains($0) }
    }

    // MARK: While Workdeck runs

    @Test func nothingConnectsWithoutAMac() async throws {
        let macs = try controller()
        macs.start()
        #expect(network.isStarted)
        network.onChange?()
        macs.tryAll()
        macs.tryNow(.mini)
        #expect(await !macs.remove(.mini))
        #expect(ssh.runs.isEmpty)
        #expect(macs.macs.isEmpty)
        #expect(files.isEmpty)
        #expect(await clock.holds([]))
        macs.stop()
    }

    /// Workdeck ended during a check, or before a removal was done.
    @Test func filesOfOtherMacsGoAtTheStart() throws {
        let macs = try controller(.made())
        var folder = folder
        folder.salt = store().salt
        for id in [MacID.mini, .studio] {
            for url in [folder.configURL(id), folder.controlURL(id)] { try Data().write(to: url) }
        }
        macs.start()
        #expect(files.sorted() == [folder.controlURL(.mini), folder.configURL(.mini)].map(\.lastPathComponent).sorted())
        macs.stop()
    }

    @Test func helloUpdatesWhatIsKept() async throws {
        let key = SSHKeyPair().publicKey
        var hello = MacHello.made("Büro", chip: "M6", addresses: ["buero.local", "10.0.0.3"], hostKeys: [key])
        hello.version = "1.6.0"
        ssh.answers = ["mac-mini.local": .mac(hello)]
        var mac = AddedMac.made()
        mac.givenName = "Office"
        let macs = try controller(mac)
        macs.start()
        #expect(macs.macs == [SeenMac(id: .mini, name: "Office", fullName: "Mac mini", version: "1.5.0", status: .connecting, icon: .mini)])
        #expect(await waitFor { isConnected(macs) })
        #expect(macs.macs == [SeenMac(id: .mini, name: "Office", fullName: "Büro", version: "1.6.0", status: .connected(since: dates.now))])
        let kept = try #require(store().macs.first)
        #expect(kept.name == "Büro" && kept.chip == "M6" && kept.version == "1.6.0" && kept.givenName == "Office")
        #expect(kept.addresses.map(\.text) == ["mac-mini.local", "buero.local", "10.0.0.3"])
        #expect(kept.hostKeys == [key])
        #expect(kept.lastContact == dates.now)

        // The next connect goes by the new key. A Mac that gives none keeps those that are known.
        ssh.answers = ["mac-mini.local": .mac(.made("Büro"))]
        ssh.there?.end()
        #expect(await waitFor { !isConnected(macs) && !ssh.isRunning })
        macs.tryNow(.mini)
        #expect(await waitFor { isConnected(macs) })
        #expect(ssh.knownHosts == "\(MacID.mini.text) \(key.line)\n")
        #expect(store().macs.first?.hostKeys == [key])
        for url in [folder.knownHostsURL, folder.configURL(.mini)] {
            #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
        }
        macs.stop()
    }

    // MARK: Their chats

    @Test func itsChatsGoWithTheLink() async throws {
        ssh.answers = ["mac-mini.local": .mac(.made())]
        let macs = try controller(.made())
        var changes: [MacID] = []
        macs.others.onChange = { changes.append($0) }
        macs.start()
        #expect(await waitFor { isConnected(macs) })
        #expect(macs.others.macs.first?.state == nil && macs.others.sessions.isEmpty)
        await ssh.speak()
        ssh.there?.tell(MacStateLine(.made([.made("chat-1", title: "Fix the flash", tmuxSession: "chat-1"), .made("chat-2")])))
        #expect(await waitFor { macs.others.sessions.count == 2 })
        let id = "\(MacID.mini.text)/chat-1"
        #expect(macs.others.sessions.map(\.id) == [id, "\(MacID.mini.text)/chat-2"])
        #expect(macs.others.titles == [id: "Fix the flash"])
        #expect(macs.others.paneNames == [id: id])

        // Its new name changes nothing of them.
        changes = []
        macs.rename(.mini, to: "Office")
        #expect(macs.others.name(of: .mini) == "Office" && macs.others.fullName(of: .mini) == "Mac mini" && macs.others.sessions.count == 2)
        #expect(changes == [.mini])

        ssh.answers = [:]
        ssh.there?.end()
        #expect(await waitFor { !isConnected(macs) })
        #expect(macs.others.sessions.isEmpty && macs.others.titles.isEmpty && macs.others.paneNames.isEmpty)
        #expect(macs.others.macs.map(\.id) == [.mini])
        _ = await macs.remove(.mini)
        #expect(macs.others.macs.isEmpty)
        macs.stop()
    }

    @Test func anOlderWorkdeckReadsUpdateThere() async throws {
        ssh.answers = ["mac-mini.local": .mac(.made(versions: 1...1))]
        let macs = try controller(.made())
        macs.start()
        #expect(await waitFor { if case .offline(.updateThere, _) = macs.macs.first?.status { true } else { false } })
        #expect(try MacsText.state(#require(macs.macs.first).status, now: dates.now) == "update Workdeck there")
        macs.stop()
    }

    @Test func offlineKeepsTheTimeOfTheLastContact() async throws {
        ssh.answers = ["mac-mini.local": .mac(.made())]
        let macs = try controller(.made())
        macs.start()
        #expect(await waitFor { isConnected(macs) })
        dates.now += 600
        let last = dates.now
        await ssh.speak()
        ssh.there?.end()
        ssh.answers = [:]
        #expect(await waitFor { macs.macs.first?.status == .offline(.noAnswer, since: last) })
        macs.stop()

        dates.now += 24 * 3600
        let later = try controller()
        later.start()
        #expect(await waitFor { later.macs.first?.status == .offline(.noAnswer, since: last) })
        later.stop()
    }

    @Test func appNapIsHeldOffWhileAMacIsConnected() async throws {
        ssh.answers = ["mac-mini.local": .mac(.made()), "10.0.0.9": .mac(.made("Studio", id: .studio, addresses: ["10.0.0.9"]))]
        let macs = try controller(.made(), .made("Studio", id: .studio, addresses: ["10.0.0.9"]))
        macs.start()
        #expect(activities.begun == 0)
        #expect(await waitFor { isConnected(macs) && isConnected(macs, .studio) })
        #expect(activities.begun == 1)
        #expect(await macs.remove(.studio))
        #expect(activities.ended == 0)
        #expect(await macs.remove(.mini))
        #expect(activities.ended == 1)

        try macs.add(.made())
        #expect(await waitFor { isConnected(macs) })
        #expect(activities.begun == 2)
        // It ends by itself.
        ssh.answers = [:]
        ssh.end(255)
        #expect(await waitFor { !isConnected(macs) })
        #expect(activities.ended == 2)
        ssh.answers = ["mac-mini.local": .mac(.made())]
        macs.tryNow(.mini)
        #expect(await waitFor { isConnected(macs) })
        macs.stop()
        #expect(activities.begun == 3 && activities.ended == 3)
    }

    /// A quit that waited would hold up a log out.
    @Test func quittingEndsEverySSHAndWaitsForNothing() async throws {
        ssh.answers = ["mac-mini.local": .mac(.made()), "10.0.0.9": .nothing]
        let macs = try controller(.made(), .made("Studio", id: .studio, addresses: ["10.0.0.9"]))
        macs.start()
        #expect(await waitFor { isConnected(macs) && ssh.tried.count == 2 })
        dates.now += 600
        await ssh.speak()
        macs.stop()
        #expect(!ssh.isRunning)
        #expect(store().macs.map(\.lastContact) == [dates.now, nil])
        #expect(await clock.holds([]))
        #expect(ssh.tried.count == 2)
    }

    @Test func wakingIsToldAtOnce() {
        let workspace = NotificationCenter()
        let changes = SystemNetworkChanges(workspace: workspace, clock: clock)
        var told = 0
        changes.onChange = { told += 1 }
        changes.start()
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(told == 1)
    }

    @Test func aNetworkChangeWaitsForASecondOfQuiet() async {
        let changes = SystemNetworkChanges(workspace: NotificationCenter(), clock: clock)
        var told = 0
        changes.onChange = { told += 1 }
        changes.networkChanged()
        #expect(await clock.holds([.seconds(1)]))
        clock.advance(by: .milliseconds(900))
        changes.networkChanged()
        #expect(await clock.holds([.seconds(1)]))
        clock.advance(by: .milliseconds(900))
        #expect(await clock.holds([.milliseconds(100)]))
        #expect(told == 0)
        clock.advance(by: .milliseconds(100))
        #expect(await waitFor { told == 1 })
    }

    @Test func aNetworkChangeTriesThoseThatDoNotAnswer() async throws {
        ssh.answers = ["mac-mini.local": .mac(.made()), "10.0.0.9": .refusedKey]
        let macs = try controller(.made(), .made("Studio", id: .studio, addresses: ["10.0.0.9"]), .made("Lab", id: MacID("11111111-2222-4333-8444-555555555555")!, addresses: ["10.0.0.5"]))
        macs.start()
        #expect(await waitFor { isConnected(macs) && macs.macs[1].status == .offline(.removedThere, since: nil) && macs.macs[2].status == .offline(.noAnswer, since: nil) })
        #expect(await clock.holds([.seconds(1), .seconds(10), .seconds(30)]))
        network.onChange?()
        #expect(await waitFor { ssh.tried.count == 4 })
        #expect(ssh.tried.last == "10.0.0.5 link")
        macs.stop()
    }

    // MARK: Names

    /// The short ones by a number, their own by the chip.
    @Test func theIconFollowsTheNameUntilOneIsPicked() throws {
        let macs = try controller(.made(), .made("Attic", id: .studio))
        macs.start()
        #expect(macs.macs.map(\.icon) == [.mini, .display] && macs.others.macs.map(\.names.icon) == [.mini, .display])
        macs.setIcon(.studio, to: .macBook)
        #expect(macs.macs.map(\.icon) == [.mini, .macBook] && macs.others.macs.map(\.names.icon) == [.mini, .macBook])
        #expect(store().macs.map(\.givenIcon) == [nil, "macBook"])
        macs.setIcon(.studio, to: .display)
        #expect(store().macs.map(\.givenIcon) == [nil, nil], "the suggested one is not kept")
        macs.stop()
        // One of a newer version costs only itself.
        var newer = AddedMac.made()
        newer.givenIcon = "cube"
        let later = try controller(newer)
        later.start()
        #expect(later.macs.first { $0.id == .mini }?.icon == .mini)
        later.stop()
    }

    @Test(arguments: [
        ("Mac mini — sam.rivers", MacIcon.mini), ("Sam’s\u{00A0}Mac\u{00A0}Studio", .studio), ("sam-macbookpro", .macBook), ("MacBook Air", .macBook),
        ("Attic", .display), ("Minion", .display), ("", .display),
    ]) func anIconIsSuggested(name: String, icon: MacIcon) { #expect(MacIcon.suggested(name) == icon) }

    @Test func twoOfOneNameAreToldApart() throws {
        var other = AddedMac.made(id: .studio)
        other.chip = "M4"
        let macs = try controller(.made(), other)
        macs.start()
        #expect(macs.macs.map(\.name) == ["mini", "mini 2"])
        #expect(macs.macs.map(\.fullName) == ["Mac mini (M5 Pro)", "Mac mini (M4)"])
        #expect(macs.others.macs.map(\.fullName) == macs.macs.map(\.fullName))
        macs.rename(.studio, to: "  Office \n")
        #expect(macs.macs.map(\.name) == ["mini", "Office"])
        #expect(macs.macs.map(\.fullName) == ["Mac mini (M5 Pro)", "Mac mini (M4)"])
        #expect(store().macs.map(\.givenName) == [nil, "Office"])
        macs.rename(.mini, to: "Office")
        #expect(macs.macs.map(\.name) == ["Office", "Office 2"])
        #expect(store().macs.map(\.givenName) == ["Office", "Office"], "the number is only shown")
        macs.rename(.mini, to: " ")
        macs.rename(.studio, to: String(repeating: "ü", count: 70))
        #expect(macs.macs.map(\.name) == ["mini", String(repeating: "ü", count: 12)])
        #expect(store().macs.map(\.givenName) == [nil, String(repeating: "ü", count: 12)])
        macs.stop()
    }

    /// Every name it stands under shows something.
    @Test(arguments: ["\u{2800}", "\u{200D}\u{200D}", " \u{2800}"]) func aNameNothingOfWhichShowsIsNone(name: String) throws {
        let macs = try controller(.made(name))
        macs.start()
        #expect(macs.macs.map(\.name) == ["Mac"] && macs.macs.map(\.fullName) == ["Another Mac"])
        macs.stop()
    }

    /// Added before there were short names.
    @Test func aMacAddedBeforeHasItsSuggestionAtOnce() throws {
        var long = AddedMac.made("Studio", id: .studio)
        long.givenName = "The one in the office"
        let macs = try controller(.made("Mac mini — sam.rivers"), long, .made("  ", id: MacID("11111111-52d4-4c1a-9f6e-2a8d7b1c4e50")!))
        macs.start()
        #expect(macs.macs.map(\.name) == ["mini", "The one in t", "Mac"])
        #expect(macs.macs.map(\.fullName) == ["Mac mini — sam.rivers", "Studio", "Another Mac"])
        #expect(store().macs.map(\.givenName) == [nil, "The one in the office", nil])
        macs.stop()
    }

    // MARK: Adding and removing

    @Test func aCheckIsOneRoundWithoutARow() async throws {
        ssh.answers = ["10.0.0.2": .mac(.made())]
        let macs = try controller()
        macs.start()
        #expect(await macs.check(.made()) == .made())
        #expect(ssh.runs == ["mac-mini.local link", "10.0.0.2 link", "exit"])
        #expect(ssh.knownHosts.hasPrefix(MacID.mini.text))
        ssh.answers = ["10.0.0.2": .refusedKey]
        #expect(await macs.check(.made()) == nil)
        #expect(ssh.tried.count == 4)
        #expect(await clock.holds([]))
        #expect(macs.macs.isEmpty)
        #expect(files.isEmpty)
        #expect(store().macs.isEmpty)
    }

    /// The card was closed.
    @Test func aCancelledCheckEndsItsSSH() async throws {
        ssh.answers = ["mac-mini.local": .nothing, "10.0.0.2": .mac(.made())]
        let macs = try controller()
        let check = Task { await macs.check(.made()) }
        #expect(await waitFor { ssh.isRunning })
        check.cancel()
        #expect(await check.value == nil)
        #expect(!ssh.isRunning)
        #expect(ssh.tried == ["mac-mini.local link"])
        #expect(files.isEmpty)
    }

    @Test func aCheckedMacGoesOnAsBefore() async throws {
        let macs = try controller(.made(addresses: ["10.0.0.2"]))
        macs.start()
        #expect(await clock.holds([.seconds(1)]))
        #expect(await macs.check(.made(addresses: ["10.0.0.7"])) == nil)
        #expect(await waitFor { ssh.tried == ["10.0.0.2 link", "10.0.0.7 link", "10.0.0.2 link"] })
        #expect(await clock.holds([.seconds(1)]))

        // One that waited for Try Now still does.
        ssh.answers = ["10.0.0.2": .refusedKey]
        clock.advance(by: .seconds(1))
        #expect(await waitFor { macs.macs.first?.status == .offline(.removedThere, since: nil) })
        #expect(await macs.check(.made(addresses: ["10.0.0.7"])) == nil)
        await aMoment()
        #expect(await clock.holds([]))
        #expect(ssh.tried.count == 5)
        macs.tryNow(.mini)
        #expect(await waitFor { ssh.tried.count == 6 })
        macs.stop()
    }

    @Test func quittingDuringACheckStartsNothing() async throws {
        ssh.answers = ["10.0.0.7": .nothing]
        let macs = try controller(.made(addresses: ["10.0.0.2"]))
        macs.start()
        #expect(await clock.holds([.seconds(1)]))
        let check = Task { await macs.check(.made(addresses: ["10.0.0.7"])) }
        #expect(await clock.holds([.seconds(20)]))
        macs.stop()
        #expect(await check.value == nil)
        await aMoment()
        #expect(await clock.holds([]))
        #expect(ssh.tried.count == 2)
        #expect(!ssh.isRunning)
    }

    @Test func aMacAddedAgainTakesItsOldPlace() async throws {
        ssh.answers = ["mac-mini.local": .refusedKey]
        var old = AddedMac.made()
        old.givenName = "Office"
        let macs = try controller(old, .made("Studio", id: .studio, addresses: ["10.0.0.9"]))
        macs.start()
        #expect(await waitFor { macs.macs.first?.status == .offline(.removedThere, since: nil) })

        ssh.answers = ["10.0.0.7": .mac(.made(addresses: ["10.0.0.7"]))]
        let new = AddedMac.made(addresses: ["10.0.0.7"])
        #expect(await macs.check(new) != nil)
        // The other one's keys stay known meanwhile.
        #expect(ssh.knownHosts.contains(MacID.studio.text))
        #expect(macs.macs.map(\.name) == ["Office", "Studio"])
        try macs.add(new)
        #expect(await waitFor { isConnected(macs) })
        #expect(macs.macs.map(\.name) == ["Office", "Studio"])
        #expect(store().macs.map(\.addresses.first?.text) == ["10.0.0.7", "10.0.0.9"])
        macs.stop()
    }

    @Test func anAddedMacConnects() async throws {
        ssh.answers = ["mac-mini.local": .mac(.made())]
        let macs = try controller()
        macs.start()
        try macs.add(.made())
        #expect(macs.macs == [SeenMac(id: .mini, name: "mini", fullName: "Mac mini", version: "1.5.0", status: .connecting, icon: .mini)])
        #expect(await waitFor { isConnected(macs) })
        #expect(store().macs.count == 1)
        macs.stop()
    }

    @Test(arguments: ["done", "failed", "silent", "offline"]) func removeAsksForForgetAndGoesEitherWay(there: String) async throws {
        let (held, release) = AsyncStream.makeStream(of: Void.self)
        defer { release.finish() }
        var asked: [LinkRequest] = []
        ssh.onAsk = { request in
            asked.append(request)
            if there == "silent" { for await _ in held {} }
            return there == "failed" ? .failed("Not now") : .done
        }
        if there != "offline" { ssh.answers = ["mac-mini.local": .mac(.made())] }
        let macs = try controller(.made(), .made("Studio", id: .studio, addresses: ["10.0.0.9"]))
        macs.start()
        #expect(await waitFor { macs.macs.allSatisfy { $0.status != .connecting } })
        async let isForgotten = macs.remove(.mini)
        if there == "silent" {
            #expect(await waitFor { clock.left.contains(.seconds(5)) })
            #expect(macs.macs.count == 2)
            // The other Mac's pause is over too, by the way.
            clock.advance(by: .seconds(5))
        }
        #expect(await isForgotten == (there == "done"))
        #expect(asked == (there == "offline" ? [] : [.forget]))
        #expect(macs.macs.map(\.id) == [.studio])
        #expect(store().macs.map(\.id) == [.studio])
        #expect(!files.contains(folder.configURL(.mini).lastPathComponent))
        #expect(try !String(contentsOf: folder.knownHostsURL, encoding: .utf8).contains(MacID.mini.text))
        #expect(await !macs.remove(.mini))
        #expect(await macs.remove(.studio) == false)
        #expect(files.isEmpty)
        #expect(await clock.holds([]))
    }

    /// Its `ssh` takes its time to end.
    @Test func tryNowDuringARemovalChangesNothing() async throws {
        let macs = try controller(.made(addresses: ["10.0.0.2"]))
        macs.start()
        #expect(await clock.holds([.seconds(1)]))
        ssh.answers = ["10.0.0.2": .nothing]
        ssh.ignoresTerminate = true
        clock.advance(by: .seconds(1))
        #expect(await clock.holds([.seconds(20)]))
        async let isForgotten = macs.remove(.mini)
        #expect(await clock.holds([MacConnection.patience]))
        macs.tryNow(.mini)
        #expect(macs.macs.first?.status == .offline(.noAnswer, since: nil))
        for _ in 0..<3 {
            #expect(await clock.holds([MacConnection.patience]))
            clock.advance(by: MacConnection.patience)
        }
        #expect(await !isForgotten)
        await aMoment()
        #expect(await clock.holds([]))
        #expect(ssh.tried.count == 2 && !ssh.isRunning)
        #expect(files.isEmpty && macs.macs.isEmpty)
    }

    // MARK: Two at once

    /// Both would have the same files.
    @Test(arguments: [true, false]) func addedDuringACheckItConnectsAfterIt(isKnown: Bool) async throws {
        ssh.answers = ["10.0.0.7": .nothing]
        let macs = try isKnown ? controller(.made(addresses: ["10.0.0.2"])) : controller()
        macs.start()
        #expect(await clock.holds(isKnown ? [.seconds(1)] : []))
        let new = AddedMac.made(addresses: ["10.0.0.7"])
        let check = Task { await macs.check(new) }
        #expect(await clock.holds([.seconds(20)]))
        let tried = ssh.tried.count
        try macs.add(new)
        #expect(macs.macs.map(\.status) == [.connecting])
        await aMoment()
        #expect(ssh.tried.count == tried)
        ssh.answers = ["10.0.0.7": .mac(.made(addresses: ["10.0.0.7"]))]
        check.cancel()
        #expect(await check.value == nil)
        #expect(await waitFor { isConnected(macs) })
        #expect(ssh.tried.count == tried + 1)
        macs.stop()
    }

    @Test func aCheckedMacIsNotShownAsConnected() async throws {
        ssh.answers = ["10.0.0.2": .mac(.made(addresses: ["10.0.0.2"])), "10.0.0.7": .nothing]
        let macs = try controller(.made(addresses: ["10.0.0.2"]))
        macs.start()
        #expect(await waitFor { isConnected(macs) })
        let check = Task { await macs.check(.made(addresses: ["10.0.0.7"])) }
        #expect(await clock.holds([.seconds(20)]))
        #expect(macs.macs.first?.status == .connecting)
        #expect(activities.ended == 1)
        check.cancel()
        _ = await check.value
        #expect(await waitFor { isConnected(macs) })
        macs.stop()
    }

    @Test(arguments: [true, false]) func addedDuringItsRemovalItStays(isChecked: Bool) async throws {
        let (held, release) = AsyncStream.makeStream(of: Void.self)
        defer { release.finish() }
        ssh.onAsk = { _ in
            for await _ in held {}
            return .done
        }
        ssh.answers = ["10.0.0.2": .mac(.made(addresses: ["10.0.0.2"])), "10.0.0.7": .mac(.made(addresses: ["10.0.0.7"]))]
        let macs = try controller(.made(addresses: ["10.0.0.2"]))
        macs.start()
        #expect(await waitFor { isConnected(macs) })
        let removal = Task { await macs.remove(.mini) }
        #expect(await waitFor { clock.left.contains(MacsController.forgetLimit) })
        let new = AddedMac.made(addresses: ["10.0.0.7"])
        if isChecked {
            #expect(try await macs.addOnceLinked(new))
        } else {
            try macs.add(new)
            await aMoment()
            #expect(ssh.tried.count == 1)
            clock.advance(by: MacsController.forgetLimit)
        }
        #expect(await !removal.value)
        #expect(await waitFor { isConnected(macs) && ssh.tried.last == "10.0.0.7 link" })
        #expect(macs.macs.count == 1)
        #expect(store().macs.map(\.addresses.first?.text) == ["10.0.0.7"])
        #expect(files.contains(folder.configURL(.mini).lastPathComponent))
        macs.stop()
    }

    // MARK: A new way to a Mac in the list

    private let outside = "mini.example.com:2222"

    /// Offline, and known by a name that only the user has.
    private func away() async throws -> MacsController {
        let macs = try controller(.made(addresses: ["10.0.0.2", outside], configHost: "mini", addedAddress: outside))
        macs.start()
        #expect(await waitFor { macs.macs.first?.status == .offline(.noAnswer, since: nil) })
        return macs
    }

    @Test(arguments: [true, false]) func aNewAddressLeavesTheOneFromOutside(isNamed: Bool) async throws {
        let macs = try await away()
        ssh.answers = ["10.0.0.7": .mac(.made(addresses: isNamed ? ["10.0.0.7"] : ["mac-mini.local"]))]
        #expect(macs.tryNow(at: .made(addresses: ["10.0.0.7"], addedAddress: "10.0.0.7")))
        #expect(await waitFor { isConnected(macs) })
        let kept = try #require(store().macs.first)
        #expect(kept.addresses.map(\.text) == (isNamed ? ["10.0.0.7", outside] : ["10.0.0.7", "mac-mini.local"]))
        #expect(kept.addedAddress?.text == (isNamed ? outside : "10.0.0.7"))
        #expect(kept.configHost == "mini")
        macs.stop()
    }

    @Test func aNewHostIsKeptOnceItWorked() async throws {
        let macs = try await away()
        ssh.routes["studio"] = "hostname 10.0.0.8\nport 22\nuser sam\nproxyjump gate\n"
        ssh.answers = ["10.0.0.8": .mac(.made(addresses: ["10.0.0.2"]))]
        #expect(macs.tryNow(at: .made(configHost: "studio")))
        #expect(await waitFor { isConnected(macs) })
        #expect(store().macs.first?.configHost == "studio")
        #expect(store().macs.first?.addresses.map(\.text) == ["10.0.0.2", outside])
        macs.stop()
    }

    /// Any server can say that it is this Mac.
    @Test(arguments: [("10.0.0.7", nil), (nil, "studio")] as [(String?, String?)])
    func aNewWayThatDoesNotWorkChangesNothing(address: String?, host: String?) async throws {
        let macs = try await away(), kept = store().macs, tried = ssh.tried.count
        ssh.routes["studio"] = "hostname 10.0.0.7\nport 22\nuser sam\nproxyjump gate\n"
        ssh.answers = ["10.0.0.7": .otherKey]
        #expect(macs.tryNow(at: .made(addresses: ["10.0.0.7"], configHost: host, addedAddress: address)))
        #expect(await waitFor { macs.macs.first?.status == .offline(.otherMac, since: nil) })
        #expect(ssh.tried[tried] == "10.0.0.7 link start")
        #expect(store().macs == kept)
        // It is no way to this Mac, so the row does not go on speaking of it.
        ssh.answers = ["10.0.0.2": .mac(.made(addresses: ["10.0.0.2"]))]
        let count = ssh.tried.count
        macs.tryNow(.mini)
        #expect(await waitFor { isConnected(macs) })
        #expect(ssh.tried.count == count + 1)
        #expect(store().macs.first?.addedAddress?.text == outside && store().macs.first?.configHost == "mini")
        macs.stop()
    }

    /// Removed there and added again at home.
    @Test(arguments: [true, false]) func addedAnewItKeepsTheWayFromOutside(isNamed: Bool) async throws {
        let macs = try await away()
        ssh.answers = ["10.0.0.7": .mac(.made(addresses: isNamed ? ["10.0.0.7"] : ["mac-mini.local"]))]
        #expect(try await macs.addOnceLinked(.made(addresses: ["10.0.0.7"], addedAddress: "10.0.0.7")))
        #expect(await waitFor { isConnected(macs) })
        let kept = try #require(store().macs.first)
        #expect(kept.addedAddress?.text == (isNamed ? outside : "10.0.0.7"))
        #expect(kept.addresses.map(\.text) == (isNamed ? ["10.0.0.7", outside] : ["10.0.0.7", "mac-mini.local"]))
        #expect(kept.configHost == "mini")
        macs.stop()
    }

    /// `ssh -G` prints a name in lowercase, a Mac says its own as it was given.
    @Test(arguments: [true, false]) func aNameIsTheSameInCapitals(isAdded: Bool) async throws {
        let macs = try await away()
        ssh.answers = ["mac-mini.local": .mac(.made(addresses: ["Mac-mini.local"]))]
        let login = AddedMac.made(addresses: ["mac-mini.local"], addedAddress: "mac-mini.local")
        let isDone = if isAdded { try await macs.addOnceLinked(login) } else { macs.tryNow(at: login) }
        #expect(isDone)
        #expect(await waitFor { isConnected(macs) })
        let kept = try #require(store().macs.first)
        #expect(kept.addresses.map { $0.text.lowercased() } == ["mac-mini.local", outside])
        #expect(kept.addedAddress?.text == outside)
        macs.stop()
    }

    /// Signed in while a round of its own was on the way, which then found the Mac at an address from before.
    @Test func aNewWayWaitsForItsTurn() async throws {
        let macs = try await away()
        ssh.answers = ["10.0.0.2": .mac(.made(addresses: ["10.0.0.2"]))]
        #expect(macs.tryNow(at: .made(addresses: ["10.0.0.7"], addedAddress: "10.0.0.7")))
        #expect(await waitFor { isConnected(macs) })
        #expect(store().macs.first?.addresses.map(\.text) == ["10.0.0.2", outside])
        ssh.answers = ["10.0.0.7": .mac(.made(addresses: ["10.0.0.2"]))]
        ssh.end(255)
        #expect(await waitFor { if case .offline = macs.macs.first?.status { true } else { false } })
        macs.tryNow(.mini)
        #expect(await waitFor { store().macs.first?.addresses.first?.text == "10.0.0.7" })
        macs.stop()
    }

    /// Its row is there until the check's `ssh` has ended.
    @Test func whatIsDoneToTheOldRowDoesNotUndoTheAdding() async throws {
        ssh.answers = ["10.0.0.2": .refusedKey]
        let macs = try controller(.made(addresses: ["10.0.0.2"]))
        macs.start()
        #expect(await waitFor { macs.macs.first?.status == .offline(.removedThere, since: nil) })
        ssh.answers = ["10.0.0.7": .mac(.made(addresses: ["10.0.0.7"]))]
        ssh.staysOpen = true
        let adding = Task { try await macs.addOnceLinked(.made(addresses: ["10.0.0.7"])) }
        #expect(await clock.holds([MacConnection.patience]))
        macs.rename(.mini, to: "Office")
        #expect(store().macs.map(\.addresses.first?.text) == ["10.0.0.7"])
        clock.advance(by: MacConnection.patience)
        #expect(try await adding.value)
        #expect(store().macs.map(\.givenName) == ["Office"])
        macs.stop()
    }

    // MARK: Texts

    @Test func statesReadAsWritten() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 21)))
        for (status, text) in [
            (MacStatus.connecting, "connecting…"),
            (.connected(since: now), "connected"),
            (.offline(.noAnswer, since: now - 3 * 3600 + 240), "offline · 18:04"),
            (.offline(.noAnswer, since: now - 24 * 3600), "offline · Dec 22"),
            (.offline(.noAnswer, since: nil), "offline"),
            (.offline(.removedThere, since: now), "removed there"),
            (.offline(.notRunning, since: now), "Workdeck isn't running there"),
            (.offline(.nobodyLoggedIn, since: now), "no one is logged in there"),
            (.offline(.otherMac, since: now), "Another Mac answers at its address. Nothing was sent."),
            (.offline(.newInstallation, since: now), "Workdeck was set up anew there. Remove this Mac, then add it again."),
            (.offline(.updateThere, since: now), "update Workdeck there"),
            (.offline(.updateHere, since: now), "update Workdeck here"),
        ] {
            #expect(MacsText.state(status, now: now, calendar: calendar) == text)
        }
    }
}
