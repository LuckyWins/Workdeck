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
            // A hint below a capsule goes over what was typed and the note.
            .modifier(ControlRoomRaisedForHint())
            if let typed = question.typed {
                ControlRoomAnswerCapsule(symbol: "pencil", text: typed)
            }
            if let note = question.note {
                ControlRoomAnswerCapsule(symbol: "note.text", text: note)
            }
        }
    }
}

/// "1 · Postgres" in a capsule, read by VoiceOver with its description; chosen, orange with a check; marked for an answer
/// from here, blue with a check (part 3, 0K). While the pointer
/// rests on it, its description shows at once in a small bubble above it (the user, 2026-12-16: a help tag comes too
/// late to be seen). Above: a waiting question is mostly the feed's last message, and the feed's bottom edge would cut
/// a bubble under it, while what lies above was drawn before and stays under the bubble. Below only where the feed's
/// header would cover it above, and moved left where the feed's trailing edge would cut it (`ControlRoomHintPlacement`).
struct ControlRoomOptionCapsule: View {
    let option: NeedsYouOption
    let answered: Bool
    /// Marked by a click, for Submit (part 3 spec §5).
    let isMarked: Bool

    @State private var isHovering: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlRoomFeedTopInset) private var feedTopInset

    init(option: NeedsYouOption, answered: Bool, isMarked: Bool = false, showsHint: Bool = false) {
        self.option = option
        self.answered = answered
        self.isMarked = isMarked
        _isHovering = State(initialValue: showsHint)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if option.isChosen || isMarked {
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
            } else if isMarked {
                // 0K: the system blue at 18 % with a blue line.
                Capsule(style: .circular)
                    .fill(Color.blue.opacity(isHovering ? 0.26 : 0.18))
                Capsule(style: .circular)
                    .strokeBorder(Color.blue, lineWidth: 1)
            } else {
                Capsule(style: .circular)
                    .fill(.quaternary.opacity(answered ? 0.4 : isHovering ? 1 : 0.7))
                Capsule(style: .circular)
                    .strokeBorder(Color.primary.opacity(answered ? 0.08 : 0.16), lineWidth: 1)
            }
        }
        .overlay(alignment: .topLeading) {
            if isHovering, let detail = option.shownDetail {
                // Laid out on the capsule's top leading corner, the hint is moved where it shows as it is drawn: an
                // offset, which lays nothing out again, and follows the feed's scrolling without a state.
                GeometryReader { capsule in
                    let capsuleHeight = capsule.size.height
                    let topInset = feedTopInset
                    ControlRoomOptionHint(text: detail)
                        .visualEffect { content, hint in
                            content.offset(ControlRoomHintPlacement.offset(
                                hint: hint.size, scrollView: hint.bounds(of: .scrollView), capsuleHeight: capsuleHeight, topInset: topInset
                            ))
                        }
                }
                .transition(.opacity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        // Over the capsules after it in its row and the rows below it.
        .zIndex(isHovering ? 1 : 0)
        .preference(key: ControlRoomHintShows.self, value: isHovering && option.shownDetail != nil)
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
        return answered && !isMarked ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)
    }
}

/// Where an option's hint shows (spec §12.4), as an offset from its capsule's top leading corner, where it is laid out:
/// above the capsule, or below it when the feed's header would cover it above; shifted left so it ends `margin` inside
/// the scroll view's trailing edge, though never past its leading edge less `margin`. Outside a scroll view, above as
/// laid out; outside the feed (no `topInset`), never below. Pure.
nonisolated enum ControlRoomHintPlacement {
    /// Between the hint and its capsule.
    static let gap: CGFloat = 6
    /// Between the hint and the scroll view's edges.
    static let margin: CGFloat = 8

    /// `hint`: its size; `scrollView`: the scroll view's visible bounds in the hint's own coordinates, as laid out;
    /// `topInset`: how far the feed's header covers the scroll view's top.
    static func offset(hint: CGSize, scrollView: CGRect?, capsuleHeight: CGFloat, topInset: CGFloat?) -> CGSize {
        let above = -(hint.height + gap)
        guard let scrollView else { return CGSize(width: 0, height: above) }
        let x = max(min(0, scrollView.maxX - margin - hint.width), scrollView.minX + margin)
        guard let topInset, above < scrollView.minY + topInset else { return CGSize(width: x, height: above) }
        return CGSize(width: x, height: capsuleHeight + gap)
    }
}

/// An option's hint shows in the view: what it is drawn in goes over what follows it, so a hint below its capsule is
/// not drawn under the next message or capsules.
nonisolated struct ControlRoomHintShows: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

/// Draws the view over its siblings after it while an option's hint in it shows (`ControlRoomHintShows`).
struct ControlRoomRaisedForHint: ViewModifier {
    @State private var isRaised = false

    func body(content: Content) -> some View {
        content
            .onPreferenceChange(ControlRoomHintShows.self) { isRaised = $0 }
            .zIndex(isRaised ? 1 : 0)
    }
}

extension EnvironmentValues {
    /// How far the feed's header covers its scroll view's top (the scroll view's top content inset), set by the feed:
    /// an option's hint that would lie under it shows below its capsule. `nil` outside the feed.
    @Entry var controlRoomFeedTopInset: CGFloat? = nil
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
/// each row's views are centered on the row. A view wider than the width takes a row alone, offered the width. With
/// `trailingLast` the last view sits at the trailing edge of its row (0K's Submit) and the views take the width offered.
struct ControlRoomWrappingLayout: Layout {
    var spacing: CGFloat = 6
    var rowSpacing: CGFloat = 6
    var trailingLast = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = Self.frames(
            sizes: sizes(of: subviews, width: proposal.width), width: proposal.width, spacing: spacing, rowSpacing: rowSpacing,
            trailingLast: trailingLast
        )
        var size = Self.size(of: frames)
        if trailingLast, let width = proposal.width, width.isFinite {
            size.width = max(size.width, width)
        }
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = Self.frames(
            sizes: sizes(of: subviews, width: bounds.width), width: bounds.width, spacing: spacing, rowSpacing: rowSpacing,
            trailingLast: trailingLast
        )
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

    /// Where views of these sizes go in rows no wider than `width` (one row when `nil`), from the top left; with
    /// `trailingLast`, the last one at the trailing edge of its row.
    static func frames(sizes: [CGSize], width: CGFloat?, spacing: CGFloat, rowSpacing: CGFloat, trailingLast: Bool = false) -> [CGRect] {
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
        if trailingLast, let width, let last = frames.indices.last {
            frames[last].origin.x = max(frames[last].minX, width - frames[last].width)
        }
        return frames
    }

    /// The size the frames take together.
    static func size(of frames: [CGRect]) -> CGSize {
        CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }
}

// MARK: - Quick answers (part 3 spec §5, artboard 0K)

/// What a needs-you message offers to answer it here and what its clicks do (part 3 spec §5): the feed builds it from
/// the controller (`init(_:item:)`), a test by hand.
struct ControlRoomAnswering {
    var offer: QuickAnswerOffer
    var state = QuickAnswer()
    /// A permission answered from here: its capsules stay, the choice in orange (0K panel 5).
    var answeredPermission: AnsweredPermission?
    var toggle: (QuickAnswerMark) -> Void = { _ in }
    var setOther: (_ question: Int, _ text: String) -> Void = { _, _ in }
    var submit: () -> Void = {}
    /// `Answer in the terminal`: the chat in the grid with the keyboard on it, as Open does.
    var openTerminal: () -> Void = {}
    /// The question whose "Other" line a click just opened: it takes the keyboard as it shows, then says so.
    var otherFocus: Int?
    var otherFocused: () -> Void = {}

    /// From the controller, for the feed's message `item`.
    init(_ controller: ControlRoomController, item: FeedItem, key: TurnKey) {
        offer = controller.quickAnswerOffer(for: item)
        state = controller.quickAnswer(for: key)
        answeredPermission = controller.answeredPermission(for: key)
        toggle = { controller.toggleQuickAnswer($0, for: item) }
        setOther = { controller.setOtherText($1, question: $0, for: key) }
        submit = { controller.submitQuickAnswer(for: item) }
        openTerminal = { controller.open(key.sessionID) }
        otherFocus = controller.otherLineFocus.flatMap { $0.key == key ? $0.question : nil }
        otherFocused = { controller.otherLineFocused() }
    }

    init(
        offer: QuickAnswerOffer, state: QuickAnswer = QuickAnswer(), answeredPermission: AnsweredPermission? = nil,
        toggle: @escaping (QuickAnswerMark) -> Void = { _ in }, setOther: @escaping (Int, String) -> Void = { _, _ in },
        submit: @escaping () -> Void = {}, openTerminal: @escaping () -> Void = {}
    ) {
        self.offer = offer
        self.state = state
        self.answeredPermission = answeredPermission
        self.toggle = toggle
        self.setOther = setOther
        self.submit = submit
        self.openTerminal = openTerminal
    }

    /// The questions it asks to mark, `nil` for anything else.
    var questions: [AskedQuestion]? {
        if case let .questions(questions) = offer { questions } else { nil }
    }

    /// The options' look while the answer is on its way: dimmed as 0K's faded capsules.
    var opacity: Double {
        state.isSending ? ControlRoomAnswerLook.dimmed : 1
    }
}

/// The quick answers' measures (0K).
nonisolated enum ControlRoomAnswerLook {
    /// Options for reading only, and options while their answer is on its way: 0K's `.faded`.
    static let dimmed: Double = 0.4
}

/// A question's options to mark (0K panels 3 and 4): its own, then "Other…", marked in blue with a check, a click marking
/// or clearing (the keyboard stays where it is); "Choose any" after them when it takes several; Submit at the end of the
/// message's last question. Marked, "Other" opens a line under the options for its words, which takes the keyboard
/// (C41); on the last question Submit follows that line.
struct ControlRoomQuestionAnswer: View {
    let question: NeedsYouQuestion
    let index: Int
    let asked: AskedQuestion
    let answering: ControlRoomAnswering
    /// The message's last question: Submit is at its end.
    let isLast: Bool

    var body: some View {
        let marks = answering.state.marks
        let chosen = marks.chosen.indices.contains(index) ? marks.chosen[index] : []
        let other = asked.options.count + 1
        let showsOther = chosen.contains(other)
        let isEnabled = !answering.state.isSending
        VStack(alignment: .leading, spacing: 5) {
            ControlRoomWrappingLayout(spacing: 6, rowSpacing: 5, trailingLast: isLast && !showsOther) {
                ForEach(question.options, id: \.number) { option in
                    ControlRoomMarkableCapsule(option: option, isMarked: chosen.contains(option.number), isEnabled: isEnabled) {
                        answering.toggle(.option(question: index, number: option.number))
                    }
                }
                ControlRoomMarkableCapsule(
                    option: NeedsYouOption(number: other, label: ControlRoomText.otherOption, detail: nil), isMarked: showsOther,
                    isEnabled: isEnabled
                ) {
                    answering.toggle(.option(question: index, number: other))
                }
                if let caption = question.caption {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if isLast && !showsOther {
                    ControlRoomSubmitButton(isEnabled: answering.state.canSubmit(answering.offer), action: answering.submit)
                }
            }
            .modifier(ControlRoomRaisedForHint())
            if showsOther {
                HStack(alignment: .center, spacing: 6) {
                    // Return submits as the button does; the controller sends only complete marks.
                    ControlRoomOtherLine(
                        text: marks.other[index] ?? "", isEnabled: isEnabled, takesFocus: answering.otherFocus == index,
                        onFocused: answering.otherFocused
                    ) {
                        answering.setOther(index, $0)
                    } onSubmit: {
                        answering.submit()
                    }
                    if isLast {
                        ControlRoomSubmitButton(isEnabled: answering.state.canSubmit(answering.offer), action: answering.submit)
                    }
                }
            }
        }
        .opacity(answering.opacity)
    }
}

/// A permission menu's choices to mark (0K panel 3, C38): the menu's own digits, `2 · Always: <rule>` only when the
/// menu has it; Submit at the end. Answered from here, the choice sent in orange and the others stepped back (panel 5).
struct ControlRoomPermissionAnswer: View {
    let menu: PermissionMenu
    let answering: ControlRoomAnswering

    var body: some View {
        let isEnabled = !answering.state.isSending
        ControlRoomWrappingLayout(spacing: 6, rowSpacing: 5, trailingLast: true) {
            ForEach(PermissionCapsule.capsules(menu), id: \.number) { capsule in
                ControlRoomMarkableCapsule(option: capsule.option, isMarked: answering.state.permission == capsule.choice, isEnabled: isEnabled) {
                    answering.toggle(.permission(capsule.choice))
                }
            }
            ControlRoomSubmitButton(isEnabled: answering.state.canSubmit(answering.offer), action: answering.submit)
        }
        .opacity(answering.opacity)
    }
}

/// A permission answered from here (0K panel 5): its capsules, the choice sent in orange with a check.
struct ControlRoomAnsweredPermission: View {
    let answered: AnsweredPermission

    var body: some View {
        ControlRoomWrappingLayout(spacing: 6, rowSpacing: 5) {
            ForEach(PermissionCapsule.capsules(answered.menu), id: \.number) { capsule in
                ControlRoomOptionCapsule(option: capsule.choice == answered.choice ? capsule.chosenOption : capsule.option, answered: true)
            }
        }
    }
}

/// A permission prompt of a chat outside Workdeck's tmux (0K panel 6): its choices for reading only, without digits (its
/// menu cannot be read there), with the help that says why.
struct ControlRoomReadOnlyPermission: View {
    var body: some View {
        ControlRoomWrappingLayout(spacing: 6, rowSpacing: 5) {
            ForEach([ControlRoomText.permissionYes, ControlRoomText.permissionAlways(rule: nil), ControlRoomText.permissionNo], id: \.self) { label in
                ControlRoomOptionCapsule(option: NeedsYouOption(number: 0, label: label, detail: nil, isNumbered: false), answered: false)
            }
        }
        .modifier(ControlRoomReadOnly())
    }
}

/// Options for reading only (0K panel 6): faded, with the help `Not in Workdeck's tmux`.
struct ControlRoomReadOnly: ViewModifier {
    func body(content: Content) -> some View {
        content
            .opacity(ControlRoomAnswerLook.dimmed)
            .help(ControlRoomText.composerNotInTmux)
            .accessibilityHint(ControlRoomText.composerNotInTmux)
    }
}

/// An option as a button: a click marks or clears it and leaves the keyboard where it is.
struct ControlRoomMarkableCapsule: View {
    let option: NeedsYouOption
    let isMarked: Bool
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ControlRoomOptionCapsule(option: option, answered: false, isMarked: isMarked)
                .contentShape(Capsule(style: .circular))
        }
        .buttonStyle(.plain)
        // A click leaves the keyboard where it is: in the field, or a pane.
        .focusable(false)
        .disabled(!isEnabled)
        .accessibilityLabel(option.spoken)
        .accessibilityAddTraits(isMarked ? [.isButton, .isSelected] : .isButton)
    }
}

/// Submit (0K): a blue capsule with its word in white, as the chips are; gray while the marks are not complete, as `↑`
/// is while it is off.
struct ControlRoomSubmitButton: View {
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(ControlRoomText.submit)
                .font(.callout.weight(.semibold))
                .foregroundStyle(isEnabled ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(Capsule(style: .circular).fill(isEnabled ? Color.blue : Color(nsColor: ControlRoomComposerMetrics.sendOff)))
                .contentShape(Capsule(style: .circular))
        }
        .buttonStyle(.plain)
        .focusable(false)
        .disabled(!isEnabled)
    }
}

/// The line under a question for "Other"'s words (C41): one line in a pill like the message field's, taking the
/// keyboard as the click that marks "Other" opens it (`takesFocus`), never as it merely shows again; Return submits as
/// Submit does. An AppKit field whose editor changes nothing typed (`ControlRoomPlainLineField`): the words go to the
/// agent as written, as the composer's field sends them.
struct ControlRoomOtherLine: View {
    let text: String
    let isEnabled: Bool
    let takesFocus: Bool
    let onFocused: () -> Void
    let onChange: (String) -> Void
    let onSubmit: () -> Void

    @State private var isFocused = false

    var body: some View {
        ControlRoomPlainLineField(
            text: text, placeholder: ControlRoomText.otherPlaceholder, isEnabled: isEnabled, takesFocus: takesFocus,
            onFocused: onFocused, onChange: onChange, onSubmit: onSubmit, onFocusChange: { isFocused = $0 }
        )
        .padding(.horizontal, 11)
        .padding(.vertical, 4)
        .background(Capsule(style: .continuous).fill(Color(nsColor: ControlRoomComposerMetrics.fill)))
        .overlay {
            // The pill's line turns blue instead of the system's ring around the bare field.
            Capsule(style: .continuous)
                .strokeBorder(isFocused ? Color.blue : Color(nsColor: ControlRoomComposerMetrics.border), lineWidth: 1)
        }
    }
}

/// A one-line AppKit text field, bare (no bezel, background or focus ring), whose field editor changes nothing typed:
/// no smart quotes or dashes, text replacement, spelling correction, completion, links or data, as the composer's
/// field (`ControlRoomComposer`). A SwiftUI `TextField` edits in a field editor of its own with the system's
/// substitutions. It takes the keyboard when `takesFocus` turns on (or shows on), once in its window, then calls
/// `onFocused`; Return calls `onSubmit`.
struct ControlRoomPlainLineField: NSViewRepresentable {
    let text: String
    let placeholder: String
    let isEnabled: Bool
    let takesFocus: Bool
    let onFocused: () -> Void
    let onChange: (String) -> Void
    let onSubmit: () -> Void
    let onFocusChange: (Bool) -> Void
    /// What VoiceOver calls it.
    var label = ControlRoomText.otherOption
    var font = NSFont.preferredFont(forTextStyle: .body)
    var textColor = NSColor.controlTextColor
    /// ↑ (-1) and ↓ (1), which do nothing in one line of text.
    var onMove: ((Int) -> Void)?
    /// For a password: drawn as dots, and gone from the field with it.
    var isSecure = false

    protocol Bare: NSTextField {
        var onFocusChange: ((Bool) -> Void)? { get set }
        /// Asked to take the keyboard before it was in a window.
        var focusesInWindow: (() -> Void)? { get set }
    }

    final class Field: NSTextField, Bare {
        var onFocusChange: ((Bool) -> Void)?
        var focusesInWindow: (() -> Void)?

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            // The field editor is this field's now: before anything is typed in it.
            if let editor = currentEditor() as? NSTextView {
                ControlRoomPlainLineField.makePlain(editor)
            }
            onFocusChange?(true)
            return true
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, let focus = focusesInWindow else { return }
            focusesInWindow = nil
            focus()
        }
    }

    /// AppKit's own, whose editor neither corrects nor copies. What is typed is for `onChange` alone: VoiceOver reads the label
    /// only, not even how long it is, and no undo and no saved window keeps it.
    final class SecureField: NSSecureTextField, Bare {
        var onFocusChange: ((Bool) -> Void)?
        var focusesInWindow: (() -> Void)?

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            (currentEditor() as? NSTextView)?.allowsUndo = false
            onFocusChange?(true)
            return true
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, let focus = focusesInWindow else { return }
            focusesInWindow = nil
            focus()
        }

        override func accessibilityValue() -> String? { nil }
        override func accessibilityNumberOfCharacters() -> Int { 0 }
        override func encodeRestorableState(with coder: NSCoder) {}

        func empty() {
            // The editor is the window's, and outlives the field.
            (currentEditor() as? NSTextView)?.string = ""
            abortEditing()
            stringValue = ""
        }
    }

    static func dismantleNSView(_ field: NSTextField, coordinator: Coordinator) {
        (field as? SecureField)?.empty()
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var line: ControlRoomPlainLineField
        /// `takesFocus` as last seen: the keyboard is taken as it turns on.
        var tookFocus = false

        init(_ line: ControlRoomPlainLineField) {
            self.line = line
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            line.onChange(field.stringValue)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            line.onFocusChange(false)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                line.onSubmit()
            case #selector(NSResponder.moveUp(_:)) where line.onMove != nil:
                line.onMove?(-1)
            case #selector(NSResponder.moveDown(_:)) where line.onMove != nil:
                line.onMove?(1)
            default:
                return false
            }
            return true
        }
    }

    static func makePlain(_ editor: NSTextView) {
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticTextCompletionEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isAutomaticDataDetectionEnabled = false
        editor.smartInsertDeleteEnabled = false
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = isSecure ? SecureField() : Field()
        field.delegate = context.coordinator
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.isAutomaticTextCompletionEnabled = false
        field.font = font
        field.textColor = textColor
        field.placeholderString = placeholder
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.setAccessibilityLabel(label)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.line = self
        let bare = field as? any Bare
        bare?.onFocusChange = onFocusChange
        // While an input method composes, the editor holds more than was typed: giving the field its text again would end
        // the composition and leave its letters there. What it confirms comes as typed.
        if (field.currentEditor() as? NSTextView)?.hasMarkedText() != true, field.stringValue != text {
            field.stringValue = text
        }
        if field.isEnabled != isEnabled {
            let hadKeyboard = field.currentEditor() != nil
            field.isEnabled = isEnabled
            if hadKeyboard, field.currentEditor() == nil {
                // AppKit takes the keyboard from a field that is turned off without telling its delegate. Not while SwiftUI
                // updates the view: it changes what it shows.
                DispatchQueue.main.async { [weak bare] in
                    guard let bare, bare.currentEditor() == nil else { return }
                    bare.onFocusChange?(false)
                }
            }
        }
        if field.placeholderString != placeholder {
            field.placeholderString = placeholder
        }
        let turnedOn = takesFocus && !context.coordinator.tookFocus
        context.coordinator.tookFocus = takesFocus
        guard turnedOn else { return }
        let onFocused = onFocused
        // Not while SwiftUI updates the view: `onFocused` changes what it shows.
        let focus = { [weak field] in
            DispatchQueue.main.async {
                guard let field, let window = field.window else { return }
                window.makeFirstResponder(field)
                onFocused()
            }
        }
        if field.window == nil {
            bare?.focusesInWindow = focus
        } else {
            focus()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView field: NSTextField, context: Context) -> CGSize? {
        let height = field.intrinsicContentSize.height
        return CGSize(width: proposal.width ?? field.intrinsicContentSize.width, height: height)
    }
}

/// `Answer in the terminal` (spec §5): shows the chat in the grid with the keyboard on it, as Open does. In the
/// system's link color; a click leaves the keyboard where it is until the pane takes it.
struct ControlRoomTerminalLink: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(ControlRoomText.answerInTerminal)
                .foregroundStyle(Color(nsColor: .linkColor))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .focusable(false)
        .font(.subheadline)
        .help(ControlRoomText.answerInTerminalHelp)
    }
}

/// Under a message whose answer could not go (spec §6a): `Couldn't answer from here — answer in the terminal` and the
/// link.
struct ControlRoomAnswerFailed: View {
    let openTerminal: () -> Void

    var body: some View {
        ControlRoomWrappingLayout(spacing: 6, rowSpacing: 2) {
            Text(ControlRoomText.answerFailed)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            ControlRoomTerminalLink(action: openTerminal)
        }
    }
}
