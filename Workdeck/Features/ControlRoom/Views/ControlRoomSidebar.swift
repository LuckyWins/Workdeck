import AppKit
import SwiftUI

/// What the list has picked: Everyone or one chat.
nonisolated enum ControlRoomPick: Hashable, Sendable {
    case everyone
    case chat(String)
}

/// Live chats of one project on one Mac, in the list's order.
nonisolated struct ControlRoomGroup: Identifiable, Equatable, Sendable {
    /// `nil` for this Mac.
    var mac: MacID?
    let project: String
    var chats: [ControlRoomChat]

    var id: String { mac.map { "\($0.text)/\(project)" } ?? project }

    /// `live`, a Mac's, is ordered with each project's chats together (`ControlRoomChat.grouped`); this splits it by project.
    static func groups(_ live: [ControlRoomChat], on mac: MacID? = nil) -> [ControlRoomGroup] {
        var groups: [ControlRoomGroup] = []
        for chat in live {
            if groups.last?.project == chat.chat.project {
                groups[groups.count - 1].chats.append(chat)
            } else {
                groups.append(ControlRoomGroup(mac: mac, project: chat.chat.project, chats: [chat]))
            }
        }
        return groups
    }
}

/// The list's shapes (spec §12.7, the design's artboard 0).
nonisolated enum ControlRoomListMetrics {
    /// How far a picked row's gray reaches past its content, over the list's row insets, where the system draws a
    /// selection.
    static let highlightReach: CGFloat = 6
    /// A chat's stripe sits this far in from Everyone's highlight.
    static let chatIndent: CGFloat = 14
    /// The same from the content's edge, which is `highlightReach` in from the highlight's.
    static var chatRowIndent: CGFloat {
        chatIndent - highlightReach
    }
    static let stripeWidth: CGFloat = 2
    /// Between the stripe and the avatar.
    static let chatPadding: CGFloat = 7
    /// Over This Mac's heading, and over another Mac's.
    static let thisMacSpacing: CGFloat = 4
    static let otherMacSpacing: CGFloat = 12
    /// Over "Add a Mac", at least, and under it at the window's bottom: with less there the list would scroll by its own
    /// padding.
    static let macsSpacing: CGFloat = 14
    static let macsBottom: CGFloat = 14
    static let everyoneRadius: CGFloat = 11
    static let chatRadius: CGFloat = 9
}

/// The list (spec §4, §12.7): Everyone, the live chats under their repositories, once another Mac is added in a part for
/// each Mac (`ControlRoomListPart`), the chats that ended in the kept days, and last "Add a Mac"; rows move to their new
/// places with animation and the rings move with their chats' status (spec §12.8). As a rail it shows the tiles and avatars
/// only. The pick is drawn by the list itself, a neutral gray whatever the accent (spec §12.2): a `List` selection would draw
/// the accent, on which the rings, marks and the repositories' colors read badly. A chat on screen carries its pane's number; a chat in Workdeck's tmux, or one that
/// ended and can go on, drags onto a pane (terminals spec §7).
struct ControlRoomSidebar: View {
    @Bindable var controller: ControlRoomController
    @Binding var state: ControlRoomWindowState
    /// The terminal grid, for the panes' numbers; `nil` draws none.
    var grid: ControlRoomGridController?
    /// Shows the row of the rail's item under the pointer; `nil`: none does.
    var railRow: ControlRoomRailRowModel?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let picked = controller.picked
        let parts = controller.listParts
        let live = parts.flatMap(\.chats)
        let folded = parts.count > 1 ? self.folded : []
        // The rail has no room for it.
        let unseen = state.isRail ? nil : controller.unseenChats.flatMap { ControlRoomText.unseenChats($0.count) }
        ScrollViewReader { proxy in
            List {
                everyone(picked: picked)
                // With other Macs the headings say it, and a chat nobody knows runs all the same.
                if parts.count == 1, unseen == nil, let line = Self.emptyLine(live: live, isRail: state.isRail) {
                    Text(line)
                        .foregroundStyle(.secondary)
                }
                ForEach(parts) { part in
                    if parts.count > 1 {
                        heading(part)
                    }
                    let isFolded = folded.contains(part.id)
                    if parts.count > 1, !isFolded { note(part) }
                    if part.mac == nil, let unseen, !isFolded {
                        ControlRoomNoteRow(text: unseen)
                            .padding(.horizontal, -ControlRoomListMetrics.highlightReach)
                    }
                    ForEach(isFolded ? [] : part.groups) { group in
                        Section {
                            ForEach(group.chats) { chat in
                                row(chat, picked: picked)
                            }
                        } header: {
                            if !state.isRail {
                                ControlRoomRepositoryHeader(
                                    project: group.project, count: group.chats.count,
                                    // A chat starts on this Mac.
                                    onNew: part.mac == nil ? grid.map { grid in { grid.openNewChat(project: group.project) } } : nil
                                )
                            }
                        }
                    }
                }
                if !controller.ended.isEmpty {
                    if state.isRail {
                        if state.showsEnded {
                            // This Mac's, under another one's.
                            if parts.contains(where: { $0.mac != nil && !$0.groups.isEmpty }) {
                                ControlRoomRailEndedLine()
                            }
                            Section {
                                ForEach(controller.ended) { chat in
                                    row(chat, picked: picked)
                                }
                            }
                        }
                    } else {
                        Section(ControlRoomText.ended, isExpanded: $state.showsEnded) {
                            ForEach(controller.ended) { chat in
                                row(chat, picked: picked)
                            }
                        }
                    }
                }
                if let grid, grid.macs != nil, !state.isRail {
                    ControlRoomAddMacRow(grid: grid)
                        .padding(.horizontal, -ControlRoomListMetrics.highlightReach)
                }
            }
            .listStyle(.sidebar)
            // A chat that comes to need you, or sets to work, moves to its new place (spec §12.8).
            .animation(ControlRoomMotion(reduceMotion: reduceMotion).change, value: live.map(\.id))
            .onChange(of: controller.pickToReveal, initial: true) {
                guard let pick = controller.pickToReveal else { return }
                controller.pickToReveal = nil
                // Once the list has its rows: the window may only be opening.
                Task { await reveal(pick, proxy) }
            }
            // The list takes the keyboard as a selection would: ↑↓ move the pick, Return opens it.
            .focusable()
            .focusEffectDisabled()
            .onKeyPress(.upArrow) { move(by: -1, proxy) }
            .onKeyPress(.downArrow) { move(by: 1, proxy) }
            .onKeyPress(.return) {
                if case let .chat(id) = controller.picked, !controller.hasJustEnded(id),
                   let chat = (controller.listedLive + controller.ended).first(where: { $0.id == id }) {
                    opening(chat)?()
                }
                return .handled
            }
        }
    }

    /// The parts folded under their headings; the rail has no headings and folds nothing.
    private var folded: Set<String> { state.isRail ? [] : grid?.foldedMacs ?? [] }

    /// A Mac's heading; on the rail another Mac's name over its avatars, and nothing without them.
    @ViewBuilder
    private func heading(_ part: ControlRoomListPart) -> some View {
        let mac = part.mac.flatMap { id in controller.otherMacs?.macs.first { $0.id == id } }
        if !state.isRail {
            ControlRoomMacHeading(part: part, mac: mac, macs: grid?.macs, grid: grid, isFolded: folded.contains(part.id)) {
                // Without an animation of the list's: `ControlRoomFoldMotion` moves the rows.
                grid?.toggleFold(part.id)
            }
                .padding(.horizontal, -ControlRoomListMetrics.highlightReach)
                .id(HeadingID(mac: part.mac))
        } else if let mac, !part.groups.isEmpty {
            ControlRoomRailMacName(name: mac.name, fullName: mac.fullName)
                .id(HeadingID(mac: part.mac))
        }
    }

    /// Why another Mac shows no chats; the rail has no room for it.
    @ViewBuilder
    private func note(_ part: ControlRoomListPart) -> some View {
        if !state.isRail, let mac = part.mac, let note = ControlRoomMacNote.of(controller.otherMacs?.macs.first { $0.id == mac }?.state) {
            ControlRoomNoteRow(text: note.text, button: ControlRoomText.macHowTo) { grid?.openMacHelp(mac, note) }
                .padding(.horizontal, -ControlRoomListMetrics.highlightReach)
        }
    }

    /// The line in place of the live chats when none runs; the rail has no room for it.
    static func emptyLine(live: [ControlRoomChat], isRail: Bool) -> String? {
        live.isEmpty && !isRail ? ControlRoomText.noAgents : nil
    }

    /// The pane a row shows in (0): a live chat whose tmux session is in a slot the layout shows, and is the chat that
    /// session runs now (`tmuxChats`), so a session with two chats (Codex's app-server) badges one row.
    static func slot(of chat: ControlRoomChat, in paneNumbers: [String: Int], tmuxChats: [String: ControlRoomTmuxChat]) -> Int? {
        paneSession(of: chat, tmuxChats: tmuxChats).flatMap { paneNumbers[$0] }
    }

    /// The session a pane shows a live chat by; `nil` for one that has none, or whose session runs another chat now.
    private static func paneSession(of chat: ControlRoomChat, tmuxChats: [String: ControlRoomTmuxChat]) -> String? {
        guard chat.status != nil, let session = chat.tmuxSession, tmuxChats[session]?.chat.sessionID == chat.chat.sessionID else { return nil }
        return session
    }

    /// What dragging a row carries (terminals spec §7): a live chat in Workdeck's tmux its tmux session's name, one that
    /// ended and `continues` (`ControlRoomGridController.canContinueEnded`) its ID, never a title or project; any other chat
    /// nothing.
    static func dragPayload(for chat: ControlRoomChat, continues: Bool = false) -> String? {
        if chat.status != nil { return chat.tmuxSession.map { ControlRoomDragPayload.session($0).text } }
        return continues ? ControlRoomDragPayload.ended(chat.id).text : nil
    }

    /// The drag's item for a row: its payload as plain text, or an empty item that no pane takes.
    static func dragItem(for chat: ControlRoomChat, continues: Bool = false) -> NSItemProvider {
        dragPayload(for: chat, continues: continues).map { NSItemProvider(object: $0 as NSString) } ?? NSItemProvider()
    }

    /// The list's pick is the feed's filter: Everyone for none.
    static func pick(for filter: FeedFilter) -> ControlRoomPick {
        filter.chat.map(ControlRoomPick.chat) ?? .everyone
    }

    /// The rows ↑↓ walk, in the list's order: Everyone, each Mac's live chats, those of the parts in `folded` left out, then
    /// Ended when it shows. A part alone has no heading, so it is never folded.
    static func picks(parts: [ControlRoomListPart], ended: [ControlRoomChat], showsEnded: Bool, folded: Set<String> = []) -> [ControlRoomPick] {
        let chats = parts.filter { parts.count == 1 || !folded.contains($0.id) }.flatMap(\.chats) + (showsEnded ? ended : [])
        return [.everyone] + chats.map { .chat($0.id) }
    }

    /// The pick `offset` rows from `pick`, held at both ends; a pick the list no longer shows steps from the top, one folded
    /// away to the next row of `all` that shows.
    static func step(from pick: ControlRoomPick, by offset: Int, in picks: [ControlRoomPick], of all: [ControlRoomPick] = []) -> ControlRoomPick {
        guard !picks.isEmpty else { return pick }
        if !picks.contains(pick), let place = all.firstIndex(of: pick) {
            let way = offset > 0 ? Array(all[place...]) : all[...place].reversed()
            return way.first(where: picks.contains) ?? pick
        }
        let index = picks.firstIndex(of: pick) ?? 0
        return picks[min(max(index + offset, 0), picks.count - 1)]
    }

    private func move(by offset: Int, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        let picks = Self.picks(parts: controller.listParts, ended: controller.ended, showsEnded: state.showsEnded, folded: folded)
        let all = Self.picks(parts: controller.listParts, ended: controller.ended, showsEnded: state.showsEnded)
        let next = Self.step(from: controller.picked, by: offset, in: picks, of: all)
        controller.pick(next)
        Task { await reveal(next, proxy) }
        return .handled
    }

    /// Brings the row into sight, and before it, over the first chat of a Mac, the heading that names it.
    private func reveal(_ pick: ControlRoomPick, _ proxy: ScrollViewProxy) async {
        if case let .chat(id) = pick, let part = controller.listParts.first(where: { $0.chats.first?.id == id }) {
            proxy.scrollTo(HeadingID(mac: part.mac))
            // Of two in one turn the list follows the last alone.
            await Task.yield()
        }
        proxy.scrollTo(pick)
    }

    /// What a Mac's heading is scrolled to by; there is none without other Macs.
    private struct HeadingID: Hashable { let mac: MacID? }

    /// What Return, a double click and the menu do with a chat: one that ended goes on, but Codex's do not, and another Mac's
    /// goes into the grid, which only one in Workdeck's tmux there can.
    private func opening(_ chat: ControlRoomChat) -> (() -> Void)? {
        if chat.macName != nil {
            guard let grid, controller.canOpenThere(chat) else { return nil }
            return { grid.openOtherMacsChat(chat.id) }
        }
        if chat.status != nil { return { controller.open(chat.id) } }
        guard let grid, chat.chat.agent == .claudeCode else { return nil }
        return { grid.continueEnded(chat) }
    }

    /// `onCard`: the open list's, for the collapsed list's row under the pointer.
    func everyone(picked: ControlRoomPick, onCard: Bool = false) -> some View {
        let isRail = state.isRail && !onCard
        let waiting = controller.live.filter { $0.status == .waiting }.count
        return ControlRoomEveryoneRow(line: isRail ? nil : controller.everyoneLine, waiting: waiting, isRail: isRail)
            .modifier(ControlRoomPickedRow(
                pick: .everyone, picked: picked, highlight: onCard ? .card : .rounded, combinesChildren: false, onPick: { controller.pick(.everyone) }, onOpen: nil,
                clickInsets: onCard ? ControlRoomRowCard.insets(leading: ControlRoomListMetrics.highlightReach) : ControlRoomPickedRow.listInsets
            ))
            .background { railItem(.everyone, isRail: isRail) }
    }

    /// What a chat's row says now.
    static func text(of chat: ControlRoomChat, in controller: ControlRoomController) -> ControlRoomRowText {
        ControlRoomRowText(
            chat, waitingLine: controller.waitingLine(for: chat.id),
            limitLine: controller.limit(of: chat.id).map { ControlRoomText.limitLine($0, now: controller.now()) },
            preview: chat.preview.flatMap(controller.words(for:)).map { ControlRoomText.previewLine($0.text) },
            hasTmux: chat.macName == nil || controller.hasTmux
        )
    }

    /// What tells of the pointer over an item of the rail.
    @ViewBuilder
    private func railItem(_ pick: ControlRoomPick, isRail: Bool) -> some View {
        if isRail, let railRow {
            ControlRoomRailItem(pick: pick, model: railRow)
        }
    }

    /// `onCard` as for `everyone`.
    func row(_ chat: ControlRoomChat, picked: ControlRoomPick, onCard: Bool = false) -> some View {
        let isRail = state.isRail && !onCard
        let text = Self.text(of: chat, in: controller)
        let open = opening(chat)
        let isLive = chat.status != nil
        let rowPick = ControlRoomPick.chat(chat.id)
        let highlight = ControlRoomPickedRow.Highlight.chat(indent: isRail ? 0 : ControlRoomListMetrics.chatRowIndent)
        let slot = grid.flatMap { Self.slot(of: chat, in: $0.paneNumbers, tmuxChats: controller.tmuxChats) }
        return ControlRoomChatRow(chat: chat, text: text, isRail: isRail, now: controller.now, onOpen: isLive ? open : nil, slot: slot)
            .modifier(ControlRoomPickedRow(
                pick: rowPick, picked: picked, highlight: onCard ? .card : highlight, combinesChildren: !isRail,
                onPick: {
                    controller.pick(rowPick)
                    if let session = Self.paneSession(of: chat, tmuxChats: controller.tmuxChats) { grid?.clicked(session) }
                },
                onOpen: open,
                openTitle: isLive ? ControlRoomText.open : ControlRoomText.continueEnded,
                // On every chat's row, so a row keeps its identity when its chat enters Workdeck's tmux.
                drag: ControlRoomRowDrag(
                    item: {
                        railRow?.dragBegan()
                        return Self.dragItem(for: chat, continues: grid?.canContinueEnded(chat) ?? false)
                    },
                    row: ControlRoomChatRow(chat: chat, text: text, isRail: isRail, now: controller.now, onOpen: nil, slot: slot)
                ),
                clickInsets: onCard ? ControlRoomRowCard.insets() : ControlRoomPickedRow.listInsets
            ))
            .background { railItem(rowPick, isRail: isRail) }
    }
}

/// A row the list picks itself (spec §12.2): the gray highlight and VoiceOver's selected state when picked, a click
/// anywhere on the row picks, and a double-click and the context menu bring a live chat's terminal forward or continue one
/// that ended.
struct ControlRoomPickedRow: ViewModifier {
    /// The gray's shape (spec §12.7).
    enum Highlight: Equatable {
        /// Everyone and the rail's Everyone: rounded, past the content on both sides.
        case rounded
        /// A chat, `indent` in from the list's content: from its stripe, square on that side, to past the content on
        /// the trailing side, rounded there.
        case chat(indent: CGFloat)
        /// None: the row lies on a card, which has that gray whatever is picked.
        case card

        var indent: CGFloat {
            switch self {
            case .rounded, .card: 0
            case let .chat(indent): indent
            }
        }
    }

    let pick: ControlRoomPick
    let picked: ControlRoomPick
    var highlight: Highlight = .rounded
    /// A chat row's parts are one element for VoiceOver, which carries the selected state and the actions; Everyone
    /// and a rail row's avatar are one already.
    let combinesChildren: Bool
    let onPick: () -> Void
    /// `nil` for Everyone and an ended Codex chat.
    let onOpen: (() -> Void)?
    /// What the menu and VoiceOver call it.
    var openTitle = ControlRoomText.open
    /// `nil` for Everyone, which cannot be dragged.
    var drag: ControlRoomRowDrag?
    /// How far a click on the row reaches past its content.
    var clickInsets = listInsets

    /// How far a click on the row reaches past its content, over the list's insets: AppKit sends a click outside the
    /// row's cell to the list, so reaching further does no harm.
    static let clickReach: CGFloat = 24
    static let listInsets = EdgeInsets(top: clickReach, leading: clickReach, bottom: clickReach, trailing: clickReach)

    /// The one decision the highlight and VoiceOver's selected state share.
    var isPicked: Bool {
        pick == picked
    }

    var traits: AccessibilityTraits {
        isPicked ? .isSelected : []
    }

    /// VoiceOver's actions beside the default one, which picks: Open on a live chat, Continue on one that ended.
    var namedActions: [(name: String, perform: () -> Void)] {
        onOpen.map { [(openTitle, $0)] } ?? []
    }

    func body(content: Content) -> some View {
        element(content)
            .background {
                if isPicked {
                    ControlRoomPickedHighlight(highlight: highlight)
                }
            }
            .padding(.leading, highlight.indent)
            // The click area covers the row's insets; the layout stays the content's own.
            .padding(clickInsets)
            .contentShape(Rectangle())
            // Inside the click's gesture: outside it the drag waited half a second to see whether the press was a click,
            // and a quicker move dragged nothing (the user, 2026-12-23).
            .modifier(ControlRoomRowDragging(drag: drag, inset: EdgeInsets(
                top: clickInsets.top, leading: clickInsets.leading + highlight.indent, bottom: clickInsets.bottom, trailing: clickInsets.trailing
            )))
            // One gesture, so a click picks at once instead of waiting to see whether a second click follows. Not
            // simultaneous with the row's own controls: a click on the hover Open button is the button's alone.
            .gesture(TapGesture().onEnded(onPick).simultaneously(with: TapGesture(count: 2).onEnded { onOpen?() }))
            .contextMenu {
                if let onOpen {
                    Button(openTitle, action: onOpen)
                }
            }
            .padding(EdgeInsets(top: -clickInsets.top, leading: -clickInsets.leading, bottom: -clickInsets.bottom, trailing: -clickInsets.trailing))
            .accessibilityAddTraits(traits)
            .accessibilityAction { onPick() }
            .accessibilityActions {
                ForEach(namedActions.indices, id: \.self) { index in
                    Button(namedActions[index].name, action: namedActions[index].perform)
                }
            }
            // What ↑↓ scroll to.
            .id(pick)
    }

    @ViewBuilder
    private func element(_ content: Content) -> some View {
        if combinesChildren {
            content.accessibilityElement(children: .combine)
        } else {
            content
        }
    }
}

/// What dragging a row carries, and the row to draw under the pointer.
struct ControlRoomRowDrag {
    let item: () -> NSItemProvider
    let row: ControlRoomChatRow
}

/// Lets a row be dragged; `inset` is how far the draggable area reaches past the row itself.
private struct ControlRoomRowDragging: ViewModifier {
    let drag: ControlRoomRowDrag?
    let inset: EdgeInsets

    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        if let drag {
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .onDrag(drag.item) {
                    ControlRoomDraggedRow(row: drag.row, width: max(0, width - inset.leading - inset.trailing))
                }
        } else {
            content
        }
    }
}

/// A row under the pointer while it is dragged: as in the list, still, on a card of its own, since the bare row was hard
/// to read over the panes (the user, 2026-12-23).
struct ControlRoomDraggedRow: View {
    let row: ControlRoomChatRow
    /// The row's in the list.
    let width: CGFloat

    static let trailingPadding = ControlRoomRowCard.trailingPadding

    var body: some View {
        row
            .modifier(ControlRoomRowCard(width: width + Self.trailingPadding))
            // The system draws the card once, without what Core Animation moves.
            .environment(\.controlRoomFrame, .now)
    }
}

/// The card of a row that lies over the panes.
struct ControlRoomRowCard: ViewModifier {
    /// The card's own.
    let width: CGFloat
    var leading: CGFloat = 0
    /// 0 at a chat's stripe.
    var leadingRadius: CGFloat = 0

    /// Between the row's end and the card's.
    static let trailingPadding: CGFloat = 8

    /// What the card adds around its row.
    static func insets(leading: CGFloat = 0) -> EdgeInsets {
        EdgeInsets(top: 0, leading: leading, bottom: 0, trailing: trailingPadding)
    }

    /// The picked row's shape: square at the stripe, rounded at the end.
    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: leadingRadius, bottomLeadingRadius: leadingRadius,
            bottomTrailingRadius: ControlRoomListMetrics.chatRadius, topTrailingRadius: ControlRoomListMetrics.chatRadius, style: .continuous
        )
    }

    func body(content: Content) -> some View {
        content
            .padding(Self.insets(leading: leading))
            .frame(width: width)
            // The picked row's gray, so the card stands out from a dark pane too; under it nothing shows through.
            .background(.quaternary, in: shape)
            .background(Color(nsColor: .windowBackgroundColor), in: shape)
            .overlay { shape.strokeBorder(Color(nsColor: .separatorColor)).allowsHitTesting(false) }
    }
}

/// The picked row's background: a translucent system gray, the same with every accent, reaching over the list's
/// insets as a selection does.
private struct ControlRoomPickedHighlight: View {
    let highlight: ControlRoomPickedRow.Highlight

    var body: some View {
        switch highlight {
        case .rounded:
            RoundedRectangle(cornerRadius: ControlRoomListMetrics.everyoneRadius, style: .continuous)
                .fill(.quaternary)
                .padding(.horizontal, -ControlRoomListMetrics.highlightReach)
        case .chat:
            UnevenRoundedRectangle(
                bottomTrailingRadius: ControlRoomListMetrics.chatRadius, topTrailingRadius: ControlRoomListMetrics.chatRadius, style: .continuous
            )
            .fill(.quaternary)
            .padding(.trailing, -ControlRoomListMetrics.highlightReach)
        case .card:
            EmptyView()
        }
    }
}

/// Everyone (spec §12.7): the blue `#` tile, the name, under it what the newest waiting chat asks (else the newest
/// words), and the number of chats waiting as a red badge. The rail shows the tile with the badge on its corner.
struct ControlRoomEveryoneRow: View {
    /// `ControlRoomController.everyoneLine`; `nil` for none.
    let line: String?
    let waiting: Int
    let isRail: Bool

    static let tileSize: CGFloat = 30

    /// What VoiceOver reads: "Everyone, api-server: May I run npm run migrate?, 2 waiting".
    static func spoken(line: String?, waiting: Int) -> String {
        [ControlRoomText.everyone, line, waiting > 0 ? "\(waiting) waiting" : nil].compactMap(\.self).joined(separator: ", ")
    }

    var body: some View {
        Group {
            if isRail {
                ControlRoomTile(kind: .everyone, size: Self.tileSize)
                    .overlay(alignment: .topTrailing) {
                        if waiting > 0 {
                            // On the tile's corner, as the design's rail draws it.
                            ControlRoomCountBadge(count: waiting)
                                .offset(x: 7, y: -5)
                        }
                    }
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity)
                    .help(ControlRoomText.everyone)
            } else {
                HStack(spacing: 10) {
                    ControlRoomTile(kind: .everyone, size: Self.tileSize)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(ControlRoomText.everyone)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if let line {
                            Text(verbatim: line)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    if waiting > 0 {
                        ControlRoomCountBadge(count: waiting)
                    }
                }
                .padding(.vertical, 5)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spoken(line: line, waiting: waiting))
    }
}

/// A count on red, white and bold: the chats waiting.
struct ControlRoomCountBadge: View {
    let count: Int

    var body: some View {
        Text(verbatim: "\(count)")
            .font(.system(size: 10, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(.red))
            .accessibilityHidden(true)
    }
}

/// A repository over its chats (spec §12.7): its tile in its color with its initial, the name in bold, the number of
/// its chats; under the pointer a `+` before it, which opens the New chat card on the repository (dialogs spec §4).
struct ControlRoomRepositoryHeader: View {
    let project: String
    let count: Int
    var onNew: (() -> Void)?

    static let tileSize: CGFloat = 18
    /// How much further a section header reaches than a row's content, on the trailing side.
    static let trailingInset: CGFloat = 12

    /// Given only by tests: the pointer never comes over a view offscreen.
    @State var isHovering = false

    /// What VoiceOver reads: "api-server, 2 chats".
    static func spoken(project: String, count: Int) -> String {
        "\(project), \(count == 1 ? "1 chat" : "\(count) chats")"
    }

    var body: some View {
        HStack(spacing: 8) {
            ControlRoomTile(kind: .repository(project), size: Self.tileSize)
            Text(verbatim: project)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if let onNew {
                // Always in its place, so nothing moves as it shows; clear, it still takes the click of a pointer that came
                // over it without a move.
                Button(action: onNew) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ControlRoomHeaderButtonStyle(base: isHovering ? .secondary : .clear))
                .focusable(false)
                .help(ControlRoomText.newChat(in: project))
            }
            Text(verbatim: "\(count)")
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        // A section header reaches further than a row: the count ends where the rows' times do.
        .padding(.trailing, Self.trailingInset)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spoken(project: project, count: count))
        .accessibilityAddTraits(.isHeader)
        .accessibilityActions {
            if let onNew {
                Button(ControlRoomText.newChat(in: project), action: onNew)
            }
        }
    }
}

/// One chat in the list (spec §12.7): the stripe in its repository's color, the avatar with its status ring, the
/// title (bold while it waits, gray while idle) over what it asks in orange or its last words in gray, and the time
/// since its last activity; on the avatar of another Mac's chat a small Mac; Open on hover while it
/// runs; at the end its pane's number while on screen, in the room every row keeps for it (0, terminals spec §7).
/// Ended, it is dimmed; off screen, it is not. The account is in the help tag only.
struct ControlRoomChatRow: View {
    let chat: ControlRoomChat
    let text: ControlRoomRowText
    let isRail: Bool
    /// What the time counts from: the controller's clock.
    let now: () -> Date
    /// `nil` for an ended chat.
    let onOpen: (() -> Void)?
    /// The pane it shows in, counted from 0; the rail leaves it out.
    var slot: Int?

    static let avatarSize: CGFloat = 24

    @State private var isHovered = false

    var body: some View {
        let isEnded = chat.status == nil
        if isRail {
            avatar
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .leading) { stripe }
                .opacity(isEnded ? 0.55 : 1)
                .help(Self.railHelp(text))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Self.railLabel(text, agent: chat.chat.agent, state: chat.state))
        } else {
            HStack(spacing: 8) {
                avatar
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(verbatim: text.title)
                            .font(.system(size: 12.5, weight: text.isWaiting ? .bold : .regular))
                            .foregroundStyle(text.isQuiet ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                            .lineLimit(1)
                        if chat.inTmux {
                            Image(systemName: "terminal")
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                                .help(ControlRoomText.inTmux)
                                .accessibilityLabel(ControlRoomText.inTmux)
                        }
                        Spacer(minLength: 4)
                        ControlRoomRelativeTime(date: chat.lastActivity, now: now)
                    }
                    Text(verbatim: text.line)
                        .font(.system(size: 10.5))
                        .foregroundStyle(text.isOrange ? ControlRoomTint.orange.textStyle : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                }
                if isHovered, let onOpen {
                    Button {
                        if Self.isFirstClick(NSApp.currentEvent) {
                            onOpen()
                        }
                    } label: {
                        Label(ControlRoomText.open, systemImage: "arrow.up.forward.app")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Bring its terminal forward")
                    // The row's own Open action stands for it.
                    .accessibilityHidden(true)
                }
                ControlRoomSlotRoom(slot: slot, color: RepositoryColor.color(for: chat.chat.project))
            }
            .padding(.vertical, 5)
            .padding(.leading, ControlRoomListMetrics.stripeWidth + ControlRoomListMetrics.chatPadding)
            .overlay(alignment: .leading) { stripe }
            .opacity(isEnded ? 0.55 : 1)
            .help(text.help)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
        }
    }

    /// With a small Mac on its corner while its chat is on another one.
    @ViewBuilder
    private var avatar: some View {
        let avatar = ControlRoomAvatar(agent: chat.chat.agent, state: chat.state, size: Self.avatarSize)
        if let mac = chat.macName {
            avatar.modifier(ControlRoomMacMark(name: mac, fullName: chat.macFullName ?? mac, icon: chat.macIcon))
        } else {
            avatar
        }
    }

    /// The repository's color on the row's leading edge.
    private var stripe: some View {
        Rectangle()
            .fill(RepositoryColor.color(for: chat.chat.project))
            .frame(width: ControlRoomListMetrics.stripeWidth)
            .accessibilityHidden(true)
    }

    /// Whether the button's click is a first one: a double-click on Open opens once. A press that is not a click (the
    /// keyboard, VoiceOver) counts as one; reading a click count off another event would raise.
    static func isFirstClick(_ event: NSEvent?) -> Bool {
        guard let event, [.leftMouseDown, .leftMouseUp].contains(event.type) else { return true }
        return event.clickCount <= 1
    }

    /// A rail row has its avatar only; its label keeps what the full row shows: "Fix the limiter, Claude Code, idle,
    /// limit · resets 17:40", "Fix the limiter, api-server, Claude Code, ended". A chat its limit stopped has no other state.
    static func railLabel(_ text: ControlRoomRowText, agent: AgentKind, state: ControlRoomChatState) -> String {
        let states = if case .stopped = state { [text.limit ?? state.word] } else { [state.word, text.limit].compactMap(\.self) }
        return ([text.title, text.macFullName, text.project, agent.name].compactMap(\.self) + states).joined(separator: ", ")
    }

    /// "Fix the limiter · limit · resets 17:40", "Fix the limiter · api-server", "Fix the limiter · Mac mini"
    static func railHelp(_ text: ControlRoomRowText) -> String {
        [text.title, text.macFullName, text.project, text.limit].compactMap(\.self).joined(separator: " · ")
    }
}

/// The time since a row's last activity, "4m", counted again each minute while the list shows.
struct ControlRoomRelativeTime: View {
    let date: Date
    let now: () -> Date

    var body: some View {
        TimelineView(.everyMinute) { _ in
            let now = now()
            Text(verbatim: ControlRoomText.relativeTime(date, now: now, calendar: .current))
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
                .accessibilityLabel(ControlRoomText.relativeTimeSpoken(date, now: now, calendar: .current))
        }
    }
}
