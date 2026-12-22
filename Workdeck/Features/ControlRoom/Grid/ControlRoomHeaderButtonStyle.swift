import SwiftUI

/// The look of a pane header's buttons (pin, ⤢, ×, ⌄, and the word "limit"): a soft fill under the pointer and a deeper one
/// while pressed, the symbol turning primary (× turns red), so they feel clickable. A plain SwiftUI style on purpose: an
/// AppKit-backed borderless button takes the keyboard from the pane on a click. It adds a background only, so no header
/// width moves.
struct ControlRoomHeaderButtonStyle: ButtonStyle {
    var isDestructive = false
    /// A word, not a symbol: it keeps its color, and the fill is as wide as its label.
    var isWord = false

    /// The fill behind the button: none at rest, white 10 % (16 % pressed) on dark, black 6 % (10 %) on light.
    nonisolated static func fill(isHovered: Bool, isPressed: Bool, dark: Bool) -> Color? {
        guard isHovered || isPressed else { return nil }
        let base: Color = dark ? .white : .black
        switch (dark, isPressed) {
        case (true, true): return base.opacity(0.16)
        case (true, false): return base.opacity(0.10)
        case (false, true): return base.opacity(0.10)
        case (false, false): return base.opacity(0.06)
        }
    }

    /// The symbol's color: the button's own at rest, primary when hovered, red for a destructive one.
    nonisolated static func symbolColor(isHovered: Bool, isDestructive: Bool, isWord: Bool = false, base: Color) -> Color {
        guard isHovered, !isWord else { return base }
        return isDestructive ? Color(nsColor: .systemRed) : .primary
    }

    /// The symbol's resting color, which the label no longer sets itself.
    var base: Color = .secondary

    func makeBody(configuration: Configuration) -> some View {
        HoverBody(configuration: configuration, isDestructive: isDestructive, isWord: isWord, base: base)
    }

    struct HoverBody: View {
        let configuration: Configuration
        let isDestructive: Bool
        let isWord: Bool
        let base: Color
        @State private var isHovered = false
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            configuration.label
                .foregroundStyle(ControlRoomHeaderButtonStyle.symbolColor(isHovered: isHovered, isDestructive: isDestructive, isWord: isWord, base: base))
                .background {
                    if let fill = ControlRoomHeaderButtonStyle.fill(
                        isHovered: isHovered, isPressed: configuration.isPressed, dark: scheme == .dark
                    ) {
                        // One size for the four symbols, centered behind each: a background's frame moves no layout.
                        RoundedRectangle(cornerRadius: 5).fill(fill).frame(width: isWord ? nil : 18, height: 18)
                    }
                }
                .onHover { isHovered = $0 }
        }
    }
}
