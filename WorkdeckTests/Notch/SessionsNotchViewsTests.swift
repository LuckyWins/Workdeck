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

    @Test func theExpandedNotchDrawsProjectLinesAndNoSessionsHeader() throws {
        var other = row(title: "Add last_seen")
        other.id = "b"
        other.projectName = "api-server"
        let model = LimitsNotchModel()
        model.state.sessions = SessionsViewState(rows: [row(title: "Fix flash"), other], totalCount: 2)
        model.tab = .sessions
        let lines = try recognizedText(LimitsExpandedView(model: model), width: 300)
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

    @Test func aLongTitleIsCutBeforeTheStateAndTheTime() throws {
        // The right end of an idle row (the state word, then the time) looks the same under a very long title as under
        // a short one: nothing of it is cut.
        let long = String(repeating: "Planet orbits drift ", count: 6)
        var idle = row(title: "Fix")
        idle.status = .idle
        let short = try pixels(list(idle))
        idle.title = long
        let cut = try pixels(list(idle))
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let natural = ("idle" as NSString).size(withAttributes: [.font: font]).width
        let region = Int(((natural + 6 + 44) * short.scale).rounded(.up))
        #expect(short.height == cut.height)
        #expect(short.crop(rightmost: region) == cut.crop(rightmost: region))
        #expect(short.crop(rightmost: region).contains { $0 != 0 })
    }

    @Test func aLongActionKeepsItsMinimumWidthNextToALongTitle() throws {
        var working = row(title: String(repeating: "Planet orbits drift ", count: 6))
        working.action = "Editing SomeVeryLongFileName.swift"
        let image = try pixels(list(working))
        // The title is white, the action green: the action's minimum width, left of the time, holds green and no
        // title.
        let timeWidth = Int((44 * image.scale).rounded(.up))
        let region = Int((SessionsList.actionMinimumWidth * image.scale).rounded(.up))
        let columns = image.columns(from: image.width - timeWidth - region, to: image.width - timeWidth)
        let green = columns.filter { $0.green }.count
        #expect(green >= region / 2, "green columns \(green) of \(region)")
        #expect(!columns.contains { $0.white }, "the title reaches into the action's minimum width")
    }

    @Test func anAlertsLongTitleIsCutAndTheRestShowsWhole() throws {
        // The rest (here a long account name, which a person may choose) is never cut, whatever the title's length.
        let long = String(repeating: "Planet orbits drift ", count: 8)
        for title in ["Fix flash", long] {
            let model = LimitsNotchModel()
            model.alerts = [.sessionNeedsYou(project: "api-server", sessionID: "s", title: title, account: "personal-workspace")]
            let lines = try recognizedText(LimitsExpandedView(model: model), width: 300)
            #expect(lines.contains { $0.contains("api-server needs you") }, "\(lines)")
            #expect(lines.contains { $0.contains("space") && !$0.hasSuffix("...") && !$0.hasSuffix("…") }, "\(title.count) characters: \(lines)")
        }
    }

    // MARK: Nothing past the row's right edge (spec §7)

    @Test func theTitleIsCutFirstThenTheAccountThenNothingElse() {
        let fit = { (available: CGFloat) in
            SessionRowLayout.widths(available: available, fixed: 100, title: 120, account: 50, action: 130, actionMinimum: 66)
        }
        // Room for everything.
        #expect(fit(1000) == SessionRowWidths(title: 120, account: 50, action: 130))
        // The rest of the action goes first, then the title is cut; the account stays whole.
        #expect(fit(100 + 66 + 50 + 6 + 120) == SessionRowWidths(title: 120, account: 50, action: 66))
        #expect(fit(100 + 66 + 50 + 6 + 60) == SessionRowWidths(title: 60, account: 50, action: 66))
        // A title too cut to say anything is hidden; then the account is cut.
        #expect(fit(100 + 66 + 50 + 6 + 10) == SessionRowWidths(title: 0, account: 50, action: 66 + 16))
        #expect(fit(100 + 66 + 30) == SessionRowWidths(title: 0, account: 30, action: 66))
        #expect(fit(100 + 66 + 10) == SessionRowWidths(title: 0, account: 0, action: 66 + 10))
        // The action keeps its minimum whatever the room; a shorter action keeps all of it.
        #expect(fit(50).action == 66)
        #expect(SessionRowLayout.widths(available: 200, fixed: 100, title: 120, account: 0, action: 40, actionMinimum: 66)
            == SessionRowWidths(title: 60, account: 0, action: 40))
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

    @Test(arguments: [false, true])
    func aCrowdedRowDrawsNothingPastItsRightEdge(agentMarks: Bool) throws {
        for (name, row) in crowdedRows {
            let ink = try inkExtent(list(row, agentMarks: agentMarks))
            #expect(ink.right <= 268.5, "\(name): ink reaches \(ink.right) pt of 268")
            // The time is drawn at the right edge.
            #expect(ink.right > 260, "\(name): ink ends at \(ink.right) pt")
        }
    }

    @Test func theAccountStaysWholeBesideACutTitle() throws {
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let natural = ("personal" as NSString).size(withAttributes: [.font: font]).width
        let advance = ("0" as NSString).size(withAttributes: [.font: font]).width
        for (name, row) in crowdedRows where row.account != nil {
            let ink = try inkExtent(list(row))
            // "per…" would span about half of it.
            #expect(ink.purple >= natural - advance, "\(name): the account spans \(ink.purple) pt of \(natural)")
        }
    }

    @Test func aLongProjectNameIsCutAndItsCountKeepsItsPlace() throws {
        var short = row(title: "Fix")
        short.status = .idle
        var long = short
        long.projectName = "a-very-long-project-folder-name-for-the-notch"
        #expect(long.projectName.count == 45)
        let ink = try inkExtent(list(long))
        #expect(ink.right <= 268.5, "ink reaches \(ink.right) pt of 268")
        // The right end (the count, its rules and the least of the long rule a cut name leaves; under it the row's
        // time) is drawn the same as under a short name.
        let shortPixels = try pixels(list(short))
        let longPixels = try pixels(list(long))
        let font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        let countAndRules = ("1─" as NSString).size(withAttributes: [.font: font]).width + 2 * 4 + TerminalHeader.minimumRule
        let region = Int((countAndRules * shortPixels.scale).rounded(.down))
        #expect(shortPixels.height == longPixels.height)
        #expect(shortPixels.crop(rightmost: region) == longPixels.crop(rightmost: region))
    }

    private func list(_ row: SessionRow, agentMarks: Bool = false) -> SessionsList {
        var state = SessionsViewState(rows: [row], totalCount: 1, now: row.since.addingTimeInterval(300))
        state.showsAgentMarks = agentMarks
        return SessionsList(state: state, onActivate: { _ in })
    }

    /// Where `view`, laid out `row` points wide on a wider canvas, draws: its rightmost ink (past `row` it overflows)
    /// and how wide its purple (the account tag) spans, in points.
    private func inkExtent(_ view: some View, row: CGFloat = 268) throws -> (right: CGFloat, purple: CGFloat) {
        let canvas: CGFloat = 420
        let image = try pixels(view.frame(width: row, alignment: .leading).frame(width: canvas, alignment: .leading), points: canvas)
        var right = 0
        var purple: [Int] = []
        for x in 0..<image.width {
            for y in 0..<image.height {
                let i = (y * image.width + x) * 4
                let (r, g, b) = (Int(image.data[i]), Int(image.data[i + 1]), Int(image.data[i + 2]))
                if max(r, g, b) > 30 { right = x + 1 }
                if r > 120, b > 170, g < 130 { purple.append(x) }
            }
        }
        let span = purple.isEmpty ? 0 : CGFloat(purple.max()! - purple.min()! + 1)
        return (CGFloat(right) / image.scale, span / image.scale)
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
    private func render(_ view: some View, width: CGFloat) throws -> CGImage {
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
        // Draw until two consecutive drawings are the same (the view's first drawings may still be settling), for at
        // most five seconds.
        func draw() throws -> NSBitmapImageRep {
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            return rep
        }
        var last = try draw()
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            let next = try draw()
            if next.tiffRepresentation == last.tiffRepresentation { last = next; break }
            last = next
        }
        return try #require(last.cgImage)
    }

    private func pixels(_ view: some View, points: CGFloat = 268) throws -> Pixels {
        let image = try render(view, width: points)
        let width = image.width, height = image.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return Pixels(width: width, height: height, data: data, scale: CGFloat(width) / points)
    }

    /// The lines of text found in `view`'s rendering.
    private func recognizedText(_ view: some View, width: CGFloat) throws -> [String] {
        let image = try render(view, width: width)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }
}
