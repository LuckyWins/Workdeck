import AppKit
import Carbon.HIToolbox
import SwiftUI

/// The colors of a card's fields and choices (artboards 0C, 0F and 0E draw them alike): the artboards' on a dark window,
/// on a light one the system's.
nonisolated enum ControlRoomChoiceMetrics {
    static let radius: CGFloat = 10
    static let fieldRadius: CGFloat = 8
    static let spacing: CGFloat = 8
    static let barHeight: CGFloat = 4
    /// What cannot be picked: dimmed, its line still read (it says why).
    static let dimmed: Double = 0.55

    /// A choice's line: `#34353B`; the separator.
    static let border = ControlRoomDialogCardMetrics.color(0x34, 0x35, 0x3B, light: .separatorColor)
    /// The picked one: `#0A84FF` at 16 % with a `#2F4F7A` line; the system blue at 16 % and 45 %.
    static let picked = NSColor(name: nil) { appearance in
        (ControlRoomPaneMetrics.isDark(appearance) ? ControlRoomPaneMetrics.rgb(0x0A, 0x84, 0xFF) : systemBlue(in: appearance)).withAlphaComponent(0.16)
    }
    static let pickedBorder = NSColor(name: nil) { appearance in
        ControlRoomPaneMetrics.isDark(appearance) ? ControlRoomPaneMetrics.rgb(0x2F, 0x4F, 0x7A) : systemBlue(in: appearance).withAlphaComponent(0.45)
    }
    /// The bar's track: `#3A3B42`; black 10 %.
    static let track = ControlRoomPickerMetrics.divider
    /// The bar from 80 % and at 100 %.
    static let high = ControlRoomDialogCardMetrics.color(0xFF, 0x9F, 0x0A, light: .systemOrange)
    static let full = ControlRoomDialogCardMetrics.color(0xFF, 0x45, 0x3A, light: .systemRed)
    /// A link in a card and under the pointer: `#4DA3FF` and `#7DBBFF`; the system's link color.
    static let link = ControlRoomDialogCardMetrics.color(0x4D, 0xA3, 0xFF, light: .linkColor)
    static let linkHovered = ControlRoomDialogCardMetrics.color(0x7D, 0xBB, 0xFF, light: .linkColor)
    /// What went wrong, as text: the close card's red, `#FF6961`; the system red.
    static let error = ControlRoomDialogCardMetrics.color(0xFF, 0x69, 0x61, light: .systemRed)

    private static func systemBlue(in appearance: NSAppearance) -> NSColor {
        ControlRoomDialogCardMetrics.system(.systemBlue, in: appearance)
    }
}

/// A choice of a card as the keyboard and VoiceOver have it, laid over the SwiftUI button that draws it and takes its
/// clicks: a stop of Tab, which goes through AppKit's views only (`ControlRoomCardKeyboard.Holder.moveKeyboard`), where
/// Space picks it, and a radio button (a button, with `isPicked` nil) that VoiceOver reads as selected or not. Return
/// stays the card's main button. A click leaves the keyboard where it is, as every click in Control Room's cards does.
/// A choice can take the keyboard itself, as a field does (`takesKeyboard`, `onTookKeyboard`): in a card without fields
/// the one picked at first, and the one ↑↓ (`onMove`) pick.
struct ControlRoomCardStop: NSViewRepresentable {
    /// What VoiceOver reads.
    let label: String
    /// `nil` for a button, which picks nothing.
    var isPicked: Bool?
    /// A checkbox, `isPicked` while it is on.
    var isCheckbox = false
    var isEnabled = true
    var takesKeyboard = false
    var onTookKeyboard: () -> Void = {}
    /// ↑ (-1) and ↓ (1), also while it cannot be picked any more.
    var onMove: ((Int) -> Void)?
    let onFocusChange: (Bool) -> Void
    let action: () -> Void

    final class Stop: NSView {
        var isEnabled = true
        var action: (() -> Void)?
        var onMove: ((Int) -> Void)?
        var onFocusChange: ((Bool) -> Void)?
        var focusesInWindow: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, let focus = focusesInWindow else { return }
            focusesInWindow = nil
            focus()
        }

        override var acceptsFirstResponder: Bool {
            isEnabled
        }

        /// Whatever Full Keyboard Access says, as the card's fields are: the card's keys are the only way through it.
        override var canBecomeKeyView: Bool {
            isEnabled && window != nil && !isHiddenOrHasHiddenAncestor
        }

        override func becomeFirstResponder() -> Bool {
            onFocusChange?(true)
            return true
        }

        override func resignFirstResponder() -> Bool {
            onFocusChange?(false)
            return true
        }

        /// Space, once however long it is held, and ↑↓; any other key types nothing, and no beep.
        override func keyDown(with event: NSEvent) {
            if event.charactersIgnoringModifiers == " ", !event.isARepeat {
                press()
            } else if event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) {
                switch Int(event.keyCode) {
                case kVK_UpArrow: onMove?(-1)
                case kVK_DownArrow: onMove?(1)
                default: break
                }
            }
        }

        override func accessibilityPerformPress() -> Bool {
            press()
        }

        @discardableResult
        private func press() -> Bool {
            guard isEnabled, let action else { return false }
            action()
            return true
        }

        /// The clicks are the button's under it.
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }

    final class Coordinator {
        /// `takesKeyboard` as last seen: the keyboard is taken as it turns on.
        var tookKeyboard = false
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> Stop {
        let stop = Stop()
        stop.setAccessibilityElement(true)
        return stop
    }

    func updateNSView(_ stop: Stop, context: Context) {
        stop.isEnabled = isEnabled
        stop.action = action
        stop.onMove = onMove
        stop.onFocusChange = onFocusChange
        stop.setAccessibilityLabel(label)
        stop.setAccessibilityEnabled(isEnabled)
        stop.setAccessibilityRole(isPicked == nil ? .button : isCheckbox ? .checkBox : .radioButton)
        stop.setAccessibilityValue(isPicked.map { $0 ? 1 : 0 })
        let turnedOn = takesKeyboard && !context.coordinator.tookKeyboard
        context.coordinator.tookKeyboard = takesKeyboard
        guard turnedOn else { return }
        // Not while SwiftUI updates the view: both change what the card shows.
        let focus = { [weak stop, onTookKeyboard] in
            DispatchQueue.main.async {
                guard let stop, let window = stop.window else { return }
                window.makeFirstResponder(stop)
                // Past the fold of a card that scrolls.
                stop.scrollToVisible(stop.bounds)
                onTookKeyboard()
            }
        }
        if stop.window == nil {
            stop.focusesInWindow = focus
        } else {
            focus()
        }
    }
}

/// One of several to choose from, as the artboards' cards: a title over a quieter line, and for an account its bar;
/// tinted blue once picked, dimmed when it cannot be. Without `onPick` it is only shown, and no stop of Tab.
struct ControlRoomChoiceCard: View {
    let title: String
    let note: String
    /// The title for VoiceOver, without its symbol.
    var spokenTitle: String?
    /// Shown under the resting pointer: the whole of a title that a narrow card can cut. None for a title of Workdeck's own.
    var help = ""
    let isPicked: Bool
    /// Whether it can be picked at all; dimmed when not.
    var isOffered = true
    /// Whether it takes a pick now.
    var isEnabled = true
    /// How much of the account is used.
    var usage: AccountChoice?
    var onPick: (() -> Void)?

    @State private var hasKeyboard = false

    private typealias Metrics = ControlRoomChoiceMetrics

    var body: some View {
        choice.help(help)
    }

    @ViewBuilder
    private var choice: some View {
        if let onPick {
            Button(action: onPick) { card }
                .buttonStyle(ControlRoomCardPressStyle())
                .focusable(false)
                .disabled(!isOffered || !isEnabled)
                .accessibilityHidden(true)
                .overlay {
                    ControlRoomCardStop(
                        label: spoken, isPicked: isPicked, isEnabled: isOffered && isEnabled, onFocusChange: { hasKeyboard = $0 }, action: onPick
                    )
                }
        } else {
            card
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spoken)
                .accessibilityAddTraits(isPicked ? .isSelected : [])
        }
    }

    private var spoken: String {
        [spokenTitle ?? title, note].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous)
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(nsColor: ControlRoomDialogCardMetrics.text))
            // One line even while there is nothing to say yet, so the card keeps its height.
            Text(verbatim: note.isEmpty ? " " : note)
                .font(.system(size: 11))
                .foregroundStyle(Color(nsColor: ControlRoomDialogCardMetrics.note))
            if let usage, let percent = usage.usedPercent {
                ControlRoomUsageBar(share: percent / 100, level: usage.level)
                    .padding(.top, 3)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.9)
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(shape.fill(Color(nsColor: isPicked ? Metrics.picked : ControlRoomDialogCardMetrics.box)))
        .overlay(shape.strokeBorder(Color(nsColor: isPicked ? Metrics.pickedBorder : Metrics.border), lineWidth: 1))
        .modifier(ControlRoomChoiceFocus(isOn: hasKeyboard, radius: Metrics.radius))
        .contentShape(shape)
        .opacity(isOffered ? 1 : Metrics.dimmed)
    }
}

/// The line of what has the keyboard in a card: blue, as a field's.
struct ControlRoomChoiceFocus: ViewModifier {
    let isOn: Bool
    let radius: CGFloat

    func body(content: Content) -> some View {
        content.overlay {
            if isOn {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color(nsColor: ControlRoomDialogCardMetrics.blue), lineWidth: 1.5)
            }
        }
    }
}

/// How much of an account is used: blue, orange from 80 %, red at 100 %.
struct ControlRoomUsageBar: View {
    let share: Double
    let level: AccountChoice.Level
    var height = ControlRoomChoiceMetrics.barHeight
    var radius: CGFloat = 2

    var body: some View {
        let color = switch level {
        case .normal: ControlRoomDialogCardMetrics.blue
        case .high: ControlRoomChoiceMetrics.high
        case .full: ControlRoomChoiceMetrics.full
        }
        GeometryReader { space in
            RoundedRectangle(cornerRadius: radius)
                .fill(Color(nsColor: color))
                .frame(width: space.size.width * min(max(share, 0), 1))
        }
        .frame(height: height)
        .background(RoundedRectangle(cornerRadius: radius).fill(Color(nsColor: ControlRoomChoiceMetrics.track)))
        .accessibilityHidden(true)
    }
}

/// Choices side by side, each as wide as the others and as tall as the tallest of its row; more rows once they would be
/// narrower than an account's limits need.
nonisolated struct ControlRoomChoiceRow: Layout {
    static let narrowest: CGFloat = 110

    /// Cards in one row take a taller height they are proposed; the Mac row and the limit card stay as tall as their text.
    var fillsHeight = false

    static func columns(for count: Int, in width: CGFloat) -> Int {
        let spacing = ControlRoomChoiceMetrics.spacing
        return max(1, min(count, Int((width + spacing) / (narrowest + spacing))))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? CGFloat(subviews.count) * (Self.narrowest + ControlRoomChoiceMetrics.spacing)
        let heights = rows(subviews, in: width, proposedHeight: proposal.height).map(\.height)
        return CGSize(width: width, height: heights.reduce(0, +) + CGFloat(max(0, heights.count - 1)) * ControlRoomChoiceMetrics.spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews, in: bounds.width, proposedHeight: bounds.height) {
            var x = bounds.minX
            for index in row.items {
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: row.width, height: row.height))
                x += row.width + ControlRoomChoiceMetrics.spacing
            }
            y += row.height + ControlRoomChoiceMetrics.spacing
        }
    }

    private func rows(_ subviews: Subviews, in width: CGFloat, proposedHeight: CGFloat?) -> [(items: Range<Int>, width: CGFloat, height: CGFloat)] {
        guard !subviews.isEmpty else { return [] }
        let columns = Self.columns(for: subviews.count, in: width)
        let taller = fillsHeight && columns == subviews.count && proposedHeight?.isFinite == true ? proposedHeight : nil
        let each = max(0, (width - CGFloat(columns - 1) * ControlRoomChoiceMetrics.spacing) / CGFloat(columns))
        return stride(from: 0, to: subviews.count, by: columns).map { first in
            let items = first..<min(first + columns, subviews.count)
            let height = items.map { subviews[$0].sizeThatFits(ProposedViewSize(width: each, height: nil)).height }.max() ?? 0
            return (items, each, max(height, taller ?? 0))
        }
    }
}

/// One line of a card's radio buttons, as the artboard's; `detail` follows its label.
struct ControlRoomRadioLine<Detail: View>: View {
    let title: String
    /// `detail` as VoiceOver reads it after the title.
    var spokenDetail = ""
    let isPicked: Bool
    let isEnabled: Bool
    let onPick: () -> Void
    @ViewBuilder let detail: Detail

    /// From the line's leading edge to its title, where a note under it starts too.
    static var indent: CGFloat { 29 }

    @State private var hasKeyboard = false

    var body: some View {
        Button(action: onPick) {
            HStack(spacing: 0) {
                mark
                    .frame(width: Self.indent, alignment: .leading)
                Text(verbatim: title)
                    .foregroundStyle(Color(nsColor: ControlRoomDialogCardMetrics.text))
                    .fixedSize()
                detail
                    .padding(.leading, 8)
            }
            .font(.system(size: 13))
            .padding(.vertical, 2)
            .padding(.trailing, 6)
            .modifier(ControlRoomChoiceFocus(isOn: hasKeyboard, radius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(ControlRoomCardPressStyle())
        .focusable(false)
        .disabled(!isEnabled)
        .accessibilityHidden(true)
        .overlay {
            ControlRoomCardStop(
                label: spokenDetail.isEmpty ? title : "\(title), \(spokenDetail)", isPicked: isPicked, isEnabled: isEnabled,
                onFocusChange: { hasKeyboard = $0 }, action: onPick
            )
        }
    }

    private var mark: some View {
        ZStack {
            if isPicked {
                Circle().fill(Color(nsColor: ControlRoomDialogCardMetrics.blue))
                Circle().fill(.white).frame(width: 5, height: 5)
            } else {
                Circle().fill(Color(nsColor: ControlRoomDialogCardMetrics.box))
                Circle().strokeBorder(Color(nsColor: ControlRoomDialogCardMetrics.note), lineWidth: 1)
            }
        }
        .frame(width: 14, height: 14)
        .padding(.leading, 5)
    }
}

/// A several-line field of a card for words an agent gets as they are typed: an AppKit text view, `lines` tall, then
/// scrolling, with none of the system's quotes, dashes, replacements or corrections. Return is its line break (the
/// window's keys tell it by its being a text view), Tab the card's next control. It is as its box is: the text's margins
/// are its own, so a click in them is in the field.
struct ControlRoomCardMessage: NSViewRepresentable {
    static let font = NSFont.systemFont(ofSize: 13)
    static let margin = NSSize(width: 10, height: 7)

    let text: String
    let placeholder: String
    let label: String
    var lines = 3
    let isEnabled: Bool
    let onChange: (String) -> Void
    let onFocusChange: (Bool) -> Void

    static func height(lines: Int) -> CGFloat {
        ceil(NSLayoutManager().defaultLineHeight(for: font)) * CGFloat(lines) + 2 * margin.height
    }

    final class Field: NSTextView {
        var onChange: ((String) -> Void)?
        var onFocusChange: ((Bool) -> Void)?
        var placeholder = ""

        /// What an input method composes counts as typed, and what a cancelled composition took away as gone: no other
        /// notification tells of either.
        override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
            super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
            changed()
        }

        override func unmarkText() {
            super.unmarkText()
            changed()
        }

        override func didChangeText() {
            super.didChangeText()
            changed()
        }

        private func changed() {
            needsDisplay = true
            onChange?(string)
        }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            onFocusChange?(true)
            return true
        }

        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            onFocusChange?(false)
            return true
        }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            guard string.isEmpty else { return }
            (placeholder as NSString).draw(
                at: CGPoint(x: textContainerInset.width, y: textContainerInset.height),
                withAttributes: [.font: ControlRoomCardMessage.font, .foregroundColor: NSColor.placeholderTextColor]
            )
        }
    }

    /// Its undo is its own: the window's would keep the steps of a card that is gone.
    final class Coordinator: NSObject, NSTextViewDelegate {
        private let undo = UndoManager()

        func undoManager(for view: NSTextView) -> UndoManager? {
            undo
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let field = Field(frame: .zero)
        field.delegate = context.coordinator
        field.isRichText = false
        field.importsGraphics = false
        field.allowsUndo = true
        field.drawsBackground = false
        field.font = Self.font
        field.textColor = ControlRoomDialogCardMetrics.text
        field.insertionPointColor = ControlRoomDialogCardMetrics.text
        field.textContainerInset = Self.margin
        field.textContainer?.lineFragmentPadding = 0
        field.textContainer?.widthTracksTextView = true
        field.isVerticallyResizable = true
        field.isHorizontallyResizable = false
        field.autoresizingMask = [.width]
        field.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        field.isContinuousSpellCheckingEnabled = false
        field.isGrammarCheckingEnabled = false
        ControlRoomPlainLineField.makePlain(field)
        field.setAccessibilityLabel(label)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = field
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let field = scroll.documentView as? Field else { return }
        field.onChange = onChange
        field.onFocusChange = onFocusChange
        field.placeholder = placeholder
        field.setAccessibilityPlaceholderValue(placeholder)
        // Off, it keeps the keyboard and types nothing.
        field.isEditable = isEnabled
        if field.string != text, !field.hasMarkedText() {
            field.string = text
            field.needsDisplay = true
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 200, height: Self.height(lines: lines))
    }
}

/// What went wrong, in a card's red, to be selected and copied: it can hold the path of a worktree that was left. An AppKit
/// label, whose selection lies in the window's field editor, so the card's keys go on from it as from a one-line field:
/// Return is the main button, Esc cancels and Tab goes to a control, while the label is no stop of Tab itself.
struct ControlRoomCardError: NSViewRepresentable {
    /// Room for git's reason (`GitCheckout.maxReason`) and the sentence that names what is left.
    static let lines = 10

    let text: String

    final class Label: NSTextField {
        override var canBecomeKeyView: Bool {
            false
        }
    }

    func makeNSView(context: Context) -> Label {
        let label = Label(wrappingLabelWithString: text)
        label.isSelectable = true
        label.focusRingType = .none
        label.font = .systemFont(ofSize: 12)
        label.textColor = ControlRoomChoiceMetrics.error
        label.maximumNumberOfLines = Self.lines
        label.cell?.truncatesLastVisibleLine = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    func updateNSView(_ label: Label, context: Context) {
        if label.stringValue != text {
            label.stringValue = text
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView label: Label, context: Context) -> CGSize? {
        let width = max(1, min(proposal.width ?? 400, 10_000))
        label.preferredMaxLayoutWidth = width
        return CGSize(width: width, height: label.intrinsicContentSize.height)
    }
}
