import SwiftUI
import Testing
@testable import Workdeck

@MainActor
struct StyledTerminalTests {
    @Test func plainTextUsesTheTerminalsForeground() {
        let style = TerminalColors.style(for: .plain)
        #expect(!style.bold)
        #expect(style.color == Color.white.opacity(0.85))
    }

    @Test func rolesUseTheCLIsOwnColors() throws {
        let roles: [StyleRole] = [.working, .waiting, .dim, .level(.critical), .account(1)]
        for role in roles {
            let palette = TerminalPalette.style(for: role)
            let color = try #require(palette.color)
            let expected = Color(.sRGB, red: Double(color.red) / 255, green: Double(color.green) / 255, blue: Double(color.blue) / 255)
            let style = TerminalColors.style(for: role)
            #expect(style.color == expected)
            #expect(style.bold == palette.bold)
        }
    }

    @Test func theWindowKeepsItsSizeForAnyContent() {
        let size = StyledTerminal.size(columns: 80, rows: 24)
        let full = TerminalScreen(title: "t", lines: Array(repeating: .styled(StyledLine("x", .accent)), count: 40))
        let empty = TerminalScreen(title: "t", lines: [])
        for screen in [empty, full] {
            let host = NSHostingView(rootView: StyledTerminal(screen: screen))
            // The shadow does not count in the layout size.
            #expect(abs(host.fittingSize.width - size.width) < 1)
            #expect(abs(host.fittingSize.height - size.height) < 1)
        }
        #expect(StyledTerminal.size(columns: 100, rows: 24).width > size.width)
        #expect(StyledTerminal.size(columns: 80, rows: 30).height > size.height)
    }

    @Test func aDissolveKeepsTheWindowAndSwitchesTheTitleHalfway() {
        let size = StyledTerminal.size(columns: 80, rows: 24)
        let from = TerminalScreen(title: "from", lines: [.text("a")])
        let to = TerminalScreen(title: "to", lines: Array(repeating: .styled(StyledLine("x", .accent)), count: 40))
        for progress in [0.1, 0.49, 0.5, 0.9] {
            let frame = TerminalFrame.dissolve(from: from, to: to, progress: progress)
            #expect(frame.title == (progress < 0.5 ? "from" : "to"))
            #expect(frame.screens == [from, to])
            let host = NSHostingView(rootView: StyledTerminal(frame: frame))
            #expect(abs(host.fittingSize.width - size.width) < 1)
            #expect(abs(host.fittingSize.height - size.height) < 1)
        }
        #expect(TerminalFrame.screen(from).title == "from")
        #expect(TerminalFrame.screen(from).screens == [from])
    }

    @Test(arguments: [
        (String(repeating: "M", count: 80), false),
        (String(repeating: "M", count: 80), true),
        (String(String(repeating: "─│╭╮╰╯●✦⏺↺…", count: 8).prefix(80)), false),
        (String(String(repeating: "─│╭╮╰╯●✦⏺↺…", count: 8).prefix(80)), true),
    ])
    func theWidthHoldsTheColumnsAsDrawn(line: String, bold: Bool) {
        #expect(line.count == 80)
        let text = Text(line).font(StyledTerminal.font(bold: bold))
        let measured = NSHostingView(rootView: text.fixedSize()).fittingSize.width
        let content = StyledTerminal.size(columns: 80, rows: 24).width - 2 * StyledTerminal.horizontalPadding
        #expect(measured <= content + 0.5, "measured \(measured), content \(content)")
    }
}
