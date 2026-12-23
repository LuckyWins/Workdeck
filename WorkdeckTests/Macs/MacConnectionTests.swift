import Foundation
import Testing
@testable import Workdeck

/// The link to one Mac: the ways there, what a round came to, and when the next one follows (other Macs spec §4).
@MainActor
@Suite(.timeLimit(.minutes(1)))
final class MacConnectionTests {
    private final class Told {
        var statuses: [MacStatus] = []
        var hellos: [MacHello] = []
        var date = Date(timeIntervalSinceReferenceDate: 800_000_000)
    }

    private let clock = ManualClock()
    private let ssh = FakeSSH()
    private let folder = MacsFolder.made()
    private let told = Told()
    private weak var made: MacConnection?

    deinit { try? FileManager.default.removeItem(at: folder.url) }

    private func connection(_ mac: AddedMac = .made()) -> MacConnection {
        let connection = MacConnection(
            mac: mac, folder: folder, ssh: ssh, resolver: SSHResolver(ssh: ssh, configuration: nil), clock: clock, now: { [told] in told.date },
            hello: { .made("MacBook Pro", id: .studio) }, writeKnownHosts: { [folder] in try Data().write(to: folder.knownHostsURL) })
        made = connection
        connection.onChange = { [told] status, hello in
            told.statuses.append(status)
            if let hello { told.hellos.append(hello) }
        }
        return connection
    }

    private func waitFor(_ condition: () -> Bool) async -> Bool {
        var time = OwnTime(.seconds(10))
        while !condition() {
            guard time.isLeft() else { return false }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return true
    }

    /// After this many tries nothing runs, and the next comes after `pause`; without one, never by itself.
    private func rests(_ pause: Duration?, tried: Int) async -> Bool {
        // Before the clock is asked: closing an `ssh` waits on it too.
        let isOver = await waitFor {
            ssh.tried.count == tried && !ssh.isRunning && (pause == nil ? made?.isRunning != true : made?.pause != nil)
        }
        return await clock.holds(pause.map { [$0] } ?? []) && isOver
    }

    /// Linked, with the link's two timers set.
    private func links(_ connection: MacConnection) async -> Bool {
        guard await waitFor({ connection.status == .connected(since: told.date) }) else { return false }
        return await clock.holds([.seconds(10), .seconds(30)])
    }

    /// Lets what should not happen happen.
    private func aMoment() async { try? await Task.sleep(for: .milliseconds(30)) }

    // MARK: The ways there

    @Test func theLastAddressThatWorkedIsFirst() async {
        ssh.answers = ["10.0.0.2": .mac(.made(addresses: ["mac-mini.local", "10.0.0.2", "10.8.0.2", "not an address"]))]
        let connection = connection()
        connection.start()
        #expect(await links(connection))
        #expect(ssh.tried == ["mac-mini.local link", "10.0.0.2 link"])
        #expect(connection.mac.addresses.map(\.text) == ["10.0.0.2", "mac-mini.local", "10.8.0.2"])
        #expect(told.statuses == [.connected(since: told.date)])

        ssh.answers = ["10.8.0.2": .mac(.made(addresses: ["mac-mini.local"]))]
        ssh.there?.end()
        #expect(await rests(.seconds(1), tried: 2))
        clock.advance(by: .seconds(1))
        #expect(await links(connection))
        #expect(ssh.tried.suffix(3) == ["10.0.0.2 link", "mac-mini.local link", "10.8.0.2 link"])
        // It stays, though the Mac there does not name it.
        #expect(connection.mac.addresses.map(\.text) == ["10.8.0.2", "mac-mini.local"])
        await connection.stop()
    }

    /// One that only the user knows, as a name for the way in from outside: after a link at home it is still tried elsewhere.
    @Test func theAddressItWasAddedAtStays() async {
        let hello = MacHello.made(addresses: ["mac-mini.local", "10.0.0.2"])
        ssh.answers = ["mini.example.com:2222": .mac(hello)]
        let connection = connection(.made(addresses: ["mini.example.com:2222"], addedAddress: "mini.example.com:2222"))
        connection.start()
        #expect(await links(connection))
        for (pause, away, addresses) in [
            (1, "mac-mini.local", ["mac-mini.local", "10.0.0.2", "mini.example.com:2222"]),
            (2, "mini.example.com:2222", ["mini.example.com:2222", "mac-mini.local", "10.0.0.2"]),
        ] {
            let tried = ssh.tried.count
            ssh.answers = [away: .mac(hello)]
            ssh.there?.end()
            #expect(await rests(.seconds(pause), tried: tried))
            clock.advance(by: .seconds(pause))
            #expect(await links(connection))
            #expect(connection.mac.addresses.map(\.text) == addresses)
        }
        await connection.stop()
    }

    @Test func aConfigHostIsAskedAgainEachTimeAndGoesFirst() async {
        ssh.routes = ["mini": "hostname studio.example.com\nport 2222\nuser sam\nproxyjump gate.example.com\n"]
        let connection = connection(.made(addresses: ["10.0.0.2"], configHost: "mini"))
        connection.start()
        #expect(await rests(.seconds(1), tried: 2))
        #expect(ssh.tried == ["studio.example.com:2222 link", "10.0.0.2 link"])
        // Only a way of the user's own needs what they have in their environment.
        #expect(ssh.environments.map { $0["PATH"]!.contains("/opt/homebrew/bin") } == [true, false])

        // One that says the same as an address is one way; one `ssh` cannot tell of is passed over.
        for route in ["hostname 10.0.0.2\nport 22\nuser sam\n", nil] {
            ssh.routes["mini"] = route
            let count = ssh.tried.count
            connection.tryAgain()
            #expect(await rests(.seconds(1), tried: count + 1))
            #expect(ssh.tried.last == "10.0.0.2 link")
        }
        #expect(ssh.runs.count { $0 == "route mini" } == 3)
        await connection.stop()
    }

    /// Of a Mac reached that way no address has worked: the old one may be another Mac's by now.
    @Test(arguments: [
        ("hostname studio.example.com\nport 2222\n", ["10.0.0.9"], ["10.0.0.9"]), ("hostname studio.example.com\nport 2222\n", [], ["10.0.0.2"]),
        ("hostname 10.0.0.2\nport 22\n", ["10.0.0.9"], ["10.0.0.2", "10.0.0.9"]),
    ])
    func overAConfigHostTheAddressesAreTheMacs(route: String, names: [String], kept: [String]) async {
        ssh.routes = ["mini": route + "user sam\n"]
        ssh.answers = ["studio.example.com:2222": .mac(.made(addresses: names)), "10.0.0.2": .mac(.made(addresses: names))]
        let connection = connection(.made(addresses: ["10.0.0.2", "10.0.0.3"], configHost: "mini"))
        connection.start()
        #expect(await links(connection))
        #expect(connection.mac.addresses.map(\.text) == kept)
        await connection.stop()
    }

    @Test(arguments: [FakeSSH.Answer.otherKey, .mac(.made("Studio", id: .studio))])
    func anotherMacAtAnAddressIsPassedOver(answer: FakeSSH.Answer) async {
        ssh.answers = ["mac-mini.local": answer, "10.0.0.2": .mac(.made())]
        let connection = connection()
        connection.start()
        #expect(await links(connection))
        #expect(ssh.tried == ["mac-mini.local link", "10.0.0.2 link"])
        #expect(told.statuses == [.connected(since: told.date)])
        #expect(told.hellos == [.made()])
        await connection.stop()
    }

    /// Its key is right, so it is the Mac, but it will never have the old ID again.
    @Test func anInstallationMadeAnewIsNotTriedForever() async {
        ssh.answers = ["mac-mini.local": .otherKey, "10.0.0.2": .mac(.made(id: .studio))]
        let connection = connection()
        connection.start()
        #expect(await rests(nil, tried: 2))
        #expect(told.statuses == [.offline(.newInstallation, since: nil)])
        connection.tryNow()
        #expect(await rests(nil, tried: 4))
        await connection.stop()
    }

    @Test func withoutACommonVersionTheRowHasTheNewOne() async {
        var hello = MacHello.made(versions: 2...3)
        hello.version = "3.0.0"
        ssh.answers = ["10.0.0.2": .mac(hello)]
        let connection = connection(.made(addresses: ["10.0.0.2"]))
        var shown: [String] = []
        connection.onChange = { [unowned connection] _, _ in shown.append(connection.mac.version) }
        connection.start()
        #expect(await rests(.seconds(1), tried: 1))
        #expect(shown.last == "3.0.0")
        // Updated again, it still is too new.
        hello.version = "3.1.0"
        ssh.answers = ["10.0.0.2": .mac(hello)]
        clock.advance(by: .seconds(1))
        #expect(await rests(.seconds(2), tried: 2))
        #expect(shown.last == "3.1.0")
        await connection.stop()
    }

    @Test(arguments: [["mac-mini.local": FakeSSH.Answer.otherKey], ["10.0.0.2": .otherKey]])
    func onlyAnotherMacAnswersIsSaid(answers: [String: FakeSSH.Answer]) async {
        ssh.answers = answers
        let connection = connection()
        connection.start()
        #expect(await rests(.seconds(1), tried: 2))
        #expect(told.statuses == [.offline(.otherMac, since: nil)])
        await connection.stop()
    }

    /// Its other addresses would say the same, each refusal held against this Mac.
    @Test(arguments: [(FakeSSH.Answer.refusal(.notRunning), MacOffline.notRunning), (.refusedKey, .removedThere)])
    func aMacThatHasAnsweredIsNotAskedElsewhere(answer: FakeSSH.Answer, says: MacOffline) async {
        ssh.answers = ["mac-mini.local": .otherKey, "10.0.0.2": answer, "10.8.0.2": answer]
        let connection = connection(.made(addresses: ["mac-mini.local", "10.0.0.2", "10.8.0.2"]))
        connection.start()
        #expect(await rests(says == .removedThere ? nil : .seconds(1), tried: 2))
        #expect(told.statuses == [.offline(says, since: nil)])
        await connection.stop()
    }

    /// The user of the config's entry may be another one there: that refusal says nothing of the Mac's own.
    @Test func aRefusalForAnotherUserIsNotTheLastWord() async {
        ssh.routes = ["mini": "hostname 10.0.0.2\nport 2222\nuser lee\n"]
        ssh.answers = ["10.0.0.2:2222": .refusedKey, "10.0.0.2": .mac(.made())]
        let connection = connection(.made(addresses: ["10.0.0.2"], configHost: "mini"))
        connection.start()
        #expect(await links(connection))
        #expect(ssh.tried == ["10.0.0.2:2222 link", "10.0.0.2 link"])
        await connection.stop()
    }

    // MARK: Why there is none

    /// What the app there says, and what is made of the rest.
    @Test(arguments: [
        (FakeSSH.Answer.refusal(.notRunning), MacOffline.notRunning), (.refusal(.nobodyLoggedIn), .nobodyLoggedIn),
        (.refusal(.tooMany), .noAnswer), (.refusal(.failed), .noAnswer), (.refusal(.notInstalled), .noAnswer),
        (.mac(.made(versions: 2...3)), .updateHere), (.mac(.made(versions: 0...0)), .updateThere),
        (.ends(255), .noAnswer),
        // Its disk is still locked, so it takes no key yet.
        (.ends(255, errors: "sam@10.0.0.2: Permission denied (password,keyboard-interactive).\r\n"), .noAnswer),
        // Workdeck is away there, as in the moment of an update.
        (.ends(127, errors: "zsh:1: no such file or directory: /Applications/Workdeck.app\n"), .notRunning), (.ends(126), .notRunning),
        // Workdeck there quit in that moment: it is back by itself.
        (.ends(0, output: "\nWORKDECK-LINK "), .noAnswer), (.ends(1, output: "Welcome\nWORKDECK-LINK {\"type\""), .noAnswer),
    ])
    func whyThereIsNoLink(answer: FakeSSH.Answer, says: MacOffline) async {
        ssh.answers = ["10.0.0.2": answer]
        let connection = connection(.made(addresses: ["10.0.0.2"]))
        connection.start()
        #expect(await rests(.seconds(1), tried: 1))
        #expect(told.statuses == [.offline(says, since: nil)])
        #expect(told.hellos.isEmpty)
        await connection.stop()
    }

    @Test(arguments: [FakeSSH.Answer.refusedKey, .refusal(.notPaired)])
    func aRefusedKeyWaitsForTryNow(answer: FakeSSH.Answer) async {
        ssh.answers = ["mac-mini.local": answer]
        let connection = connection()
        connection.start()
        // Not even one that came meanwhile goes on.
        connection.tryAgain()
        #expect(await rests(nil, tried: 1))
        #expect(connection.status == .offline(.removedThere, since: nil))
        connection.tryAgain()
        await aMoment()
        #expect(ssh.tried.count == 1)

        ssh.answers = ["mac-mini.local": .mac(.made())]
        connection.tryNow()
        #expect(connection.status == .connecting)
        #expect(await links(connection))
        // Removed there while it is linked, it is told at once.
        ssh.there?.end()
        ssh.answers = ["mac-mini.local": answer]
        #expect(await rests(.seconds(1), tried: 2))
        clock.advance(by: .seconds(1))
        #expect(await rests(nil, tried: 3))
        #expect(connection.status == .offline(.removedThere, since: told.date))
    }

    /// Another key got in: a shell ran what was asked of Workdeck.
    @Test(arguments: [
        FakeSSH.Answer.ends(1, output: "Welcome\nusage: link source_file target_file\n"), .ends(0),
    ])
    func aShellWithoutTheMarkerIsRemovedThere(answer: FakeSSH.Answer) async {
        ssh.answers = ["mac-mini.local": answer]
        let connection = connection()
        connection.start()
        #expect(await rests(nil, tried: 1))
        #expect(told.statuses == [.offline(.removedThere, since: nil)])
    }

    /// The command there ends as the link does: that is not a shell's answer.
    @Test(arguments: [Int32(0), 1]) func aSlowMacIsTriedAgain(status: Int32) async {
        ssh.answers = ["10.0.0.2": .nothing]
        let connection = connection(.made(addresses: ["10.0.0.2"]))
        connection.start()
        #expect(await clock.holds([.seconds(20)]))
        clock.advance(by: .seconds(20))
        #expect(await clock.holds([.seconds(2)]))
        ssh.end(status)
        #expect(await rests(.seconds(1), tried: 1))
        #expect(told.statuses == [.offline(.noAnswer, since: nil)])
        await connection.stop()
    }

    // MARK: When it is tried

    @Test func itTriesAfterOneTwoFiveTenThirtyThenEachMinute() async {
        let connection = connection(.made(addresses: ["10.0.0.2"]))
        connection.start()
        var tried = 1
        for seconds in [1, 2, 5, 10, 30, 60, 60] {
            #expect(await rests(.seconds(seconds), tried: tried))
            clock.advance(by: .seconds(seconds))
            tried += 1
        }
        #expect(await rests(.seconds(60), tried: tried))
        // The row does not say "connecting…" each time.
        #expect(told.statuses == [.offline(.noAnswer, since: nil)])
        await connection.stop()
    }

    @Test func aLinkThatLastedAMinuteStartsOver() async {
        let connection = connection(.made(addresses: ["10.0.0.2"]))
        connection.start()
        #expect(await rests(.seconds(1), tried: 1))
        ssh.answers = ["10.0.0.2": .mac(.made(addresses: ["10.0.0.2"]))]
        clock.advance(by: .seconds(1))
        for (lasted, pause, tried) in [(59, 2, 2), (59, 5, 3), (60, 1, 4), (0, 2, 5)] {
            #expect(await links(connection))
            let linked = told.date
            told.date += TimeInterval(lasted)
            ssh.there?.end()
            #expect(await rests(.seconds(pause), tried: tried))
            #expect(connection.status == .offline(.noAnswer, since: linked))
            clock.advance(by: .seconds(pause))
        }
        #expect(await links(connection))
        await connection.stop()
    }

    @Test func wakingTriesAtOnce() async {
        let connection = connection(.made(addresses: ["10.0.0.2"]))
        connection.start()
        for (pause, tried) in [(1, 1), (2, 2), (5, 3)] {
            #expect(await rests(.seconds(pause), tried: tried))
            clock.advance(by: .seconds(pause))
        }
        #expect(await rests(.seconds(10), tried: 4))
        connection.tryAgain()
        // And the pauses start over.
        #expect(await rests(.seconds(1), tried: 5))
        // Only the user has the app there started.
        #expect(ssh.tried.last == "10.0.0.2 link")

        // A linked one is left alone.
        ssh.answers = ["10.0.0.2": .mac(.made(addresses: ["10.0.0.2"]))]
        connection.tryAgain()
        #expect(await links(connection))
        connection.tryAgain()
        connection.tryNow()
        await aMoment()
        #expect(ssh.tried.count == 6)
        #expect(connection.status == .connected(since: told.date))
        // Nor is it remembered for later.
        ssh.there?.end()
        #expect(await rests(.seconds(1), tried: 6))
        await connection.stop()
    }

    /// Asked for while one runs: there is no second one, and the next follows at once. One `ssh` that says nothing is ended
    /// before that.
    @Test(arguments: [true, false]) func aCallDuringARoundIsNotLost(byUser: Bool) async {
        ssh.answers = ["10.0.0.2": .nothing]
        let connection = connection(.made(addresses: ["10.0.0.2"]))
        connection.start()
        #expect(await clock.holds([.seconds(20)]))
        if byUser { connection.tryNow() }
        connection.tryAgain()
        clock.advance(by: .seconds(20))
        #expect(await clock.holds([.seconds(2)]))
        #expect(ssh.runs == ["10.0.0.2 link"])
        clock.advance(by: .seconds(2))
        #expect(await clock.holds([.seconds(2)]))
        ssh.answers = [:]
        clock.advance(by: .seconds(2))
        #expect(await rests(.seconds(1), tried: 2))
        #expect(ssh.runs == ["10.0.0.2 link", "terminate", byUser ? "10.0.0.2 link start" : "10.0.0.2 link"])
        #expect(told.statuses == [.offline(.noAnswer, since: nil)])
        await connection.stop()
    }

    /// Else Workdeck there would start as the user quits it, hours later.
    @Test func aCallDuringARoundThatLinksIsOver() async {
        ssh.answers = ["mac-mini.local": .nothing, "10.0.0.2": .mac(.made())]
        let connection = connection()
        connection.start()
        #expect(await clock.holds([.seconds(20)]))
        connection.tryNow()
        for seconds in [20, 2, 2] {
            #expect(await clock.holds([.seconds(seconds)]))
            clock.advance(by: .seconds(seconds))
        }
        #expect(await links(connection))
        ssh.there?.end()
        #expect(await rests(.seconds(1), tried: 2))
        ssh.staysOpen = true
        clock.advance(by: .seconds(1))
        #expect(await links(connection))
        #expect(ssh.tried == ["mac-mini.local link", "10.0.0.2 link", "10.0.0.2 link"])

        // One that comes as the link has ended counts.
        ssh.there?.end()
        #expect(await waitFor { connection.status == .offline(.noAnswer, since: told.date) })
        #expect(await clock.holds([.seconds(2)]))
        connection.tryNow()
        ssh.staysOpen = false
        clock.advance(by: .seconds(2))
        #expect(await links(connection))
        #expect(ssh.tried.last == "10.0.0.2 link start")
        await connection.stop()
    }

    @Test func tryNowStartsTheAppThere() async {
        ssh.answers = ["mac-mini.local": .refusal(.notRunning)]
        let connection = connection()
        connection.start()
        #expect(await rests(.seconds(1), tried: 1))
        #expect(connection.status == .offline(.notRunning, since: nil))
        ssh.answers = ["mac-mini.local": .refusal(.nobodyLoggedIn)]
        connection.tryNow()
        #expect(connection.status == .connecting)
        #expect(await rests(.seconds(1), tried: 2))
        #expect(connection.status == .offline(.nobodyLoggedIn, since: nil))
        // By itself it starts nothing, and hears less: what Try Now came to stays.
        ssh.answers = ["mac-mini.local": .refusal(.notRunning)]
        clock.advance(by: .seconds(1))
        #expect(await rests(.seconds(2), tried: 3))
        #expect(connection.status == .offline(.nobodyLoggedIn, since: nil))
        connection.tryNow()
        #expect(await rests(.seconds(1), tried: 4))
        #expect(connection.status == .offline(.notRunning, since: nil))
        ssh.answers = ["mac-mini.local": .mac(.made())]
        clock.advance(by: .seconds(1))
        #expect(await links(connection))
        #expect(ssh.tried.map { $0.hasSuffix("start") } == [false, true, false, true, false])
        await connection.stop()
    }

    // MARK: The end of ssh

    @Test func aConnectionLeftBehindIsEndedFirst() async throws {
        try Data().write(to: folder.controlURL(.mini))
        ssh.answers = ["mac-mini.local": .mac(.made())]
        let connection = connection()
        connection.start()
        // The fake looks for the control file as it starts.
        #expect(await links(connection))
        #expect(ssh.runs == ["exit", "mac-mini.local link"])
        await connection.stop()
    }

    @Test func everyEndExitsTheMaster() async {
        ssh.answers = ["10.0.0.2": .mac(.made())]
        ssh.staysOpen = true
        let connection = connection()
        connection.start()
        #expect(await links(connection))
        ssh.there?.end()
        // A terminal holds it: the row says so at once, and it is not tried again before that connection has ended.
        #expect(await waitFor { connection.status == .offline(.noAnswer, since: told.date) })
        #expect(await clock.holds([.seconds(2)]))
        #expect(ssh.isRunning)
        clock.advance(by: .seconds(2))
        #expect(await rests(.seconds(1), tried: 2))
        #expect(ssh.runs == ["mac-mini.local link", "10.0.0.2 link", "exit"], "Only where there is one")
        #expect(!FileManager.default.fileExists(atPath: folder.controlURL(.mini).path))
        await connection.stop()
    }

    @Test(arguments: [true, false]) func anSSHThatWillNotGoIsKilled(isStopped: Bool) async {
        ssh.answers = ["10.0.0.2": .nothing]
        ssh.ignoresTerminate = true
        let connection = connection(.made(addresses: ["10.0.0.2"]))
        connection.start()
        #expect(await clock.holds([.seconds(20)]))
        let stopped = Task { if isStopped { await connection.stop() } }
        if !isStopped { clock.advance(by: .seconds(20)) }
        // For its last words, for the shared connection's exit, and for SIGTERM.
        for _ in 1...3 {
            #expect(await clock.holds([.seconds(2)]))
            #expect(ssh.isRunning)
            clock.advance(by: .seconds(2))
        }
        guard await waitFor({ !ssh.isRunning }) else {
            Issue.record("It still runs")
            return ssh.end(255)
        }
        await stopped.value
        #expect(ssh.runs.last == "terminate")
        #expect(await clock.holds(isStopped ? [] : [.seconds(1)]))
        await connection.stop()
    }

    /// This Mac slept: the link's end is noticed as it wakes, hours after the last sign of life.
    @Test func aSilentLinkCountsFromItsLastSign() async {
        ssh.answers = ["mac-mini.local": .mac(.made())]
        let connection = connection()
        connection.start()
        #expect(await links(connection))
        told.date += 600
        await ssh.speak()
        let last = told.date
        told.date += 8 * 3600
        clock.advance(by: .seconds(30))
        #expect(await waitFor { connection.status == .offline(.noAnswer, since: last) })
        await connection.stop()
    }

    @Test(arguments: [FakeSSH.Answer.nothing, .mac(.made())]) func stoppingEndsSSHAndStartsNothing(answer: FakeSSH.Answer) async {
        ssh.answers = ["mac-mini.local": answer]
        let connection = connection()
        connection.start()
        #expect(await waitFor { ssh.isRunning && !clock.left.isEmpty })
        await connection.stop()
        #expect(!ssh.isRunning)
        #expect(await clock.holds([]))
        #expect(ssh.tried.count == 1)
        connection.tryAgain()
        await aMoment()
        #expect(ssh.tried.count == 1)
    }
}
