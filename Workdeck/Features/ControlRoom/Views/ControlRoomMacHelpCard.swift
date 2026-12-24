import SwiftUI

/// The card of How to… under a Mac's heading (other Macs clarity spec §3): what is off there, and what to do about it on that Mac.
struct ControlRoomMacHelpCard: View {
    let help: ControlRoomMacHelp
    let dialogs: ControlRoomDialogs

    private typealias Metrics = ControlRoomDialogCardMetrics

    var body: some View {
        ControlRoomDialogCard(
            label: help.note.text, width: ControlRoomRemoveMacCard.width, top: ControlRoomRemoveMacCard.top, canDismiss: true,
            onCancel: dialogs.close, onConfirm: dialogs.close
        ) {
            Text(verbatim: help.note.text)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Color(nsColor: Metrics.text))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(help.steps, id: \.self) { step in
                    Text(step)
                        .font(.system(size: 13))
                        .lineSpacing(ControlRoomCloseCardMetrics.lineSpacing(size: 13))
                        .foregroundStyle(Color(nsColor: ControlRoomCloseCardMetrics.message))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } buttons: {
            ControlRoomCardButton(title: ControlRoomText.macHelpDone, kind: .main, action: dialogs.close)
        }
    }
}
