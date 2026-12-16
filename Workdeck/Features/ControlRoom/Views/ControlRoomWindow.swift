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
/// controller's showing and closes it: nothing is read while it is closed. The window's shortcuts (⌥1–6, ⌥Z, ⌥N, ⌘0)
/// are taken before a pane's terminal sees them.
struct ControlRoomWindow: View {
    static let id = "control-room"
    /// The list collapsed to its avatars; wide enough for the window's buttons above it.
    static let railWidth: CGFloat = 88
    /// The feed's column, artboard 0's.
    static let feedWidth: CGFloat = 368
    /// Narrower than this the list is a rail (terminals spec §3).
    static let railBelow: CGFloat = 1130
    /// The rail, one pane of 480 pt and the feed.
    static let minWidth: CGFloat = 940

    @Bindable var controller: ControlRoomController
    let grid: ControlRoomGridController
    @State private var state: ControlRoomWindowState

    /// `initialState` is for tests; the window starts from it once.
    init(controller: ControlRoomController, grid: ControlRoomGridController, initialState: ControlRoomWindowState = ControlRoomWindowState()) {
        self.controller = controller
        self.grid = grid
        _state = State(initialValue: initialState)
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $state.visibility) {
            ControlRoomSidebar(controller: controller, state: $state)
                // Collapsing leaves the rail instead of hiding the list.
                .toolbar(removing: .sidebarToggle)
                // Outermost: inside `toolbar(removing:)` the column ignores it.
                .navigationSplitViewColumnWidth(
                    min: state.isRail ? Self.railWidth : 220,
                    ideal: state.isRail ? Self.railWidth : 270,
                    max: state.isRail ? Self.railWidth : 420
                )
        } detail: {
            HStack(spacing: 0) {
                ControlRoomGridView(grid: grid, controlRoom: controller)
                Divider()
                ControlRoomFeedView(controller: controller)
                    .frame(width: Self.feedWidth)
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    state.toggleRail()
                } label: {
                    Label(state.isRail ? ControlRoomText.expandSidebar : ControlRoomText.collapseSidebar, systemImage: "sidebar.left")
                }
                .help(state.isRail ? ControlRoomText.expandSidebar : ControlRoomText.collapseSidebar)
            }
            ToolbarItem(placement: .primaryAction) {
                Toggle(ControlRoomText.needsYou, isOn: $controller.filter.needsYouOnly)
                    .toggleStyle(.button)
                    .help("Only the chats waiting for you")
            }
        }
        .background {
            ControlRoomShortcutKeys(grid: grid) { state.toggleRail() }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < Self.railBelow } action: { isNarrow in
            state.widthChanged(isNarrow: isNarrow)
        }
        .frame(minWidth: Self.minWidth, minHeight: 420)
        .onAppear {
            controller.isOpen = true
        }
        .onDisappear {
            controller.isOpen = false
            // The next showing starts on Everyone.
            controller.filter.chat = nil
        }
    }
}

/// The window's shortcuts (terminals spec §8) as buttons no one sees: SwiftUI takes their keys as key equivalents,
/// before the first responder (a pane's terminal, the list) gets the key. ⌥1–6 give a pane the keyboard, ⌥Z zooms,
/// ⌥N goes to the next pane that needs you, ⌘0 puts the list on its rail and back; none changes what the feed shows.
private struct ControlRoomShortcutKeys: View {
    let grid: ControlRoomGridController
    let toggleRail: () -> Void

    var body: some View {
        ZStack {
            ForEach(0..<ControlRoomGrid.slotLimit, id: \.self) { slot in
                Button("Pane \(slot + 1)") { grid.focus(slot) }
                    .keyboardShortcut(KeyEquivalent(Character("\(slot + 1)")), modifiers: .option)
            }
            Button(ControlRoomText.zoom) { grid.toggleZoom() }
                .keyboardShortcut("z", modifiers: .option)
            Button("Next That Needs You") { grid.nextNeedingYou() }
                .keyboardShortcut("n", modifiers: .option)
            Button("Chat List") { toggleRail() }
                .keyboardShortcut("0", modifiers: .command)
        }
        .buttonStyle(.plain)
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
