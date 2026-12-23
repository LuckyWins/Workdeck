import CoreGraphics
import Observation

/// The grid the card builds (control room pane sizes spec §6): what its buttons and borders do to it. Nothing is kept
/// before Save.
@MainActor @Observable
final class OwnGridModel {
    private typealias Shape = ControlRoomGridShape

    /// The own grid being changed; `nil` for a new one.
    let editing: String?
    private(set) var shape: ControlRoomGridShape
    /// How many chats would leave the screen with a grid.
    @ObservationIgnored private let leaving: (ControlRoomGridShape) -> Int
    /// How large the window's grid is now, whose proportions and smallest pane the drawing takes.
    @ObservationIgnored let gridSize: () -> CGSize
    @ObservationIgnored private let onSave: (ControlRoomGridShape) -> Void
    @ObservationIgnored private let onDelete: () -> Void
    @ObservationIgnored private let first: ControlRoomGridShape
    /// Someone set the columns' widths, or the rows' heights, here: they are kept.
    @ObservationIgnored private var hasDraggedLines = false

    init(
        shape: ControlRoomGridShape, editing: String?, leaving: @escaping (ControlRoomGridShape) -> Int,
        gridSize: @escaping () -> CGSize = { CGSize(width: 1144, height: 736) },
        onSave: @escaping (ControlRoomGridShape) -> Void = { _ in }, onDelete: @escaping () -> Void = {}
    ) {
        (self.shape, self.editing, self.leaving, first) = (shape, editing, leaving, shape)
        (self.gridSize, self.onSave, self.onDelete) = (gridSize, onSave, onDelete)
    }

    var isEditing: Bool { editing != nil }
    /// There is something a slip would lose.
    var isChanged: Bool { shape != first }

    func save() { onSave(shape) }
    func delete() { onDelete() }

    /// Makes it of columns or of rows: the panes in each stay up to that way's limits, all sizes are equal again.
    func turn(_ axis: ControlRoomGridShape.Axis) {
        guard axis != shape.axis else { return }
        let counts = shape.counts.prefix(Shape.lineLimit(axis)).map { min($0, Shape.paneLimit(axis)) }
        change(to: .equal(axis, counts))
        hasDraggedLines = false
    }

    func canAddPane(to line: Int) -> Bool { shape(adding: 1, to: line) != nil }
    func addPane(to line: Int) { change(to: shape(adding: 1, to: line)) }
    func canTakePane(from line: Int) -> Bool { shape(adding: -1, to: line) != nil }
    /// The last one takes its column or row along; the others grow in proportion.
    func takePane(from line: Int) { change(to: shape(adding: -1, to: line)) }

    var canAddLine: Bool { withNewLine != nil }
    /// One more, as wide or high as an equal share. Without the room for so many `drawsEqual` says they are drawn equal, and
    /// a new grid takes that over: saved in proportion, it would show other sizes in a larger window than the card did. Sizes
    /// set here, or saved with the grid that is edited, stay.
    func addLine(drawsEqual: (ControlRoomGridShape) -> Bool = { _ in false }) {
        guard var next = withNewLine else { return }
        if !isEditing, !hasDraggedLines, drawsEqual(next) {
            let lines = next.lines.map { Shape.Line(share: 1 / Double(next.lines.count), panes: $0.panes) }
            next = Shape(axis: next.axis, lines: lines) ?? next
        }
        change(to: next)
    }

    /// A border was dragged. One of another form is a drag the grid changed under.
    func resize(to shape: ControlRoomGridShape) {
        guard shape.hasForm(of: self.shape) else { return }
        if shape.lines.map(\.share) != self.shape.lines.map(\.share) { hasDraggedLines = true }
        self.shape = shape
    }

    var note: String { ControlRoomText.ownGridNote(panes: shape.paneCount, leaving: leaving(shape)) }

    /// `nil`, past a limit, changes nothing.
    private func change(to next: ControlRoomGridShape?) {
        if let next { shape = next }
    }

    /// With so many panes more in `line`, all equal there, the others as they are; `nil` past a limit, or without that line.
    private func shape(adding change: Int, to line: Int) -> ControlRoomGridShape? {
        var lines = shape.lines
        guard lines.indices.contains(line) else { return nil }
        let panes = lines[line].panes.count + change
        if panes == 0 {
            let left = 1 - lines.remove(at: line).share
            for index in lines.indices { lines[index].share /= left }
        } else {
            lines[line].panes = Array(repeating: 1 / Double(panes), count: panes)
        }
        return ControlRoomGridShape(axis: shape.axis, lines: lines)
    }

    /// With one more column or row, of one pane and an equal share; the others give it in proportion.
    private var withNewLine: ControlRoomGridShape? {
        let share = 1 / Double(shape.lines.count + 1)
        let lines = shape.lines.map { Shape.Line(share: $0.share * (1 - share), panes: $0.panes) }
        return ControlRoomGridShape(axis: shape.axis, lines: lines + [Shape.Line(share: share, panes: [1])])
    }
}
