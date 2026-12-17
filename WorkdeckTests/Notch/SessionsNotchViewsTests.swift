import Foundation
import AppKit
import SwiftUI
import Vision
import Testing
@testable import Workdeck

@MainActor
struct SessionsNotchViewsTests {
    @Test func anAgentIconShowsTheStatusByItsStrength() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        #expect(SessionsList.leadingOpacity(.idle, at: start, isAgentMark: true) == 0.4)
        #expect(SessionsList.leadingOpacity(.waiting, at: start, isAgentMark: true) == 1)
        #expect(SessionsList.leadingOpacity(.working, at: start, isAgentMark: true) == SessionsList.leadingOpacity(.working, at: start, isAgentMark: false))
        // The dot keeps today's behavior: idle full, waiting pulsing.
        #expect(SessionsList.leadingOpacity(.idle, at: start, isAgentMark: false) == 1)
        #expect(SessionsList.leadingOpacity(.waiting, at: start, isAgentMark: false) == TerminalPulse.opacity(at: start, period: 2, minimum: 0.25))
    }

    @Test func aFlashingIconGlowsAtFullStrength() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        // A finished session is idle; its green glow is drawn from the icon, so the icon stays full while it flashes.
        #expect(SessionsList.leadingOpacity(.idle, at: start, isAgentMark: true, isFlashing: true) == 1)
        #expect(SessionsList.leadingOpacity(.idle, at: start, isAgentMark: true, isFlashing: false) == 0.4)
    }

    private func row(title: String?) -> SessionRow {
        SessionRow(id: "a", projectName: "orbit-app", status: .working, since: Date(timeIntervalSinceReferenceDate: 0), agents: [], hiddenAgentCount: 0, title: title)
    }

    @Test func aChatWithoutATitleSaysNewChatDimAndRegular() {
        let none = SessionsList.name(row(title: nil))
        #expect(none.text == "new chat")
        #expect(none.isDim)
        #expect(none.weight == .regular)
        let titled = SessionsList.name(row(title: "Fix flash"))
        #expect(titled.text == "Fix flash")
        #expect(!titled.isDim)
        #expect(titled.weight == .semibold)
    }

    @Test func theActionMinimumIsTenCharactersOfTheFont() {
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let advance = ("0" as NSString).size(withAttributes: [.font: font]).width
        #expect(abs(SessionsList.actionMinimumWidth - 10 * advance) < 0.5)
    }

    @Test func theTitleMinimumIsFourteenCharactersOfTheFont() {
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
        let advance = ("0" as NSString).size(withAttributes: [.font: font]).width
        // And a point, so rounding never drops the last one.
        #expect(abs(SessionsList.titleMinimumWidth - (14 * advance + 1)) < 0.5)
    }

    @Test func aRowsHelpNamesItsTitle() {
        #expect(SessionsList.helpText(row(title: "Fix flash")) == "Open Fix flash")
        #expect(SessionsList.helpText(row(title: nil)) == "Open orbit-app")
    }

    @Test func aGroupHasItsProjectLineAndItsChats() {
        var second = row(title: "Other")
        second.id = "b"
        let state = SessionsViewState(rows: [row(title: "Fix flash"), second], totalCount: 2)
        let header = SessionsList.groupHeader(state.groups[0])
        #expect(header.title == "orbit-app")
        #expect(header.count == "2")
    }

    @Test func theExpandedNotchDrawsProjectLinesAndNoSessionsHeader() async throws {
        var other = row(title: "Add last_seen")
        other.id = "b"
        other.projectName = "api-server"
        let model = LimitsNotchModel()
        model.state.sessions = SessionsViewState(rows: [row(title: "Fix flash"), other], totalCount: 2)
        model.tab = .sessions
        let lines = try await recognizedText(LimitsExpandedView(model: model), width: 300)
        #expect(lines.contains { $0.contains("orbit-app") }, "\(lines)")
        #expect(lines.contains { $0.contains("api-server") }, "\(lines)")
        // The old header was `─ sessions ───── 2 ─`: the word with a rule or its count beside it, in whatever case OCR
        // returns. The tab bar's "Sessions" stands alone.
        let rules: Set<Character> = ["─", "—", "–", "-", "_"]
        let header = lines.filter { line in
            let word = line.filter { !rules.contains($0) && !$0.isWhitespace && !$0.isNumber }.lowercased()
            return word == "sessions" && line.contains { rules.contains($0) || $0.isNumber }
        }
        #expect(header.isEmpty, "\(lines)")
    }

    @Test func aLongTitleIsCutBeforeTheStateAndTheTime() async throws {
        // The right end of an idle row (the state word, then the time) looks the same under a very long title as under
        // a short one: nothing of it is cut.
        let long = String(repeating: "Planet orbits drift ", count: 6)
        var idle = row(title: "Fix")
        idle.status = .idle
        let short = try await pixels(list(idle))
        idle.title = long
        let cut = try await pixels(list(idle))
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let natural = ("idle" as NSString).size(withAttributes: [.font: font]).width
        let region = Int(((natural + 6 + 44) * short.scale).rounded(.up))
        #expect(short.height == cut.height)
        #expect(short.crop(rightmost: region) == cut.crop(rightmost: region))
        #expect(short.crop(rightmost: region).contains { $0 != 0 })
    }

    @Test func aLongActionKeepsItsMinimumWidthNextToALongTitle() async throws {
        var working = row(title: String(repeating: "Planet orbits drift ", count: 6))
        working.action = "Editing SomeVeryLongFileName.swift"
        let image = try await pixels(list(working))
        // The title is white, the action green: the action's minimum width, left of the time, holds green and no
        // title.
        let timeWidth = Int((44 * image.scale).rounded(.up))
        let region = Int((SessionsList.actionMinimumWidth * image.scale).rounded(.up))
        let columns = image.columns(from: image.width - timeWidth - region, to: image.width - timeWidth)
        let green = columns.filter { $0.green }.count
        #expect(green >= region / 2, "green columns \(green) of \(region)")
        #expect(!columns.contains { $0.white }, "the title reaches into the action's minimum width")
    }

    @Test func anAlertsLongTitleIsCutAndTheRestShowsWhole() async throws {
        // The rest (here a long account name, which a person may choose) is never cut, whatever the title's length.
        let long = String(repeating: "Planet orbits drift ", count: 8)
        for title in ["Fix flash", long] {
            let model = LimitsNotchModel()
            model.alerts = [.sessionNeedsYou(project: "api-server", sessionID: "s", title: title, account: "personal-workspace")]
            let lines = try await recognizedText(LimitsExpandedView(model: model), width: 300)
            #expect(lines.contains { $0.contains("api-server needs you") }, "\(lines)")
            #expect(lines.contains { $0.contains("space") && !$0.hasSuffix("...") && !$0.hasSuffix("…") }, "\(title.count) characters: \(lines)")
        }
    }

    // MARK: Nothing past the row's right edge (spec §7)

    /// A row's share-out with made-up widths: a 7 pt mark, an action of 150 with its 68 minimum and 40 of counts, `working`
    /// 48, a time of 20, a title of 200 keeping 95.
    private func fit(
        _ available: CGFloat, title: CGFloat = 200, titleMinimum: CGFloat = 95, account: CGFloat = 50, action: CGFloat = 150,
        counts: CGFloat = 40, state: CGFloat = 48, time: CGFloat = 20, restingTime: CGFloat? = nil
    ) -> SessionRowFit {
        SessionRowLayout.fit(
            available: available, mark: 7, title: title, titleMinimum: titleMinimum, account: account, action: action,
            counts: counts, actionMinimum: 68, state: state, time: time, restingTime: restingTime ?? time
        )
    }

    @Test func everyPartShowsWholeWhenThereIsRoom() {
        #expect(fit(1000) == SessionRowFit(title: 200, account: 50, action: 150, showsAction: true, timeSlot: 44))
    }

    @Test func anActionThatDoesNotFitBesideTheTitlesMinimumGivesWayToTheStateWord() {
        // 7 + 6 + 95 + 6 + 50 (the names), 6, 68 + 6 + 40 + 6 + 20 (the action, its counts, the time): 310.
        #expect(fit(310).showsAction)
        // Short of it, `working` takes the action's place; the title keeps its minimum and gets what is left after the
        // time's column and the gap, the account stays whole.
        #expect(fit(300) == SessionRowFit(title: 121, account: 50, action: 0, showsAction: false, timeSlot: 44))
        // A short title leaves the action room: its minimum, then what is left.
        #expect(fit(300, title: 20) == SessionRowFit(title: 20, account: 50, action: 103, showsAction: true, timeSlot: 44))
    }

    @Test func aHoverNeverSwapsTheActionForTheStateWord() {
        // `↗ open` (41) in place of the time (20): decided with the resting time, the action stays; the title gives
        // what the hint takes.
        let hovered = fit(310, time: 41, restingTime: 20)
        #expect(hovered.showsAction)
        #expect(hovered.title == 74)
        #expect(hovered.account == 50)
        #expect(!fit(310, time: 41).showsAction)
    }

    @Test func shortOfRoomTheTitleGoesBelowItsMinimumBeforeTheAccountIsCut() {
        // `waiting for you` (102) with no time: the account stays whole, the title takes the rest.
        #expect(fit(268, account: 54, action: 0, counts: 0, state: 102, time: 0) == SessionRowFit(title: 87, account: 54, action: 0, showsAction: false, timeSlot: 0))
        // A 20-character account: the title gives way first, the account is cut only when the title is gone.
        #expect(fit(268, account: 136, action: 0, counts: 0).title == 33)
        #expect(fit(268, account: 136, action: 0, counts: 0).account == 136)
        let longest = fit(268, account: 200, action: 0, counts: 0)
        #expect(longest.title == 0)
        #expect(longest.account == 175)
    }

    @Test func newChatKeepsNothingAndIsCutFirst() {
        // `new chat` (54) has no minimum: the action stays, and `new chat` takes what is left after the time's column
        // and the gap.
        #expect(fit(268, title: 54, titleMinimum: 0) == SessionRowFit(title: 23, account: 50, action: 68, showsAction: true, timeSlot: 44))
        // Under 20 pt it is not shown.
        #expect(fit(250, title: 54, titleMinimum: 0).title == 0)
    }

    @Test func theTimesColumnGivesWayBeforeTheTitlesRest() {
        // No action: room for the title's minimum, the account and `working`, and 4 pt more, which the time's column
        // takes before the title.
        let tight = fit(248, action: 0, counts: 0)
        #expect(tight.title == 95)
        #expect(tight.timeSlot == 24)
    }

    private func working(title: String, account: String?, action: String, lines: LineCounts?) -> SessionRow {
        var row = row(title: title)
        row.account = account
        row.action = action
        row.actionLines = lines
        return row
    }

    /// The rows the final review measured past the notch's edge.
    private var crowdedRows: [(name: String, row: SessionRow)] {
        let long = String(repeating: "Planet orbits drift ", count: 6)
        return [
            ("mid-length title, account, edit with counts",
             working(title: "Add last_seen to users", account: "personal", action: "Edit MoonPhaseTests.swift", lines: LineCounts(added: 6, removed: 6))),
            ("long title, account, long Bash action",
             working(title: long, account: "personal", action: "Bash xcodebuild -scheme Workdeck -destination 'platform=macOS' test", lines: nil)),
            ("long title, account, long edit with large counts",
             working(title: long, account: "personal", action: "Edit SessionsNotchViewsTests.swift", lines: LineCounts(added: 120, removed: 45))),
            ("no account, long action, large counts",
             working(title: long, account: nil, action: "Edit SessionsNotchViewsTests.swift", lines: LineCounts(added: 120, removed: 45))),
            ("short title, account, read",
             working(title: "Fix moon phase tests", account: "personal", action: "Read MoonPhase.swift", lines: nil)),
        ]
    }

    /// Each row drawn once: nothing past its right edge, the time drawn at it, the account whole and the title at least
    /// 14 characters.
    @Test(arguments: [false, true])
    func aCrowdedRowKeepsItsAccountAndTitleInsideItsRightEdge(agentMarks: Bool) async throws {
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let natural = ("personal" as NSString).size(withAttributes: [.font: font]).width
        let advance = ("0" as NSString).size(withAttributes: [.font: font]).width
        for (name, row) in crowdedRows {
            let ink = try await ink(list(row, agentMarks: agentMarks))
            #expect(ink.right <= 268.5, "\(name): ink reaches \(ink.right) pt of 268")
            // The time is drawn at the right edge.
            #expect(ink.right > 260, "\(name): ink ends at \(ink.right) pt")
            if row.account != nil {
                // "per…" would span about half of it.
                #expect(ink.purple >= natural - advance, "\(name): the account spans \(ink.purple) pt of \(natural)")
            }
            // 13 letters and the ellipsis, less the first and last glyphs' side bearings.
            #expect(ink.white >= 13.5 * advance, "\(name): the title spans \(ink.white) pt")
        }
    }

    @Test(arguments: [false, true])
    func anActionThatDoesNotFitBesideATitleGivesWayToWorking(agentMarks: Bool) async throws {
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let advance = ("0" as NSString).size(withAttributes: [.font: font]).width
        let working = ("working" as NSString).size(withAttributes: [.font: font]).width
        let edit = { (title: String) in
            self.working(title: title, account: "personal", action: "Edit MoonPhaseTests.swift", lines: LineCounts(added: 18, removed: 4))
        }
        // A long title: at least 14 of its characters (13 letters and the ellipsis; no space where it is cut, which
        // truncation would drop), then `working` in green, without the counts.
        let long = try await ink(list(edit("Fix MoonPhaseTests after the calendar change"), agentMarks: agentMarks))
        #expect(long.white >= 13.5 * advance, "the title spans \(long.white) pt")
        #expect(long.green <= working + 1 && long.green >= working - advance, "green spans \(long.green) pt, `working` \(working)")
        #expect(!long.red, "the line counts show")
        #expect(long.right <= 268.5)
        // A short title leaves the action its room: at least its 10 characters and the counts.
        let short = try await ink(list(edit("Moon"), agentMarks: agentMarks))
        #expect(short.green >= SessionsList.actionMinimumWidth, "green spans \(short.green) pt")
        #expect(short.red, "no line counts")
        #expect(short.right <= 268.5)
    }

    @Test func aLongProjectNameIsCutAndItsCountKeepsItsPlace() async throws {
        var short = row(title: "Fix")
        short.status = .idle
        var long = short
        long.projectName = "a-very-long-project-folder-name-for-the-notch"
        #expect(long.projectName.count == 45)
        let ink = try await ink(list(long))
        #expect(ink.right <= 268.5, "ink reaches \(ink.right) pt of 268")
        // The right end (the count, its rules and the least of the long rule a cut name leaves; under it the row's
        // time) is drawn the same as under a short name.
        let shortPixels = try await pixels(list(short))
        let longPixels = try await pixels(list(long))
        let font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        let countAndRules = ("1─" as NSString).size(withAttributes: [.font: font]).width + 2 * 4 + TerminalHeader.minimumRule
        let region = Int((countAndRules * shortPixels.scale).rounded(.down))
        #expect(shortPixels.height == longPixels.height)
        #expect(shortPixels.crop(rightmost: region) == longPixels.crop(rightmost: region))
    }

    /// `row` alone in the list, in the notch's font and color as the expanded notch draws it.
    private func list(_ row: SessionRow, agentMarks: Bool = false) -> some View {
        var state = SessionsViewState(rows: [row], totalCount: 1, now: row.since.addingTimeInterval(300))
        state.showsAgentMarks = agentMarks
        return SessionsList(state: state, onActivate: { _ in })
            .font(Terminal.font())
            .foregroundStyle(Terminal.text)
    }

    /// Where `view`, laid out `row` points wide on a wider canvas, draws, in points: its rightmost ink (past `row` it
    /// overflows), and how wide its purple (the account tag), its white (the title) and its green past the mark (the
    /// state word or the action with its added lines) span, and whether any red past the mark (removed lines) shows.
    private struct Ink {
        var right: CGFloat
        var purple: CGFloat
        var white: CGFloat
        var green: CGFloat
        var red: Bool
    }

    private func ink(_ view: some View, row: CGFloat = 268) async throws -> Ink {
        let canvas: CGFloat = 420
        let image = try await pixels(view.frame(width: row, alignment: .leading).frame(width: canvas, alignment: .leading), points: canvas)
        let markEnd = Int((20 * image.scale).rounded())
        var right = 0
        var purple: [Int] = [], white: [Int] = [], green: [Int] = []
        var red = false
        for x in 0..<image.width {
            for y in 0..<image.height {
                let i = (y * image.width + x) * 4
                let (r, g, b) = (Int(image.data[i]), Int(image.data[i + 1]), Int(image.data[i + 2]))
                if max(r, g, b) > 30 { right = x + 1 }
                if r > 120, b > 170, g < 130 { purple.append(x) }
                if r > 200, g > 200, b > 200 { white.append(x) }
                if g > 150, r < 120, b < 140, x > markEnd { green.append(x) }
                if r > 180, g < 110, b < 110, x > markEnd { red = true }
            }
        }
        func span(_ columns: [Int]) -> CGFloat {
            guard let low = columns.min(), let high = columns.max() else { return 0 }
            return CGFloat(high - low + 1) / image.scale
        }
        return Ink(right: CGFloat(right) / image.scale, purple: span(purple), white: span(white), green: span(green), red: red)
    }

    private struct Pixels {
        var width: Int
        var height: Int
        var data: [UInt8]
        /// Pixels per point, from the image itself: the window far off every screen may take any backing scale.
        var scale: CGFloat

        func crop(rightmost columns: Int) -> [UInt8] {
            var out: [UInt8] = []
            for y in 0..<height {
                let start = (y * width + width - columns) * 4
                out += data[start..<(start + columns * 4)]
            }
            return out
        }

        /// Per column in `from..<to`: whether any pixel is clearly green, or clearly white.
        func columns(from: Int, to: Int) -> [(green: Bool, white: Bool)] {
            (from..<to).map { x in
                var green = false, white = false
                for y in 0..<height {
                    let i = (y * width + x) * 4
                    let (r, g, b) = (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
                    if g > 150, r < 120, b < 140 { green = true }
                    if r > 200, g > 200, b > 200 { white = true }
                }
                return (green, white)
            }
        }
    }

    /// `view` drawn at `width` pt in a window far off every screen, at the window's scale.
    ///
    /// Between drawings it waits rather than turning the main run loop from inside the test: a run loop turned there
    /// does not run the main queue, so every other suite's main-actor work would wait for the whole render.
    private func render(_ view: some View, width: CGFloat) async throws -> CGImage {
        let host = NSHostingView(rootView: view
            .frame(width: width)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
            .transaction { $0.disablesAnimations = true })
        host.appearance = NSAppearance(named: .darkAqua)
        let size = CGSize(width: width, height: host.fittingSize.height)
        host.sizingOptions = []
        let window = OffscreenWindow(contentRect: NSRect(origin: CGPoint(x: -20000, y: -20000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        // Draw until two drawings 50 ms apart are the same (the view's first drawings may still be settling), at most 20
        // times: an alert's badge glows for seconds, and then its last drawing is taken.
        func draw() throws -> NSBitmapImageRep {
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            return rep
        }
        var last = try draw()
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(50))
            let next = try draw()
            if next.tiffRepresentation == last.tiffRepresentation { last = next; break }
            last = next
        }
        return try #require(last.cgImage)
    }

    private func pixels(_ view: some View, points: CGFloat = 268) async throws -> Pixels {
        let image = try await render(view, width: points)
        let width = image.width, height = image.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return Pixels(width: width, height: height, data: data, scale: CGFloat(width) / points)
    }

    /// The lines of text found in `view`'s rendering, read off the main actor.
    private func recognizedText(_ view: some View, width: CGFloat) async throws -> [String] {
        let image = try await render(view, width: width)
        return try await Task.detached {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: image).perform([request])
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        }.value
    }
}
