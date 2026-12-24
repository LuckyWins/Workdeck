import AppKit
import SwiftUI

/// Has VoiceOver say what came up by itself; a test hears it instead.
struct ControlRoomAnnounce {
    var say: (String) -> Void = { AccessibilityNotification.Announcement($0).post() }

    func callAsFunction(_ text: String) { say(text) }
}

extension EnvironmentValues {
    @Entry var controlRoomAnnounce = ControlRoomAnnounce()
}

/// The shapes and colors of the Add a Mac card (artboard 0B) beside those every card shares: its own on a dark window, on a
/// light one the system's.
nonisolated enum ControlRoomAddMacCardMetrics {
    static let width: CGFloat = 640
    static let top: CGFloat = 60
    static let symbolSize: CGFloat = 20

    /// The picked row's line: `#2F5F9A`; the system blue at 45 %.
    static let pickedBorder = NSColor(name: nil) { appearance in
        ControlRoomPaneMetrics.isDark(appearance)
            ? ControlRoomPaneMetrics.rgb(0x2F, 0x5F, 0x9A)
            : ControlRoomDialogCardMetrics.system(.systemBlue, in: appearance).withAlphaComponent(0.45)
    }
    /// The fields in the box: `#1F2025`; white, as every field.
    static let field = ControlRoomDialogCardMetrics.color(0x1F, 0x20, 0x25, light: .white)

    /// A refusal: the system red at 14 % with `#FFC9C5` on it; on a light window at 12 % with the card's text.
    static let refusal = NSColor(name: nil) { appearance in
        ControlRoomDialogCardMetrics.system(.systemRed, in: appearance).withAlphaComponent(ControlRoomPaneMetrics.isDark(appearance) ? 0.14 : 0.12)
    }
    static let refusalText = ControlRoomDialogCardMetrics.color(0xFF, 0xC9, 0xC5, light: .labelColor)
    /// The short name beside the Mac's chats: `#8FE0FF` on `#64D2FF` at 16 %; on a light window the blue every text has.
    static let badge = NSColor(name: nil) { appearance in
        ControlRoomPaneMetrics.isDark(appearance) ? ControlRoomPaneMetrics.rgb(0x8F, 0xE0, 0xFF) : ControlRoomTextColor.resolved(.systemBlue, in: appearance)
    }
    static let badgeFill = NSColor(name: nil) { appearance in
        let isDark = ControlRoomPaneMetrics.isDark(appearance)
        return (isDark ? ControlRoomPaneMetrics.rgb(0x64, 0xD2, 0xFF) : ControlRoomDialogCardMetrics.system(.systemBlue, in: appearance))
            .withAlphaComponent(isDark ? 0.16 : 0.12)
    }

    /// The space between lines of `size` pt text that are 1.45 times as tall as it.
    static func lineSpacing(size: CGFloat) -> CGFloat {
        ControlRoomSetupCardMetrics.lineSpacing(size: size, height: 1.45)
    }
}

/// The Add a Mac card (other Macs spec §5, artboards 0B, 0B′ and 0Z) on the shell every card shares: what the other Mac needs, the
/// Macs of this network, the hosts of the user's SSH configuration and a line for an invitation or `user@host`; over its buttons
/// the way in there, with the name and password where it needs them, and what went wrong. The line has the keyboard as it opens;
/// a picked Mac that asks for a password gives it to the name, or to the password when the name is known: what is typed next
/// would show in the line. What is typed lives in the model only. Once the Mac is added the card stays for its short name and
/// for what is missing there.
struct ControlRoomAddMacCard: View {
    let model: AddMacModel
    let dialogs: ControlRoomDialogs

    private enum Field {
        case line, user, password, shortName
    }

    /// The one that has the keyboard, and the one that is to take it.
    @State private var focused: Field?
    @State private var takesKeyboard: Field? = .line
    @State private var errorButtonHasKeyboard = false
    @Environment(\.controlRoomAnnounce) private var announce
    @Environment(\.controlRoomCopy) private var copy
    @Environment(\.openURL) private var openURL

    /// System Settings → Privacy & Security → Local Network.
    static let localNetworkSettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!

    private typealias Metrics = ControlRoomDialogCardMetrics
    private typealias Card = ControlRoomAddMacCardMetrics
    private typealias Words = ControlRoomText

    var body: some View {
        ControlRoomDialogCard(
            label: Words.addMac, width: Card.width, top: Card.top,
            canDismiss: model.step != .form || model.line.isEmpty && model.password.isEmpty && !model.isAdding, onCancel: dialogs.close, onConfirm: confirm
        ) {
            switch model.step {
            case .form: form
            case .added(let mac): added(mac)
            }
        } buttons: {
            if model.step == .form {
                formButtons
            } else {
                ControlRoomCardButton(title: Words.setupDone, kind: .main, action: dialogs.close)
            }
        }
        .onChange(of: model.error) { _, error in
            if let error { announce(error.message(model.name)) }
        }
        .onChange(of: model.way) { _, way in
            guard case .password = way else { return }
            if let box = Words.addMacBox(way, name: model.name) { announce(box.title) }
            if model.picked != nil { takesKeyboard = signInField }
        }
        .onChange(of: model.step) { _, step in
            guard case .added(let mac) = step else { return }
            announce(Words.addMacAdded(name(of: mac)))
            takesKeyboard = .shortName
        }
    }

    // MARK: Before it is added

    @ViewBuilder
    private var form: some View {
        VStack(alignment: .leading, spacing: 4) {
            header(Words.addMac)
            Text(verbatim: Words.addMacNote)
                .font(.system(size: 13))
                .foregroundStyle(Color(nsColor: Metrics.note))
        }
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: Words.addMacThereFirst).fontWeight(.bold).foregroundStyle(Color(nsColor: Metrics.text))
            ForEach(Words.addMacSteps, id: \.self) { Self.marked($0) }
        }
        .font(.system(size: 12))
        .foregroundStyle(Color(nsColor: ControlRoomCloseCardMetrics.message))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 11)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: ControlRoomChoiceMetrics.radius, style: .continuous).fill(Color(nsColor: Metrics.box)))
        .accessibilityElement(children: .combine)
        macs(.network, title: Words.addMacNetwork)
        macs(.config, title: Words.addMacConfig)
        section(Words.addMacLine) {
            field(.line, label: Words.addMacPlaceholder, placeholder: Words.addMacPlaceholder, text: model.line) { model.line = $0 }
            if let problem = model.lineProblem {
                Text(verbatim: problem)
                    .font(.system(size: 12))
                    .foregroundStyle(Color(nsColor: ControlRoomChoiceMetrics.warning))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                note(Words.addMacInvitationHint)
            }
        }
    }

    private var formButtons: some View {
        // With the buttons, which stay when the Macs scroll.
        VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
            // An invitation's minutes.
            if model.way != .nothing || model.isInvitationCut { TimelineView(.everyMinute) { _ in box } }
            if let error = model.error { line(error) }
            HStack(spacing: 10) {
                note(Words.addMacFootnote)
                ControlRoomCardButton(title: Words.paneCloseCancel, action: dialogs.close)
                ControlRoomCardButton(
                    title: confirmTitle, kind: .main, isEnabled: model.canAdd,
                    progress: model.isAdding ? Words.addMacAdding : nil, action: confirm
                )
            }
        }
    }

    private var confirmTitle: String {
        guard case .password = model.way else { return Words.addMacConfirm }
        return if case .wrongPassword? = model.error { Words.addMacTryAgain } else { Words.addMacSignIn }
    }

    /// Where the sign-in goes on: at the name while there is none that can be one.
    private var signInField: Field { model.user.allSatisfy(\.isWhitespace) || model.userProblem != nil ? .user : .password }

    // MARK: Once it is added

    private func name(of mac: AddedMac) -> String { model.naming?.fullName ?? mac.name }

    @ViewBuilder
    private func added(_ mac: AddedMac) -> some View {
        header(Words.addMacAdded(name(of: mac)))
        if let naming = model.naming {
            VStack(alignment: .leading, spacing: 6) {
                labeled(Words.renameMacField) {
                    field(.shortName, label: Words.renameMacField, placeholder: MacShortName.suggested(naming.fullName), text: naming.text) { naming.text = $0 }
                }
                HStack(spacing: 6) {
                    Text(verbatim: Words.addMacBeside)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color(nsColor: Metrics.note))
                    badge(naming)
                }
                .accessibilityElement(children: .combine)
            }
        }
        if let there = model.there {
            VStack(spacing: ControlRoomSetupCardMetrics.rowSpacing) {
                ForEach(Words.addMacThere(there), id: \.title) { row in
                    ControlRoomSetupStep(title: row.title, note: row.note.map(Self.marked), step: row.isDone ? .done : .connect)
                }
            }
        } else if model.isAwaitingState {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                note(MacsText.state(.connecting, now: .distantPast))
            }
        }
    }

    /// As it will stand, in as many characters as there is room for.
    private func badge(_ naming: RenameMacModel) -> some View {
        let name = MacShortName.clean(naming.text)
        return HStack(spacing: 4) {
            Image(systemName: "display").font(.system(size: 8, weight: .semibold))
            Text(verbatim: name.isEmpty ? MacShortName.suggested(naming.fullName) : name).font(.system(size: 10.5, weight: .semibold))
        }
        .foregroundStyle(Color(nsColor: Card.badge))
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color(nsColor: Card.badgeFill)))
        .fixedSize()
    }

    // MARK: What its buttons do

    /// Adds the Mac, or goes on to that: a typed one is looked for at once, one that asks for a password gets its field.
    private func confirm() {
        guard model.step == .form else { return dialogs.close() }
        guard !model.isAdding else { return }
        guard model.canAdd else {
            if case .password = model.way { takesKeyboard = signInField }
            if let problem = model.userProblem ?? model.lineProblem { announce(problem) }
            return model.tryAgain()
        }
        let field = focused
        // At once: the fields are off before the next key comes.
        Task.immediate {
            if await !model.add() { takesKeyboard = field }
        }
    }

    private func pick(_ mac: MacCandidate) {
        if model.picked == mac.id { model.tryAgain() } else { model.picked = mac.id }
    }

    // MARK: Its rows

    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ControlRoomNewChatCaption(title: title)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func macs(_ kind: MacCandidate.Kind, title: String) -> some View {
        let macs = model.finder.candidates.filter { $0.kind == kind }
        if !macs.isEmpty {
            section(title) {
                ForEach(macs) { mac in
                    ControlRoomMacCandidateRow(mac: mac, isPicked: mac.id == model.picked, isEnabled: !model.isAdding) { pick(mac) }
                }
            }
        }
    }

    /// The box over the buttons: how one gets in there, or that the invitation lost a part.
    @ViewBuilder
    private var box: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        if case .password = model.way, let content = Words.addMacBox(model.way, name: model.name) {
            VStack(alignment: .leading, spacing: 9) {
                title(content.title)
                HStack(alignment: .top, spacing: 10) {
                    labeled(Words.addMacUser) {
                        field(.user, label: Words.addMacUser, placeholder: Words.addMacUserPlaceholder, text: model.user) { model.user = $0 }
                        Self.marked(model.userProblem ?? MacsText.userHint)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color(nsColor: model.userProblem == nil ? Metrics.note : ControlRoomChoiceMetrics.warning))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    labeled(Words.addMacPassword) { field(.password, label: Words.addMacPassword, text: model.password) { model.password = $0 } }
                }
                note(content.note)
            }
            .padding(.vertical, 13)
            .padding(.horizontal, 15)
            .background(shape.fill(Color(nsColor: Metrics.box)))
        } else if let content = model.isInvitationCut ? (nil, Words.addMacInvitationCut) : Words.addMacBox(model.way, name: model.name).map({ ($0, $1) }) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    if let text = content.0 { title(text) }
                    note(content.1)
                }
                if model.way == .looking {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                }
            }
            .padding(.vertical, 11)
            .padding(.horizontal, 14)
            .background(shape.fill(Color(nsColor: Metrics.box)))
        }
    }

    private func header(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 18, weight: .bold))
            .foregroundStyle(Color(nsColor: Metrics.text))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    /// Workdeck's own words with a command or a name in them set apart: never with what another Mac says, which could be a link.
    private static func marked(_ text: String) -> Text {
        // Only what is in a line: "1." would begin a list, whose numbers a text does not draw.
        Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text))
    }

    private func title(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(Color(nsColor: Metrics.text))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    /// The card's quieter 12 pt text, over the width it gets.
    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 12))
            .lineSpacing(Card.lineSpacing(size: 12))
            .foregroundStyle(Color(nsColor: Metrics.note))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func labeled(_ label: String, @ViewBuilder _ field: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: label)
                .font(.system(size: 11.5))
                .foregroundStyle(Color(nsColor: Metrics.note))
                .accessibilityHidden(true)
            field()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func field(
        _ field: Field, label: String, placeholder: String = "", text: String, onChange: @escaping (String) -> Void
    ) -> some View {
        ControlRoomPlainLineField(
            text: text, placeholder: placeholder, isEnabled: !model.isAdding, takesFocus: takesKeyboard == field,
            onFocused: { takesKeyboard = nil }, onChange: onChange, onSubmit: confirm,
            onFocusChange: { hasKeyboard in
                if hasKeyboard { focused = field } else if focused == field { focused = nil }
            },
            label: label, font: .systemFont(ofSize: 13), textColor: Metrics.text, isSecure: field == .password
        )
        .modifier(ControlRoomCardFieldBox(
            hasKeyboard: focused == field, fill: field == .line || field == .shortName ? ControlRoomPickerMetrics.fieldBackground : Card.field
        ) { takesKeyboard = field })
    }

    /// Why it did not work, and what helps.
    @ViewBuilder
    private func line(_ error: MacAddError) -> some View {
        if case .wrongPassword(let user) = error {
            refusal(MacsText.refused(model.name, user: user))
        } else {
            plainLine(error)
        }
    }

    /// Whom it was tried for in bold, then the usual reasons.
    private func refusal(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: lines[0]).fontWeight(.bold)
            ForEach(lines.dropFirst(), id: \.self) { Self.marked($0) }
        }
        .font(.system(size: 12))
        .foregroundStyle(Color(nsColor: Card.refusalText))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: ControlRoomChoiceMetrics.radius, style: .continuous).fill(Color(nsColor: Card.refusal)))
        .accessibilityElement(children: .combine)
    }

    private func plainLine(_ error: MacAddError) -> some View {
        HStack(spacing: 10) {
            Text(verbatim: error.message(model.name))
                .font(.system(size: 12.5))
                .lineSpacing(ControlRoomSetupCardMetrics.lineSpacing(size: 12.5, height: 1.4))
                .foregroundStyle(Color(nsColor: ControlRoomChoiceMetrics.warning))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            switch error {
            case .noAnswer: errorButton(Words.addMacTryAgain, action: confirm)
            case .notInstalled: errorButton(Words.addMacCopyCommand) { copy(Words.installCommand) }
            case .localNetwork: errorButton(Words.addMacOpenSettings) { openURL(Self.localNetworkSettings) }
            default: EmptyView()
            }
        }
    }

    private func errorButton(_ title: String, action: @escaping () -> Void) -> some View {
        ControlRoomCardButton(title: title, isSmall: true, action: action)
            .accessibilityHidden(true)
            .modifier(ControlRoomChoiceFocus(isOn: errorButtonHasKeyboard, radius: Metrics.buttonRadius))
            .overlay {
                ControlRoomCardStop(label: title, onFocusChange: { errorButtonHasKeyboard = $0 }, action: action)
            }
    }
}

/// A Mac that can be added: its symbol, its name over its address or the way there; tinted blue once picked. A click leaves
/// the keyboard where it is, Tab stops here and Space picks.
private struct ControlRoomMacCandidateRow: View {
    let mac: MacCandidate
    let isPicked: Bool
    let isEnabled: Bool
    let onPick: () -> Void

    @State private var hasKeyboard = false

    private typealias Metrics = ControlRoomDialogCardMetrics

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ControlRoomChoiceMetrics.radius, style: .continuous)
        Button(action: onPick) {
            HStack(spacing: 11) {
                Image(systemName: "macmini")
                    .resizable()
                    .scaledToFit()
                    .frame(width: ControlRoomAddMacCardMetrics.symbolSize, height: ControlRoomAddMacCardMetrics.symbolSize)
                    .foregroundStyle(Color(nsColor: ControlRoomPickerMetrics.title))
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: mac.name)
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(Color(nsColor: Metrics.text))
                    Text(verbatim: mac.detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color(nsColor: Metrics.note))
                }
                .lineLimit(1)
                .truncationMode(.middle)
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(Color(nsColor: isPicked ? ControlRoomPickerMetrics.selection : Metrics.box)))
            .overlay {
                shape.strokeBorder(Color(nsColor: isPicked ? ControlRoomAddMacCardMetrics.pickedBorder : ControlRoomChoiceMetrics.border), lineWidth: 1)
            }
            .modifier(ControlRoomChoiceFocus(isOn: hasKeyboard, radius: ControlRoomChoiceMetrics.radius))
            .contentShape(shape)
        }
        .buttonStyle(ControlRoomCardPressStyle())
        .focusable(false)
        .disabled(!isEnabled)
        .accessibilityHidden(true)
        .overlay {
            ControlRoomCardStop(
                label: "\(mac.name), \(mac.detail)", isPicked: isPicked, isEnabled: isEnabled, onFocusChange: { hasKeyboard = $0 }, action: onPick
            )
        }
    }
}
