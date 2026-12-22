import AppKit
import SwiftUI

/// Puts text a card offers to copy on the pasteboard, on the click of its button only; a test takes it itself.
///
/// Equal by who takes the text, not by its closure, as `ControlRoomMarkdown` is.
struct ControlRoomCopy: Equatable {
    static let pasteboard = ControlRoomCopy(taker: ObjectIdentifier(NSPasteboard.self)) { text in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private let taker: ObjectIdentifier
    private let copy: (String) -> Void

    init(taker: ObjectIdentifier, _ copy: @escaping (String) -> Void) {
        self.taker = taker
        self.copy = copy
    }

    static func == (lhs: ControlRoomCopy, rhs: ControlRoomCopy) -> Bool {
        lhs.taker == rhs.taker
    }

    func callAsFunction(_ text: String) {
        copy(text)
    }
}

extension EnvironmentValues {
    @Entry var controlRoomCopy = ControlRoomCopy.pasteboard
}

/// The colors of the limit card (artboard 0F) beside those every card shares: its own on a dark window, on a light one the
/// system's.
nonisolated enum ControlRoomLimitCardMetrics {
    static let width: CGFloat = 600
    static let top: CGFloat = 60

    /// The header's tile: `#3A2A12`; the system orange at 16 %.
    static let tile = NSColor(name: nil) { appearance in
        ControlRoomPaneMetrics.isDark(appearance)
            ? ControlRoomPaneMetrics.rgb(0x3A, 0x2A, 0x12)
            : ControlRoomDialogCardMetrics.system(.systemOrange, in: appearance).withAlphaComponent(0.16)
    }
    /// Its flag: `#FF9F0A`, as a bar from 80 % on.
    static let symbol = ControlRoomChoiceMetrics.high
    /// The section's caption and a radio button's ring: `#8E8E93`; the secondary label color.
    static let caption = ControlRoomDialogCardMetrics.color(0x8E, 0x8E, 0x93, light: .secondaryLabelColor)
}

/// The card of a chat at its plan limit (dialogs spec §5, artboard 0F) on the shell every card shares: which limit and when
/// it resets, the accounts to continue the chat with, what Continue does, whether the project's new chats follow, then,
/// over "Wait for the reset" and "Continue on work", what is lost with the terminal or why Continue failed. It opens from
/// the chat's marks only. The picked account has the keyboard as it opens: ↑↓ move among those that can be picked, Return
/// is Continue, Esc waits. While the chat moves nothing here changes and it stays; then it closes, and one that failed says
/// why. Once the chat has ended only the reason, its command and Close are left, and no slip closes it.
struct ControlRoomLimitCard: View {
    let model: LimitSwitchModel
    let dialogs: ControlRoomDialogs

    /// The account whose choice is to take the keyboard.
    @State private var takesKeyboard: String?
    @State private var defaultHasKeyboard = false
    @State private var copyHasKeyboard = false
    @Environment(\.controlRoomCopy) private var copy

    private typealias Metrics = ControlRoomDialogCardMetrics
    private typealias Words = ControlRoomText

    init(model: LimitSwitchModel, dialogs: ControlRoomDialogs) {
        self.model = model
        self.dialogs = dialogs
        _takesKeyboard = State(initialValue: model.picked)
    }

    var body: some View {
        // The time left and a reset that passes.
        TimelineView(.everyMinute) { _ in card(now: model.now) }
            .onChange(of: model.error) { _, error in
                if let error { AccessibilityNotification.Announcement(error).post() }
            }
            .onChange(of: model.caution) { _, caution in
                if let caution { AccessibilityNotification.Announcement(Words.limitCaution(caution)).post() }
            }
    }

    private func card(now: Date) -> some View {
        let title = Words.limitReached(model.limit)
        return ControlRoomDialogCard(
            label: title, width: ControlRoomLimitCardMetrics.width, top: ControlRoomLimitCardMetrics.top,
            canDismiss: !model.isMoving && !model.hasEnded, onCancel: cancel, onConfirm: `continue`
        ) {
            header(title, now: now)
            if !model.hasEnded {
                accounts(now: now)
                if let picked = model.picked {
                    steps(to: picked)
                    defaultLine(for: picked)
                }
            }
        } buttons: {
            VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                // With the buttons, which stay when the rows scroll: they come up as Continue is pressed.
                if let error = model.error {
                    VStack(alignment: .leading, spacing: 8) {
                        ControlRoomCardError(text: error)
                        if let command = model.command { commandBox(command) }
                    }
                }
                if let caution = model.caution, model.picked != nil, !model.hasEnded {
                    Text(verbatim: Words.limitCaution(caution))
                        .foregroundStyle(ControlRoomTint.orange.textStyle)
                        .modifier(ControlRoomLimitCardText())
                }
                HStack(spacing: Metrics.buttonSpacing) {
                    ControlRoomCardButton(
                        title: model.hasEnded || model.hasReset ? Words.limitClose : Words.limitWait, isEnabled: !model.isMoving, action: cancel
                    )
                    if !model.hasEnded {
                        ControlRoomCardButton(
                            title: Words.limitContinue(on: model.picked), kind: .main, isEnabled: model.canContinue,
                            progress: model.isMoving ? Words.limitMoving : nil, action: `continue`
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    // MARK: What its buttons do

    private func cancel() {
        guard !model.isMoving else { return }
        dialogs.close()
    }

    /// Closes the card once the chat runs on the other account; its pane has asked for the keyboard then and gets it.
    private func `continue`() {
        guard model.canContinue else { return }
        let opening = dialogs.openings
        // At once: the accounts are off before the next key comes.
        Task.immediate {
            if await model.continue() {
                dialogs.close(opening: opening)
            }
        }
    }

    private func pick(_ account: String) {
        model.picked = account
    }

    /// The keyboard goes along, from any of the card's controls.
    private func move(by offset: Int) {
        guard model.canContinue else { return }
        model.movePick(by: offset)
        takesKeyboard = model.picked
    }

    // MARK: Its rows

    private func header(_ title: String, now: Date) -> some View {
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: ControlRoomCloseCardMetrics.tileRadius, style: .continuous)
                .fill(Color(nsColor: ControlRoomLimitCardMetrics.tile))
                .frame(width: ControlRoomCloseCardMetrics.tileSize, height: ControlRoomCloseCardMetrics.tileSize)
                .overlay {
                    Image(systemName: "flag.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color(nsColor: ControlRoomLimitCardMetrics.symbol))
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Color(nsColor: Metrics.text))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                message(now: now)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// "**Workdeck › Review screen** stopped mid-task. The limit resets at 21:40 (in 1 h 20 min)."
    private func message(now: Date) -> some View {
        let chat = Words.chat(project: model.chat.project, title: Words.chatName(model.chat.title))
        let reset = model.hasReset ? Words.limitReset(now, now: now) : Words.limitReset(model.limit.resetsAt, now: now)
        let rest = [Words.limitState(isMidTask: model.limit.stoppedMidTask), reset].compactMap(\.self).joined(separator: " ")
        return Text("\(strong(chat)) \(Text(verbatim: rest))")
            .font(.system(size: 13))
            .lineSpacing(ControlRoomCloseCardMetrics.lineSpacing(size: 13))
            .foregroundStyle(Color(nsColor: ControlRoomCloseCardMetrics.message))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func strong(_ text: String) -> Text {
        Text(verbatim: text).bold().foregroundStyle(Color(nsColor: Metrics.text))
    }

    private func accounts(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: Words.limitAccounts.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.66)
                .foregroundStyle(Color(nsColor: ControlRoomLimitCardMetrics.caption))
                .accessibilityLabel(Words.limitAccounts)
                .accessibilityAddTraits(.isHeader)
            ForEach(model.choices) { choice in
                let isOwn = choice.name == model.chat.account
                ControlRoomLimitAccountRow(
                    account: choice, note: Words.limitAccount(shown(choice, isOwn: isOwn), isOwn: isOwn, now: now),
                    isPicked: choice.name == model.picked, isOffered: model.canPick(choice), isEnabled: !model.isMoving,
                    takesKeyboard: takesKeyboard == choice.name, onTookKeyboard: { takesKeyboard = nil }, onMove: move
                ) { pick(choice.name) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The chat's own account resets with the limit the card is about, not with whichever of its windows is fuller.
    private func shown(_ choice: AccountChoice, isOwn: Bool) -> AccountChoice {
        guard isOwn, !model.hasReset, let resetsAt = model.limit.resetsAt else { return choice }
        var choice = choice
        choice.resetsAt = resetsAt
        return choice
    }

    /// What Continue does.
    private func steps(to account: String) -> some View {
        let steps = Words.limitSteps(in: model.pane, isOwn: model.chat.slot != nil)
        return Text("\(Text(verbatim: steps.before))\(strong(account))\(Text(verbatim: steps.after))")
            .foregroundStyle(Color(nsColor: ControlRoomCloseCardMetrics.message))
            .modifier(ControlRoomLimitCardText())
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .background(box)
    }

    private var box: some View {
        RoundedRectangle(cornerRadius: ControlRoomCloseCardMetrics.boxRadius, style: .continuous).fill(Color(nsColor: Metrics.box))
    }

    private func defaultLine(for account: String) -> some View {
        let title = Words.limitDefault(project: model.chat.project, account: account)
        let toggle = { model.setsDefault.toggle() }
        return Button(action: toggle) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                ControlRoomCardCheckbox(isOn: model.setsDefault)
                Text(verbatim: title)
                    .font(.system(size: 13))
                    .foregroundStyle(Color(nsColor: Metrics.text))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)
            .padding(.trailing, 6)
            .modifier(ControlRoomChoiceFocus(isOn: defaultHasKeyboard && !model.isMoving, radius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(ControlRoomCardPressStyle())
        .focusable(false)
        .disabled(model.isMoving)
        .accessibilityHidden(true)
        .overlay {
            ControlRoomCardStop(
                label: title, isPicked: model.setsDefault, isCheckbox: true, isEnabled: !model.isMoving, onMove: move,
                onFocusChange: { defaultHasKeyboard = $0 }, action: toggle
            )
        }
    }

    /// What continues a chat that has ended, by hand: the pasteboard gets it on the button's click only.
    private func commandBox(_ command: String) -> some View {
        let copyCommand = { copy(command) }
        return HStack(alignment: .top, spacing: 10) {
            Text(verbatim: command)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Color(nsColor: Metrics.text))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
            ControlRoomCardButton(title: Words.copy, action: copyCommand)
                .accessibilityHidden(true)
                .modifier(ControlRoomChoiceFocus(isOn: copyHasKeyboard, radius: Metrics.buttonRadius))
                .overlay {
                    ControlRoomCardStop(label: Words.copy, onFocusChange: { copyHasKeyboard = $0 }, action: copyCommand)
                }
        }
        .padding(.vertical, 6)
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .background(box)
    }
}

/// The card's 12.5 pt text at the artboard's line height, over the whole width.
private struct ControlRoomLimitCardText: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.system(size: 12.5))
            .lineSpacing(ControlRoomCloseCardMetrics.lineSpacing(size: 12.5))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// An account of the limit card: a radio button, its name with what is left of it, its bar and its share. One that cannot be
/// picked is dimmed and no stop of Tab; its line says why.
struct ControlRoomLimitAccountRow: View {
    let account: AccountChoice
    let note: String
    let isPicked: Bool
    let isOffered: Bool
    /// Whether it takes a pick now.
    let isEnabled: Bool
    let takesKeyboard: Bool
    let onTookKeyboard: () -> Void
    let onMove: (Int) -> Void
    let onPick: () -> Void

    static let barHeight: CGFloat = 5
    static let shareWidth: CGFloat = 44

    @State private var hasKeyboard = false

    private typealias Metrics = ControlRoomDialogCardMetrics
    private typealias Choice = ControlRoomChoiceMetrics

    var body: some View {
        Button(action: onPick) { row }
            .buttonStyle(ControlRoomCardPressStyle())
            .focusable(false)
            .disabled(!isOffered || !isEnabled)
            .accessibilityHidden(true)
            .overlay {
                ControlRoomCardStop(
                    label: [account.name, note, share].filter { !$0.isEmpty }.joined(separator: ", "), isPicked: isPicked,
                    isEnabled: isOffered && isEnabled, takesKeyboard: takesKeyboard, onTookKeyboard: onTookKeyboard, onMove: onMove,
                    onFocusChange: { hasKeyboard = $0 }, action: onPick
                )
            }
    }

    private var share: String {
        account.usedPercent.map(ControlRoomText.usedShare) ?? ""
    }

    private var row: some View {
        let shape = RoundedRectangle(cornerRadius: Choice.radius, style: .continuous)
        return HStack(spacing: 10) {
            radio
            // Without data there is no bar: the name is in the middle of a row as tall as the others.
            let hasBar = account.usedPercent != nil
            VStack(alignment: .leading, spacing: 4) {
                name.opacity(hasBar ? 1 : 0)
                ControlRoomUsageBar(share: (account.usedPercent ?? 0) / 100, level: account.level, height: Self.barHeight, radius: 3)
                    .opacity(hasBar ? 1 : 0)
            }
            .overlay(alignment: .leading) {
                if !hasBar { name }
            }
            Text(verbatim: share)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(Color(nsColor: ControlRoomCloseCardMetrics.message))
                .lineLimit(1)
                .frame(width: Self.shareWidth, alignment: .trailing)
        }
        // 9 × 12 inside the 1 pt line.
        .padding(.vertical, 10)
        .padding(.horizontal, 13)
        .background(shape.fill(Color(nsColor: isPicked ? Choice.picked : Metrics.box)))
        .overlay(shape.strokeBorder(Color(nsColor: isPicked ? Choice.pickedBorder : Choice.border), lineWidth: 1))
        .modifier(ControlRoomChoiceFocus(isOn: hasKeyboard && isOffered && isEnabled, radius: Choice.radius))
        .contentShape(shape)
        .opacity(isOffered ? 1 : Choice.dimmed)
    }

    private var name: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: account.name)
                .font(.system(size: 13.5, weight: .bold))
                .foregroundStyle(Color(nsColor: Metrics.text))
            Text(verbatim: note)
                .font(.system(size: 11.5))
                .foregroundStyle(Color(nsColor: Metrics.note))
                .layoutPriority(1)
        }
        .lineLimit(1)
    }

    /// The artboard's: a white middle in 4 pt of blue, else a gray ring.
    private var radio: some View {
        ZStack {
            if isPicked {
                Circle().fill(.white)
                Circle().strokeBorder(Color(nsColor: Metrics.blue), lineWidth: 4)
            } else {
                Circle().strokeBorder(Color(nsColor: ControlRoomLimitCardMetrics.caption), lineWidth: 1.5)
            }
        }
        .frame(width: 14, height: 14)
    }
}

/// A card's checkbox, as the artboards': 14 pt, blue with a white check while it is on.
struct ControlRoomCardCheckbox: View {
    let isOn: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 3.5, style: .continuous)
        ZStack {
            if isOn {
                shape.fill(Color(nsColor: ControlRoomDialogCardMetrics.blue))
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
            } else {
                shape.fill(Color(nsColor: ControlRoomDialogCardMetrics.box))
                shape.strokeBorder(Color(nsColor: ControlRoomDialogCardMetrics.note), lineWidth: 1)
            }
        }
        .frame(width: 14, height: 14)
        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2.5 }
    }
}

/// How a chat's own feed opens the limit card: from the grid in Control Room's window; elsewhere, and where the chat cannot
/// be moved, the feed shows the words alone.
///
/// Equal by whose it is, not by its closures, as `ControlRoomMarkdown` is.
struct ControlRoomLimitCards: Equatable {
    static let none = ControlRoomLimitCards()

    private let grid: ControlRoomGridController?

    private init() {
        grid = nil
    }

    init(_ grid: ControlRoomGridController) {
        self.grid = grid
    }

    static func == (lhs: ControlRoomLimitCards, rhs: ControlRoomLimitCards) -> Bool {
        lhs.grid === rhs.grid
    }

    func canOpen(_ sessionID: String) -> Bool {
        grid?.canContinueElsewhere(sessionID) ?? false
    }

    func open(_ sessionID: String) {
        grid?.openLimitCard(forChat: sessionID)
    }
}

extension EnvironmentValues {
    @Entry var controlRoomLimitCards = ControlRoomLimitCards.none
}

/// A chat at its plan limit in its own feed: the limit's row, and under it the button that opens the card.
struct ControlRoomLimitRow: View {
    let row: ControlRoomEventRow
    let sessionID: String

    @Environment(\.controlRoomLimitCards) private var cards

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ControlRoomEventRowView(row: row)
            if cards.canOpen(sessionID) {
                Button { cards.open(sessionID) } label: {
                    Text(verbatim: ControlRoomText.limitContinue)
                        .font(.callout)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .circular).fill(Color(nsColor: ControlRoomComposerMetrics.fill)))
                        .overlay(Capsule(style: .circular).strokeBorder(Color(nsColor: ControlRoomComposerMetrics.border), lineWidth: 1))
                        .contentShape(Capsule(style: .circular))
                }
                .buttonStyle(.plain)
                .focusable(false)
                .padding(.leading, ControlRoomEventRowView.timeWidth + ControlRoomEventRowView.symbolWidth + 2 * ControlRoomEventRowView.spacing)
            }
        }
    }
}
