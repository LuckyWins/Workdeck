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

    init(shape: ControlRoomGridShape, editing: String?, leaving: @escaping (ControlRoomGridShape) -> Int) {
        (self.shape, self.editing, self.leaving) = (shape, editing, leaving)
    }

    var isEditing: Bool { editing != nil }

    /// Makes it of columns or of rows: the panes in each stay up to that way's limits, all sizes are equal again.
    func turn(_ axis: ControlRoomGridShape.Axis) {
        guard axis != shape.axis else { return }
        let counts = shape.counts.prefix(Shape.lineLimit(axis)).map { min($0, Shape.paneLimit(axis)) }
        change(to: .equal(axis, counts))
    }

    func canAddPane(to line: Int) -> Bool { shape(with: shape.lines[line].panes.count + 1, in: line) != nil }
    func addPane(to line: Int) { change(to: shape(with: shape.lines[line].panes.count + 1, in: line)) }
    func canTakePane(from line: Int) -> Bool { shape(with: shape.lines[line].panes.count - 1, in: line) != nil }
    /// The last one takes its column or row along; the others grow in proportion.
    func takePane(from line: Int) { change(to: shape(with: shape.lines[line].panes.count - 1, in: line)) }

    var canAddLine: Bool { withNewLine != nil }
    func addLine() { change(to: withNewLine) }

    /// A border was dragged. One of another form is a drag the grid changed under.
    func resize(to shape: ControlRoomGridShape) {
        guard shape.hasForm(of: self.shape) else { return }
        self.shape = shape
    }

    var note: String { ControlRoomText.ownGridNote(panes: shape.paneCount, leaving: leaving(shape)) }

    /// `nil`, past a limit, changes nothing.
    private func change(to next: ControlRoomGridShape?) {
        if let next { shape = next }
    }

    /// `line` with so many equal panes, the others as they are; `nil` past a limit.
    private func shape(with panes: Int, in line: Int) -> ControlRoomGridShape? {
        var lines = shape.lines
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
