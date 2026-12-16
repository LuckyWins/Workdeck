import SwiftUI

/// A question's options (spec §12.4): each capsule beside its description when any option has one, else the capsules
/// in rows that wrap; then what the user typed and their note once answered, and "Choose any" while it waits when it
/// takes several. Answered, the chosen options stand out in orange with a check and the others step back. In part 1
/// the capsules are labels, not buttons: no hover or press look, never focused.
struct ControlRoomOptionCapsules: View {
    let question: NeedsYouQuestion
    /// Answered: the options not chosen step back.
    let answered: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if question.listsDetails {
                ControlRoomOptionRowsLayout {
                    ForEach(question.options, id: \.number) { option in
                        ControlRoomOptionCapsule(option: option, answered: answered)
                        if let detail = option.shownDetail {
                            Text(verbatim: detail)
                                .font(.callout)
                                .foregroundStyle(answered && !option.isChosen ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary))
                                .accessibilityHidden(true)
                        } else {
                            Color.clear
                                .frame(width: 0, height: 0)
                        }
                    }
                }
                caption
            } else {
                ControlRoomWrappingLayout(spacing: 6, rowSpacing: 5) {
                    ForEach(question.options, id: \.number) { option in
                        ControlRoomOptionCapsule(option: option, answered: answered)
                    }
                    caption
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

    @ViewBuilder
    private var caption: some View {
        if let caption = question.caption {
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// "1 · Postgres" in a capsule, read by VoiceOver with its description; chosen, orange with a check.
struct ControlRoomOptionCapsule: View {
    let option: NeedsYouOption
    let answered: Bool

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
                    .fill(Color.orange.opacity(0.18))
                Capsule(style: .circular)
                    .strokeBorder(Color.orange.opacity(0.5), lineWidth: 1)
            } else {
                Capsule(style: .circular)
                    .fill(.quaternary.opacity(answered ? 0.4 : 0.7))
                Capsule(style: .circular)
                    .strokeBorder(Color.primary.opacity(answered ? 0.08 : 0.16), lineWidth: 1)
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

/// Options beside their descriptions: its views in pairs, a capsule then its description. The capsules make a column
/// as wide as the widest (at most half the width), each description takes the rest of the width and wraps there, and
/// each pair shares its first text baseline.
struct ControlRoomOptionRowsLayout: Layout {
    var spacing: CGFloat = 8
    var rowSpacing: CGFloat = 5

    /// The whole width offered: placed narrower, at the width of what it holds, its column could no longer take half.
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = arrange(subviews, width: proposal.width).map(\.frame)
        let height = frames.map(\.maxY).max() ?? 0
        if let width = proposal.width, width.isFinite {
            return CGSize(width: width, height: height)
        }
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, placed) in zip(subviews, arrange(subviews, width: bounds.width)) {
            // The width it was measured at, not the size measured: a size handed back may round below what its text
            // needs and wrap it.
            subview.place(at: CGPoint(x: bounds.minX + placed.frame.minX, y: bounds.minY + placed.frame.minY), proposal: placed.proposal)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat?) -> [(frame: CGRect, proposal: ProposedViewSize)] {
        let ideals = stride(from: 0, to: subviews.count, by: 2).map { subviews[$0].sizeThatFits(.unspecified).width }
        let widest = (ideals.max() ?? 0).rounded(.up)
        let column = width.map { min(widest, $0 / 2) } ?? widest
        let rest = width.map { max($0 - column - spacing, 0) }
        var placed = [(frame: CGRect, proposal: ProposedViewSize)](repeating: (.zero, .unspecified), count: subviews.count)
        var y: CGFloat = 0
        for index in stride(from: 0, to: subviews.count, by: 2) {
            // A capsule as wide as it wants, unless that is more than the column.
            let capsule = measure(subviews[index], width: ideals[index / 2] <= column ? nil : column)
            let detail = index + 1 < subviews.count ? measure(subviews[index + 1], width: rest) : nil
            let baseline = max(capsule.baseline, detail?.baseline ?? 0)
            let capsuleTop = y + baseline - capsule.baseline
            placed[index] = (CGRect(origin: CGPoint(x: 0, y: capsuleTop), size: capsule.size), capsule.proposal)
            var bottom = capsuleTop + capsule.size.height
            if let detail {
                let detailTop = y + baseline - detail.baseline
                placed[index + 1] = (CGRect(origin: CGPoint(x: column + spacing, y: detailTop), size: detail.size), detail.proposal)
                bottom = max(bottom, detailTop + detail.size.height)
            }
            y = bottom + rowSpacing
        }
        return placed
    }

    /// A view's size at `width` (its own when `nil`), its first text baseline there, and the proposal that gave both.
    private func measure(_ view: LayoutSubview, width: CGFloat?) -> (size: CGSize, baseline: CGFloat, proposal: ProposedViewSize) {
        let proposal = ProposedViewSize(width: width, height: nil)
        let size = view.sizeThatFits(proposal)
        let baseline = size == .zero ? 0 : view.dimensions(in: proposal)[.firstTextBaseline]
        return (size, baseline, proposal)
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
