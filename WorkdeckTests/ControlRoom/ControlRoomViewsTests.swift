import AppKit
import SwiftUI
import Testing
@testable import Workdeck

@MainActor
struct ControlRoomViewsTests {
    private func step(_ summary: String, files: [String] = [], added: Int? = nil, removed: Int? = nil) -> FeedStep {
        FeedStep(summary: summary, kind: .other, files: files, added: added, removed: removed)
    }

    private func row(title: String?, project: String = "api-server") -> ControlRoomChat {
        ControlRoomChat(
            chat: FeedChat(sessionID: "s1", agent: .codex, project: project, account: nil),
            title: title,
            status: .idle,
            inTmux: false,
            lastActivity: fixedNow,
            preview: nil
        )
    }

    // MARK: Text rules

    @Test func stepsLineReadsAsSpecified() {
        let steps = [
            step("Read RateLimiter.swift"),
            step("Edit RateLimiter.swift", files: ["RateLimiter.swift"], added: 10, removed: 2),
            step("Edit RateLimiter.swift", files: ["RateLimiter.swift"], added: 2, removed: 1),
        ]
        #expect(ControlRoomText.stepsLine(steps) == "3 steps · Edit RateLimiter.swift · +12 \u{2212}3 in 1 file")
        #expect(ControlRoomText.stepsLine([step("Run the tests")]) == "1 step · Run the tests")
        let twoFiles = [
            step("Edit a.swift", files: ["a.swift"], added: 1, removed: 0),
            step("Edit b.swift", files: ["b.swift"], added: 4, removed: 2),
        ]
        #expect(ControlRoomText.stepsLine(twoFiles) == "2 steps · Edit b.swift · +5 \u{2212}2 in 2 files")
        // A patch can name files without counts: no counts, nothing to add.
        #expect(ControlRoomText.stepsLine([step("apply_patch", files: ["a.swift"])]) == "1 step · apply_patch")
    }

    @Test func longWordsAreCutAtSixLines() {
        let lines = (1...20).map { "Line \($0)" }
        func height(_ count: Int, expanded: Bool = false) -> CGFloat {
            let text = lines.prefix(count).joined(separator: "\n")
            let view = ControlRoomWordsText(plain: text, isExpanded: expanded).frame(width: 300)
            return ControlRoomHosting.height(of: view)
        }
        #expect(ControlRoomText.collapsedLines == 6)
        #expect(height(20) == height(6))
        #expect(height(7) == height(6))
        #expect(height(7, expanded: true) > height(6))
        #expect(height(20, expanded: true) > height(7, expanded: true))
    }

    @Test func showMoreOnlyWhenLongerThanTheCut() async {
        func lines(_ count: Int) -> String {
            (1...count).map { "Line \($0)" }.joined(separator: "\n")
        }
        // The bubble's two measures, taken here as it takes them: the text cut and whole.
        func isCut(_ count: Int) -> Bool {
            func height(expanded: Bool) -> CGFloat {
                ControlRoomHosting.height(of: ControlRoomWordsText(plain: lines(count), isExpanded: expanded).frame(width: 300))
            }
            return ControlRoomWords.isCut(collapsedHeight: height(expanded: false), fullHeight: height(expanded: true))
        }
        #expect(isCut(7))
        #expect(isCut(20))
        #expect(!isCut(6))
        #expect(!isCut(3))

        // Hosted, seven lines show six and "Show more" under them, once the bubble measured itself.
        let sixLines = await ControlRoomHosting.fittingHeight(ControlRoomWordsText(plain: lines(6), isExpanded: false)) { $0 > 0 }
        let seven = await ControlRoomHosting.fittingHeight(ControlRoomWords(text: lines(7))) { $0 > sixLines + 8 }
        #expect(seven > sixLines + 8, "the bubble did not measure within 5 s")
    }

    /// A geometry; on the bottom means on the content's very end unless `end` says it is within the slack only.
    private func view(at offset: CGFloat, height: CGFloat, bottom: Bool = false, end: Bool? = nil) -> ControlRoomScrollEdges {
        ControlRoomScrollEdges(top: offset <= 0, bottom: bottom, atEnd: end ?? bottom, offset: offset, contentHeight: height)
    }

    @Test func theFeedFollowsTheBottomOnlyWhenAtIt() {
        var follow = ControlRoomScrollFollow()
        /// Whether the view scrolls after this geometry.
        func scrolls(_ new: ControlRoomScrollEdges) -> Bool {
            follow.take(new)
        }
        #expect(!scrolls(view(at: 200, height: 800, bottom: true)))
        // A row grew in place at the bottom (its words arrived): scroll on.
        #expect(scrolls(view(at: 200, height: 900)))
        // On the way down, a tick short of the bottom.
        #expect(!scrolls(view(at: 250, height: 900)))
        #expect(follow.isFollowing)
        // The next growth still follows.
        #expect(scrolls(view(at: 250, height: 1000)))
        #expect(!scrolls(view(at: 300, height: 1000, bottom: true)))
        // The user wheels up and lets go off the bottom.
        follow.userScrolling(true)
        #expect(!scrolls(view(at: 100, height: 1000)))
        follow.userScrolling(false)
        #expect(!follow.isFollowing)
        // Growth now leaves the view where the user put it.
        #expect(!scrolls(view(at: 100, height: 1100)))
        // Back at the bottom by hand: following again.
        follow.userScrolling(true)
        #expect(!scrolls(view(at: 400, height: 1100, bottom: true)))
        follow.userScrolling(false)
        #expect(follow.isFollowing)
        #expect(scrolls(view(at: 400, height: 1200)))
    }

    @Test func aDragDuringAFollowStopsFollowing() {
        var follow = ControlRoomScrollFollow()
        func scrolls(_ new: ControlRoomScrollEdges) -> Bool {
            follow.take(new)
        }
        _ = follow.take(view(at: 200, height: 800, bottom: true))
        #expect(scrolls(view(at: 200, height: 900)))
        // The user grabs the feed before the scroll lands; growth meanwhile waits for them.
        follow.userScrolling(true)
        #expect(!scrolls(view(at: 220, height: 1000)))
        follow.userScrolling(false)
        #expect(!follow.isFollowing)
        #expect(!scrolls(view(at: 220, height: 1100)))
    }

    @Test func aShrinkOffTheBottomKeepsFollowing() {
        var follow = ControlRoomScrollFollow()
        func scrolls(_ new: ControlRoomScrollEdges) -> Bool {
            follow.take(new)
        }
        _ = follow.take(view(at: 200, height: 800, bottom: true))
        #expect(scrolls(view(at: 200, height: 900)))
        // Words folded away ("Show less") while the scroll was on its way: the content shrank, nobody scrolled.
        #expect(!scrolls(view(at: 150, height: 850)))
        #expect(follow.isFollowing)
        #expect(scrolls(view(at: 150, height: 950)))
    }

    @Test func aFollowThatNeverLandsCannotPinTheView() {
        var follow = ControlRoomScrollFollow()
        func scrolls(_ new: ControlRoomScrollEdges) -> Bool {
            follow.take(new)
        }
        _ = follow.take(view(at: 200, height: 800, bottom: true))
        #expect(scrolls(view(at: 200, height: 900)))
        // The scroll to the bottom did nothing; ticks come and go.
        #expect(!scrolls(view(at: 200, height: 900)))
        #expect(!scrolls(view(at: 200, height: 900)))
        // The user drags the scroll bar up, which may come without a scroll phase: nothing is left waiting to land
        // that would take it for Workdeck's own scroll.
        #expect(!scrolls(view(at: 50, height: 900)))
        #expect(!follow.isFollowing)
        #expect(!scrolls(view(at: 50, height: 1000)))
    }

    @Test func aJumpToTheBottomForgetsTheOldFeed() {
        var follow = ControlRoomScrollFollow()
        func scrolls(_ new: ControlRoomScrollEdges) -> Bool {
            follow.take(new)
        }
        _ = follow.take(view(at: 1200, height: 2000, bottom: true))
        follow.userScrolling(true)
        _ = follow.take(view(at: 0, height: 2000))
        follow.userScrolling(false)
        #expect(!follow.isFollowing)
        // Another chat: its feed is shorter than the old one, and still followed down.
        follow.jumpToBottom()
        #expect(follow.isFollowing && follow.edges.contentHeight == 0)
        #expect(scrolls(view(at: 0, height: 900)))
        #expect(follow.isFollowing)
    }

    @Test func scrollFramesReachTheBodyOnlyAtTheTop() {
        var follow = ControlRoomScrollFollow()
        _ = follow.take(view(at: 1200, height: 2000, bottom: true))
        let shown = follow.atTop
        var changes = 0
        // The user wheels from the bottom to near the top: a frame per point, all of them past the reducer.
        follow.userScrolling(true)
        for offset in stride(from: 1199, through: 1, by: -1) {
            _ = follow.take(view(at: CGFloat(offset), height: 2000))
            if follow.atTop != shown {
                changes += 1
            }
        }
        #expect(follow.edges.offset == 1, "every frame reached the reducer")
        #expect(changes == 0, "no frame between the edges changes what the body reads")
        // The top comes into view: the one change, which loads the day before.
        _ = follow.take(view(at: 0, height: 2000))
        #expect(follow.atTop)
        // The reducer's home is not observed, so its changes on those frames invalidate nothing.
        let home: AnyObject = ControlRoomFeedScroll()
        #expect(!(home is any Observable))
        #expect(!(home is any ObservableObject))
    }

    @Test func aScrollEndNeverReportedCannotHoldTheFollowing() {
        var follow = ControlRoomScrollFollow()
        func scrolls(_ new: ControlRoomScrollEdges) -> Bool {
            follow.take(new)
        }
        _ = follow.take(view(at: 200, height: 800, bottom: true))
        // The user wheels down onto the bottom; SwiftUI never reports the end of their scroll.
        follow.userScrolling(true)
        #expect(!scrolls(view(at: 210, height: 800, bottom: true)))
        #expect(follow.isUserScrolling && follow.growthWaits)
        // Words arrive under the view resting on the bottom: nothing moves it, so it follows.
        #expect(scrolls(view(at: 210, height: 900)))
        #expect(!follow.growthWaits)
        // The scroll lands, and the next words follow too.
        #expect(!scrolls(view(at: 310, height: 900, bottom: true)))
        #expect(scrolls(view(at: 310, height: 1000)))
        #expect(follow.isFollowing)
    }

    @Test func aScrollThatLeavesTheBottomStillStopsFollowing() {
        var follow = ControlRoomScrollFollow()
        func scrolls(_ new: ControlRoomScrollEdges) -> Bool {
            follow.take(new)
        }
        _ = follow.take(view(at: 200, height: 800, bottom: true))
        // The user's fingers rest on the trackpad at the bottom while words arrive: followed.
        follow.userScrolling(true)
        #expect(scrolls(view(at: 200, height: 900)))
        #expect(!scrolls(view(at: 300, height: 900, bottom: true)))
        // In the same scroll they move the view up, slowly, as more words arrive: growth waits for them.
        #expect(!scrolls(view(at: 299.5, height: 1000)))
        #expect(!scrolls(view(at: 299, height: 1100)))
        #expect(follow.growthWaits)
        // They let go off the bottom: following stops, and growth leaves the view where they put it.
        follow.userScrolling(false)
        #expect(!follow.isFollowing)
        #expect(!scrolls(view(at: 299, height: 1200)))
    }

    @Test func aSmallDragThatPausesIsNotYankedBack() {
        var follow = ControlRoomScrollFollow()
        func scrolls(_ new: ControlRoomScrollEdges) -> Bool {
            follow.take(new)
        }
        _ = follow.take(view(at: 300, height: 1000, bottom: true))
        // The user drags up a few points, still within the bottom's slack, and pauses with their fingers down.
        follow.userScrolling(true)
        #expect(!scrolls(view(at: 290, height: 1000, bottom: true, end: false)))
        #expect(follow.isFollowing && follow.userScrollMoved)
        // Words arrive meanwhile, the offset unchanged: their scroll holds the view, so it is not scrolled back down.
        #expect(!scrolls(view(at: 290, height: 1100)))
        #expect(follow.growthWaits)
        // They drag back into the slack and let go there: following resumes as at the bottom.
        #expect(!scrolls(view(at: 380, height: 1100, bottom: true, end: false)))
        follow.userScrolling(false)
        #expect(follow.isFollowing && !follow.growthWaits && !follow.userScrollMoved)
        #expect(scrolls(view(at: 380, height: 1200)))

        // A small drag that ends inside the slack with nothing arriving meanwhile also leaves the feed following.
        _ = follow.take(view(at: 480, height: 1200, bottom: true))
        follow.userScrolling(true)
        _ = follow.take(view(at: 470, height: 1200, bottom: true, end: false))
        follow.userScrolling(false)
        #expect(follow.isFollowing)
        #expect(scrolls(view(at: 470, height: 1300)))
    }

    @Test func smallGrowthWithinTheSlackIsFollowedToTheEnd() {
        var follow = ControlRoomScrollFollow()
        func scrolls(_ new: ControlRoomScrollEdges) -> Bool {
            follow.take(new)
        }
        _ = follow.take(view(at: 200, height: 800, bottom: true))
        // A steps line grew by ten points: still within the bottom's slack, off the very end. Followed down.
        #expect(scrolls(view(at: 200, height: 810, bottom: true, end: false)))
        // On the end: nothing more to do.
        #expect(!scrolls(view(at: 210, height: 810, bottom: true)))
        #expect(!scrolls(view(at: 210, height: 810, bottom: true)))
        // The user drags up a few points and pauses within the slack: growth there waits for them.
        follow.userScrolling(true)
        #expect(!scrolls(view(at: 204, height: 810, bottom: true, end: false)))
        #expect(!scrolls(view(at: 204, height: 815, bottom: true, end: false)))
        #expect(follow.growthWaits)
        // They let go within the slack: still following, and the next growth goes down to the end.
        follow.userScrolling(false)
        #expect(follow.isFollowing)
        #expect(scrolls(view(at: 204, height: 820, bottom: true, end: false)))
    }

    @Test func earlierDaysLoadOneDayPerReachOfTheTop() {
        var earlier = ControlRoomEarlierDays()
        func load(top: Bool = true, fits: Bool = false, items: Int, canLoad: Bool = true) -> Bool {
            earlier.shouldLoad(atTop: top, fits: fits, items: items, canLoad: canLoad)
        }
        // The top comes into view: the day before.
        #expect(load(items: 40))
        // It brought messages and the top stays in view (the day went in above): no more, also as events arrive below.
        #expect(!load(items: 52))
        #expect(!load(items: 53))
        // The top leaves the view and comes back: the next day.
        #expect(!load(top: false, items: 53))
        #expect(load(items: 53))
        // That day had nothing in it: the one before it at once.
        #expect(load(items: 53))
        #expect(!load(items: 60))

        // While the kept days load nothing is asked, and the reach is not spent.
        earlier = ControlRoomEarlierDays()
        #expect(!load(items: 0, canLoad: false))
        #expect(load(items: 40))

        // A feed that fits in view cannot be scrolled away from its top and back: day after day.
        earlier = ControlRoomEarlierDays()
        #expect(load(fits: true, items: 3))
        #expect(load(fits: true, items: 5))
        #expect(!load(fits: false, items: 30))
    }

    @Test func markdownShowsAsPlainText() {
        let markdown = """
        ## Done
        **Fixed** the `RateLimiter` and its [tests](https://example.com), _twice_.
        - one
        * two
        ```swift
        let a = *b*
        ```
        """
        #expect(ControlRoomText.plain(markdown) == "Done\nFixed the RateLimiter and its tests, twice.\n• one\n• two\nlet a = *b*")
        #expect(ControlRoomText.previewLine("## Done\n\n**Fixed** it.\nAll `61` tests pass.\n") == "Fixed it. All 61 tests pass.")
        #expect(ControlRoomText.previewLine("## Done") == "Done")
        #expect(ControlRoomText.plain("2 * 3 * 4 and last_seen_at") == "2 * 3 * 4 and last_seen_at")
    }

    @Test func sidebarRowShowsProjectWithoutTitle() {
        #expect(ControlRoomText.rowTitle(row(title: nil)) == "api-server")
        #expect(ControlRoomText.rowTitle(row(title: "  ")) == "api-server")
        #expect(ControlRoomText.rowTitle(row(title: "Add last_seen and migrate")) == "Add last_seen and migrate")
        // The rail shows the avatar only; its label keeps the title and the state.
        #expect(ControlRoomChatRow.railLabel(title: "api-server", agent: .codex, status: .waiting) == "api-server, Codex, waiting for you")
        #expect(ControlRoomChatRow.railLabel(title: "Fix the limiter", agent: .claudeCode, status: nil) == "Fix the limiter, Claude Code, ended")
    }

    @Test func dayHeadersNameTodayYesterdayThenTheDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let locale = Locale(identifier: "en_US")
        let day: TimeInterval = 86_400
        #expect(ControlRoomText.dayHeader(fixedNow, today: fixedNow, calendar: calendar, locale: locale) == "Today")
        #expect(ControlRoomText.dayHeader(fixedNow.addingTimeInterval(-day), today: fixedNow, calendar: calendar, locale: locale) == "Yesterday")
        // fixedNow is Monday, October 5, 2026.
        #expect(ControlRoomText.dayHeader(fixedNow.addingTimeInterval(-2 * day), today: fixedNow, calendar: calendar, locale: locale) == "Saturday, October 3")
    }

    @Test func finishedFollowsItsWordsAsTheFooter() {
        let chat = FeedChat(sessionID: "a", agent: .claudeCode, project: "Workdeck", account: nil)
        let other = FeedChat(sessionID: "b", agent: .claudeCode, project: "Workdeck", account: nil)
        let read = TurnKey(sessionID: "a", end: fixedNow)
        let missing = TurnKey(sessionID: "a", end: fixedNow.addingTimeInterval(60))
        let items: [FeedItem] = [
            .day(fixedNow),
            .words(chat, key: read),
            .system(chat, .finished(duration: 90), at: read.end),
            .system(other, .finished(duration: 5), at: read.end),
            .words(chat, key: missing),
            .system(chat, .finished(duration: 40), at: missing.end),
        ]
        let rows = ControlRoomFeedRow.rows(items) { $0 == read }
        #expect(rows == [
            .item(.day(fixedNow)),
            .words(chat, key: read, finished: 90),
            .item(.system(other, .finished(duration: 5), at: read.end)),
            // Without words the turn shows its steps and system lines only.
            .item(.system(chat, .finished(duration: 40), at: missing.end)),
        ])
    }

    @Test func liveChatsGroupByProjectInOrder() {
        func chat(_ id: String, _ project: String) -> ControlRoomChat {
            ControlRoomChat(chat: FeedChat(sessionID: id, agent: .claudeCode, project: project, account: nil), title: nil, status: .idle, inTmux: false, lastActivity: fixedNow, preview: nil)
        }
        let groups = ControlRoomGroup.groups([chat("1", "Workdeck"), chat("2", "Workdeck"), chat("3", "api-server")])
        #expect(groups.map(\.project) == ["Workdeck", "api-server"])
        #expect(groups.map { $0.chats.map(\.id) } == [["1", "2"], ["3"]])
    }

    // MARK: The window

    @Test func theWindowRendersEmptyAndFull() async throws {
        let empty = ControlRoomFixture()
        let emptyController = empty.makeController()
        var checkedEmpty = false
        let emptyImage = try await ControlRoomHosting.draw(ControlRoomWindow(controller: emptyController), until: { emptyController.isOpen }) {
            // The window opened the controller's showing itself.
            #expect(emptyController.isOpen, "the window did not open the controller within 5 s")
            await emptyController.settle()
            #expect(ControlRoomSidebar.emptyLine(live: emptyController.live, isRail: false) == ControlRoomText.noAgents)
            #expect(ControlRoomFeedView.placeholder(for: emptyController) == ControlRoomText.emptyFeed)
            checkedEmpty = true
        }
        #expect(checkedEmpty && emptyImage.pixelsWide > 0)
        #expect(await ControlRoomHosting.poll { !emptyController.isOpen }, "closing the window did not end its showing within 5 s")

        let full = ControlRoomFixture()
        await full.fill()
        let controller = full.makeController()
        var checkedFull = false
        let image = try await ControlRoomHosting.draw(ControlRoomWindow(controller: controller), until: { controller.isOpen }) {
            #expect(controller.isOpen, "the window did not open the controller within 5 s")
            await controller.settle()
            #expect(controller.live.map(\.id) == ["review", "cx1", "migrate"])
            #expect(controller.ended.map(\.id) == ["settings"])
            #expect(ControlRoomGroup.groups(controller.live).map(\.project) == ["Workdeck", "api-server"])
            #expect(ControlRoomSidebar.emptyLine(live: controller.live, isRail: false) == nil)
            #expect(ControlRoomFeedView.placeholder(for: controller) == nil)
            checkedFull = true
        }
        #expect(checkedFull && image.pixelsWide > 0)
        // The window's showing ended with it.
        #expect(await ControlRoomHosting.poll { !controller.isOpen }, "closing the window did not end its showing within 5 s")
    }

    @Test func theFeedSaysNothingOnlyOnceLoaded() async {
        let controller = ControlRoomFixture().makeController()
        controller.isOpen = true
        // The kept days are being read: nothing is known to be empty yet.
        #expect(controller.isLoading)
        #expect(ControlRoomFeedView.placeholder(for: controller) == nil)
        await controller.settle()
        #expect(ControlRoomFeedView.placeholder(for: controller) == ControlRoomText.emptyFeed)
        controller.filter.needsYouOnly = true
        await controller.settle()
        #expect(ControlRoomFeedView.placeholder(for: controller) == ControlRoomText.nothingWaiting)
    }

    /// Renders the window for a look, light and dark, into the folder `WORKDECK_CONTROL_ROOM_RENDER` names (passed as
    /// `TEST_RUNNER_WORKDECK_CONTROL_ROOM_RENDER=<folder>`, run alone with `-only-testing`; add
    /// `TEST_RUNNER_WORKDECK_SCREENSHOTS=1` to draw as an active app). Without it nothing is rendered, and nothing is
    /// ever written into the repository.
    @Test(.enabled(if: ControlRoomHosting.renderFolder != nil))
    func renderTheWindowForALook() async throws {
        let folder = try #require(ControlRoomHosting.renderFolder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let size = CGSize(width: 1000, height: 680)
        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            let fixture = ControlRoomFixture()
            await fixture.fill()
            let controller = fixture.makeController()
            // The window opens the controller as it appears and closes it with the window.
            func window(_ name: String, _ filter: FeedFilter, _ state: ControlRoomWindowState = ControlRoomWindowState()) async throws {
                controller.filter = filter
                let view = ControlRoomWindow(controller: controller, initialState: state)
                try await ControlRoomHosting.render(view, size: size, dark: dark, to: folder.appending(path: "\(name)-\(suffix).png")) {
                    await controller.settle()
                }
            }
            try await window("everyone", FeedFilter(chat: nil, needsYouOnly: false))
            try await window("picked", FeedFilter(chat: "migrate", needsYouOnly: false), ControlRoomWindowState(showsEnded: true))
            try await window("needs-you", FeedFilter(chat: nil, needsYouOnly: true))
            try await window("review", FeedFilter(chat: "review", needsYouOnly: false))
            try await window("rail", FeedFilter(chat: nil, needsYouOnly: false), ControlRoomWindowState(isRail: true))
            // The list alone: drawn in the window, the sidebar's glass leaves it blank.
            controller.filter = FeedFilter(chat: nil, needsYouOnly: false)
            controller.isOpen = true
            await controller.settle()
            let sidebar = ControlRoomSidebar(controller: controller, state: .constant(ControlRoomWindowState(showsEnded: true)))
                .frame(width: 280, height: 560)
            try await ControlRoomHosting.render(sidebar, size: CGSize(width: 280, height: 560), dark: dark, to: folder.appending(path: "sidebar-\(suffix).png"))
            let rail = ControlRoomSidebar(controller: controller, state: .constant(ControlRoomWindowState(isRail: true)))
                .frame(width: ControlRoomWindow.railWidth, height: 560)
            try await ControlRoomHosting.render(rail, size: CGSize(width: ControlRoomWindow.railWidth, height: 560), dark: dark, to: folder.appending(path: "sidebar-rail-\(suffix).png"))
            controller.isOpen = false
            let emptyController = ControlRoomFixture().makeController()
            try await ControlRoomHosting.render(ControlRoomWindow(controller: emptyController), size: CGSize(width: 820, height: 520), dark: dark, to: folder.appending(path: "empty-\(suffix).png")) {
                await emptyController.settle()
            }
            emptyController.filter.needsYouOnly = true
            try await ControlRoomHosting.render(ControlRoomWindow(controller: emptyController), size: CGSize(width: 820, height: 520), dark: dark, to: folder.appending(path: "nothing-waiting-\(suffix).png")) {
                await emptyController.settle()
            }
        }
    }
}

/// A controller over temporary folders and fakes, as the controller's tests build it: three live chats in two
/// projects (one in Workdeck's tmux, one Codex, one waiting), an ended chat, and turns over two days.
@MainActor
final class ControlRoomFixture {
    let root = makeTemporaryDirectory()
    let lists = FakeLiveSessions()
    let source = FakeWordsSource()
    let tmux = FakeWorkdeckTmux()
    let calendar = Calendar.current
    let now: Date

    var claudeLive: URL { root.appending(path: "sessions") }
    var codexLive: URL { root.appending(path: "sessions-codex") }

    init() {
        now = Calendar.current.date(bySettingHour: 16, minute: 20, second: 0, of: fixedNow) ?? fixedNow
    }

    func makeController() -> ControlRoomController {
        let lists = lists
        let now = now
        return ControlRoomController(
            claudeSessions: { lists.claude },
            codexSessions: { lists.codex },
            historyDirectories: [
                .claudeCode: [claudeLive, ClaudeSessionStore.archiveDirectory(for: claudeLive)],
                .codex: [codexLive, ClaudeSessionStore.archiveDirectory(for: codexLive)],
            ],
            words: source,
            tmux: tmux,
            activateClaude: { _ in },
            activateCodex: { _ in },
            clock: { now },
            calendar: calendar,
            sleep: { _ in },
            dayChanges: { _ in }
        )
    }

    private func event(
        _ name: HookEventName, _ minutesAgo: TimeInterval, _ session: String, _ project: String,
        _ configure: (inout HookEvent) -> Void = { _ in }
    ) -> HookEvent {
        var event = HookEvent(time: now.addingTimeInterval(-minutesAgo * 60), name: name, sessionID: session)
        event.cwd = "/p/\(project)"
        configure(&event)
        return event
    }

    private func edit(_ minutesAgo: TimeInterval, _ session: String, _ project: String, file: String, added: Int, removed: Int, tool: String = "Edit") -> [HookEvent] {
        let id = "\(session)-\(minutesAgo)"
        return [
            event(.preToolUse, minutesAgo, session, project) { $0.tool = tool; $0.action = "\(tool) \(file)"; $0.toolUseID = id },
            event(.postToolUse, minutesAgo - 0.1, session, project) {
                $0.toolUseID = id
                $0.linesAdded = added
                $0.linesRemoved = removed
                $0.editedFile = file
            },
        ]
    }

    private func tool(_ minutesAgo: TimeInterval, _ session: String, _ project: String, _ tool: String, _ action: String) -> HookEvent {
        event(.preToolUse, minutesAgo, session, project) { $0.tool = tool; $0.action = action; $0.toolUseID = "\(session)-\(minutesAgo)" }
    }

    func fill() async {
        let day: TimeInterval = 24 * 60
        var claude: [HookEvent] = []
        var codex: [HookEvent] = []

        // Workdeck · Review screen polish: Claude Code, working, in Workdeck's tmux; a turn yesterday, one today.
        claude += [event(.userPromptSubmit, day + 50, "review", "Workdeck")]
        claude += [tool(day + 49, "review", "Workdeck", "Read", "Read ReviewScreen.swift")]
        claude += edit(day + 46, "review", "Workdeck", file: "ReviewScreen.swift", added: 42, removed: 3)
        claude += [tool(day + 44, "review", "Workdeck", "Bash", "Run the review tests")]
        claude += [event(.stop, day + 41, "review", "Workdeck")]
        await source.script("""
        ## Review screen

        I split the **diff** into `ReviewScreen` and `ReviewHunk`, so each hunk draws once.

        - Masked values stay masked in the copy.
        - The footer counts lines the same way the notch does.
        - Long hunks fold after 40 lines.

        All 61 tests pass. Next I would move the colors into `ScreenParts`.
        """, at: now.addingTimeInterval(-(day + 41) * 60))
        claude += [event(.userPromptSubmit, day + 20, "review", "Workdeck")]
        claude += [tool(day + 19, "review", "Workdeck", "Read", "Read ScreenParts.swift")]
        claude += [event(.interrupt, day + 18, "review", "Workdeck")]
        claude += [event(.userPromptSubmit, 25, "review", "Workdeck")]
        claude += [tool(24, "review", "Workdeck", "Read", "Read ScreenParts.swift")]
        claude += edit(22, "review", "Workdeck", file: "ScreenParts.swift", added: 8, removed: 1)
        claude += [tool(2, "review", "Workdeck", "Bash", "Build the app")]
        await source.setTitle("Review screen polish", for: "review")

        // api-server · Add last_seen and migrate: Claude Code on the "work" account, waiting for a permission.
        claude += [event(.userPromptSubmit, 40, "migrate", "api-server") { $0.instance = "work" }]
        claude += edit(36, "migrate", "api-server", file: "user.ts", added: 12, removed: 3)
        claude += edit(33, "migrate", "api-server", file: "0042_add_last_seen.sql", added: 20, removed: 0, tool: "Write")
        claude += [event(.notification, 3, "migrate", "api-server") { $0.notificationType = "permission_prompt"; $0.action = "Bash · Run npm run migrate" }]
        await source.script("The model and the migration are ready. May I run `npm run migrate` now?", at: now.addingTimeInterval(-3 * 60))
        await source.setTitle("Add last_seen and migrate", for: "migrate")

        // Workdeck, Codex, no title: idle after a finished turn.
        codex += [event(.userPromptSubmit, 130, "cx1", "Workdeck")]
        codex += [tool(129, "cx1", "Workdeck", "Bash", "Read NotchComposer.swift")]
        codex += edit(126, "cx1", "Workdeck", file: "NotchComposer.swift", added: 5, removed: 5, tool: "apply_patch")
        codex += [event(.stop, 120, "cx1", "Workdeck")]
        await source.script("Done: the composer no longer flashes twice when both agents alert at once.", at: now.addingTimeInterval(-120 * 60))

        // Workdeck · Settings over the CLI: ended yesterday.
        claude += [event(.userPromptSubmit, day + 200, "settings", "Workdeck")]
        claude += edit(day + 190, "settings", "Workdeck", file: "CLISettings.swift", added: 412, removed: 90)
        claude += edit(day + 170, "settings", "Workdeck", file: "SettingsScreen.swift", added: 200, removed: 50)
        claude += [event(.preCompact, day + 160, "settings", "Workdeck")]
        claude += [event(.stop, day + 150, "settings", "Workdeck")]
        await source.script("Finished: `/settings` reads and writes every setting the window has. 9 files, 61 tests pass.", at: now.addingTimeInterval(-(day + 150) * 60))
        claude += [event(.sessionEnd, day + 149, "settings", "Workdeck")]
        await source.setTitle("Settings over the CLI", for: "settings")

        for event in claude {
            writeSessionEvent(event, to: claudeLive)
        }
        for event in codex {
            writeSessionEvent(event, to: codexLive)
        }

        lists.claude = [
            session("review", project: "Workdeck", status: .working, minutesAgo: 2),
            session("migrate", project: "api-server", status: .waiting, minutesAgo: 3, instance: "work"),
        ]
        lists.codex = [session("cx1", project: "Workdeck", status: .idle, minutesAgo: 120, agent: .codex)]
        tmux.names = ["review": "review"]
    }

    private func session(_ id: String, project: String, status: SessionStatus, minutesAgo: TimeInterval, instance: String? = nil, agent: AgentKind = .claudeCode) -> ClaudeSession {
        let time = now.addingTimeInterval(-minutesAgo * 60)
        var session = ClaudeSession(id: id, cwd: "/p/\(project)", status: status, since: time, lastEventAt: time)
        session.agent = agent
        session.instance = instance
        return session
    }
}

/// Hosts a view in a titled window far off every screen.
@MainActor
enum ControlRoomHosting {
    nonisolated static var renderFolder: URL? {
        guard let path = ProcessInfo.processInfo.environment["WORKDECK_CONTROL_ROOM_RENDER"], !path.isEmpty else { return nil }
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    /// The height `view` lays out to, without drawing it.
    static func height(of view: some View) -> CGFloat {
        NSHostingView(rootView: view).fittingSize.height
    }

    /// Shows the view in a window, draws it with its title bar and toolbar, and closes the window (callers poll for
    /// what closing ends). `update` runs once `isShown` holds (polled, at most 5 s). For a look (`render`), `settle` is
    /// how long the view is given after it to draw, and the sidebar's glass is drawn too.
    static func draw(
        _ view: some View, size: CGSize = CGSize(width: 900, height: 600), dark: Bool = false, settle: Duration = .zero,
        forALook: Bool = false, until isShown: () -> Bool = { true }, update: () async -> Void = {}
    ) async throws -> NSBitmapImageRep {
        let shown = open(view, size: size, dark: dark)
        defer {
            // As a closed scene's window does, the content goes away.
            shown.window.close()
            shown.window.contentView = nil
        }
        await poll(until: isShown)
        await update()
        await pause(settle)
        spin(0.02)
        shown.host.layoutSubtreeIfNeeded()
        let frameView = shown.host.superview ?? shown.host
        guard let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else { throw RenderFailure() }
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        if forALook {
            drawGlassContent(of: frameView, into: rep, appearance: shown.window.appearance)
        }
        return rep
    }

    /// The height `view` takes at `width` in a window: once `isDone` holds, or after `timeout` (its own measures run
    /// after layout, so a single wait may be too short).
    static func fittingHeight(
        _ view: some View, width: CGFloat = 300, timeout: Duration = .seconds(5), until isDone: (CGFloat) -> Bool = { _ in true }
    ) async -> CGFloat {
        let host = NSHostingView(rootView: view.frame(width: width))
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: 400),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer {
            window.close()
            window.contentView = nil
        }
        let deadline = ContinuousClock.now + timeout
        while true {
            host.layoutSubtreeIfNeeded()
            let height = host.fittingSize.height
            if isDone(height) || ContinuousClock.now >= deadline {
                return height
            }
            try? await Task.sleep(for: .milliseconds(50))
            spin(0.02)
        }
    }

    /// `draw` into a PNG; with `WORKDECK_SCREENSHOTS=1` also set, as an active app draws (accent and title bar in color).
    static func render(_ view: some View, size: CGSize, dark: Bool, to url: URL, update: () async -> Void = {}) async throws {
        if ScreenshotRenderer.isEnabled {
            ActiveAppearance.install()
        }
        let rep = try await draw(view, size: size, dark: dark, settle: .seconds(1), forALook: true, update: update)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw RenderFailure() }
        try png.write(to: url)
    }

    struct RenderFailure: Error {}

    /// `cacheDisplay` leaves the sidebar's glass blank: its content is drawn on its own, over the window's background
    /// color, where the glass is. Moving the content out of the glass would break its layout.
    private static func drawGlassContent(of frameView: NSView, into rep: NSBitmapImageRep, appearance: NSAppearance?) {
        func glasses(_ view: NSView) -> [NSGlassEffectView] {
            (view as? NSGlassEffectView).map { [$0] } ?? view.subviews.flatMap(glasses)
        }
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        (appearance ?? NSAppearance.currentDrawing()).performAsCurrentDrawingAppearance {
            for glass in glasses(frameView) {
                guard let content = glass.contentView, let drawn = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { continue }
                content.cacheDisplay(in: content.bounds, to: drawn)
                var rect = frameView.convert(content.bounds, from: content)
                // The bitmap's origin is at the bottom left.
                if frameView.isFlipped {
                    rect.origin.y = frameView.bounds.height - rect.maxY
                }
                NSColor.windowBackgroundColor.setFill()
                rect.fill()
                drawn.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        }
    }

    private static func open(_ view: some View, size: CGSize, dark: Bool) -> (window: NSWindow, host: NSView) {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        let host = NSHostingView(rootView: view
            .environment(\.colorScheme, dark ? .dark : .light)
            .transaction { $0.disablesAnimations = true })
        host.sceneBridgingOptions = [.toolbars, .title]
        host.appearance = appearance
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.title = ControlRoomText.title
        window.toolbarStyle = .unified
        window.appearance = appearance
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        return (window, host)
    }

    /// Lets layout, `onAppear` and the controller's tasks run until `condition` holds, at most `timeout`; whether it
    /// held.
    @discardableResult
    static func poll(timeout: Duration = .seconds(5), until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(10))
            spin(0.01)
        }
        return true
    }

    /// Lets layout and the controller's tasks run for `duration`.
    private static func pause(_ duration: Duration) async {
        let end = ContinuousClock.now + duration
        while ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(50))
            spin(0.02)
        }
    }

    /// Lets AppKit lay out and draw; tasks that left the main actor come back only while `settle` waits.
    private static func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

}
