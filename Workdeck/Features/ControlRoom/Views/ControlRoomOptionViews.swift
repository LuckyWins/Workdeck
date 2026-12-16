import SwiftUI

/// A question's options (spec §12.4): capsules in rows that wrap, "Choose any" after them while it waits when it takes
/// several, then what the user typed and their note once answered. A capsule shows its description as a hint as soon as
/// the pointer rests on it. Answered, the chosen options stand out in orange with a check and the others step back. In
/// part 1 the capsules are labels, not buttons: no press look, never focused.
struct ControlRoomOptionCapsules: View {
    let question: NeedsYouQuestion
    /// Answered: the options not chosen step back.
    let answered: Bool
    /// For a look at the hint in a render: the option whose hint shows from the start.
    var hinted: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ControlRoomWrappingLayout(spacing: 6, rowSpacing: 5) {
                ForEach(question.options, id: \.number) { option in
                    ControlRoomOptionCapsule(option: option, answered: answered, showsHint: option.number == hinted)
                }
                if let caption = question.caption {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let typed = question.typed {
                ControlRoomAnswerCapsule(symbol: "pencil", text: typed)
            }
            if let note = question.note {
                ControlRoomAnswerCapsule(symbol: "note.text", text: note)
            }
        }
    }
}

/// "1 · Postgres" in a capsule, read by VoiceOver with its description; chosen, orange with a check. While the pointer
/// rests on it, its description shows at once in a small bubble above it (the user, 2026-12-16: a help tag comes too
/// late to be seen). Above, not below: a waiting question is mostly the feed's last message, and the feed's bottom edge
/// would cut a bubble under it, while what lies above was drawn before and stays under the bubble.
struct ControlRoomOptionCapsule: View {
    let option: NeedsYouOption
    let answered: Bool

    @State private var isHovering: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(option: NeedsYouOption, answered: Bool, showsHint: Bool = false) {
        self.option = option
        self.answered = answered
        _isHovering = State(initialValue: showsHint)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if option.isChosen {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.bold))
            }
            Text(verbatim: option.capsule)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .foregroundStyle(foreground)
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        // Circular ends: a continuous capsule's border, inset by half its width, parts from its fill at the ends.
        .background {
            if option.isChosen {
                Capsule(style: .circular)
                    .fill(Color.orange.opacity(isHovering ? 0.26 : 0.18))
                Capsule(style: .circular)
                    .strokeBorder(Color.orange.opacity(0.5), lineWidth: 1)
            } else {
                Capsule(style: .circular)
                    .fill(.quaternary.opacity(answered ? 0.4 : isHovering ? 1 : 0.7))
                Capsule(style: .circular)
                    .strokeBorder(Color.primary.opacity(answered ? 0.08 : 0.16), lineWidth: 1)
            }
        }
        .overlay(alignment: .topLeading) {
            if isHovering, let detail = option.shownDetail {
                // A point on the capsule's top edge, and the hint standing on it.
                Color.clear
                    .frame(width: 0, height: 0)
                    .overlay(alignment: .bottomLeading) {
                        ControlRoomOptionHint(text: detail)
                            .padding(.bottom, 6)
                    }
                    .transition(.opacity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        // Over the capsules after it in its row and the rows below it.
        .zIndex(isHovering ? 1 : 0)
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(option.spoken)
    }

    private var foreground: AnyShapeStyle {
        if option.isChosen { return ControlRoomTint.orange.textStyle }
        return answered ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)
    }
}

/// An option's description as a hint: a small bubble no wider than `maxWidth`, as wide as its text otherwise, whatever
/// width the capsule it belongs to offers.
struct ControlRoomOptionHint: View {
    let text: String

    static let maxWidth: CGFloat = 320

    var body: some View {
        ControlRoomHintWidth(maxWidth: Self.maxWidth) {
            Text(verbatim: text)
                .font(.callout)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(.background)
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(.quinary)
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(.separator, lineWidth: 1)
                }
                .compositingGroup()
                .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
        }
    }
}

/// Gives its one view its own width, at most `maxWidth`, rather than the width offered.
struct ControlRoomHintWidth: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        return view.sizeThatFits(Self.proposal(for: view, maxWidth: maxWidth))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let view = subviews.first else { return }
        view.place(at: bounds.origin, proposal: Self.proposal(for: view, maxWidth: maxWidth))
    }

    private static func proposal(for view: LayoutSubview, maxWidth: CGFloat) -> ProposedViewSize {
        ProposedViewSize(width: min(view.sizeThatFits(.unspecified).width.rounded(.up), maxWidth), height: nil)
    }
}

/// What the user typed as their answer, or the note they added: orange, in a capsule like a chosen option's.
struct ControlRoomAnswerCapsule: View {
    let symbol: String
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: symbol)
                .font(.caption.weight(.semibold))
                .accessibilityHidden(true)
            Text(verbatim: text)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .font(.callout)
        .foregroundStyle(ControlRoomTint.orange.textStyle)
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background {
            RoundedRectangle(cornerRadius: 11, style: .circular)
                .fill(Color.orange.opacity(0.18))
            RoundedRectangle(cornerRadius: 11, style: .circular)
                .strokeBorder(Color.orange.opacity(0.5), lineWidth: 1)
        }
    }
}

/// Lays its views out left to right in rows, starting a new row when the next view does not fit the width offered;
/// each row's views are centered on the row. A view wider than the width takes a row alone, offered the width.
struct ControlRoomWrappingLayout: Layout {
    var spacing: CGFloat = 6
    var rowSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = Self.frames(sizes: sizes(of: subviews, width: proposal.width), width: proposal.width, spacing: spacing, rowSpacing: rowSpacing)
        return Self.size(of: frames)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = Self.frames(sizes: sizes(of: subviews, width: bounds.width), width: bounds.width, spacing: spacing, rowSpacing: rowSpacing)
        for (subview, frame) in zip(subviews, frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }

    /// Each view's size: as it would be on its own, or, when wider than `width`, at `width`.
    private func sizes(of subviews: Subviews, width: CGFloat?) -> [CGSize] {
        subviews.map { subview in
            let ideal = subview.sizeThatFits(.unspecified)
            guard let width, ideal.width > width else { return ideal }
            return subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
        }
    }

    /// Where views of these sizes go in rows no wider than `width` (one row when `nil`), from the top left.
    static func frames(sizes: [CGSize], width: CGFloat?, spacing: CGFloat, rowSpacing: CGFloat) -> [CGRect] {
        var rows: [[Int]] = []
        var rowWidth: CGFloat = 0
        for (index, size) in sizes.enumerated() {
            if let last = rows.indices.last, width.map({ rowWidth + spacing + size.width <= $0 }) ?? true {
                rows[last].append(index)
                rowWidth += spacing + size.width
            } else {
                rows.append([index])
                rowWidth = size.width
            }
        }
        var frames = [CGRect](repeating: .zero, count: sizes.count)
        var y: CGFloat = 0
        for row in rows {
            let height = row.map { sizes[$0].height }.max() ?? 0
            var x: CGFloat = 0
            for index in row {
                let size = sizes[index]
                frames[index] = CGRect(x: x, y: y + (height - size.height) / 2, width: size.width, height: size.height)
                x += size.width + spacing
            }
            y += height + rowSpacing
        }
        return frames
    }

    /// The size the frames take together.
    static func size(of frames: [CGRect]) -> CGSize {
        CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }
}
