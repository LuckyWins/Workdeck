import CoreGraphics
import Foundation
import Observation
import OSLog

/// The state the terminal grid's window, panes and picker share (control room terminals spec §4, §7, §7a, §8): the
/// grid, which pane has the keyboard, the zoom, the picker, and the rules for placing a chat. The panes the user set are
/// pinned; the others fill themselves with the chats in Workdeck's tmux (part 2b spec §3, §4). App-level like
/// `ControlRoomController`; it holds session names only, never a chat's text.
@MainActor @Observable
final class ControlRoomGridController {
    private(set) var grid: ControlRoomGrid {
        didSet {
            forgetPanesOffScreen()
            noteOtherMacsPanes()
            let numbers = grid.paneNumbers
            if numbers != paneNumbers { paneNumbers = numbers }
        }
    }
    /// The slot of each session on screen. The list reads it in the place of `grid`, which every step of a border's drag
    /// changes, and with it would work out all its rows again.
    private(set) var paneNumbers: [String: Int] = [:]
    /// The user's own grids as they were saved, in the order they were made: the switch draws these. The one shown may have
    /// other sizes since (`grid`).
    private(set) var ownGrids: [ControlRoomGridLayout]
    static let ownGridLimit = 3
    /// How large the grid is drawn, for the card that draws it smaller.
    var panesSize = CGSize.zero
    /// The shown layout's sizes changed since they were last written.
    @ObservationIgnored private var isResized = false
    /// Sessions whose pane's client ended (detached, tmux gone, its session ended) or did not start, since the pane
    /// last attached; told by the panes. A pane that leaves the screen, or the window's closing, forgets it.
    private(set) var endedClients: Set<String> = []
    /// How many times each session's pane attached again this opening: a new number gives the pane a new terminal,
    /// which attaches.
    private(set) var attaches: [String: Int] = [:]
    /// The panes of other Macs' chats that have had a terminal since they came on screen: its last screen stays while their Mac
    /// is away. The others are not tried before that Mac's state says that the chat is there.
    private var otherMacsPanes: Set<String> = []
    /// Those of them whose Mac's link ended since: the next one's first state attaches them again.
    @ObservationIgnored private var cutOff: Set<String> = []
    /// The sessions of other Macs' chats in the grid that ran one since their Mac's link is up, hidden panes' too.
    @ObservationIgnored private var seenThere: Set<String> = []
    /// The tries to attach each pane of another Mac's chat, for as long as the window is open: whatever that Mac says in between,
    /// it cannot have a client started more often.
    private var tries: [String: Tries] = [:]
    /// The attempt (`attaches`) that drew last in each of those panes: its screen stays until the next one draws.
    private(set) var drawn: [String: Int] = [:]
    /// Other Macs' chats whose pane × closed, by session: they go on there, and the fill leaves them out until they are placed
    /// again or the window closes. `.some(nil)`: its Mac was away, and the chat its session comes back with is the one.
    @ObservationIgnored private var closedHere: [String: String?] = [:]
    /// The chat the window opens for (`showOtherMacsChat`), until the first tmux read says which panes are free.
    @ObservationIgnored private var dueChat: String?
    /// The pane that is first responder; set by the panes. The pane it leaves may fill (`protectionChanged`).
    var keyboardSlot: Int? {
        didSet { protectionChanged(from: oldValue, to: keyboardSlot) }
    }
    /// A pane to make first responder; the pane clears it with `focusHandled()`.
    private(set) var focusRequest: Int? {
        didSet { protectionChanged(from: oldValue, to: focusRequest) }
    }
    private(set) var zoomedSlot: Int? {
        didSet { protectionChanged(from: oldValue, to: zoomedSlot) }
    }
    /// The feed's column is hidden (⌥⌘0, the toolbar's button); remembered. Nothing to do with the fill.
    private(set) var isChatPanelHidden: Bool
    /// The Macs whose chats the open list folds under their heading, by their parts' IDs; remembered.
    private(set) var foldedMacs: Set<String>
    /// The feed's column's width, 368–640 pt: live while its border is dragged, stored when the drag ends; hiding the
    /// panel keeps it.
    private(set) var chatPanelWidth: CGFloat
    /// The pane whose picker shows.
    var pickerSlot: Int? {
        didSet { protectionChanged(from: oldValue, to: pickerSlot) }
    }
    /// Counts the picker's openings: each one is a new picker (its field, search and selection), even when it closes
    /// and opens again before the window is drawn.
    private(set) var pickerOpenings = 0
    /// The pane that had the keyboard when the picker opened: the picker's field takes the keyboard while it shows, and
    /// gives it back when it is done (spec §8: placing a chat never moves the keyboard).
    @ObservationIgnored private var keyboardBeforePicker: Int? {
        didSet { protectionChanged(from: oldValue, to: keyboardBeforePicker) }
    }
    /// The picker's field while it holds the keyboard: let go when the picker closes, and handed back to whoever had it
    /// before (the list) when no pane did. Set by the field.
    @ObservationIgnored var pickerKeyboard: ControlRoomPickerKeyboard?
    /// The window's other cards (dialogs spec §3): one card at a time, the close card included.
    let dialogs = ControlRoomDialogs()
    /// A pane's × that asks before its chat ends (pane close spec): the window's close card shows while it is set, once
    /// no dialog is open. Its pane is protected meanwhile, so End Chat finds the chat it asked about there.
    private(set) var closeConfirmation: ControlRoomCloseConfirmation? {
        didSet {
            keysCountFrom = nil
            protectionChanged(from: oldValue?.slot, to: closeConfirmation?.slot)
        }
    }
    /// From when Return and Esc answer the close card (`keyGrace` after it shows): for a question in the place of a dialog
    /// or a failure, and for a failure, which comes by itself; `nil` for any other question, which takes them at once. The
    /// same for a dialog that comes back and for the last step of Add a Mac (`answerDialogByKey`).
    @ObservationIgnored private var keysCountFrom: ContinuousClock.Instant?
    /// End Chat cannot be undone: a Return pressed twice on the card before, or meant for it, must not reach the question that
    /// takes its place; and a Return or an Esc meant for a pane must not answer a failure nobody has read.
    private static let keyGrace: Duration = .milliseconds(500)
    /// tmux could not end the chat a pane's × ended (pane close spec): the window's card says so until its OK, once no
    /// dialog is open.
    private(set) var closeFailed = false
    /// Why each chat that ended did not go on (past chats spec §3), the first one first: the same card says so until its OK,
    /// one after another, after a `closeFailed`.
    private var continueFailures: [ControlRoomContinueFailure] = []
    /// Those answered, which tells two alike apart.
    @ObservationIgnored private var answeredFailures = 0
    /// The one the card says, or will.
    var continueFailure: ControlRoomContinueFailure? { continueFailures.first }
    /// How each chat was continued last (`continueChat`), by session ID.
    private var continued: [String: Continuation] = [:]
    /// Chats asked to go on (`continueEnded`, a drop) whose account is being read.
    private var awaitingAccount: Set<String> = []
    /// The pane that had the keyboard when a card came up (close dialog spec): the card holds the keyboard while
    /// it shows, as the picker's field does, and this pane gets it back when the card goes, after End Chat once the end
    /// is over, unless the close emptied it. Protected meanwhile.
    @ObservationIgnored private var keyboardBeforeCard: Int? {
        didSet { protectionChanged(from: oldValue, to: keyboardBeforeCard) }
    }
    /// The pane the keyboard would go back to went away under the card: it goes to nobody (`letGoOfKeyboard`).
    @ObservationIgnored private var cardGivesToNobody = false
    /// The card's hold on the keyboard while it has it, set by the card (`cardTookKeyboard`): let go when the card
    /// is done, and handed back to whoever had it before (the list, the composer) when no pane did.
    @ObservationIgnored private var cardKeyboard: ControlRoomPickerKeyboard?
    /// Takes the window's keyboard for a card at once, as the card comes up and before any key can answer it, so
    /// no pane's terminal or the composer keeps it under the card (a Return after the card is gone, or a ⌘V, would
    /// reach it); set by the window. The card's own hold takes it once the card is drawn.
    @ObservationIgnored var takeKeyboardForCard: (() -> ControlRoomPickerKeyboard?)?
    /// Gives the chat list the window's keyboard while no view outside a card has it; set by the window.
    @ObservationIgnored var giveListKeyboard: (() -> Void)?
    /// Whether Control Room's window has the keyboard now; set by the window.
    @ObservationIgnored var isKeyWindow: () -> Bool = { false }
    /// What has the keyboard in Control Room's window, a field or another view; set by the window.
    @ObservationIgnored var keyboardOwner: () -> ObjectIdentifier? = { nil }
    /// The keys that went down in Control Room's window so far (`keyWasPressed`).
    @ObservationIgnored private var keyPresses = 0
    /// Panes whose × is being worked out or carried out: another click on them meanwhile does nothing, and they are
    /// protected, so the chat the × was about is still there to end; so are the panes of chats that move to another
    /// account (`moves`). One that is done may fill.
    @ObservationIgnored private var closing: Set<Int> = [] {
        didSet {
            if !oldValue.isSubset(of: closing) { requestFill() }
        }
    }
    /// Those of the `closing` panes whose chat End Chat is ending: a card's keyboard goes back once that is over.
    @ObservationIgnored private var confirmedEnds: Set<Int> = []
    /// Chats that go on on another account (`beginMove`), by the tmux session that ends, each with the pane that showed it.
    @ObservationIgnored private var moves: [String: Move] = [:]
    /// Panes kept for chats that are starting, by the name their tmux session will have (`reserve`); protected meanwhile.
    private var reservations: [String: Reservation] = [:]
    /// The tmux sessions of chats that came to the pane kept for them while the window was closed, until the first tmux
    /// read of the next opening, which keeps them: their agents may not have reported yet.
    @ObservationIgnored private var arrivals: Set<String> = []
    /// The chats that ended, for the picker, and what continues them; set by the app.
    @ObservationIgnored var pastChats: PastChats?
    @ObservationIgnored var continuer: (any ChatContinuing)?
    /// What the New chat card reads and starts with; set by the app.
    @ObservationIgnored var newChatSources: (() -> NewChatSources)?
    /// What the limit card of a chat reads and moves it with, by the chat's session ID; set by the app.
    @ObservationIgnored var limitSwitchSources: ((_ sessionID: String) -> LimitSwitchSources)?
    /// The names of the accounts that are on; set by the app.
    @ObservationIgnored var accountsOn: () -> [String] = { [] }
    /// What the setup check is about; `nil` checks nothing and greets no one. Set by the app once it knows that no test
    /// hosts it.
    @ObservationIgnored var setupSources: (() -> SetupSources)?
    /// Whether first run's card may come up by itself now.
    @ObservationIgnored var mayGreet: () -> Bool = { true }
    /// The setup check, for the line under the list and the card; made as the window first opens.
    private(set) var setup: SetupModel?
    /// The window opened for someone first run's card has not greeted, and another card was in its way.
    @ObservationIgnored private var greetingIsDue = false
    /// The other Macs, for the list's section and the cards that add and remove one; set by the app.
    var macs: ControlRoomMacs?
    /// The card the window opens for (`showMacCard`).
    @ObservationIgnored private var dueCard: (() -> ControlRoomDialogs.Kind?)?
    /// Counts the window's openings and closings: a close that waited across one does nothing more.
    @ObservationIgnored private var openings = 0

    @ObservationIgnored private let controlRoom: ControlRoomController
    @ObservationIgnored private let store: ControlRoomGridStore
    @ObservationIgnored private let bringForward: () -> Void
    /// The time, never set back as the wall clock may be; tests give their own.
    @ObservationIgnored private let clock: () -> ContinuousClock.Instant
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    /// Gone sessions are pruned once per opening, at the first tmux read; the automatic panes fill only after it.
    @ObservationIgnored private var hasPruned = false
    /// Sessions placed since the window opened: a new chat's agent has not reported yet, so the first tmux read does not
    /// list it, and the prune must not empty its pane. Observed: such a pane attaches at once (`mayAttach`).
    private var placedThisOpening: Set<String> = []
    /// Steps under way (`step`): a fill one asks for waits for the outermost one's end.
    @ObservationIgnored private var steps = 0
    @ObservationIgnored private var fillIsDue = false

    init(
        controlRoom: ControlRoomController, store: ControlRoomGridStore, bringForward: @escaping () -> Void,
        clock: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.controlRoom = controlRoom
        self.store = store
        self.bringForward = bringForward
        self.clock = clock
        self.sleep = sleep
        let stored = store.load()
        grid = stored
        paneNumbers = stored.paneNumbers
        ownGrids = store.loadOwnGrids()
        isChatPanelHidden = store.loadChatPanelHidden()
        foldedMacs = store.loadFoldedMacs()
        chatPanelWidth = store.loadChatPanelWidth()
        // The controller tells each finished tmux refresh; the first one of an opening prunes. Each read and each change
        // of the chats in tmux (a chat came, went or changed its state) fills the automatic panes.
        controlRoom.onTmuxRead = { [weak self] in self?.tmuxWasRead() }
        controlRoom.onTmuxChatsChange = { [weak self] in self?.requestFill() }
        controlRoom.onOtherMacChange = { [weak self] in self?.otherMacChanged($0) }
        controlRoom.onOtherMacGone = { [weak self] in self?.forgetFold(of: $0) }
        dialogs.isBlocked = { [weak self] in self?.showsCloseCard ?? false }
        dialogs.changing = { [weak self] change in
            guard let self else { return change() }
            changingCard {
                let wasAddingMac = dialogs.isAddingMac
                change()
                showWaitingQuestion()
                // Another that opens meanwhile takes its keys at once.
                if dialogs.open != nil { keysCountFrom = wasAddingMac ? clock() + Self.keyGrace : nil }
                // Its last step comes by itself: a second Return, meant for the step before, would close it unread.
                if case .addMac(let model) = dialogs.open {
                    model.onAdded = { [weak self] in
                        guard let self else { return }
                        keysCountFrom = clock() + Self.keyGrace
                    }
                }
            }
        }
        dialogs.openAddMac = { [weak self] in
            guard let self, let macs else { return }
            dialogs.showInPlace(AddMacModel(sources: macs.adding))
        }
    }

    /// ⌥⌘0 and the toolbar's panel button.
    func toggleChatPanel() {
        isChatPanelHidden.toggle()
        store.saveChatPanelHidden(isChatPanelHidden)
    }

    /// The panel's border is being dragged: the width follows, in memory only.
    func resizeChatPanel(to width: CGFloat) {
        chatPanelWidth = ControlRoomChatPanelWidth.clamped(width)
    }

    /// The drag ended: the width is kept for the next showing and launch.
    func chatPanelResizeEnded() {
        store.saveChatPanelWidth(chatPanelWidth)
    }

    func windowOpenChanged(_ isOpen: Bool) {
        step {
            openings += 1
            resizeEnded()
            // The question, a failure and a dialog belong to the window they were raised in, and so does the card's
            // keyboard.
            closeConfirmation = nil
            closeFailed = false
            continueFailures = []
            dialogs.discard()
            keyboardBeforeCard = nil
            cardGivesToNobody = false
            let held = cardKeyboard
            cardKeyboard = nil
            held?.release()
            endedClients = []
            attaches = [:]
            // A placement belongs to its opening: the next one's first pass must not count it (`mayAttach`).
            placedThisOpening = []
            otherMacsPanes = []
            cutOff = []
            seenThere = []
            tries.keys.forEach(stopWaiting)
            tries = [:]
            drawn = [:]
            closedHere = [:]
            hasPruned = false
            greetingIsDue = false
            if isOpen {
                // As it was, automatic panes too; the first tmux read empties those whose chat is gone, and they fill.
                grid = store.load()
                if !controlRoom.tmuxIsAvailable { openDueChat() }
            } else {
                dueChat = nil
                keyboardSlot = nil
                focusRequest = nil
                zoomedSlot = nil
                closePicker()
                pastChats?.forget()
            }
        }
        if isOpen { makeSetup() }
        let card = isOpen ? dueCard?() : nil
        dueCard = nil
        if let card { dialogs.show(card) }
        if isOpen { greet() }
    }

    // MARK: First run

    /// First run's card (dialogs spec §6), for someone who has not seen it: now, or once the window's other cards are done.
    func greet() {
        greetingIsDue = !store.loadWelcomeShown()
        greetWhenFree()
    }

    private func greetWhenFree() {
        guard greetingIsDue, !showsCard else { return }
        greetingIsDue = false
        // Opened by hand, it was seen meanwhile.
        guard !store.loadWelcomeShown(), mayGreet(), let card = setupCard() else { return }
        dialogs.show(card)
    }

    /// Opens the setup card, from the line under the list or from Settings; `false` while any card shows.
    @discardableResult
    func openSetup() -> Bool {
        guard setupSources != nil else { return false }
        return showMacCard { [weak self] in self?.setupCard() }
    }

    private func setupCard() -> ControlRoomDialogs.Kind? {
        makeSetup()
        setup?.willShow()
        return setup.map { .setup($0) }
    }

    private func makeSetup() {
        if setup == nil, let setupSources { setup = SetupModel(sources: setupSources(), store: store) }
    }

    // MARK: Picker

    /// "Show a chat", the title's ⌄. The picker's field takes the keyboard, so no pane has it while it shows; moving an
    /// open picker to another pane keeps the pane to give it back to. None opens while a card shows.
    func openPicker(for slot: Int) {
        step {
            guard !showsCard, !isMoving(slot) else { return }
            if pickerSlot == nil {
                keyboardBeforePicker = keyboardSlot
                keyboardSlot = nil
                pickerOpenings += 1
                pastChats?.refresh()
            }
            pickerSlot = slot
        }
    }

    /// A pane header's title and ⌄: opens its picker, or, when that is open (its header lifted above the scrim), closes it
    /// as Esc does.
    func togglePicker(for slot: Int) {
        step {
            if pickerSlot == slot {
                finishPicker()
            } else {
                openPicker(for: slot)
            }
        }
    }

    func closePicker() {
        step {
            pickerSlot = nil
            keyboardBeforePicker = nil
            let keyboard = pickerKeyboard
            pickerKeyboard = nil
            keyboard?.release()
        }
    }

    /// The picker is done (a pick, "Leave pane N empty", Esc, a click outside it, a layout that hides its pane): it
    /// closes, and the pane that had the keyboard before it opened takes it back, unless the zoom now hides that pane
    /// (R20). When no pane had it, the picker's field gives it back to whoever had it (the list).
    func finishPicker() {
        step {
            let back = keyboardBeforePicker
            let keyboard = pickerKeyboard
            closePicker()
            if let back {
                if zoomedSlot == nil || zoomedSlot == back {
                    focus(back)
                }
            } else {
                keyboard?.giveBack()
            }
        }
    }

    /// Return or a click in the picker (spec §7): its chat goes into the picker's pane (one on screen swaps places, one that
    /// ended is continued there), or "Leave pane N empty" empties it; each pins the pane (part 2b spec §3), a chat that ended
    /// once it comes. "New chat here" opens the New chat card for the pane. A chat that left Workdeck's tmux meanwhile is not
    /// placed. A chat the pick pushed out of the pane may go into a free automatic one.
    func choose(_ item: ControlRoomPickerItem) {
        step {
            guard let slot = pickerSlot else { return }
            switch item {
            case let .chat(name):
                if accepts([name], in: slot) {
                    put(name, in: slot)
                }
            case let .past(id):
                // The picker gives the pane its keyboard back, and it stays there. One whose account is read goes on already.
                if let chat = pastChats?.chat(ofRow: id), !awaitingAccount.contains(chat.sessionID) {
                    continueChat(chat, in: .picked(slot), takesKeyboard: false)
                }
            case .newChat:
                // The card closes the picker as it opens, and has the keyboard then.
                openNewChat(target: .slot(slot))
            case .leaveEmpty:
                clear(slot)
                setPinned(true, slot)
                sendElsewhere(from: slot)
            }
            finishPicker()
            requestFill()
        }
    }

    /// Whether a drop of `items` on `slot` would be taken: exactly one row of the list, a pane the layout shows and whose chat
    /// does not move to another account. A tmux session is one the window knows, of a chat that does not move either. A chat
    /// that ended is one of the list's that can go on, or runs by now, and the pane is kept for no other. Text dragged from
    /// another app is none of these.
    func accepts(_ items: [String], in slot: Int) -> Bool {
        guard items.count == 1, let text = items.first, grid.visibleSlots.contains(slot), !isMoving(slot) else { return false }
        switch ControlRoomDragPayload(text) {
        case let .session(name):
            return controlRoom.tmuxChats[name] != nil && moves[name] == nil
        case let .ended(id):
            guard !reservedSlots.contains(slot), let chat = listed(id) else { return false }
            return controlRoom.isRunning(chat: id) || canContinueEnded(chat)
        }
    }

    /// A list row dropped on a pane (spec §7), when `accepts` takes it; anything else changes nothing. A live chat is placed,
    /// swapping with its pane when on screen, and the pane pinned; one that ended goes on there as one picked for the pane
    /// does. The keyboard follows R20, as a pick does.
    func drop(_ items: [String], in slot: Int) -> Bool {
        step {
            guard accepts(items, in: slot), let text = items.first else { return false }
            switch ControlRoomDragPayload(text) {
            case let .session(name):
                put(name, in: slot)
            case let .ended(id):
                if controlRoom.isRunning(chat: id) {
                    controlRoom.open(id)
                } else if let chat = listed(id) {
                    continueEnded(chat, in: .picked(slot), takesKeyboard: false)
                }
            }
            requestFill()
            return true
        }
    }

    /// The list's row of a chat.
    private func listed(_ id: String) -> ControlRoomChat? {
        (controlRoom.ended + controlRoom.live).first { $0.id == id }
    }

    /// A chat the user put into `slot`, with the picker or a drop (R20). Under the zoom the zoom stays on `slot`: a terminal
    /// it now hides gets no keyboard back (`finishPicker`).
    private func put(_ session: String, in slot: Int) {
        placeKeepingKeyboard(session, in: slot)
        sendElsewhere(from: slot)
        if zoomedSlot != nil {
            zoomedSlot = slot
        }
    }

    /// `place` for a chat picked for `slot`: a pane that had the keyboard keeps it, now on its new chat; otherwise the
    /// keyboard stays with its terminal, which a swap may move.
    private func placeKeepingKeyboard(_ session: String, in slot: Int) {
        let keyboard = keyboardSlot
        let (picker, card) = (keyboardBeforePicker, keyboardBeforeCard)
        place(session, in: slot)
        if picker == slot { keyboardBeforePicker = slot }
        if card == slot { keyboardBeforeCard = slot }
        if keyboard == slot {
            // The chat's terminal takes the keyboard from the one that left the pane.
            keyboardSlot = slot
            focus(slot)
        }
    }

    // MARK: Grid

    /// Shows the layout of that identifier, with the sizes kept for it.
    func setLayout(_ layout: ControlRoomGridLayout) {
        guard layout.id != grid.layout.id,
              let known = (ControlRoomGridLayout.fixed + ownGrids).first(where: { $0.id == layout.id }) else { return }
        resizeEnded()
        apply(store.sized(known))
    }

    /// A smaller layout forgets the automatic panes it hides (pinned ones are remembered); a larger one fills its new
    /// automatic panes (part 2b spec §4).
    private func apply(_ layout: ControlRoomGridLayout) {
        step {
            var next = grid
            next.layout = layout
            next.forgetHiddenAutomatic()
            grid = next
            zoomedSlot = nil
            if let slot = keyboardSlot, !grid.visibleSlots.contains(slot) { keyboardSlot = nil }
            // No pane is left to take a request for a pane the layout hides.
            if let slot = focusRequest, !grid.visibleSlots.contains(slot) { focusRequest = nil }
            // A picker whose pane the layout hides is done, as with Esc.
            if let slot = pickerSlot, !grid.visibleSlots.contains(slot) { finishPicker() }
            save()
            // A chat there that ended while its pane was hidden.
            Set(grid.onScreen.compactMap { MacChatID.split($0)?.mac }).forEach(emptyGonePanes)
            requestFill()
        }
    }

    /// A border of the layout `layoutID` is being dragged: its sizes follow, in memory only. One for another layout, or
    /// of another form, is a drag the layout was switched or edited under.
    func resize(to shape: ControlRoomGridShape, of layoutID: String) {
        guard grid.layout.id == layoutID, shape.hasForm(of: grid.layout.shape), shape != grid.layout.shape else { return }
        grid.layout.shape = shape
        isResized = true
    }

    /// The drag ended, or its layout or window goes: the sizes are kept for that layout.
    func resizeEnded() {
        guard isResized else { return }
        isResized = false
        store.saveSizes(of: grid.layout)
    }

    // MARK: Own grids (pane sizes spec §6)

    /// Saves `shape` as a new grid, or in the place of the own grid `id`, and shows it with the sizes it has now. `false`,
    /// and nothing changes, when there are three already or `id` is none of them. The card saves first and closes then:
    /// closed first, it would give the keyboard to a pane the grid is about to lose, and then no one has it.
    @discardableResult
    func saveOwnGrid(_ shape: ControlRoomGridShape, replacing id: String?) -> Bool {
        let saved: ControlRoomGridLayout
        var grids = ownGrids
        if let id {
            guard let index = grids.firstIndex(where: { $0.id == id }) else { return false }
            saved = ControlRoomGridLayout(id: id, shape: shape)
            grids[index] = saved
        } else {
            guard grids.count < Self.ownGridLimit else { return false }
            saved = .own(shape)
            grids.append(saved)
        }
        resizeEnded()
        keep(grids, forgettingSizesOf: saved.id)
        apply(saved)
        return true
    }

    /// Takes one of the user's own grids away; when it is the one shown, 2×2 takes its place. No chat ends.
    func deleteOwnGrid(_ id: String) {
        guard ownGrids.contains(where: { $0.id == id }) else { return }
        resizeEnded()
        keep(ownGrids.filter { $0.id != id }, forgettingSizesOf: id)
        if grid.layout.id == id { apply(store.sized(.twoByTwo)) }
    }

    /// The switch's `+`, and Edit of the own grid `id`: opens the card that builds a grid.
    /// `false`, and nothing changes, while any card shows, for a fourth grid and for one that is not there.
    @discardableResult
    func openOwnGrid(editing id: String?) -> Bool {
        guard !showsCard else { return false }
        resizeEnded()
        let shape: ControlRoomGridShape
        if let id {
            guard let own = ownGrids.first(where: { $0.id == id }) else { return false }
            shape = store.sized(own).shape
        } else {
            guard ownGrids.count < Self.ownGridLimit else { return false }
            shape = grid.layout.shape
        }
        return dialogs.show(.ownGrid(OwnGridModel(
            shape: shape, editing: id,
            leaving: { [weak self] in self?.chatsLeaving(for: $0) ?? 0 },
            gridSize: { [weak self] in self?.panesSize ?? .zero },
            onSave: { [weak self] in _ = self?.saveOwnGrid($0, replacing: id) },
            onDelete: { [weak self] in id.map { self?.deleteOwnGrid($0) } }
        )))
    }

    private func keep(_ grids: [ControlRoomGridLayout], forgettingSizesOf id: String) {
        ownGrids = grids
        store.saveOwnGrids(grids)
        store.forgetSizes(of: id)
    }

    /// How many chats would leave the screen, and keep running, with `shape`: those past its last pane, less the automatic
    /// ones that a free automatic pane before it takes. An empty pane has none, and a chat that ended does not run.
    func chatsLeaving(for shape: ControlRoomGridShape) -> Int {
        let leaving = grid.visibleSlots.filter { $0 >= shape.paneCount && !isFree($0) }
        let free = grid.automaticSlots.filter { $0 < shape.paneCount && isFree($0) && !protectedSlots.contains($0) }.count
        let pinned = leaving.filter(grid.isPinned).count
        return pinned + max(0, leaving.count - pinned - free)
    }

    private func isFree(_ slot: Int) -> Bool {
        grid.session(in: slot).map(isEnded) ?? true
    }

    /// A hand placement (a pick, a drop, Open): pins its pane. A swap of two chats leaves the other pane's pin as it was;
    /// a chat moved out of a pinned pane into an empty one leaves that pane empty and unpinned (`ControlRoomGrid.place`).
    func place(_ session: String, in slot: Int) {
        place(session, in: slot, pins: true)
    }

    /// A chat remembered in a hidden slot (past the layout's count) leaves it, which ends empty and unpinned: nothing is
    /// swapped into a slot no one sees, and the target's chat becomes a candidate for the fill again. A chat on screen
    /// swaps with the target's.
    private func place(_ session: String, in slot: Int, pins: Bool) {
        step {
            let before = grid
            let from = grid.slot(of: session)
            var next = grid
            if let hidden = next.slots.firstIndex(of: session), !next.visibleSlots.contains(hidden), hidden != slot {
                next.clear(hidden)
                next.setPinned(false, hidden)
            }
            next.place(session, in: slot)
            if pins, !session.isEmpty { next.setPinned(true, slot) }
            grid = next
            placedThisOpening.insert(session)
            closedHere.removeValue(forKey: session)
            guard grid != before else { return }
            // A pane's terminal moves with its session, and the keyboard with the terminal: a swap of two panes on screen
            // moves the blue border along, and the pane an open picker or a card gives the keyboard back to.
            if let from {
                keyboardSlot = Self.carried(keyboardSlot, from: from, to: slot)
                keyboardBeforePicker = Self.carried(keyboardBeforePicker, from: from, to: slot)
                keyboardBeforeCard = Self.carried(keyboardBeforeCard, from: from, to: slot)
            }
            save()
        }
    }

    /// Where a pane is after the panes `from` and `to` swapped their sessions.
    private static func carried(_ pane: Int?, from: Int, to: Int) -> Int? {
        switch pane {
        case from?: to
        case to?: from
        default: pane
        }
    }

    func clear(_ slot: Int) {
        step {
            grid.clear(slot)
            if zoomedSlot == slot { zoomedSlot = nil }
            save()
        }
    }

    /// The pane header's pin (part 2b spec §3): pins a pane as it is, or unpins it, its chat staying until the fill
    /// moves it; an unpinned empty pane fills.
    func togglePin(_ slot: Int) {
        step {
            guard grid.visibleSlots.contains(slot) else { return }
            setPinned(!grid.isPinned(slot), slot)
            requestFill()
        }
    }

    func isPinned(_ slot: Int) -> Bool {
        grid.isPinned(slot)
    }

    /// Gives `slot` the keyboard. An open picker closes: it has the keyboard, which goes to the pane instead. While a
    /// card shows the card keeps it, and the pane gets it when the card goes.
    func focus(_ slot: Int) {
        step {
            guard grid.visibleSlots.contains(slot) else { return }
            closePicker()
            // A zoomed grid shows one pane: the zoom follows the focus.
            if zoomedSlot != nil { zoomedSlot = slot }
            // Nobody hears a key there, and one that attaches later would take the keyboard from where it is by then.
            if let session = grid.session(in: slot), isAway(session) {
                if !showsCard { giveListKeyboard?() }
                return
            }
            if showsCard {
                keyboardBeforeCard = slot
                // The pane that went away under the card is not the one that asks now.
                cardGivesToNobody = false
            } else {
                focusRequest = slot
            }
        }
    }

    func focusHandled() {
        focusRequest = nil
    }

    // MARK: Clients

    /// A pane's client ended (detached, tmux gone, its session ended) or did not start: the pane shows "Detached" or
    /// "ended" and gives up the keyboard's blue; nothing typed there reaches a chat. An automatic pane whose chat ended
    /// then fills (part 2b spec §10).
    func clientEnded(_ session: String) {
        step {
            endedClients.insert(session)
            if let slot = grid.slot(of: session), keyboardSlot == slot {
                keyboardSlot = nil
            }
            settleTries(of: session)
            attachLater(session)
            requestFill()
        }
    }

    /// The client of another Mac's pane shows the chat: `ssh`'s own words are not that.
    func clientDrew(_ session: String, attempt: Int) {
        guard otherMacsPanes.contains(session), attempt == attaches[session, default: 0], drawn[session] != attempt else { return }
        drawn[session] = attempt
        tries[session, default: Tries()].drewAt = clock()
    }

    /// A new terminal for `session`'s pane, which attaches, with the keyboard: a click on "Detached", or Open and the
    /// notch on a detached pane (R25).
    func attachAgain(_ session: String) {
        step {
            guard let slot = grid.slot(of: session) else { return }
            stopWaiting(for: session)
            renewTerminal(of: session)
            focus(slot)
        }
    }

    private func renewTerminal(of session: String) {
        endedClients.remove(session)
        attaches[session, default: 0] += 1
        forgetOldTerminals { $0 == session }
    }

    /// Those panes' terminals are not the ones a start found there: a chat that starts under a name of theirs is not back in
    /// an old one (`arrive`).
    private func forgetOldTerminals(where isGone: (String) -> Bool) {
        for (name, kept) in reservations where kept.onScreen.contains(where: isGone) {
            reservations[name]?.onScreen = kept.onScreen.filter { !isGone($0) }
        }
    }

    /// The pane's chat ended (spec §5, R17): its client ended, and tmux, read this opening, runs no chat in its
    /// session. Before tmux was read nothing is known to be gone. Another Mac's chat ended when that Mac says so.
    func isEnded(_ session: String) -> Bool {
        guard endedClients.contains(session) else { return false }
        if let place = place(of: session) { return place == .gone }
        return controlRoom.hasReadTmux && controlRoom.tmuxChats[session] == nil
    }

    /// The pane's client left while its session may still run: "Detached — click to attach again". Another Mac's is tried a few
    /// times first.
    func isDetached(_ session: String) -> Bool {
        guard endedClients.contains(session) else { return false }
        if let place = place(of: session) {
            guard place == .attached, let tried = tries[session] else { return false }
            return tried.wait == nil && tried.count >= Self.pauses.count
        }
        return !isEnded(session)
    }

    // MARK: Panes of other Macs' chats (other Macs spec §6, §7)

    /// How long after its client ended a pane is attached again, each time it does.
    private static let pauses: [Duration] = [.seconds(1), .seconds(2), .seconds(5), .seconds(10)]
    /// A client that showed the chat for this long was attached: its end begins the tries anew.
    private static let steady: Duration = .seconds(10)

    /// What a pane of another Mac's chat is; `nil` for a session of this Mac.
    func place(of session: String) -> ControlRoomPanePlace? {
        guard let there = MacChatID.split(session) else { return nil }
        guard let mac = controlRoom.otherMacs?.macs.first(where: { $0.id == there.mac }) else { return .gone }
        if case let .offline(_, since) = mac.status { return .offline(mac: mac.name, since: since) }
        guard let state = mac.state else { return .connecting(mac: mac.name) }
        guard controlRoom.tmuxChats[session] == nil else { return .attached }
        // The chat is there, and that Mac does not know its session yet.
        let isUnnamed = state.hasTmux && state.chats.contains { $0.tmuxSession == nil && WorkdeckTmux.isSessionName(there.name, forChat: $0.session) }
        return isUnnamed && (!otherMacsPanes.contains(session) || cutOff.contains(session)) ? .connecting(mac: mac.name) : .gone
    }

    /// Its Mac cannot be reached now, or has not said yet which chats it has.
    func isAway(_ session: String) -> Bool {
        switch place(of: session) {
        case .connecting, .offline: true
        case .attached, .gone, nil: false
        }
    }

    /// Its Mac is there with the chat, and a client is on its way: the first, or the next after one that ended.
    func isAttaching(_ session: String) -> Bool {
        guard otherMacsPanes.contains(session), place(of: session) == .attached, !isDetached(session) else { return false }
        return endedClients.contains(session) || drawn[session] != attaches[session, default: 0]
    }

    /// The name of the Mac the chat of `session` is on; `nil` for this one's.
    func macName(of session: String) -> String? { macNames(of: session)?.name }

    /// The same by the computer's own name, for tooltips and VoiceOver.
    func macFullName(of session: String) -> String? { macNames(of: session)?.fullName }

    func macNames(of session: String) -> MacNames? {
        MacChatID.split(session).flatMap { there in controlRoom.otherMacs?.macs.first { $0.id == there.mac }?.names }
    }

    /// Try Now in a pane.
    func tryMacNow(of session: String) {
        MacChatID.split(session).map { macs?.controller.tryNow($0.mac) }
    }

    /// A chat of another Mac asked for from outside the window (the notch): it goes where Open puts one, once the window is open.
    func showOtherMacsChat(_ id: String) {
        // Without tmux here nothing is read: it has no pane then.
        if controlRoom.isOpen, hasPruned || !controlRoom.tmuxIsAvailable { openAndReveal(id) } else { dueChat = id }
        bringForward()
    }

    /// Puts a chat of another Mac where Open puts one. With no pane for it, and for one outside Workdeck's tmux, only its row is
    /// highlighted: nothing opens in Terminal.
    func openOtherMacsChat(_ id: String) {
        if controlRoom.tmuxIsAvailable, let session = controlRoom.otherMacs?.paneNames[id], open(session, isNew: false) { return }
        controlRoom.pick(.chat(id))
    }

    /// Asked for from outside, its row may be anywhere in the list.
    private func openAndReveal(_ id: String) {
        unfold(partOf: id)
        openOtherMacsChat(id)
        if controlRoom.picked == .chat(id) { controlRoom.pickToReveal = .chat(id) }
    }

    /// One Mac's link or chats changed: its panes give up the keyboard as it goes, attach again as it is back, and empty when
    /// their chat was gone before they were attached.
    private func otherMacChanged(_ mac: MacID) {
        step {
            for session in grid.slots.compactMap({ $0 }) where MacChatID.split(session)?.mac == mac {
                if isAway(session) {
                    if otherMacsPanes.contains(session) { cutOff.insert(session) }
                    seenThere.remove(session)
                    settleTries(of: session)
                    stopWaiting(for: session)
                    if let slot = grid.slot(of: session) { letGoOfKeyboard(slot) }
                } else if place(of: session) == .gone {
                    stopWaiting(for: session)
                } else if cutOff.remove(session) != nil {
                    renewTerminal(of: session)
                } else if endedClients.contains(session) {
                    // It is back, or another chat runs in a session that had ended.
                    attachLater(session)
                }
            }
            noteOtherMacsPanes()
            emptyGonePanes(of: mac)
            requestFill()
        }
    }

    /// A click on a Mac's heading in the list.
    func toggleFold(_ part: String) {
        foldedMacs.formSymmetricDifference([part])
        store.saveFoldedMacs(foldedMacs)
    }

    /// The part of the list with this chat or tmux session: one asked for from elsewhere is there to see.
    func unfold(partOf id: String) {
        unfold(MacChatID.split(id)?.mac.text ?? "")
    }

    func unfold(_ part: String) {
        if foldedMacs.contains(part) { toggleFold(part) }
    }

    /// A Mac was removed; with the last one the headings go, this Mac's too.
    private func forgetFold(of mac: MacID) {
        unfold(mac.text)
        if controlRoom.otherMacs?.macs.isEmpty != false { unfold("") }
    }

    /// Panes of `mac`'s chats that are gone, but those with a last screen, which say "ended", and hidden ones, whose chat may only
    /// be between the two of a `/clear`; all of a Mac that was removed here.
    private func emptyGonePanes(of mac: MacID) {
        let isRemoved = controlRoom.otherMacs?.name(of: mac) == nil
        let kept = isRemoved ? [] : otherMacsPanes.union(seenThere.subtracting(grid.onScreen))
        let gone = grid.slots.compactMap { $0 }.filter { MacChatID.split($0)?.mac == mac && place(of: $0) == .gone && !kept.contains($0) }
        guard !gone.isEmpty else { return }
        for slot in gone.compactMap(grid.slot(of:)) {
            letGoOfKeyboard(slot)
            if zoomedSlot == slot { zoomedSlot = nil }
        }
        grid.keepOnly(Set(grid.slots.compactMap { $0 }).subtracting(gone))
        save()
    }

    /// A pane that may attach has its terminal from now on, for as long as it is on screen.
    private func noteOtherMacsPanes() {
        guard !otherMacsPanes.isEmpty || controlRoom.otherMacs?.macs.isEmpty == false else { return }
        seenThere.formUnion(grid.slots.compactMap { $0 }.filter { place(of: $0) == .attached })
        let panes = Set(grid.onScreen.filter { otherMacsPanes.contains($0) || place(of: $0) == .attached })
        guard panes != otherMacsPanes else { return }
        for session in otherMacsPanes.subtracting(panes) {
            cutOff.remove(session)
            settleTries(of: session)
            stopWaiting(for: session)
            drawn[session] = nil
        }
        otherMacsPanes = panes
    }

    /// The connection may have broken under the client a moment before the link says so, or the Mac there took no more of them.
    private func attachLater(_ session: String) {
        var tried = tries[session] ?? Tries()
        guard place(of: session) == .attached, tried.wait == nil, tried.count < Self.pauses.count else { return }
        let pause = Self.pauses[tried.count]
        tried.wait = Task { [weak self, sleep] in
            guard (try? await sleep(pause)) != nil, !Task.isCancelled, let self else { return }
            tries[session]?.wait = nil
            guard place(of: session) == .attached, endedClients.contains(session) else { return }
            tries[session]?.count += 1
            renewTerminal(of: session)
        }
        tries[session] = tried
    }

    private func stopWaiting(for session: String) {
        tries[session]?.wait?.cancel()
        tries[session]?.wait = nil
    }

    /// A client is over: one that held begins the tries anew.
    private func settleTries(of session: String) {
        guard let drewAt = tries[session]?.drewAt else { return }
        if clock() - drewAt >= Self.steady { tries[session]?.count = 0 }
        tries[session]?.drewAt = nil
    }

    // MARK: Closing a pane (pane close spec)

    /// A pane's ×: a chat idle with an empty prompt box, alone in its tmux session, ends at once, any other asks first
    /// (`closeConfirmation`); a pane whose chat ended is only emptied, with no tmux call. The screen is read only for an
    /// idle chat alone in its session, and only to see what its box holds. `shown` is the session the pane showed when
    /// × was clicked: a pane that shows another one by the time this runs is left alone. Nothing happens while the pane
    /// is being closed or a close card shows or waits: a question is never swapped for another under the user, nor raised
    /// over a failure the window shows. A question that comes while a dialog is open waits for it (`showsCloseCard`).
    func close(_ slot: Int, session shown: String) async {
        guard closeConfirmation == nil, !closeFailed, continueFailure == nil, !closing.contains(slot),
              shownSession(in: slot) == shown else { return }
        let session = shown
        // Another Mac's chat goes on there: only its terminal here is taken away.
        if MacChatID.split(session) != nil {
            if let chat = controlRoom.tmuxChats[session]?.chat.sessionID {
                closedHere[session] = .some(chat)
            } else if isAway(session) {
                closedHere[session] = .some(nil)
            }
            return emptyClosedPane(slot)
        }
        if isEnded(session) {
            emptyClosedPane(slot)
            return
        }
        closing.insert(slot)
        defer { closing.remove(slot) }
        let opening = openings
        // `kill-session` ends every pane and chat of the session, not only the one the pane is about: told from a
        // listing made now, as Control Room lists tmux again only when its chats change, not when a pane is split.
        var shared = await sharedByListingNow(session)
        guard openings == opening, shownSession(in: slot) == session else { return }
        var chat = controlRoom.tmuxChats[session]
        var screen: ChatScreen?
        if let read = chat, read.status == .idle, shared == false {
            screen = await controlRoom.writer.readComposer(sessionID: read.chat.sessionID)
            shared = await sharedByListingNow(session)
            guard openings == opening, shownSession(in: slot) == session else { return }
            // The chat may have moved on while its screen was read: its state and its session's now count, and the
            // screen only while it is still the session's chat.
            chat = controlRoom.tmuxChats[session]
            if chat?.chat.sessionID != read.chat.sessionID {
                screen = nil
            }
        }
        switch ControlRoomPaneClose.decide(state: chat?.state, shared: shared, screen: screen) {
        case .now:
            await end(session, in: slot, opening: opening)
        case let .ask(reason):
            // A question that came up while the screen was read is about another pane: it stays.
            guard closeConfirmation == nil else { return }
            changingCard {
                closeConfirmation = ControlRoomCloseConfirmation(slot: slot, session: session, reason: reason)
            }
        }
    }

    /// The card's "End Chat" (Return, its button): takes the question at once, then ends the session it asked about,
    /// only while its pane still shows it, in a task it returns; a second answer finds no question. The pane is
    /// `closing` before the question goes, so it stays protected until the end is done. The keyboard waits for the end
    /// (a Return pressed again meanwhile reaches no chat, so none sends what its box holds), then goes back.
    @discardableResult
    func beginConfirmedClose() -> Task<Void, Never>? {
        guard let confirmation = closeConfirmation else { return nil }
        let slot = confirmation.slot
        let isFree = closing.insert(slot).inserted
        if isFree { confirmedEnds.insert(slot) }
        changingCard {
            closeConfirmation = nil
        }
        guard isFree else { return nil }
        let opening = openings
        return Task {
            defer {
                closing.remove(slot)
                confirmedEnds.remove(slot)
                giveCardKeyboardBack()
            }
            await end(confirmation.session, in: slot, opening: opening)
        }
    }

    /// `beginConfirmedClose`, waited for.
    func confirmClose() async {
        await beginConfirmedClose()?.value
    }

    /// The card's Cancel: nothing changes.
    func cancelClose() {
        guard closeConfirmation != nil else { return }
        changingCard {
            closeConfirmation = nil
        }
    }

    /// The failure's card shows only while no question does: the window never has two cards at once.
    var showsCloseFailure: Bool {
        showsCloseCard && closeConfirmation == nil
    }

    private enum Failure: Equatable {
        case notEnded
        /// How many were answered before it.
        case notContinued(Int)
    }

    private var shownFailure: Failure? {
        guard showsCloseFailure else { return nil }
        return closeFailed ? .notEnded : continueFailure.map { _ in .notContinued(answeredFailures) }
    }

    /// The failure's OK: the next one shows after it.
    func dismissCloseFailure() {
        guard closeFailed || continueFailure != nil else { return }
        changingCard {
            if closeFailed {
                closeFailed = false
            } else {
                continueFailures.removeFirst()
                answeredFailures += 1
            }
        }
    }

    /// The close card shows: the question, or a failure. Either waits while a dialog is open, and shows after it.
    var showsCloseCard: Bool {
        dialogs.open == nil && (closeConfirmation != nil || closeFailed || continueFailure != nil)
    }

    /// A card shows, a dialog or the close card. It holds the keyboard meanwhile, the window's keys are its own, and no
    /// picker opens.
    var showsCard: Bool {
        dialogs.open != nil || showsCloseCard
    }

    /// The close card's answer, from its keys (`answerCloseCardByKey`), its buttons and a click on the dim: on the
    /// question End Chat or Cancel, on a failure OK either way. While it does not show it does nothing.
    func answerCloseCard(_ answer: ControlRoomCardAnswer) {
        guard showsCloseCard else { return }
        if closeConfirmation != nil {
            switch answer {
            case .confirm: beginConfirmedClose()
            case .cancel: cancelClose()
            }
        } else {
            dismissCloseFailure()
        }
    }

    /// The close card's keys: Return and Esc answer as its buttons do, but a failure, and a question that just took another
    /// card's place, ignore them at first (`keysCountFrom`).
    func answerCloseCardByKey(_ answer: ControlRoomCardAnswer) {
        if let keysCountFrom, clock() < keysCountFrom { return }
        answerCloseCard(answer)
    }

    /// A dialog's keys. A New chat card that comes back from Add a Mac ignores them at first: a Return pressed twice there
    /// would start a chat, an Esc lose what was typed.
    func answerDialogByKey(_ answer: ControlRoomCardAnswer) {
        if let keysCountFrom, clock() < keysCountFrom { return }
        dialogs.answer(answer)
    }

    /// A dialog closed: a question that waited for it is asked now, only while its pane still shows the chat it is about
    /// and that chat has not ended.
    private func showWaitingQuestion() {
        guard dialogs.open == nil, let question = closeConfirmation else { return }
        if shownSession(in: question.slot) == question.session, !isEnded(question.session) {
            keysCountFrom = clock() + Self.keyGrace
        } else {
            closeConfirmation = nil
        }
    }

    /// A card took the keyboard (the window's hold as it comes up, the card's once drawn): its hold is kept until the
    /// card is done. Holds taken while one is kept (the card's after the window's; a card shown again before End Chat's
    /// end gave the keyboard back) join it: the newer gives the keyboard back first, the older only when the newer had
    /// nothing to give it to, and both let go. A hold that comes once no card shows gives the keyboard straight back.
    func cardTookKeyboard(_ keyboard: ControlRoomPickerKeyboard) {
        guard showsCard else {
            keyboard.giveBack()
            return
        }
        guard let older = cardKeyboard else {
            cardKeyboard = keyboard
            return
        }
        cardKeyboard = ControlRoomPickerKeyboard(
            release: {
                older.release()
                keyboard.release()
            },
            giveBack: {
                keyboard.giveBack()
                older.giveBack()
            }
        )
    }

    /// Runs `change` to the question, the failure or the open dialog. A card that comes up takes the keyboard: the pane
    /// about to have it (a focus request no pane acted on yet), else the one that has it, else the one End Chat's end
    /// still holds it for, is noted; an open picker closes, the keyboard it gives back noted too; then the window's
    /// keyboard is taken at once. One that goes gives it back (`giveCardKeyboardBack`).
    private func changingCard(_ change: () -> Void) {
        step {
            let before = showsCard
            let failureBefore = shownFailure
            change()
            // A failure that comes by itself or after another one, or that trades places with a question.
            if showsCloseCard, shownFailure != failureBefore {
                keysCountFrom = clock() + Self.keyGrace
            }
            if !before, showsCard {
                keyboardBeforeCard = focusRequest ?? keyboardSlot ?? keyboardBeforeCard
                focusRequest = nil
                keyboardSlot = nil
                // Its `focus` of the pane it gives the keyboard back to finds the card showing, and notes the pane; it
                // gives the list back its keyboard, which the card then takes.
                if pickerSlot != nil { finishPicker() }
                if let taken = takeKeyboardForCard?() {
                    cardTookKeyboard(taken)
                }
            } else if before {
                giveCardKeyboardBack()
            }
        }
        greetWhenFree()
    }

    /// The keyboard goes back from the card: to the pane that had it, else to what the card took it from (the list, the
    /// composer), else, or when the zoom or a smaller grid now hides that pane, to the list, as in a window that opens
    /// without a card. Only while nothing took it since: no pane has it or is about to, and no picker is open; otherwise
    /// the card only lets go. It waits while a card shows (a close card that waited for a dialog, the failure of an end),
    /// and while End Chat is ending a chat, whichever card goes meanwhile.
    private func giveCardKeyboardBack() {
        guard !showsCard, confirmedEnds.isEmpty else { return }
        let back = keyboardBeforeCard
        let keyboard = cardKeyboard
        // Another Mac's chat that ended under the card is as lost as one whose Mac went away.
        let ended = back.flatMap(grid.session(in:)).map { MacChatID.split($0) != nil && (isEnded($0) || isDetached($0)) } ?? false
        let isForNobody = cardGivesToNobody || ended
        keyboardBeforeCard = nil
        cardGivesToNobody = false
        cardKeyboard = nil
        guard !isForNobody, keyboardSlot == nil, focusRequest == nil, pickerSlot == nil else {
            keyboard?.release()
            return
        }
        if let back {
            keyboard?.release()
            if grid.visibleSlots.contains(back), zoomedSlot == nil || zoomedSlot == back {
                focus(back)
            } else {
                giveListKeyboard?()
            }
        } else {
            keyboard?.giveBack()
            // Nothing had it before the card, as on first run, or what had it is gone.
            giveListKeyboard?()
        }
    }

    /// Ends `session`'s tmux session, checked right before: the window is still in the opening the close began in, and
    /// `slot` still shows the session. tmux decides whether it is there: no listing does, which may be older than a
    /// chat just started. When tmux refuses, a fresh listing that no longer has the session says it is gone already,
    /// and the pane is emptied as an ended pane's ×; a listing that failed or still has it changes nothing but
    /// `closeFailed`, in the opening the close began in. Once tmux ended it (`endTmuxSession` has read tmux again, so
    /// the fill no longer knows it) the pane is emptied too.
    private func end(_ session: String, in slot: Int, opening: Int) async {
        guard openings == opening, controlRoom.isOpen, shownSession(in: slot) == session else { return }
        switch await endSession(session) {
        case .ended:
            WorkdeckLog.controlRoom.notice("close: pane \(slot + 1, privacy: .public) ended its chat")
        case .goneAlready:
            WorkdeckLog.controlRoom.notice("close: pane \(slot + 1, privacy: .public) had its chat gone already")
        case .refused:
            WorkdeckLog.controlRoom.notice("close: pane \(slot + 1, privacy: .public) could not end its chat")
            if openings == opening {
                changingCard {
                    closeFailed = true
                }
            }
            return
        }
        // The session is gone whatever happened meanwhile: the pane is emptied, or let go of when it was emptied
        // meanwhile; one that shows another chat now keeps it.
        guard grid.session(in: slot).map({ $0 == session }) ?? true else { return }
        emptyClosedPane(slot)
    }

    private enum SessionEnd {
        case ended, goneAlready, refused
    }

    /// Ends the tmux session, for × and for a chat that moves; what is shown stays as it is.
    private func endSession(_ session: String) async -> SessionEnd {
        if await controlRoom.endTmuxSession(session) { return .ended }
        return await controlRoom.tmuxSessionIsGone(session) ? .goneAlready : .refused
    }

    /// A pane its × closed: it empties, a pinned one staying pinned and left empty, the keyboard and a focus request on
    /// it go, and so does the card's keyboard to give back to it (an empty pane takes none, and each would keep the
    /// fill out of it), and the fill runs.
    private func emptyClosedPane(_ slot: Int) {
        step {
            clear(slot)
            if keyboardSlot == slot { keyboardSlot = nil }
            if focusRequest == slot { focusRequest = nil }
            if keyboardBeforeCard == slot { keyboardBeforeCard = nil }
            requestFill()
        }
    }

    /// Whether `session` holds more than its chat, from a tmux listing made now (`tmuxChats` is rebuilt from it too);
    /// `nil` when that listing was not taken, which tells nothing.
    private func sharedByListingNow(_ session: String) async -> Bool? {
        guard await controlRoom.readTmuxNow() else { return nil }
        return controlRoom.tmuxSessionIsShared(session)
    }

    /// The session a pane the layout shows holds.
    private func shownSession(in slot: Int) -> String? {
        grid.visibleSlots.contains(slot) ? grid.session(in: slot) : nil
    }

    /// Zooms the pane with the keyboard (or the first), or leaves the zoom.
    func toggleZoom() {
        if zoomedSlot != nil {
            zoomedSlot = nil
        } else {
            zoomedSlot = keyboardPane.flatMap { grid.visibleSlots.contains($0) ? $0 : nil } ?? 0
        }
    }

    /// The pane the window's keys act on: the one with the keyboard, or, while the picker has it, the picker's.
    private var keyboardPane: Int? {
        keyboardSlot ?? pickerSlot
    }

    /// A pane's ⤢: zooms that pane, or leaves the zoom. The pane also takes the keyboard, so typing never goes to a
    /// pane the zoom hides.
    func toggleZoom(of slot: Int) {
        step {
            guard grid.visibleSlots.contains(slot) else { return }
            focus(slot)
            zoomedSlot = zoomedSlot == nil ? slot : nil
        }
    }

    // MARK: Needs you

    /// ⌥N (spec §8): the next pane after the keyboard's (or the open picker's) that waits for you, wrapping. With none
    /// on screen but a chat off screen waiting, the keyboard's pane's picker opens to pick it.
    func nextNeedingYou() {
        let count = grid.layout.slotCount
        let start = keyboardPane ?? -1
        // The last offset wraps to where the walk started: the keyboard's own pane, which keeps the focus when it is the
        // only one waiting, or the last slot when no pane has the keyboard.
        for offset in 1...count {
            let slot = ((start + offset) % count + count) % count
            guard let name = grid.session(in: slot), controlRoom.tmuxChats[name]?.status == .waiting else { continue }
            focus(slot)
            return
        }
        if counts.waitingOffScreen > 0 {
            openPicker(for: keyboardPane ?? 0)
        }
    }

    /// The chats on screen, those in tmux, and those off screen that wait for you.
    var counts: (onScreen: Int, total: Int, waitingOffScreen: Int) {
        let chats = controlRoom.tmuxChats
        let onScreen = Set(grid.onScreen)
        let known = chats.values.filter { !$0.isForItsPaneOnly || grid.slot(of: $0.sessionName) != nil }
        let waiting = known.filter { $0.status == .waiting && !onScreen.contains($0.sessionName) }
        return (onScreen.filter { chats[$0] != nil }.count, known.count, waiting.count)
    }

    /// Whether a pane may run a tmux client for `session` (spec §7, §10). A slot restored at the opening may hold a
    /// session that is gone: it starts none before the opening's first tmux read, which empties its slot then. A
    /// session tmux runs a chat in, or one placed during this opening (a new chat whose agent has not reported yet),
    /// starts at once. Another Mac's starts once that Mac said that it runs the chat (`otherMacsPanes`).
    func mayAttach(_ session: String) -> Bool {
        if MacChatID.split(session) != nil { return otherMacsPanes.contains(session) }
        return controlRoom.hasReadTmux || controlRoom.tmuxChats[session] != nil || placedThisOpening.contains(session)
    }

    // MARK: Opening a chat (spec §7a, part 2b spec §6)

    /// A chat opened from elsewhere in the app while the window is open: focused when on screen; a pane whose client
    /// ended, detached or ended (a chat continued under the session name the pane still shows), attaches again first
    /// (R25), so the chat that runs there now shows. Otherwise Open (the notch, Return) takes
    /// `ControlRoomGridFill.paneForOpen` and pins it, and a new chat takes `paneForNew` and leaves its pin as it was (an
    /// automatic pane stays automatic); the pane is focused. `true` only when the chat shows in a pane, and then
    /// `bringForward` runs; `false` while the window is closed or when no pane can take it, so the caller opens it as
    /// with the window closed (a Terminal window). A chat that moves to another account stays where it is, `true` also
    /// without a pane: it comes to one in a moment. A chat a pane was kept for (`reserve`) comes to it by itself, minutes
    /// after it was asked for perhaps (`arrive`).
    func show(session: String, isNew: Bool) -> Bool {
        if isNew, let kept = takeReservation(for: session) { return arrive(session, keptAs: kept) }
        guard open(session, isNew: isNew) else { return false }
        if !isNew { unfold(partOf: session) }
        bringForward()
        return true
    }

    /// One click on a running chat in the list (other Macs clarity spec §8): its pane gets the keyboard, and under a zoom a
    /// chat in no pane takes the one that shows, pinned as by Open. In the grid such a chat pushes no other out: it is only
    /// picked.
    func clicked(_ session: String) {
        guard controlRoom.isOpen, controlRoom.tmuxIsAvailable else { return }
        step {
            if moves[session] != nil {
                if let slot = grid.slot(of: session) { focus(slot) }
                return
            }
            if grid.slot(of: session) == nil {
                guard let zoomed = unreserved(zoomedSlot) else { return }
                place(session, in: zoomed)
                requestFill()
            }
            if endedClients.contains(session) {
                attachAgain(session)
            } else if let slot = grid.slot(of: session) {
                focus(slot)
            }
        }
    }

    /// `show` without the window's coming forward.
    private func open(_ session: String, isNew: Bool) -> Bool {
        guard controlRoom.isOpen else { return false }
        return step {
            defer { requestFill() }
            if !isNew, moves[session] != nil {
                if let slot = grid.slot(of: session) { focus(slot) }
                return true
            }
            let shown = grid.slot(of: session)
            guard let slot = shown ?? (isNew ? paneForNew : paneForOpen) else { return false }
            if slot != shown {
                place(session, in: slot, pins: !isNew)
            }
            if endedClients.contains(session) {
                attachAgain(session)
            } else {
                focus(slot)
            }
            return true
        }
    }

    /// A chat that started or moved comes to the pane kept for it, whatever the person does by then: the window never comes
    /// forward for it, and its pane gets the keyboard only as `getsKeyboard` says: what is typed elsewhere meanwhile, with
    /// its Return, would go to the agent. The pane it was picked for keeps the keyboard it has, as with any pick. A closed
    /// window's grid takes it all the same, for the next opening. `false` when no pane can take it: it opens in Terminal, as
    /// its card said.
    private func arrive(_ session: String, keptAs kept: Reservation) -> Bool {
        step {
            defer { requestFill() }
            let shown = grid.slot(of: session)
            let isAwaited = showsCard(ofChat: kept.baseName)
            guard let slot = ownPane(kept, isAwaited: isAwaited) ?? unreserved(shown) ?? pane(keptAs: kept) else { return false }
            let isPicked = kept.target == .picked(slot)
            if isPicked {
                placeKeepingKeyboard(session, in: slot)
            } else if slot != shown || kept.target == .open {
                place(session, in: slot, pins: kept.target == .open)
            }
            // One that moved is where it was: the opening's prune must not count it among those that are gone.
            placedThisOpening.insert(session)
            // Back under the name a pane showed already: the pane's client is the ended session's, whether it said so yet or
            // not. A new chat the fill was quicker with has a client of its own there.
            let isBack = shown != nil && (kept.onScreen.contains(session) || endedClients.contains(session))
            if isBack { renewTerminal(of: session) }
            if !controlRoom.isOpen {
                arrivals.insert(session)
            } else if getsKeyboard(kept, isAwaited: isAwaited) {
                focus(slot)
            } else if !isPicked, isBack || shown == nil {
                takeKeyboard(from: slot)
            }
            return true
        }
    }

    /// A key went down in the window, a held one's repeats left out. The window tells it before anything is done with the key:
    /// what a Return asks for counts the keys after it.
    func keyWasPressed() {
        keyPresses += 1
    }

    private var keyboardNow: KeyboardMoment {
        KeyboardMoment(owner: keyboardOwner(), opening: openings, keyPresses: keyPresses)
    }

    /// Whether a chat that comes by itself gets the window's keyboard: while the card that waits for it shows, or, when it
    /// was asked for with the keyboard, while nothing has taken that since or is about to, and no key was pressed: whoever
    /// types on, also where they did, would send the rest to the chat.
    private func getsKeyboard(_ kept: Reservation, isAwaited: Bool) -> Bool {
        guard isKeyWindow() else { return false }
        if isAwaited { return true }
        guard let asked = kept.keyboard, asked.owner != nil, focusRequest == nil, pickerSlot == nil else { return false }
        return asked == keyboardNow
    }

    /// Whether the open card is the one that waits for the chat kept as `baseName`.
    private func showsCard(ofChat baseName: String) -> Bool {
        switch dialogs.open {
        case let .newChat(model): model.startingChat == baseName
        case let .limit(model): model.isMoving && model.chat.sessionID == baseName
        case .setup, .addMac, .removeMac, .renameMac, .macHelp, .ownGrid, nil: false
        }
    }

    /// `slot` shows another chat now, and not by the person's doing: the keyboard it has, or would get back, goes to the
    /// list.
    private func takeKeyboard(from slot: Int) {
        let wasNobodys = cardGivesToNobody
        if letGoOfKeyboard(slot) { giveListKeyboard?() }
        cardGivesToNobody = wasNobodys
    }

    /// The keyboard `slot` has, or would get back, goes to nobody: whoever types on in a pane whose chat went away would type
    /// into the list, another chat or the message field. `true` when the pane had it.
    @discardableResult
    private func letGoOfKeyboard(_ slot: Int) -> Bool {
        if focusRequest == slot { focusRequest = nil }
        if keyboardBeforePicker == slot { keyboardBeforePicker = nil }
        if keyboardBeforeCard == slot {
            keyboardBeforeCard = nil
            cardGivesToNobody = true
        }
        guard keyboardSlot == slot else { return false }
        keyboardSlot = nil
        // Its old terminal has the keyboard until the pane is drawn, and the list takes it from no terminal.
        takeKeyboardForCard?()?.release()
        return true
    }

    /// A pane that has the keyboard, or gets it next or back.
    private func hasOrGetsKeyboard(_ slot: Int) -> Bool {
        [keyboardSlot, focusRequest, keyboardBeforePicker, keyboardBeforeCard].contains(slot)
    }

    // MARK: A pane for a chat that starts (dialogs spec §4, past chats spec §3)

    /// The pane a chat started for `target` would go to now: its own while the layout shows it, else a free one as any
    /// new chat takes, else the one Open would take, whose chat keeps running. `nil`: the chat opens in Terminal.
    func pane(for target: PaneTarget) -> Int? {
        if target == .open { return paneForOpen }
        return ownPane(target) ?? paneForNew ?? paneForOpen
    }

    /// `pane(for:)` for a chat that goes on: without a pane of its own to go to, the one that still shows it ended, while that
    /// is kept for no other. A session of its name may run another chat, since `/clear`.
    func pane(for target: PaneTarget, ofChat id: String) -> Int? {
        if let own = ownPane(target) { return own }
        let names = grid.onScreen.filter {
            WorkdeckTmux.isSessionName($0, forChat: id) && (controlRoom.tmuxChats[$0]?.chat.sessionID ?? id) == id
        }
        return unreserved(names.min().flatMap(grid.slot(of:))) ?? pane(for: target)
    }

    /// `pane(for:)` as the card's footer says it, with the running chat it shows now.
    func newChatPane(for target: PaneTarget) -> NewChatPane? {
        guard let slot = pane(for: target) else { return nil }
        guard let session = grid.session(in: slot), !isEnded(session), !isAway(session) else { return NewChatPane(number: slot + 1, replaces: nil) }
        let replaced = controlRoom.tmuxChats[session].map {
            ControlRoomText.chat(project: $0.chat.project, title: ControlRoomText.chatName($0.title))
        }
        return NewChatPane(number: slot + 1, replaces: replaced ?? ControlRoomText.pickerNewChat)
    }

    /// Opens the New chat card (dialogs spec §4) from one of its four ways in, `project` and `target` as `newChat` takes
    /// them; `false`, and nothing changes, while any card shows.
    @discardableResult
    func openNewChat(project: String? = nil, target: PaneTarget = .free) -> Bool {
        // The model reads the disk as it is made: none for a card that cannot open.
        guard !showsCard, let model = newChat(project: project, target: target) else { return false }
        return dialogs.show(.newChat(model))
    }

    /// ⌘N. First run's card says to start a chat with it: the setup card is done then, as with any answer. Over any other card
    /// the key does nothing.
    func newChatByKey() {
        if case let .setup(model) = dialogs.open {
            model.seen()
            dialogs.close()
        }
        openNewChat()
    }

    /// The New chat card's model (dialogs spec §4): from a repository's header (`project`, its name), from a pane, or from
    /// neither (⌘N). The project picked at first is the header's, even when its last live chat just ended; without one,
    /// that of the chat in the pane with the keyboard, else the newest.
    func newChat(project: String? = nil, target: PaneTarget = .free) -> NewChatModel? {
        guard let sources = newChatSources?() else { return nil }
        if let project {
            return NewChatModel(sources: sources, project: controlRoom.projectFolder(named: project), projectNamed: project, target: target)
        }
        let keyboard = focusRequest ?? keyboardSlot ?? keyboardBeforePicker ?? keyboardBeforeCard
        let chat = keyboard.flatMap { grid.session(in: $0) }.flatMap { controlRoom.tmuxChats[$0]?.chat.sessionID }
        return NewChatModel(sources: sources, project: chat.flatMap(controlRoom.projectFolder(ofChat:)), target: target)
    }

    /// Keeps the pane `target` means for the chat about to start in the tmux session `baseName`, or `<baseName>-N` when
    /// tmux finds that name taken: until the session shows there (`show`) or `release`, the fill, Open and other new
    /// chats leave it. With `takesKeyboard` the chat gets the keyboard as it comes, if that stays as it is now (`getsKeyboard`).
    func reserve(_ target: PaneTarget, for baseName: String, takesKeyboard: Bool) {
        let slot = pane(for: target, ofChat: baseName)
        reservations[baseName] = Reservation(
            baseName: baseName, target: target, slot: slot, session: slot.flatMap { grid.session(in: $0) },
            onScreen: Set(grid.onScreen), keyboard: takesKeyboard ? keyboardNow : nil
        )
        if let own = ownPane(target) { sendElsewhere(from: own, except: baseName) }
    }

    /// `slot` was given something else by hand: the chats that ended and were to come there, and have not yet, get another
    /// pane, one that was picked for it a free one as a new chat does. The last pick counts.
    private func sendElsewhere(from slot: Int, except baseName: String? = nil) {
        for (name, kept) in reservations
        where name != baseName && (kept.target == .picked(slot) || isContinuing(name) && kept.slot == slot) {
            reserve(kept.target == .open ? .open : .free, for: name)
            // The old terminals, and the keyboard it was asked for with, are still the ones that count.
            reservations[name]?.onScreen = kept.onScreen
            reservations[name]?.keyboard = kept.keyboard
            continued[name]?.slot = reservations[name]?.slot
        }
    }

    /// The start is over, whether its chat came or not. A pane still kept is one like any other again.
    func release(_ baseName: String) {
        guard reservations.removeValue(forKey: baseName) != nil else { return }
        requestFill()
    }

    /// What was kept for `session`, once.
    private func takeReservation(for session: String) -> Reservation? {
        let isKeptFor = { WorkdeckTmux.isSessionName(session, forChat: $0) }
        guard let base = reservations[session] != nil ? session : reservations.keys.first(where: isKeptFor) else { return nil }
        return reservations.removeValue(forKey: base)
    }

    /// The pane found when the start began, while it is as it was then, kept for no other since, and the keyboard is not in
    /// it; else found anew.
    private func pane(keptAs kept: Reservation) -> Int? {
        if let slot = unreserved(kept.slot), grid.visibleSlots.contains(slot), grid.session(in: slot) == kept.session, !hasOrGetsKeyboard(slot) {
            return slot
        }
        return pane(for: kept.target)
    }

    /// The pane the chat was asked for in, or moves in. In a window opened again meanwhile the person may type in that one:
    /// another then, when there is one, unless the chat it shows is the one that moves. A chat picked for its pane goes
    /// there all the same: the picker gave that pane its keyboard back.
    private func ownPane(_ kept: Reservation, isAwaited: Bool) -> Int? {
        guard let own = ownPane(kept.target) else { return nil }
        guard !isAwaited, kept.target != .picked(own), hasOrGetsKeyboard(own), !isMoving(own) else { return own }
        return pane(for: .free) ?? own
    }

    private func ownPane(_ target: PaneTarget) -> Int? {
        switch target {
        case let .slot(slot), let .picked(slot): grid.visibleSlots.contains(slot) ? slot : nil
        case .free, .open: nil
        }
    }

    private var paneForNew: Int? {
        ControlRoomGridFill.paneForNew(in: grid, ended: endedOnScreen, reserved: reservedSlots)
    }

    private var paneForOpen: Int? {
        ControlRoomGridFill.paneForOpen(
            in: grid, chats: controlRoom.tmuxChats, ended: endedOnScreen, away: Set(grid.onScreen.filter(isAway)), protected: protectedSlots
        )
    }

    private var reservedSlots: Set<Int> {
        Set(reservations.values.compactMap(\.slot))
    }

    private func unreserved(_ slot: Int?) -> Int? {
        slot.flatMap { reservedSlots.contains($0) ? nil : $0 }
    }

    // MARK: Continuing a chat that ended (past chats spec §3)

    /// Continues the chat in Workdeck's tmux, in the pane `target` means; the window's card says why when it does not go on.
    /// One that runs by now is opened instead.
    func continueChat(_ chat: ChatToContinue, in target: PaneTarget, takesKeyboard: Bool) {
        let id = chat.sessionID
        guard !controlRoom.isRunning(chat: id) else { return controlRoom.open(id) }
        guard MacChatID.split(id) == nil, let continuer, !isContinuing(id) else { return }
        continued[id] = Continuation(slot: pane(for: target, ofChat: id), account: chat.account)
        let opening = openings
        // Begun at once: its pane is kept before the step this is part of ends with a fill.
        Task.immediate {
            let result = await continuer.continueChat(chat, in: target, takesKeyboard: takesKeyboard)
            continued[id]?.isUnderWay = false
            // The window it was asked for in is closed: its failure goes with it.
            guard case let .failure(error) = result, openings == opening else { return }
            showFailure(error, ofContinuing: id)
        }
    }

    /// It may come long after the click: the card names the chat, as the list does, or as the picker does one too old for the
    /// list.
    private func showFailure(_ error: ChatContinueError, ofContinuing id: String) {
        let chat = listed(id).map { PastChatName(project: $0.chat.project, title: $0.title) } ?? pastChats?.name(of: id)
        changingCard { continueFailures.append(ControlRoomContinueFailure(error: error, chat: chat)) }
    }

    /// Whether `continueChat` is at work on the chat: it is neither in its pane yet, nor known not to come.
    func isContinuing(_ sessionID: String) -> Bool {
        continued[sessionID]?.isUnderWay ?? false
    }

    /// Whether a chat that is being continued is to come to the pane.
    func isContinuing(in slot: Int) -> Bool {
        continued.values.contains { $0.isUnderWay && $0.slot == slot } || awaitingAccount.contains { reservations[$0]?.slot == slot }
    }

    /// Whether `continueEnded` does anything with a chat of the list: not with a live one, one that is being started,
    /// continued or moved, and Codex's.
    func canContinueEnded(_ chat: ControlRoomChat) -> Bool {
        let id = chat.id
        guard MacChatID.split(id) == nil, let pastChats, chat.status == nil, chat.chat.agent == .claudeCode else { return false }
        return !awaitingAccount.contains(id) && !isContinuing(id) && !pastChats.isStarting(id)
    }

    /// Continues a chat of the Ended list as Open opens a live one, on its own account, once that is read; its pane gets the
    /// keyboard.
    func continueEnded(_ chat: ControlRoomChat) {
        continueEnded(chat, in: .open, takesKeyboard: true)
    }

    /// A pane it was dropped on is kept from the first, as for a pick, which has nothing to read: given something else
    /// meanwhile, the chat goes to a free one (`sendElsewhere`).
    private func continueEnded(_ chat: ControlRoomChat, in target: PaneTarget, takesKeyboard: Bool) {
        guard let pastChats, canContinueEnded(chat) else { return }
        let id = chat.id
        let asked = keyboardNow
        awaitingAccount.insert(id)
        if target != .open { reserve(target, for: id) }
        Task.immediate {
            let found = await pastChats.readAccount(ofEnded: chat)
            step {
                awaitingAccount.remove(id)
                // `continueChat` keeps it again, at once. One under way has its own.
                let kept = target == .open || isContinuing(id) ? nil : reservations.removeValue(forKey: id)
                switch found {
                case let .success(account):
                    continueChat(
                        ChatToContinue(sessionID: id, account: account), in: kept?.target ?? target,
                        takesKeyboard: takesKeyboard && asked == keyboardNow
                    )
                case let .failure(error):
                    if asked.opening == openings { showFailure(error, ofContinuing: id) }
                }
                if kept != nil { requestFill() }
            }
        }
    }

    /// What stands in the message field's place in the feed of a chat that ended; `nil` for any other, for Codex's, and for a
    /// chat that moves to another account, which has not ended. From Continue until the chat runs again, or is known not to,
    /// it says where it went.
    func endedBar(for chat: ControlRoomChat) -> ControlRoomEndedBar.Content? {
        let id = chat.id
        guard let pastChats, chat.status == nil, chat.chat.agent == .claudeCode else { return nil }
        func content(slot: Int?, account: String?, isStarting: Bool) -> ControlRoomEndedBar.Content {
            let note = ControlRoomText.endedNote(pane: slot, account: pastChats.namesAccounts ? account : nil)
            return ControlRoomEndedBar.Content(note: note, isStarting: isStarting, isEnabled: true)
        }
        if isContinuing(id) || pastChats.isStarting(id) {
            return continued[id].map { content(slot: $0.slot, account: $0.account, isStarting: true) }
        }
        let isAwaited = awaitingAccount.contains(id)
        // One that was dropped on a pane has it kept.
        let slot = isAwaited ? reservations[id].map(\.slot) ?? pane(for: .open, ofChat: id) : pane(for: .open, ofChat: id)
        switch pastChats.account(ofEnded: chat) {
        case let .success(account): return content(slot: slot, account: account, isStarting: isAwaited)
        // No account is known: Continue looks once more.
        case nil, .failure(.chatMissing): return content(slot: slot, account: nil, isStarting: isAwaited)
        case let .failure(error): return ControlRoomEndedBar.Content(note: error.message, isStarting: false, isEnabled: false)
        }
    }

    // MARK: Other Macs (other Macs spec §5)

    /// Opens the Add a Mac card, from the list, the New chat card or Settings; `false` while any card shows.
    @discardableResult
    func openAddMac() -> Bool {
        guard let macs else { return false }
        return showMacCard { .addMac(AddMacModel(sources: macs.adding)) }
    }

    /// Opens the card a Mac's Remove asks with, from the list or Settings; `false` while any card shows, and for a Mac that is
    /// not in the list.
    @discardableResult
    func openRemoveMac(_ id: MacID) -> Bool {
        guard let macs, macs.controller.macs.contains(where: { $0.id == id }) else { return false }
        return showMacCard { RemoveMacModel(id, macs: macs.controller).map { .removeMac($0) } }
    }

    /// Opens the card of a Mac's Rename; `false` as for Remove.
    @discardableResult
    func openRenameMac(_ id: MacID) -> Bool {
        guard let macs, macs.controller.macs.contains(where: { $0.id == id }) else { return false }
        return showMacCard { RenameMacModel(id, macs: macs.controller).map { .renameMac($0) } }
    }

    /// Opens the card of How to under a Mac's heading; `false` as for Remove.
    @discardableResult
    func openMacHelp(_ id: MacID, _ note: ControlRoomMacNote) -> Bool {
        guard let name = controlRoom.otherMacs?.name(of: id) else { return false }
        return showMacCard { .macHelp(ControlRoomMacHelp(name: name, note: note)) }
    }

    /// Also from outside the window: it comes forward, or opens first and shows the card then. `card` is made only for one that
    /// can show: Add a Mac looks around the network from the start.
    private func showMacCard(_ card: @escaping () -> ControlRoomDialogs.Kind?) -> Bool {
        guard controlRoom.isOpen else {
            dueCard = card
            bringForward()
            return true
        }
        bringForward()
        guard !showsCard, let card = card() else { return false }
        return dialogs.show(card)
    }

    // MARK: Continuing a chat on another account (dialogs spec §5)

    /// Whether the marks of a chat at its limit offer another account: it runs in Workdeck's tmux, has a prompt and so a
    /// transcript to resume, and another account is on. For drawing: it reads nothing again.
    func canContinueElsewhere(_ sessionID: String) -> Bool {
        guard MacChatID.split(sessionID) == nil, let chat = controlRoom.tmuxChats.values.first(where: { $0.chat.sessionID == sessionID }),
              chat.chat.agent == .claudeCode, !chat.isBlank else { return false }
        return accountsOn().contains { $0 != chat.chat.account ?? ClaudeInstance.mainName }
    }

    /// Opens the limit card from one of a chat's marks, and never by itself; `false`, and nothing changes, while any card
    /// shows, for a chat that cannot be moved, and once it is at its limit no more.
    @discardableResult
    func openLimitCard(forChat sessionID: String) -> Bool {
        // The model has the sign-ins read again as it is made: none for a card that cannot open.
        guard !showsCard, canContinueElsewhere(sessionID), let model = limitSwitch(forChat: sessionID) else { return false }
        return dialogs.show(.limit(model))
    }

    /// The limit card's model for a chat in Workdeck's tmux that is at its limit, while another account is on; `nil` for
    /// any other. For when the card opens, not for drawing: it has the accounts' sign-ins read again.
    func limitSwitch(forChat sessionID: String) -> LimitSwitchModel? {
        guard MacChatID.split(sessionID) == nil, let sources = limitSwitchSources?(sessionID), let chat = sources.chat(),
              let limit = sources.limit(),
              sources.accounts().contains(where: { $0.name != chat.account }) else { return nil }
        return LimitSwitchModel(sources: sources, chat: chat, limit: limit)
    }

    /// A Claude Code chat as a move takes it, as it is now; `nil` when Workdeck's tmux does not run it.
    func chatToMove(_ sessionID: String) -> ChatToMove? {
        guard MacChatID.split(sessionID) == nil,
              let chat = controlRoom.tmuxChats.values.first(where: { $0.chat.sessionID == sessionID && $0.chat.agent == .claudeCode })
        else { return nil }
        return ChatToMove(
            sessionID: sessionID, tmuxSession: chat.sessionName, slot: visibleSlot(of: chat.sessionName),
            account: chat.chat.account ?? ClaudeInstance.mainName,
            isMidTask: controlRoom.limit(of: sessionID)?.stoppedMidTask ?? (chat.status != .idle || controlRoom.wasCutShort(sessionID)),
            project: chat.chat.project, title: chat.title, isWaiting: chat.status == .waiting, isWorking: chat.isAtWork
        )
    }

    /// What × would ask about the chat before its terminal ends, read now, as far as it is news on the limit card: that its
    /// limit stopped it is none, that it works still or again is, and one that waits for an answer waits at its limit
    /// too. A screen that is no prompt box is most often the limit's own menu: nothing is said of it.
    func caution(forMoving chat: ChatToMove) async -> ControlRoomPaneClose.Reason? {
        // What tmux listed last counts when it lists nothing now.
        let shared = await sharedByListingNow(chat.tmuxSession) ?? controlRoom.tmuxSessionIsShared(chat.tmuxSession)
        if shared == true { return .sharedTerminal }
        switch controlRoom.tmuxChats[chat.tmuxSession] {
        case let shown? where shown.status == .waiting: return .waitingForYou
        case let shown? where shown.isAtWork: return .working
        default: break
        }
        guard shared != nil else { return .unreadable }
        return await controlRoom.writer.readComposer(sessionID: chat.sessionID) == .promptWithDraft ? .draft : nil
    }

    /// Keeps the pane that shows `session`, or, for a chat no pane shows, the one Open would take, for the chat to come
    /// back to in a new session named `baseName`: until `finishMove` neither the fill, a pick, a drop, Open nor × gets at
    /// it, and the chat goes to no other. Else why not, and nothing is kept; `slot` is the pane the card named.
    func beginMove(of session: String, in slot: Int?, as baseName: String) -> MoveRefusal? {
        let shown = visibleSlot(of: session)
        guard moves[session] == nil, reservations[baseName] == nil, !closing.contains(where: { $0 == shown }) else { return .busy }
        guard !reservedSlots.contains(where: { $0 == shown }) else { return .paneKept }
        guard MacChatID.split(session) == nil, slot == nil || slot == shown else { return .paneChanged }
        reserve(shown.map(PaneTarget.slot) ?? .open, for: baseName)
        continued[baseName] = nil
        moves[session] = Move(slot: shown, baseName: baseName)
        if let shown { closing.insert(shown) }
        return nil
    }

    /// Ends the terminal of a chat that moves, the one × would end; its pane keeps the last screen meanwhile. `false`
    /// when tmux does not say it ended: the chat's process tells then. No card says so but the limit card.
    func endForMove(_ session: String) async -> Bool {
        guard moves[session] != nil, await endSession(session) != .refused else { return false }
        dropQuestion(about: session)
        return true
    }

    /// The chat of `session` is gone from here: a × clicked before the limit card came up asks about nothing any more.
    func dropQuestion(about session: String) {
        guard closeConfirmation?.session == session else { return }
        changingCard { closeConfirmation = nil }
    }

    /// The move is over, whether the chat came back or not: its pane is one like any other again.
    func finishMove(of session: String) {
        step {
            guard let move = moves.removeValue(forKey: session) else { return }
            if let slot = move.slot { closing.remove(slot) }
            release(move.baseName)
        }
    }

    private func isMoving(_ slot: Int) -> Bool {
        moves.values.contains { $0.slot == slot }
    }

    /// The pane on screen that shows `session`.
    private func visibleSlot(of session: String) -> Int? {
        grid.slot(of: session).flatMap { grid.visibleSlots.contains($0) ? $0 : nil }
    }

    // MARK: Private

    /// The sessions on screen whose chat ended (R17).
    private var endedOnScreen: Set<String> {
        Set(grid.onScreen.filter(isEnded))
    }

    /// The panes in use, which never give way to the fill and which Open never takes (part 2b spec §4, §6): the
    /// keyboard's, the one the picker or a card gives the keyboard back to, the one a focus request gives it to
    /// (`finishPicker` asks for the pane back before its terminal takes the keyboard), the picker's own, the one the close
    /// card asks about, those being closed, and those kept for a chat that is starting.
    private var protectedSlots: Set<Int> {
        Set([keyboardSlot, keyboardBeforePicker, keyboardBeforeCard, focusRequest, pickerSlot, closeConfirmation?.slot].compactMap { $0 })
            .union(closing).union(reservedSlots)
    }

    private func setPinned(_ isPinned: Bool, _ slot: Int) {
        guard grid.isPinned(slot) != isPinned else { return }
        grid.setPinned(isPinned, slot)
        save()
    }

    /// Runs `change` as one step: a fill it asks for (a change the user made to the grid, a pane no longer in use) runs
    /// once at the end of the outermost step, never midway through a state the step is about to change.
    private func step<T>(_ change: () -> T) -> T {
        steps += 1
        defer {
            steps -= 1
            if steps == 0, fillIsDue {
                fillIsDue = false
                fill()
            }
        }
        return change()
    }

    /// Asks for a fill: at the end of the step under way, else now.
    private func requestFill() {
        if steps > 0 {
            fillIsDue = true
        } else {
            fill()
        }
    }

    /// A pane no longer in use (the keyboard, the zoom, the picker or a focus request left it) may give way again: the
    /// fill runs.
    private func protectionChanged(from old: Int?, to new: Int?) {
        if let old, old != new {
            requestFill()
        }
    }

    /// Fills the shown automatic panes from the chats in Workdeck's tmux (part 2b spec §4): while the window is open,
    /// after the opening's prune. It never changes a pinned pane; the keyboard and the zoom stay on their panes. A chat
    /// that moves to another account has its pane already.
    private func fill() {
        guard controlRoom.isOpen, hasPruned else { return }
        for (session, chat) in closedHere where chat == nil {
            if let back = controlRoom.tmuxChats[session]?.chat.sessionID { closedHere[session] = .some(back) }
        }
        let filled = ControlRoomGridFill.filled(
            grid, chats: controlRoom.tmuxChats.filter {
                moves[$0.key] == nil && !$0.value.isForItsPaneOnly && closedHere[$0.key] != .some($0.value.chat.sessionID)
            },
            ended: endedOnScreen, protected: protectedSlots, zoomed: zoomedSlot
        )
        if filled != grid {
            grid = filled
            save()
        }
    }

    /// A pane that leaves the screen takes its terminal along: shown again, it starts afresh.
    private func forgetPanesOffScreen() {
        let shown = Set(grid.onScreen)
        if !endedClients.isSubset(of: shown) {
            endedClients.formIntersection(shown)
        }
        if attaches.keys.contains(where: { !shown.contains($0) }) {
            attaches = attaches.filter { shown.contains($0.key) }
        }
        forgetOldTerminals { !shown.contains($0) }
    }

    private func tmuxWasRead() {
        guard controlRoom.isOpen, controlRoom.hasReadTmux else { return }
        step {
            if !hasPruned {
                hasPruned = true
                let before = grid
                // A grid that is not there any more loaded as 2×2 with every chat in its slot (`ControlRoomGridStore.load`):
                // automatic ones past its end are candidates for the fill again, as after a change to a smaller layout.
                grid.forgetHiddenAutomatic()
                // A pinned pane whose chat moves keeps its pin for it, though its session is gone.
                grid.keepOnly(Set(controlRoom.tmuxChats.keys).union(placedThisOpening).union(moves.keys)
                    .union(arrivals.filter(controlRoom.tmuxLists))
                    .union(grid.slots.compactMap { $0 }.filter { isAway($0) || otherMacsPanes.contains($0) }))
                arrivals = []
                if grid != before { save() }
                openDueChat()
            }
            requestFill()
        }
    }

    private func openDueChat() {
        dueChat.map(openAndReveal)
        dueChat = nil
    }

    private func save() {
        store.save(grid)
    }
}

extension ControlRoomGridController: PaneReserving {}

/// Which pane a chat that starts goes to.
nonisolated enum PaneTarget: Equatable, Sendable {
    /// The pane it was asked for in; it keeps its pin.
    case slot(Int)
    /// The pane a past chat was picked for, pinned as any pick pins it.
    case picked(Int)
    /// A free one, else the one Open would take.
    case free
    /// The one Open would take, pinned as Open pins it: for a chat that goes on in a new session.
    case open
}

/// A pane kept for a chat that is starting: what was asked, the pane found, the session it showed then, those all panes
/// showed, while their terminals are the same, and the window's keyboard then, when the chat is to get it.
private nonisolated struct Reservation {
    var baseName: String
    var target: PaneTarget
    var slot: Int?
    var session: String?
    var onScreen: Set<String>
    var keyboard: KeyboardMoment?
}

/// The window's keyboard at one moment: what had it, in which of the window's openings (a window that closed has let go of
/// what had it, and another view may be at its address), and the keys pressed so far.
private nonisolated struct KeyboardMoment: Equatable {
    var owner: ObjectIdentifier?
    var opening: Int
    var keyPresses: Int
}

/// A chat continued from here: the pane it was to come to (`nil`: Terminal), its account, and whether `continueChat` is still
/// at work on it.
private nonisolated struct Continuation {
    var slot: Int?
    var account: String
    var isUnderWay = true
}

/// What a pane of another Mac's chat is (other Macs spec §6).
nonisolated enum ControlRoomPanePlace: Equatable, Sendable, DescribedByType {
    var type: String { "place" }
    /// Its Mac has not said yet which chats it has, or which session this one runs in.
    case connecting(mac: String)
    case attached
    /// `since`: that Mac's last sign of life.
    case offline(mac: String, since: Date?)
    /// The chat ended there, or that Mac is no longer in the list.
    case gone
}

/// Attaching a pane of another Mac's chat again.
private struct Tries {
    /// The clients started by themselves since one held.
    var count = 0
    /// When the one that runs showed the chat.
    var drewAt: ContinuousClock.Instant?
    /// Starts the next one.
    var wait: Task<Void, Never>?
}

/// A chat that moves to another account: the pane that showed it (`nil`: none did), and the name its new session asks for.
private nonisolated struct Move {
    var slot: Int?
    var baseName: String
}

/// Why a chat's move to another account cannot begin.
nonisolated enum MoveRefusal: Equatable, Sendable {
    /// It moves or starts already, or its pane is being closed.
    case busy
    /// Its pane is kept for another chat.
    case paneKept
    /// The pane the card named does not show it any more.
    case paneChanged
}

/// Keeps a pane for a chat that is starting, by the base name of its tmux session, and shows it there. The grid
/// controller; tests use fakes.
@MainActor
protocol PaneReserving: AnyObject {
    func reserve(_ target: PaneTarget, for baseName: String, takesKeyboard: Bool)
    func release(_ baseName: String)
    /// `false` when no pane took it.
    func show(session: String, isNew: Bool) -> Bool
}

extension PaneReserving {
    func reserve(_ target: PaneTarget, for baseName: String) {
        reserve(target, for: baseName, takesKeyboard: false)
    }
}

/// A pane's × waiting on the close card's answer: the pane, the session it showed when asked, and why it asks. "End
/// Chat" ends that session only while the pane still shows it.
nonisolated struct ControlRoomCloseConfirmation: Equatable, Sendable {
    let slot: Int
    let session: String
    let reason: ControlRoomPaneClose.Reason
}

/// A chat that ended and did not go on, for the card that says so.
nonisolated struct ControlRoomContinueFailure: Equatable, Sendable {
    let error: ChatContinueError
    /// `nil` when no list has it any more.
    let chat: PastChatName?
}
