import AppKit
import SwiftUI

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
    /// The title and the chat's line.
    static let title = ControlRoomDialogCardMetrics.text
    /// The message under the title: `#C7C7CC`; the secondary label color.
    static let message = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0xC7, 0xC7, 0xCC) : system(.secondaryLabelColor, in: appearance)
    }
    /// The chat's box.
    static let box = ControlRoomDialogCardMetrics.box
    static let footnote = ControlRoomDialogCardMetrics.note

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
/// title", its state in its color), the footnote, then Cancel and End Chat; or, when tmux could not end a chat or a past one
/// (named in the same box) did not go on, the same card saying so with OK alone. Its keys (Return, Esc) are the window's
/// key monitor's; its buttons take clicks only.
/// VoiceOver finds one modal group named by its title. Titles are shown, never kept.
struct ControlRoomCloseCard: View {
    /// What the card is about.
    nonisolated enum Content: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
        /// The question, with the chat its pane's session runs now (`nil` when tmux lists none there).
        case confirm(ControlRoomCloseConfirmation, chat: ControlRoomTmuxChat?)
        /// tmux could not end the chat.
        case failed
        /// A chat that ended could not be continued (past chats spec §3).
        case notContinued(ControlRoomContinueFailure)

        var description: String {
            switch self {
            case let .confirm(question, _): "confirm(pane \(question.slot + 1), \(question.reason))"
            case .failed: "failed"
            case let .notContinued(failure): "notContinued(\(failure.error))"
            }
        }

        var customMirror: Mirror {
            switch self {
            case let .confirm(question, chat):
                Mirror(self, children: ["question": question, "chat": chat as Any], displayStyle: .enum)
            case .failed:
                Mirror(self, children: [], displayStyle: .enum)
            case let .notContinued(failure):
                Mirror(self, children: ["error": failure.error], displayStyle: .enum)
            }
        }
    }

    /// The card's words, pure for tests. The chat's title is display-only: the description and the mirror leave it out.
    nonisolated struct Words: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
        let title: String
        /// The reason's sentence and what ending does, or why the chat did not go on; none when it could not be ended.
        let message: String?
        /// The message with the footnote, as VoiceOver reads it.
        let spokenMessage: String?
        /// The chat it ends as its pane's header names it: its repository, its title ("new chat" without one), its state. Or
        /// the one that did not go on, without a state.
        let chat: ControlRoomPaneLook?
        /// Where the chat can go on; none for Codex's, which go on in neither.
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
                footnote = chat?.chat.agent == .codex ? nil : ControlRoomText.paneCloseFootnote
                spokenMessage = footnote == nil ? message : ControlRoomText.paneCloseMessage(question.reason)
                self.chat = chat.map { ControlRoomPaneLook.make(slot: question.slot, chat: $0, hasKeyboard: false, isRunning: true, now: now) }
                confirm = ControlRoomText.paneCloseConfirm
                cancel = ControlRoomText.paneCloseCancel
                isDestructive = true
            case .failed, .notContinued:
                if case let .notContinued(failure) = content {
                    title = ControlRoomText.notContinued
                    message = failure.error.message
                    chat = failure.chat.map {
                        ControlRoomPaneLook(
                            slot: 0, project: $0.project, title: $0.title, account: "", state: "", stateTint: .secondary, border: .plain,
                            isEnded: true
                        )
                    }
                } else {
                    title = ControlRoomText.paneCloseFailed
                    message = nil
                    chat = nil
                }
                spokenMessage = message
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

    /// What the window shows: the question while one waits, else a failure, `failed` first; `nil` when neither (no card).
    static func content(
        confirmation: ControlRoomCloseConfirmation?, failed: Bool, notContinued: ControlRoomContinueFailure? = nil,
        chats: [String: ControlRoomTmuxChat]
    ) -> Content? {
        if let confirmation {
            return .confirm(confirmation, chat: chats[confirmation.session])
        }
        return failed ? .failed : notContinued.map(Content.notContinued)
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
                ControlRoomCardButton(title: cancel, action: onCancel)
            }
            ControlRoomCardButton(title: words.confirm, kind: words.isDestructive ? .destructive : .plain, action: onConfirm)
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
