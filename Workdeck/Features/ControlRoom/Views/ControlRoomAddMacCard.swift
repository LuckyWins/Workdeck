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

    /// The space between lines of `size` pt text that are 1.45 times as tall as it.
    static func lineSpacing(size: CGFloat) -> CGFloat {
        ControlRoomWelcomeCardMetrics.lineSpacing(size: size, height: 1.45)
    }
}

/// The Add a Mac card (other Macs spec §5, artboards 0B and 0B′) on the shell every card shares: the Macs of this network, the
/// hosts of the user's SSH configuration and a line for an invitation or `user@host`; over its buttons the way in there, with
/// the name and password where it needs them, and what went wrong. The line has the keyboard as it opens; a picked Mac that
/// asks for a password gives it to that, or what is typed next would show in the line. What is typed lives in the model only.
struct ControlRoomAddMacCard: View {
    let model: AddMacModel
    let dialogs: ControlRoomDialogs

    private enum Field {
        case line, user, password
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
            canDismiss: model.line.isEmpty && model.password.isEmpty && !model.isAdding, onCancel: dialogs.close, onConfirm: confirm
        ) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: Words.addMac)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Color(nsColor: Metrics.text))
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: Words.addMacNote)
                    .font(.system(size: 13))
                    .foregroundStyle(Color(nsColor: Metrics.note))
            }
            macs(.network, title: Words.addMacNetwork)
            macs(.config, title: Words.addMacConfig)
            section(Words.addMacLine) {
                field(.line, label: Words.addMacPlaceholder, placeholder: Words.addMacPlaceholder, text: model.line) { model.line = $0 }
                note(Words.addMacInvitationHint)
            }
        } buttons: {
            // With the buttons, which stay when the Macs scroll.
            VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                // An invitation's minutes.
                if model.way != .nothing || model.isInvitationCut { TimelineView(.everyMinute) { _ in box } }
                if let error = model.error { line(error) }
                HStack(spacing: 10) {
                    note(Words.addMacFootnote)
                    ControlRoomCardButton(title: Words.paneCloseCancel, action: dialogs.close)
                    ControlRoomCardButton(
                        title: Words.addMacConfirm, kind: .main, isEnabled: model.canAdd,
                        progress: model.isAdding ? Words.addMacAdding : nil, action: confirm
                    )
                }
            }
        }
        .onChange(of: model.error) { _, error in
            if let error { announce(Words.addMacError(error, name: model.name)) }
        }
        .onChange(of: model.way) { _, way in
            guard case .password = way else { return }
            if let box = Words.addMacBox(way, name: model.name) { announce(box.title) }
            if model.picked != nil { takesKeyboard = .password }
        }
    }

    // MARK: What its buttons do

    /// Adds the Mac, or goes on to that: a typed one is looked for at once, one that asks for a password gets its field.
    private func confirm() {
        guard !model.isAdding else { return }
        guard model.canAdd else {
            if case .password = model.way { takesKeyboard = .password }
            return model.tryAgain()
        }
        let (opening, field) = (dialogs.openings, focused)
        // At once: the fields are off before the next key comes.
        Task.immediate {
            if await model.add() {
                dialogs.close(opening: opening)
            } else {
                takesKeyboard = field
            }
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
                    labeled(Words.addMacUser) { field(.user, label: Words.addMacUser, text: model.user) { model.user = $0 } }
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
            hasKeyboard: focused == field, fill: field == .line ? ControlRoomPickerMetrics.fieldBackground : Card.field
        ) { takesKeyboard = field })
    }

    /// Why it did not work, and what helps.
    private func line(_ error: MacAddError) -> some View {
        HStack(spacing: 10) {
            Text(verbatim: Words.addMacError(error, name: model.name))
                .font(.system(size: 12.5))
                .lineSpacing(ControlRoomWelcomeCardMetrics.lineSpacing(size: 12.5, height: 1.4))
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
