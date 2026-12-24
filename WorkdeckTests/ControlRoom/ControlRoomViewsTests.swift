import AppKit
import SwiftUI
import Testing
@testable import Workdeck

@MainActor
struct ControlRoomViewsTests {
    private func step(
        _ summary: String, _ kind: FeedStepKind = .other, files: [String] = [], added: Int? = nil, removed: Int? = nil,
        minute: TimeInterval = 0
    ) -> FeedStep {
        FeedStep(summary: summary, kind: kind, files: files, added: added, removed: removed, at: fixedNow.addingTimeInterval(minute * 60))
    }

    private func row(status: SessionStatus? = .idle, title: String?, project: String = "api-server") -> ControlRoomChat {
        ControlRoomChat(
            chat: FeedChat(sessionID: "s1", agent: .codex, project: project, account: nil),
            title: title,
            status: status,
            tmuxSession: nil,
            lastActivity: fixedNow,
            preview: nil
        )
    }

    /// fixedNow is 12:00 here.
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private let review = ControlRoomPlace(project: "Workdeck", title: "Review screen polish")

    // MARK: Text rules

    @Test func timesAreHoursAndMinutes() {
        #expect(ControlRoomText.clock(fixedNow, calendar: utc) == "12:00")
        #expect(ControlRoomText.clock(fixedNow.addingTimeInterval(-(2 * 3600 + 55 * 60)), calendar: utc) == "09:05")
        #expect(ControlRoomText.clock(fixedNow.addingTimeInterval(12 * 3600 - 60), calendar: utc) == "23:59")
    }

    @Test func tagsReadAndColorAsSpecified() {
        #expect(ControlRoomTag.finished(50 * 60).text == "finished in 50m")
        #expect(ControlRoomTag.finished(65 * 60).text == "finished in 1h 5m")
        #expect(ControlRoomTag.needsYou.text == "needs you")
        #expect(ControlRoomTag.answered.text == "answered")
        #expect(ControlRoomTag.finished(45).tint == .green)
        #expect(ControlRoomTag.needsYou.tint == .orange)
        #expect(ControlRoomTag.answered.tint == .secondary)
        #expect(ControlRoomTag.needs(answered: false) == .needsYou)
        #expect(ControlRoomTag.needs(answered: true) == .answered)
    }

    @Test func coloredTextReadsOnALightWindow() throws {
        func linear(_ component: CGFloat) -> CGFloat {
            component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        func luminance(_ color: NSColor) throws -> CGFloat {
            let srgb = try #require(color.usingColorSpace(.sRGB))
            return 0.2126 * linear(srgb.redComponent) + 0.7152 * linear(srgb.greenComponent) + 0.0722 * linear(srgb.blueComponent)
        }
        /// Against the light window's white.
        func contrastOnWhite(_ color: NSColor) throws -> CGFloat {
            1.05 / (try luminance(color) + 0.05)
        }
        func system(_ color: NSColor, in appearance: NSAppearance) throws -> NSColor {
            var resolved: NSColor?
            appearance.performAsCurrentDrawingAppearance { resolved = color.usingColorSpace(.sRGB) }
            return try #require(resolved)
        }
        let light = try #require(NSAppearance(named: .aqua))
        let dark = try #require(NSAppearance(named: .darkAqua))
        for base in [NSColor.systemGreen, .systemOrange, .systemRed, .systemBlue] {
            // The system's green and orange read at about 2:1 on white: as text they are darkened to 4.5:1 or better,
            // further with Increase Contrast (whose appearance cannot be made by name: its darkening is checked).
            let onLight = try contrastOnWhite(ControlRoomTextColor.resolved(base, in: light))
            #expect(onLight >= 4.5, "\(base) reads at \(onLight):1")
            let increased = ControlRoomTextColor.darkened(try system(base, in: light), by: ControlRoomTextColor.darkening(for: .accessibilityHighContrastAqua))
            #expect(try contrastOnWhite(increased) >= 7)
            // On a dark window, as the system draws it.
            let onDark = try #require(ControlRoomTextColor.resolved(base, in: dark).usingColorSpace(.sRGB))
            let expected = try system(base, in: dark)
            #expect(abs(onDark.redComponent - expected.redComponent) < 0.001)
            #expect(abs(onDark.greenComponent - expected.greenComponent) < 0.001)
            #expect(abs(onDark.blueComponent - expected.blueComponent) < 0.001)
        }
        // A repository's name in its list color reads on a light window too (the user, 2026-12-16).
        #expect(RepositoryColor.textPalette.count == RepositoryColor.palette.count)
        for color in RepositoryColor.textPalette {
            let onLight = try contrastOnWhite(system(color, in: light))
            #expect(onLight >= 4.5, "\(color) reads at \(onLight):1")
        }
        #expect(ControlRoomTextColor.darkening(for: .aqua) == ControlRoomTextColor.lightDarkening)
        #expect(ControlRoomTextColor.darkening(for: .accessibilityHighContrastAqua) > ControlRoomTextColor.lightDarkening)
        #expect(ControlRoomTextColor.darkening(for: .darkAqua) == 0)
        #expect(ControlRoomTextColor.darkening(for: .accessibilityHighContrastDarkAqua) == 0)
        #expect(try contrastOnWhite(system(.systemGreen, in: light)) < 3)
        // The colors the views draw follow the appearance they are drawn in.
        let drawnOnLight = try system(ControlRoomTextColor.orange, in: light)
        let drawnOnDark = try system(ControlRoomTextColor.orange, in: dark)
        #expect(try abs(luminance(drawnOnLight) - luminance(ControlRoomTextColor.resolved(.systemOrange, in: light))) < 0.001)
        #expect(try abs(luminance(drawnOnDark) - luminance(system(.systemOrange, in: dark))) < 0.001)
    }

    @Test func messageLinesNameTheChatOnlyInEveryone() {
        // Everyone: project › title · tag · time; a chat: tag · time.
        #expect(ControlRoomMessageLine(place: review, tag: .finished(50 * 60), time: "15:39").text
            == "Workdeck › Review screen polish · finished in 50m · 15:39")
        #expect(ControlRoomMessageLine(place: nil, tag: .finished(50 * 60), time: "15:39").text == "finished in 50m · 15:39")
        let migrate = ControlRoomPlace(project: "api-server", title: "Add last_seen and migrate")
        #expect(ControlRoomMessageLine(place: migrate, tag: .needsYou, time: "16:17").text == "api-server › Add last_seen and migrate · needs you · 16:17")
        #expect(ControlRoomMessageLine(place: nil, tag: .answered, time: "15:32").text == "answered · 15:32")
        #expect(ControlRoomMessageLine(place: nil, tag: nil, time: "15:32").text == "15:32")
        // A chat without a title of its own is named by its project alone.
        for title in [nil, "  ", "Workdeck"] as [String?] {
            #expect(ControlRoomPlace(project: "Workdeck", title: title).text == "Workdeck")
        }
        // VoiceOver hears words, not arrows.
        #expect(ControlRoomMessageLine(place: review, tag: .finished(50 * 60), time: "15:39").spoken
            == "Review screen polish in Workdeck, finished in 50m, 15:39")
        #expect(ControlRoomMessageLine(place: nil, tag: .needsYou, time: "16:17").spoken == "needs you, 16:17")
        // Titles are display-only: the descriptions and mirrors leave them out.
        let line = ControlRoomMessageLine(place: review, tag: .needsYou, time: "16:17")
        let caption = ControlRoomYouCaption(place: review, time: "15:30")
        let event = ControlRoomEventRow.system(.interrupted, at: fixedNow, place: review, calendar: utc)
        for described in [String(describing: line), String(describing: caption), String(describing: event), String(describing: review)] {
            #expect(!described.contains("Review screen"))
        }
        for value in [line, caption, event, review] as [Any] {
            var dumped = ""
            dump(value, to: &dumped)
            #expect(!dumped.contains("Review screen"))
        }
    }

    @Test func theYouCaptionNamesTheChatOnlyInEveryone() {
        #expect(ControlRoomYouCaption(place: review, time: "15:30").text == "you → Workdeck › Review screen polish · 15:30")
        #expect(ControlRoomYouCaption(place: nil, time: "15:30").text == "you · 15:30")
        #expect(ControlRoomYouCaption(place: ControlRoomPlace(project: "Workdeck", title: nil), time: "13:00").text == "you → Workdeck · 13:00")
        #expect(ControlRoomYouCaption(place: review, time: "15:30").spoken == "You to Review screen polish in Workdeck, 15:30")
        #expect(ControlRoomYouCaption(place: nil, time: "15:30").spoken == "You, 15:30")
    }

    @Test func theSentCaptionSaysWhoItWentTo() {
        let names = ["a": "Review screen polish", "b": "new chat"]
        func caption(_ address: SentAddress) -> ControlRoomSentCaption {
            ControlRoomSentCaption(to: address, time: "20:14") { names[$0] ?? "new chat" }
        }
        // 0K: `@all` with how many chats it was tried in, or the chats picked, by name; `you` in the chat's own feed.
        #expect(caption(.all(count: 4)).text == "you → @all · 4 chats · 20:14")
        #expect(caption(.all(count: 1)).text == "you → @all · 1 chat · 20:14")
        #expect(caption(.chats(["a", "b"])).text == "you → Review screen polish, new chat · 20:14")
        #expect(caption(.chat).text == "you · 20:14")
        #expect(caption(.all(count: 4)).spoken == "You to all 4 chats, 20:14")
        #expect(caption(.chats(["a", "b"])).spoken == "You to Review screen polish, new chat, 20:14")
        #expect(caption(.chat).spoken == "You, 20:14")
        // Names are display-only.
        let named = caption(.chats(["a"]))
        #expect(!String(describing: named).contains("Review"))
        var dumped = ""
        dump(named, to: &dumped)
        #expect(!dumped.contains("Review"))
    }

    @Test func notSentLineListsReasons() {
        #expect(NotSentReason.allCases.map(ControlRoomText.notSentReason) == [
            "waiting for you", "not in Workdeck's tmux", "ended", "could not be reached", "busy in its terminal",
            "something is typed in its terminal",
        ])
        let chats = [
            "a": ControlRoomSentChat(project: "api-server", name: "Add last_seen"),
            "d": ControlRoomSentChat(project: "docs-site", name: "new chat"),
            "r": ControlRoomSentChat(project: "Workdeck", name: "Review screen polish"),
        ]
        func line(_ result: SendResult) -> ControlRoomNotSentLine? {
            ControlRoomNotSentLine(result) { chats[$0] ?? ControlRoomSentChat(project: nil, name: "new chat") }
        }
        // 0K: each chat that did not get it, as `project › name — reason`, in the order they were done.
        #expect(line(SendResult(sent: ["r"], notSent: [("a", .waitingForYou), ("d", .notInTmux)]))?.text
            == "Not sent: api-server › Add last_seen — waiting for you · docs-site › new chat — not in Workdeck's tmux")
        #expect(line(SendResult(sent: [], notSent: [("r", .busy), ("a", .somethingTyped), ("gone", .ended), ("d", .couldNotBeReached)]))?.text
            == "Not sent: Workdeck › Review screen polish — busy in its terminal · api-server › Add last_seen — something is typed in its terminal"
            + " · new chat — ended · docs-site › new chat — could not be reached")
        // Nothing while nothing was skipped, also before any chat is done.
        #expect(line(SendResult(sent: ["r"])) == nil)
        #expect(line(SendResult()) == nil)
        // A row names its chat by its title on one line, else `new chat`.
        #expect(ControlRoomSentChat(row(title: "Add last_seen\n  and migrate")) == ControlRoomSentChat(project: "api-server", name: "Add last_seen and migrate"))
        #expect(ControlRoomSentChat(row(title: " ")) == ControlRoomSentChat(project: "api-server", name: "new chat"))
        #expect(ControlRoomSentChat(nil) == ControlRoomSentChat(project: nil, name: "new chat"))
        // Names are display-only.
        let shown = line(SendResult(sent: [], notSent: [("r", .busy)]))
        #expect(!String(describing: shown as Any).contains("Review"))
        var dumped = ""
        dump(shown, to: &dumped)
        #expect(!dumped.contains("Review"))
    }

    @Test func aSentMessageIsTheYouBubbleWithItsNotSentLine() {
        let controller = ControlRoomFixture().makeController()
        let text = "Commit what you have before 21:00, please."
        let at = utc.date(bySettingHour: 20, minute: 14, second: 0, of: fixedNow) ?? fixedNow
        var message = SentMessage(id: 1, text: text, to: .all(count: 4), feed: .everyone, sessionIDs: ["a", "b"], at: at)
        func size(_ message: SentMessage, everyone: Bool = true) -> CGSize {
            ControlRoomHosting.size(of: ControlRoomMessage(row: .item(.sent(message)), controller: controller, chats: [:], showsChat: everyone))
        }
        let bubble = ControlRoomHosting.size(of: ControlRoomYouBubble(prompt: AgentWords(text: text)))
        let caption = ControlRoomHosting.size(of: ControlRoomSentCaptionView(
            caption: ControlRoomSentCaption(to: .all(count: 4), time: ControlRoomText.clock(at, calendar: .current)) { _ in "new chat" }
        ))
        // The text in the "You" bubble under its caption, as a prompt shows.
        #expect(bubble.width > caption.width)
        #expect(size(message).width == bubble.width)
        #expect(size(message).height == caption.height + ControlRoomMessage.captionSpacing + bubble.height)
        // Under it, once a chat was skipped, one more line.
        message.result = SendResult(sent: ["a"], notSent: [("b", .waitingForYou)])
        #expect(size(message).height > caption.height + ControlRoomMessage.captionSpacing + bubble.height + 8)
        // In the chat's own feed the caption is `you · time`: narrower than `you → @all · 4 chats · time`.
        let own = SentMessage(id: 2, text: "Ship", to: .chat, feed: .chat("a"), sessionIDs: ["a"], at: at)
        let ownCaption = ControlRoomHosting.size(of: ControlRoomSentCaptionView(
            caption: ControlRoomSentCaption(to: .chat, time: ControlRoomText.clock(at, calendar: .current)) { _ in "" }
        ))
        #expect(ownCaption.width < caption.width)
        #expect(size(own, everyone: false).width == max(ownCaption.width, ControlRoomHosting.size(of: ControlRoomYouBubble(prompt: AgentWords(text: "Ship"))).width))
    }

    @Test func aStepsGroupIsOneEventRow() {
        let steps = [
            step("Read RateLimiter.swift", .read),
            step("Edit RateLimiter.swift", .edit, files: ["RateLimiter.swift"], added: 10, removed: 2, minute: 1),
            step("Edit RateLimiter.swift", .edit, files: ["RateLimiter.swift"], added: 2, removed: 1, minute: 2),
        ]
        // <latest step> · N steps · +A −R, at the latest step's time with its kind's symbol.
        let group = ControlRoomEventRow.group(steps, calendar: utc)
        #expect(group.time == "12:02")
        #expect(group.symbol == "pencil")
        #expect(group.tint == .blue)
        #expect(group.text == "Edit RateLimiter.swift · 3 steps")
        #expect(group.counts == ControlRoomCounts(added: 12, removed: 3))
        #expect(group.line == "Edit RateLimiter.swift · 3 steps · +12 \u{2212}3")
        #expect(group.place == nil)
        // The count stands apart from the latest step's summary, so it can roll as steps come (spec §12.8).
        #expect(group.lead == "Edit RateLimiter.swift" && group.stepCount == 3)
        #expect(ControlRoomEventRow.step(steps[0], calendar: utc).stepCount == nil)
        // No step with counts: none shown.
        let commands = [step("Read Package.swift", .read), step("Run the tests", .command, minute: 3)]
        let plain = ControlRoomEventRow.group(commands, calendar: utc)
        #expect(plain.line == "Run the tests · 2 steps")
        #expect(plain.symbol == "terminal" && plain.tint == .secondary && plain.time == "12:03")
        // One step is a row of its own: no "1 step".
        #expect(ControlRoomEventRow.group([steps[1]], calendar: utc) == ControlRoomEventRow.step(steps[1], calendar: utc))
    }

    @Test func eachExpandedStepHasItsOwnTimeAndSymbol() {
        let edit = ControlRoomEventRow.step(step("Edit RateLimiter.swift", .edit, files: ["RateLimiter.swift"], added: 3, removed: 1, minute: 7), calendar: utc)
        #expect(edit.time == "12:07" && edit.symbol == "pencil" && edit.tint == .blue)
        #expect(edit.line == "Edit RateLimiter.swift · +3 \u{2212}1")
        #expect(edit.counts?.addedText == "+3" && edit.counts?.removedText == "\u{2212}1")
        // Files its summary does not name follow it; counts of zero still show.
        let patch = ControlRoomEventRow.step(step("apply_patch", .edit, files: ["a.swift", "b.swift"], added: 5, removed: 0, minute: 8), calendar: utc)
        #expect(patch.line == "apply_patch · a.swift, b.swift · +5 \u{2212}0")
        let command = ControlRoomEventRow.step(step("Run the tests", .command, minute: 9), calendar: utc)
        #expect(command.line == "Run the tests" && command.counts == nil && command.symbol == "terminal" && command.time == "12:09")
        #expect(ControlRoomEventRow.step(step("Explore the limiter", .subagent), calendar: utc).symbol == "person.2")
    }

    @Test func aListedStepShowsItsKindAndSummaryOnly() {
        // Under its group a step has its kind's symbol and its summary: no time, no counts (the user, 2026-12-16).
        let edit = ControlRoomEventRow.listed(step("Edit RateLimiter.swift", .edit, files: ["RateLimiter.swift"], added: 3, removed: 1, minute: 7))
        #expect(edit.time.isEmpty && edit.counts == nil && edit.stepCount == nil && edit.place == nil)
        #expect(edit.symbol == "pencil" && edit.tint == .blue)
        #expect(edit.line == "Edit RateLimiter.swift")
        // Files its summary does not name still follow it.
        let patch = ControlRoomEventRow.listed(step("apply_patch", .edit, files: ["a.swift", "b.swift"], added: 5, removed: 0, minute: 8))
        #expect(patch.line == "apply_patch · a.swift, b.swift")
        #expect(ControlRoomEventRow.listed(step("Run the tests", .command, minute: 9)).symbol == "terminal")
    }

    @Test func aStepsGroupTellsVoiceOverWhetherItIsOpen() {
        #expect(ControlRoomText.expansion(true) == "expanded")
        #expect(ControlRoomText.expansion(false) == "collapsed")
    }

    @Test func systemLinesAreEventRows() {
        func row(_ line: FeedSystemLine, place: ControlRoomPlace? = nil) -> ControlRoomEventRow {
            ControlRoomEventRow.system(line, at: fixedNow.addingTimeInterval(-60), place: place, calendar: utc)
        }
        let expected: [(FeedSystemLine, String, ControlRoomTint, String)] = [
            (.compacting, "arrow.down.right.and.arrow.up.left", .cyan, "Compacting"),
            (.interrupted, "stop.circle", .secondary, "Interrupted"),
            (.failed, "exclamationmark.triangle", .red, "Failed"),
            (.ended, "xmark.circle", .secondary, "Ended"),
            (.limit("5-hour limit at 80% · main"), "gauge.with.dots.needle.67percent", .orange, "5-hour limit at 80% · main"),
            (.finished(duration: 600), "checkmark.circle", .green, "Finished in 10m"),
        ]
        for (line, symbol, tint, text) in expected {
            let event = row(line)
            #expect(event.time == "11:59", "\(line)")
            #expect(event.symbol == symbol, "\(line)")
            #expect(event.tint == tint, "\(line)")
            #expect(event.text == text && event.line == text, "\(line)")
            #expect(event.counts == nil)
            #expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil, "\(symbol)")
        }
        // Everyone names the chat first.
        #expect(row(.interrupted, place: review).line == "Workdeck › Review screen polish · Interrupted")
    }

    @Test func theHeaderSaysWhatIsShown() {
        #expect(ControlRoomText.everyoneSummary(live: 3, waiting: 1) == "3 chats · 1 waiting")
        #expect(ControlRoomText.everyoneSummary(live: 1, waiting: 0) == "1 chat")
        #expect(ControlRoomText.everyoneSummary(live: 0, waiting: 0) == nil)
        let migrate = FeedChat(sessionID: "migrate", agent: .claudeCode, project: "api-server", account: "work")
        #expect(ControlRoomText.chatSubtitle(migrate, state: .live(.waiting)) == "api-server · Claude Code · work · waiting for you")
        #expect(ControlRoomText.chatSubtitle(migrate, state: .ended) == "api-server · Claude Code · work · ended")
        let codex = FeedChat(sessionID: "cx1", agent: .codex, project: "Workdeck", account: nil)
        #expect(ControlRoomText.chatSubtitle(codex, state: .live(.idle)) == "Workdeck · Codex · idle")
        // The repository's tile shows its initial.
        #expect(ControlRoomText.initial("api-server") == "A")
        #expect(ControlRoomText.initial("Workdeck") == "W")
        #expect(ControlRoomText.initial("_tools") == "T")
        #expect(ControlRoomText.initial("") == "?")
    }

    @Test func theAllCapsuleShowsInAChatAndPicksEveryone() {
        #expect(ControlRoomFeedHeader.actions(filter: FeedFilter(chat: nil, needsYouOnly: false), isLive: false).isEmpty)
        #expect(ControlRoomFeedHeader.actions(filter: FeedFilter(chat: "migrate", needsYouOnly: false), isLive: true) == [.all, .open])
        #expect(ControlRoomFeedHeader.actions(filter: FeedFilter(chat: "settings", needsYouOnly: false), isLive: false) == [.all])
        // All returns to Everyone and leaves the "Needs you" filter as it is.
        let controller = ControlRoomFixture().makeController()
        controller.filter = FeedFilter(chat: "migrate", needsYouOnly: true)
        ControlRoomFeedHeader.showEveryone(controller)
        #expect(controller.filter == FeedFilter(chat: nil, needsYouOnly: true))
    }

    @Test func bubblesTakeAtMostMostOfTheWidth() {
        #expect(ControlRoomSideLayout.limit(for: 500) == 425)
        #expect(ControlRoomSideLayout.limit(for: 2_000) == ControlRoomSideLayout.maxWidth)
        #expect(ControlRoomSideLayout.limit(for: nil) == ControlRoomSideLayout.maxWidth)
        // Event rows sit closer together than messages.
        let chat = FeedChat(sessionID: "s1", agent: .claudeCode, project: "Workdeck", account: nil)
        let compacting = ControlRoomFeedRow.item(.system(chat, .compacting, at: fixedNow))
        let steps = ControlRoomFeedRow.item(.steps(chat, steps: [step("Read a.swift")], since: fixedNow, at: fixedNow))
        let you = ControlRoomFeedRow.item(.you(chat, at: fixedNow))
        #expect(ControlRoomFeedRow.spacing(after: nil, before: you) == 0)
        #expect(ControlRoomFeedRow.spacing(after: steps, before: compacting) < ControlRoomFeedRow.spacing(after: you, before: steps))
        #expect(ControlRoomFeedRow.spacing(after: compacting, before: you) == ControlRoomFeedRow.spacing(after: you, before: steps))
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

    @Test func cutWordsAreAsWideAsTheWholeText() {
        // Short lines, then one far wider past the cut: the measures take the width the words are offered, not the
        // cut text's, so the whole text is measured as it opens and the bubble keeps its width.
        let text = (1...6).map { "Line \($0)" }.joined(separator: "\n") + "\nA line much wider than any of the six before it."
        // Text as written, a prompt's here; a reply drawn from its Markdown has its own test.
        let cut = ControlRoomHosting.size(of: ControlRoomWords(text: text, look: .prompt)).width
        let whole = ControlRoomHosting.size(of: ControlRoomWordsText(plain: text, isExpanded: true)).width
        let six = ControlRoomHosting.size(of: ControlRoomWordsText(plain: text, isExpanded: false)).width
        #expect(six < whole - 100)
        #expect(abs(cut - whole) <= 1, "cut \(cut), whole \(whole)")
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

    /// Show more on long words at the bottom crashed the app (the user, 2026-12-16): a scroll to the bottom while the
    /// words' height moved, the lazy stack answering each with another height.
    @Test func aRowMovingHoldsTheFeedStill() {
        var follow = ControlRoomScrollFollow()
        func scrolls(_ new: ControlRoomScrollEdges) -> Bool {
            follow.take(new)
        }
        _ = follow.take(view(at: 200, height: 800, bottom: true))
        follow.hold()
        // The words grow and the lazy stack's heights come and go: no scroll after any of them.
        #expect(!scrolls(view(at: 200, height: 900, bottom: true, end: false)))
        #expect(!scrolls(view(at: 200, height: 800, bottom: true)))
        #expect(!scrolls(view(at: 300, height: 1400, bottom: true, end: false)))
        // Done, the view still on the bottom (the scroll view kept it there): following again.
        _ = follow.take(view(at: 600, height: 1400, bottom: true))
        follow.release()
        #expect(follow.isFollowing)
        #expect(scrolls(view(at: 600, height: 1500)))
    }

    @Test func aRowThatLeftTheBottomBelowStopsTheFollowing() {
        var follow = ControlRoomScrollFollow()
        func scrolls(_ new: ControlRoomScrollEdges) -> Bool {
            follow.take(new)
        }
        _ = follow.take(view(at: 200, height: 800, bottom: true))
        follow.hold()
        // The words opened down from where they were read: the bottom is below the view now, as if scrolled up.
        #expect(!scrolls(view(at: 200, height: 1400)))
        follow.release()
        #expect(!follow.isFollowing)
        #expect(!scrolls(view(at: 200, height: 1500)))
        // `↓ N new` during a hold leaves it: the row's height still moves, so no scroll follows until it ends.
        follow.hold()
        follow.showNewest()
        #expect(follow.isHeld)
        #expect(!scrolls(view(at: 200, height: 1600)))
        // The jump landed on the bottom meanwhile, and the row grew on: still held.
        #expect(!scrolls(view(at: 1000, height: 1700, bottom: true, end: false)))
        // Done on the bottom: following again.
        follow.release()
        #expect(follow.isFollowing && !follow.isHeld)
        #expect(scrolls(view(at: 1000, height: 1800)))
        // Done off the bottom (more came than the view holds): not following, as after a scroll of the user's.
        follow.hold()
        follow.showNewest()
        #expect(!scrolls(view(at: 600, height: 2000)))
        follow.release()
        #expect(!follow.isFollowing)
    }

    @Test func anOptionsHintStaysInsideTheFeed() {
        let hint = CGSize(width: 200, height: 40)
        /// The scroll view's visible bounds in the hint's coordinates, for a capsule at `x`, `y` in a view `width` wide.
        func scrollView(capsuleAt x: CGFloat, _ y: CGFloat, width: CGFloat = 600, height: CGFloat = 500) -> CGRect {
            CGRect(x: -x, y: -y, width: width, height: height)
        }
        func offset(_ bounds: CGRect?, topInset: CGFloat? = 50) -> CGSize {
            ControlRoomHintPlacement.offset(hint: hint, scrollView: bounds, capsuleHeight: 22, topInset: topInset)
        }
        let above = -(hint.height + ControlRoomHintPlacement.gap)
        let below = 22 + ControlRoomHintPlacement.gap
        // Room on every side: above the capsule, from its leading edge.
        #expect(offset(scrollView(capsuleAt: 100, 300)) == CGSize(width: 0, height: above))
        // Near the trailing edge: moved left, to end 8 points inside it.
        #expect(offset(scrollView(capsuleAt: 500, 300)) == CGSize(width: 600 - 8 - 200 - 500, height: above))
        // A view narrower than the hint: from 8 points inside the leading edge, whatever the trailing edge cuts.
        #expect(offset(scrollView(capsuleAt: 30, 300, width: 150)) == CGSize(width: 8 - 30, height: above))
        // Above, it would lie under the header: below the capsule.
        #expect(offset(scrollView(capsuleAt: 100, 80)) == CGSize(width: 0, height: below))
        #expect(offset(scrollView(capsuleAt: 100, 50 + 40 + 6)) == CGSize(width: 0, height: above))
        // Outside the feed it stays above; outside a scroll view as laid out.
        #expect(offset(scrollView(capsuleAt: 100, 10), topInset: nil) == CGSize(width: 0, height: above))
        #expect(offset(nil) == CGSize(width: 0, height: above))
    }

    @Test func theSameFeedsHoldIsEqual() {
        let feed = ControlRoomFeedArrivals()
        let other = ControlRoomFeedArrivals()
        var calls: [CGFloat] = []
        let first = ControlRoomHold(owner: ObjectIdentifier(feed)) { calls.append($0) }
        let again = ControlRoomHold(owner: ObjectIdentifier(feed)) { _ in }
        // Made again on the next pass of the same feed: equal, so the rows that read it do not run again.
        #expect(first == again)
        #expect(first != ControlRoomHold(owner: ObjectIdentifier(other)) { _ in })
        #expect(first != ControlRoomHold.none && ControlRoomHold.none == ControlRoomHold.none)
        first(rising: 12)
        #expect(calls == [12])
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

    /// Their scroll stopped a few points above the end, and SwiftUI never said that it is over.
    @Test func aScrollThatRestsWithinTheSlackIsOver() {
        var follow = ControlRoomScrollFollow()
        let start = ContinuousClock.now
        func scrolls(_ new: ControlRoomScrollEdges, after seconds: Double) -> Bool {
            follow.take(new, now: start + .seconds(seconds))
        }
        _ = follow.take(view(at: 300, height: 1000, bottom: true), now: start)
        follow.userScrolling(true)
        #expect(!scrolls(view(at: 290, height: 1000, bottom: true, end: false), after: 1))
        // It may still be under way: what arrives waits, however often.
        #expect(!scrolls(view(at: 290, height: 1100), after: 2))
        #expect(!scrolls(view(at: 290, height: 1200), after: 3))
        // Still where it was for long: the next words are followed.
        #expect(scrolls(view(at: 290, height: 1300), after: 5))
        #expect(!scrolls(view(at: 600, height: 1300, bottom: true), after: 5.1))
        #expect(scrolls(view(at: 600, height: 1400), after: 5.2))

        // One that rests above the bottom goes on holding it.
        _ = follow.take(view(at: 700, height: 1400, bottom: true), now: start + .seconds(6))
        #expect(!scrolls(view(at: 699.5, height: 1500), after: 7))
        #expect(!scrolls(view(at: 699.5, height: 1600), after: 60))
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

    /// The message field grows a line, or an ended chat's bar takes its place: the content and the offset are as they were,
    /// and the newest lines would lie under it.
    @Test func aGrowingMessageFieldKeepsTheEndInView() {
        var follow = ControlRoomScrollFollow()
        func scrolls(_ new: ControlRoomScrollEdges) -> Bool {
            follow.take(new)
        }
        _ = follow.take(view(at: 200, height: 800, bottom: true))
        // A line, then more than the slack at once.
        #expect(scrolls(view(at: 200, height: 800, bottom: true, end: false)))
        #expect(!scrolls(view(at: 217, height: 800, bottom: true)))
        #expect(scrolls(view(at: 217, height: 800)))
        // Once: a scroll that does not land is not asked for again and again.
        #expect(!scrolls(view(at: 217, height: 800)))
        #expect(!scrolls(view(at: 302, height: 800, bottom: true)))
        // It shrinks: nothing to do.
        #expect(!scrolls(view(at: 302, height: 800, bottom: true)))
        // The feed is held, the user scrolls, or they had scrolled up: it stays.
        #expect(follow.keepsEnd)
        follow.hold()
        #expect(!scrolls(view(at: 302, height: 800)) && !follow.keepsEnd)
        _ = follow.take(view(at: 387, height: 800, bottom: true))
        follow.release()
        follow.userScrolling(true)
        #expect(!scrolls(view(at: 387, height: 800, bottom: true, end: false)) && !follow.keepsEnd)
        #expect(!scrolls(view(at: 100, height: 800)))
        follow.userScrolling(false)
        #expect(!scrolls(view(at: 100, height: 800)) && !follow.keepsEnd)
    }

    @Test func aGrowingMessageFieldCoversNoWords() async throws {
        try await ScrolledFeed().show { feed in
            let before = feed.foot
            for lines in 2...5 {
                await feed.type((1...lines).map { "line \($0)" }.joined(separator: "\n"))
                #expect(feed.isAtEnd, "\(feed.below) pt of the newest message lie under the field of \(lines) lines")
            }
            #expect(feed.foot > before + 50, "the field did not grow: \(before) to \(feed.foot)")
            await feed.message("The next one")
            #expect(feed.isAtEnd)
            // Scrolled up, the feed stays where it is read.
            await feed.type("")
            await feed.scroll(by: -300)
            let below = feed.below - feed.foot
            await feed.type("one\ntwo\nthree")
            #expect(abs(feed.below - feed.foot - below) < 1)
        }
    }

    @Test func aClickOnNewBelowFollowsTheBottomAgain() {
        var follow = ControlRoomScrollFollow()
        func scrolls(_ new: ControlRoomScrollEdges) -> Bool {
            follow.take(new)
        }
        _ = follow.take(view(at: 1200, height: 2000, bottom: true))
        // The user wheels up and lets go there: growth leaves the view alone.
        follow.userScrolling(true)
        #expect(!scrolls(view(at: 400, height: 2000)))
        follow.userScrolling(false)
        #expect(!follow.isFollowing)
        #expect(!scrolls(view(at: 400, height: 2100)))
        // `↓ N new`: the feed jumps to the first new message; following waits for where it lands.
        follow.showNewest()
        #expect(!follow.isFollowing && !follow.growthWaits)
        // What came fits in the view: the jump lands on the bottom, and the feed follows it again.
        #expect(!scrolls(view(at: 1500, height: 2100, bottom: true)))
        #expect(follow.isFollowing)
        #expect(scrolls(view(at: 1500, height: 2200)))
    }

    @Test func aClickOnNewBelowWithMoreThanTheViewHoldsStaysOnTheFirst() {
        var follow = ControlRoomScrollFollow()
        func scrolls(_ new: ControlRoomScrollEdges) -> Bool {
            follow.take(new)
        }
        _ = follow.take(view(at: 1200, height: 2000, bottom: true))
        follow.userScrolling(true)
        _ = follow.take(view(at: 200, height: 2000))
        follow.userScrolling(false)
        // Many came: the jump lands on the first of them, above the bottom, and the next growth leaves the view there.
        follow.showNewest()
        #expect(!scrolls(view(at: 2400, height: 4000)))
        #expect(!follow.isFollowing)
        #expect(!scrolls(view(at: 2400, height: 4100)))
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

    // MARK: You, the waiting call, the event rows

    @Test func youShowsThePrompt() async {
        func width(_ view: some View) -> CGFloat {
            ControlRoomHosting.size(of: view).width
        }
        // The bubble: the prompt as typed, its Markdown's marks too, else "You"; 11 points on each side.
        let bubblePadding = width(ControlRoomYouBubble(prompt: nil)) - width(Text(ControlRoomText.you))
        #expect(bubblePadding == 22)
        #expect(width(ControlRoomYouBubble(prompt: AgentWords(text: "Fix the **flaky** limiter test"))) == width(Text(verbatim: "Fix the **flaky** limiter test")) + bubblePadding)
        #expect(width(ControlRoomYouBubble(prompt: AgentWords(text: "  \n"))) == width(ControlRoomYouBubble(prompt: nil)))

        // In the feed: each "You" shows the prompt the controller holds for its turn.
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let today = fixture.now.addingTimeInterval(-25 * 60)
        let yesterday = fixture.now.addingTimeInterval(-(24 * 60 + 20) * 60)
        let short = "Now polish the footer"
        let long = "Make the review screen's footer count lines the way the notch does"
        await fixture.source.scriptPrompt(short, at: today)
        await fixture.source.scriptPrompt(long, at: yesterday)
        let controller = fixture.makeController()
        controller.isOpen = true
        await controller.settle()
        #expect(controller.prompt(for: PromptKey(sessionID: "review", at: today))?.text == short)
        let chat = FeedChat(sessionID: "review", agent: .claudeCode, project: "Workdeck", account: nil)
        func row(_ at: Date) -> some View {
            ControlRoomMessage(row: .item(.you(chat, at: at)), controller: controller, chats: [:], showsChat: false)
        }
        #expect(width(row(yesterday)) - width(row(today)) == width(Text(verbatim: long)) - width(Text(verbatim: short)))
        controller.isOpen = false
    }

    @Test func aLongPromptIsCutWithShowMore() async {
        func lines(_ count: Int) -> AgentWords {
            AgentWords(text: (1...count).map { "Line \($0)" }.joined(separator: "\n"))
        }
        let six = await ControlRoomHosting.fittingHeight(ControlRoomYouBubble(prompt: lines(6))) { $0 > 0 }
        let seven = await ControlRoomHosting.fittingHeight(ControlRoomYouBubble(prompt: lines(7))) { $0 > six + 8 }
        let twenty = await ControlRoomHosting.fittingHeight(ControlRoomYouBubble(prompt: lines(20))) { $0 > six + 8 }
        // Six lines, then "Show more" under them, as the agent's words are.
        #expect(seven > six + 8, "the bubble did not measure within 5 s")
        #expect(twenty == seven)
        let whole = ControlRoomHosting.height(of: ControlRoomWordsText(plain: ControlRoomText.plain(lines(20).text), isExpanded: true).frame(width: 300))
        #expect(twenty < whole)
    }

    @Test func aHugePromptIsLaidOutWholeOnlyWhenOpen() async {
        let huge = String(repeating: String(repeating: "word ", count: 20) + "\n", count: 2_000)
        let words = ControlRoomWords(text: huge, look: .prompt)
        #expect(words.plain.utf8.count > 190_000)
        // The cut text and both measures take the first 4,000 characters; Show more lays out the rest.
        #expect(words.collapsed.count == ControlRoomWords.collapsedCharacterLimit)
        #expect(words.plain.hasPrefix(words.collapsed))
        let closed = words.layout(isExpanded: false)
        let open = words.layout(isExpanded: true)
        #expect(closed.shown == words.collapsed && closed.measured == words.collapsed)
        #expect(open.shown == words.plain && open.measured == words.collapsed)
        let short = ControlRoomWords(text: "Fix the limiter")
        #expect(short.collapsed == short.plain && short.layout(isExpanded: true).shown == short.plain)
        // Laid out, it is cut with Show more as any long prompt is.
        let six = await ControlRoomHosting.fittingHeight(ControlRoomYouBubble(prompt: AgentWords(text: "1\n2\n3\n4\n5\n6"))) { $0 > 0 }
        let seven = await ControlRoomHosting.fittingHeight(ControlRoomYouBubble(prompt: AgentWords(text: "1\n2\n3\n4\n5\n6\n7"))) { $0 > six + 8 }
        let cut = await ControlRoomHosting.fittingHeight(ControlRoomYouBubble(prompt: AgentWords(text: huge))) { $0 > six + 8 }
        #expect(seven > six + 8, "the bubble did not measure within 5 s")
        // Within a point: a cut that can open smoothly is drawn at its measured height, which rounds on its own.
        #expect(abs(cut - seven) <= 1, "cut \(cut), seven \(seven)")
    }

    @Test func anOptionsHintShowsOverItsCapsule() {
        let option = NeedsYouOption(number: 1, label: "Postgres", detail: "The production database.")
        // Shown, the hint lays nothing out: the capsule is as large as without it.
        let plain = ControlRoomHosting.size(of: ControlRoomOptionCapsule(option: option, answered: false))
        let hinted = ControlRoomHosting.size(of: ControlRoomOptionCapsule(option: option, answered: false, showsHint: true))
        #expect(plain == hinted)
        // As wide as its text, up to its widest; a longer text wraps there.
        let short = ControlRoomHosting.size(of: ControlRoomOptionHint(text: "The production database."))
        let long = ControlRoomHosting.size(of: ControlRoomOptionHint(text: String(repeating: "The production database, shared by every service. ", count: 4)))
        #expect(short.width > 60 && short.width < ControlRoomOptionHint.maxWidth)
        #expect(long.width <= ControlRoomOptionHint.maxWidth + 1 && long.height > 2 * short.height)
    }

    @Test func anAnsweredQuestionShowsWhatWasChosen() throws {
        var question = AskedQuestion(header: nil, question: "Which checks should run?", options: [
            AskedOption(label: "Lint", detail: "SwiftLint on the changed files."),
            AskedOption(label: "Tests", detail: nil),
            AskedOption(label: "UI tests", detail: nil),
        ], allowsSeveral: true)
        question.answer = AskedAnswer(chosen: [0, 2], typed: "only the fast ones", note: "before lunch")
        let shown = NeedsYouQuestion(question, answered: true)
        #expect(shown.options.map(\.isChosen) == [true, false, true])
        #expect(shown.typed == "only the fast ones" && shown.note == "before lunch")
        // Answered, it no longer asks to choose.
        #expect(shown.caption == nil)
        #expect(shown.options.map(\.spoken) == [
            "Option 1, Lint, SwiftLint on the changed files., chosen", "Option 2, Tests", "Option 3, UI tests, chosen",
        ])
        // Answered without an answer read (declined, or not written): nothing chosen, and no "Choose any" either.
        var unread = question
        unread.answer = nil
        let declined = NeedsYouQuestion(unread, answered: true)
        #expect(declined.options.allSatisfy { !$0.isChosen } && declined.caption == nil && declined.typed == nil)
        // Still waiting: "Choose any".
        #expect(NeedsYouQuestion(unread).caption == "Choose any")
        #expect(NeedsYouLine.lines(request: "AskUserQuestion", call: .questions([question]), answered: true) == [.question(shown)])
        // Display only.
        for described in [String(describing: shown), String(describing: shown.options)] {
            #expect(!described.contains("fast") && !described.contains("lunch") && !described.contains("Lint"))
        }
    }

    @Test func aQuestionShowsItsOptions() throws {
        let database = AskedQuestion(header: "Database", question: "Which database should the migration target?", options: [
            AskedOption(label: "Postgres", detail: "The production database."),
            AskedOption(label: "SQLite", detail: nil),
        ], allowsSeveral: false)
        let checks = AskedQuestion(header: nil, question: "Which checks should run after it?", options: [
            AskedOption(label: "Lint", detail: "SwiftLint on the changed files."),
            AskedOption(label: "Tests", detail: " "),
        ], allowsSeveral: true)
        let lines = NeedsYouLine.lines(request: "AskUserQuestion", call: .questions([database, checks]))
        #expect(lines == [.question(NeedsYouQuestion(database)), .question(NeedsYouQuestion(checks))])
        guard case let .question(first) = try #require(lines.first), case let .question(second) = try #require(lines.last) else {
            Issue.record("the questions are not the lines")
            return
        }
        // Each question is a short paragraph of its own text: its header is left out.
        #expect(first.text == "Which database should the migration target?")
        #expect(second.text == "Which checks should run after it?")
        // Its options are capsules, "1 · label"; a description is the capsule's hint on hover and part of what VoiceOver
        // reads for it, in its label.
        #expect(first.options.map(\.capsule) == ["1 · Postgres", "2 · SQLite"])
        #expect(second.options.map(\.capsule) == ["1 · Lint", "2 · Tests"])
        #expect(first.options.map(\.shownDetail) == ["The production database.", nil])
        #expect(second.options.map(\.shownDetail) == ["SwiftLint on the changed files.", nil])
        #expect(first.options.map(\.spoken) == ["Option 1, Postgres, The production database.", "Option 2, SQLite"])
        // A blank description, Tests' here, reads as none: no hint, nothing more for VoiceOver.
        #expect(second.options.map(\.spoken) == ["Option 1, Lint, SwiftLint on the changed files.", "Option 2, Tests"])
        // "Choose any" follows the capsules of a question that takes several, and no other.
        #expect(first.caption == nil)
        #expect(second.caption == "Choose any")
        #expect(ControlRoomText.chooseAny == "Choose any")
        // The request line, the tool's name here, is not shown.
        #expect(!lines.contains(.request("AskUserQuestion")))
        // Without a call: the request, as before; with no questions read, too.
        #expect(NeedsYouLine.lines(request: "AskUserQuestion", call: nil) == [.request("AskUserQuestion")])
        #expect(NeedsYouLine.lines(request: "AskUserQuestion", call: .questions([])) == [.request("AskUserQuestion")])
        #expect(NeedsYouLine.lines(request: "", call: nil).isEmpty)
        // Display only: the descriptions and mirrors leave the text out.
        for described in [String(describing: lines), String(describing: first), String(describing: first.options)] {
            #expect(!described.contains("Postgres") && !described.contains("migration") && !described.contains("production"))
        }
        #expect(lines.allSatisfy { Mirror(reflecting: $0).children.isEmpty })
        #expect(Mirror(reflecting: first).children.isEmpty)
        #expect(first.options.allSatisfy { Mirror(reflecting: $0).children.isEmpty })

        // Laid out, the message grows with each question.
        func height(_ call: PendingCall?, words: AgentWords? = nil) -> CGFloat {
            ControlRoomHosting.height(of: ControlRoomNeedsYou(request: "AskUserQuestion", words: words, call: call, answered: false).frame(width: 500))
        }
        #expect(height(.questions([database])) > height(nil))
        #expect(height(.questions([database, checks])) > height(.questions([database])))
        // A header and the descriptions add no line; nor does a third short option, which joins the capsules' row.
        let bare = AskedQuestion(header: nil, question: database.question, options: database.options.map { AskedOption(label: $0.label, detail: nil) }, allowsSeveral: false)
        let third = AskedQuestion(header: nil, question: database.question, options: bare.options + [AskedOption(label: "MySQL", detail: nil)], allowsSeveral: false)
        #expect(height(.questions([database])) == height(.questions([bare])))
        #expect(height(.questions([third])) == height(.questions([bare])))
        // Compact: one bubble line and one row of capsules, as in 1F, about four lines of text in all.
        let line = ControlRoomHosting.height(of: Text(verbatim: "Line"))
        #expect(height(.questions([database])) < 4 * line + 16, "the message is \(height(.questions([database]))) tall")
        // The agent's words lead the question in its bubble.
        #expect(height(.questions([database]), words: AgentWords(text: "Two things before I start:")) > height(.questions([database])))
    }

    @Test func theStateIsATagInTheHeader() {
        // The tag sits in the header line: wider by the tag, no taller.
        let place = ControlRoomPlace(project: "api-server", title: "Add last_seen and migrate")
        let plain = ControlRoomHosting.size(of: ControlRoomMessageHeader(line: ControlRoomMessageLine(place: place, tag: nil, time: "16:17")))
        for tag in [ControlRoomTag.needsYou, .answered, .finished(50 * 60)] {
            let tagged = ControlRoomHosting.size(of: ControlRoomMessageHeader(line: ControlRoomMessageLine(place: place, tag: tag, time: "16:17")))
            #expect(tagged.width > plain.width + 20)
            #expect(tagged.height == plain.height)
        }
        // A long title gives way to the tag and the time.
        let long = ControlRoomPlace(project: "api-server", title: String(repeating: "A very long chat title ", count: 20))
        let squeezed = ControlRoomHosting.size(of: ControlRoomMessageHeader(line: ControlRoomMessageLine(place: long, tag: .needsYou, time: "16:17")).frame(width: 300))
        #expect(squeezed.height == plain.height)
        // The bubble no longer carries the state: waiting and answered lay out alike.
        let call = PendingCall.questions([AskedQuestion(header: nil, question: "Keep hero variant A or B?", options: [
            AskedOption(label: "A", detail: nil), AskedOption(label: "B", detail: nil),
        ], allowsSeveral: false)])
        func height(answered: Bool) -> CGFloat {
            ControlRoomHosting.height(of: ControlRoomNeedsYou(request: "AskUserQuestion", words: nil, call: call, answered: answered).frame(width: 500))
        }
        #expect(height(answered: false) == height(answered: true))
    }

    @Test func capsulesWrapWhenNarrow() {
        func frames(_ widths: [CGFloat], height: CGFloat = 20, in width: CGFloat?) -> [CGRect] {
            ControlRoomWrappingLayout.frames(sizes: widths.map { CGSize(width: $0, height: height) }, width: width, spacing: 6, rowSpacing: 5)
        }
        // Wide enough: one row, left to right.
        #expect(frames([60, 50, 70], in: 400).map(\.origin) == [CGPoint(x: 0, y: 0), CGPoint(x: 66, y: 0), CGPoint(x: 122, y: 0)])
        #expect(frames([60, 50, 70], in: nil).allSatisfy { $0.minY == 0 })
        // Narrow: what does not fit starts a second row at the leading edge.
        #expect(frames([60, 50, 70], in: 120).map(\.origin) == [CGPoint(x: 0, y: 0), CGPoint(x: 66, y: 0), CGPoint(x: 0, y: 25)])
        #expect(ControlRoomWrappingLayout.size(of: frames([60, 50, 70], in: 120)) == CGSize(width: 116, height: 45))
        // A view wider than the width takes a row alone.
        #expect(frames([20, 300, 20], in: 100).map(\.minY) == [0, 25, 50])
        // A shorter view is centered on its row: "Choose any" beside the capsules.
        let mixed = ControlRoomWrappingLayout.frames(sizes: [CGSize(width: 50, height: 20), CGSize(width: 40, height: 14)], width: 200, spacing: 6, rowSpacing: 5)
        #expect(mixed[1].minY == 3)

        // Laid out: a question's capsules take one row when there is room and wrap to more rows when narrow.
        let question = NeedsYouQuestion(AskedQuestion(header: nil, question: "Which checks should run?", options: [
            AskedOption(label: "Lint", detail: nil), AskedOption(label: "Unit tests", detail: nil), AskedOption(label: "Screenshots", detail: nil),
            AskedOption(label: "Release notes", detail: nil),
        ], allowsSeveral: true))
        let capsule = ControlRoomHosting.height(of: ControlRoomOptionCapsule(option: question.options[0], answered: false))
        func height(_ width: CGFloat) -> CGFloat {
            ControlRoomHosting.height(of: ControlRoomOptionCapsules(question: question, answered: false).frame(width: width))
        }
        #expect(capsule > 0 && abs(height(600) - capsule) <= 1, "one row: \(height(600)), a capsule: \(capsule)")
        #expect(height(160) >= 2 * capsule, "narrow: \(height(160))")
        #expect(height(160) > height(600))
    }

    @Test func aCommandShowsMonospaced() async {
        let request = "Bash · Run npm run migrate"
        let command = "npm run migrate -- --only `date +%F`_users *.sql"
        #expect(NeedsYouLine.lines(request: request, call: .command(command)) == [.request(request), .command(command)])
        #expect(NeedsYouLine.lines(request: request, call: .command(" \n")) == [.request(request)])
        // The command as written: Markdown marks stay, as in a prompt; words shown as plain text drop them.
        #expect(ControlRoomWords.shown(command, look: .command) == command)
        #expect(ControlRoomWords.shown("**Fix** it\n", look: .prompt) == "**Fix** it")
        #expect(ControlRoomWords.shown("**Fix** it", look: .words) == "Fix it")
        // Monospaced: every character takes the same width.
        func width(_ text: String, code: Bool) -> CGFloat {
            ControlRoomHosting.size(of: ControlRoomWordsText(plain: text, isExpanded: false, isCode: code)).width
        }
        #expect(width("iiiiiiii", code: true) == width("MMMMMMMM", code: true))
        #expect(width("iiiiiiii", code: false) < width("MMMMMMMM", code: false))

        // A long command: six lines, then "Show more".
        func lines(_ count: Int) -> String {
            (1...count).map { "echo step \($0)" }.joined(separator: "\n")
        }
        let six = await ControlRoomHosting.fittingHeight(ControlRoomWords(text: lines(6), look: .command)) { $0 > 0 }
        let cut = await ControlRoomHosting.fittingHeight(ControlRoomWords(text: lines(20), look: .command)) { $0 > six + 8 }
        #expect(cut > six + 8, "the command did not measure within 5 s")
        #expect(cut < ControlRoomHosting.height(of: ControlRoomWordsText(plain: lines(20), isExpanded: true, isCode: true).frame(width: 300)))

        // The card: the request line, then the command under it.
        func height(_ call: PendingCall?) -> CGFloat {
            ControlRoomHosting.height(of: ControlRoomNeedsYou(request: request, words: nil, call: call, answered: false).frame(width: 500))
        }
        #expect(height(.command(command)) > height(nil))
    }

    @Test func everyoneMessagesHaveNoAvatarAndWordsNoFooter() async {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let controller = fixture.makeController()
        controller.isOpen = true
        await controller.settle()
        defer { controller.isOpen = false }
        let chat = FeedChat(sessionID: "cx1", agent: .codex, project: "Workdeck", account: nil)
        let key = TurnKey(sessionID: "cx1", end: fixture.now.addingTimeInterval(-120 * 60))
        #expect(controller.words(for: key) != nil)
        func message(_ row: ControlRoomFeedRow, everyone: Bool) -> ControlRoomMessage {
            ControlRoomMessage(row: row, controller: controller, chats: [:], showsChat: everyone)
        }
        let request = FeedItem.needsYou(chat, request: "Bash · Run the tests", key: TurnKey(sessionID: "cx1", end: fixedNow), call: nil, answered: false)
        for everyone in [true, false] {
            // No avatar column: the header line starts at the edge, in Everyone as in a chat.
            #expect(ControlRoomHosting.textLeading(of: message(.words(chat, key: key, finished: 600), everyone: everyone), width: 800) == 0)
            #expect(ControlRoomHosting.textLeading(of: message(.item(request), everyone: everyone), width: 800) == 0)
            // The turn's duration is the header line's tag, not a footer under the bubble.
            let tagged = ControlRoomHosting.size(of: message(.words(chat, key: key, finished: 600), everyone: everyone).frame(width: 800))
            let bare = ControlRoomHosting.size(of: message(.words(chat, key: key, finished: nil), everyone: everyone).frame(width: 800))
            #expect(tagged.height == bare.height, "everyone: \(everyone)")
        }
    }

    @Test func anEventRowsTimeIsAMonospacedColumnAtTheMessagesEdge() {
        // Every time takes the same column, whatever its digits.
        let widths = ["11:11", "00:00", "20:08"].map { ControlRoomHosting.size(of: ControlRoomEventTime(time: $0)).width }
        #expect(widths.allSatisfy { $0 == ControlRoomEventRowView.timeWidth }, "\(widths)")
        let natural = ["11:11", "00:00"].map { ControlRoomHosting.size(of: Text(verbatim: $0).font(ControlRoomEventTime.font)).width }
        #expect(natural[0] == natural[1] && natural[0] <= ControlRoomEventRowView.timeWidth, "\(natural)")

        // Leading-aligned with the messages: a row's time starts where a message's header line does.
        let controller = ControlRoomFixture().makeController()
        let chat = FeedChat(sessionID: "s1", agent: .claudeCode, project: "Workdeck", account: nil)
        let steps = [
            FeedStep(summary: "Read a.swift", kind: .read, files: [], added: nil, removed: nil, at: fixedNow),
            FeedStep(summary: "Edit a.swift", kind: .edit, files: ["a.swift"], added: 3, removed: 1, at: fixedNow),
        ]
        func textStart(_ item: FeedItem, everyone: Bool = false) -> CGFloat {
            ControlRoomHosting.textLeading(of: ControlRoomMessage(row: .item(item), controller: controller, chats: [:], showsChat: everyone), width: 800)
        }
        let request = FeedItem.needsYou(chat, request: "Bash · Run the tests", key: TurnKey(sessionID: "s1", end: fixedNow), call: nil, answered: false)
        #expect(textStart(request) == 0)
        #expect(textStart(.steps(chat, steps: steps, since: fixedNow, at: fixedNow)) == 0)
        #expect(textStart(.system(chat, .compacting, at: fixedNow)) == 0)
        #expect(textStart(.system(chat, .interrupted, at: fixedNow), everyone: true) == 0)
        #expect(textStart(.system(nil, .limit("5-hour limit at 80% · main"), at: fixedNow), everyone: true) == 0)
        // Expanded, the group's row stays where it was.
        let collapsed = ControlRoomHosting.textLeading(of: ControlRoomStepsRow(steps: steps), width: 800)
        let expanded = ControlRoomHosting.textLeading(of: ControlRoomStepsRow(steps: steps, isExpanded: true), width: 800)
        #expect(collapsed == 0 && expanded == 0)
    }

    @Test func expandedStepsShowKindsAndCounts() {
        let steps = [
            step("Run the tests", .command),
            step("Edit RateLimiter.swift", .edit, files: ["RateLimiter.swift"], added: 3, removed: 1),
            step("Read Package.swift", .read),
            step("Fetch the release notes", .web),
            step("Explore the limiter", .subagent),
            step("TodoWrite", .other),
            step("apply_patch", .edit, files: ["a.swift", "b.swift"], added: 5, removed: 0),
        ]
        // A symbol per kind, each one the system has.
        let symbols = [FeedStepKind.command, .edit, .read, .web, .subagent, .other].map(\.symbol)
        #expect(symbols == ["terminal", "pencil", "doc.text.magnifyingglass", "globe", "person.2", "circle.dashed"])
        for symbol in symbols {
            #expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil, "\(symbol)")
        }
        // An edit's file only when the summary does not name it.
        #expect(ControlRoomText.stepFiles(steps[1]) == nil)
        #expect(ControlRoomText.stepFiles(steps[6]) == "a.swift, b.swift")

        // Every row is as tall as its text, whatever its symbol: the rows keep an even rhythm.
        let systemLines: [FeedSystemLine] = [.compacting, .interrupted, .failed, .ended, .limit("5-hour limit at 80% · main"), .finished(duration: 60)]
        let rows = steps.map { ControlRoomEventRow.step($0, calendar: .current) }
            + systemLines.map { ControlRoomEventRow.system($0, at: fixedNow, place: nil, calendar: .current) }
        let heights = Set((rows + steps.map(ControlRoomEventRow.listed)).map {
            ControlRoomHosting.height(of: ControlRoomEventRowView(row: $0).frame(width: 600))
        })
        #expect(heights.count == 1, "\(heights)")

        // Laid out, the expanded group takes one row per step under its own.
        func group(_ count: Int, expanded: Bool = true) -> CGFloat {
            ControlRoomHosting.height(of: ControlRoomStepsRow(steps: Array(steps.prefix(count)), isExpanded: expanded).frame(width: 600))
        }
        #expect(group(2, expanded: false) < group(2))
        // One step is a row of its own, with nothing to expand.
        #expect(group(1, expanded: false) == group(1))
        for count in 2...steps.count {
            // The group's own row shows the latest step's symbol, so it is measured collapsed with the same steps.
            let listed = steps.prefix(count).map {
                ControlRoomHosting.height(of: ControlRoomEventRowView(row: .listed($0)).frame(width: 600))
            }
            let expected = listed.reduce(0) { $0 + $1 + ControlRoomStepsRow.rowSpacing }
            #expect(abs(group(count) - group(count, expanded: false) - expected) <= 1, "steps: \(count)")
        }
    }

    @Test func aStepsFileIsLeftOutOnlyWhenItsSummaryNamesItWhole() {
        func files(_ summary: String, _ files: [String]) -> String? {
            ControlRoomText.stepFiles(FeedStep(summary: summary, kind: .edit, files: files, added: 1, removed: 0, at: Date(timeIntervalSince1970: 0)))
        }
        #expect(files("Edit Map.swift", ["Map.swift"]) == nil)
        #expect(files("Edit RoadMap.swift", ["Map.swift"]) == "Map.swift")
        #expect(files("Edit Map.swift.orig", ["Map.swift"]) == "Map.swift")
        #expect(files("Edit RoadMap.swift and Map.swift", ["Map.swift"]) == nil)
        #expect(files("Edit Sources/Map.swift", ["Map.swift"]) == nil)
        #expect(files("Read Map.swift:12", ["Map.swift"]) == nil)
        #expect(files("Edit a_b.swift", ["b.swift", "a_b.swift"]) == "b.swift")
        #expect(ControlRoomText.names("Edit Map.swift", file: ""))
    }

    @Test func sidebarRowShowsProjectWithoutTitle() {
        #expect(ControlRoomText.rowTitle(row(title: nil)) == "api-server")
        #expect(ControlRoomText.rowTitle(row(title: "  ")) == "api-server")
        #expect(ControlRoomText.rowTitle(row(title: "Add last_seen and migrate")) == "Add last_seen and migrate")
        // The rail shows the avatar only; its label keeps the title and the state.
        func label(_ title: String?, _ agent: AgentKind, _ state: ControlRoomChatState) -> String {
            ControlRoomChatRow.railLabel(ControlRoomRowText(row(title: title), waitingLine: nil, preview: nil), agent: agent, state: state)
        }
        #expect(label(nil, .codex, .live(.waiting)) == "api-server, Codex, waiting for you")
        #expect(label("Fix the limiter", .claudeCode, .live(.idle)) == "Fix the limiter, Claude Code, idle")
        // Ended chats have no repository's header over them: the rail names the project, as the full row's line does.
        let ended = ControlRoomRowText(row(status: nil, title: nil), waitingLine: nil, preview: nil)
        #expect(ControlRoomChatRow.railLabel(ended, agent: .codex, state: .ended) == "Untitled chat, api-server, Codex, ended")
        #expect(ControlRoomChatRow.railHelp(ended) == "Untitled chat · api-server")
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

    @Test func finishedBecomesItsWordsTag() {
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
            .system(chat, .interrupted, at: missing.end.addingTimeInterval(60)),
        ]
        let rows = ControlRoomFeedRow.rows(items, everyone: false, hasWords: { $0 == read }, isNotYours: { _ in false })
        #expect(rows == [
            .item(.day(fixedNow)),
            .words(chat, key: read, finished: 90),
            .item(.system(other, .finished(duration: 5), at: read.end)),
            // Without words a chat's turn shows its steps and system lines only.
            .item(.system(chat, .finished(duration: 40), at: missing.end)),
            .item(.system(chat, .interrupted, at: missing.end.addingTimeInterval(60))),
        ])
        // Everyone shows messages and the limit, interrupted and failed rows: a finished line no words took is left out.
        #expect(ControlRoomFeedRow.rows(items, everyone: true, hasWords: { $0 == read }, isNotYours: { _ in false }) == [
            .item(.day(fixedNow)),
            .words(chat, key: read, finished: 90),
            .item(.system(chat, .interrupted, at: missing.end.addingTimeInterval(60))),
        ])
    }

    @Test func aTurnYouDidNotStartShowsNoYou() {
        let chat = FeedChat(sessionID: "a", agent: .claudeCode, project: "app", account: nil)
        let key = TurnKey(sessionID: "a", end: fixedNow.addingTimeInterval(60))
        let theirs = fixedNow.addingTimeInterval(5)
        let items: [FeedItem] = [.you(chat, at: theirs), .words(chat, key: key), .system(chat, .finished(duration: 55), at: key.end)]
        let rows = ControlRoomFeedRow.rows(items, everyone: false, hasWords: { $0 == key },
                                           isNotYours: { $0 == PromptKey(sessionID: "a", at: theirs) })
        #expect(rows == [.words(chat, key: key, finished: 55)])
        #expect(ControlRoomFeedRow.rows(items, everyone: false, hasWords: { $0 == key }, isNotYours: { _ in false }).first == .item(.you(chat, at: theirs)))
    }

    // MARK: Motion

    private func shown(
        _ filter: FeedFilter = FeedFilter(chat: nil, needsYouOnly: false), days: Int = 2, loading: Bool = false, open: Bool = true
    ) -> ControlRoomArrivals.Feed {
        ControlRoomArrivals.Feed(isOpen: open, isLoading: loading, filter: filter, shownDays: days)
    }

    @Test func onlyLiveArrivalsRiseIn() {
        var arrivals = ControlRoomArrivals()
        func at(_ seconds: TimeInterval) -> Date {
            fixedNow.addingTimeInterval(seconds)
        }
        // The window opens: nothing shows, the kept days load, and what they hold is history.
        arrivals.take([], feed: shown(open: false), isFollowing: true, now: at(0))
        arrivals.take([], feed: shown(loading: true), isFollowing: true, now: at(0))
        arrivals.take(["day", "you-1", "words-1"], feed: shown(), isFollowing: true, now: at(0))
        #expect(arrivals.isNewFeed)
        #expect(!arrivals.arrives("you-1", now: at(0)) && !arrivals.arrives("words-1", now: at(0)))
        // A prompt comes in: it arrives, once.
        arrivals.take(["day", "you-1", "words-1", "you-2"], feed: shown(), isFollowing: true, now: at(1))
        #expect(!arrivals.isNewFeed)
        #expect(arrivals.arrives("you-2", now: at(1)))
        #expect(!arrivals.arrives("you-1", now: at(1)))
        // The body runs again over the same items: nothing more arrives, and the prompt is still to rise.
        arrivals.take(["day", "you-1", "words-1", "you-2"], feed: shown(), isFollowing: true, now: at(1.1))
        #expect(arrivals.arrives("you-2", now: at(1.1)))
        arrivals.played("you-2")
        #expect(!arrivals.arrives("you-2", now: at(1.2)))
        // Words whose row shows once they are read, a second or so later, still rise; a row that shows long after
        // (scrolled to much later) does not.
        let all = ["day", "you-1", "words-1", "you-2", "words-2"]
        arrivals.take(all, feed: shown(), isFollowing: true, now: at(2))
        #expect(arrivals.arrives("words-2", now: at(3.5)))
        #expect(!arrivals.arrives("words-2", now: at(2 + ControlRoomArrivals.window)))

        // Another chat, the "Needs you" filter, an earlier day: loaded, not arrived.
        arrivals.take(["day", "steps-r", "you-r"], feed: shown(FeedFilter(chat: "review", needsYouOnly: false)), isFollowing: true, now: at(4))
        #expect(arrivals.isNewFeed)
        #expect(!arrivals.arrives("steps-r", now: at(4)) && !arrivals.arrives("you-r", now: at(4)))
        arrivals.take(["needs-1"], feed: shown(FeedFilter(chat: nil, needsYouOnly: true)), isFollowing: true, now: at(4))
        #expect(!arrivals.arrives("needs-1", now: at(4)))
        arrivals.take(all, feed: shown(), isFollowing: true, now: at(5))
        arrivals.take(["day-0", "you-0"] + all, feed: shown(days: 3), isFollowing: true, now: at(5))
        #expect(!arrivals.arrives("day-0", now: at(5)) && !arrivals.arrives("you-0", now: at(5)))
        // While the window is closed or the kept days load, nothing arrives.
        arrivals.take(all, feed: shown(loading: true), isFollowing: true, now: at(6))
        arrivals.take(all + ["you-3"], feed: shown(loading: true), isFollowing: true, now: at(6))
        #expect(!arrivals.arrives("you-3", now: at(6)))
        arrivals.take(all, feed: shown(open: false), isFollowing: true, now: at(6))
        arrivals.take(all + ["you-3"], feed: shown(open: false), isFollowing: true, now: at(6))
        #expect(!arrivals.arrives("you-3", now: at(6)))
    }

    @Test func newBelowCountsMessagesThatCameWhileScrolledUp() {
        let chat = FeedChat(sessionID: "a", agent: .claudeCode, project: "Workdeck", account: nil)
        func time(_ minute: TimeInterval) -> Date {
            fixedNow.addingTimeInterval(minute * 60)
        }
        let you1 = ControlRoomFeedRow.item(.you(chat, at: time(0)))
        let steps1 = ControlRoomFeedRow.item(.steps(chat, steps: [step("Read a.swift")], since: time(1), at: time(1)))
        let words1 = ControlRoomFeedRow.words(chat, key: TurnKey(sessionID: "a", end: time(2)), finished: 120)
        let you2 = ControlRoomFeedRow.item(.you(chat, at: time(3)))
        let steps2 = ControlRoomFeedRow.item(.steps(chat, steps: [step("Read b.swift")], since: time(4), at: time(4)))
        let needs = ControlRoomFeedRow.item(.needsYou(chat, request: "Bash · Run it", key: TurnKey(sessionID: "a", end: time(5)), call: nil, answered: false))
        let compacting = ControlRoomFeedRow.item(.system(chat, .compacting, at: time(6)))
        let wordsKey = TurnKey(sessionID: "a", end: time(7))
        let words2 = ControlRoomFeedRow.words(chat, key: wordsKey, finished: 60)
        let feed = shown(FeedFilter(chat: "a", needsYouOnly: false))
        var arrivals = ControlRoomArrivals()
        arrivals.take([you1, steps1, words1].map(\.id), feed: feed, isFollowing: true, now: fixedNow)
        // A prompt while the feed follows its bottom: seen as it comes.
        arrivals.take([you1, steps1, words1, you2].map(\.id), feed: feed, isFollowing: true, now: fixedNow)
        // The user scrolled up: steps, a "needs you", a compaction, then a turn's words, not read yet.
        let items = [you1, steps1, words1, you2, steps2, needs, compacting].map(\.id) + [FeedItem.words(chat, key: wordsKey).id]
        arrivals.take(items, feed: feed, isFollowing: false, now: fixedNow)
        let rows = [you1, steps1, words1, you2, steps2, needs, compacting]
        // Messages only: the "needs you"; the words count once they are read and show.
        // `↓ N new` goes to the first of them: the "needs you", not the steps before it.
        #expect(arrivals.newBelow(rows) == [needs.id])
        #expect(arrivals.newBelow(rows + [words2]) == [needs.id, words2.id])
        // Still scrolled up, an earlier day loads: what it brings is history, and the two still count.
        let earlier = [ControlRoomFeedRow.item(.day(time(-1440))), .item(.you(chat, at: time(-1430)))]
        let moreDays = ControlRoomArrivals.Feed(isOpen: true, isLoading: false, filter: feed.filter, shownDays: feed.shownDays + 1)
        arrivals.take(earlier.map(\.id) + items, feed: moreDays, isFollowing: false, now: fixedNow.addingTimeInterval(1))
        #expect(!arrivals.isNewFeed)
        #expect(arrivals.newBelow(earlier + rows + [words2]) == [needs.id, words2.id])
        #expect(!earlier.contains { arrivals.arrives($0.id, now: fixedNow.addingTimeInterval(1)) })
        // A message that came live just before the day loaded still rises in.
        #expect(arrivals.arrives(needs.id, now: fixedNow.addingTimeInterval(1)))
        // An earlier day that loads in the same pass as a live message: the day is history, the message came live.
        let earlier2 = [ControlRoomFeedRow.item(.day(time(-2880))), .item(.you(chat, at: time(-2870)))]
        let evenMoreDays = ControlRoomArrivals.Feed(isOpen: true, isLoading: false, filter: feed.filter, shownDays: feed.shownDays + 2)
        let you4 = ControlRoomFeedRow.item(.you(chat, at: time(7.5)))
        arrivals.take((earlier2 + earlier).map(\.id) + items + [you4.id], feed: evenMoreDays, isFollowing: false, now: fixedNow.addingTimeInterval(1.5))
        #expect(!earlier2.contains { arrivals.arrives($0.id, now: fixedNow.addingTimeInterval(1.5)) })
        #expect(arrivals.arrives(you4.id, now: fixedNow.addingTimeInterval(1.5)))
        #expect(arrivals.newBelow(earlier2 + earlier + rows + [words2, you4]) == [needs.id, words2.id, you4.id])
        // And what comes after it still counts.
        let you3 = ControlRoomFeedRow.item(.you(chat, at: time(8)))
        arrivals.take((earlier2 + earlier).map(\.id) + items + [you4.id, you3.id], feed: evenMoreDays, isFollowing: false, now: fixedNow.addingTimeInterval(2))
        let all = earlier2 + earlier + rows + [words2, you4, you3]
        #expect(arrivals.newBelow(all) == [needs.id, words2.id, you4.id, you3.id])
        // A click on the capsule: what came is simply there and none of it rises in; it is new until it is seen.
        var clicked = arrivals
        clicked.showNewest()
        #expect(clicked.newBelow(all) == arrivals.newBelow(all))
        #expect(arrivals.arrives(you3.id, now: fixedNow.addingTimeInterval(2)))
        #expect(!clicked.arrives(you3.id, now: fixedNow.addingTimeInterval(2)))
        // Back at the bottom: nothing is new below.
        arrivals.caughtUp()
        #expect(arrivals.newBelow(all) == [])
        // What counts as a message.
        #expect([you1, words1, needs].allSatisfy { $0.isMessage })
        #expect(![steps1, compacting, ControlRoomFeedRow.item(.day(fixedNow))].contains { $0.isMessage })
        // The capsule.
        #expect(ControlRoomText.newBelow(3) == "↓ 3 new")
        #expect(ControlRoomText.newBelowSpoken(1) == "1 new message below")
        #expect(ControlRoomText.newBelowSpoken(3) == "3 new messages below")
    }

    @Test func aMessageIsSeenOnceTheLowestRowInViewReachesIt() {
        let chat = FeedChat(sessionID: "a", agent: .claudeCode, project: "Workdeck", account: nil)
        func time(_ minute: TimeInterval) -> Date {
            fixedNow.addingTimeInterval(minute * 60)
        }
        func you(_ minute: TimeInterval) -> ControlRoomFeedRow {
            .item(.you(chat, at: time(minute)))
        }
        func steps(_ minute: TimeInterval) -> ControlRoomFeedRow {
            .item(.steps(chat, steps: [step("Read a.swift")], since: time(minute), at: time(minute)))
        }
        let day = ControlRoomFeedRow.item(.day(time(4)))
        let rows = [you(0), you(1), steps(2), you(3), day, you(5), you(6), steps(7), you(8)]
        var arrivals = ControlRoomArrivals()
        arrivals.take([rows[0].id], feed: shown(), isFollowing: true, now: fixedNow)
        arrivals.take(rows.map(\.id), feed: shown(), isFollowing: false, now: fixedNow)
        func new(_ minutes: TimeInterval...) -> [String] {
            minutes.map { you($0).id }
        }
        #expect(arrivals.newBelow(rows) == new(1, 3, 5, 6, 8))
        // Nothing new in view: an old message, or no row yet.
        arrivals.see([rows[0].id], in: rows)
        arrivals.see([], in: rows)
        #expect(arrivals.newBelow(rows) == new(1, 3, 5, 6, 8))
        arrivals.see([rows[0].id, you(1).id], in: rows)
        #expect(arrivals.newBelow(rows) == new(3, 5, 6, 8))
        // The lowest row in view may be steps or a day, which never count themselves.
        arrivals.see([steps(2).id], in: rows)
        #expect(arrivals.newBelow(rows) == new(3, 5, 6, 8))
        arrivals.see([day.id], in: rows)
        #expect(arrivals.newBelow(rows) == new(5, 6, 8))
        // Seen for good: scrolled up again, nothing counts anew.
        arrivals.see([rows[0].id], in: rows)
        #expect(arrivals.newBelow(rows) == new(5, 6, 8))
        // Dragged past two of them at once: what is above is seen too.
        arrivals.see([steps(7).id], in: rows)
        #expect(arrivals.newBelow(rows) == new(8))
        arrivals.see([you(8).id], in: rows)
        #expect(arrivals.newBelow(rows) == [])
        // The next one counts again.
        arrivals.take((rows + [you(9)]).map(\.id), feed: shown(), isFollowing: false, now: fixedNow)
        #expect(arrivals.newBelow(rows + [you(9)]) == new(9))
        // A turn's words read late show above rows that were seen: they have not been.
        let late = ControlRoomFeedRow.words(chat, key: TurnKey(sessionID: "a", end: time(8.5)), finished: 60)
        arrivals.take(rows.map(\.id) + [late.id, you(9).id], feed: shown(), isFollowing: false, now: fixedNow)
        arrivals.see([you(9).id], in: rows + [you(9)])
        #expect(arrivals.newBelow(rows + [late, you(9)]) == [late.id])
        arrivals.see([you(9).id], in: rows + [late, you(9)])
        #expect(arrivals.newBelow(rows + [late, you(9)]) == [])
    }

    @Test func theNewCountGoesDownAsMessagesAreSeen() async throws {
        try await ScrolledFeed().show { feed in
            await feed.scroll(by: -500)
            for number in 1...3 {
                await feed.message("Message \(number)")
                #expect(feed.new == number)
            }
            // Down in small steps: each message counts until its beginning is above the message field.
            var counts: [Int] = []
            while !feed.isAtEnd {
                await feed.scroll(by: 15)
                #expect(feed.new == feed.unread(of: 3), "\(feed.below) pt from the end")
                if feed.new != counts.last { counts.append(feed.new) }
            }
            #expect(counts == [3, 2, 1, 0])
            // Seen for good.
            await feed.scroll(by: -500)
            #expect(feed.new == 0)
            await feed.message("Message 4")
            #expect(feed.new == 1)
            await feed.scroll(by: feed.below)
            #expect(feed.new == 0)
            // Part of a message up, the feed no longer follows.
            await feed.scroll(by: -40)
            await feed.message("Message 5")
            #expect(feed.new == 1)
        }
    }

    @Test func aScrollPastNewMessagesLeavesOnlyThoseBelow() async throws {
        try await ScrolledFeed().show { feed in
            await feed.scroll(by: -500)
            for number in 1...12 {
                await feed.message("Message \(number)")
            }
            #expect(feed.new == 12)
            // The scroll bar's jump: most of them never were in view.
            await feed.scroll(by: feed.below - 200)
            #expect(feed.unread(of: 12) == 3)
            #expect(feed.new == 3)
            // Another chat or filter starts fresh.
            feed.controller.filter.chat = nil
            await feed.settle()
            #expect(feed.new == 0)
        }
    }

    /// Picked one after the other, long chats showed an empty feed now and then: the scroll view of the chat before went to
    /// where the lazy feed had made no rows (the user, 2026-12-22).
    @Test func everyPickedChatShowsItsEnd() async throws {
        try await SwitchedFeeds().show { feeds in
            for (step, chat) in (0..<6).flatMap({ _ in ["a", "b", "c", nil, "b", "a", nil, "c"] }).enumerated() {
                await feeds.pick(chat)
                let name = "\(step): \(chat ?? "everyone")"
                #expect(feeds.inkedShare > 0.3, "\(name) shows nothing")
                #expect(feeds.isAtEnd, "\(name) is not on its end")
            }
        }
    }

    @Test func aClickOnNewBelowShowsTheFirstAndCountsTheRest() async throws {
        try await ScrolledFeed().show { feed in
            await feed.scroll(by: -500)
            for number in 1...12 {
                await feed.message("Message \(number)")
            }
            await feed.clickNew()
            // The first at the top of the clear view; those under it still count.
            #expect(abs(feed.top(ofMessage: 1, of: 12)) < 4, "\(feed.top(ofMessage: 1, of: 12)) pt from the header")
            #expect(feed.new == feed.unread(of: 12))
            #expect((1..<12).contains(feed.new))
            // Again, on to the first of those; what is left fits, so the capsule goes.
            await feed.clickNew()
            #expect(feed.isAtEnd)
            #expect(feed.new == 0)
        }
    }

    /// A message in view as it comes is never counted, and the number waits while the feed is held (it follows).
    @Test func theNumberLeavesOutWhatIsInView() {
        let chat = FeedChat(sessionID: "a", agent: .claudeCode, project: "Workdeck", account: nil)
        let rows = [1, 2, 3].map { (minute: TimeInterval) in ControlRoomFeedRow.item(.you(chat, at: fixedNow.addingTimeInterval(minute * 60))) }
        let arrivals = ControlRoomFeedArrivals()
        arrivals.state.take([], feed: shown(), isFollowing: true, now: fixedNow)
        arrivals.state.take(rows.map(\.id), feed: shown(), isFollowing: false, now: fixedNow)
        arrivals.rows = rows
        arrivals.count(isAway: false)
        #expect(arrivals.newBelow == 0)
        arrivals.inView = [rows[0].id]
        arrivals.count(isAway: true)
        #expect(arrivals.newBelow == 2)
        arrivals.caughtUp()
        #expect(arrivals.newBelow == 0)
        arrivals.count(isAway: true)
        #expect(arrivals.newBelow == 0)
    }

    @Test func showMoreOnANewMessageLeavesTheOthersCounted() async throws {
        try await ScrolledFeed().show { feed in
            await feed.scroll(by: -500)
            await feed.message((1...14).map { "Line \($0)" }.joined(separator: "\n\n"))
            for number in 1...8 {
                await feed.message("Message \(number)")
            }
            await feed.clickNew()
            let unread = feed.new
            #expect((1..<8).contains(unread))
            // Those it pushes out of view were seen; one that comes while the feed is held counts at once.
            let height = feed.below
            #expect(feed.press(ControlRoomText.showMore))
            await feed.message("Message 9")
            #expect(feed.new == unread + 1)
            #expect(await ControlRoomHosting.poll { feed.below > height + 100 })
            // The hold's end leaves it as it is.
            ControlRoomHosting.spin(0.6)
            await feed.settle()
            #expect(feed.new == unread + 1)
            await feed.scroll(by: feed.below)
            #expect(feed.new == 0)
        }
    }

    @Test func theWorkingLineNamesTheChatsAtWork() {
        func chat(_ id: String, _ project: String, title: String?, _ status: SessionStatus) -> ControlRoomChat {
            ControlRoomChat(
                chat: FeedChat(sessionID: id, agent: .claudeCode, project: project, account: nil),
                title: title, status: status, tmuxSession: nil, lastActivity: fixedNow, preview: nil
            )
        }
        let review = chat("review", "Workdeck", title: "Review screen", .working)
        let migrate = chat("migrate", "api-server", title: "Migrate", .waiting)
        let cx1 = chat("cx1", "Workdeck", title: nil, .working)
        let hero = chat("hero", "website", title: "Hero variants", .working)
        let docs = chat("docs", "website", title: "Docs", .working)
        let everyone = FeedFilter(chat: nil, needsYouOnly: false)
        func line(_ live: [ControlRoomChat]) -> ControlRoomWorkingLine? {
            guard case let .line(line)? = ControlRoomWorking.shown(filter: everyone, live: live) else { return nil }
            return line
        }
        // In the list's order: one, two, then "and N more".
        #expect(line([review, migrate])?.text == "Review screen is working")
        #expect(line([review, migrate, cx1])?.text == "Review screen and Workdeck are working")
        #expect(line([review, cx1, migrate, hero])?.text == "Review screen, Workdeck and 1 more are working")
        #expect(line([hero, review, cx1, docs])?.text == "Hero variants, Review screen and 2 more are working")
        // The project stands in for a title only when the chat has none.
        #expect(line([cx1])?.text == "Workdeck is working")
        #expect(line([review])?.spoken == "Review screen in Workdeck is working")
        #expect(line([migrate]) == nil)
        #expect(ControlRoomWorking.shown(filter: everyone, live: []) == nil)
        // VoiceOver hears words, not arrows.
        #expect(line([review, cx1])?.spoken == "Review screen in Workdeck and Workdeck are working")
        // Titles are display-only.
        let two = line([review, cx1])
        #expect(two != nil)
        #expect(!String(describing: two as Any).contains("Review"))
        var dumped = ""
        dump(two, to: &dumped)
        #expect(!dumped.contains("Review"))
        // A chat's own feed: the dots while it works, nothing once it waits, idles or ended.
        #expect(ControlRoomWorking.shown(filter: FeedFilter(chat: "review", needsYouOnly: false), live: [review, migrate]) == .dots)
        #expect(ControlRoomWorking.shown(filter: FeedFilter(chat: "migrate", needsYouOnly: false), live: [review, migrate]) == nil)
        #expect(ControlRoomWorking.shown(filter: FeedFilter(chat: "settings", needsYouOnly: false), live: [review, migrate]) == nil)
        // "Needs you" lists the requests alone.
        #expect(ControlRoomWorking.shown(filter: FeedFilter(chat: nil, needsYouOnly: true), live: [review]) == nil)
        #expect(ControlRoomWorking.shown(filter: FeedFilter(chat: "review", needsYouOnly: true), live: [review]) == nil)
    }

    @Test func theRunningTurnsLatestStepPulses() {
        let a = FeedChat(sessionID: "a", agent: .claudeCode, project: "Workdeck", account: nil)
        let b = FeedChat(sessionID: "b", agent: .codex, project: "api-server", account: nil)
        func time(_ minute: TimeInterval) -> Date {
            fixedNow.addingTimeInterval(minute * 60)
        }
        let earlier = ControlRoomFeedRow.item(.steps(a, steps: [step("Read z.swift")], since: time(-10), at: time(-10)))
        let aSteps = ControlRoomFeedRow.item(.steps(a, steps: [step("Read a.swift")], since: time(1), at: time(1)))
        let bSteps = ControlRoomFeedRow.item(.steps(b, steps: [step("Run the tests", .command)], since: time(2), at: time(2)))
        let bNeeds = ControlRoomFeedRow.item(.needsYou(b, request: "Bash · Run the tests", key: TurnKey(sessionID: "b", end: time(3)), call: nil, answered: false))
        let rows = [ControlRoomFeedRow.item(.day(fixedNow)), earlier, .item(.you(a, at: time(0))), aSteps, bSteps, bNeeds]
        // a works and its newest row is its steps: those pulse, not an earlier turn's; b's newest row asks for you.
        #expect(ControlRoomFeedRow.runningSteps(rows, working: ["a", "b"]) == [aSteps.id])
        // Once a stops working, nothing pulses.
        #expect(ControlRoomFeedRow.runningSteps(rows, working: ["b"]).isEmpty)
        // Its turn's words came after the steps: nothing pulses.
        let words = ControlRoomFeedRow.words(a, key: TurnKey(sessionID: "a", end: time(4)), finished: 240)
        #expect(ControlRoomFeedRow.runningSteps(rows + [words], working: ["a"]).isEmpty)
    }

    @Test func motionLeavesTheLayoutAlone() {
        // A row rising in is offset and faded, never resized: the feed's height, which the following of its bottom
        // reads, is the same as when it is in place.
        let bubble = Text(verbatim: "Done: the composer no longer flashes twice.").bubble().frame(width: 400)
        #expect(ControlRoomHosting.size(of: bubble.modifier(ControlRoomArrival(isArriving: true))) == ControlRoomHosting.size(of: bubble))
        // A pulsing step is as tall as a still one.
        let row = ControlRoomEventRow.group([step("Read a.swift", .read), step("Edit a.swift", .edit, added: 3, removed: 1, minute: 1)], calendar: utc)
        #expect(ControlRoomHosting.height(of: ControlRoomEventRowView(row: row, pulses: true).frame(width: 600))
            == ControlRoomHosting.height(of: ControlRoomEventRowView(row: row).frame(width: 600)))
    }

    @Test func reduceMotionStillsEverything() {
        let moving = ControlRoomMotion(reduceMotion: false)
        #expect(moving.moves)
        #expect(moving.arrival != nil && moving.change != nil && moving.glow != nil)
        #expect(moving.rise > 0)
        #expect(moving.ring(for: .working) == .arc)
        #expect(moving.ring(for: .waiting) == .breathing)
        #expect(moving.ring(for: .idle) == .still && moving.ring(for: .compacting) == .still)
        #expect(moving.ring(for: nil) == .none)
        // Reduce Motion: nothing moves, changes appear at once, and the rings stay whole and still.
        let still = ControlRoomMotion(reduceMotion: true)
        #expect(!still.moves)
        #expect(still.arrival == nil && still.change == nil && still.glow == nil)
        #expect(still.rise == 0)
        for status in [SessionStatus.working, .waiting, .idle, .compacting] {
            #expect(still.ring(for: status) == .still, "\(status)")
        }
        #expect(still.ring(for: nil) == .none)
    }

    @Test func pulsesDotsAndArcsRunOnTheClock() {
        // Without a clock (still): whole and even.
        #expect(ControlRoomMotion.pulse(at: nil) == 1)
        #expect(ControlRoomMotion.breath(at: nil) == 1)
        #expect(Set((0..<3).map { ControlRoomMotion.dot($0, at: nil) }).count == 1)
        // On the clock: within their ranges, back where they started after a period, the dots one after another.
        let start = Date(timeIntervalSinceReferenceDate: 0)
        func over(_ period: TimeInterval, _ value: (Date) -> Double) -> [Double] {
            stride(from: 0.0, to: period, by: period / 40).map { value(start.addingTimeInterval($0)) }
        }
        let pulses = over(ControlRoomMotion.pulsePeriod) { ControlRoomMotion.pulse(at: $0) }
        #expect(pulses.allSatisfy { (0.3...1).contains($0) } && pulses.max()! - pulses.min()! > 0.5)
        #expect(abs(ControlRoomMotion.pulse(at: start) - ControlRoomMotion.pulse(at: start.addingTimeInterval(ControlRoomMotion.pulsePeriod))) < 0.001)
        let breaths = over(ControlRoomMotion.breathPeriod) { ControlRoomMotion.breath(at: $0) }
        #expect(breaths.allSatisfy { (0.25...1).contains($0) } && breaths.max()! - breaths.min()! > 0.5)
        #expect(Set((0..<3).map { ControlRoomMotion.dot($0, at: start) }).count == 3)
        // The arc goes round once per turn of the notch's spinner.
        #expect(ControlRoomMotion.arcPeriod == TerminalSpinner.frameInterval * Double(TerminalSpinner.frames.count))
        #expect(ControlRoomMotion.arcAngle(at: start) == 0)
        #expect(abs(ControlRoomMotion.arcAngle(at: start.addingTimeInterval(ControlRoomMotion.arcPeriod / 4)) - 90) < 0.001)
        #expect(abs(ControlRoomMotion.arcAngle(at: start.addingTimeInterval(-ControlRoomMotion.arcPeriod / 4)) - 270) < 0.001)
    }

    // MARK: The list's look

    @Test func repositoryColorsAreStableAndNotStatusColors() {
        // FNV-1a over UTF-8 as published, never `hashValue`: the same name gives the same color on every launch.
        #expect(RepositoryColor.hash("") == 0xcbf2_9ce4_8422_2325)
        #expect(RepositoryColor.hash("a") == 0xaf63_dc4c_8601_ec8c)
        #expect(RepositoryColor.hash("foobar") == 0x8594_4171_f739_67e8)
        #expect(RepositoryColor.hash("проект") == 0x5b0d_0f64_91ac_3b95)
        // As the design drew them: Workdeck purple, api-server teal.
        #expect(RepositoryColor.color(for: "Workdeck") == .purple)
        #expect(RepositoryColor.color(for: "api-server") == .teal)
        #expect(RepositoryColor.color(for: "website") == .brown)
        for name in ["Workdeck", "api-server", "website", "проект", ""] {
            #expect(RepositoryColor.color(for: name) == RepositoryColor.palette[RepositoryColor.index(for: name)])
        }
        // A fixed palette of distinct system colors, none of them a status color.
        let palette = RepositoryColor.palette
        #expect(palette.count >= 5)
        #expect(Set(palette).count == palette.count)
        let statuses: [SessionStatus] = [.working, .waiting, .idle, .compacting]
        // Pink draws as red beside the red badge.
        let taken: [Color] = [.blue, .orange, .green, .red, .cyan, .pink] + statuses.flatMap { [$0.notchColor, $0.ringColor] }
        for color in taken {
            #expect(!palette.contains(color), "\(color)")
        }
    }

    @Test func relativeTimeLabels() {
        let locale = Locale(identifier: "en_US")
        func label(_ secondsAgo: TimeInterval) -> String {
            ControlRoomText.relativeTime(fixedNow.addingTimeInterval(-secondsAgo), now: fixedNow, calendar: utc, locale: locale)
        }
        func spoken(_ secondsAgo: TimeInterval) -> String {
            ControlRoomText.relativeTimeSpoken(fixedNow.addingTimeInterval(-secondsAgo), now: fixedNow, calendar: utc, locale: locale)
        }
        #expect(label(0) == "now")
        #expect(label(59) == "now")
        // A clock a little ahead.
        #expect(label(-30) == "now")
        #expect(label(60) == "1m")
        #expect(label(4 * 60 + 59) == "4m")
        #expect(label(59 * 60 + 59) == "59m")
        #expect(label(2 * 3600) == "2h")
        // fixedNow is 12:00: midnight is still today, a second before it yesterday.
        #expect(label(12 * 3600) == "12h")
        #expect(label(12 * 3600 + 1) == "yest.")
        #expect(label(36 * 3600) == "yest.")
        #expect(label(36 * 3600 + 1) == "Oct 3")
        // VoiceOver reads words, not "4m".
        #expect(spoken(30) == "now")
        #expect(spoken(60) == "1 minute ago")
        #expect(spoken(4 * 60) == "4 minutes ago")
        #expect(spoken(3600) == "1 hour ago")
        #expect(spoken(2 * 3600) == "2 hours ago")
        #expect(spoken(20 * 3600) == "yesterday")
        #expect(spoken(40 * 3600) == "October 3")
    }

    @Test func ageLabels() {
        func age(_ secondsAgo: TimeInterval) -> String {
            ControlRoomText.age(fixedNow.addingTimeInterval(-secondsAgo), now: fixedNow, calendar: utc, locale: Locale(identifier: "en_US"))
        }
        #expect(age(59) == "now")
        #expect(age(40 * 60) == "40 min")
        #expect(age(2 * 3600) == "2 h")
        #expect(age(20 * 3600) == "yesterday")
        #expect(age(40 * 3600) == "Oct 3")
    }

    @Test func aChatRowNamesItsAccountOnlyInItsHelpTag() {
        func chat(_ status: SessionStatus?, account: String? = "work", agent: AgentKind = .claudeCode) -> ControlRoomChat {
            ControlRoomChat(
                chat: FeedChat(sessionID: "s1", agent: agent, project: "api-server", account: account),
                title: "Add last_seen and migrate", status: status, tmuxSession: nil, lastActivity: fixedNow, preview: nil
            )
        }
        // Waiting: bold, what it asks in orange.
        let waiting = ControlRoomRowText(chat(.waiting), waitingLine: "May I run npm run migrate?", preview: "The model is ready.")
        #expect(waiting.title == "Add last_seen and migrate")
        #expect(waiting.line == "May I run npm run migrate?")
        #expect(waiting.isWaiting)
        #expect(waiting.help == "Add last_seen and migrate · Claude Code · work")
        // Waiting with nothing read yet: it still says so in orange.
        let unread = ControlRoomRowText(chat(.waiting), waitingLine: nil, preview: "The model is ready.")
        #expect(unread.line == SessionsText.statusText(.waiting) && unread.isWaiting)
        // Otherwise the last words' preview in gray, else what it is doing.
        let working = ControlRoomRowText(chat(.working), waitingLine: "stale", preview: "The model is ready.")
        #expect(working.line == "The model is ready." && !working.isWaiting)
        // The title is gray only while idle (artboard 0); a live chat's is primary, an ended one's too (dimmed with
        // its row).
        #expect(ControlRoomRowText(chat(.idle), waitingLine: nil, preview: nil).isQuiet)
        #expect(![waiting, unread, working].contains { $0.isQuiet })
        #expect(!ControlRoomRowText(chat(.compacting), waitingLine: nil, preview: nil).isQuiet)
        #expect(!ControlRoomRowText(chat(nil), waitingLine: nil, preview: nil).isQuiet)
        #expect(ControlRoomRowText(chat(.idle), waitingLine: nil, preview: "").line == "idle")
        // At its limit (dialogs spec §5) the line says so in orange; what the chat asks goes first, as it can be answered.
        let limited = ControlRoomRowText(chat(.working), waitingLine: nil, limitLine: "limit · resets 21:40", preview: "The model is ready.")
        #expect(limited.line == "limit · resets 21:40" && limited.isOrange && !limited.isWaiting && !limited.isQuiet)
        let asking = ControlRoomRowText(chat(.waiting), waitingLine: "May I run npm run migrate?", limitLine: "limit · resets 21:40", preview: nil)
        #expect(asking.line == waiting.line && asking.isOrange && waiting.isOrange && !working.isOrange)
        // The main account adds nothing.
        #expect(ControlRoomRowText(chat(.idle, account: nil, agent: .codex), waitingLine: nil, preview: nil).help == "Add last_seen and migrate · Codex")
        // The account leaves the row's text; titles and words stay out of its descriptions.
        for text in [waiting, unread, working] {
            #expect(!text.title.contains("work") && !text.line.contains("work"))
            #expect(!String(describing: text).contains("migrate"))
            var dumped = ""
            dump(text, to: &dumped)
            #expect(!dumped.contains("migrate") && !dumped.contains("ready"))
        }
    }

    /// 0M, 2026-12-22: the ended rows are not under their repositories, so each says its project, whatever was said last.
    @Test func anEndedRowNamesItsProject() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        for (id, cwd, folder) in [
            ("codex", "/p/landing", fixture.codexLive), ("worktree", "/p/api-server/.claude/worktrees/fix-login", fixture.claudeLive),
        ] {
            for (name, minutesAgo) in [(HookEventName.userPromptSubmit, 45.0), (.stop, 42), (.sessionEnd, 40)] {
                var event = HookEvent(time: fixture.now.addingTimeInterval(-minutesAgo * 60), name: name, sessionID: id)
                event.cwd = cwd
                writeSessionEvent(event, to: folder)
            }
        }
        let controller = fixture.makeController()
        controller.isOpen = true
        await controller.settle()
        let rows = Dictionary(uniqueKeysWithValues: (controller.live + controller.ended).map { ($0.id, ControlRoomSidebar.text(of: $0, in: controller)) })
        #expect(rows["settings"]?.line == "Workdeck" && rows["settings"]?.title == "Settings over the CLI")
        #expect(rows["codex"]?.line == "landing" && rows["worktree"]?.line == "api-server")
        // Without a title it is what the picker calls it: its project is said under it. A live row's stands in the title.
        #expect(rows["codex"]?.title == "Untitled chat" && rows["worktree"]?.title == "Untitled chat" && rows["cx1"]?.title == "Workdeck")
        // A live row keeps the last words.
        #expect(rows["cx1"]?.line.hasPrefix("Done: the composer") == true)
        // VoiceOver reads the project where it read the last words.
        let ended = try #require(controller.ended.first { $0.id == "settings" })
        #expect(controller.words(for: try #require(ended.preview)) != nil)
        let row = ControlRoomChatRow(chat: ended, text: try #require(rows["settings"]), isRail: false, now: { fixedNow }, onOpen: nil)
        let read = ControlRoomMarkdownViewTests.spoken(row.accessibilityElement(children: .combine)).map(\.words).joined(separator: " ")
        #expect(read.contains("Settings over the CLI") && read.contains("Workdeck") && !read.contains("Finished"), "\(read)")
        controller.isOpen = false
    }

    @Test func aChatRowHasItsStripeOnItsLeadingEdge() throws {
        let chat = ControlRoomChat(
            chat: FeedChat(sessionID: "s1", agent: .claudeCode, project: "api-server", account: "work"),
            title: "Add last_seen and migrate", status: .waiting, tmuxSession: "s1", lastActivity: fixedNow, preview: nil
        )
        let text = ControlRoomRowText(chat, waitingLine: "May I run npm run migrate?", preview: nil)
        let margin: CGFloat = 10
        let width: CGFloat = 280
        let stripe = margin + ControlRoomListMetrics.chatRowIndent
        for picked in [false, true] {
            let row = ControlRoomChatRow(chat: chat, text: text, isRail: false, now: { fixedNow }, onOpen: nil)
                .modifier(ControlRoomPickedRow(pick: .chat("s1"), picked: picked ? .chat("s1") : .everyone, highlight: .chat(indent: ControlRoomListMetrics.chatRowIndent), combinesChildren: true, onPick: {}, onOpen: nil))
                .padding(margin)
            let pixels = try #require(ControlRoomPixels(row, width: width))
            let middle = pixels.size.height / 2
            // Indented, then the stripe in the repository's color.
            #expect(pixels.alpha(at: CGPoint(x: stripe - 2, y: middle)) < 0.02, "picked: \(picked)")
            #expect(pixels.matches(RepositoryColor.color(for: "api-server"), at: CGPoint(x: stripe + 1, y: middle)), "picked: \(picked)")
            // The gray pick starts at the stripe: square on the leading side, round on the trailing one.
            let between = pixels.alpha(at: CGPoint(x: stripe + 4, y: middle))
            #expect(picked ? between > 0.03 : between < 0.02, "picked: \(picked)")
            if picked {
                #expect(pixels.alpha(at: CGPoint(x: stripe + 3, y: margin + 0.5)) > 0.03)
                #expect(pixels.alpha(at: CGPoint(x: width - margin + ControlRoomListMetrics.highlightReach - 0.5, y: margin + 0.5)) < 0.02)
            }
        }
    }

    @Test func theEveryoneRowHasItsTileLineAndBadge() throws {
        let line = "api-server: May I run npm run migrate?"
        let width: CGFloat = 280
        func everyone(line: String?, waiting: Int) throws -> ControlRoomPixels {
            try #require(ControlRoomPixels(ControlRoomEveryoneRow(line: line, waiting: waiting, isRail: false).padding(10), width: width))
        }
        let full = try everyone(line: line, waiting: 2)
        let bare = try everyone(line: nil, waiting: 0)
        // The # tile in blue on the leading edge.
        #expect(full.matches(.blue, at: CGPoint(x: 12, y: full.size.height / 2)))
        // The line under the name.
        #expect(full.size.height > bare.size.height)
        // The waiting count as a red badge on the trailing side; none when nothing waits.
        #expect(full.contains(.red, inX: (width - 50)...(width - 10)))
        #expect(!bare.contains(.red, inX: (width - 50)...(width - 10)))
        #expect(ControlRoomEveryoneRow.spoken(line: line, waiting: 2) == "Everyone, api-server: May I run npm run migrate?, 2 waiting")
        #expect(ControlRoomEveryoneRow.spoken(line: nil, waiting: 0) == "Everyone")
    }

    @Test func aRepositoryHeaderHasItsTileNameAndCount() throws {
        let width: CGFloat = 280
        let header = try #require(ControlRoomPixels(ControlRoomRepositoryHeader(project: "api-server", count: 2).padding(10), width: width))
        let middle = header.size.height / 2
        // Its tile in its color, its name beside it, its count on the trailing side, nothing between.
        #expect(header.matches(RepositoryColor.color(for: "api-server"), at: CGPoint(x: 11, y: middle)))
        #expect(header.hasInk(inX: 36...60))
        #expect(!header.hasInk(inX: 140...240))
        let countEnd = width - 10 - ControlRoomRepositoryHeader.trailingInset
        #expect(header.hasInk(inX: (countEnd - 8)...countEnd))
        #expect(!header.hasInk(inX: (countEnd + 1)...(width - 10)))
        #expect(ControlRoomRepositoryHeader.spoken(project: "api-server", count: 2) == "api-server, 2 chats")
        #expect(ControlRoomRepositoryHeader.spoken(project: "landing", count: 1) == "landing, 1 chat")
    }

    @Test func liveChatsGroupByProjectInOrder() {
        func chat(_ id: String, _ project: String) -> ControlRoomChat {
            ControlRoomChat(chat: FeedChat(sessionID: id, agent: .claudeCode, project: project, account: nil), title: nil, status: .idle, tmuxSession: nil, lastActivity: fixedNow, preview: nil)
        }
        let groups = ControlRoomGroup.groups([chat("1", "Workdeck"), chat("2", "Workdeck"), chat("3", "api-server")])
        #expect(groups.map(\.project) == ["Workdeck", "api-server"])
        #expect(groups.map { $0.chats.map(\.id) } == [["1", "2"], ["3"]])
    }

    // MARK: The list's pick

    @Test func arrowOrderFollowsTheList() {
        func chat(_ id: String, _ project: String, ended: Bool = false) -> ControlRoomChat {
            ControlRoomChat(
                chat: FeedChat(sessionID: id, agent: .claudeCode, project: project, account: nil), title: nil,
                status: ended ? nil : .working, tmuxSession: nil, lastActivity: fixedNow, preview: nil
            )
        }
        let live = ControlRoomListPart.parts(live: [chat("1", "Workdeck"), chat("2", "Workdeck"), chat("3", "api-server")], macs: [])
        let ended = [chat("e1", "api-server", ended: true), chat("e2", "Workdeck", ended: true)]
        #expect(ControlRoomSidebar.picks(parts: live, ended: ended, showsEnded: false) == [.everyone, .chat("1"), .chat("2"), .chat("3")])
        #expect(ControlRoomSidebar.picks(parts: live, ended: ended, showsEnded: true) == [
            .everyone, .chat("1"), .chat("2"), .chat("3"), .chat("e1"), .chat("e2"),
        ])
        #expect(ControlRoomSidebar.picks(parts: [], ended: [], showsEnded: true) == [.everyone])
    }

    @Test func stepIsClamped() {
        let picks: [ControlRoomPick] = [.everyone, .chat("1"), .chat("2")]
        #expect(ControlRoomSidebar.step(from: .everyone, by: -1, in: picks) == .everyone)
        #expect(ControlRoomSidebar.step(from: .everyone, by: 1, in: picks) == .chat("1"))
        #expect(ControlRoomSidebar.step(from: .chat("1"), by: 1, in: picks) == .chat("2"))
        #expect(ControlRoomSidebar.step(from: .chat("2"), by: -1, in: picks) == .chat("1"))
        #expect(ControlRoomSidebar.step(from: .chat("2"), by: 1, in: picks) == .chat("2"))
        // A pick the list no longer shows (an ended chat with Ended closed) steps from the top.
        #expect(ControlRoomSidebar.step(from: .chat("gone"), by: 1, in: picks) == .chat("1"))
        #expect(ControlRoomSidebar.step(from: .chat("gone"), by: -1, in: picks) == .everyone)
    }

    @Test func thePickedRowIsMarkedSelected() {
        // The offscreen host builds no accessibility nodes for a List's cells, so this checks the decision each row's
        // highlight and selected trait share.
        let rows: [ControlRoomPick] = [.everyone, .chat("review"), .chat("migrate"), .chat("settings")]
        func selected(_ chat: String?) -> [ControlRoomPick] {
            let picked = ControlRoomSidebar.pick(for: FeedFilter(chat: chat, needsYouOnly: true))
            return rows.filter { row in
                let modifier = ControlRoomPickedRow(pick: row, picked: picked, combinesChildren: true, onPick: {}, onOpen: nil)
                #expect(modifier.traits.contains(.isSelected) == modifier.isPicked)
                return modifier.isPicked
            }
        }
        #expect(selected(nil) == [.everyone])
        #expect(selected("migrate") == [.chat("migrate")])
        #expect(selected("settings") == [.chat("settings")])
        #expect(selected("gone") == [])
    }

    @Test func aRowOffersOpenOrContinueToVoiceOver() {
        // The offscreen host builds no accessibility tree; this checks the actions the row's element is given.
        let opened = OpenedChats()
        let live = ControlRoomPickedRow(pick: .chat("migrate"), picked: .everyone, combinesChildren: true, onPick: {}, onOpen: { opened.ids.append("migrate") })
        #expect(live.namedActions.map(\.name) == [ControlRoomText.open])
        live.namedActions.first?.perform()
        #expect(opened.ids == ["migrate"])
        let ended = ControlRoomPickedRow(pick: .chat("settings"), picked: .everyone, combinesChildren: true, onPick: {}, onOpen: {},
                                         openTitle: ControlRoomText.continueEnded)
        #expect(ended.namedActions.map(\.name) == ["Continue"])
        for row in [
            ControlRoomPickedRow(pick: .everyone, picked: .everyone, combinesChildren: true, onPick: {}, onOpen: nil),
            ControlRoomPickedRow(pick: .chat("settings"), picked: .everyone, combinesChildren: true, onPick: {}, onOpen: nil),
        ] {
            #expect(row.namedActions.isEmpty)
        }
    }

    @Test func theRowsClickAreaLeavesItsLayoutAlone() {
        // The click area reaches over the list's insets; the row still lays out as its content.
        let chat = ControlRoomChat(chat: FeedChat(sessionID: "s1", agent: .claudeCode, project: "api-server", account: "work"),
                                   title: "Fix the limiter", status: .working, tmuxSession: "s1", lastActivity: fixedNow, preview: nil)
        let text = ControlRoomRowText(chat, waitingLine: nil, preview: "Done")
        for isRail in [false, true] {
            let content = ControlRoomChatRow(chat: chat, text: text, isRail: isRail, now: { fixedNow }, onOpen: {})
            // The indent is the row's own: the highlight starts at the stripe after it.
            let indent = isRail ? 0 : ControlRoomListMetrics.chatRowIndent
            let row = content.modifier(ControlRoomPickedRow(pick: .chat("s1"), picked: .chat("s1"), highlight: .chat(indent: indent), combinesChildren: !isRail, onPick: {}, onOpen: {}))
            let size = ControlRoomHosting.size(of: content)
            #expect(ControlRoomHosting.size(of: row) == CGSize(width: size.width + indent, height: size.height), "rail: \(isRail)")
        }
        let everyone = ControlRoomEveryoneRow(line: "api-server: Bash · Run npm run migrate", waiting: 1, isRail: false)
        let picked = everyone.modifier(ControlRoomPickedRow(pick: .everyone, picked: .everyone, combinesChildren: false, onPick: {}, onOpen: nil))
        #expect(ControlRoomHosting.size(of: picked) == ControlRoomHosting.size(of: everyone))
        #expect(ControlRoomPickedRow.clickReach > 0)
    }

    @Test func aDoubleClickOnOpenOpensOnce() throws {
        func click(_ type: NSEvent.EventType, count: Int) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: count, pressure: 0)
        }
        #expect(ControlRoomChatRow.isFirstClick(click(.leftMouseUp, count: 1)))
        #expect(!ControlRoomChatRow.isFirstClick(click(.leftMouseUp, count: 2)))
        #expect(!ControlRoomChatRow.isFirstClick(click(.leftMouseDown, count: 3)))
        // Not a click: the keyboard or VoiceOver pressed it.
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                   characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)
        #expect(ControlRoomChatRow.isFirstClick(try #require(key)))
        #expect(ControlRoomChatRow.isFirstClick(nil))
    }

    @Test func keysMoveThePickAndReturnOpensALiveChat() async throws {
        let fixture = ControlRoomFixture()
        await fixture.fill()
        let opened = OpenedChats()
        let controller = fixture.makeController(activate: { opened.ids.append($0) })
        controller.isOpen = true
        await controller.settle()
        defer { controller.isOpen = false }
        let sidebar = ControlRoomSidebar(controller: controller, state: .constant(ControlRoomWindowState(showsEnded: true)))
        try await ControlRoomHosting.typing(into: sidebar, size: CGSize(width: 280, height: 560)) { press in
            // ↓ walks Everyone, the live chats by project, then Ended, and stops at the last row.
            for expected in ["review", "cx1", "migrate", "settings", "settings"] {
                await press(.down)
                #expect(controller.filter.chat == expected)
            }
            // Return opens a live chat only.
            await press(.return)
            #expect(opened.ids.isEmpty)
            await press(.up)
            await press(.return)
            #expect(opened.ids == ["migrate"])
            for _ in 0..<4 {
                await press(.up)
            }
            #expect(controller.filter.chat == nil)
            await press(.return)
            #expect(opened.ids == ["migrate"])
        }
    }

    // MARK: The window

    @Test func theWindowRendersEmptyAndFull() async throws {
        let empty = ControlRoomFixture()
        let emptyController = empty.makeController()
        var checkedEmpty = false
        let emptyImage = try await ControlRoomHosting.draw(ControlRoomWindow(controller: emptyController, grid: empty.makeGrid(for: emptyController)), until: { emptyController.isOpen }) {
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
        let image = try await ControlRoomHosting.draw(ControlRoomWindow(controller: controller, grid: full.makeGrid(for: controller)), until: { controller.isOpen }) {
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

    /// Renders the window, the whole feed with its steps expanded (in pages) and the waiting call's cards for a look,
    /// light and dark, into the folder `WORKDECK_CONTROL_ROOM_RENDER` names (passed as
    /// `TEST_RUNNER_WORKDECK_CONTROL_ROOM_RENDER=<folder>`, run alone with `-only-testing`; add
    /// `TEST_RUNNER_WORKDECK_SCREENSHOTS=1` to draw as an active app). Without it nothing is rendered, and nothing is
    /// ever written into the repository.
    @Test(.enabled(if: ControlRoomHosting.renderFolder != nil))
    func renderTheWindowForALook() async throws {
        let folder = try #require(ControlRoomHosting.renderFolder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let size = CGSize(width: 1400, height: 900)
        let panes = try ControlRoomPaneScreens.client()
        let endingPanes = try ControlRoomPaneScreens.client(ending: ["cx1", "review"])
        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            let fixture = ControlRoomFixture()
            await fixture.fill()
            await fixture.addWebsite()
            // Every live chat runs in Workdeck's tmux; Codex's client ends at once (detached). review, migrate and cx1 are
            // placed (pinned); hero, the chat left over, fills pane 4 on its own each time the window opens.
            fixture.tmux.names = ["review": "review", "migrate": "migrate", "cx1": "cx1", "hero": "hero"]
            let controller = fixture.makeController()
            let grid = fixture.makeGrid(for: controller)
            grid.place("review", in: 0)
            grid.place("migrate", in: 1)
            grid.place("cx1", in: 2)
            // A limit alert for Everyone, as the notch noted it.
            let window5h = UsageWindow(kind: .fiveHour, usedPercent: 82, resetsAt: fixture.now.addingTimeInterval(2 * 3600))
            controller.noteAlert(.threshold(window5h, threshold: 80), at: fixture.now.addingTimeInterval(-11 * 60))
            // The window opens the controller as it appears and closes it with the window.
            func window(
                _ name: String, _ filter: FeedFilter, _ state: ControlRoomWindowState = ControlRoomWindowState(),
                size: CGSize = size, panes: ControlRoomPaneTmux = panes, update: () async -> Void = {}
            ) async throws {
                controller.filter = filter
                let view = ControlRoomWindow(controller: controller, grid: grid, initialState: state)
                    .environment(\.controlRoomPaneTmux, panes)
                try await ControlRoomHosting.render(view, size: size, dark: dark, to: folder.appending(path: "\(name)-\(suffix).png")) {
                    await controller.settle()
                    // Pane 1 has the keyboard.
                    grid.focus(0)
                    await ControlRoomHosting.poll { grid.keyboardSlot == 0 }
                    await update()
                }
            }
            try await window("everyone", FeedFilter(chat: nil, needsYouOnly: false))
            try await window("picked", FeedFilter(chat: "migrate", needsYouOnly: false), ControlRoomWindowState(showsEnded: true))
            try await window("needs-you", FeedFilter(chat: nil, needsYouOnly: true))
            try await window("review", FeedFilter(chat: "review", needsYouOnly: false))
            try await window("rail", FeedFilter(chat: nil, needsYouOnly: false), ControlRoomWindowState(isRail: true))
            // The chat panel hidden, its Needs you gone with it.
            grid.toggleChatPanel()
            try await window("panel-hidden", FeedFilter(chat: nil, needsYouOnly: false))
            grid.toggleChatPanel()
            // The grid's other layouts, a zoomed pane, and a window narrow enough for the rail.
            grid.setLayout(.oneAndTwo)
            try await window("grid-one-and-two", FeedFilter(chat: nil, needsYouOnly: false))
            grid.setLayout(.threeByTwo)
            try await window("grid-three-by-two", FeedFilter(chat: nil, needsYouOnly: false))
            grid.setLayout(.twoByTwo)
            try await window("zoomed", FeedFilter(chat: nil, needsYouOnly: false)) {
                grid.toggleZoom()
            }
            try await window("narrow", FeedFilter(chat: nil, needsYouOnly: false), size: CGSize(width: 1100, height: 760))
            // The pane picker (0G) open on pane 3, as a title's ⌄ opens it: review works off screen; Codex's chat is in
            // pane 1, hero fills pane 4 on its own, and pane 2 stays empty (cleared, it keeps its pin). api-server's chat
            // is the picker's own pane's, left out. Then a search.
            for slot in 0..<4 {
                grid.clear(slot)
            }
            grid.place("cx1", in: 0)
            grid.place("migrate", in: 2)
            for (name, query) in [("picker", nil), ("picker-search", "work")] as [(String, String?)] {
                try await window(name, FeedFilter(chat: nil, needsYouOnly: false)) {
                    grid.openPicker(for: 2)
                    await ControlRoomHosting.poll { ControlRoomHosting.pickerField()?.currentEditor() != nil }
                    if let query {
                        ControlRoomHosting.pickerField()?.currentEditor()?.insertText(query)
                    }
                }
            }
            // The same pane zoomed, with the keyboard, its picker open.
            try await window("picker-zoomed", FeedFilter(chat: nil, needsYouOnly: false)) {
                grid.focus(2)
                await ControlRoomHosting.poll { grid.keyboardSlot == 2 }
                grid.toggleZoom()
                grid.openPicker(for: 2)
                await ControlRoomHosting.poll { ControlRoomHosting.pickerField()?.currentEditor() != nil }
            }
            for slot in 0..<4 {
                grid.clear(slot)
            }
            grid.place("review", in: 0)
            grid.place("migrate", in: 1)
            grid.place("cx1", in: 2)
            // Review's chat ends while it shows, and its client with it: its pane keeps the last screen, dimmed, "ended".
            try await window("ended", FeedFilter(chat: nil, needsYouOnly: false), panes: endingPanes) {
                fixture.lists.claude.removeAll { $0.id == "review" }
                fixture.tmux.names["review"] = nil
                controller.receive([HookEvent(time: fixture.now, name: .sessionEnd, sessionID: "review")], from: .claudeCode)
                await controller.settle()
            }
            // The list alone: drawn in the window, the sidebar's glass leaves it blank. The chats on screen carry their
            // panes' numbers.
            controller.filter = FeedFilter(chat: nil, needsYouOnly: false)
            controller.isOpen = true
            await controller.settle()
            let sidebar = ControlRoomSidebar(controller: controller, state: .constant(ControlRoomWindowState(showsEnded: true)), grid: grid)
                .frame(width: 280, height: 560)
            try await ControlRoomHosting.render(sidebar, size: CGSize(width: 280, height: 560), dark: dark, to: folder.appending(path: "sidebar-\(suffix).png"))
            let rail = ControlRoomSidebar(controller: controller, state: .constant(ControlRoomWindowState(isRail: true)))
                .frame(width: ControlRoomWindow.railWidth, height: 560)
            try await ControlRoomHosting.render(rail, size: CGSize(width: ControlRoomWindow.railWidth, height: 560), dark: dark, to: folder.appending(path: "sidebar-rail-\(suffix).png"))
            // A waiting chat picked under a red accent: the pick's gray and the row's colors do not follow the accent.
            controller.filter = FeedFilter(chat: "migrate", needsYouOnly: false)
            await controller.settle()
            let picked = ControlRoomSidebar(controller: controller, state: .constant(ControlRoomWindowState(showsEnded: true)), grid: grid)
                .frame(width: 280, height: 560)
                .tint(.red)
            try await ControlRoomHosting.render(picked, size: CGSize(width: 280, height: 560), dark: dark, to: folder.appending(path: "sidebar-picked-\(suffix).png"))
            let railPicked = ControlRoomSidebar(controller: controller, state: .constant(ControlRoomWindowState(isRail: true)))
                .frame(width: ControlRoomWindow.railWidth, height: 560)
                .tint(.red)
            try await ControlRoomHosting.render(railPicked, size: CGSize(width: ControlRoomWindow.railWidth, height: 560), dark: dark, to: folder.appending(path: "sidebar-rail-picked-\(suffix).png"))
            // A working chat picked, then an ended one: the dimmed row on the gray pick.
            for (name, chat) in [("working", "review"), ("ended", "settings")] {
                controller.filter = FeedFilter(chat: chat, needsYouOnly: false)
                await controller.settle()
                let list = ControlRoomSidebar(controller: controller, state: .constant(ControlRoomWindowState(showsEnded: true)))
                    .frame(width: 280, height: 560)
                try await ControlRoomHosting.render(list, size: CGSize(width: 280, height: 560), dark: dark, to: folder.appending(path: "sidebar-picked-\(name)-\(suffix).png"))
            }
            // The whole feed at the window's feed width, every steps line expanded: Everyone and two chats.
            for (name, chat) in [("everyone", nil), ("review", "review"), ("migrate", "migrate")] as [(String, String?)] {
                controller.filter = FeedFilter(chat: chat, needsYouOnly: false)
                await controller.settle()
                let column = ControlRoomFeedColumn(controller: controller, width: 720)
                let height = await ControlRoomHosting.fittingHeight(column, width: 720, timeout: .seconds(1)) { _ in false }
                // A window is no taller than the screen: a page at a time, each under the title bar.
                let page: CGFloat = 820
                for (index, top) in stride(from: 0, to: height, by: page).enumerated() {
                    let shown = column
                        .frame(height: height, alignment: .top)
                        .offset(y: -top)
                        .frame(width: 720, height: page, alignment: .top)
                        .clipped()
                        .padding(.top, 40)
                    try await ControlRoomHosting.render(shown, size: CGSize(width: 720, height: page + 40), dark: dark, to: folder.appending(path: "feed-\(name)-\(index + 1)-\(suffix).png"))
                }
            }
            // `↓ 3 new` over a feed scrolled up, as the feed draws it over its bottom edge.
            controller.filter = FeedFilter(chat: "review", needsYouOnly: false)
            await controller.settle()
            let scrolledUp = ControlRoomFeedColumn(controller: controller, width: 720)
                .frame(width: 720, height: 420, alignment: .top)
                .clipped()
                .overlay(alignment: .bottom) {
                    ControlRoomNewBelowButton(count: 3) {}
                        .padding(.bottom, 12)
                }
                .padding(.top, 40)
            try await ControlRoomHosting.render(scrolledUp, size: CGSize(width: 720, height: 460), dark: dark, to: folder.appending(path: "new-below-\(suffix).png"))
            // Sent from the field (0K): `@all` in Everyone with its Not sent: line (no tmux here: the waiting chats and the
            // chat without a pane are listed), then a message from a chat's own feed.
            try await window("sent", FeedFilter(chat: nil, needsYouOnly: false)) {
                controller.sendMessage("Commit what you have before 21:00, please.", to: ["migrate", "cx1", "hero"], address: .all(count: 1), feed: .everyone)
                await controller.settle()
            }
            try await window("sent-chat", FeedFilter(chat: "cx1", needsYouOnly: false)) {
                controller.sendMessage("Run the notch tests again.", to: ["cx1"], address: .chat, feed: .chat("cx1"))
                await controller.settle()
            }
            controller.isOpen = false
            // The waiting call's cards on their own: waiting and answered.
            let cards = ControlRoomCallCards()
            let cardsHeight = await ControlRoomHosting.fittingHeight(cards, width: 640, timeout: .seconds(1)) { _ in false }
            try await ControlRoomHosting.render(cards, size: CGSize(width: 640, height: cardsHeight), dark: dark, to: folder.appending(path: "cards-\(suffix).png"))
            // What moves, as still frames (spec §12.8).
            let frames = ControlRoomMotionFrames()
            let framesHeight = await ControlRoomHosting.fittingHeight(frames, width: 640, timeout: .seconds(1)) { _ in false }
            try await ControlRoomHosting.render(frames, size: CGSize(width: 640, height: framesHeight), dark: dark, to: folder.appending(path: "motion-\(suffix).png"))
            let emptyFixture = ControlRoomFixture()
            let emptyController = emptyFixture.makeController()
            let emptyGrid = emptyFixture.makeGrid(for: emptyController)
            try await ControlRoomHosting.render(ControlRoomWindow(controller: emptyController, grid: emptyGrid), size: size, dark: dark, to: folder.appending(path: "empty-\(suffix).png")) {
                await emptyController.settle()
            }
            emptyController.filter.needsYouOnly = true
            try await ControlRoomHosting.render(ControlRoomWindow(controller: emptyController, grid: emptyGrid), size: size, dark: dark, to: folder.appending(path: "nothing-waiting-\(suffix).png")) {
                await emptyController.settle()
            }
            // No tmux installed: the grid says what it needs.
            emptyFixture.tmux.isAvailable = false
            emptyController.filter.needsYouOnly = false
            try await ControlRoomHosting.render(ControlRoomWindow(controller: emptyController, grid: emptyGrid), size: size, dark: dark, to: folder.appending(path: "no-tmux-\(suffix).png")) {
                await emptyController.settle()
            }
        }
    }
}

extension ControlRoomPaneTmux {
    /// Every hosting helper's pane client unless the view sets its own: `/usr/bin/true` ends at once, so a pane shows
    /// "Detached" and no test can attach to the user's `workdeck` server by accident.
    static let testEnding = ControlRoomPaneTmux(binary: { URL(filePath: "/usr/bin/true") }, socketName: "workdeck-test-none")
}

/// Made-up terminal screens for a look at the grid, with no tmux: a script in a temporary folder stands for tmux, prints
/// a screen like the agent's for the session named last in its arguments and stays; the sessions in `ending` (Codex's
/// `cx1` by default) end at once, so their panes show "Detached" over the screen, or "ended" once their chat is gone.
enum ControlRoomPaneScreens {
    static func client(ending: Set<String> = ["cx1"]) throws -> ControlRoomPaneTmux {
        let script = makeTemporaryDirectory().appending(path: "tmux")
        let review = [
            "\u{1B}[32m●\u{1B}[0m Update(ReviewScreen.swift)",
            "  ⎿  Updated with 42 additions and 3 removals",
            "",
            "\u{1B}[32m●\u{1B}[0m Bash(Run targeted tests)",
            "  ⎿  Test run with 61 tests in 4 suites passed",
            "",
            "\u{1B}[38;5;209m✻\u{1B}[0m Wiring the review into the settings screen… \u{1B}[2m(esc to interrupt)\u{1B}[0m",
        ]
        let migrate = [
            "\u{1B}[38;5;214m╭───────────────────────────────────────╮",
            "│\u{1B}[0m \u{1B}[1mBash command\u{1B}[0m                          \u{1B}[38;5;214m│",
            "│\u{1B}[0m   npm run migrate                     \u{1B}[38;5;214m│",
            "│\u{1B}[0m   \u{1B}[2mRun database migration\u{1B}[0m              \u{1B}[38;5;214m│",
            "│\u{1B}[0m                                       \u{1B}[38;5;214m│",
            "│\u{1B}[0m Do you want to proceed?               \u{1B}[38;5;214m│",
            "│\u{1B}[0m \u{1B}[36m❯ 1. Yes\u{1B}[0m                              \u{1B}[38;5;214m│",
            "│\u{1B}[0m   2. Yes, and don't ask again         \u{1B}[38;5;214m│",
            "│\u{1B}[0m   3. No                               \u{1B}[38;5;214m│",
            "╰───────────────────────────────────────╯\u{1B}[0m",
        ]
        let codex = [
            "• Edited NotchComposer.swift (\u{1B}[32m+5\u{1B}[0m \u{1B}[31m−5\u{1B}[0m)",
            "",
            "• Done: the composer no longer flashes twice when both agents alert at once.",
            "",
            "› ",
        ]
        func screen(_ lines: [String]) -> String {
            lines.joined(separator: "\r\n").replacingOccurrences(of: "'", with: "'\\''")
        }
        let text = """
        #!/bin/sh
        for last; do :; done
        case "${last#=}" in
        review) printf '%s' '\(screen(review))' ;;
        migrate) printf '%s' '\(screen(migrate))' ;;
        cx1) printf '%s' '\(screen(codex))' ;;
        esac
        case "${last#=}" in
        \(ending.sorted().joined(separator: "|"))) exit 0 ;;
        esac
        exec /bin/sleep 60

        """
        try text.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return ControlRoomPaneTmux(binary: { script }, socketName: "workdeck-test-none")
    }
}

/// The feed's rows for a look, as `ControlRoomFeedView` lays them out but without scrolling, every steps group
/// expanded, with the chats at work at the bottom; its clocked parts drawn as at `ControlRoomMotionFrames.instant`.
private struct ControlRoomFeedColumn: View {
    let controller: ControlRoomController
    let width: CGFloat

    var body: some View {
        let chats = Dictionary((controller.live + controller.ended).map { ($0.id, $0) }) { first, _ in first }
        let showsChat = controller.filter.chat == nil
        let rows = ControlRoomFeedRow.rows(
            controller.items, everyone: showsChat, hasWords: { controller.words(for: $0) != nil }, isNotYours: controller.isNotYours,
            hidden: controller.sentFold(in: controller.items)
        )
        let running = ControlRoomFeedRow.runningSteps(rows, working: Set(controller.live.filter { $0.status == .working }.map(\.id)))
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                ControlRoomMessage(row: row, controller: controller, chats: chats, showsChat: showsChat, expandsSteps: true, isRunning: running.contains(row.id))
                    .padding(.top, ControlRoomFeedRow.spacing(after: index > 0 ? rows[index - 1] : nil, before: row))
            }
            if let working = ControlRoomWorking.shown(filter: controller.filter, live: controller.live) {
                ControlRoomWorkingView(working: working)
                    .padding(.top, ControlRoomFeedRow.messageSpacing)
            }
        }
        .padding(.horizontal, ControlRoomFeedView.horizontalPadding)
        .padding(.vertical, 14)
        .frame(width: width)
        .environment(\.controlRoomFrame, ControlRoomMotionFrames.instant)
    }
}

/// Still frames of what moves (spec §12.8), each as it is at `instant`: the working line with one and with three
/// chats, a chat's dots, a running turn's steps with its symbol mid-pulse, rings (working mid-arc, waiting
/// mid-breath, idle, ended) at the list's size and larger, a new "needs you" mid-glow beside a settled one, and
/// `↓ 3 new`.
private struct ControlRoomMotionFrames: View {
    /// A moment when the pulse is dim, the arc a little past its half and the breath half way.
    static let instant = Date(timeIntervalSinceReferenceDate: 0.45)

    private func chat(_ id: String, _ project: String, _ title: String?, _ status: SessionStatus?) -> ControlRoomChat {
        ControlRoomChat(
            chat: FeedChat(sessionID: id, agent: id == "cx1" ? .codex : .claudeCode, project: project, account: nil),
            title: title, status: status, tmuxSession: nil, lastActivity: fixedNow, preview: nil
        )
    }

    var body: some View {
        let review = chat("review", "Workdeck", "Review screen polish", .working)
        let others = [chat("cx1", "Workdeck", nil, .working), chat("hero", "website", "Hero variants", .working)]
        let steps = [
            FeedStep(summary: "Read ScreenParts.swift", kind: .read, files: [], added: nil, removed: nil, at: fixedNow),
            FeedStep(summary: "Edit ScreenParts.swift", kind: .edit, files: ["ScreenParts.swift"], added: 8, removed: 1, at: fixedNow.addingTimeInterval(60)),
        ]
        VStack(alignment: .leading, spacing: 14) {
            if let one = ControlRoomWorkingLine([review]), let three = ControlRoomWorkingLine([review] + others) {
                ControlRoomWorkingView(working: .line(one))
                ControlRoomWorkingView(working: .line(three))
            }
            ControlRoomWorkingView(working: .dots)
            ControlRoomStepsRow(steps: steps, isRunning: true)
            ControlRoomStepsRow(steps: steps, isExpanded: true, isRunning: true)
            HStack(spacing: 14) {
                ForEach([review, chat("migrate", "api-server", "Migrate", .waiting), chat("idle", "Workdeck", nil, .idle), chat("ended", "Workdeck", nil, nil)]) { row in
                    ControlRoomAvatar(agent: row.chat.agent, state: row.state, size: ControlRoomChatRow.avatarSize)
                }
                ForEach([review, chat("migrate", "api-server", "Migrate", .waiting)]) { row in
                    ControlRoomAvatar(agent: row.chat.agent, state: row.state, size: 56)
                }
            }
            HStack(alignment: .top, spacing: 14) {
                Text(verbatim: "May I run `npm run migrate` now?")
                    .bubble(tint: .orange, glow: 0.7)
                Text(verbatim: "May I run `npm run migrate` now?")
                    .bubble(tint: .orange)
            }
            ControlRoomNewBelowButton(count: 3) {}
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 20)
        .padding(.top, 40)
        .padding(.bottom, 20)
        .frame(width: 640, alignment: .leading)
        .environment(\.controlRoomFrame, Self.instant)
    }
}

/// A "needs you" message for each kind of call, waiting and answered, with made-up text: its header line (the state's
/// tag and the time) over what `ControlRoomNeedsYou` draws, as one chat's feed shows it.
private struct ControlRoomCallCards: View {
    /// The questions answered: the first option of the first, two options and typed words for the second.
    static func answered(_ call: PendingCall) -> PendingCall {
        guard case let .questions(questions) = call else { return call }
        return .questions(questions.enumerated().map { index, question in
            var question = question
            question.answer = index == 0
                ? AskedAnswer(chosen: [0], typed: nil, note: nil)
                : AskedAnswer(chosen: [0, 1], typed: "and the UI tests on staging", note: nil)
            return question
        })
    }

    var body: some View {
        let questions = PendingCall.questions([
            AskedQuestion(header: "Database", question: "Which database should the migration target?", options: [
                AskedOption(label: "Postgres", detail: "The production database; the migration runs in one transaction."),
                AskedOption(label: "SQLite", detail: "Local only, for the tests."),
            ], allowsSeveral: false),
            AskedQuestion(header: nil, question: "Which checks should run after it?", options: [
                AskedOption(label: "Lint", detail: nil),
                AskedOption(label: "Tests", detail: "The whole suite."),
                AskedOption(label: "Screenshots", detail: nil),
            ], allowsSeveral: true),
        ])
        let hero = PendingCall.questions([
            AskedQuestion(header: "Hero", question: "Keep hero variant A (big headline) or B (product shot)?", options: [
                AskedOption(label: "A", detail: "The big headline."),
                AskedOption(label: "B", detail: "The product shot."),
            ], allowsSeveral: false),
        ])
        let long = PendingCall.command((1...12).map { "echo \"step \($0) of the release checklist\"" }.joined(separator: " && \\\n"))
        VStack(alignment: .leading, spacing: 12) {
            message(answered: false) {
                ControlRoomNeedsYou(request: "AskUserQuestion", words: AgentWords(text: "Two things before I start:"), call: questions, answered: false)
            }
            message(answered: false) {
                ControlRoomNeedsYou(request: "AskUserQuestion", words: nil, call: hero, answered: false)
            }
            message(answered: false) {
                ControlRoomNeedsYou(request: "Bash · Run the release checklist", words: nil, call: long, answered: false)
            }
            message(answered: true) {
                ControlRoomNeedsYou(request: "Bash · Run npm run migrate", words: AgentWords(text: "May I run the migration now?"), call: .command("npm run migrate"), answered: true)
            }
            message(answered: true) {
                ControlRoomNeedsYou(request: "AskUserQuestion", words: nil, call: Self.answered(questions), answered: true)
            }
            message(answered: false) {
                ControlRoomNeedsYou(request: "WebFetch · docs.example.com", words: nil, call: nil, answered: false)
            }
            // The pointer on an option: its hint over the question.
            if case let .questions(asked) = questions {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: asked[0].question)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color.orange.opacity(0.12)))
                    ControlRoomOptionCapsules(question: NeedsYouQuestion(asked[0]), answered: false, hinted: 1)
                }
                .padding(.top, 30)
            }
        }
        .frame(maxWidth: ControlRoomSideLayout.maxWidth, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.top, 40)
        .padding(.bottom, 14)
    }

    private func message(answered: Bool, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: ControlRoomMessage.captionSpacing) {
            ControlRoomMessageHeader(line: ControlRoomMessageLine(place: nil, tag: .needs(answered: answered), time: "16:17"))
            content()
        }
    }
}

/// One chat's own feed, its history taller than the window, in a window off every screen, scrolled as a wheel does it.
@MainActor
final class ScrolledFeed {
    let controller: ControlRoomController
    private let fixture = ControlRoomFixture()
    private var window = NSWindow()
    private var scroll = NSScrollView()

    init() async throws {
        let start = fixture.now.addingTimeInterval(-3_600)
        for turn in 0..<15 {
            let at = start.addingTimeInterval(Double(turn) * 120)
            await fixture.source.scriptPrompt("Prompt \(turn)", at: at)
            await fixture.source.script("Answer \(turn)", at: at.addingTimeInterval(60))
            writeSessionEvent(Self.event(.userPromptSubmit, at), to: fixture.claudeLive)
            writeSessionEvent(Self.event(.stop, at.addingTimeInterval(60)), to: fixture.claudeLive)
        }
        fixture.lists.claude = [ClaudeSession(id: "a", cwd: "/p/Workdeck", status: .idle, since: start, lastEventAt: fixture.now)]
        fixture.tmux.names = ["a": "a"]
        controller = fixture.makeController()
        controller.isOpen = true
        controller.filter.chat = "a"
        await controller.settle()
    }

    private static func event(_ name: HookEventName, _ at: Date) -> HookEvent {
        var event = HookEvent(time: at, name: name, sessionID: "a")
        event.cwd = "/p/Workdeck"
        return event
    }

    func show(_ body: (ScrolledFeed) async throws -> Void) async throws {
        defer { controller.isOpen = false }
        try await ControlRoomGridViewsTests.show(ControlRoomFeedView(controller: controller), size: CGSize(width: 420, height: 600)) { window in
            self.window = window
            await ControlRoomGridViewsTests.expectSoon { ControlRoomGridViewsTests.feedScrollView(in: window) != nil }
            scroll = try #require(ControlRoomGridViewsTests.feedScrollView(in: window))
            await ControlRoomGridViewsTests.expectSoon("the feed did not open on its bottom") { isAtEnd }
            try await body(self)
        }
    }

    /// The agent's words come in, one line long.
    func message(_ text: String) async {
        fixture.now += 60
        await fixture.source.script(text, at: fixture.now)
        controller.receive([Self.event(.stop, fixture.now)], from: .claudeCode)
        await controller.settle()
        await settle()
    }

    /// The message field holds `text`.
    func type(_ text: String) async {
        controller.composer.edit(text, caret: 0, in: .chat("a"))
        await settle()
        await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
    }

    /// How much of the feed's view the message field covers.
    var foot: CGFloat { scroll.contentInsets.bottom }

    /// The user moves the feed `distance` down and lets go. An offscreen window gets no display refresh, which SwiftUI's
    /// scroll views need to answer a wheel: the clip view is moved, with the notifications AppKit posts around a scroll.
    func scroll(by distance: CGFloat) async {
        let center = NotificationCenter.default
        let clip = scroll.contentView
        center.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: clip.bounds.minY + min(distance, below)))
        scroll.reflectScrolledClipView(clip)
        center.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
        ControlRoomHosting.spin(0.02)
        center.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        await settle()
    }

    func settle() async {
        for _ in 0..<3 {
            ControlRoomHosting.spin(0.01)
            await Task.yield()
        }
    }

    /// The number of `↓ N new` as VoiceOver reads it; 0 without the capsule.
    var new: Int {
        guard let content = window.contentView else { return 0 }
        let words = ControlRoomMarkdownViewTests.spoken(in: content).map(\.words).first { $0.hasSuffix(" below") }
        return words.flatMap { $0.split(separator: " ").first }.flatMap { Int($0) } ?? 0
    }

    func clickNew() async {
        guard let content = window.contentView else { return }
        // The capsule's middle: 12 pt over the message field and about 13 pt more.
        ControlRoomGridViewsTests.click(at: CGPoint(x: content.bounds.midX, y: content.bounds.height - scroll.contentInsets.bottom - 25), in: window)
        await settle()
    }

    func press(_ button: String) -> Bool {
        window.contentView.map { ControlRoomMarkdownViewTests.press(button, in: $0) } ?? false
    }

    /// How far the feed can still scroll down.
    var below: CGFloat {
        (scroll.documentView?.frame.height ?? 0) + scroll.contentInsets.bottom - scroll.contentView.bounds.maxY
    }

    var isAtEnd: Bool {
        scroll.contentView.bounds.height > 0 && below < 1
    }

    /// A one-line message with the space before it.
    private static let messageHeight: CGFloat = 60

    /// Where message `number` of the last `count` begins, from the clear view's top under the header.
    func top(ofMessage number: Int, of count: Int) -> CGFloat {
        let contentEnd = (scroll.documentView?.frame.height ?? 0) - 14
        return contentEnd - CGFloat(count - number + 1) * Self.messageHeight - scroll.contentView.bounds.minY - scroll.contentInsets.top
    }

    /// How many of the last `count` messages have their header line and first line under the clear view's bottom, over the
    /// message field.
    func unread(of count: Int) -> Int {
        let height = scroll.contentView.bounds.height - scroll.contentInsets.top - scroll.contentInsets.bottom
        return (1...count).filter { top(ofMessage: $0, of: count) + 12 + ControlRoomFeedRow.beginning > height }.count
    }
}

/// The feeds of three chats with long histories, of messages of every height, in a window off every screen, one picked after
/// another.
@MainActor
final class SwitchedFeeds {
    private let fixture = ControlRoomFixture()
    let controller: ControlRoomController
    private var window = NSWindow()

    /// The grid its window shows, with every pane empty.
    func makeGrid() -> ControlRoomGridController {
        fixture.makeGrid(for: controller)
    }

    init(status: SessionStatus = .idle) async throws {
        let start = fixture.now.addingTimeInterval(-12 * 3_600)
        for (index, (id, turns)) in [("a", 60), ("b", 90), ("c", 130)].enumerated() {
            for turn in 0..<turns {
                // Not on the same second in two chats: the words are told by their time.
                let at = start.addingTimeInterval(Double(turn) * 300 + Double(index) * 7)
                await fixture.source.scriptPrompt(String(repeating: "Do this. ", count: 1 + turn % 9), at: at)
                await fixture.source.script(Self.reply(turn + index), at: at.addingTimeInterval(200))
                writeSessionEvent(Self.event(.userPromptSubmit, id, at), to: fixture.claudeLive)
                for step in 0..<(turn % 6) {
                    var call = Self.event(.preToolUse, id, at.addingTimeInterval(Double(step + 1) * 10))
                    call.tool = "Read"
                    call.action = "Read file\(step).swift"
                    writeSessionEvent(call, to: fixture.claudeLive)
                }
                writeSessionEvent(Self.event(.stop, id, at.addingTimeInterval(200)), to: fixture.claudeLive)
            }
        }
        let now = fixture.now
        fixture.lists.claude = ["a", "b", "c"].map {
            ClaudeSession(id: $0, cwd: "/p/Workdeck", status: status, since: start, lastEventAt: now)
        }
        controller = fixture.makeController()
        controller.isOpen = true
        await controller.settle()
    }

    private static func event(_ name: HookEventName, _ id: String, _ at: Date) -> HookEvent {
        var event = HookEvent(time: at, name: name, sessionID: id)
        event.cwd = "/p/Workdeck"
        return event
    }

    /// From a line to a few screens tall.
    private static func reply(_ turn: Int) -> String {
        let text = String(repeating: "Some words of the agent. ", count: 1 + turn * 7 % 23)
        let list = (0...turn % 8).map { "- item \($0) " + String(repeating: "word ", count: turn % 13) }.joined(separator: "\n")
        let code = "```swift\n" + (0...turn % 11).map { "let value\($0) = \(turn)\n" }.joined() + "```"
        return switch turn % 7 {
        case 0: "Done."
        case 1: text
        case 2: "## Heading \(turn)\n\n\(text)\n\n\(list)"
        case 3: "\(list)\n\n\(text)"
        case 4: "\(text)\n\n\(code)"
        case 5: "| a | b |\n|---|---|\n" + (0...turn % 9).map { "| \($0) | cell |" }.joined(separator: "\n")
        default: "\(text)\n\n\(text)\n\n\(code)\n\n\(list)"
        }
    }

    func show(_ body: (SwitchedFeeds) async throws -> Void) async throws {
        defer { controller.isOpen = false }
        try await ControlRoomGridViewsTests.show(ControlRoomFeedView(controller: controller), size: CGSize(width: 440, height: 800)) { window in
            self.window = window
            await ControlRoomGridViewsTests.expectSoon { scroll != nil }
            try await body(self)
        }
    }

    /// Picks `chat` in the list, Everyone for `nil`, and gives its feed a moment.
    func pick(_ chat: String?) async {
        controller.filter.chat = chat
        for _ in 0..<5 {
            ControlRoomHosting.spin(0.02)
            await Task.yield()
        }
    }

    private var scroll: NSScrollView? { ControlRoomGridViewsTests.feedScrollView(in: window) }

    var isAtEnd: Bool {
        guard let scroll else { return false }
        return abs((scroll.documentView?.frame.height ?? 0) + scroll.contentInsets.bottom - scroll.contentView.bounds.maxY) < 1
    }

    /// How much of the height between the feed's header and the message field has anything drawn on it.
    var inkedShare: Double {
        guard let scroll, let content = window.contentView,
              let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return 0 }
        content.cacheDisplay(in: content.bounds, to: rep)
        let scale = CGFloat(rep.pixelsHigh) / content.bounds.height
        let rows = Int((scroll.contentInsets.top + 6) * scale)..<Int((content.bounds.height - scroll.contentInsets.bottom - 6) * scale)
        guard let empty = rep.colorAt(x: 4, y: rows.lowerBound) else { return 0 }
        func isInked(_ x: Int, _ y: Int) -> Bool {
            guard let color = rep.colorAt(x: x, y: y) else { return false }
            return abs(color.redComponent - empty.redComponent) + abs(color.blueComponent - empty.blueComponent) > 0.06
        }
        let sampled = stride(from: rows.lowerBound, to: rows.upperBound, by: 4)
        let inked = sampled.filter { y in stride(from: 24, to: rep.pixelsWide - 24, by: 4).contains { isInked($0, y) } }
        return Double(inked.count) / Double(Array(sampled).count)
    }
}

/// The chats Open brought forward, in order.
@MainActor
final class OpenedChats {
    var ids: [String] = []
}

/// A controller over temporary folders and fakes, as the controller's tests build it: three live chats in two
/// projects (one in Workdeck's tmux, one Codex, one waiting), an ended chat, and turns over two days.
@MainActor
final class ControlRoomFixture {
    let root = makeTemporaryDirectory()
    let lists = FakeLiveSessions()
    let source = FakeWordsSource()
    let tmux = FakeWorkdeckTmux()
    /// The accounts' usage; none is known until a test sets it.
    let usage = FakeAccountUsage()
    let calendar = Calendar.current
    /// The controller's clock.
    var now: Date

    var claudeLive: URL { root.appending(path: "sessions") }
    var codexLive: URL { root.appending(path: "sessions-codex") }

    init() {
        now = Calendar.current.date(bySettingHour: 16, minute: 20, second: 0, of: fixedNow) ?? fixedNow
    }

    /// A grid controller for `controller` over test defaults, told of the window's showing as the app's is.
    func makeGrid(
        for controller: ControlRoomController, defaults: UserDefaults = makeTestDefaults(),
        clock: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) -> ControlRoomGridController {
        let grid = ControlRoomGridController(
            controlRoom: controller, store: ControlRoomGridStore(defaults: defaults), bringForward: {}, clock: clock
        )
        controller.onOpenChange = { grid.windowOpenChanged($0) }
        return grid
    }

    /// `activate` hears which chats Open brings forward, of either agent. `tmux` replaces the fixture's fake. `terminal`
    /// is what the writer types into (none by default), `liveness` tells it the chats' processes are theirs.
    func makeController(
        activate: @escaping (String) -> Void = { _ in }, tmux: (any WorkdeckTmuxing)? = nil, terminal: (any ChatTerminal)? = nil,
        liveness: any ProcessLiveness = SystemProcessLiveness(), otherMacs: OtherMacs? = nil
    ) -> ControlRoomController {
        let lists = lists
        let usage = usage
        return ControlRoomController(
            claudeSessions: { lists.claude },
            codexSessions: { lists.codex },
            historyDirectories: [
                .claudeCode: [claudeLive, ClaudeSessionStore.archiveDirectory(for: claudeLive)],
                .codex: [codexLive, ClaudeSessionStore.archiveDirectory(for: codexLive)],
            ],
            words: source,
            tmux: tmux ?? self.tmux,
            activateClaude: activate,
            activateCodex: activate,
            clock: { self.now },
            calendar: calendar,
            sleep: { _ in },
            terminal: { terminal },
            liveness: liveness,
            usage: { usage.snapshot(of: $0 ?? "main", now: self.now) },
            limitPause: { await endlessPause() },
            otherMacs: otherMacs,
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

    /// A made-up prompt for the turn started `minutesAgo`.
    private func prompt(_ text: String, at minutesAgo: TimeInterval) async {
        await source.scriptPrompt(text, at: now.addingTimeInterval(-minutesAgo * 60))
    }

    private func tool(_ minutesAgo: TimeInterval, _ session: String, _ project: String, _ tool: String, _ action: String) -> HookEvent {
        event(.preToolUse, minutesAgo, session, project) { $0.tool = tool; $0.action = action; $0.toolUseID = "\(session)-\(minutesAgo)" }
    }

    func fill() async {
        let day: TimeInterval = 24 * 60
        var claude: [HookEvent] = []
        var codex: [HookEvent] = []

        // Workdeck · Review screen polish: Claude Code, working, in Workdeck's tmux; a turn yesterday with a question
        // answered, one today.
        claude += [event(.userPromptSubmit, day + 50, "review", "Workdeck")]
        await prompt("""
        Polish the review screen before the release:

        - split the diff so each hunk draws once
        - keep **masked** values masked in the copy
        - count lines in the footer the way the notch does
        - fold hunks longer than 40 lines
        - check it in light and dark

        Run the review tests when you are done.
        """, at: day + 50)
        claude += [tool(day + 49, "review", "Workdeck", "Read", "Read ReviewScreen.swift")]
        claude += [event(.preToolUse, day + 48, "review", "Workdeck") { $0.tool = "AskUserQuestion"; $0.action = "AskUserQuestion"; $0.toolUseID = "review-ask" }]
        claude += [event(.notification, day + 47.9, "review", "Workdeck") { $0.notificationType = "permission_prompt"; $0.action = "AskUserQuestion" }]
        claude += [event(.postToolUse, day + 47, "review", "Workdeck") { $0.toolUseID = "review-ask" }]
        await source.scriptCall(.questions([
            AskedQuestion(header: "Long hunks", question: "Where should a long hunk fold?", options: [
                AskedOption(label: "After 40 lines", detail: "As the notch's diff does; the rest behind a click."),
                AskedOption(label: "Never", detail: "Every line shows; the screen scrolls."),
            ], allowsSeveral: false),
            AskedQuestion(header: "Checks", question: "Which checks should run when it is done?", options: [
                AskedOption(label: "Review tests", detail: nil),
                AskedOption(label: "Screenshots", detail: "make screenshots, light and dark."),
            ], allowsSeveral: true),
        ]), id: "review-ask")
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
        await prompt("Move the colors into `ScreenParts`.", at: day + 20)
        claude += [tool(day + 19, "review", "Workdeck", "Read", "Read ScreenParts.swift")]
        claude += [event(.interrupt, day + 18, "review", "Workdeck")]
        claude += [event(.userPromptSubmit, 25, "review", "Workdeck")]
        await prompt("Go on, and build the app when the colors are in.", at: 25)
        claude += [tool(24, "review", "Workdeck", "Read", "Read ScreenParts.swift")]
        claude += edit(22, "review", "Workdeck", file: "ScreenParts.swift", added: 8, removed: 1)
        claude += [event(.preCompact, 12, "review", "Workdeck")]
        claude += [tool(2, "review", "Workdeck", "Bash", "Build the app")]
        await source.setTitle("Review screen polish", for: "review")

        // api-server · Add last_seen and migrate: Claude Code on the "work" account, waiting for a permission.
        claude += [event(.userPromptSubmit, 40, "migrate", "api-server") { $0.instance = "work" }]
        await prompt("Add `last_seen_at` to users, write the migration and run it on staging.", at: 40)
        claude += edit(36, "migrate", "api-server", file: "user.ts", added: 12, removed: 3)
        claude += edit(33, "migrate", "api-server", file: "0042_add_last_seen.sql", added: 20, removed: 0, tool: "Write")
        claude += [tool(3.05, "migrate", "api-server", "Bash", "Run npm run migrate")]
        claude += [event(.notification, 3, "migrate", "api-server") { $0.notificationType = "permission_prompt"; $0.action = "Bash · Run npm run migrate" }]
        await source.scriptCall(.command("""
        npm run migrate -- --env=staging && \\
          psql "$STAGING_DATABASE_URL" -c "select count(*) from users where last_seen_at is null"
        """), id: "migrate-3.05")
        await source.script("The model and the migration are ready. May I run `npm run migrate` now?", at: now.addingTimeInterval(-3 * 60))
        await source.setTitle("Add last_seen and migrate", for: "migrate")

        // Workdeck, Codex, no title: idle after a finished turn.
        codex += [event(.userPromptSubmit, 130, "cx1", "Workdeck")]
        await prompt("The notch flashes twice when both agents alert at once. Fix it.", at: 130)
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

    /// A third repository for a look at the list: website · Hero variants for the launch, Claude Code, waiting on a
    /// question since 8 minutes ago. After `fill()`.
    func addWebsite() async {
        var events = [event(.userPromptSubmit, 15, "hero", "website")]
        await prompt("Make two hero variants for the launch and ask me which one to keep.", at: 15)
        events += edit(12, "hero", "website", file: "hero.tsx", added: 24, removed: 9)
        events += [event(.preToolUse, 8.1, "hero", "website") { $0.tool = "AskUserQuestion"; $0.action = "AskUserQuestion"; $0.toolUseID = "hero-ask" }]
        events += [event(.notification, 8, "hero", "website") { $0.notificationType = "permission_prompt"; $0.action = "AskUserQuestion" }]
        await source.scriptCall(.questions([
            AskedQuestion(header: "Hero", question: "Keep hero variant A (big headline) or B (product shot)?", options: [
                AskedOption(label: "A", detail: "The big headline."),
                AskedOption(label: "B", detail: "The product shot."),
            ], allowsSeveral: false),
        ]), id: "hero-ask")
        await source.setTitle("Hero variants for the launch", for: "hero")
        for event in events {
            writeSessionEvent(event, to: claudeLive)
        }
        lists.claude.append(session("hero", project: "website", status: .waiting, minutesAgo: 8))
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
    /// The pane picker's search field in any window, while a picker shows.
    static func pickerField() -> ControlRoomPickerSearchField.Field? {
        NSApp.windows.lazy.compactMap(\.contentView).compactMap { ControlRoomGridViewsTests.views(ControlRoomPickerSearchField.Field.self, in: $0).first }.first
    }

    nonisolated static var renderFolder: URL? {
        guard let path = ProcessInfo.processInfo.environment["WORKDECK_CONTROL_ROOM_RENDER"], !path.isEmpty else { return nil }
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    /// The height `view` lays out to, without drawing it.
    static func height(of view: some View) -> CGFloat {
        size(of: view).height
    }

    /// The size `view` lays out to on its own, without drawing it.
    static func size(of view: some View) -> CGSize {
        NSHostingView(rootView: view).fittingSize
    }

    /// Where the view's first text starts at `width`, by layout: SwiftUI places the guide List separators follow
    /// (`listRowSeparatorLeading`) at a row's first text, and a layout reads it without drawing.
    static func textLeading(of view: some View, width: CGFloat) -> CGFloat {
        let probe = TextLeadingProbe()
        _ = NSHostingView(rootView: TextLeadingLayout(probe: probe) { view.frame(width: width) }).fittingSize
        return probe.leading
    }

    /// Written by the layout and read by the test, both on the main thread during one synchronous layout.
    private final class TextLeadingProbe: @unchecked Sendable {
        var leading: CGFloat = .nan
    }

    /// Lays out its one view as it is and notes where that view's first text starts.
    private struct TextLeadingLayout: Layout {
        let probe: TextLeadingProbe

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            guard let view = subviews.first else { return .zero }
            let dimensions = view.dimensions(in: proposal)
            probe.leading = dimensions[.listRowSeparatorLeading]
            return CGSize(width: dimensions.width, height: dimensions.height)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, proposal: proposal)
        }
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
            drawTerminalBackgrounds(of: frameView, into: rep)
            drawRailRow(of: frameView, into: rep)
        }
        return rep
    }

    /// The height `view` takes at `width` in a window: once `isDone` holds, or after `timeout` (its own measures run
    /// after layout, so a single wait may be too short).
    static func fittingHeight(
        _ view: some View, width: CGFloat = 300, timeout: Duration = .seconds(5), until isDone: (CGFloat) -> Bool = { _ in true }
    ) async -> CGFloat {
        let host = NSHostingView(rootView: view.frame(width: width).environment(\.controlRoomPaneTmux, .testEnding))
        let window = OffscreenWindow(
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

    /// A key on the list's keyboard.
    enum Key {
        case up, down, `return`

        fileprivate var event: (code: UInt16, character: String) {
            switch self {
            case .up: (126, String(UnicodeScalar(NSUpArrowFunctionKey)!))
            case .down: (125, String(UnicodeScalar(NSDownArrowFunctionKey)!))
            case .return: (36, "\r")
            }
        }
    }

    /// Shows `view` in a window that takes the keyboard (as the frontmost window does) and runs `body`, whose `press`
    /// sends a key to whatever has the keyboard and lets the view update.
    static func typing(
        into view: some View, size: CGSize, _ body: (_ press: (Key) async -> Void) async throws -> Void
    ) async throws {
        let host = NSHostingView(rootView: view.transaction { $0.disablesAnimations = true }.environment(\.controlRoomPaneTmux, .testEnding))
        let window = KeyboardWindow(
            contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size), styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        window.makeKey()
        defer {
            window.close()
            window.contentView = nil
        }
        // The view takes the keyboard once a view of its own is the first responder.
        let focused = await poll { (window.firstResponder as? NSView)?.isDescendant(of: host) == true }
        #expect(focused, "the view did not take the keyboard within 5 s")
        try await body { key in
            let (code, character) = key.event
            for kind in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(
                    with: kind, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: character, charactersIgnoringModifiers: character,
                    isARepeat: false, keyCode: code
                ) else { continue }
                window.sendEvent(event)
            }
            await pause(.milliseconds(50))
        }
    }

    /// A window that reports itself key, so the view's focus is live in a test host that is never the active app.
    private final class KeyboardWindow: OffscreenWindow {
        override var canBecomeKey: Bool {
            true
        }

        override var isKeyWindow: Bool {
            true
        }
    }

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

    /// A pane's terminal paints its background as its layer's color, which `cacheDisplay` leaves out: painted behind
    /// what was drawn there, so the text and whatever lies over the terminal stay on top.
    private static func drawTerminalBackgrounds(of frameView: NSView, into rep: NSBitmapImageRep) {
        func terminals(_ view: NSView) -> [ControlRoomTerminal] {
            (view as? ControlRoomTerminal).map { [$0] } ?? view.subviews.flatMap(terminals)
        }
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        for terminal in terminals(frameView) {
            guard let color = terminal.layer?.backgroundColor.flatMap(NSColor.init(cgColor:)) else { continue }
            var rect = frameView.convert(terminal.bounds, from: terminal)
            if frameView.isFlipped {
                rect.origin.y = frameView.bounds.height - rect.maxY
            }
            color.setFill()
            rect.fill(using: .destinationOver)
        }
    }

    /// With the rail's row under the pointer: the panes' terminals and the rail, which macOS 27 leaves out of the window's
    /// picture, then the row over them.
    private static func drawRailRow(of frameView: NSView, into rep: NSBitmapImageRep) {
        typealias Views = ControlRoomGridViewsTests
        guard let row = Views.views(ControlRoomRailCardView.self, in: frameView).first, let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        // Off every screen a terminal draws no text: its buffer's, in its font.
        for terminal in Views.views(ControlRoomTerminal.self, in: frameView) {
            let line = NSMutableParagraphStyle()
            line.minimumLineHeight = ControlRoomTerminal.lineHeight
            line.lineBreakMode = .byClipping
            var rect = frameView.convert(terminal.bounds, from: terminal)
            if frameView.isFlipped {
                rect.origin.y = frameView.bounds.height - rect.maxY
            }
            (Views.screen(of: terminal) as NSString).draw(in: rect, withAttributes: [
                .font: ControlRoomTerminal.paneFont, .foregroundColor: Views.textColor(of: terminal), .paragraphStyle: line,
            ])
        }
        let table = Views.views(NSTableView.self, in: frameView).first
        // Its own look is for the glass behind it.
        table?.appearance = frameView.window?.appearance
        spin(0.1)
        for view in (table.map { Views.views(NSTableRowView.self, in: $0) } ?? []) + [row] {
            guard let drawn = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: drawn)
            var rect = frameView.convert(view.bounds, from: view)
            if frameView.isFlipped {
                rect.origin.y = frameView.bounds.height - rect.maxY
            }
            drawn.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    private static func open(_ view: some View, size: CGSize, dark: Bool) -> (window: NSWindow, host: NSView) {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        let host = NSHostingView(rootView: view
            .environment(\.colorScheme, dark ? .dark : .light)
            .transaction { $0.disablesAnimations = true }
            // A pane whose view sets no client of its own runs one that ends at once: no test reaches the `workdeck` server.
            .environment(\.controlRoomPaneTmux, .testEnding))
        host.sceneBridgingOptions = [.toolbars, .title]
        host.appearance = appearance
        host.sizingOptions = []
        let window = OffscreenWindow(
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

    /// Lets layout, `onAppear` and the controller's tasks run until `condition` holds, at most `timeout` of the test's own
    /// time (`OwnTime`); whether it held.
    @discardableResult
    static func poll(timeout: Duration = .seconds(5), until condition: () -> Bool) async -> Bool {
        var time = OwnTime(timeout)
        while !condition() {
            guard time.isLeft() else { return false }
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

    /// Lets AppKit lay out and draw; tasks that left the main actor come back only while `settle` waits. No other test runs
    /// meanwhile.
    static func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

}

/// A view drawn offscreen by SwiftUI's renderer at twice its size and read back as sRGB pixels, for checks of where a
/// color sits. Points are the view's own.
@MainActor
struct ControlRoomPixels {
    static let scale: CGFloat = 2

    /// The view's size in points.
    let size: CGSize
    private let pixelWidth: Int
    private let pixelHeight: Int
    private let bytes: [UInt8]
    private let dark: Bool

    init?(_ view: some View, width: CGFloat, dark: Bool = false) {
        let renderer = ImageRenderer(content: view.frame(width: width).environment(\.colorScheme, dark ? .dark : .light))
        renderer.scale = Self.scale
        guard let image = renderer.cgImage else { return nil }
        self.init(image, dark: dark)
    }

    /// Reads back `image`, drawn at `scale`: a view with a scroll view in it, which SwiftUI's renderer leaves out, is
    /// drawn in a window instead.
    init?(_ image: CGImage, dark: Bool) {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let pixelWidth = image.width
        let pixelHeight = image.height
        var bytes = [UInt8](repeating: 0, count: pixelWidth * pixelHeight * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8, bytesPerRow: pixelWidth * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
            return true
        }
        guard drawn else { return nil }
        self.bytes = bytes
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.dark = dark
        size = CGSize(width: CGFloat(pixelWidth) / Self.scale, height: CGFloat(pixelHeight) / Self.scale)
    }

    /// The pixel under `point`, unpremultiplied; clear outside the view.
    func color(at point: CGPoint) -> (red: Double, green: Double, blue: Double, alpha: Double) {
        let x = Int(point.x * Self.scale)
        let y = Int(point.y * Self.scale)
        guard x >= 0, y >= 0, x < pixelWidth, y < pixelHeight else { return (0, 0, 0, 0) }
        let index = (y * pixelWidth + x) * 4
        let alpha = Double(bytes[index + 3]) / 255
        guard alpha > 0 else { return (0, 0, 0, 0) }
        return (Double(bytes[index]) / 255 / alpha, Double(bytes[index + 1]) / 255 / alpha, Double(bytes[index + 2]) / 255 / alpha, alpha)
    }

    func alpha(at point: CGPoint) -> Double {
        color(at: point).alpha
    }

    /// Whether the pixel under `point` is `color` as the view's appearance resolves it, opaque.
    func matches(_ color: Color, at point: CGPoint, tolerance: Double = 0.06) -> Bool {
        let expected = Self.components(color, dark: dark)
        let found = self.color(at: point)
        return found.alpha > 0.9
            && abs(found.red - expected.red) <= tolerance
            && abs(found.green - expected.green) <= tolerance
            && abs(found.blue - expected.blue) <= tolerance
    }

    /// Whether `color` is drawn anywhere in the columns `xs`.
    func contains(_ color: Color, inX xs: ClosedRange<CGFloat>) -> Bool {
        columns(xs).contains { x in
            stride(from: 0, to: size.height, by: 0.5).contains { matches(color, at: CGPoint(x: x, y: $0)) }
        }
    }

    /// Whether anything is drawn in the columns `xs`: text, a shape.
    func hasInk(inX xs: ClosedRange<CGFloat>) -> Bool {
        columns(xs).contains { x in
            stride(from: 0, to: size.height, by: 0.5).contains { alpha(at: CGPoint(x: x, y: $0)) > 0.2 }
        }
    }

    private func columns(_ xs: ClosedRange<CGFloat>) -> [CGFloat] {
        Array(stride(from: xs.lowerBound, through: xs.upperBound, by: 0.5))
    }

    /// `color` in sRGB as an appearance resolves it.
    private static func components(_ color: Color, dark: Bool) -> (red: Double, green: Double, blue: Double) {
        var environment = EnvironmentValues()
        environment.colorScheme = dark ? .dark : .light
        let resolved = color.resolve(in: environment).cgColor
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = resolved.converted(to: space, intent: .defaultIntent, options: nil),
              let parts = converted.components, parts.count >= 3
        else { return (-1, -1, -1) }
        return (Double(parts[0]), Double(parts[1]), Double(parts[2]))
    }
}
