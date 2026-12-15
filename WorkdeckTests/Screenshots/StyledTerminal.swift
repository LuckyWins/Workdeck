import AppKit
import SwiftUI
@testable import Workdeck

/// One row of a drawn Terminal's screen.
enum TerminalScreenLine: Equatable {
    /// A line of the command line tool's own frame.
    case styled(StyledLine)
    /// A Claude Code answer line: `⏺` in Claude Code's color, then the text.
    case agent(String)
    /// Plain shell text: a prompt, a typed command, `Connection to mac-mini closed.`
    case text(String)
}

struct TerminalScreen: Equatable {
    var title: String
    var lines: [TerminalScreenLine]
}

/// What a drawn Terminal shows in one frame: a screen, or one screen dissolving into the next. The window stays as it
/// is; only its content cross-fades.
enum TerminalFrame: Equatable {
    case screen(TerminalScreen)
    /// `to` drawn over `from`, opaque, at `progress` (0…1) opacity: the lines both screens share stay as they are.
    case dissolve(from: TerminalScreen, to: TerminalScreen, progress: Double)

    /// The title bar's: a dissolve's switches at its midpoint.
    var title: String {
        switch self {
        case .screen(let screen): screen.title
        case .dissolve(let from, let to, let progress): progress < 0.5 ? from.title : to.title
        }
    }

    /// Every screen the frame draws.
    var screens: [TerminalScreen] {
        switch self {
        case .screen(let screen): [screen]
        case .dissolve(let from, let to, _): [from, to]
        }
    }
}

/// The command line tool's colors (`TerminalPalette`) as SwiftUI colors, in the drawn Terminal's default foreground.
enum TerminalColors {
    static let foreground = Color.white.opacity(0.85)

    static func style(for role: StyleRole) -> (bold: Bool, color: Color) {
        let style = TerminalPalette.style(for: role)
        guard let color = style.color else { return (style.bold, foreground) }
        return (style.bold, Color(.sRGB, red: Double(color.red) / 255, green: Double(color.green) / 255, blue: Double(color.blue) / 255))
    }
}

/// A drawn Terminal of a fixed size, `columns` by `rows` monospaced cells, so every frame of a scene has the same
/// window. Lines beyond `rows` are not drawn.
struct StyledTerminal: View {
    static let fontSize: CGFloat = 13
    static func font(bold: Bool) -> Font { .system(size: fontSize, weight: bold ? .bold : .regular, design: .monospaced) }
    static var drawnFont: Font { font(bold: false) }
    static let horizontalPadding: CGFloat = 14
    static let verticalPadding: CGFloat = 12

    let frame: TerminalFrame
    let columns: Int
    let rows: Int

    init(frame: TerminalFrame, columns: Int = 80, rows: Int = 24) {
        self.frame = frame
        self.columns = columns
        self.rows = rows
    }

    init(screen: TerminalScreen, columns: Int = 80, rows: Int = 24) {
        self.init(frame: .screen(screen), columns: columns, rows: rows)
    }

    private static var font: NSFont { .monospacedSystemFont(ofSize: fontSize, weight: .regular) }
    private static var cellWidth: CGFloat { font.maximumAdvancement.width }
    private static var rowHeight: CGFloat { ceil(NSLayoutManager().defaultLineHeight(for: font)) }

    static func size(columns: Int, rows: Int) -> CGSize {
        CGSize(
            width: ceil(CGFloat(columns) * cellWidth) + 2 * horizontalPadding,
            height: TerminalChrome<EmptyView>.titleBarHeight + CGFloat(rows) * rowHeight + 2 * verticalPadding
        )
    }

    var body: some View {
        let size = Self.size(columns: columns, rows: rows)
        // The window draws a dissolve's first screen as it draws any screen; the next screen fades in over its content
        // from outside the window's subtree, so the window's shadow stays as it is (a fading layer inside it shifts the
        // shadow's pixels a little, and a scene would then store the whole canvas for each such frame).
        TerminalChrome(title: frame.title, width: size.width) {
            content(frame.screens[0], size: size)
        }
        .overlay(alignment: .bottom) {
            if case .dissolve(_, let to, let progress) = frame {
                // On the window's own background and faded as one layer, so a pixel both screens share keeps its color
                // and the frame is the two screens mixed, not one seen through the other. Inside the window's stroke.
                content(to, size: size)
                    .background(TerminalChrome<EmptyView>.bodyColor)
                    .mask {
                        UnevenRoundedRectangle(
                            bottomLeadingRadius: TerminalChrome<EmptyView>.cornerRadius - Self.strokeInset,
                            bottomTrailingRadius: TerminalChrome<EmptyView>.cornerRadius - Self.strokeInset
                        )
                        .padding([.horizontal, .bottom], Self.strokeInset)
                    }
                    .compositingGroup()
                    .opacity(progress)
            }
        }
    }

    /// How far a dissolve's fading screen stays inside the window's edge, clear of its stroke.
    private static let strokeInset: CGFloat = 1

    private func content(_ screen: TerminalScreen, size: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // By position: two equal lines are still two rows.
            ForEach(Array(screen.lines.prefix(rows).enumerated()), id: \.offset) { _, line in
                row(line)
                    .frame(height: Self.rowHeight, alignment: .leading)
            }
            Spacer(minLength: 0)
        }
        .font(Self.drawnFont)
        .padding(.horizontal, Self.horizontalPadding)
        .padding(.vertical, Self.verticalPadding)
        .frame(width: size.width, height: size.height - TerminalChrome<EmptyView>.titleBarHeight, alignment: .topLeading)
    }

    @ViewBuilder
    private func row(_ line: TerminalScreenLine) -> some View {
        switch line {
        case .styled(let styled):
            Text(Self.attributed(styled)).lineLimit(1)
        case .agent(let text):
            (Text("⏺ ").foregroundStyle(AgentKind.claudeCode.color) + Text(text).foregroundStyle(TerminalColors.foreground))
                .lineLimit(1)
        case .text(let text):
            Text(text).foregroundStyle(TerminalColors.foreground).lineLimit(1)
        }
    }

    private static func attributed(_ line: StyledLine) -> AttributedString {
        var result = AttributedString()
        for span in line.spans {
            let style = TerminalColors.style(for: span.role)
            var piece = AttributedString(span.text)
            piece.foregroundColor = style.color
            piece.font = font(bold: style.bold)
            result.append(piece)
        }
        return result
    }
}
