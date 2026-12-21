import AppKit
import Carbon.HIToolbox
import SwiftUI

/// How a card is answered: the close card with End Chat (OK on the failure) or Cancel (OK too), any other with its main
/// button or its Cancel.
nonisolated enum ControlRoomCloseCardAnswer: Equatable, Sendable {
    case confirm, cancel

    /// The card's keys (close dialog spec), by key on every layout: Return and the keypad's Enter confirm, Esc cancels;
    /// with ⌘, ⌥ or ⌃ held neither does, and no other key answers.
    static func matching(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> ControlRoomCloseCardAnswer? {
        guard modifiers.isDisjoint(with: [.command, .option, .control]) else { return nil }
        switch Int(keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter: return .confirm
        case kVK_Escape: return .cancel
        default: return nil
        }
    }

    /// ⌘↩, the main button's key on a card with fields, from any of them, a multi-line one included: ⌘ alone, by key.
    static func isCommandReturn(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        [kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(keyCode))
            && modifiers.intersection([.command, .option, .control, .shift]) == .command
    }
}

/// The close card's shapes and colors (artboard 0H), its shell's from `ControlRoomDialogCardMetrics`. Its colors are 0H's
/// on a dark window; on a light one, the system's (the canvas draws dark only).
nonisolated enum ControlRoomCloseCardMetrics {
    static let width: CGFloat = 560
    /// From the top of the area it lies over to the card's.
    static let top: CGFloat = 60
    static let cornerRadius = ControlRoomDialogCardMetrics.cornerRadius
    /// Between the card's rows: the header, the chat's box, the footnote, the buttons.
    static let rowSpacing = ControlRoomDialogCardMetrics.rowSpacing
    static let tileSize: CGFloat = 36
    static let tileRadius: CGFloat = 10
    static let boxRadius: CGFloat = 10
    static let buttonRadius: CGFloat = 8

    /// The card's width over an area `area` pt wide.
    static func width(in area: CGFloat) -> CGFloat {
        ControlRoomDialogCardMetrics.width(width, in: area)
    }

    /// The space between lines that makes a line of `size` pt text 1.5 times as tall as its size (0H's line height).
    static func lineSpacing(size: CGFloat) -> CGFloat {
        let font = NSFont.systemFont(ofSize: size)
        return max(0, size * 1.5 - (font.ascender - font.descender + font.leading))
    }

    static let background = ControlRoomDialogCardMetrics.background
    static let border = ControlRoomDialogCardMetrics.border
    /// The header's tile: `#3A1E1E`; the system red at 14 %.
    static let tile = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0x3A, 0x1E, 0x1E) : system(.systemRed, in: appearance).withAlphaComponent(0.14)
    }
    /// The tile's ×: `#FF6961`; the system red.
    static let tileSymbol = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0xFF, 0x69, 0x61) : system(.systemRed, in: appearance)
    }
    /// The title and the chat's line: 0H's text, `#ECECEE`; the label color.
    static let title = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0xEC, 0xEC, 0xEE) : system(.labelColor, in: appearance)
    }
    /// The message under the title: `#C7C7CC`; the secondary label color.
    static let message = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0xC7, 0xC7, 0xCC) : system(.secondaryLabelColor, in: appearance)
    }
    /// The chat's box: `#26272D`; the quaternary fill.
    static let box = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0x26, 0x27, 0x2D) : system(.quaternarySystemFill, in: appearance)
    }
    /// The footnote: `#98989D`; the secondary label color, which reads on a light window where a tertiary one does not.
    static let footnote = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0x98, 0x98, 0x9D) : system(.secondaryLabelColor, in: appearance)
    }
    /// Cancel's and OK's title: `#ECECEE`; the label color.
    static let buttonText = title
    /// Cancel's and OK's fill and line: 0H's `.btn`, white 10 % and 14 %, as the picker's button; black on a light window.
    static let cancelFill = ControlRoomPickerMetrics.buttonFill
    static let cancelBorder = ControlRoomPickerMetrics.buttonBorder
    /// End Chat's fill and line: `#C9342C`; the system red.
    static let destructive = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0xC9, 0x34, 0x2C) : system(.systemRed, in: appearance)
    }
    /// End Chat's title: `#ECECEE`; white on the light window's red.
    static let destructiveText = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0xEC, 0xEC, 0xEE) : .white
    }

    private static func isDark(_ appearance: NSAppearance) -> Bool {
        ControlRoomPaneMetrics.isDark(appearance)
    }

    private static func rgb(_ red: Int, _ green: Int, _ blue: Int) -> NSColor {
        ControlRoomPaneMetrics.rgb(red, green, blue)
    }

    private static func system(_ color: NSColor, in appearance: NSAppearance) -> NSColor {
        ControlRoomDialogCardMetrics.system(color, in: appearance)
    }
}

/// The card a pane's × asks with (close dialog spec, artboard 0H), on the shell every card shares: its red tile, "End
/// this chat?" with the reason and what ending does, the chat it ends in a box (its repository's tile, "repository ›
/// title", its state in its color), the footnote, then Cancel and End Chat; or, when tmux could not end a chat, the same
/// card saying so with OK alone. Its keys (Return, Esc) are the window's key monitor's; its buttons take clicks only.
/// VoiceOver finds one modal group named by its title. Titles are shown, never kept.
struct ControlRoomCloseCard: View {
    /// What the card is about.
    nonisolated enum Content: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
        /// The question, with the chat its pane's session runs now (`nil` when tmux lists none there).
        case confirm(ControlRoomCloseConfirmation, chat: ControlRoomTmuxChat?)
        /// tmux could not end the chat.
        case failed

        var description: String {
            switch self {
            case let .confirm(question, _): "confirm(pane \(question.slot + 1), \(question.reason))"
            case .failed: "failed"
            }
        }

        var customMirror: Mirror {
            switch self {
            case let .confirm(question, chat):
                Mirror(self, children: ["question": question, "chat": chat as Any], displayStyle: .enum)
            case .failed:
                Mirror(self, children: [], displayStyle: .enum)
            }
        }
    }

    /// The card's words, pure for tests. The chat's title is display-only: the description and the mirror leave it out.
    nonisolated struct Words: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
        let title: String
        /// The reason's sentence and what ending does (none on the failure).
        let message: String?
        /// The message with the footnote, as VoiceOver reads it.
        let spokenMessage: String?
        /// The chat it ends as its pane's header names it: its repository, its title ("new chat" without one), its state.
        let chat: ControlRoomPaneLook?
        let footnote: String?
        /// The trailing button, which Return presses: End Chat, or OK.
        let confirm: String
        /// The button before it, which Esc presses: Cancel; none on the failure, where Esc is OK.
        let cancel: String?
        /// End Chat is red.
        let isDestructive: Bool

        init(_ content: Content, now: Date) {
            switch content {
            case let .confirm(question, chat):
                title = ControlRoomText.paneCloseTitle
                message = ControlRoomText.paneCloseCardMessage(question.reason)
                spokenMessage = ControlRoomText.paneCloseMessage(question.reason)
                self.chat = chat.map { ControlRoomPaneLook.make(slot: question.slot, chat: $0, hasKeyboard: false, isRunning: true, now: now) }
                footnote = ControlRoomText.paneCloseFootnote
                confirm = ControlRoomText.paneCloseConfirm
                cancel = ControlRoomText.paneCloseCancel
                isDestructive = true
            case .failed:
                title = ControlRoomText.paneCloseFailed
                message = nil
                spokenMessage = nil
                chat = nil
                footnote = nil
                confirm = ControlRoomText.paneCloseFailedOK
                cancel = nil
                isDestructive = false
            }
        }

        var description: String {
            "ControlRoomCloseCard.Words(\(title))"
        }

        var customMirror: Mirror {
            Mirror(self, children: [
                "title": title, "message": message as Any, "chat": chat as Any, "footnote": footnote as Any,
                "confirm": confirm, "cancel": cancel as Any, "isDestructive": isDestructive,
            ], displayStyle: .struct)
        }
    }

    let content: Content
    let now: Date
    let onConfirm: () -> Void
    let onCancel: () -> Void

    private typealias Metrics = ControlRoomCloseCardMetrics

    /// What the window shows: the question while one waits, else a failure; `nil` when neither (no card).
    static func content(
        confirmation: ControlRoomCloseConfirmation?, failed: Bool, chats: [String: ControlRoomTmuxChat]
    ) -> Content? {
        if let confirmation {
            return .confirm(confirmation, chat: chats[confirmation.session])
        }
        return failed ? .failed : nil
    }

    var body: some View {
        let words = Words(content, now: now)
        ControlRoomDialogCard(
            label: words.title, width: Metrics.width, top: Metrics.top, canDismiss: true, onCancel: onCancel, onConfirm: onConfirm
        ) {
            HStack(alignment: .top, spacing: 12) {
                tile
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: words.title)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Color(nsColor: Metrics.title))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    if let message = words.message {
                        Text(verbatim: message)
                            .font(.system(size: 13))
                            .lineSpacing(Metrics.lineSpacing(size: 13))
                            .foregroundStyle(Color(nsColor: Metrics.message))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(words.spokenMessage ?? message)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let chat = words.chat {
                box(chat)
            }
            if let footnote = words.footnote {
                // VoiceOver reads it with the message.
                Text(verbatim: footnote)
                    .font(.system(size: 12))
                    .lineSpacing(Metrics.lineSpacing(size: 12))
                    .foregroundStyle(Color(nsColor: Metrics.footnote))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
            }
        } buttons: {
            if let cancel = words.cancel {
                ControlRoomCloseCardButton(title: cancel, isDestructive: false, action: onCancel)
            }
            ControlRoomCloseCardButton(title: words.confirm, isDestructive: words.isDestructive, action: onConfirm)
        }
    }

    /// 0H's tile: the red × on a dark red square.
    private var tile: some View {
        RoundedRectangle(cornerRadius: Metrics.tileRadius, style: .continuous)
            .fill(Color(nsColor: Metrics.tile))
            .frame(width: Metrics.tileSize, height: Metrics.tileSize)
            .overlay {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color(nsColor: Metrics.tileSymbol))
            }
            .accessibilityHidden(true)
    }

    /// The chat it ends, as the picker lists a chat: its repository's tile, "**repository** › title", its state in its
    /// color.
    private func box(_ chat: ControlRoomPaneLook) -> some View {
        HStack(spacing: 8) {
            ControlRoomTile(kind: .repository(chat.project), size: ControlRoomPickerMetrics.tileSize)
            Text("\(Text(verbatim: chat.project).fontWeight(.bold)) \(Text(verbatim: "› \(chat.title)").foregroundStyle(Color(nsColor: ControlRoomPickerMetrics.title)))")
                .foregroundStyle(Color(nsColor: Metrics.title))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !chat.state.isEmpty {
                Text(verbatim: chat.state)
                    .foregroundStyle(chat.stateTint.textStyle)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .font(.system(size: 12.5))
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: Metrics.boxRadius, style: .continuous).fill(Color(nsColor: Metrics.box)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([chat.project, chat.title, chat.state].filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

/// One of the card's buttons as 0H draws them: 13 pt, padded 6 × 14, radius 8, a 1 pt line; End Chat red. Clicks only:
/// the keyboard stays with the card, whose keys the window's monitor answers.
private struct ControlRoomCloseCardButton: View {
    let title: String
    let isDestructive: Bool
    let action: () -> Void

    private typealias Metrics = ControlRoomCloseCardMetrics

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.buttonRadius, style: .continuous)
        Button(action: action) {
            Text(verbatim: title)
                .font(.system(size: 13))
                .foregroundStyle(Color(nsColor: isDestructive ? Metrics.destructiveText : Metrics.buttonText))
                .lineLimit(1)
                .fixedSize()
                .padding(.vertical, 6)
                .padding(.horizontal, 14)
                .background(shape.fill(Color(nsColor: isDestructive ? Metrics.destructive : Metrics.cancelFill)))
                .overlay(shape.strokeBorder(Color(nsColor: isDestructive ? Metrics.destructive : Metrics.cancelBorder), lineWidth: 1))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focusable(false)
    }
}

/// A card's hold on the keyboard, the close card's and every other's, as the picker's field holds it (close dialog spec,
/// dialogs spec §3). The window takes the keyboard as the card comes up (`Holder.hold(in:by:)` with no holder: no view
/// has it then); once the card is drawn its `Holder` is the first responder, or one of the card's own fields is
/// (`isInCard`), and the holder takes the keyboard back whenever anything else takes it while the card shows. So no
/// pane's terminal, the composer or the list has it under the card, and no ⌘V or menu's Paste reaches one; a key that
/// still comes to the holder types nothing (the window's key monitor answers the card's keys before any view sees
/// them). Given back, the keyboard goes to what had it before when that was not a pane (the list, the composer), and
/// only while the card or the window still has it: the panes are the grid controller's to give it back to.
/// The holder is laid out as the card's background, never under the mouse; tests find the card by it.
struct ControlRoomCloseCardKeyboard: NSViewRepresentable {
    let onTakeKeyboard: (ControlRoomPickerKeyboard) -> Void

    final class Holder: NSView {
        var onTakeKeyboard: ((ControlRoomPickerKeyboard) -> Void)?
        /// Let go: it takes the keyboard no more.
        private var isDone = false
        /// Whether it took the keyboard once and handed its hold on.
        private var hasHeld = false
        private var watch: NSKeyValueObservation?

        override var acceptsFirstResponder: Bool {
            true
        }

        /// Types nothing, and no beep.
        override func keyDown(with event: NSEvent) {}

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            watch = nil
            guard let window else { return }
            takeKeyboardSoon()
            watch = window.observe(\.firstResponder, options: [.new]) { [weak self] window, _ in
                MainActor.assumeIsolated {
                    self?.firstResponderChanged(in: window)
                }
            }
        }

        /// Something took the keyboard while the card shows (a list's focus coming back after an update of its own, a
        /// terminal's late focus request): the card takes it back, unless it was one of the card's own fields.
        private func firstResponderChanged(in window: NSWindow) {
            guard !isDone, self.window === window, window.firstResponder !== self else { return }
            takeKeyboardSoon()
        }

        /// After the current update: the picker the card closed lets go of the keyboard in it, and a view the window
        /// is updating is not taken from midway. A field of the card that has the keyboard keeps it.
        private func takeKeyboardSoon() {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isDone, let window = self.window, window.firstResponder !== self else { return }
                if !self.hasHeld {
                    self.hasHeld = true
                    self.onTakeKeyboard?(Self.hold(in: window, by: self))
                } else if !Self.isInCard(window.firstResponder, of: window) {
                    window.makeFirstResponder(self)
                }
            }
        }

        /// Takes `window`'s keyboard for the card: `holder` becomes the first responder unless a field of the card is, or,
        /// without a holder, nothing (the window itself) does. The hold lets go, or gives the keyboard back to what had it
        /// (a view that is not a pane's terminal; a field's editor stands for its field) while the card or the window still
        /// has it.
        static func hold(in window: NSWindow, by holder: Holder?) -> ControlRoomPickerKeyboard {
            let isInCard = isInCard(window.firstResponder, of: window)
            let previous = isInCard ? nil : giveBackTarget(window.firstResponder)
            if let holder {
                if !isInCard { window.makeFirstResponder(holder) }
            } else if !holdsKeyboard(window.firstResponder, in: window) {
                window.makeFirstResponder(nil)
            }
            return ControlRoomPickerKeyboard(
                release: { [weak holder] in holder?.isDone = true },
                giveBack: { [weak holder, weak window, weak previous] in
                    holder?.isDone = true
                    guard let window, let previous, previous.window === window,
                          holdsKeyboard(window.firstResponder, in: window) else { return }
                    window.makeFirstResponder(previous)
                }
            )
        }

        /// Whether `responder` is the card's (a holder, a view of the card, or the window itself with no view first
        /// responder): nothing a key or a menu's command reaches there types into a chat, the composer or the list.
        static func holdsKeyboard(_ responder: NSResponder?, in window: NSWindow) -> Bool {
            responder == nil || responder === window || responder is Holder || isInCard(responder, of: window)
        }

        /// Whether `responder` is a view of the card `window` shows: a field, or a field's editor, which lies in its field.
        /// SwiftUI keeps the card's views beside those under it, in the order they are drawn, so the card's are the ones
        /// between its holder, drawn first, and its front marker, drawn last. Position says nothing: a pane can lie wholly
        /// under a card. Neither does order alone: the list's column comes after the card's.
        static func isInCard(_ responder: NSResponder?, of window: NSWindow) -> Bool {
            guard let view = responder as? NSView, let content = window.contentView, view.isDescendant(of: content) else { return false }
            var isInside = false
            func visit(_ current: NSView) -> Bool? {
                if current === view { return isInside }
                if current is Holder { isInside = true }
                if current is ControlRoomCardFront.Marker { isInside = false }
                for subview in current.subviews {
                    if let found = visit(subview) { return found }
                }
                return nil
            }
            return visit(content) ?? false
        }

        /// Tab in a card with fields: the keyboard goes to the next of the card's controls (the one before, with ⇧),
        /// round from the last to the first, in the window's own key view loop with every view outside the card passed
        /// over. From no control of the card, to its first (its last). In a card without any it stays.
        static func moveKeyboard(in window: NSWindow, forward: Bool) {
            let current = window.firstResponder
            let start: NSView? = if isInCard(current, of: window) {
                fieldView(current)
            } else {
                window.contentView.flatMap(holder)
            }
            // The loop is made only when AppKit next needs it: a card that just opened may not be in it yet.
            window.recalculateKeyViewLoop()
            var passed: Set<ObjectIdentifier> = []
            var next = start
            while let view = next, passed.insert(ObjectIdentifier(view)).inserted {
                next = forward ? view.nextValidKeyView : view.previousValidKeyView
                if let next, next !== start, isInCard(next, of: window) {
                    window.makeFirstResponder(next)
                    // Past the fold of a card that scrolls; a multi-line field with the scroll view of its own.
                    let own = next.enclosingScrollView.flatMap { $0.documentView === next ? $0 : nil }
                    let shown = own ?? next
                    shown.scrollToVisible(shown.bounds)
                    return
                }
            }
        }

        private static func holder(in view: NSView) -> Holder? {
            view as? Holder ?? view.subviews.lazy.compactMap(holder).first
        }

        /// The view `responder` stands for: a field for its editor.
        private static func fieldView(_ responder: NSResponder?) -> NSView? {
            if let editor = responder as? NSTextView, editor.isFieldEditor {
                return editor.delegate as? NSView
            }
            return responder as? NSView
        }

        /// What the keyboard goes back to: a view that is not a pane's terminal; a field's editor stands for its field.
        static func giveBackTarget(_ responder: NSResponder?) -> NSView? {
            guard let view = fieldView(responder), !(view is ControlRoomTerminal), !(view is Holder) else { return nil }
            return view
        }
    }

    func makeNSView(context: Context) -> Holder {
        let holder = Holder()
        holder.setAccessibilityElement(false)
        return holder
    }

    func updateNSView(_ holder: Holder, context: Context) {
        holder.onTakeKeyboard = onTakeKeyboard
    }
}
