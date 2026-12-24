import Observation
import SwiftUI

/// The short name of a Mac, being changed.
@MainActor @Observable
final class RenameMacModel {
    /// The computer's own.
    let fullName: String
    var text: String
    @ObservationIgnored private let shown: String
    @ObservationIgnored private let id: MacID
    @ObservationIgnored private let macs: MacsController

    /// `nil` for a Mac that is not in the list.
    init?(_ id: MacID, macs: MacsController) {
        guard let mac = macs.macs.first(where: { $0.id == id }) else { return nil }
        (self.id, self.macs, fullName, text, shown) = (id, macs, mac.fullName, mac.name, mac.name)
    }

    var isChanged: Bool { text != shown }

    /// Left as it was, it may have the number that tells it from another of its name.
    func rename() {
        if isChanged { macs.rename(id, to: text) }
    }
}

nonisolated extension RenameMacModel: DescribedByType {
    var type: String { "RenameMacModel" }
}

/// The card a Mac's Rename… opens: its short name, which stands everywhere but where there is room for its own.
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
