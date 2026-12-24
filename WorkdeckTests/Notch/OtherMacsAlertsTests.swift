import AppKit
import SwiftUI
import Testing
@testable import Workdeck

/// The alerts of other Macs' chats (other Macs spec §9).
@MainActor
struct OtherMacsAlertsTests {
    private final class Told {
        var isOn = true
        var all: [LimitsAlert] = []
        var redraws = 0
        var show: ([LimitsAlert]) -> Void = { _ in }
    }

    private static let mini = MacNames(name: "mini", fullName: "Mac mini — sam.rivers")

    private let clock = ManualClock()
    private let others: OtherMacs
    private let settings = NotchSettings(defaults: makeTestDefaults())
    private let told = Told()
    private let alerts: OtherMacsAlerts

    init() {
        (settings.notifyWhenFinished, settings.notifyWhenNeedsYou) = (true, true)
        let told = told, others = OtherMacs(clock: clock)
        self.others = others
        alerts = OtherMacsAlerts(others: others, settings: settings, clock: clock, isOn: { told.isOn }) {
            told.all += $0
            told.redraws += 1
            told.show($0)
        }
        others.onChange = { [alerts] in alerts.changed($0) }
        connect()
    }

    private func see(_ status: MacStatus?) {
        others.update(status.map { [SeenMac(id: .mini, name: Self.mini.name, fullName: Self.mini.fullName, version: "1.5.0", status: $0)] } ?? [])
    }

    private func connect(_ offset: TimeInterval = 0) { see(.connected(since: fixedNow + offset)) }
    private func loseTheLink() { see(.offline(.noAnswer, since: fixedNow)) }
    private func get(_ chats: MacChat...) { get(chats) }
    /// Each long enough after the last one to be taken at once.
    private func get(_ chats: [MacChat]) {
        clock.advance(by: .seconds(1))
        others.receive(.made(chats), from: .mini)
    }

    private func chat(_ id: String = "chat-1", _ status: SessionStatus = .working, worked: TimeInterval? = nil, title: String? = "Add last_seen") -> MacChat {
        var session = ClaudeSession(id: id, cwd: "/Users/sam/work/api-server", status: status, since: fixedNow, lastEventAt: fixedNow)
        if let worked { (session.workStartedAt, session.lastStopAt) = (fixedNow - worked, fixedNow) }
        return MacChat(session, title: title, tmuxSession: nil)
    }

    private func id(_ chat: String = "chat-1") -> String { "\(MacID.mini.text)/\(chat)" }
    private func waits(_ chat: String = "chat-1") -> LimitsAlert {
        .sessionNeedsYou(project: "api-server", sessionID: id(chat), title: "Add last_seen", mac: Self.mini)
    }

    @Test func aFinishedChatThereAlerts() {
        settings.finishedAfterMinutes = 5
        get(chat(), chat("chat-2"))
        get(chat("chat-1", .idle, worked: 720), chat("chat-2", .idle, worked: 60))
        #expect(told.all == [.sessionFinished(project: "api-server", worked: 720, sessionID: id(), title: "Add last_seen", mac: Self.mini)])
        #expect(told.redraws == 3)
    }

    @Test func thisMacsSettingsDecide() {
        settings.notifyWhenNeedsYou = false
        get(chat())
        get(chat("chat-1", .waiting))
        #expect(told.all.isEmpty)
        settings.notifyWhenNeedsYou = true
        get(chat())
        get(chat("chat-1", .waiting))
        #expect(told.all == [waits()])
        // Every agent is off here: the notch shows nothing, and what came meanwhile is not told later.
        told.isOn = false
        get(chat())
        get(chat("chat-1", .waiting))
        told.isOn = true
        get(chat("chat-1", .waiting), chat("chat-2"))
        #expect(told.all.count == 1)
    }

    /// Nor does the first of a Mac that was removed and added again.
    @Test func theFirstStateAlertsNothing() {
        get(chat("chat-1", .waiting), chat("chat-2", .waiting))
        #expect(told.all.isEmpty && told.redraws == 2)
        see(nil)
        connect(9)
        get(chat("chat-1", .waiting), chat("chat-3", .waiting))
        #expect(told.all.isEmpty)
        get(chat("chat-1", .waiting), chat("chat-3"))
        get(chat("chat-1", .waiting), chat("chat-3", .waiting))
        #expect(told.all == [waits("chat-3")])
    }

    @Test func aBreakAlertsOnce() {
        get(chat(), chat("chat-2"), chat("chat-3", .waiting), chat("chat-4"))
        loseTheLink()
        see(.connecting)
        connect(60)
        #expect(told.all.isEmpty)
        // One that began meanwhile counts, one that waited before and one that finished do not.
        let back = [chat("chat-2", .waiting), chat("chat-3", .waiting), chat("chat-4", .idle, worked: 7200), chat("chat-9", .waiting)]
        get(back)
        #expect(told.all == [.macIsBack(mac: Self.mini, waiting: 2, sessionID: id("chat-2"))])
        get(back + [chat("chat-5")])
        #expect(told.all.count == 1)
    }

    /// A link that ended and is there again before anyone looked is a break too.
    @Test func oneChatHasItsOwnAlert() {
        get(chat())
        connect(5)
        get(chat("chat-1", .waiting))
        #expect(told.all == [waits()])
        settings.notifyWhenNeedsYou = false
        get(chat())
        connect(10)
        get(chat("chat-1", .waiting))
        #expect(told.all.count == 1)
    }

    @Test func aWaitThatEndedMeanwhileIsNotTold() {
        get(chat("chat-1", .waiting), chat("chat-2"))
        loseTheLink()
        connect(60)
        get(chat(), chat("chat-2", .idle, worked: 7200))
        #expect(told.all.isEmpty)
        get(chat("chat-1", .waiting), chat("chat-2", .idle, worked: 7200))
        #expect(told.all == [waits()])
    }

    /// A Mac that flips its chats could keep the notch open for good. Ten busy chats that all come to wait at once are told;
    /// what is over that is not told later either.
    @Test func aMacAlertsOnlySoOften() {
        func flip(_ count: Int) {
            get((0..<count).map { chat("chat-\($0)") })
            get((0..<count).map { chat("chat-\($0)", .waiting) })
        }
        flip(10)
        #expect(told.all.count == 10)
        clock.advance(by: .seconds(60))
        flip(10)
        #expect(told.all.count == 12)
        // Five minutes later all ten are told again.
        clock.advance(by: .seconds(300))
        told.all = []
        flip(30)
        #expect(told.all.count == 10)
        // Then one each 30 seconds of the minute this takes.
        for _ in 0..<30 { flip(30) }
        #expect((11...12).contains(told.all.count), "\(told.all.count)")
        // Nothing waits to be told, and a new link gives no new burst.
        let count = told.all.count
        get((0..<30).map { chat("chat-\($0)", .waiting) })
        #expect(told.all.count == count)
        loseTheLink()
        connect(300)
        flip(30)
        #expect(told.all.count <= count + 1)
    }

    /// Who waits is told before who finished, and what finishes leaves room for who comes to wait next.
    @Test func whoWaitsGoesFirst() {
        settings.finishedAfterMinutes = 5
        let done = (0..<9).map { chat("done-\($0)", .idle, worked: 720) }
        let asks = (0..<4).map { chat("ask-\($0)", .waiting) }
        get((0..<9).map { chat("done-\($0)") } + (0..<4).map { chat("ask-\($0)") })
        get(done + [asks[0]] + (1..<4).map { chat("ask-\($0)") })
        #expect(told.all.first == waits("ask-0"))
        #expect(told.all.count == 7, "\(told.all.count)")
        get(done + asks)
        #expect(Array(told.all.dropFirst(7)) == [waits("ask-1"), waits("ask-2"), waits("ask-3")])
    }

    /// An alert that comes while another shows keeps the notch open longer.
    @Test(.hangGuard) func aChatThatFlapsWithoutEndLetsTheNotchClose() async {
        let surface = FakeNotchSurface(), clock = clock
        let presenter = NotchPresenter(
            makeSurface: { _ in surface }, screen: { NSScreen.screens.first.map { NotchScreen(screen: $0, isVirtual: false) } },
            fullScreen: FakeFullScreen(), pointer: FakePointer(), flashDuration: .zero,
            time: NotchTime(now: { clock.now }, sleep: { try? await clock.sleep(until: $0, tolerance: nil) }),
            haptics: FakeHaptics(), observeScreenChanges: false)
        presenter.show(LimitsViewState(display: .notch(.normal), windows: [], now: fixedNow, age: nil, thresholds: [80, 95]))
        told.show = { if !$0.isEmpty { presenter.flash($0) } }
        /// Seconds of `count` flaps, 2 each, after which the notch is closed.
        func closed(_ count: Int) async -> Int {
            var closed = 0
            for _ in 0..<count {
                for status in [SessionStatus.working, .waiting] {
                    get(chat("chat-1", status))
                    // Until the alert's time runs, or nothing shows any more.
                    while presenter.isBusy, clock.left.isEmpty { try? await Task.sleep(for: .milliseconds(2)) }
                    if !presenter.isBusy, presenter.appliedTarget == .compact { closed += 1 }
                }
            }
            return closed
        }
        _ = await closed(15)
        let before = told.all.count
        let seconds = await closed(60)
        #expect(told.all.count > before)
        #expect(seconds > 80, "closed for \(seconds) of 120 s")
        #expect(presenter.model.alerts.count <= 1)
    }

    /// Not even once it has: as on this Mac, a chat is one with its first prompt.
    @Test func aBlankChatHasNoAlert() {
        var blank = ClaudeSession(id: "chat-1", cwd: "/w/api-server", status: .idle, since: fixedNow, lastEventAt: fixedNow)
        blank.isBlank = true
        get(MacChat(blank, title: nil, tmuxSession: nil))
        get(chat("chat-1", .waiting))
        #expect(told.all.isEmpty)
    }

    // MARK: How they look

    private let back = LimitsAlert.macIsBack(mac: Self.mini, waiting: 2, sessionID: "\(MacID.mini.text)/chat-1")

    @Test func theyNameTheirMac() throws {
        #expect(LimitsText.alertTitle(waits()) == "api-server needs you")
        let wait = try #require(LimitsText.alertDetail(waits(), now: fixedNow))
        #expect(wait == ("mini", "Add last_seen", ""))
        let untitled = LimitsAlert.sessionFinished(project: "landing", worked: 720, sessionID: id(), mac: Self.mini)
        let finished = try #require(LimitsText.alertDetail(untitled, now: fixedNow))
        #expect(finished == ("mini", nil, "worked 12m"))
        #expect(LimitsText.batchLine(waits(), now: fixedNow) == "api-server  Add last_seen", "its badge says where")

        #expect(LimitsText.alertTitle(back) == "2 chats need you" && LimitsText.alertSymbol(back) == "!")
        let news = try #require(LimitsText.alertDetail(back, now: fixedNow))
        #expect(news == ("mini", nil, "The Mac is back online"))
        #expect(LimitsText.batchLine(back, now: fixedNow) == "2 chats need you")
        #expect([waits(), untitled, back].map(\.mac) == [Self.mini, Self.mini, Self.mini])
        #expect(LimitsText.alertSubtitle(back, now: fixedNow) == "The Mac is back online")
        #expect(!LimitsText.opensChats(back) && LimitsText.alertAccount(back) == nil && !back.isAboutApp && back.tapsHaptic)
    }

    /// The project is cut, not the badge, whatever this Mac's appearance: the notch is black.
    @Test func theBadgeIsWholeInAnAlert() throws {
        let long = MacNames(name: "sam-macbookp", fullName: "Sam's MacBook Pro")
        let whole = try #require(ImageRenderer(content: ControlRoomMacBadge(name: long.name, fullName: long.fullName, icon: .display, size: .notch)).cgImage).width
        func blue(_ alerts: [LimitsAlert], y: CGFloat, dark: Bool) throws -> [CGFloat] {
            let model = LimitsNotchModel()
            model.alerts = alerts
            let pixels = try #require(ControlRoomPixels(
                LimitsExpandedView(model: model).font(Terminal.font()).foregroundStyle(Terminal.text).background(.black), width: 268, dark: dark))
            return stride(from: CGFloat(24), to: 268, by: 0.5).filter { x in
                stride(from: y - 8, to: y + 8, by: 0.5).contains { y in
                    let color = pixels.color(at: CGPoint(x: x, y: y))
                    // Its fill on black, not the green ✓ before it.
                    return color.blue - color.red > 0.07 && color.blue > color.green
                }
            }
        }
        let project = "a-very-long-project-folder-name-for-the-notch"
        let alert = LimitsAlert.sessionFinished(project: project, worked: 720, sessionID: id(), title: "Add", mac: long)
        for dark in [true, false] {
            for (alerts, y) in [([alert], 11), ([alert, alert], 32)] as [([LimitsAlert], CGFloat)] {
                let blue = try blue(alerts, y: y, dark: dark)
                let first = try #require(blue.first), last = try #require(blue.last)
                #expect(abs(last - first + 0.5 - CGFloat(whole)) <= 1.5, "\(last - first) of \(whole), \(alerts.count) alerts")
            }
        }
    }

    /// What happened stays whole after a project cut in its middle, in one alert and in a line of several.
    @Test func whatHappenedIsWholeInAnAlert() throws {
        let long = MacNames(name: "sam-macbookp", fullName: "Sam's MacBook Pro")
        func pixels(_ alerts: [LimitsAlert]) throws -> ControlRoomPixels {
            let model = LimitsNotchModel()
            model.alerts = alerts
            return try #require(ControlRoomPixels(
                LimitsExpandedView(model: model).font(Terminal.font()).foregroundStyle(Terminal.text).background(.black), width: 300, dark: true))
        }
        /// What is light at the end of the longest line in the first `height` points.
        func end(_ pixels: ControlRoomPixels, height: CGFloat, points: CGFloat) throws -> [Bool] {
            func isLight(_ x: CGFloat, _ y: CGFloat) -> Bool { pixels.color(at: CGPoint(x: x, y: y)).red > 0.5 }
            let rows = Array(stride(from: CGFloat(0), to: height, by: 0.5))
            let last = try #require(stride(from: pixels.size.width, through: 0, by: -0.5).first { x in rows.contains { isLight(x, $0) } })
            return stride(from: last - points, through: last, by: 0.5).flatMap { x in rows.map { isLight(x, $0) } }
        }
        let project = "a-very-long-project-folder-name-for-the-notch"
        func needsYou(_ project: String) -> LimitsAlert { .sessionNeedsYou(project: project, sessionID: id(), mac: long) }
        func finished(_ project: String) -> LimitsAlert { .sessionFinished(project: project, worked: 720, sessionID: id(), title: "Add", mac: long) }
        /// Whether both alerts' lines end alike, but for how a letter falls on the pixels.
        func endAlike(_ long: [LimitsAlert], _ short: [LimitsAlert], height: CGFloat = 30, points: CGFloat) throws -> Bool {
            let (long, short) = try (end(pixels(long), height: height, points: points), end(pixels(short), height: height, points: points))
            return long.count == short.count && zip(long, short).count { $0 != $1 } * 50 <= long.count
        }
        #expect(try endAlike([needsYou(project)], [needsYou("api")], points: 55))
        #expect(try endAlike([finished(project)], [finished("api")], points: 50))
        #expect(try endAlike([needsYou(project), needsYou(project)], [needsYou("api"), needsYou("api")], height: 70, points: 55))
        #expect(try endAlike([needsYou(project)], [needsYou("notch")], points: 75), "the project's end is there too")
    }

    /// One project on two Macs: only its own rows glow.
    @Test func theirFlashIsASessions() throws {
        let one = try #require(NotchFlash.event(for: [waits()], thresholds: [80, 95], id: 1))
        #expect(one.dot == .orange && one.ring == nil && one.dotBlinks && one.projects == ["\(MacID.mini.text)/api-server"])
        let several = try #require(NotchFlash.event(for: [back], thresholds: [80, 95], id: 2))
        #expect(several.dot == .orange && several.ring == nil && several.dotBlinks && several.projects.isEmpty && several.accounts.isEmpty)
    }

    /// Copy Diagnostics hands the log on.
    @Test func anAlertsLogNamesNoMac() async {
        let finished = LimitsAlert.sessionFinished(project: "api-server", worked: 720, sessionID: id(), title: "Add last_seen", mac: Self.mini)
        var dumped = ""
        dump([waits(), back, finished], to: &dumped)
        for text in ["\(waits())", String(reflecting: back), "\([finished])", dumped] {
            #expect(!text.contains("mini,") && !text.contains("sam.rivers") && !text.contains("last_seen"), "\(text)")
        }
        let started = Date()
        NotchComposer(settings: settings, presenter: FakePresenter()).flash([waits(), back, finished])
        let lines = await Task.detached { DiagnosticsReport.recentLogLines(since: started) }.value
        for line in ["A chat on another Mac needs you, alert", "Another Mac is back, 2 chats need you, alert", "A chat on another Mac finished, alert"] {
            #expect(lines.contains { $0.hasSuffix(line) }, "\(line)")
        }
        #expect(!lines.contains { $0.contains("sam.rivers") || $0.contains("last_seen") || $0.contains("api-server needs") })
    }

    @Test func aClickOpensItsPane() async {
        let presenter = FakePresenter()
        let source = FakeAgentSource(AgentNotchPart(
            agent: .claudeCode, isEnabled: true, hasSource: true, showsLimits: false, accounts: [], compactIndex: 0, compactLabel: nil,
            now: fixedNow, sessions: [], sessionsNow: fixedNow, showsAccounts: false, sessionsConnected: true, activeCount: 0))
        let composer = NotchComposer(settings: settings, presenter: presenter, cameraHousings: { [true] }, clock: { fixedNow })
        composer.register(source)
        composer.start()
        var opened: [String] = []
        composer.onOpenOtherMacsChat = { opened.append($0) }
        presenter.sessionAction?(id())
        presenter.projectAction?("api-server", id("chat-2"), .claudeCode)
        #expect(opened == [id(), id("chat-2")])
        // Nothing here is looked for by a stranger's names.
        #expect(source.activated.isEmpty && source.projects.isEmpty)
        presenter.sessionAction?("chat-1")
        presenter.projectAction?("api-server", "chat-1", .claudeCode)
        #expect(source.activated == ["chat-1"] && source.projects == ["api-server"] && opened.count == 2)

        // The alert of a Mac that is back is a button for the first that waits.
        let model = LimitsNotchModel()
        model.alerts = [back]
        model.onActivateSession = { opened.append($0) }
        let host = NSHostingView(rootView: LimitsExpandedView(model: model))
        let window = OffscreenWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 300, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
        ControlRoomGridViewsTests.click(at: CGPoint(x: 120, y: 30), in: window)
        await ControlRoomGridViewsTests.expectSoon("the alert's click opens the chat") { opened.last == id() && opened.count == 3 }
    }
}
