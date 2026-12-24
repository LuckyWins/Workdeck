import Observation

/// Control Room's cards beside the close card (dialogs spec §3): one at a time, the close card included. The grid
/// controller owns it, as it owns the close card and the keyboard under both: a card that opens takes the keyboard and
/// closes the pane picker, one that closes gives the keyboard back, and a close question or a failure that came up
/// meanwhile shows then. What a card holds lives in its model, in memory while it is open.
@MainActor @Observable
final class ControlRoomDialogs {
    enum Kind {
        case welcome(WelcomeModel)
        case newChat(NewChatModel)
        case limit(LimitSwitchModel)
        case addMac(AddMacModel)
        case removeMac(RemoveMacModel)
        case renameMac(RenameMacModel)
        case macHelp(ControlRoomMacHelp)
        case ownGrid(OwnGridModel)
    }

    private(set) var open: Kind?
    /// Counts the openings: each one is a new card (its fields and its hold on the keyboard), even when one closes and
    /// another opens before the window is drawn.
    private(set) var openings = 0
    /// What the open card's keys and a click on its dim do, from the card itself (`cardActions`); none until it is drawn.
    @ObservationIgnored private var actions: ControlRoomCardActions?
    /// Whether another of the window's cards shows; set by the grid controller.
    @ObservationIgnored var isBlocked: () -> Bool = { false }
    /// Runs a change of `open` with what it does to the keyboard and the other cards; set by the grid controller.
    @ObservationIgnored var changing: (_ change: () -> Void) -> Void = { $0() }
    /// "Add a Mac…" on the New chat card: its card takes the open one's place; set by the grid controller.
    @ObservationIgnored var openAddMac: () -> Void = {}
    /// The New chat card whose place the Add a Mac card took: it comes back as it was left once that one is done.
    @ObservationIgnored private var givenWay: NewChatModel?

    var isAddingMac: Bool { if case .addMac = open { true } else { false } }

    /// Opens a card; `false`, and nothing changes, while any card shows, the close card included.
    @discardableResult
    func show(_ kind: Kind) -> Bool {
        guard open == nil, !isBlocked() else { return false }
        changing { replace(with: kind) }
        return true
    }

    /// Shows the Add a Mac card in the New chat card's place.
    func showInPlace(_ model: AddMacModel) {
        guard case let .newChat(newChat) = open else { return model.close() }
        changing {
            replace(with: .addMac(model))
            givenWay = newChat
        }
    }

    /// The open card is done, however it was answered.
    func close() {
        guard open != nil else { return }
        let back = givenWay
        changing {
            discard()
            if let back { replace(with: .newChat(back)) }
        }
    }

    private func replace(with kind: Kind) {
        (open, actions) = (kind, nil)
        openings += 1
    }

    /// The card of opening `opening` is done, once what its button began is over: closes it while it is still the open one.
    /// Its window may have closed meanwhile, and another card be open.
    func close(opening: Int) {
        guard opening == openings else { return }
        close()
    }

    /// The window closed, or Workdeck quits: its card goes with it, and gives no keyboard back.
    func discard() {
        if case let .addMac(model) = open { model.close() }
        (open, actions, givenWay) = (nil, nil, nil)
    }

    /// The card of opening `opening` tells what its answers do, each time it is drawn. SwiftUI may draw a card once more
    /// as it takes it away: a card that closed answers nothing any more, least of all for the next one.
    func cardActions(_ actions: ControlRoomCardActions, opening: Int) {
        guard open != nil, opening == openings else { return }
        self.actions = actions
    }

    /// The open card's key, from the window's keys: Esc its Cancel, Return and ⌘↩ its main button. A card not drawn yet
    /// can only be cancelled.
    func answer(_ answer: ControlRoomCardAnswer) {
        switch answer {
        case .confirm:
            actions?.onConfirm()
        case .cancel:
            if let actions {
                actions.onCancel()
            } else {
                close()
            }
        }
    }

    /// A click on the dim: Cancel, unless the card keeps what was typed in it.
    func dimClicked() {
        if let actions, actions.canDismiss() {
            actions.onCancel()
        }
    }
}
