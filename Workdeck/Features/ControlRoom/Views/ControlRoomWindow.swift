import SwiftUI

/// What the window keeps while it shows: whether the list is a rail of avatars and whether Ended is open. A value, so
/// making one with every `init` of the window costs nothing.
struct ControlRoomWindowState: Equatable {
    var isRail: Bool
    var showsEnded: Bool
    var visibility: NavigationSplitViewVisibility
    /// The window is narrower than `ControlRoomWindow.railBelow`.
    private(set) var isNarrow = false
    /// What `isRail` goes back to when the window widens again: what it was before the window got narrow, or what the
    /// user picked while it was.
    private var railWhenWide = false

    init(isRail: Bool = false, showsEnded: Bool = false, visibility: NavigationSplitViewVisibility = .all) {
        self.isRail = isRail
        self.showsEnded = showsEnded
        self.visibility = visibility
    }

    /// The list's button and ⌘0.
    mutating func toggleRail() {
        isRail.toggle()
        visibility = .all
        if isNarrow {
            railWhenWide = isRail
        }
    }

    /// Narrower than `ControlRoomWindow.railBelow` the list goes to its rail, so the grid keeps its room (terminals
    /// spec §3); wider again, it is as the user had it.
    mutating func widthChanged(isNarrow narrow: Bool) {
        guard narrow != isNarrow else { return }
        isNarrow = narrow
        if narrow {
            railWhenWide = isRail
            isRail = true
        } else {
            isRail = railWhenWide
        }
    }
}

/// Control Room (control room spec §3–§8, terminals spec §3): every chat on this Mac on the left, the terminals of the
/// chats in Workdeck's tmux in the middle, what their agents did and said on the right. The window opens the
/// controller's showing and closes it: nothing is read while it is closed. The window's shortcuts (⌥1–6, ⌥Z, ⌥N, ⌘0,
/// ⌥⌘0, ⌘N) are taken before a pane's terminal sees them; while a card shows, a pane's close card or a dialog, every key is
/// its own, but ⌘N on the setup card, which starts a chat.
struct ControlRoomWindow: View {
    static let id = "control-room"
    /// The list collapsed to its avatars; wide enough for the window's buttons above it.
    static let railWidth: CGFloat = 88
    /// The feed's column, artboard 0's: its narrowest (`ControlRoomChatPanelWidth`).
    static let feedWidth: CGFloat = ControlRoomChatPanelWidth.minimum
    /// Narrower than this the list is a rail (terminals spec §3).
    static let railBelow: CGFloat = 1130

    /// With the chat panel hidden the grid has its width, so the list keeps its room down to the same grid width.
    static func railBelow(chatPanelHidden: Bool) -> CGFloat {
        chatPanelHidden ? railBelow - feedWidth : railBelow
    }
    /// The spec's minimum: about the rail (88), one pane of 480 pt and the feed (368), 936 pt. With the grid's padding
    /// and the dividers that pane is a little under 480 pt at this width.
    static let minWidth: CGFloat = 940

    @Bindable var controller: ControlRoomController
    let grid: ControlRoomGridController
    let load: LoadModel
    @State private var state: ControlRoomWindowState
    /// The widest the chat panel may be in the window's width; its narrowest until the window is measured. Only this
    /// is kept, so a live resize of the window redraws it only between 1130 and 1402 pt.
    @State private var chatPanelRoom = ControlRoomChatPanelWidth.minimum
    /// The rail's row under the pointer.
    @State private var railRow = ControlRoomRailRowModel()
    @Environment(\.controlRoomPaneTmux) private var paneTmux

    /// `initialState` is for tests, as is a window that reads no load; the window starts from it once.
    init(
        controller: ControlRoomController, grid: ControlRoomGridController, load: LoadModel = LoadModel(read: { nil }, chats: { [:] }),
        initialState: ControlRoomWindowState = ControlRoomWindowState()
    ) {
        self.controller = controller
        self.grid = grid
        self.load = load
        _state = State(initialValue: initialState)
    }

    var body: some View {
        VStack(spacing: 0) {
            split
            ControlRoomLoadBar(load: load, controller: controller, grid: grid)
        }
        .overlay { ControlRoomRailRowLayer(list: list, model: railRow, isCovered: load.isListOpen) }
        .overlay { ControlRoomLoadListLayer(load: load, controller: controller, grid: grid) }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    state.toggleRail()
                } label: {
                    Label(state.isRail ? ControlRoomText.expandSidebar : ControlRoomText.collapseSidebar, systemImage: "sidebar.left")
                }
                .help(state.isRail ? ControlRoomText.expandSidebar : ControlRoomText.collapseSidebar)
            }
            // The feed's filter is the chat panel's: it goes with the panel, as Xcode's inspector buttons do.
            if !grid.isChatPanelHidden {
                ToolbarItem(placement: .primaryAction) {
                    ControlRoomNeedsYouToggle(isOn: $controller.filter.needsYouOnly)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    grid.toggleChatPanel()
                } label: {
                    Label(ControlRoomText.chatPanelButton(hidden: grid.isChatPanelHidden), systemImage: "sidebar.right")
                }
                .help(ControlRoomText.chatPanelHelp(hidden: grid.isChatPanelHidden))
            }
        }
        .background {
            ControlRoomWindowKeys(
                onKey: take, card: { shownCard }, onEscape: { [load] in load.closeList() },
                onCardKeyboard: { [grid] in grid.takeKeyboardForCard = $0 },
                onListKeyboard: { [grid] in grid.giveListKeyboard = $0 }, onIsKeyWindow: { [grid] in grid.isKeyWindow = $0 },
                onKeyboardOwner: { [grid] in grid.keyboardOwner = $0 }, onPress: { [grid] in grid.keyWasPressed() }
            )
            ControlRoomSeen { [load, controller] in
                load.isShown = $0
                controller.unseenChats?.isShown = $0
            }
            ControlRoomSetupWatch(grid: grid, hasLine: !state.isRail)
            ControlRoomRailKey { state.toggleRail() }
            ControlRoomPanelKey { grid.toggleChatPanel() }
            ControlRoomNewChatKey { grid.newChatByKey() }
        }
        // The transform is made again with the body, which reads the panel's state: a change of the width or of the
        // panel re-evaluates it.
        .onGeometryChange(for: Bool.self) { [railBelow = Self.railBelow(chatPanelHidden: grid.isChatPanelHidden)] in
            $0.size.width < railBelow
        } action: { isNarrow in
            state.widthChanged(isNarrow: isNarrow)
        }
        .onGeometryChange(for: CGFloat.self) {
            ControlRoomChatPanelWidth.room(windowWidth: $0.size.width)
        } action: { room in
            chatPanelRoom = room
        }
        .frame(minWidth: Self.minWidth, minHeight: 420 + ControlRoomLoadMetrics.height)
        .onAppear {
            controller.isOpen = true
        }
        .onDisappear {
            controller.isOpen = false
            load.isShown = false
            controller.unseenChats?.isShown = false
            // The next showing starts on Everyone.
            controller.filter.chat = nil
        }
    }

    private var split: some View {
        NavigationSplitView(columnVisibility: $state.visibility) {
            list
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if let setup = grid.setup, !state.isRail { ControlRoomSetupLine(model: setup) { grid.openSetup() } }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { [railRow, isRail = state.isRail] width in
                    if !isRail, width >= ControlRoomListBorder.minimum { railRow.listWidth = width }
                }
                // While the pane picker is open 0G's scrim dims the list, and a click on it closes the picker; while a
                // card shows, it cancels.
                .overlay { ControlRoomPickerScrim(grid: grid) }
                // Collapsing leaves the rail instead of hiding the list.
                .toolbar(removing: .sidebarToggle)
                // Outermost: inside `toolbar(removing:)` the column ignores it.
                .navigationSplitViewColumnWidth(
                    min: state.isRail ? Self.railWidth : ControlRoomListBorder.minimum,
                    ideal: state.isRail ? Self.railWidth : ControlRoomListBorder.ideal,
                    max: state.isRail ? Self.railWidth : ControlRoomListBorder.maximum
                )
        } detail: {
            HStack(spacing: 0) {
                ControlRoomGridView(grid: grid, controlRoom: controller, isCovered: load.isListOpen)
                    // The list's border, as wide to grab as the chat panel's; the rail's width is fixed, and the
                    // picker's scrim, or a card's, takes the click.
                    .overlay(alignment: .leading) {
                        if !state.isRail && grid.pickerSlot == nil && !grid.showsCard && !load.isListOpen {
                            ControlRoomListBorderGrab()
                                .frame(width: ControlRoomListBorder.grabWidth)
                                .pointerStyle(.columnResize)
                        }
                    }
                    // A card's dim over the grid; the picker draws its own there, its pane's header lifted.
                    .overlay {
                        if grid.showsCard {
                            ControlRoomPickerScrim(grid: grid)
                        }
                    }
                if !grid.isChatPanelHidden {
                    let shown = ControlRoomChatPanelWidth.shown(stored: grid.chatPanelWidth, room: chatPanelRoom)
                    HStack(spacing: 0) {
                        ControlRoomChatPanelHandle(
                            shownWidth: shown, storedWidth: grid.chatPanelWidth, room: chatPanelRoom,
                            isEnabled: grid.pickerSlot == nil && !grid.showsCard && !load.isListOpen,
                            resize: grid.resizeChatPanel(to:), ended: grid.chatPanelResizeEnded
                        )
                        ControlRoomFeedView(controller: controller)
                            .environment(\.controlRoomLimitCards, ControlRoomLimitCards(grid))
                            .environment(\.controlRoomEndedChats, ControlRoomEndedChats(grid))
                            .environment(\.controlRoomOpenOther, ControlRoomOpenOther(open: grid.openOtherMacsChat))
                            .frame(width: shown)
                    }
                    .overlay { ControlRoomPickerScrim(grid: grid) }
                }
            }
            // The card, a dialog or the close card (0H), over the grid and the chat panel.
            .overlay(alignment: .top) {
                ControlRoomCardLayer(grid: grid, controlRoom: controller)
            }
        }
    }

    private var list: ControlRoomSidebar {
        ControlRoomSidebar(controller: controller, state: $state, grid: grid, railRow: railRow)
    }

    /// The card over the window, whose keys come before any view or shortcut sees them (close dialog spec, dialogs spec
    /// §3): Return is End Chat (OK on a failure) or a dialog's main button, Esc Cancel (OK); no other key reaches a pane,
    /// the composer or the list, and none is a shortcut of the window's.
    private var shownCard: ControlRoomShownCard? {
        if grid.dialogs.open != nil {
            return ControlRoomShownCard(isDialog: true, answer: grid.answerDialogByKey)
        }
        return grid.showsCloseCard ? ControlRoomShownCard(isDialog: false, answer: grid.answerCloseCardByKey) : nil
    }

    /// A window shortcut (spec §8): it moves the keyboard or the zoom only, never what the feed shows. While the grid
    /// shows no panes (no tmux) it is taken and does nothing, so no request waits for a pane.
    private func take(_ key: ControlRoomWindowKey) -> Bool {
        guard ControlRoomGridView.content(tmuxAvailable: controller.tmuxIsAvailable, binary: paneTmux.binary()).showsPanes else {
            return true
        }
        switch key {
        case let .focus(slot): grid.focus(slot)
        case .zoom: grid.toggleZoom()
        case .nextNeedingYou: grid.nextNeedingYou()
        }
        return true
    }
}

/// Draws the card of an open dialog: the app's cards, unless a test of the shell they share draws its own.
struct ControlRoomDialogDrawing {
    let card: (ControlRoomDialogs.Kind, ControlRoomDialogs) -> AnyView

    static let app = ControlRoomDialogDrawing { AnyView(ControlRoomOpenDialog(kind: $0, dialogs: $1)) }
}

extension EnvironmentValues {
    @Entry var controlRoomDialogDrawing: ControlRoomDialogDrawing = .app
}

/// The card the window shows (dialogs spec §3): an open dialog's, else the close card (close dialog spec, 0H), over the
/// grid and the chat panel and centered in them (the artboards center it on the whole window; over the area it lies over
/// it stays clear of the list); nothing while no card shows. Only the card takes clicks here: the dim under it takes the
/// others.
private struct ControlRoomCardLayer: View {
    let grid: ControlRoomGridController
    let controlRoom: ControlRoomController
    @Environment(\.controlRoomDialogDrawing) private var drawing

    var body: some View {
        if let dialog = grid.dialogs.open {
            let opening = grid.dialogs.openings
            drawing.card(dialog, grid.dialogs)
                .environment(\.controlRoomCardHost, ControlRoomCardHost(
                    onTakeKeyboard: grid.cardTookKeyboard,
                    onActions: { [dialogs = grid.dialogs] in dialogs.cardActions($0, opening: opening) }
                ))
                // Outside the host: a card another one takes the place of is drawn once more, and with that one's host
                // its Return would answer there, so a Return in a new Add a Mac card would start the chat under it.
                .id(opening)
        } else if let content = ControlRoomCloseCard.content(
            confirmation: grid.closeConfirmation, failed: grid.closeFailed, notContinued: grid.continueFailure, chats: controlRoom.tmuxChats
        ) {
            TimelineView(.everyMinute) { _ in
                ControlRoomCloseCard(
                    content: content, now: controlRoom.now(),
                    onConfirm: { grid.answerCloseCard(.confirm) }, onCancel: { grid.answerCloseCard(.cancel) }
                )
            }
            .environment(\.controlRoomCardHost, ControlRoomCardHost(onTakeKeyboard: grid.cardTookKeyboard))
        }
    }
}

/// An open dialog's card.
private struct ControlRoomOpenDialog: View {
    let kind: ControlRoomDialogs.Kind
    let dialogs: ControlRoomDialogs

    var body: some View {
        switch kind {
        case let .setup(model):
            ControlRoomSetupCard(model: model, dialogs: dialogs)
        case let .newChat(model):
            ControlRoomNewChatCard(model: model, dialogs: dialogs)
        case let .limit(model):
            ControlRoomLimitCard(model: model, dialogs: dialogs)
        case let .addMac(model):
            ControlRoomAddMacCard(model: model, dialogs: dialogs)
        case let .removeMac(model):
            ControlRoomRemoveMacCard(model: model, dialogs: dialogs)
        case let .renameMac(model):
            ControlRoomRenameMacCard(model: model, dialogs: dialogs)
        case let .macHelp(help):
            ControlRoomMacHelpCard(help: help, dialogs: dialogs)
        case let .ownGrid(model):
            ControlRoomOwnGridCard(model: model, dialogs: dialogs)
        }
    }
}

/// The feed's "Needs you" filter as a toolbar icon, the filter symbol Mail's toolbar uses, filled while it is on.
struct ControlRoomNeedsYouToggle: View {
    @Binding var isOn: Bool

    static func symbol(isOn: Bool) -> String {
        isOn ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            Label(ControlRoomText.needsYou, systemImage: Self.symbol(isOn: isOn))
        }
        .toggleStyle(.button)
        .help(ControlRoomText.needsYouHelp)
    }
}

/// ⌘0 (terminals spec §8), the list's rail and back, as a button no one sees: SwiftUI takes its key as a key equivalent,
/// before the first responder gets it. Digits are digits on every layout.
private struct ControlRoomRailKey: View {
    let toggleRail: () -> Void

    var body: some View {
        Button("Chat List", action: toggleRail)
            .keyboardShortcut("0", modifiers: .command)
            .buttonStyle(.plain)
            .frame(width: 0, height: 0)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// ⌥⌘0, the chat panel's key (part 2b spec §7), as hidden as ⌘0's.
private struct ControlRoomPanelKey: View {
    let toggle: () -> Void

    var body: some View {
        Button("Chat Panel", action: toggle)
            .keyboardShortcut("0", modifiers: [.command, .option])
            .buttonStyle(.plain)
            .frame(width: 0, height: 0)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// ⌘N, the New chat card (dialogs spec §4), as hidden as ⌘0's: while Control Room is the key window. No other window of
/// the app has a ⌘N.
private struct ControlRoomNewChatKey: View {
    let open: () -> Void

    var body: some View {
        Button(ControlRoomText.newChatTitle, action: open)
            .keyboardShortcut("n", modifiers: .command)
            .buttonStyle(.plain)
            .frame(width: 0, height: 0)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
