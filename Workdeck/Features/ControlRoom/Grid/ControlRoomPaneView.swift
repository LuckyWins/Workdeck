import AppKit
import SwiftUI

/// What a pane's header and border say (control room terminals spec §5), pure for tests. `slot` counts from 0; the
/// header shows `number`. The title is display-only: the description and the mirror leave it out.
nonisolated struct ControlRoomPaneLook: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    enum Border: Equatable, Sendable {
        /// The pane has the keyboard: 2 pt blue.
        case keyboard
        /// Its chat needs you: 2 pt orange.
        case needsYou
        /// 1 pt separator.
        case plain
    }

    let slot: Int
    let project: String
    let title: String
    /// `main`, `work`, …; `codex` for Codex (2A's "M2 · work" without the Mac, which joins in part 5).
    let account: String
    let state: String
    let stateTint: ControlRoomTint
    let border: Border
    /// The session's chat ended: the pane keeps its last screen, dimmed.
    let isEnded: Bool

    var number: Int {
        slot + 1
    }

    /// `chat`: the chat the session runs now, or the last one it ran once it ended; `nil` while not known yet.
    /// `isRunning`: the session still runs a chat (it is among `ControlRoomController.tmuxChats`). The keyboard's blue
    /// wins over needs you's orange.
    static func make(slot: Int, chat: ControlRoomTmuxChat?, hasKeyboard: Bool, isRunning: Bool, now: Date) -> ControlRoomPaneLook {
        let state: (text: String, tint: ControlRoomTint)
        switch (isRunning, chat?.status) {
        case (false, _):
            state = (ControlRoomText.paneEnded, .secondary)
        case (true, .working?), (true, .compacting?):
            state = (ControlRoomText.paneWorking(since: chat?.since ?? now, now: now), .blue)
        case (true, .waiting?):
            state = (ControlRoomTag.needsYou.text, .orange)
        case (true, .idle?):
            state = (SessionsText.statusText(.idle), .secondary)
        case (true, nil):
            state = ("", .secondary)
        }
        let border: Border = if hasKeyboard {
            .keyboard
        } else if isRunning, chat?.status == .waiting {
            .needsYou
        } else {
            .plain
        }
        return ControlRoomPaneLook(
            slot: slot,
            project: chat?.chat.project ?? "",
            title: chat.map(title) ?? "",
            account: chat.map(account) ?? "",
            state: state.text,
            stateTint: state.tint,
            border: border,
            isEnded: !isRunning
        )
    }

    /// What VoiceOver reads for the pane: "Pane 2, Workdeck, Review screen, working 22 min".
    func spoken(isDetached: Bool) -> String {
        (["Pane \(number)", project, title, state] + (isDetached ? [ControlRoomText.paneDetached] : []))
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    /// "new chat" while the chat is blank or has no title yet.
    private static func title(_ chat: ControlRoomTmuxChat) -> String {
        guard !chat.isBlank, let title = chat.title.map(ControlRoomText.oneLine), !title.isEmpty else {
            return ControlRoomText.pickerNewChat
        }
        return title
    }

    private static func account(_ chat: ControlRoomTmuxChat) -> String {
        chat.chat.agent == .codex ? "codex" : chat.chat.account ?? "main"
    }

    var description: String {
        "ControlRoomPaneLook(slot: \(slot))"
    }

    var customMirror: Mirror {
        Mirror(self, children: [
            "slot": slot, "project": project, "account": account, "state": state, "border": border, "isEnded": isEnded,
        ], displayStyle: .struct)
    }
}

/// Where a pane's tmux client comes from: the binary and the server's socket name. The app's panes run the installed
/// tmux on Workdeck's server (terminals spec §10); tests give a stand-in, so none reaches the user's server.
nonisolated struct ControlRoomPaneTmux: Sendable {
    /// Looked up when the grid draws, as `WorkdeckTmuxController.isAvailable` is.
    let binary: @Sendable () -> URL?
    let socketName: String

    static let installed = ControlRoomPaneTmux(binary: { WorkdeckTmuxController.installedTmux() }, socketName: WorkdeckTmux.socketName)
}

extension EnvironmentValues {
    @Entry var controlRoomPaneTmux: ControlRoomPaneTmux = .installed
}

/// The panes' shapes and colors (artboards 0 and 2A).
nonisolated enum ControlRoomPaneMetrics {
    static let cornerRadius: CGFloat = 11
    /// The space around the terminal inside the pane.
    static let terminalVertical: CGFloat = 9
    static let terminalHorizontal: CGFloat = 11
    /// An ended pane's last screen.
    static let endedOpacity: CGFloat = 0.45
    static let slotSquare: CGFloat = 16

    /// The pane's body: the terminal's own background, so the space around it is part of the screen.
    static let body = NSColor(name: nil) { appearance in
        isDark(appearance) ? NSColor(srgbRed: 0x12 / 255, green: 0x12 / 255, blue: 0x14 / 255, alpha: 1) : .white
    }

    /// The header's bar: 0's `#1F2025` on a dark window; a light gray on a light one.
    static let header = NSColor(name: nil) { appearance in
        isDark(appearance) ? NSColor(srgbRed: 0x1F / 255, green: 0x20 / 255, blue: 0x25 / 255, alpha: 1) : NSColor(white: 0.955, alpha: 1)
    }

    private static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}

/// A pane that shows a tmux session (spec §5): the header, the chat's terminal, and, when its client left while the
/// chat runs, "Detached — click to attach again" over the last screen. Once the session's chat ended the terminal stays,
/// dimmed, with "ended" in the header. While detached or ended the mouse stops above the terminal: its client is gone,
/// and tmux's mouse and focus modes would send it bytes.
struct ControlRoomSessionPane: View {
    let slot: Int
    let session: String
    let grid: ControlRoomGridController
    let controlRoom: ControlRoomController
    let tmux: URL
    let socketName: String

    /// Counts the attaches: a new value gives the terminal a new identity, and a new terminal attaches.
    @State private var attempt = 0
    /// The client runs; `false` once it ended (detached, tmux gone, the session ended) or did not start.
    @State private var isAttached = true
    /// The chat the session ran last, for the header once the session ended. In memory while the pane shows.
    @State private var lastChat: ControlRoomTmuxChat?

    var body: some View {
        let current = controlRoom.tmuxChats[session]
        let look = look(current: current, now: controlRoom.now())
        let isDetached = !isAttached && !look.isEnded
        VStack(spacing: 0) {
            TimelineView(.everyMinute) { _ in
                ControlRoomPaneHeader(
                    look: self.look(current: current, now: controlRoom.now()), isZoomed: grid.zoomedSlot == slot,
                    onPick: { grid.openPicker(for: slot) }, onZoom: { grid.toggleZoom(of: slot) }
                )
            }
            ZStack {
                ControlRoomTerminalView(
                    session: session, tmux: tmux, socketName: socketName, focusRequested: grid.focusRequest == slot,
                    onFirstResponder: firstResponderChanged, onProcessEnd: { isAttached = false }
                )
                .id(attempt)
                .padding(.vertical, ControlRoomPaneMetrics.terminalVertical)
                .padding(.horizontal, ControlRoomPaneMetrics.terminalHorizontal)
                .opacity(look.isEnded ? ControlRoomPaneMetrics.endedOpacity : 1)
                .allowsHitTesting(isAttached && !look.isEnded)
                if isDetached {
                    Button(action: attachAgain) {
                        Text(ControlRoomText.paneDetached)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.regularMaterial, in: Capsule())
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else if look.isEnded {
                    // The dimmed screen stays; clicks and the wheel stop here.
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture {}
                }
            }
        }
        .modifier(ControlRoomPaneFrame(border: look.border))
        .onChange(of: current, initial: true) { _, chat in
            if let chat {
                lastChat = chat
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(look.spoken(isDetached: isDetached))
    }

    /// Before tmux was read nothing is known to have ended.
    private func look(current: ControlRoomTmuxChat?, now: Date) -> ControlRoomPaneLook {
        ControlRoomPaneLook.make(
            slot: slot, chat: current ?? lastChat, hasKeyboard: grid.keyboardSlot == slot,
            isRunning: current != nil || !controlRoom.hasReadTmux, now: now
        )
    }

    /// The terminal took or left the keyboard: the grid's blue follows it, and a focus request for this pane is over.
    private func firstResponderChanged(_ hasKeyboard: Bool) {
        if hasKeyboard {
            grid.keyboardSlot = slot
        } else if grid.keyboardSlot == slot {
            grid.keyboardSlot = nil
        }
        if grid.focusRequest == slot {
            grid.focusHandled()
        }
    }

    /// A new terminal for the same session, with the keyboard: the click was in the pane.
    private func attachAgain() {
        isAttached = true
        attempt += 1
        grid.focus(slot)
    }
}

/// A slot with no session (spec §5, §11): "Empty" and "Show a chat…", which opens the picker; while no chat runs in
/// Workdeck's tmux, where to start one instead.
struct ControlRoomEmptyPane: View {
    enum Content: Equatable {
        case empty, startInTmux
    }

    let slot: Int
    let content: Content
    /// A focus request for this slot: there is nothing to take the keyboard, so it ends here.
    let isFocusRequested: Bool
    let onShow: () -> Void
    let onFocusRequest: () -> Void

    /// What an empty pane says: where to start a chat once tmux was read and runs none.
    static func content(hasReadTmux: Bool, tmuxChats: Int) -> Content {
        hasReadTmux && tmuxChats == 0 ? .startInTmux : .empty
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                ControlRoomSlotSquare(number: slot + 1, color: .gray)
                Spacer(minLength: 0)
            }
            .modifier(ControlRoomPaneHeaderBar())
            VStack(spacing: 10) {
                switch content {
                case .empty:
                    Text(ControlRoomText.paneEmpty)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Button(ControlRoomText.showAChat, action: onShow)
                case .startInTmux:
                    Text(ControlRoomText.startInTmux)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .modifier(ControlRoomPaneFrame(border: .plain))
        .onChange(of: isFocusRequested, initial: true) { _, requested in
            if requested {
                onFocusRequest()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pane \(slot + 1), \(ControlRoomText.paneEmpty)")
    }
}

/// A pane's header (2A, at 0's sizes): the slot's number on its repository's color, the repository in bold, "› title"
/// cut first with the ⌄ that opens the picker, the account, the state in its color, and ⤢.
struct ControlRoomPaneHeader: View {
    let look: ControlRoomPaneLook
    let isZoomed: Bool
    let onPick: () -> Void
    let onZoom: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            ControlRoomSlotSquare(number: look.number, color: look.project.isEmpty ? .gray : RepositoryColor.color(for: look.project))
            if !look.project.isEmpty {
                Button(action: onPick) {
                    HStack(spacing: 7) {
                        Text(verbatim: look.project)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.primary)
                            .layoutPriority(1)
                        HStack(spacing: 4) {
                            Text(verbatim: "› \(look.title)")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .truncationMode(.tail)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show another chat in pane \(look.number)")
                Text(verbatim: look.account)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            Spacer(minLength: 6)
            Text(verbatim: look.state)
                .font(.system(size: 10.5))
                .foregroundStyle(look.stateTint.textStyle)
                .lineLimit(1)
                .fixedSize()
            Button(action: onZoom) {
                Label(
                    isZoomed ? ControlRoomText.unzoom : ControlRoomText.zoom,
                    systemImage: isZoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
                )
                .labelStyle(.iconOnly)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help(isZoomed ? "Show all panes (⌥Z)" : "Zoom (⌥Z)")
        }
        .modifier(ControlRoomPaneHeaderBar())
    }
}

/// The header's bar: its padding, color and the line under it.
private struct ControlRoomPaneHeaderBar: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(minHeight: 18)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color(nsColor: ControlRoomPaneMetrics.header))
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(height: 1)
            }
    }
}

/// A pane's number on a 16 × 16 rounded square in its repository's color, white and bold (0, 2A).
struct ControlRoomSlotSquare: View {
    let number: Int
    let color: Color

    var body: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(color)
            .frame(width: ControlRoomPaneMetrics.slotSquare, height: ControlRoomPaneMetrics.slotSquare)
            .overlay {
                Text(verbatim: "\(number)")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}

/// A pane's card: the body's color, the corners, and the border (spec §5): 2 pt blue for the keyboard's pane, else 2 pt
/// orange while its chat needs you, else 1 pt separator.
struct ControlRoomPaneFrame: ViewModifier {
    let border: ControlRoomPaneLook.Border

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: ControlRoomPaneMetrics.cornerRadius, style: .continuous)
        content
            .background(Color(nsColor: ControlRoomPaneMetrics.body))
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(color, lineWidth: border == .plain ? 1 : 2)
            }
    }

    private var color: Color {
        switch border {
        case .keyboard: .blue
        case .needsYou: .orange
        case .plain: Color(nsColor: .separatorColor)
        }
    }
}
