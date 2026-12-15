import SwiftUI

/// A question's options as small capsules in rows that wrap, then "Choose any" when it takes several (spec §12.4).
/// In part 1 the capsules are labels, not buttons: no hover or press look, never focused.
struct ControlRoomOptionCapsules: View {
    let question: NeedsYouQuestion
    /// Answered: the capsules step back.
    let answered: Bool

    var body: some View {
        ControlRoomWrappingLayout(spacing: 6, rowSpacing: 5) {
            ForEach(question.options, id: \.number) { option in
                ControlRoomOptionCapsule(option: option, answered: answered)
            }
            if let caption = question.caption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// "1 · Postgres" in a capsule; the option's description is its help tag and its VoiceOver hint.
struct ControlRoomOptionCapsule: View {
    let option: NeedsYouOption
    let answered: Bool

    var body: some View {
        Text(verbatim: option.capsule)
            .font(.callout)
            .foregroundStyle(answered ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background {
                Capsule()
                    .fill(.quaternary.opacity(answered ? 0.4 : 0.7))
                Capsule()
                    .strokeBorder(Color.primary.opacity(answered ? 0.08 : 0.16), lineWidth: 1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(option.spoken)
            .helpTag(option.help)
    }
}

private extension View {
    /// The help tag and VoiceOver hint, when there is a text for them.
    @ViewBuilder
    func helpTag(_ text: String?) -> some View {
        if let text {
            help(text)
                .accessibilityHint(text)
        } else {
            self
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
