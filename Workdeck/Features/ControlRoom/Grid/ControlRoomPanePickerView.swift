import AppKit
import SwiftUI

/// A line of the pane picker that ↑↓ walk and Return acts on: a chat (by its tmux session's name), or "Leave pane N
/// empty".
nonisolated enum ControlRoomPickerItem: Hashable, Sendable {
    case chat(String)
    case leaveEmpty
}

/// The picker's lines in order, the captions left out, and the one it starts on (spec §7): the chat `show` opened it
/// for when listed, else the first chat. With no chat listed nothing is picked, so Return alone never empties a pane.
nonisolated struct ControlRoomPickerList: Equatable, Sendable {
    let items: [ControlRoomPickerItem]
    let initial: ControlRoomPickerItem?

    init(sections: [(ControlRoomPickerSection, [ControlRoomPickerRow])], preselect: String?) {
        let chats = sections.flatMap { $0.1.map { ControlRoomPickerItem.chat($0.id) } }
        items = chats + [.leaveEmpty]
        if let preselect, chats.contains(.chat(preselect)) {
            initial = .chat(preselect)
        } else {
            initial = chats.first
        }
    }

    /// The line ↑↓ picked while it is listed, else the one the picker starts on.
    func resolve(_ picked: ControlRoomPickerItem?) -> ControlRoomPickerItem? {
        if let picked, items.contains(picked) {
            return picked
        }
        return initial
    }

    /// The line `offset` lines from `item`, held at both ends; from none, the first (↓) or the last (↑).
    func step(from item: ControlRoomPickerItem?, by offset: Int) -> ControlRoomPickerItem? {
        guard let item, let index = items.firstIndex(of: item) else {
            return offset >= 0 ? items.first : items.last
        }
        return items[min(max(index + offset, 0), items.count - 1)]
    }
}

extension ControlRoomPicker {
    /// The sections with the chat `name` first (spec §7a: a chat opened with the grid full comes first and picked):
    /// its section moves to the top, under its own caption, and it to the top of it. Unlisted or `nil`: unchanged.
    nonisolated static func preselecting(
        _ sections: [(ControlRoomPickerSection, [ControlRoomPickerRow])], _ name: String?
    ) -> [(ControlRoomPickerSection, [ControlRoomPickerRow])] {
        guard let name, let index = sections.firstIndex(where: { $0.1.contains { $0.id == name } }) else { return sections }
        var rest = sections
        let (section, rows) = rest.remove(at: index)
        return [(section, rows.filter { $0.id == name } + rows.filter { $0.id != name })] + rest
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
    /// Over "Leave pane N empty": `#3A3B42`; black 10 %.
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
    /// "Leave pane N empty"'s fill and line: white 10 % and 14 %; black 5 % and 12 %.
    static let buttonFill = NSColor(name: nil) { appearance in
        isDark(appearance) ? NSColor(white: 1, alpha: 0.10) : NSColor(white: 0, alpha: 0.05)
    }
    static let buttonBorder = NSColor(name: nil) { appearance in
        isDark(appearance) ? NSColor(white: 1, alpha: 0.14) : NSColor(white: 0, alpha: 0.12)
    }

    private static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    private static func rgb(_ red: Int, _ green: Int, _ blue: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    }
}

/// The pane picker (spec §7, 0G): "Show in pane N" with the chat the pane shows now, "Find a chat", the chats in
/// Workdeck's tmux in their sections (each with its repository's tile, "repository › title", its state, and its pane's
/// number when on screen), then "Leave pane N empty" and its keys. The field has the keyboard while it shows: ↑↓ move
/// over the chats and "Leave pane N empty", Return or a click places, Esc closes; the window's shortcuts still come
/// first. Titles are shown, never kept.
struct ControlRoomPanePickerView: View {
    let grid: ControlRoomGridController
    let controlRoom: ControlRoomController
    let slot: Int
    /// The arrow's middle, from the picker's leading edge.
    var arrowX: CGFloat = ControlRoomPickerPlacement.arrowFromPane - ControlRoomPickerPlacement.inset

    @Environment(\.colorScheme) private var colorScheme
    @State private var query = ""
    /// The line ↑↓ picked; `nil` for the one the picker starts on.
    @State private var picked: ControlRoomPickerItem?
    /// Turned to give the field the keyboard again (a click in the picker away from it).
    @State private var focusTurn = 0

    /// "now: repository › title" for the session `session` shows: "new chat" while it has no title; `nil` for an
    /// empty pane or a session that runs no chat.
    static func nowLine(session: String?, chats: [String: ControlRoomTmuxChat]) -> String? {
        guard let session, let chat = chats[session] else { return nil }
        let title = chat.isBlank ? nil : chat.title.map(ControlRoomText.oneLine).flatMap { $0.isEmpty ? nil : $0 }
        return ControlRoomText.pickerNow(project: chat.chat.project, title: title ?? ControlRoomText.pickerNewChat)
    }

    var body: some View {
        TimelineView(.everyMinute) { _ in
            content(now: controlRoom.now())
        }
    }

    /// The sections as they are now: the chats in Workdeck's tmux that match the search, the preselected one first.
    private func sections(now: Date) -> [(ControlRoomPickerSection, [ControlRoomPickerRow])] {
        ControlRoomPicker.preselecting(
            ControlRoomPicker.sections(
                chats: controlRoom.tmuxChats, grid: grid.grid, query: query, call: { controlRoom.waitingCall(for: $0) }, now: now
            ),
            grid.pickerPreselect
        )
    }

    private func content(now: Date) -> some View {
        let preselect = grid.pickerPreselect
        let sections = sections(now: now)
        let selected = ControlRoomPickerList(sections: sections, preselect: preselect).resolve(picked)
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
            ControlRoomPickerSearchField(text: $query, focusTurn: focusTurn, onKey: handle)
            .padding(.vertical, 7)
            .padding(.horizontal, 10)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: ControlRoomPickerMetrics.fieldBackground)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(nsColor: ControlRoomPickerMetrics.fieldBorder), lineWidth: 1))
            .padding(.horizontal, 2)
            .padding(.bottom, 4)
            if !sections.isEmpty {
                ScrollViewReader { proxy in
                    // The rows as they are while they fit; scrolling under the field once they do not.
                    ViewThatFits(in: .vertical) {
                        rows(sections, selected: selected, now: now)
                        ScrollView {
                            rows(sections, selected: selected, now: now)
                        }
                        .scrollIndicators(.automatic)
                    }
                    .onChange(of: selected) { _, line in
                        if let line {
                            proxy.scrollTo(line)
                        }
                    }
                }
            }
            Rectangle()
                .fill(Color(nsColor: ControlRoomPickerMetrics.divider))
                .frame(height: 1)
                .padding(.vertical, 6)
                .padding(.horizontal, 4)
                .accessibilityHidden(true)
            HStack(spacing: 8) {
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
        .onChange(of: query) { picked = nil }
        .onChange(of: slot) {
            query = ""
            picked = nil
        }
        .onChange(of: preselect) { picked = nil }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ControlRoomText.pickerTitle(number: number))
    }

    private func rows(_ sections: [(ControlRoomPickerSection, [ControlRoomPickerRow])], selected: ControlRoomPickerItem?, now: Date) -> some View {
        VStack(alignment: .leading, spacing: ControlRoomPickerMetrics.spacing) {
            ForEach(Array(sections.enumerated()), id: \.element.0) { index, entry in
                let (section, rows) = entry
                Text(verbatim: section.title)
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.66)
                    .foregroundStyle(section == .waitingOffScreen ? ControlRoomTint.orange.textStyle : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .padding(.top, index == 0 ? 6 : 8)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 2)
                    .accessibilityAddTraits(.isHeader)
                ForEach(rows) { row in
                    ControlRoomPickerRowView(row: row, isSelected: selected == .chat(row.id), now: now) {
                        grid.choose(.chat(row.id))
                    }
                    .id(ControlRoomPickerItem.chat(row.id))
                }
            }
        }
    }

    /// A key in the field, against the picker as it is now: two keys may come before it is drawn again.
    private func handle(_ key: ControlRoomPickerKey) {
        let list = ControlRoomPickerList(sections: sections(now: controlRoom.now()), preselect: grid.pickerPreselect)
        let selected = list.resolve(picked)
        switch key {
        case .up:
            picked = list.step(from: selected, by: -1)
        case .down:
            picked = list.step(from: selected, by: 1)
        case .return:
            if let selected {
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

    var body: some View {
        let state = row.state.text(now: now)
        Button(action: onPick) {
            label(state: state)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([row.project, row.title, state] + (row.slot.map { ["Pane \($0 + 1)"] } ?? [])).joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func label(state: String) -> some View {
        HStack(spacing: 8) {
            ControlRoomTile(kind: .repository(row.project), size: ControlRoomPickerMetrics.tileSize)
            Text("\(Text(verbatim: row.project).fontWeight(.bold)) \(Text(verbatim: "› \(ControlRoomText.oneLine(row.title))").foregroundStyle(Color(nsColor: ControlRoomPickerMetrics.title)))")
                .font(.system(size: 12.5))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: state)
                .font(.system(size: 11))
                .foregroundStyle(row.state.isOrange ? ControlRoomTint.orange.textStyle : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .fixedSize()
            if let slot = row.slot {
                ControlRoomSlotBadge(slot: slot, color: RepositoryColor.color(for: row.project))
            } else {
                Color.clear
                    .frame(width: ControlRoomPaneMetrics.slotSquare, height: ControlRoomPaneMetrics.slotSquare)
            }
        }
        .opacity(row.slot != nil ? Self.onScreenOpacity : 1)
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

/// "Leave pane N empty" as 0G draws its buttons; picked with ↑↓ it takes the picked line's blue. A click leaves the
/// keyboard in the field, as a row's does.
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

/// While the picker is open, a click on the part of the window this covers closes it, as Esc does, and goes no
/// further: none reaches a pane, the list or the feed.
struct ControlRoomPickerDismissal: View {
    let grid: ControlRoomGridController

    var body: some View {
        if grid.pickerSlot != nil {
            Button(action: grid.finishPicker) {
                Color.clear
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .accessibilityHidden(true)
        }
    }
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

    final class Field: NSTextField {
        /// Takes the keyboard once in a window, after the current update.
        func focusSoon() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window, self.currentEditor() == nil else { return }
                window.makeFirstResponder(self)
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                focusSoon()
            }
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
        if field.stringValue != text {
            field.stringValue = text
        }
        if context.coordinator.focusTurn != focusTurn {
            context.coordinator.focusTurn = focusTurn
            field.focusSoon()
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
