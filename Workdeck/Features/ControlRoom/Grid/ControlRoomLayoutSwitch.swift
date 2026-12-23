import AppKit
import SwiftUI

/// A layout as a small drawing of its panes (pane sizes spec §5, artboard 0V′): 22 × 14 pt, 1 pt between the panes.
struct ControlRoomGridDrawing: View {
    let shape: ControlRoomGridShape
    var size = CGSize(width: 22, height: 14)

    /// The panes: 0V′'s light gray on a dark window, a dark one on a light window.
    static let pane = NSColor(name: nil) { appearance in
        ControlRoomPaneMetrics.isDark(appearance) ? ControlRoomPaneMetrics.rgb(0xC7, 0xC7, 0xCC) : ControlRoomPaneMetrics.rgb(0x6C, 0x6C, 0x70)
    }

    /// By slot: the grid drawn small, its 8 pt gaps as 1 pt. No pane is under 3 pt, or it would not be seen.
    nonisolated static func rects(_ shape: ControlRoomGridShape, in size: CGSize) -> [CGRect] {
        let scale = ControlRoomGridShape.spacing
        let bounds = CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
        return shape.frames(in: bounds, smallest: CGSize(width: 3 * scale, height: 3 * scale))
            .map { $0.applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale)) }
    }

    var body: some View {
        Path { path in
            for rect in Self.rects(shape, in: size) {
                path.addRoundedRect(in: rect, cornerSize: CGSize(width: 2, height: 2))
            }
        }
        .fill(Color(nsColor: Self.pane))
        .frame(width: size.width, height: size.height)
    }
}

/// The layout switch (pane sizes spec §5, artboards 0V and 0V′): each layout a drawing on a capsule track, the shown one on
/// a capsule of its own; the user's own after a thin line, as they were saved; and the round `+` that makes one. A name
/// shows on hover and is what VoiceOver reads.
struct ControlRoomLayoutSwitch: View {
    /// The shown layout's identifier.
    let shown: String
    let ownGrids: [ControlRoomGridLayout]
    let onPick: (ControlRoomGridLayout) -> Void
    let onNew: () -> Void
    let onEdit: (_ id: String) -> Void
    let onDelete: (_ id: String) -> Void

    @Environment(\.colorScheme) private var colorScheme

    /// The track: white 7 % on a dark window, black 6 % on a light one.
    static let track = NSColor(name: nil) { appearance in
        ControlRoomPaneMetrics.isDark(appearance) ? NSColor(white: 1, alpha: 0.07) : NSColor(white: 0, alpha: 0.06)
    }
    /// The picked layout's capsule: white 16 % on a dark window; white, with a faint shadow, on a light one.
    static let pill = NSColor(name: nil) { appearance in
        ControlRoomPaneMetrics.isDark(appearance) ? NSColor(white: 1, alpha: 0.16) : .white
    }
    /// The line before the user's own grids, and the `+`'s circle.
    static let line = NSColor(name: nil) { appearance in
        ControlRoomPaneMetrics.isDark(appearance) ? NSColor(white: 1, alpha: 0.18) : NSColor(white: 0, alpha: 0.15)
    }
    static let plus = NSColor(name: nil) { appearance in
        ControlRoomPaneMetrics.isDark(appearance) ? NSColor(white: 1, alpha: 0.12) : NSColor(white: 0, alpha: 0.08)
    }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(ControlRoomGridLayout.fixed, id: \.id) { button(for: $0) }
                if !ownGrids.isEmpty {
                    Rectangle()
                        .fill(Color(nsColor: Self.line))
                        .frame(width: 1, height: 16)
                        .padding(.horizontal, 4)
                }
                ForEach(ownGrids, id: \.id) { grid in
                    button(for: grid)
                        .contextMenu {
                            Button(ControlRoomText.editGrid) { onEdit(grid.id) }
                            Button(ControlRoomText.deleteGrid) { onDelete(grid.id) }
                        }
                }
            }
            .padding(3)
            .background(Capsule().fill(Color(nsColor: Self.track)))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(ControlRoomText.layout)
            newButton
        }
        .fixedSize()
    }

    private func button(for layout: ControlRoomGridLayout) -> some View {
        Button { onPick(layout) } label: {
            ControlRoomGridDrawing(shape: layout.shape)
                .padding(.vertical, 4)
                .padding(.horizontal, 8)
                .background {
                    if layout.id == shown {
                        Capsule()
                            .fill(Color(nsColor: Self.pill))
                            .shadow(color: colorScheme == .dark ? .clear : .black.opacity(0.15), radius: 1, y: 0.5)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(BareStyle())
        .help(layout.label)
        .accessibilityLabel(layout.label)
        .accessibilityAddTraits(layout.id == shown ? .isSelected : [])
    }

    private var newButton: some View {
        let isFull = ownGrids.count >= ControlRoomGridController.ownGridLimit
        return Button(action: onNew) {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .medium))
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color(nsColor: Self.plus)))
                .contentShape(Circle())
        }
        .buttonStyle(BareStyle())
        .disabled(isFull)
        .opacity(isFull ? 0.3 : 1)
        .help(isFull ? ControlRoomText.newGridLimit : ControlRoomText.newGrid)
        .accessibilityLabel(ControlRoomText.newGrid)
    }

    /// The label as it is. A plain SwiftUI style, as the pane headers' (`ControlRoomHeaderButtonStyle`): an AppKit-backed
    /// button would take the keyboard from the pane on a click.
    private struct BareStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
        }
    }
}
