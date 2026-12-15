import Foundation
import Testing
@testable import Workdeck

/// `/settings`'s requests over a fake app link: the app is started first, an older app says so, a refusal is a note.
@MainActor
struct CLISettingsTests {
    let link: FakeAppLinking

    init() throws {
        link = FakeAppLinking(timeline: TmuxTimeline(tmux: try FakeTmux()))
    }

    private let report = InteractiveFixtures.settingsReport()

    @Test func theSettingsAreAskedAfterTheAppIsReached() async {
        link.answer = .success(AppLinkResponse(settings: report))
        #expect(await link.settingsReport() == .report(report))
        #expect(link.timeline.events == ["ensure-app", "settings"])
        #expect(link.calls == [AppLinkCall(.settings)])
    }

    /// The app is started the way the tmux path starts it, and the caller is told just before.
    @Test func startingTheAppIsSaid() async {
        link.startsApp = true
        link.answer = .success(AppLinkResponse(settings: report))
        let said = LockedValue(0)
        #expect(await link.settingsReport(starting: { said.value += 1 }) == .report(report))
        #expect(said.value == 1)
    }

    @Test func anAppThatDoesNotStartAsksNothing() async {
        link.ensured = .failure(.appDidNotStart)
        #expect(await link.settingsReport() == .unreachable(AppLinkError.appDidNotStart.message))
        #expect(await link.set(.launchAtLogin, to: .bool(true)) == (.unreachable(AppLinkError.appDidNotStart.message), nil))
        #expect(link.calls.isEmpty)
    }

    @Test func anOlderAppSaysRestart() async {
        link.answer = .failure(.failed("Unknown request."))
        #expect(await link.settingsReport() == .unreachable(AppLinkError.olderApp))
        #expect(await link.set(.fetchUsage, to: .bool(false)) == (.unreachable(AppLinkError.olderApp), nil))
        #expect(AppLinkError.olderApp == "This Workdeck is older than the workdeck command. Restart Workdeck, then try again.")
    }

    @Test func anAnswerWithoutSettingsIsUnreadable() async {
        link.answer = .success(AppLinkResponse())
        #expect(await link.settingsReport() == .unreachable("Workdeck's answer was unreadable."))
    }

    /// `set` sends the setting and its value; the answer's fresh settings come back without a note.
    @Test func aChangeAnswersWithTheNewSettings() async {
        var changed = report
        changed.batteryFloor = 30
        link.answer = .success(AppLinkResponse(settings: changed))
        #expect(await link.set(.batteryFloor, to: .int(30)) == (.report(changed), nil))
        #expect(link.calls == [AppLinkCall(request: .set, setting: .batteryFloor, value: .int(30))])
        #expect(link.timeline.events == ["ensure-app", "set"])
    }

    /// The app's refusal is the row's note, with the settings read again so nothing is claimed that did not change.
    @Test func aRefusalComesBackAsANote() async {
        let refusal = "Approve Workdeck in System Settings › General › Login Items on this Mac."
        link.respond = { request in
            request == .set ? .failure(.failed(refusal)) : .success(AppLinkResponse(settings: self.report))
        }
        #expect(await link.set(.launchAtLogin, to: .bool(true)) == (.report(report), refusal))
        #expect(link.timeline.events == ["ensure-app", "set", "ensure-app", "settings"])
    }

    @Test func anAppThatQuitMeanwhileIsUnreachable() async {
        link.answer = .failure(.notRunning)
        #expect(await link.set(.tmuxChats, to: .bool(true)) == (.unreachable(AppLinkError.notRunning.message), nil))
        #expect(link.timeline.events == ["ensure-app", "set"])
    }

    // MARK: Review

    @Test func aReviewIsAskedForTheKindAndAction() async {
        let review = ReviewFixtures.review(kind: .codexHooks, action: .disconnect)
        link.answer = .success(AppLinkResponse(review: review))
        #expect(await link.review(.codexHooks, .disconnect) == .review(review))
        #expect(link.calls == [AppLinkCall(request: .review, kind: .codexHooks, action: .disconnect)])
        #expect(link.timeline.events == ["ensure-app", "review"])
    }

    @Test func nothingToWriteAnswersWithTheSettings() async {
        link.answer = .success(AppLinkResponse(settings: report))
        #expect(await link.review(.statusLine, .connect) == .done(.report(report)))
    }

    @Test func aFailedPlanIsText() async {
        link.answer = .failure(.failed("settings.json is not valid JSON."))
        #expect(await link.review(.statusLine, .connect) == .failed("settings.json is not valid JSON."))
        link.answer = .failure(.failed("Unknown request."))
        #expect(await link.review(.statusLine, .connect) == .failed(AppLinkError.olderApp))
        link.answer = .success(AppLinkResponse())
        #expect(await link.review(.statusLine, .connect) == .failed("Workdeck's answer was unreadable."))
        link.ensured = .failure(.appDidNotStart)
        #expect(await link.review(.statusLine, .connect) == .failed(AppLinkError.appDidNotStart.message))
    }

    /// The answer's line may be up to 1 MiB: a big diff survives the JSON the link carries.
    @Test func aLargeReviewDecodes() async throws {
        let lines = (0..<6000).map { DiffLine(kind: .added, text: "  \"key\($0)\": \"" + String(repeating: "x", count: 30) + "\",") }
        let review = ReviewFixtures.review(files: [LinkReviewFile(account: "main", path: "~/.claude/settings.json",
                                                                 blocks: [.lines(lines)], reformatted: false)])
        let data = try JSONEncoder().encode(AppLinkResponse(review: review))
        #expect(data.count > 300_000 && data.count < AppLinkClient.maxAnswerBytes)
        let decoded = try JSONDecoder().decode(AppLinkResponse.self, from: data)
        link.answer = .success(decoded)
        #expect(await link.review(.statusLine, .connect) == .review(review))
    }

    @Test func applySendsTheDigest() async {
        let review = ReviewFixtures.review(kind: .claudeHooks, action: .connect)
        link.answer = .success(AppLinkResponse(settings: report))
        #expect(await link.apply(review) == .done(.report(report)))
        #expect(link.calls == [AppLinkCall(request: .apply, kind: .claudeHooks, action: .connect, digest: "abc")])
        let changed = ReviewFixtures.review(changed: true)
        link.answer = .success(AppLinkResponse(review: changed))
        #expect(await link.apply(review) == .review(changed))
    }

    /// `account-add` and `account-remove` carry the name, with the app started first; the answer's settings and note
    /// come back, a refusal with the settings read again, an older app as the restart line.
    @Test func accountChangesCarryTheNameAndTheAnswer() async {
        link.answer = .success(AppLinkResponse(settings: report, note: "Uses your existing claude-team alias."))
        #expect(await link.addAccount("team")
            == AccountChange(settings: .report(report), note: "Uses your existing claude-team alias."))
        link.answer = .success(AppLinkResponse(settings: report))
        #expect(await link.removeAccount("dev") == AccountChange(settings: .report(report)))
        #expect(link.calls == [AppLinkCall(request: .accountAdd, name: "team"), AppLinkCall(request: .accountRemove, name: "dev")])
        #expect(link.timeline.events == ["ensure-app", "account-add", "ensure-app", "account-remove"])

        link.respond = { request in
            request == .settings ? .success(AppLinkResponse(settings: self.report)) : .failure(.failed("Not now."))
        }
        #expect(await link.addAccount("team") == AccountChange(settings: .report(report), refusal: "Not now."))
        link.respond = nil
        link.answer = .failure(.failed("Unknown request."))
        #expect(await link.removeAccount("dev") == AccountChange(settings: .unreachable(AppLinkError.olderApp)))
        link.ensured = .failure(.appDidNotStart)
        let sent = link.calls.count
        #expect(await link.addAccount("team") == AccountChange(settings: .unreachable(AppLinkError.appDidNotStart.message)))
        #expect(link.calls.count == sent)
    }
}
