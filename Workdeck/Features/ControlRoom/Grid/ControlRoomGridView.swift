import AppKit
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
    /// Counts the times a window became key: tmux is looked for again then (installed with the window open, say).
    @State private var availabilityChecks = 0

    static func content(tmuxAvailable: Bool, binary: URL?) -> Content {
        guard tmuxAvailable, let binary else { return .caption(TmuxSettingText.caption(tmuxAvailable: false)) }
        return .panes(binary)
    }

    var body: some View {
        let _ = availabilityChecks
        let content = Self.content(tmuxAvailable: controlRoom.tmuxIsAvailable, binary: paneTmux.binary())
        // Read here, not only in the overlay's closure, which is not observed: the picker comes and goes with them.
        let pickerSlot = grid.pickerSlot
        let opening = grid.pickerOpenings
        VStack(alignment: .leading, spacing: 8) {
            ControlRoomGridHeader(grid: grid, showsPanes: content.showsPanes)
            switch content {
            case let .caption(text):
                ContentUnavailableView(text, systemImage: "terminal")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // No pane can take a focus request: it ends here, so none waits for a pane to come.
                    .onChange(of: grid.focusRequest, initial: true) { _, request in
                        if request != nil {
                            grid.focusHandled()
                        }
                    }
            case let .panes(binary):
                panes(binary)
                ControlRoomShortcutsLine(layout: grid.grid.layout)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlayPreferenceValue(ControlRoomPanesFrame.self) { panes in
            if let slot = pickerSlot, let panes {
                picker(for: slot, panes: panes)
                    .id(opening)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            availabilityChecks += 1
        }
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
        .overlay {
            let id = shown.layout.id
            ControlRoomGridBorders(
                shape: shown.layout.shape, smallest: ControlRoomPaneMetrics.smallestPane,
                isEnabled: zoomed == nil && grid.pickerSlot == nil && !grid.showsCard,
                onResize: { grid.resize(to: $0, of: id) }, onEnd: { grid.resizeEnded() }
            )
            // A view for each layout: a drag goes with the one it began in, also when that layout comes back.
            .id(id)
        }
        .anchorPreference(key: ControlRoomPanesFrame.self, value: .bounds) { $0 }
    }

    /// The pane picker (0G) over the grid: 0G's scrim over everything but its pane's header, which it outlines, and the
    /// picker under that header. A click on the scrim closes the picker and reaches nothing under it.
    private func picker(for slot: Int, panes: Anchor<CGRect>) -> some View {
        GeometryReader { proxy in
            let bounds = proxy[panes]
            // A zoomed pane fills the grid; a pane the zoom hides has its picker there too.
            let pane = grid.zoomedSlot != nil ? bounds : ControlRoomPaneArrangement.frame(of: slot, layout: grid.grid.layout, in: bounds)
            let header = CGRect(x: pane.minX, y: pane.minY, width: pane.width, height: ControlRoomPaneMetrics.headerHeight)
            let placement = ControlRoomPickerPlacement(pane: pane, bounds: bounds)
            ZStack(alignment: .topLeading) {
                ControlRoomPickerScrim(grid: grid, lifted: header)
                ControlRoomPanePickerView(grid: grid, controlRoom: controlRoom, slot: slot, arrowX: placement.arrowX)
                    .frame(width: placement.width)
                    .frame(maxHeight: placement.maxHeight, alignment: .top)
                    .padding(.leading, placement.x)
                    .padding(.top, placement.y)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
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
                content: ControlRoomEmptyPane.content(
                    hasReadTmux: controlRoom.hasReadTmux, tmuxChats: controlRoom.tmuxChats.count, isContinuing: grid.isContinuing(in: item.slot)
                ),
                isFocusRequested: grid.focusRequest == item.slot,
                onShow: { grid.openPicker(for: item.slot) },
                onNewChat: { grid.openNewChat(target: .slot(item.slot)) },
                onFocusRequest: { grid.focusHandled() },
                accepts: { grid.accepts($0, in: item.slot) },
                onDrop: { grid.drop($0, in: item.slot) },
                isPinned: grid.isPinned(item.slot),
                onTogglePin: { grid.togglePin(item.slot) }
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

/// Where the panes are in the grid, for the picker drawn over them.
private nonisolated struct ControlRoomPanesFrame: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? {
        nil
    }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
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
                ControlRoomLayoutSwitch(layout: grid.grid.layout) { grid.setLayout($0) }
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

/// The layout switch as artboard 0 draws it: the labels on a capsule track, the picked one on a capsule of its own, no
/// dividers. VoiceOver finds one control, a picker named "Layout" with the picked layout as its value.
struct ControlRoomLayoutSwitch: View {
    let layout: ControlRoomGridLayout
    let onPick: (ControlRoomGridLayout) -> Void

    @Environment(\.colorScheme) private var colorScheme

    /// The track: white 7 % on a dark window, black 6 % on a light one.
    static let track = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.07) : NSColor(white: 0, alpha: 0.06)
    }
    /// The picked layout's capsule: white 16 % on a dark window; white, with a faint shadow, on a light one.
    static let pill = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.16) : .white
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(ControlRoomGridLayout.fixed, id: \.id) { option in
                Text(verbatim: option.label)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.primary)
                    .padding(.vertical, 3)
                    .padding(.horizontal, 10)
                    .background {
                        if option.id == layout.id {
                            Capsule()
                                .fill(Color(nsColor: Self.pill))
                                .shadow(color: colorScheme == .dark ? .clear : .black.opacity(0.15), radius: 1, y: 0.5)
                        }
                    }
                    .contentShape(Capsule())
                    .onTapGesture { onPick(option) }
            }
        }
        .padding(3)
        .background(Capsule().fill(Color(nsColor: Self.track)))
        .fixedSize()
        .accessibilityRepresentation {
            Picker("Layout", selection: Binding(get: { layout.id }, set: pick)) {
                ForEach(ControlRoomGridLayout.fixed, id: \.id) { option in
                    Text(verbatim: option.label).tag(option.id)
                }
            }
        }
    }

    private func pick(_ id: String) {
        if let option = ControlRoomGridLayout.fixed.first(where: { $0.id == id }) { onPick(option) }
    }
}

/// The window's shortcuts under the grid (2A): each key monospaced in the primary color, what it does in gray.
struct ControlRoomShortcutsLine: View {
    let layout: ControlRoomGridLayout

    var body: some View {
        let shortcuts = ControlRoomText.shortcuts(for: layout)
        // Whole entries only: the line with every entry, then with the last one dropped, and so on.
        ViewThatFits(in: .horizontal) {
            ForEach(Array((1...shortcuts.count).reversed()), id: \.self) { count in
                HStack(spacing: 18) {
                    ForEach(shortcuts.prefix(count), id: \.keys) { shortcut in
                        Text("\(Text(verbatim: shortcut.keys).font(.system(size: 12, design: .monospaced)).foregroundStyle(.primary)) \(Text(verbatim: shortcut.action))")
                            .fixedSize()
                    }
                }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 4)
        .padding(.bottom, 2)
        // minWidth 0: the keys' fixed sizes must not set the grid's, and so the window's, minimum width.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ControlRoomText.shortcutsLine(for: layout))
    }
}

/// Places the panes as the layout's shape draws them, `spacing` apart (control room pane sizes spec §1). A zoomed pane
/// takes the whole grid over the others, which keep their places.
struct ControlRoomPaneArrangement: Layout {
    static let spacing = ControlRoomGridShape.spacing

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

    /// Where `slot` sits in `bounds`; a slot the layout does not show has no size.
    static func frame(of slot: Int, layout: ControlRoomGridLayout, in bounds: CGRect) -> CGRect {
        let frames = layout.shape.frames(in: bounds, smallest: ControlRoomPaneMetrics.smallestPane)
        return frames.indices.contains(slot) ? frames[slot] : CGRect(origin: bounds.origin, size: .zero)
    }
}
