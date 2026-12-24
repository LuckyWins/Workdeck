import Observation
import SwiftUI

/// Removing a Mac from here (other Macs spec §5): it is told to take this one's key out, while it is online.
@MainActor @Observable
final class RemoveMacModel {
    let name: String
    private(set) var isRemoving = false
    /// It is gone from here, but the Mac there, online, did not say that the key is.
    private(set) var isUnconfirmed = false
    /// As it was when Remove was pressed: its link ends with it.
    private var before: MacStatus?
    @ObservationIgnored private let id: MacID
    @ObservationIgnored private let macs: MacsController

    /// `nil` for a Mac that is not in the list.
    init?(_ id: MacID, macs: MacsController) {
        guard let mac = macs.macs.first(where: { $0.id == id }) else { return nil }
        (self.id, self.macs, name) = (id, macs, mac.fullName)
    }

    /// The key stays there, or did.
    var keyStays: Bool { isUnconfirmed || !isOnline && !isKeyGone }

    /// The Mac there took it out before.
    var isKeyGone: Bool {
        if case .offline(.removedThere, _) = status { true } else { false }
    }

    private var status: MacStatus? { before ?? macs.macs.first { $0.id == id }?.status }

    private var isOnline: Bool {
        if case .connected = status { true } else { false }
    }

    /// `true` when there is nothing more to say.
    func remove() async -> Bool {
        guard !isRemoving, !isUnconfirmed else { return isUnconfirmed }
        (before, isRemoving) = (status, true)
        let isConfirmed = await macs.remove(id)
        (isRemoving, isUnconfirmed) = (false, isOnline && !isConfirmed)
        return !isUnconfirmed
    }
}

/// The card a Mac's Remove… asks with (other Macs spec §5, artboard 0H): what leaves this Mac and, in orange, that the key
/// stays there while that Mac cannot take it out, unless it did before. One that did not say it did is told of too, with Close alone.
struct ControlRoomRemoveMacCard: View {
    static let width: CGFloat = 560
    static let top: CGFloat = 60

    let model: RemoveMacModel
    let dialogs: ControlRoomDialogs

    @Environment(\.controlRoomAnnounce) private var announce

    private typealias Metrics = ControlRoomDialogCardMetrics
    private typealias Words = ControlRoomText

    var body: some View {
        let title = Words.removeMacTitle(model.name)
        ControlRoomDialogCard(
            label: title, width: Self.width, top: Self.top, canDismiss: !model.isRemoving && !model.isUnconfirmed, onCancel: cancel, onConfirm: remove
        ) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: title)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Color(nsColor: Metrics.text))
                        .accessibilityAddTraits(.isHeader)
                    Text(verbatim: Words.removeMacMessage(keyStays: model.keyStays, isGone: model.isKeyGone))
                        .font(.system(size: 13))
                        .lineSpacing(ControlRoomCloseCardMetrics.lineSpacing(size: 13))
                        .foregroundStyle(Color(nsColor: ControlRoomCloseCardMetrics.message))
                }
                if model.keyStays {
                    Text(verbatim: Words.removeMacKeyStays(model.name))
                        .font(.system(size: 12.5))
                        .lineSpacing(ControlRoomAddMacCardMetrics.lineSpacing(size: 12.5))
                        .foregroundStyle(Color(nsColor: ControlRoomChoiceMetrics.warning))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        } buttons: {
            ControlRoomCardButton(title: model.isUnconfirmed ? Words.limitClose : Words.paneCloseCancel, isEnabled: !model.isRemoving, action: cancel)
            if !model.isUnconfirmed {
                ControlRoomCardButton(
                    title: Words.removeMac, kind: .destructive, progress: model.isRemoving ? Words.removeMacRemoving : nil, action: remove
                )
            }
        }
        .onChange(of: model.isUnconfirmed) { announce(Words.removeMacKeyStays(model.name)) }
    }

    private func cancel() {
        guard !model.isRemoving else { return }
        dialogs.close()
    }

    private func remove() {
        let opening = dialogs.openings
        // At once: a second Return finds it under way.
        Task.immediate {
            if await model.remove() { dialogs.close(opening: opening) }
        }
    }
}
