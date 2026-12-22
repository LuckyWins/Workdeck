import SwiftUI

/// The foot of the chat panel: the message field (part 3 spec §3), or in the feed of a Claude Code chat that ended its bar
/// (past chats spec §3). The field's draft stays in the controller's `composer` meanwhile.
struct ControlRoomFeedFoot: View {
    let controller: ControlRoomController

    @Environment(\.controlRoomEndedChats) private var endedChats
    /// Counts the times a window became key: tmux may have been installed, or an account's hooks connected, meanwhile.
    @State private var availabilityChecks = 0

    var body: some View {
        let _ = availabilityChecks
        Group {
            if let chat = controller.ended.first(where: { $0.id == controller.filter.chat }), let content = endedChats.bar(for: chat) {
                ControlRoomEndedBar(content: content) { endedChats.continue(chat) }
                    // For the bar's account, and so that Continue has it at once.
                    .onChange(of: chat.id, initial: true) { endedChats.read() }
                    .onChange(of: availabilityChecks) { endedChats.read() }
            } else {
                ControlRoomComposer(controller: controller)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            availabilityChecks += 1
        }
    }
}

/// The bar of a chat that ended (0M): what it is, where Continue takes it, and the button, with a spinner from the click until
/// the chat runs again.
struct ControlRoomEndedBar: View {
    struct Content: Equatable {
        /// "Goes on in pane 4, on work", or what is missing.
        let note: String
        let isStarting: Bool
        let isEnabled: Bool
    }

    let content: Content
    let onContinue: () -> Void

    private static let radius: CGFloat = 14
    private static let padding: CGFloat = 8
    private static let textLeading: CGFloat = 13

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .circular)
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: ControlRoomText.composerEnded)
                    .font(.system(size: 13))
                    .foregroundStyle(Color(nsColor: ControlRoomDialogCardMetrics.text))
                Text(verbatim: content.note)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(nsColor: ControlRoomDialogCardMetrics.note))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ControlRoomCardButton(
                title: ControlRoomText.continueEnded, kind: .main, isEnabled: content.isEnabled,
                progress: content.isStarting ? ControlRoomText.paneContinuing : nil, action: onContinue
            )
        }
        .padding(Self.padding)
        .padding(.leading, Self.textLeading - Self.padding)
        .background {
            shape.fill(Color(nsColor: ControlRoomPickerMetrics.fieldBackground))
            shape.strokeBorder(Color(nsColor: ControlRoomPickerMetrics.fieldBorder), lineWidth: 1)
        }
        .padding(.top, ControlRoomComposerMetrics.outerTop)
        .padding(.horizontal, ControlRoomComposerMetrics.outerSides)
        .padding(.bottom, ControlRoomComposerMetrics.outerBottom)
        .background(.bar)
        .accessibilityElement(children: .contain)
    }
}

/// How a chat that ended goes on from its feed: with the grid in Control Room's window; elsewhere its feed keeps the message
/// field.
///
/// Equal by whose it is, as `ControlRoomLimitCards` is.
struct ControlRoomEndedChats: Equatable {
    static let none = ControlRoomEndedChats()

    private let grid: ControlRoomGridController?

    private init() {
        grid = nil
    }

    init(_ grid: ControlRoomGridController) {
        self.grid = grid
    }

    static func == (lhs: ControlRoomEndedChats, rhs: ControlRoomEndedChats) -> Bool {
        lhs.grid === rhs.grid
    }

    func bar(for chat: ControlRoomChat) -> ControlRoomEndedBar.Content? {
        grid?.endedBar(for: chat)
    }

    func `continue`(_ chat: ControlRoomChat) {
        grid?.continueEnded(chat)
    }

    /// Has the chats on disk read, which say what account the chat goes on on.
    func read() {
        grid?.pastChats?.refresh()
    }
}

extension EnvironmentValues {
    @Entry var controlRoomEndedChats = ControlRoomEndedChats.none
}
