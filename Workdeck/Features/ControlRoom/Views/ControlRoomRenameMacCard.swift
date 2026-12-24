import Observation
import SwiftUI

/// The short name and the icon of a Mac, being changed.
@MainActor @Observable
final class RenameMacModel {
    /// The computer's own.
    let fullName: String
    var text: String
    var icon: MacIcon
    @ObservationIgnored private let shown: (name: String, icon: MacIcon)
    @ObservationIgnored private let id: MacID
    @ObservationIgnored private let macs: MacsController

    /// `nil` for a Mac that is not in the list.
    init?(_ id: MacID, macs: MacsController) {
        guard let mac = macs.macs.first(where: { $0.id == id }) else { return nil }
        (self.id, self.macs, fullName, text, icon, shown) = (id, macs, mac.fullName, mac.name, mac.icon, (mac.name, mac.icon))
    }

    var isChanged: Bool { text != shown.name || icon != shown.icon }

    /// Left as it was, it may have the number that tells it from another of its name.
    func rename() {
        if text != shown.name { macs.rename(id, to: text) }
        if icon != shown.icon { macs.setIcon(id, to: icon) }
    }
}

nonisolated extension RenameMacModel: DescribedByType {
    var type: String { "RenameMacModel" }
}

/// The card a Mac's Rename opens: its icon and its short name, which stand everywhere but where there is room for its own.
struct ControlRoomRenameMacCard: View {
    let model: RenameMacModel
    let dialogs: ControlRoomDialogs

    @State private var hasKeyboard = false
    @State private var takesKeyboard = true

    private typealias Metrics = ControlRoomDialogCardMetrics
    private typealias Words = ControlRoomText

    var body: some View {
        let title = Words.renameMacTitle(model.fullName)
        ControlRoomDialogCard(
            label: title, width: ControlRoomRemoveMacCard.width, top: ControlRoomRemoveMacCard.top, canDismiss: !model.isChanged,
            onCancel: dialogs.close, onConfirm: rename
        ) {
            Text(verbatim: title)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Color(nsColor: Metrics.text))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 6) {
                ControlRoomPlainLineField(
                    text: model.text, placeholder: MacShortName.suggested(model.fullName), isEnabled: true, takesFocus: takesKeyboard,
                    onFocused: { takesKeyboard = false }, onChange: { model.text = $0 }, onSubmit: rename, onFocusChange: { hasKeyboard = $0 },
                    label: Words.renameMacField, font: .systemFont(ofSize: 13), textColor: Metrics.text
                )
                .modifier(ControlRoomCardFieldBox(hasKeyboard: hasKeyboard) { takesKeyboard = true })
                Text(verbatim: Words.renameMacNote)
                    .font(.system(size: 12))
                    .foregroundStyle(Color(nsColor: Metrics.note))
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: Words.macIcon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(nsColor: ControlRoomPickerMetrics.title))
                    .accessibilityHidden(true)
                ControlRoomMacIconPicker(picked: model.icon) { model.icon = $0 }
            }
        } buttons: {
            ControlRoomCardButton(title: Words.paneCloseCancel, action: dialogs.close)
            ControlRoomCardButton(title: Words.renameMac, kind: .main, action: rename)
        }
    }

    private func rename() {
        model.rename()
        dialogs.close()
    }
}

/// The icons a Mac can have, side by side (artboard 0X⁗). A click leaves the keyboard where it is, Tab stops at each and Space picks.
struct ControlRoomMacIconPicker: View {
    let picked: MacIcon
    let onPick: (MacIcon) -> Void

    @State private var focused: MacIcon?

    private typealias Metrics = ControlRoomChoiceMetrics

    var body: some View {
        HStack(spacing: 8) {
            ForEach(MacIcon.allCases, id: \.self) { icon in
                Button { onPick(icon) } label: { tile(icon) }
                    .buttonStyle(ControlRoomCardPressStyle())
                    .focusable(false)
                    .accessibilityHidden(true)
                    .overlay {
                        ControlRoomCardStop(label: Self.spoken(icon), isPicked: icon == picked, onFocusChange: { hasKeyboard in
                            // The next one may take it before this one says that it is gone.
                            if hasKeyboard { focused = icon } else if focused == icon { focused = nil }
                        }, action: { onPick(icon) })
                    }
            }
        }
    }

    static func spoken(_ icon: MacIcon) -> String { "\(ControlRoomText.macIcon), \(icon.title)" }

    private func tile(_ icon: MacIcon) -> some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous)
        let isPicked = icon == picked
        return VStack(spacing: 6) {
            // The symbols differ in height, the names under them stand in one line.
            Image(systemName: icon.symbol)
                .font(.system(size: 17, weight: .semibold))
                .frame(height: 22)
            Text(verbatim: icon.title)
                .font(.system(size: 11.5))
                .lineLimit(1)
        }
        .foregroundStyle(Color(nsColor: isPicked ? ControlRoomDialogCardMetrics.text : ControlRoomPickerMetrics.title))
        .frame(maxWidth: .infinity)
        .frame(height: 62)
        .background(shape.fill(Color(nsColor: isPicked ? ControlRoomPickerMetrics.selection : ControlRoomDialogCardMetrics.box)))
        .overlay {
            shape.strokeBorder(Color(nsColor: isPicked ? ControlRoomAddMacCardMetrics.pickedBorder : Metrics.border), lineWidth: isPicked ? 2 : 1)
        }
        .modifier(ControlRoomChoiceFocus(isOn: focused == icon, radius: Metrics.radius))
        .contentShape(shape)
    }
}
