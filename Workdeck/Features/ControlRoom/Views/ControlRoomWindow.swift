import SwiftUI

/// What the window keeps while it shows: whether the list is a rail of avatars and whether Ended is open. A value, so
/// making one with every `init` of the window costs nothing.
struct ControlRoomWindowState: Equatable {
    var isRail = false
    var showsEnded = false
    var visibility: NavigationSplitViewVisibility = .all
}

/// Control Room (control room spec §3–§8): every chat on this Mac on the left, what their agents did and said on the
/// right. The window opens the controller's showing and closes it: nothing is read while it is closed.
struct ControlRoomWindow: View {
    static let id = "control-room"
    /// The list collapsed to its avatars; wide enough for the window's buttons above it.
    static let railWidth: CGFloat = 88

    @Bindable var controller: ControlRoomController
    @State private var state: ControlRoomWindowState

    /// `initialState` is for tests; the window starts from it once.
    init(controller: ControlRoomController, initialState: ControlRoomWindowState = ControlRoomWindowState()) {
        self.controller = controller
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
            ControlRoomFeedView(controller: controller)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    state.isRail.toggle()
                    state.visibility = .all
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
        .frame(minWidth: 640, minHeight: 420)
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
