import AppKit
import SwiftUI

/// A line of the pane picker that ↑↓ walk and Return acts on: a chat (by its tmux session's name), one that ended (by its
/// `PastChatRow`'s ID), "New chat here", or "Leave pane N empty".
nonisolated enum ControlRoomPickerItem: Hashable, Sendable {
    case chat(String)
    case past(String)
    case newChat
    case leaveEmpty
}

/// The picker's lines in order, the captions left out, and the one it starts on (spec §7): the first chat that runs, or the
/// first match of any while something is typed. With none nothing is picked, so Return alone never starts or continues a
/// chat, nor empties a pane.
nonisolated struct ControlRoomPickerList: Equatable, Sendable {
    let items: [ControlRoomPickerItem]
    let initial: ControlRoomPickerItem?

    init(sections: [(ControlRoomPickerSection, [ControlRoomPickerRow])], past: [PastChatRow] = [], isSearching: Bool = false) {
        let running = Dictionary(uniqueKeysWithValues: sections).mapValues { $0.map { ControlRoomPickerItem.chat($0.id) } }
        let chats = ControlRoomPickerSection.allCases.flatMap { $0 == .past ? past.map { .past($0.id) } : running[$0] ?? [] }
        items = chats + [.newChat, .leaveEmpty]
        initial = isSearching ? chats.first : sections.first?.1.first.map { .chat($0.id) }
    }

    /// The line that was picked, or the one the picker starts on. One that has left the list gives none: Return would take
    /// another that nobody chose.
    func resolve(_ picked: ControlRoomPickerItem?) -> ControlRoomPickerItem? {
        guard let picked else { return initial }
        return items.contains(picked) ? picked : nil
    }

    /// The line `offset` lines from the one picked, held at both ends. From one that has left the list the one the picker
    /// starts on; without that the first (↓) or the last (↑).
    func step(from picked: ControlRoomPickerItem?, by offset: Int) -> ControlRoomPickerItem? {
        guard let item = picked ?? initial, let index = items.firstIndex(of: item) else {
            return initial ?? (offset >= 0 ? items.first : items.last)
        }
        return items[min(max(index + offset, 0), items.count - 1)]
    }
}

/// Where the picker hangs in the grid (0G): 420 pt wide, its leading edge 14 pt in from its pane's, under the pane's
/// header with its arrow's tip at the header's edge, over the repository's name; kept inside the grid, and no taller
/// than the room under it.
nonisolated struct ControlRoomPickerPlacement: Equatable, Sendable {
    static let width: CGFloat = 420
    /// From the pane's leading edge to the picker's.
    static let inset: CGFloat = 14
    /// From the pane's leading edge to the arrow's middle: over the repository's name.
    static let arrowFromPane: CGFloat = 61
    /// From the header's bottom to the picker's top: the arrow fills it.
    static let gap: CGFloat = 10
    /// Kept free under the picker.
    static let margin: CGFloat = 8

    let x: CGFloat
    let y: CGFloat
    let width: CGFloat
    /// The arrow's middle, from the picker's leading edge.
    let arrowX: CGFloat
    let maxHeight: CGFloat

    /// `pane` and `bounds` in the grid's coordinates.
    init(pane: CGRect, bounds: CGRect) {
        width = min(Self.width, bounds.width)
        x = min(max(pane.minX + Self.inset, bounds.minX), bounds.maxX - width)
        y = pane.minY + ControlRoomPaneMetrics.headerHeight + Self.gap
        let edge = ControlRoomPickerMetrics.cornerRadius + ControlRoomPickerMetrics.arrowWidth / 2
        arrowX = min(max(pane.minX + Self.arrowFromPane - x, edge), max(edge, width - edge))
        maxHeight = max(0, bounds.maxY - y - Self.margin)
    }
}

/// The picker's shapes and colors (0G). Its colors are 0G's on a dark window; on a light one, a popover's.
nonisolated enum ControlRoomPickerMetrics {
    static let cornerRadius: CGFloat = 12
    /// The arrow: 0G's 12 pt square turned 45°, half of it showing.
    static let arrowWidth: CGFloat = 17
    static let arrowHeight: CGFloat = 8.5
    static let padding: CGFloat = 8
    /// Between the picker's lines.
    static let spacing: CGFloat = 3
    static let rowRadius: CGFloat = 8
    static let tileSize: CGFloat = 18
    /// From a row's edge to its repository's name.
    static let nameLeading: CGFloat = 34

    /// `#2A2B31`; a light popover's near white.
    static let background = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0x2A, 0x2B, 0x31) : NSColor(white: 0.985, alpha: 1)
    }
    /// `#48484E`; black 14 %.
    static let border = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0x48, 0x48, 0x4E) : NSColor(white: 0, alpha: 0.14)
    }
    /// The search field: `#26272D`; white.
    static let fieldBackground = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0x26, 0x27, 0x2D) : .white
    }
    /// The search field's line: `#3A3B42`; black 14 %.
    static let fieldBorder = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0x3A, 0x3B, 0x42) : NSColor(white: 0, alpha: 0.14)
    }
    /// Over the picker's buttons: `#3A3B42`; black 10 %.
    static let divider = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0x3A, 0x3B, 0x42) : NSColor(white: 0, alpha: 0.10)
    }
    /// A row's "› title", between the repository and the state: `#C7C7CC`; black 68 %.
    static let title = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0xC7, 0xC7, 0xCC) : NSColor(white: 0, alpha: 0.68)
    }
    /// The picked line: `#0A84FF` at 20 %; `#007AFF` at 16 %.
    static let selection = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0x0A, 0x84, 0xFF).withAlphaComponent(0.20) : rgb(0x00, 0x7A, 0xFF).withAlphaComponent(0.16)
    }
    /// A button's fill and line: white 10 % and 14 %; black 5 % and 12 %.
    static let buttonFill = NSColor(name: nil) { appearance in
        isDark(appearance) ? NSColor(white: 1, alpha: 0.10) : NSColor(white: 0, alpha: 0.05)
    }
    static let buttonBorder = NSColor(name: nil) { appearance in
        isDark(appearance) ? NSColor(white: 1, alpha: 0.14) : NSColor(white: 0, alpha: 0.12)
    }
    /// The scrim over the window while the picker is open (R21): 0G's `rgba(6, 7, 9, .55)`; black 22 % on a light window,
    /// where 0G's would turn it nearly black.
    static let scrim = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(6, 7, 9, alpha: 0.55) : NSColor(white: 0, alpha: 0.22)
    }
    /// The lifted header's outline: 0G's 2 pt `#4DA3FF`; the system blue on a light window.
    static let liftedBorder = NSColor(name: nil) { appearance in
        isDark(appearance) ? rgb(0x4D, 0xA3, 0xFF) : rgb(0x00, 0x7A, 0xFF)
    }
    static let liftedBorderWidth: CGFloat = 2

    private static func isDark(_ appearance: NSAppearance) -> Bool {
        ControlRoomPaneMetrics.isDark(appearance)
    }

    private static func rgb(_ red: Int, _ green: Int, _ blue: Int, alpha: CGFloat = 1) -> NSColor {
        ControlRoomPaneMetrics.rgb(red, green, blue, alpha: alpha)
    }
}

/// The pane picker (spec §7, 0G): "Show in pane N" with the chat the pane shows now, "Find a chat", the chats in
/// Workdeck's tmux in their sections (each with its repository's tile, "repository › title", its state, and its pane's
/// number when on screen), among them the chats that ended (past chats spec §3, 0L; the account and the age for the state),
/// then "New chat here" and "Leave pane N empty" and its keys. The field has the keyboard while it shows: ↑↓ move over the
/// chats and the two buttons, Return or a click places or continues, Esc closes; the window's shortcuts still come first.
/// Titles are shown, never kept.
struct ControlRoomPanePickerView: View {
    let grid: ControlRoomGridController
    let controlRoom: ControlRoomController
    let slot: Int
    /// The arrow's middle, from the picker's leading edge.
    var arrowX: CGFloat = ControlRoomPickerPlacement.arrowFromPane - ControlRoomPickerPlacement.inset

    @Environment(\.colorScheme) private var colorScheme
    @State private var query = ""
    /// The line ↑↓ or typing picked; `nil` for the one the picker starts on.
    @State private var picked: ControlRoomPickerItem?
    /// Turned to give the field the keyboard again (a click in the picker away from it).
    @State private var focusTurn = 0

    /// "now: repository › title" for the session `session` shows: "new chat" while it has no title; "now: empty" for an
    /// empty pane, `nil` for a session that runs no chat.
    static func nowLine(session: String?, chats: [String: ControlRoomTmuxChat]) -> String? {
        guard let session else { return ControlRoomText.pickerNowEmpty }
        guard let chat = chats[session] else { return nil }
        let title = chat.isBlank ? nil : chat.title.map(ControlRoomText.oneLine).flatMap { $0.isEmpty ? nil : $0 }
        return ControlRoomText.pickerNow(project: chat.chat.project, title: title ?? ControlRoomText.pickerNewChat)
    }

    var body: some View {
        TimelineView(.everyMinute) { _ in
            content(now: controlRoom.now())
        }
    }

    /// What the picker for `slot` lists (spec §7, 0G): the chats in Workdeck's tmux that match `query` in their sections,
    /// the pane's own chat left out (picking it would change nothing).
    static func sections(
        grid: ControlRoomGridController, controlRoom: ControlRoomController, slot: Int, query: String, now: Date
    ) -> [(ControlRoomPickerSection, [ControlRoomPickerRow])] {
        let all = ControlRoomPicker.sections(
            chats: controlRoom.tmuxChats, grid: grid.grid, query: query, call: { controlRoom.waitingCall(for: $0) },
            mac: grid.macNames(of:), now: now
        )
        return all.compactMap { section, rows -> (ControlRoomPickerSection, [ControlRoomPickerRow])? in
            let kept = rows.filter { $0.slot != slot }
            return kept.isEmpty ? nil : (section, kept)
        }
    }

    /// The lines ↑↓ walk in the picker for `slot`, and the one it starts on.
    static func list(
        grid: ControlRoomGridController, controlRoom: ControlRoomController, slot: Int, query: String, now: Date
    ) -> ControlRoomPickerList {
        ControlRoomPickerList(
            sections: sections(grid: grid, controlRoom: controlRoom, slot: slot, query: query, now: now),
            past: grid.pastChats?.rows(query: query).rows ?? [], isSearching: isSearching(query)
        )
    }

    private static func isSearching(_ query: String) -> Bool {
        !query.allSatisfy(\.isWhitespace)
    }

    /// The past chats' section: its rows, and the line under them that says how many more there are, or that they are being
    /// read. `nil` while it has neither.
    private struct Past {
        let rows: [PastChatRow]
        let note: String?
        let namesAccounts: Bool
        /// Their first read is under way, and nothing is searched for: the room they will take is kept.
        let keepsRoom: Bool

        init?(_ chats: PastChats?, query: String) {
            guard let chats else { return nil }
            let (rows, more) = chats.rows(query: query)
            self.rows = rows
            note = chats.isReading ? ControlRoomText.pastChatsReading : ControlRoomText.pastChatsMore(more, isSearching: isSearching(query))
            namesAccounts = chats.namesAccounts
            keepsRoom = chats.isReading && !isSearching(query)
            if rows.isEmpty, note == nil { return nil }
        }
    }

    private func content(now: Date) -> some View {
        let sections = Self.sections(grid: grid, controlRoom: controlRoom, slot: slot, query: query, now: now)
        let past = Past(grid.pastChats, query: query)
        let isSearching = Self.isSearching(query)
        let selected = ControlRoomPickerList(sections: sections, past: past?.rows ?? [], isSearching: isSearching).resolve(picked)
        let number = slot + 1
        return VStack(alignment: .leading, spacing: ControlRoomPickerMetrics.spacing) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: ControlRoomText.pickerTitle(number: number))
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.primary)
                    .fixedSize()
                if let now = Self.nowLine(session: grid.grid.session(in: slot), chats: controlRoom.tmuxChats) {
                    Text(verbatim: now)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .padding(.top, 4)
            .padding(.horizontal, 6)
            .padding(.bottom, 6)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ControlRoomPickerSearchField(text: Binding(get: { query }, set: search), focusTurn: focusTurn, onKey: handle) { keyboard in
                grid.pickerKeyboard = keyboard
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 10)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: ControlRoomPickerMetrics.fieldBackground)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(nsColor: ControlRoomPickerMetrics.fieldBorder), lineWidth: 1))
            .padding(.horizontal, 2)
            .padding(.bottom, 4)
            if !sections.isEmpty || past != nil {
                ScrollViewReader { proxy in
                    let showSelected = {
                        if let selected {
                            proxy.scrollTo(selected)
                        }
                    }
                    // The rows as they are while they fit; scrolling under the field once they do not.
                    ViewThatFits(in: .vertical) {
                        rows(sections, past: past, selected: selected, now: now)
                        ScrollView {
                            rows(sections, past: past, selected: selected, now: now)
                        }
                        .scrollIndicators(.automatic)
                    }
                    .onChange(of: selected, initial: true, showSelected)
                    // They come above the chats on screen, one of which may be the line picked.
                    .onChange(of: past?.rows.count, showSelected)
                }
            } else if isSearching {
                Text(verbatim: ControlRoomText.pickerNoMatch)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .padding(8)
            }
            Rectangle()
                .fill(Color(nsColor: ControlRoomPickerMetrics.divider))
                .frame(height: 1)
                .padding(.vertical, 6)
                .padding(.horizontal, 4)
                .accessibilityHidden(true)
            HStack(spacing: 8) {
                ControlRoomPickerButton(title: ControlRoomText.newChatHere, isSelected: selected == .newChat) {
                    grid.choose(.newChat)
                }
                ControlRoomPickerButton(title: ControlRoomText.pickerLeaveEmpty(number: number), isSelected: selected == .leaveEmpty) {
                    grid.choose(.leaveEmpty)
                }
                Spacer(minLength: 8)
                Text(verbatim: ControlRoomText.pickerKeys)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 2)
            .padding(.horizontal, 4)
        }
        .padding(ControlRoomPickerMetrics.padding)
        .background {
            ControlRoomPickerShape(arrowX: arrowX)
                .fill(Color(nsColor: ControlRoomPickerMetrics.background))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.6 : 0.22), radius: 30, y: 24)
            ControlRoomPickerShape(arrowX: arrowX, inset: 0.5)
                .stroke(Color(nsColor: ControlRoomPickerMetrics.border), lineWidth: 1)
        }
        // A click in the picker away from its lines gives the field the keyboard back, and reaches nothing under it.
        .contentShape(Rectangle())
        .onTapGesture { focusTurn += 1 }
        .onChange(of: slot) {
            query = ""
            picked = nil
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ControlRoomText.pickerTitle(number: number))
    }

    private func rows(
        _ sections: [(ControlRoomPickerSection, [ControlRoomPickerRow])], past: Past?, selected: ControlRoomPickerItem?, now: Date
    ) -> some View {
        let running = Dictionary(uniqueKeysWithValues: sections)
        let shown = ControlRoomPickerSection.allCases.filter { $0 == .past ? past != nil : running[$0] != nil }
        return VStack(alignment: .leading, spacing: ControlRoomPickerMetrics.spacing) {
            ForEach(shown, id: \.self) { section in
                Text(verbatim: section.title)
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.66)
                    .foregroundStyle(section == .waitingOffScreen ? ControlRoomTint.orange.textStyle : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .padding(.top, section == shown.first ? 6 : 8)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 2)
                    .accessibilityAddTraits(.isHeader)
                ForEach(running[section] ?? []) { row in
                    ControlRoomPickerRowView(row: row, isSelected: selected == .chat(row.id), now: now) {
                        grid.choose(.chat(row.id))
                    }
                    .id(ControlRoomPickerItem.chat(row.id))
                }
                if section == .past, let past {
                    self.past(past, selected: selected, now: now)
                }
            }
        }
    }

    /// The chats that ended (0L), drawn as the others.
    @ViewBuilder private func past(_ past: Past, selected: ControlRoomPickerItem?, now: Date) -> some View {
        ForEach(past.rows) { row in
            ControlRoomPickerLine(
                project: row.project, title: row.title,
                note: ControlRoomText.pastChatNote(row, namesAccount: past.namesAccounts, now: now),
                isOrange: past.namesAccounts && row.isAtLimit, slot: nil, isSelected: selected == .past(row.id)
            ) {
                grid.choose(.past(row.id))
            }
            .id(ControlRoomPickerItem.past(row.id))
        }
        if let note = past.note {
            ZStack(alignment: .topLeading) {
                if past.keepsRoom {
                    roomForPast
                }
                self.note(note)
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(EdgeInsets(top: 3, leading: ControlRoomPickerMetrics.nameLeading, bottom: 2, trailing: 8))
    }

    /// As much as the latest chats and the line under them take, unseen: once they are read, the chats on screen and the
    /// buttons stay where they are under the pointer. With fewer chats than that they move up.
    private var roomForPast: some View {
        VStack(alignment: .leading, spacing: ControlRoomPickerMetrics.spacing) {
            ForEach(0..<PastChatList.latest, id: \.self) { _ in
                ControlRoomPickerLine(project: " ", title: " ", note: " ", isOrange: false, slot: nil, isSelected: false) {}
            }
            note(" ")
        }
        .hidden()
    }

    /// Typing picks the first match, which stays picked when the past chats, once they are read, come above it.
    private func search(_ text: String) {
        query = text
        picked = Self.list(grid: grid, controlRoom: controlRoom, slot: slot, query: text, now: controlRoom.now()).initial
    }

    /// A key in the field, against the picker as it is now: two keys may come before it is drawn again.
    private func handle(_ key: ControlRoomPickerKey) {
        let list = Self.list(grid: grid, controlRoom: controlRoom, slot: slot, query: query, now: controlRoom.now())
        switch key {
        case .up:
            picked = list.step(from: picked, by: -1)
        case .down:
            picked = list.step(from: picked, by: 1)
        case .return:
            if let selected = list.resolve(picked) {
                grid.choose(selected)
            }
        case .escape:
            grid.finishPicker()
        }
    }
}

/// One chat in the picker (0G): its repository's tile, "**repository** › title", its state (orange while it needs
/// you), and its pane's number when on screen, where the row is dimmed: picking it swaps places. A click picks it; the
/// keyboard stays in the field.
struct ControlRoomPickerRowView: View {
    let row: ControlRoomPickerRow
    let isSelected: Bool
    let now: Date
    let onPick: () -> Void

    /// 0G's on-screen rows.
    static let onScreenOpacity: CGFloat = 0.6

    /// What VoiceOver reads.
    static func spoken(_ row: ControlRoomPickerRow, now: Date) -> String {
        ControlRoomPickerLine.spoken(mac: row.mac, project: row.project, title: row.title, note: row.state.text(now: now), slot: row.slot)
    }

    var body: some View {
        ControlRoomPickerLine(
            mac: row.mac, project: row.project, title: row.title, note: row.state.text(now: now), isOrange: row.state.isOrange,
            slot: row.slot, isSelected: isSelected, onPick: onPick
        )
    }
}

/// How the picker draws a chat, running or not.
private struct ControlRoomPickerLine: View {
    /// The other Mac it is on; its badge is never cut.
    var mac: MacNames?
    let project: String
    let title: String
    let note: String
    let isOrange: Bool
    let slot: Int?
    let isSelected: Bool
    let onPick: () -> Void

    var body: some View {
        Button(action: onPick) {
            label
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spoken(mac: mac, project: project, title: title, note: note, slot: slot))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    static func spoken(mac: MacNames?, project: String, title: String, note: String, slot: Int?) -> String {
        [mac.map { ControlRoomMacBadge.spoken($0.name, $0.fullName) }, project, title, note, slot.map { "Pane \($0 + 1)" }]
            .compactMap { $0 }.joined(separator: ", ")
    }

    private var label: some View {
        HStack(spacing: 8) {
            ControlRoomTile(kind: .repository(project), size: ControlRoomPickerMetrics.tileSize)
            if let mac {
                ControlRoomMacBadge(name: mac.name, fullName: mac.fullName, icon: mac.icon)
            }
            Text("\(Text(verbatim: project).fontWeight(.bold)) \(Text(verbatim: "› \(ControlRoomText.oneLine(title))").foregroundStyle(Color(nsColor: ControlRoomPickerMetrics.title)))")
                .font(.system(size: 12.5))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: note)
                .font(.system(size: 11))
                .foregroundStyle(isOrange ? ControlRoomTint.orange.textStyle : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .fixedSize()
            ControlRoomSlotRoom(slot: slot, color: RepositoryColor.color(for: project))
        }
        .opacity(slot != nil ? ControlRoomPickerRowView.onScreenOpacity : 1)
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: ControlRoomPickerMetrics.rowRadius, style: .continuous)
                    .fill(Color(nsColor: ControlRoomPickerMetrics.selection))
            }
        }
        .contentShape(Rectangle())
    }
}

/// "New chat here" and "Leave pane N empty" as 0G draws its buttons; the one picked with ↑↓ takes the picked line's blue.
/// A click leaves the keyboard in the field, as a row's does.
private struct ControlRoomPickerButton: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Button(action: action) {
            Text(verbatim: title)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .padding(.vertical, 4)
                .padding(.horizontal, 10)
                .background(shape.fill(Color(nsColor: isSelected ? ControlRoomPickerMetrics.selection : ControlRoomPickerMetrics.buttonFill)))
                .overlay(shape.strokeBorder(Color(nsColor: ControlRoomPickerMetrics.buttonBorder), lineWidth: 1))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The picker's outline (0G): a rounded rectangle with an arrow on its top edge at `arrowX`, rising above the frame.
/// `inset` draws a line inside the edge.
nonisolated struct ControlRoomPickerShape: Shape {
    var arrowX: CGFloat
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let frame = rect.insetBy(dx: inset, dy: inset)
        let radius = ControlRoomPickerMetrics.cornerRadius - inset
        let half = ControlRoomPickerMetrics.arrowWidth / 2 - inset
        let tip = ControlRoomPickerMetrics.arrowHeight
        let middle = min(max(rect.minX + arrowX, frame.minX + radius + half), frame.maxX - radius - half)
        var path = Path()
        path.move(to: CGPoint(x: frame.minX + radius, y: frame.minY))
        path.addLine(to: CGPoint(x: middle - half, y: frame.minY))
        path.addLine(to: CGPoint(x: middle, y: frame.minY - tip))
        path.addLine(to: CGPoint(x: middle + half, y: frame.minY))
        path.addArc(tangent1End: CGPoint(x: frame.maxX, y: frame.minY), tangent2End: CGPoint(x: frame.maxX, y: frame.maxY), radius: radius)
        path.addArc(tangent1End: CGPoint(x: frame.maxX, y: frame.maxY), tangent2End: CGPoint(x: frame.minX, y: frame.maxY), radius: radius)
        path.addArc(tangent1End: CGPoint(x: frame.minX, y: frame.maxY), tangent2End: CGPoint(x: frame.minX, y: frame.minY), radius: radius)
        path.addArc(tangent1End: CGPoint(x: frame.minX, y: frame.minY), tangent2End: CGPoint(x: frame.maxX, y: frame.minY), radius: radius)
        path.closeSubpath()
        return path
    }
}

/// 0G's scrim (R21) over the part of the window it covers while the picker is open, or while a card shows (0H and the
/// dialogs' artboards dim the window the same way): dimmed, but for `lifted`, the picker's pane's header, which shows
/// through with 0G's blue outline and keeps its controls (its ⌄ closes the picker, its ⤢ closes it and zooms). A click
/// anywhere else on it closes the picker, as Esc does, or answers the card as Esc does (Cancel, or OK on a failure;
/// nothing in a dialog that keeps what was typed in it), and goes no further: none reaches a pane, the list or the feed.
struct ControlRoomPickerScrim: View {
    let grid: ControlRoomGridController
    /// In this view's coordinates.
    var lifted: CGRect?

    var body: some View {
        if grid.pickerSlot != nil || grid.showsCard {
            Button(action: dismiss) {
                ZStack(alignment: .topLeading) {
                    ControlRoomScrimShape(hole: lifted)
                        .fill(Color(nsColor: ControlRoomPickerMetrics.scrim), style: FillStyle(eoFill: true))
                    if let lifted {
                        let inset = ControlRoomPickerMetrics.liftedBorderWidth / 2
                        ControlRoomLiftedHeaderShape()
                            .stroke(Color(nsColor: ControlRoomPickerMetrics.liftedBorder), lineWidth: ControlRoomPickerMetrics.liftedBorderWidth)
                            .frame(width: lifted.width - 2 * inset, height: lifted.height - 2 * inset)
                            .offset(x: lifted.minX + inset, y: lifted.minY + inset)
                    }
                }
                .contentShape(ControlRoomScrimShape(hole: lifted), eoFill: true)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .accessibilityHidden(true)
        }
    }

    private func dismiss() {
        if grid.dialogs.open != nil {
            grid.dialogs.dimClicked()
        } else if grid.showsCloseCard {
            grid.answerCloseCard(.cancel)
        } else {
            grid.finishPicker()
        }
    }
}

/// The scrim's area: the whole rectangle, less `hole` (filled even-odd).
nonisolated struct ControlRoomScrimShape: Shape {
    var hole: CGRect?

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        if let hole {
            path.addPath(ControlRoomLiftedHeaderShape().path(in: hole))
        }
        return path
    }
}

/// A pane's header as the scrim lifts it: the pane's rounded top corners, square at the bottom (0G: 10 10 0 0, here
/// the pane's own radius).
nonisolated struct ControlRoomLiftedHeaderShape: Shape {
    func path(in rect: CGRect) -> Path {
        let radius = min(ControlRoomPaneMetrics.cornerRadius, rect.height / 2)
        return UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius, style: .continuous).path(in: rect)
    }
}

/// A hold on the keyboard, as the grid controller keeps it: the picker's field's while the picker shows, a card's while
/// it shows.
struct ControlRoomPickerKeyboard {
    /// The picker (or the card) is done: the keyboard is let go.
    let release: () -> Void
    /// The same, and the keyboard goes back to whoever had it before (the list), when still in the window.
    let giveBack: () -> Void
}

/// A key the picker's field acts on.
nonisolated enum ControlRoomPickerKey: Equatable, Sendable {
    case up, down, `return`, escape
}

/// The picker's "Find a chat" (0G): a plain text field with 0G's look drawn around it, which takes the keyboard when
/// it appears and when `focusTurn` changes. ↑↓, Return and Esc go to `onKey` instead of the text, read as the commands
/// the keys give on every layout; Tab stays in the field.
struct ControlRoomPickerSearchField: NSViewRepresentable {
    @Binding var text: String
    let focusTurn: Int
    let onKey: (ControlRoomPickerKey) -> Void
    /// Gets the keyboard's handle when the field takes it.
    var onTakeKeyboard: (ControlRoomPickerKeyboard) -> Void = { _ in }

    final class Field: NSTextField {
        /// Hands the grid controller the keyboard's handle when the field takes it.
        var onTakeKeyboard: ((ControlRoomPickerKeyboard) -> Void)?
        /// What had the keyboard before the field took it, when that was not a pane (the list, say): the panes are the
        /// grid controller's to give it back to.
        private weak var previous: NSView?
        /// The picker closed: the field no longer holds on to the keyboard.
        private var isDone = false
        private var watch: NSKeyValueObservation?

        /// Takes the keyboard once in a window, after the current update. `again`: it took it before and lost it, and
        /// takes it back unless a pane has it.
        func focusSoon(again: Bool = false) {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isDone, let window = self.window, self.currentEditor() == nil else { return }
                if again, window.firstResponder is ControlRoomTerminal {
                    return
                }
                if !again, let responder = window.firstResponder as? NSView, !(responder is ControlRoomTerminal), !(responder is NSText) {
                    self.previous = responder
                }
                window.makeFirstResponder(self)
                self.onTakeKeyboard?(ControlRoomPickerKeyboard(
                    release: { [weak self] in self?.isDone = true },
                    giveBack: { [weak self] in self?.giveBack() }
                ))
            }
        }

        /// Whether the field (its field editor) has the keyboard.
        var hasKeyboard: Bool {
            guard let editor = currentEditor() else { return false }
            return window?.firstResponder === editor
        }

        /// The keyboard goes back to what had it before the field, when that is still in the window.
        private func giveBack() {
            isDone = true
            guard let window, let previous, previous.window === window else { return }
            window.makeFirstResponder(previous)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            watch = nil
            guard let window else { return }
            focusSoon()
            watch = window.observe(\.firstResponder, options: [.new]) { [weak self] window, _ in
                MainActor.assumeIsolated {
                    self?.firstResponderChanged(in: window)
                }
            }
        }

        /// Something took the keyboard while the picker shows. No click can (the scrim takes them all), so it is the
        /// list's focus coming back after an update of its own: the field takes it back. A pane keeps it: only the
        /// window's shortcuts give one the keyboard then, and they close the picker.
        private func firstResponderChanged(in window: NSWindow) {
            guard !isDone, self.window === window, !hasKeyboard, !(window.firstResponder is ControlRoomTerminal) else { return }
            focusSoon(again: true)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var field: ControlRoomPickerSearchField
        var focusTurn: Int

        init(_ field: ControlRoomPickerSearchField) {
            self.field = field
            focusTurn = field.focusTurn
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let control = notification.object as? NSTextField else { return }
            field.text = control.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)):
                field.onKey(.up)
            case #selector(NSResponder.moveDown(_:)):
                field.onKey(.down)
            case #selector(NSResponder.insertNewline(_:)):
                field.onKey(.return)
            case #selector(NSResponder.cancelOperation(_:)), #selector(NSTextView.complete(_:)):
                field.onKey(.escape)
            case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
                break
            default:
                return false
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.delegate = context.coordinator
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.isAutomaticTextCompletionEnabled = false
        field.font = .systemFont(ofSize: 13)
        field.placeholderString = ControlRoomText.pickerFind
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setAccessibilityLabel(ControlRoomText.pickerFind)
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.field = self
        field.onTakeKeyboard = onTakeKeyboard
        if field.stringValue != text {
            field.stringValue = text
        }
        if context.coordinator.focusTurn != focusTurn {
            context.coordinator.focusTurn = focusTurn
            field.focusSoon()
        }
    }
}

/// The end of a chat's row in the list and the picker (0, 0G): its pane's badge while on screen, else the badge's room,
/// so the rows' other parts line up.
struct ControlRoomSlotRoom: View {
    let slot: Int?
    let color: Color

    var body: some View {
        if let slot {
            ControlRoomSlotBadge(slot: slot, color: color)
        } else {
            Color.clear
                .frame(width: ControlRoomPaneMetrics.slotSquare, height: ControlRoomPaneMetrics.slotSquare)
                .accessibilityHidden(true)
        }
    }
}

/// A chat's pane on a 16 × 16 square in its repository's color, white and bold (artboards 0 and 0G): at the end of its
/// row in the list and in the picker. VoiceOver reads "Pane N".
struct ControlRoomSlotBadge: View {
    /// Counts from 0; the badge shows the pane's number.
    let slot: Int
    let color: Color

    var body: some View {
        ControlRoomSlotSquare(number: slot + 1, color: color)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Pane \(slot + 1)")
    }
}
