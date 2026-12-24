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
    /// `main`, `work`, …; `codex` for Codex.
    let account: String
    let state: String
    let stateTint: ControlRoomTint
    let border: Border
    /// The session's chat ended: the pane keeps its last screen, dimmed.
    let isEnded: Bool
    /// The state is the plan limit the chat stopped at, which the header says with its mark.
    var isAtLimit = false
    /// The name of the other Mac the chat is on, and whether it cannot be reached.
    var mac: String?
    /// The computer's own name.
    var macFullName: String?
    var isOffline = false

    var number: Int {
        slot + 1
    }

    /// `chat`: the chat the session runs now (`isCurrent`), or the last one it ran (the gap after `/clear` until the new
    /// chat shows, or once the pane ended); `nil` while not known yet. `isRunning`: the pane has not ended (spec §5: its
    /// client ended and its session is gone). `isOffline`: its Mac, `mac`, cannot be reached. Only a current chat has a state
    /// and a needs-you border; the keyboard's blue wins over needs you's orange.
    static func make(
        slot: Int, chat: ControlRoomTmuxChat?, hasKeyboard: Bool, isRunning: Bool, now: Date, isCurrent: Bool = true,
        isOffline: Bool = false, mac: String? = nil, macFullName: String? = nil
    ) -> ControlRoomPaneLook {
        let reads = isCurrent ? chat?.state : nil
        let state: (text: String, tint: ControlRoomTint)
        switch (isRunning, reads) {
        case (false, _):
            state = (ControlRoomText.paneEnded, .secondary)
        case _ where isOffline:
            state = (ControlRoomText.paneOffline, .secondary)
        case (true, .live(.working)?), (true, .live(.compacting)?):
            state = (ControlRoomText.paneWorking(since: chat?.since ?? now, now: now), .blue)
        case (true, .stopped(let stop)?):
            state = (ControlRoomChatState.stopped(stop).word, stop == .atLimit ? .orange : .secondary)
        case (true, .live(.waiting)?):
            state = (ControlRoomTag.needsYou.text, .orange)
        case (true, .live(.idle)?):
            state = (SessionsText.statusText(.idle), .secondary)
        case (true, .ended?), (true, nil):
            state = ("", .secondary)
        }
        let border: Border = if hasKeyboard {
            .keyboard
        } else if isRunning, reads == .live(.waiting) {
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
            isEnded: !isRunning,
            isAtLimit: isRunning && reads == .stopped(.atLimit),
            mac: mac,
            macFullName: macFullName,
            isOffline: isOffline
        )
    }

    /// What VoiceOver reads for the pane: "Pane 2, Workdeck, Review screen, working 22 min"; a chat of another Mac has its name
    /// before the state.
    func spoken(isDetached: Bool, notice: String? = nil) -> String {
        (["Pane \(number)", project, title, macFullName ?? mac ?? "", state] + (isDetached ? [ControlRoomText.paneDetached] : []) + [notice ?? ""])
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
    /// The client of another Mac's chat.
    var remote: ControlRoomRemoteClient = { ControlRoomPaneClient.remote(config: $0, mac: $1, session: $2) }

    static let installed = ControlRoomPaneTmux(binary: { WorkdeckTmuxController.installedTmux() }, socketName: WorkdeckTmux.socketName)
}

/// What shows a session of another Mac, by the file of that Mac's connection.
typealias ControlRoomRemoteClient = @Sendable (_ config: URL, MacID, _ session: String) -> (executable: String, arguments: [String])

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
    /// The header's content and the space above and under it: 30 pt in all (0's 32 with its border).
    static let headerContent: CGFloat = 18
    static let headerVertical: CGFloat = 6
    static var headerHeight: CGFloat {
        headerContent + 2 * headerVertical
    }

    /// The least text a pane shows: Claude Code's question with four answers can still be read and answered at this size
    /// (tried on 2.1.357; pane sizes spec §4).
    static let smallestColumns = 40
    static let smallestRows = 8
    /// The smallest pane a border can be dragged to: that text, the space around it and the header. The panes' layout
    /// asks for it off the main actor, where `ControlRoomTerminal`'s font cannot be read, so its size is here again; a
    /// test holds the two together.
    static let smallestPane: CGSize = {
        let fontSize: CGFloat = 11.5
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        let advance = ("W" as NSString).size(withAttributes: [.font: font]).width
        // SwiftTerm's cell: a letter's advance to the nearest pixel, the line (1.5 times the font) up to a whole point.
        let cell = CGSize(width: (advance * 2).rounded() / 2, height: (fontSize * 1.5).rounded(.up))
        return CGSize(
            width: CGFloat(smallestColumns) * cell.width + 2 * terminalHorizontal,
            height: CGFloat(smallestRows) * cell.height + 2 * terminalVertical + headerHeight
        )
    }()

    /// The pane's body: the terminal's own background, so the space around it is part of the screen.
    static let body = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0x12, 0x12, 0x14) : .white
    }

    /// The header's bar: 0's `#1F2025` on a dark window; a light gray on a light one.
    static let header = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0x1F, 0x20, 0x25) : NSColor(white: 0.955, alpha: 1)
    }

    /// Whether `appearance` is a dark one: the panes' and the picker's colors follow it.
    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    /// An sRGB color from 0–255 components, as the artboards give them.
    static func rgb(_ red: Int, _ green: Int, _ blue: Int, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: alpha)
    }
}

/// A pane that shows a tmux session (spec §5): the header, the chat's terminal, and, when its client left while the
/// session runs, "Detached — click to attach again" over the last screen. Once the client ended and the session is gone
/// the pane has ended (R17): the terminal stays, dimmed, with "ended" in the header. While the client runs the pane is
/// live, also between two chats (the gap after `/clear`), whose header has no state then. While detached or ended the
/// mouse stops above the terminal, whose client is gone (tmux's mouse and focus modes would send it bytes), and the
/// pane has no keyboard's blue. A session restored at the opening that tmux may no longer run has no terminal until the
/// first tmux read (`ControlRoomGridController.mayAttach`): only its header, as for a session with no chat. A chat of another
/// Mac runs `ssh` in place of the tmux client; while that Mac is away the last screen is dimmed under a strip that says so.
struct ControlRoomSessionPane: View {
    let slot: Int
    let session: String
    let grid: ControlRoomGridController
    let controlRoom: ControlRoomController
    let tmux: URL
    let socketName: String
    var remoteClient: ControlRoomRemoteClient = ControlRoomPaneTmux.installed.remote

    /// The chat the session ran last, for the header once the session ended. In memory while the pane shows.
    @State private var lastChat: ControlRoomTmuxChat?
    /// A list row is dragged over the pane.
    @State private var isDropTarget = false

    var body: some View {
        let current = controlRoom.tmuxChats[session]
        let isEnded = grid.isEnded(session)
        let isDetached = grid.isDetached(session)
        let place = grid.place(of: session)
        let look = look(current: current, isEnded: isEnded, now: controlRoom.now())
        // Never this Mac's tmux with the name of a session there.
        let showsScreen = grid.mayAttach(session) && (place == nil || remote != nil)
        VStack(spacing: 0) {
            TimelineView(.everyMinute) { _ in
                ControlRoomPaneHeader(
                    look: self.look(current: current, isEnded: isEnded, now: controlRoom.now()), isZoomed: grid.zoomedSlot == slot,
                    isPinned: grid.isPinned(slot), onPick: { grid.togglePicker(for: slot) }, onZoom: { grid.toggleZoom(of: slot) },
                    onTogglePin: { grid.togglePin(slot) }, onClose: { [session] in Task { await grid.close(slot, session: session) } },
                    closeHelp: grid.macFullName(of: session).map(ControlRoomText.paneCloseHelp(on:)) ?? ControlRoomText.paneCloseHelp,
                    limit: isEnded ? nil : current.flatMap(limitMark)
                )
            }
            if showsScreen {
                let hasDrawn = grid.drawn[session] != nil
                let notice = notice(of: place, showsScreen: hasDrawn)
                terminal(isEnded: isEnded, isDetached: isDetached, isWaiting: notice != nil)
                    .overlay(alignment: hasDrawn ? .bottom : .center) {
                        if let notice {
                            ControlRoomPaneNotice(text: notice, isStrip: hasDrawn, onTryNow: tryNow(for: place))
                        }
                    }
            } else if let notice = notice(of: place, showsScreen: false) {
                ControlRoomPaneNotice(text: notice, isStrip: false, onTryNow: tryNow(for: place))
            } else {
                Color.clear
            }
        }
        .modifier(ControlRoomPaneFrame(border: look.border))
        .modifier(ControlRoomPaneDrop(isTargeted: $isDropTarget, accepts: { grid.accepts($0, in: slot) }) { grid.drop($0, in: slot) })
        .onChange(of: current, initial: true) { _, chat in
            if let chat {
                lastChat = chat
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(look.spoken(isDetached: isDetached, notice: notice(of: place, showsScreen: showsScreen && grid.drawn[session] != nil)))
    }

    /// What a pane says while the Mac of its chat is away, or its client is on its way.
    private func notice(of place: ControlRoomPanePlace?, showsScreen: Bool) -> String? {
        switch place {
        case let .connecting(mac): ControlRoomText.paneConnecting(to: mac)
        case let .offline(mac, since): ControlRoomText.paneOffline(mac, screenOf: showsScreen ? since : nil, now: controlRoom.now())
        case .attached where grid.isAttaching(session): grid.macName(of: session).map(ControlRoomText.paneConnecting(to:))
        case .attached, .gone, nil: nil
        }
    }

    private func tryNow(for place: ControlRoomPanePlace?) -> (() -> Void)? {
        if case .offline = place { { grid.tryMacNow(of: session) } } else { nil }
    }

    /// `nil` for a chat of this Mac.
    private var remote: (executable: String, arguments: [String])? {
        guard let there = MacChatID.split(session), let macs = grid.macs else { return nil }
        return remoteClient(macs.controller.configURL(of: there.mac), there.mac, there.name)
    }

    /// The chat's terminal, with the overlay of a detached or ended pane. Each attach again (`attaches`) gives the
    /// terminal a new identity, and a new terminal attaches; another Mac's behind the last screen until it draws, dimmed as the
    /// pane says that it waits (`isWaiting`).
    private func terminal(isEnded: Bool, isDetached: Bool, isWaiting: Bool) -> some View {
        let current = grid.attaches[session, default: 0]
        let shown = grid.drawn[session] ?? (isWaiting ? nil : current)
        return ZStack {
            ForEach(Set([current, shown ?? current]).sorted(), id: \.self) { attempt in
                ControlRoomTerminalView(
                    session: session, tmux: tmux, socketName: socketName, remote: remote,
                    focusRequested: attempt == current && grid.focusRequest == slot,
                    isHidden: grid.isAway(session) || grid.zoomedSlot.map { $0 != slot } ?? false, isOver: attempt != current,
                    onFirstResponder: { [session] in firstResponderChanged($0, session: session, attempt: attempt) },
                    onProcessEnd: { [session] in clientEnded(session, attempt: attempt) }, onFocusRequestEnded: focusRequestEnded,
                    onDrew: { [session] in grid.clientDrew(session, attempt: attempt) }
                )
                .opacity(attempt != shown ? 0 : isEnded || isWaiting ? ControlRoomPaneMetrics.endedOpacity : 1)
            }
            .padding(.vertical, ControlRoomPaneMetrics.terminalVertical)
            .padding(.horizontal, ControlRoomPaneMetrics.terminalHorizontal)
            .allowsHitTesting(!isWaiting && !grid.endedClients.contains(session))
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
            } else if isEnded || isWaiting {
                // The dimmed screen stays; clicks and the wheel stop here.
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {}
            }
        }
    }

    /// The mark of a chat at its plan limit, which opens the card where the chat can be moved.
    private func limitMark(_ chat: ControlRoomTmuxChat) -> ControlRoomLimitMark? {
        let id = chat.chat.sessionID
        guard let limit = controlRoom.limit(of: id) else { return nil }
        return ControlRoomLimitMark(
            reason: ControlRoomText.limitReached(limit), onContinue: grid.canContinueElsewhere(id) ? { grid.openLimitCard(forChat: id) } : nil
        )
    }

    /// The chat the session runs now, else the last one it ran, which has no state (spec §5, R17).
    private func look(current: ControlRoomTmuxChat?, isEnded: Bool, now: Date) -> ControlRoomPaneLook {
        ControlRoomPaneLook.make(
            slot: slot, chat: current ?? lastChat, hasKeyboard: grid.keyboardSlot == slot, isRunning: !isEnded, now: now,
            isCurrent: current != nil, isOffline: isOffline, mac: grid.macName(of: session), macFullName: grid.macFullName(of: session)
        )
    }

    private var isOffline: Bool {
        if case .offline = grid.place(of: session) { true } else { false }
    }

    /// The terminal took or left the keyboard: the grid's blue follows it while its client runs. Only the terminal the
    /// slot shows now counts (`reportCounts`). A report that it left may come after a newer focus request (the picker's
    /// field took the keyboard, then gave it back): it ends none. One that it took the keyboard under a card does not
    /// count: the card takes it back, and one kept would be stale when the card goes before the terminal says it left.
    private func firstResponderChanged(_ hasKeyboard: Bool, session: String, attempt: Int) {
        let currentAttempt = grid.attaches[self.session, default: 0]
        guard Self.reportCounts(session: session, attempt: attempt, slot: slot, grid: grid.grid, currentAttempt: currentAttempt) else { return }
        if hasKeyboard, grid.showsCard { return }
        if hasKeyboard, !grid.endedClients.contains(session), !grid.isAway(session) {
            grid.keyboardSlot = slot
        } else if !hasKeyboard, grid.keyboardSlot == slot {
            grid.keyboardSlot = nil
        }
    }

    /// Whether a terminal's report counts: it comes from the terminal `slot` shows now, the one of its session and of the
    /// pane's latest attach. A terminal another chat replaced (a pick or a drop into the pane with the keyboard) or a
    /// detached one attached again may report it left the keyboard after the new one took it: that must not take the
    /// keyboard's blue from the new one.
    static func reportCounts(session: String, attempt: Int, slot: Int, grid: ControlRoomGrid, currentAttempt: Int) -> Bool {
        grid.session(in: slot) == session && attempt == currentAttempt
    }

    /// The terminal acted on a focus request for this pane: it is over.
    private func focusRequestEnded() {
        if grid.focusRequest == slot {
            grid.focusHandled()
        }
    }

    /// The client left: detached or ended, the pane gives up the keyboard's blue; nothing typed there reaches a chat. Only
    /// the terminal the slot shows now counts (`reportCounts`): a chat that moved to another account may be back under the
    /// name of the session that ended, before the old client says so.
    private func clientEnded(_ session: String, attempt: Int) {
        let currentAttempt = grid.attaches[self.session, default: 0]
        guard Self.reportCounts(session: session, attempt: attempt, slot: slot, grid: grid.grid, currentAttempt: currentAttempt) else { return }
        grid.clientEnded(session)
    }

    /// A new terminal for the same session, with the keyboard: the click was in the pane.
    private func attachAgain() {
        grid.attachAgain(session)
    }
}

/// What a pane says while the Mac of its chat is away (other Macs spec §6, 0Q): a strip at the foot of its last screen, or, with
/// no screen, the words in its middle.
struct ControlRoomPaneNotice: View {
    let text: String
    let isStrip: Bool
    let onTryNow: (() -> Void)?

    /// `#8E8E93`, the secondary label color.
    private static let offlineRing = ControlRoomDialogCardMetrics.color(0x8E, 0x8E, 0x93, light: .secondaryLabelColor)
    private static let offlineRingSize: CGFloat = 8

    var body: some View {
        if isStrip {
            HStack(spacing: 8) {
                Circle()
                    .strokeBorder(Color(nsColor: Self.offlineRing), lineWidth: 1.5)
                    .frame(width: Self.offlineRingSize, height: Self.offlineRingSize)
                words
                Spacer(minLength: 0)
                button
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 11)
            .background(Color(nsColor: ControlRoomPaneMetrics.header))
            .overlay(alignment: .top) {
                Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1)
            }
        } else {
            VStack(spacing: 10) {
                words.multilineTextAlignment(.center)
                button
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var words: some View {
        Text(verbatim: text)
            .font(.system(size: isStrip ? 11.5 : 13))
            .foregroundStyle(isStrip ? AnyShapeStyle(Color(nsColor: ControlRoomPickerMetrics.title)) : AnyShapeStyle(.secondary))
    }

    @ViewBuilder
    private var button: some View {
        if let onTryNow {
            Button(ControlRoomText.macTryNow, action: onTryNow)
                .controlSize(isStrip ? .small : .regular)
                .fixedSize()
        }
    }
}

/// A slot with no session (spec §5, §11): "Empty" and "Show a chat…", which opens the picker; while no chat runs in
/// Workdeck's tmux, where to start one instead.
struct ControlRoomEmptyPane: View {
    enum Content: Equatable {
        case empty, startInTmux
        /// A chat that ended is about to go on here (past chats spec §3).
        case continuing
    }

    let slot: Int
    let content: Content
    /// A focus request for this slot: there is nothing to take the keyboard, so it ends here.
    let isFocusRequested: Bool
    let onShow: () -> Void
    /// "New chat here…": the New chat card, for this pane.
    let onNewChat: () -> Void
    let onFocusRequest: () -> Void
    /// Whether a drag's strings would be placed here, and a drop of them: whether they were.
    var accepts: ([String]) -> Bool = { _ in false }
    var onDrop: ([String]) -> Bool = { _ in false }

    /// The pane's pin (part 2b spec §3): a pinned empty pane is kept empty.
    var isPinned = false
    var onTogglePin: () -> Void = {}

    @State private var isDropTarget = false
    @State private var isHovering = false

    /// What an empty pane says: where to start a chat once tmux was read and runs none, unless one is on its way.
    static func content(hasReadTmux: Bool, tmuxChats: Int, isContinuing: Bool = false) -> Content {
        isContinuing ? .continuing : hasReadTmux && tmuxChats == 0 ? .startInTmux : .empty
    }

    /// What VoiceOver calls the pane.
    static func label(slot: Int, isPinned: Bool, content: Content) -> String {
        let isEmpty = isPinned ? ControlRoomText.paneKeptEmpty : ControlRoomText.paneEmpty
        return "Pane \(slot + 1), \(content == .continuing ? ControlRoomText.paneContinuing : isEmpty)"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                ControlRoomSlotSquare(number: slot + 1, color: .gray)
                Spacer(minLength: 0)
                if ControlRoomPinButton.isInLayout(isPinned: isPinned, isHovering: isHovering) {
                    ControlRoomPinButton(number: slot + 1, isPinned: isPinned, action: onTogglePin)
                }
            }
            .modifier(ControlRoomPaneHeaderBar())
            .onHover { isHovering = $0 }
            .modifier(ControlRoomPinAction(number: slot + 1, isPinned: isPinned, action: onTogglePin))
            VStack(spacing: 10) {
                switch content {
                case .empty:
                    Text(isPinned ? ControlRoomText.paneKeptEmpty : ControlRoomText.paneEmpty)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    // One over the other in a narrow pane.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { buttons }
                        VStack(spacing: 8) { buttons }
                    }
                case .startInTmux:
                    Text(ControlRoomText.startInTmux)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button(ControlRoomText.newChatHere, action: onNewChat)
                case .continuing:
                    Text(ControlRoomText.paneContinuing)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .modifier(ControlRoomPaneFrame(border: .plain))
        .modifier(ControlRoomPaneDrop(isTargeted: $isDropTarget, accepts: accepts, onDrop: onDrop))
        .onChange(of: isFocusRequested, initial: true) { _, requested in
            if requested {
                onFocusRequest()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Self.label(slot: slot, isPinned: isPinned, content: content))
    }

    @ViewBuilder
    private var buttons: some View {
        Button(ControlRoomText.showAChat, action: onShow)
            .fixedSize()
        Button(ControlRoomText.newChatHere, action: onNewChat)
            .fixedSize()
    }
}

/// A chat at its plan limit in its pane's header (dialogs spec §5).
struct ControlRoomLimitMark {
    /// "main reached its 5-hour limit".
    let reason: String
    /// Opens the card; `nil` where the chat cannot be moved: the word alone.
    let onContinue: (() -> Void)?
}

/// A pane's header (2A, at 0's sizes): the slot's number on its repository's color, the repository in bold, "› title",
/// the account, then on the trailing side the state in its color, "limit" while the chat is at its plan limit, ⤢, ×, and
/// 0G's ⌄, which opens the picker as the names do. The space between yields first, then the title, which hides with its
/// "›" below its least width, then "limit", unless it stands for the state; the account and the state stay whole, and the
/// project is cut only when it alone does not fit (`ControlRoomPaneHeaderLayout`). Only where a small window leaves the
/// project no room at all does the account go, and then is the state cut.
struct ControlRoomPaneHeader: View {
    let look: ControlRoomPaneLook
    let isZoomed: Bool
    let isPinned: Bool
    let onPick: () -> Void
    let onZoom: () -> Void
    let onTogglePin: () -> Void
    /// Ends the pane's chat (pane close spec); `nil` draws no ×.
    var onClose: (() -> Void)?
    var closeHelp = ControlRoomText.paneCloseHelp
    var limit: ControlRoomLimitMark?

    static let horizontalPadding: CGFloat = 9
    static let zoomWidth: CGFloat = 14
    static let closeWidth: CGFloat = 14
    static let pinWidth: CGFloat = ControlRoomPinButton.width
    static let pickWidth: CGFloat = 14

    /// The pointer is over the header; tests begin with it there.
    @State var isHovering = false

    var body: some View {
        let pick = "Show another chat in pane \(look.number)"
        let showsPin = ControlRoomPinButton.isInLayout(isPinned: isPinned, isHovering: isHovering)
        ControlRoomPaneHeaderLayout(hiddenPin: showsPin ? 0 : Self.pinWidth) {
            ControlRoomSlotSquare(number: look.number, color: look.project.isEmpty ? .gray : RepositoryColor.color(for: look.project))
                .layoutValue(key: ControlRoomHeaderPartKey.self, value: .leading)
            Text(verbatim: look.project)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .onTapGesture(perform: onPick)
                .help(pick)
                .layoutValue(key: ControlRoomHeaderPartKey.self, value: .project)
            Text(verbatim: look.title.isEmpty ? "" : "› \(look.title)")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                // Offered no room, it draws nothing.
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .clipped()
                .onTapGesture(perform: onPick)
                .help(pick)
                .layoutValue(key: ControlRoomHeaderPartKey.self, value: .title)
            if let mac = look.mac {
                ControlRoomPaneMac(name: mac, fullName: look.macFullName ?? mac, isOffline: look.isOffline)
                    // Offered no room, it draws nothing.
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .clipped()
                    .layoutValue(key: ControlRoomHeaderPartKey.self, value: .mac)
            }
            Text(verbatim: look.account)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                // Offered no room, it draws nothing.
                .frame(minWidth: 0, maxWidth: .infinity)
                .clipped()
                .layoutValue(key: ControlRoomHeaderPartKey.self, value: .account)
            // The mark says it, and once: it is the state of a chat that stopped at its limit, and stays as that does.
            let isState = look.isAtLimit && limit != nil
            Text(verbatim: isState ? "" : look.state)
                .font(.system(size: 10.5))
                .foregroundStyle(look.stateTint.textStyle)
                .lineLimit(1)
                // Offered no room, it draws nothing.
                .frame(minWidth: 0, maxWidth: .infinity)
                .clipped()
                .layoutValue(key: ControlRoomHeaderPartKey.self, value: .state)
            if let limit {
                limitMark(limit)
                    // Offered no room, it draws nothing and takes no click.
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .clipped()
                    .contentShape(Rectangle())
                    .layoutValue(key: ControlRoomHeaderPartKey.self, value: isState ? .mark : .yielding)
            }
            if showsPin {
                ControlRoomPinButton(number: look.number, isPinned: isPinned, action: onTogglePin)
                    .layoutValue(key: ControlRoomHeaderPartKey.self, value: .trailing)
            }
            Button(action: onZoom) {
                Label(
                    isZoomed ? ControlRoomText.unzoom : ControlRoomText.zoom,
                    systemImage: isZoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
                )
                .labelStyle(.iconOnly)
                .font(.system(size: 10.5, weight: .medium))
                .frame(width: Self.zoomWidth)
                .contentShape(Rectangle())
            }
            .buttonStyle(ControlRoomHeaderButtonStyle())
            .focusable(false)
            .help(isZoomed ? "Show all panes (⌥Z)" : "Zoom (⌥Z)")
            .layoutValue(key: ControlRoomHeaderPartKey.self, value: .trailing)
            if let onClose {
                // After ⤢, at its size and color; ending a chat asks first unless it is idle with an empty box.
                Button(action: onClose) {
                    Label(closeHelp, systemImage: "xmark")
                        .labelStyle(.iconOnly)
                        .font(.system(size: 10.5, weight: .medium))
                        .frame(width: Self.closeWidth)
                        .contentShape(Rectangle())
                }
                // Drawn by SwiftUI, not an AppKit button: a click leaves the keyboard where it is, so the close card gives
                // it back to the pane that had it.
                .buttonStyle(ControlRoomHeaderButtonStyle(isDestructive: true))
                .focusable(false)
                .help(closeHelp)
                .accessibilityLabel(closeHelp)
                .layoutValue(key: ControlRoomHeaderPartKey.self, value: .trailing)
            }
            if !look.project.isEmpty {
                // 0G's ⌄, at the header's trailing end, drawn as the buttons before it (the user, 2026-12-22).
                Button(action: onPick) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10.5, weight: .medium))
                        .frame(width: Self.pickWidth)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ControlRoomHeaderButtonStyle())
                .focusable(false)
                .help(pick)
                .accessibilityLabel(pick)
                .layoutValue(key: ControlRoomHeaderPartKey.self, value: .trailing)
            }
        }
        .modifier(ControlRoomPaneHeaderBar())
        .onHover { isHovering = $0 }
        .modifier(ControlRoomPinAction(number: look.number, isPinned: isPinned, action: onTogglePin))
    }

    @ViewBuilder
    private func limitMark(_ limit: ControlRoomLimitMark) -> some View {
        let word = Text(verbatim: ControlRoomText.limitMark).font(.system(size: 10.5)).lineLimit(1).fixedSize()
        let orange = Color(nsColor: ControlRoomTextColor.orange)
        if let onContinue = limit.onContinue {
            Button(action: onContinue) {
                word
                    .padding(.horizontal, 4)
                    .frame(height: ControlRoomPaneMetrics.headerContent)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ControlRoomHeaderButtonStyle(isWord: true, base: orange))
            .focusable(false)
            .help(ControlRoomText.limitContinue)
            .accessibilityLabel("\(limit.reason), \(ControlRoomText.limitContinue)")
        } else {
            word
                .foregroundStyle(orange)
                .help(limit.reason)
                .accessibilityLabel(limit.reason)
        }
    }
}

/// A pane's pin (part 2b spec §3, artboard 0I): filled and primary while pinned, always there; an outline in
/// secondary while automatic, and then only while the pointer is over the pane's header. Hidden, it is not in the
/// header's layout at all (no focus, no hit, no room but the one `limit` keeps for it); VoiceOver pins through the
/// header's action instead.
struct ControlRoomPinButton: View {
    static let width: CGFloat = 14

    let number: Int
    let isPinned: Bool
    let action: () -> Void

    /// Whether the pin is part of the header: a pinned pane's always, an automatic one's over the header only.
    static func isInLayout(isPinned: Bool, isHovering: Bool) -> Bool {
        isPinned || isHovering
    }

    /// The VoiceOver action that pins an automatic pane (its pin is not in the header until hovered): its name, and
    /// none for a pinned pane, whose visible button unpins.
    static func voiceOverActionName(isPinned: Bool, number: Int) -> String? {
        isPinned ? nil : ControlRoomText.pinLabel(isPinned: false, number: number)
    }

    static func symbol(isPinned: Bool) -> String {
        isPinned ? "pin.fill" : "pin"
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: Self.symbol(isPinned: isPinned))
                .font(.system(size: 10.5, weight: .medium))
                .frame(width: Self.width)
                .contentShape(Rectangle())
        }
        .buttonStyle(ControlRoomHeaderButtonStyle(base: isPinned ? .primary : .secondary))
        .focusable(false)
        .help(ControlRoomText.pinHelp(isPinned: isPinned))
        .accessibilityLabel(ControlRoomText.pinLabel(isPinned: isPinned, number: number))
    }
}

/// Adds `ControlRoomPinButton.voiceOverActionName`'s action to an automatic pane's header only.
private struct ControlRoomPinAction: ViewModifier {
    let number: Int
    let isPinned: Bool
    let action: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if let name = ControlRoomPinButton.voiceOverActionName(isPinned: isPinned, number: number) {
            content.accessibilityAction(named: name, action)
        } else {
            content
        }
    }
}

/// Where a header's part goes (`ControlRoomPaneHeaderLayout`).
nonisolated enum ControlRoomHeaderPart: Sendable {
    /// From the leading edge, never cut.
    case leading
    /// The other Mac's name, after the title: cut before it.
    case mac
    /// After them: whole, or gone once there is no room left for the project, or for the whole of the Mac's name.
    case account
    /// The repository: cut last.
    case project
    /// "› title": cut first, hidden below `ControlRoomPaneHeaderLayout.minimumTitle`.
    case title
    /// On the trailing edge, never cut.
    case trailing
    /// The same, but cut where the other parts alone leave it too little room.
    case state
    /// The same, with room for the pin that comes (`ControlRoomPaneHeaderLayout.hiddenPin`).
    case mark
    /// A mark hidden once the project would get less than a title may
    /// (`ControlRoomPaneHeaderLayout.showsYielding`).
    case yielding
}

private nonisolated struct ControlRoomHeaderPartKey: LayoutValueKey {
    static let defaultValue = ControlRoomHeaderPart.leading
}

/// How wide a header's project and "› title" are drawn; a title of 0 is hidden.
nonisolated struct ControlRoomHeaderWidths: Equatable, Sendable {
    let project: CGFloat
    let title: CGFloat
}

/// Lays out a pane's header (artboards 0, 2A: names `nowrap`, only the title shrinks): the leading parts in order from
/// the leading edge, the trailing ones from the trailing edge, `spacing` apart, the space left between them.
struct ControlRoomPaneHeaderLayout: Layout {
    var spacing: CGFloat = 7
    /// The width of a pin that comes once the pointer is over the header: a mark keeps its room, so that it neither goes nor
    /// moves from under the pointer.
    var hiddenPin: CGFloat = 0
    /// A title narrower than this is not shown: "› W…" says nothing.
    static let minimumTitle: CGFloat = 40
    /// A state cut to less than this is not shown.
    static let minimumState: CGFloat = 24

    /// `fixed`: every part but the project and the title, with the spacing between them and the project. The space
    /// between the sides goes first, then the title, then, only when it alone does not fit, the project.
    static func widths(available: CGFloat, fixed: CGFloat, project: CGFloat, title: CGFloat, spacing: CGFloat) -> ControlRoomHeaderWidths {
        let room = max(0, available - fixed)
        guard project < room else { return ControlRoomHeaderWidths(project: room, title: 0) }
        let left = room - project - spacing
        guard title > 0, left >= minimumTitle else { return ControlRoomHeaderWidths(project: project, title: 0) }
        return ControlRoomHeaderWidths(project: project, title: min(title, left))
    }

    /// The least a Mac's name is cut to.
    static let minimumMac: CGFloat = 56

    /// How wide the Mac's name is drawn, `fixed` without it: as the title leaves it, down to its least width, then as the
    /// project does (`showsYielding`), or 0.
    static func mac(_ mac: CGFloat, available: CGFloat, fixed: CGFloat, project: CGFloat, title: CGFloat, spacing: CGFloat) -> CGFloat {
        let left = available - fixed - project - spacing - (title > 0 ? title + spacing : 0)
        let width = min(mac, max(minimumMac, left))
        return showsYielding(available: available, fixed: fixed, yielding: width + spacing, project: project) ? width : 0
    }

    /// Whether the yielding part, `yielding` wide with its spacing, shows: beside it the project keeps what a title needs,
    /// or its own width when that is less.
    static func showsYielding(available: CGFloat, fixed: CGFloat, yielding: CGFloat, project: CGFloat) -> Bool {
        available - fixed - yielding >= min(project, minimumTitle)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let shown = sizes.filter { $0.width > 0.5 }
        let ideal = shown.map(\.width).reduce(0, +) + spacing * CGFloat(max(0, shown.count - 1))
        return CGSize(width: proposal.width ?? ideal, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let parts = subviews.map { $0[ControlRoomHeaderPartKey.self] }
        func ideal(_ part: ControlRoomHeaderPart) -> CGFloat {
            parts.firstIndex(of: part).map { sizes[$0].width } ?? 0
        }
        let others = subviews.indices.filter { [.leading, .account, .trailing, .state].contains(parts[$0]) && sizes[$0].width > 0.5 }
        let count = others.count + (ideal(.project) > 0.5 ? 1 : 0)
        var fixed = others.map { sizes[$0].width }.reduce(0, +) + spacing * CGFloat(max(0, count - 1))
        let marks: Set<ControlRoomHeaderPart> = [.mark, .yielding]
        var mark = max(ideal(.mark), ideal(.yielding))
        let pinRoom = hiddenPin > 0 ? hiddenPin + spacing : 0
        if mark > 0.5 {
            let taken = mark + spacing + pinRoom
            if parts.contains(.mark)
                || Self.showsYielding(available: bounds.width, fixed: fixed, yielding: taken, project: ideal(.project)) {
                fixed += taken
            } else {
                mark = 0
            }
        }
        var account = ideal(.account)
        var mac = ideal(.mac)
        if mac > 0.5 {
            func fitted() -> CGFloat {
                Self.mac(mac, available: bounds.width, fixed: fixed, project: ideal(.project), title: ideal(.title), spacing: spacing)
            }
            let whole = fixed + mac + spacing + ideal(.project)
            if account > 0.5, fitted() < mac || whole > bounds.width {
                fixed -= account + spacing
                account = 0
            }
            mac = fitted()
            if mac > 0.5 { fixed += mac + spacing }
        }
        if account > 0.5, fixed >= bounds.width {
            fixed -= account + spacing
            account = 0
        }
        // Without the project, which has gone by then, there is one gap less.
        let state = ideal(.state)
        let stateRoom = state - max(0, fixed - spacing - bounds.width)
        let fit = Self.widths(available: bounds.width, fixed: fixed, project: ideal(.project), title: ideal(.title), spacing: spacing)
        var widths = sizes.map(\.width)
        for index in subviews.indices {
            switch parts[index] {
            case .project: widths[index] = fit.project
            case .title: widths[index] = fit.title
            case .mac: widths[index] = mac
            case .account: widths[index] = account
            case .state: widths[index] = stateRoom < min(state, Self.minimumState) ? 0 : stateRoom
            case .mark, .yielding: widths[index] = mark
            case .leading, .trailing: break
            }
        }
        var leading = bounds.minX
        let trailingParts = marks.union([.trailing, .state])
        for index in subviews.indices where !trailingParts.contains(parts[index]) {
            guard widths[index] > 0.5 else {
                subviews[index].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: .zero)
                continue
            }
            subviews[index].place(at: CGPoint(x: leading, y: bounds.midY), anchor: .leading,
                                  proposal: ProposedViewSize(width: widths[index], height: sizes[index].height))
            leading += widths[index] + spacing
        }
        var trailing = bounds.maxX
        for index in subviews.indices.reversed() where trailingParts.contains(parts[index]) {
            guard widths[index] > 0.5 else {
                subviews[index].place(at: CGPoint(x: trailing, y: bounds.midY), anchor: .trailing, proposal: .zero)
                continue
            }
            if marks.contains(parts[index]) { trailing -= pinRoom }
            subviews[index].place(at: CGPoint(x: trailing, y: bounds.midY), anchor: .trailing,
                                  proposal: ProposedViewSize(width: widths[index], height: sizes[index].height))
            trailing -= widths[index] + spacing
        }
    }
}

/// The header's bar: its padding, color and the line under it.
private struct ControlRoomPaneHeaderBar: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(minHeight: ControlRoomPaneMetrics.headerContent)
            .padding(.horizontal, ControlRoomPaneHeader.horizontalPadding)
            .padding(.vertical, ControlRoomPaneMetrics.headerVertical)
            .background(Color(nsColor: ControlRoomPaneMetrics.header))
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(height: 1)
            }
    }
}

/// The name of the Mac a pane's chat is on, in a frame (0P); of one that cannot be reached, gray.
private struct ControlRoomPaneMac: View {
    let name: String
    let fullName: String
    let isOffline: Bool

    var body: some View {
        Text(verbatim: name)
            .font(.system(size: 10))
            .foregroundStyle(isOffline ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color(nsColor: ControlRoomPickerMetrics.title)))
            .lineLimit(1)
            .padding(.horizontal, 5)
            .frame(height: 16)
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.22))
            }
            .help(fullName)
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

/// A pane takes a list row dropped on it (spec §7): its text (`ControlRoomDragPayload`), which `onDrop` places, continues
/// or refuses. While a drag that `accepts` takes is over it the pane is tinted; other text (from another app, say) leaves it as it is.
struct ControlRoomPaneDrop: ViewModifier {
    @Binding var isTargeted: Bool
    let accepts: ([String]) -> Bool
    let onDrop: ([String]) -> Bool

    /// Whether a pane is tinted for the drag over it. A string the drag pasteboard gives is checked as the drop will be
    /// (text from another app is not tinted); a list row's drag (`ControlRoomSidebar.dragItem`, plain text) may promise
    /// its string only for the drop, so its type alone tints, and the drop still decides.
    static func tints(types: [NSPasteboard.PasteboardType], strings: [String], accepts: ([String]) -> Bool) -> Bool {
        if !strings.isEmpty {
            return accepts(strings)
        }
        return types.contains(.string)
    }

    /// The drag in progress, from the drag pasteboard.
    private static func dragged() -> (types: [NSPasteboard.PasteboardType], strings: [String]) {
        let board = NSPasteboard(name: .drag)
        return (board.types ?? [], board.pasteboardItems?.compactMap { $0.string(forType: .string) } ?? [])
    }

    func body(content: Content) -> some View {
        content
            .overlay {
                if isTargeted {
                    RoundedRectangle(cornerRadius: ControlRoomPaneMetrics.cornerRadius, style: .continuous)
                        .fill(Color.accentColor.opacity(0.12))
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: String.self) { items, _ in
                onDrop(items)
            } isTargeted: { targeted in
                let drag = Self.dragged()
                isTargeted = targeted && Self.tints(types: drag.types, strings: drag.strings, accepts: accepts)
            }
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
