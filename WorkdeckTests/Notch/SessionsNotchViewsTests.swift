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

    private func list(_ row: SessionRow) -> SessionsList {
        let state = SessionsViewState(rows: [row], totalCount: 1, now: row.since.addingTimeInterval(300))
        return SessionsList(state: state, onActivate: { _ in })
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

    private func pixels(_ view: some View) throws -> Pixels {
        let points: CGFloat = 268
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
