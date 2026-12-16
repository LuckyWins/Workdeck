import SwiftUI

/// The terminal grid in the middle of the window (control room terminals spec §4, artboards 0 and 2A): "Terminals" with
/// what is on screen and what waits off it, the layout switch, the panes in the layout (a zoomed one over all of them),
/// and the window's shortcuts under them. Without tmux it shows the setting's text instead of panes (§10).
struct ControlRoomGridView: View {
    /// What the grid shows.
    enum Content: Equatable {
        /// tmux is not installed: the text of "Run Terminal chats in tmux" without it.
        case caption(String)
        /// Panes, whose clients run this tmux.
        case panes(URL)

        var showsPanes: Bool {
            if case .panes = self { true } else { false }
        }
    }

    let grid: ControlRoomGridController
    let controlRoom: ControlRoomController

    @Environment(\.controlRoomPaneTmux) private var paneTmux

    static func content(tmuxAvailable: Bool, binary: URL?) -> Content {
        guard tmuxAvailable, let binary else { return .caption(TmuxSettingText.caption(tmuxAvailable: false)) }
        return .panes(binary)
    }

    var body: some View {
        let content = Self.content(tmuxAvailable: controlRoom.tmuxIsAvailable, binary: paneTmux.binary())
        VStack(alignment: .leading, spacing: 8) {
            ControlRoomGridHeader(grid: grid, showsPanes: content.showsPanes)
            switch content {
            case let .caption(text):
                ContentUnavailableView(text, systemImage: "terminal")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .panes(binary):
                panes(binary)
                ControlRoomShortcutsLine(layout: grid.grid.layout)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func panes(_ binary: URL) -> some View {
        let shown = grid.grid
        let zoomed = grid.zoomedSlot
        let items = shown.visibleSlots.map { ControlRoomPaneItem(slot: $0, session: shown.session(in: $0)) }
        return ControlRoomPaneArrangement(layout: shown.layout, zoomed: zoomed) {
            // By session, so a chat that moves to another pane keeps its terminal and its client.
            ForEach(items) { item in
                let isHidden = zoomed != nil && zoomed != item.slot
                pane(item, binary: binary)
                    .layoutValue(key: ControlRoomPaneSlot.self, value: item.slot)
                    // Under the zoom the other panes keep their place and size, so their clients run on unchanged.
                    .zIndex(zoomed == item.slot ? 1 : 0)
                    .opacity(isHidden ? 0 : 1)
                    .allowsHitTesting(!isHidden)
                    .accessibilityHidden(isHidden)
            }
        }
    }

    @ViewBuilder
    private func pane(_ item: ControlRoomPaneItem, binary: URL) -> some View {
        if let session = item.session {
            ControlRoomSessionPane(
                slot: item.slot, session: session, grid: grid, controlRoom: controlRoom, tmux: binary,
                socketName: paneTmux.socketName
            )
        } else {
            ControlRoomEmptyPane(
                slot: item.slot,
                content: ControlRoomEmptyPane.content(hasReadTmux: controlRoom.hasReadTmux, tmuxChats: controlRoom.tmuxChats.count),
                isFocusRequested: grid.focusRequest == item.slot,
                onShow: { grid.openPicker(for: item.slot) },
                onFocusRequest: { grid.focusHandled() }
            )
        }
    }
}

/// One slot of the grid as the arrangement lists it.
private struct ControlRoomPaneItem: Identifiable {
    enum ID: Hashable {
        case session(String)
        case empty(Int)
    }

    let slot: Int
    let session: String?

    var id: ID {
        session.map(ID.session) ?? .empty(slot)
    }
}

/// Which slot a pane is, for the arrangement.
private nonisolated struct ControlRoomPaneSlot: LayoutValueKey {
    static let defaultValue = 0
}

/// "Terminals", "2 of 5 on screen · +1 waiting off screen" and the layout switch (artboard 0).
private struct ControlRoomGridHeader: View {
    let grid: ControlRoomGridController
    /// Without tmux only the title shows.
    let showsPanes: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text(ControlRoomText.terminals)
                .font(.system(size: 14, weight: .bold))
            if showsPanes {
                counts
                Spacer(minLength: 8)
                Picker("Layout", selection: Binding(get: { grid.grid.layout }, set: { grid.setLayout($0) })) {
                    ForEach(ControlRoomGridLayout.allCases, id: \.self) { layout in
                        Text(verbatim: layout.label).tag(layout)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .help("How the panes are arranged")
            } else {
                Spacer(minLength: 0)
            }
        }
        .frame(minHeight: 22)
        .padding(.horizontal, 2)
    }

    /// The dot stays gray and the rest is orange, as 0 draws it.
    private var counts: some View {
        let counts = grid.counts
        let onScreen = Text(verbatim: ControlRoomText.onScreen(counts.onScreen, of: counts.total))
        return Group {
            if let waiting = ControlRoomText.waitingOffScreen(counts.waitingOffScreen) {
                Text("\(onScreen) \(Text(verbatim: String(waiting.prefix(1))))\(Text(verbatim: String(waiting.dropFirst(1))).foregroundStyle(ControlRoomTint.orange.textStyle))")
            } else {
                onScreen
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

/// The window's shortcuts under the grid (2A): each key monospaced in the primary color, what it does in gray.
private struct ControlRoomShortcutsLine: View {
    let layout: ControlRoomGridLayout

    var body: some View {
        HStack(spacing: 18) {
            ForEach(ControlRoomText.shortcuts(for: layout), id: \.keys) { shortcut in
                Text("\(Text(verbatim: shortcut.keys).font(.system(size: 12, design: .monospaced)).foregroundStyle(.primary)) \(Text(verbatim: shortcut.action))")
                    .fixedSize()
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 4)
        .padding(.bottom, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ControlRoomText.shortcutsLine(for: layout))
    }
}

/// Places the panes as the layout draws them, `spacing` apart (spec §4): `2×2`, `1 + 2` (pane 1 tall on the left, 2 and
/// 3 stacked on the right), `3×2`. A zoomed pane takes the whole grid over the others, which keep their places.
struct ControlRoomPaneArrangement: Layout {
    static let spacing: CGFloat = 8

    let layout: ControlRoomGridLayout
    let zoomed: Int?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            let slot = subview[ControlRoomPaneSlot.self]
            let frame = slot == zoomed ? bounds : Self.frame(of: slot, layout: layout, in: bounds)
            subview.place(at: frame.origin, anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    /// Where `slot` sits in `bounds`, slots numbered in reading order.
    static func frame(of slot: Int, layout: ControlRoomGridLayout, in bounds: CGRect) -> CGRect {
        let columns = layout == .threeByTwo ? 3 : 2
        let rows = 2
        let width = (bounds.width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
        let height = (bounds.height - spacing * CGFloat(rows - 1)) / CGFloat(rows)
        func cell(column: Int, row: Int, rowSpan: Int = 1) -> CGRect {
            CGRect(
                x: bounds.minX + CGFloat(column) * (width + spacing),
                y: bounds.minY + CGFloat(row) * (height + spacing),
                width: width,
                height: height * CGFloat(rowSpan) + spacing * CGFloat(rowSpan - 1)
            )
        }
        if layout == .oneAndTwo {
            return slot == 0 ? cell(column: 0, row: 0, rowSpan: 2) : cell(column: 1, row: slot - 1)
        }
        return cell(column: slot % columns, row: slot / columns)
    }
}
