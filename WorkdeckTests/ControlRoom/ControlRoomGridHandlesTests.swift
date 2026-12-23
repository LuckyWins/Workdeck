import CoreGraphics
import Testing
@testable import Workdeck

/// The grid's borders and crossings, and what a drag does to the shape (control room pane sizes spec §2, §4).
struct ControlRoomGridHandlesTests {
    private typealias Shape = ControlRoomGridShape
    private typealias Handle = ControlRoomGridHandle

    private static let bounds = CGRect(x: 0, y: 0, width: 1008, height: 708)
    private static let smallest = CGSize(width: 300, height: 200)

    private func handles(_ shape: Shape, in bounds: CGRect = bounds) -> ControlRoomGridHandles {
        ControlRoomGridHandles(shape: shape, bounds: bounds, smallest: Self.smallest)
    }

    private func columns(_ panes: [[Double]], shares: [Double]? = nil) throws -> Shape {
        try #require(Shape(axis: .columns, lines: panes.indices.map {
            .init(share: shares?[$0] ?? 1 / Double(panes.count), panes: panes[$0])
        }))
    }

    private func crossings(_ handles: ControlRoomGridHandles) -> [Handle] {
        handles.all.map(\.handle).filter { $0.borders.count > 1 }
    }

    private func isClose(_ shares: [Double], _ wanted: [Double]) -> Bool {
        shares.count == wanted.count && zip(shares, wanted).allSatisfy { abs($0 - $1) < 0.001 }
    }

    private func inside(_ line: Int, _ pane: Int = 0) -> Handle { Handle(borders: [.inside(line: line, pane: pane)]) }

    private static let cross = Handle(borders: [.between(0), .inside(line: 0, pane: 0), .inside(line: 1, pane: 0)])

    // MARK: Where they are

    @Test func everyLayoutsHandles() throws {
        func counts(_ shape: Shape) -> [Int] {
            let all = handles(shape).all.map(\.handle.borders.count)
            // Crossings come first.
            #expect(all == all.filter { $0 > 1 } + all.filter { $0 == 1 })
            return [all.filter { $0 == 1 }.count, all.filter { $0 > 1 }.count]
        }
        #expect(counts(ControlRoomGridLayout.twoByOne.shape) == [1, 0])
        #expect(counts(ControlRoomGridLayout.oneAndTwo.shape) == [2, 1])
        #expect(counts(ControlRoomGridLayout.twoByTwo.shape) == [3, 1])
        #expect(counts(ControlRoomGridLayout.threeByTwo.shape) == [5, 2])
        let uneven = try columns([[0.5, 0.5], [0.7, 0.3]])
        #expect(counts(uneven) == [3, 2])
        #expect(crossings(handles(uneven)).allSatisfy { $0.borders.count == 2 })
        #expect(crossings(handles(ControlRoomGridLayout.twoByTwo.shape)) == [Self.cross])
    }

    @Test func theGapOnly() {
        let handles = handles(ControlRoomGridLayout.twoByTwo.shape)
        #expect(handles.handle(at: CGPoint(x: 499, y: 100)) == nil)
        #expect(handles.handle(at: CGPoint(x: 501, y: 100)) == Handle(borders: [.between(0)]))
        #expect(handles.handle(at: CGPoint(x: 507, y: 100)) == Handle(borders: [.between(0)]))
        #expect(handles.handle(at: CGPoint(x: 509, y: 100)) == nil)
        #expect(handles.handle(at: CGPoint(x: 100, y: 349)) == nil)
        #expect(handles.handle(at: CGPoint(x: 100, y: 351)) == inside(0))
        #expect(handles.handle(at: CGPoint(x: 900, y: 351)) == inside(1))
        // The crossing's area is 20 pt each way around the middle of the gaps, and no point of a pane's corner.
        #expect(handles.handle(at: CGPoint(x: 495, y: 354)) == Self.cross)
        #expect(handles.handle(at: CGPoint(x: 504, y: 345)) == Self.cross)
        #expect(handles.handle(at: CGPoint(x: 495, y: 345)) == nil)
        #expect(handles.handle(at: CGPoint(x: 493, y: 354)) == inside(0))
    }

    /// The pointer changes where what a press takes does.
    @Test func thePointersAreasAreTheGaps() throws {
        for shape in [ControlRoomGridLayout.threeByTwo.shape, try columns([[0.5, 0.5], [0.51, 0.49]]), try columns([[0.5, 0.5], [0.7, 0.3]])] {
            let handles = handles(shape)
            let areas = handles.pointerAreas
            for x in stride(from: 0.5, to: 1008, by: 3) {
                for y in stride(from: 0.5, to: 708, by: 3) {
                    let point = CGPoint(x: x, y: y)
                    let taken = handles.handle(at: point)?.borders.count
                    let shown = areas.filter { $0.area.contains(point) }.map(\.handle.borders.count)
                    guard shown.isEmpty == (taken == nil), shown.allSatisfy({ ($0 > 1) == ((taken ?? 0) > 1) }) else {
                        Issue.record("at \(point) the pointer's are \(shown), taken is \(String(describing: taken))")
                        return
                    }
                }
            }
        }
    }

    /// Two Ts nearer than their areas are wide: each is reached from its own side.
    @Test func theNearerCrossingWins() throws {
        let handles = handles(try columns([[0.5, 0.5], [0.51, 0.49]]))
        #expect(handles.handle(at: CGPoint(x: 504, y: 353)) == Handle(borders: [.between(0), .inside(line: 0, pane: 0)]))
        #expect(handles.handle(at: CGPoint(x: 504, y: 362)) == Handle(borders: [.between(0), .inside(line: 1, pane: 0)]))
    }

    /// 0U′: the line runs along the border, and at a T the shorter one reaches the dot.
    @Test func marksRunThroughTheGap() throws {
        let handles = handles(try columns([[0.5, 0.5], [0.7, 0.3]]))
        let between = handles.marks(of: Handle(borders: [.between(0)]))
        #expect(between.lines == [CGRect(x: 503, y: 0, width: 2, height: 708)] && between.dot == nil)
        let alone = handles.marks(of: inside(0))
        #expect(alone.lines == [CGRect(x: 0, y: 353, width: 500, height: 2)] && alone.dot == nil)
        let meeting = handles.marks(of: Handle(borders: [.between(0), .inside(line: 1, pane: 0)]))
        #expect(meeting.lines.count == 2 && meeting.lines[0] == between.lines[0])
        let (line, dot) = (try #require(meeting.lines.last), try #require(meeting.dot))
        #expect(line.minX == 504 && line.width == 504 && abs(line.minY - 493) < 0.001 && line.height == 2)
        #expect(dot.x == 504 && abs(dot.y - 494) < 0.001)
    }

    /// In a window too low for two panes the heights cannot be dragged, the widths can.
    @Test func bordersWithoutRoomAreNotThere() {
        let shape = ControlRoomGridLayout.twoByTwo.shape
        let handles = handles(shape, in: CGRect(x: 0, y: 0, width: 1008, height: 400))
        #expect(handles.all.map(\.handle) == [Handle(borders: [.between(0)])])
        #expect(handles.dragged(inside(0), by: CGSize(width: 0, height: 50)) == shape)
        #expect(handles.moved(.inside(line: 0, pane: 0), by: 0.05) == shape)
    }

    // MARK: Dragging

    @Test func aBorderInAColumnMovesOnlyItsPanes() {
        let shape = ControlRoomGridLayout.threeByTwo.shape
        let dragged = handles(shape).dragged(inside(1), by: CGSize(width: 90, height: 70))
        #expect(isClose(dragged.lines[1].panes, [0.6, 0.4]))
        #expect(dragged.lines[0] == shape.lines[0] && dragged.lines[2] == shape.lines[2])
        #expect(dragged.lines[1].share == shape.lines[1].share)
    }

    @Test func aBorderBetweenColumnsMovesBoth() {
        let shape = ControlRoomGridLayout.twoByTwo.shape
        let dragged = handles(shape).dragged(Handle(borders: [.between(0)]), by: CGSize(width: 100, height: 90))
        #expect(isClose(dragged.lines.map(\.share), [0.6, 0.4]))
        #expect(dragged.lines.map(\.panes) == shape.lines.map(\.panes))
    }

    @Test func aCrossMovesThreeBorders() {
        let dragged = handles(ControlRoomGridLayout.twoByTwo.shape).dragged(Self.cross, by: CGSize(width: -100, height: 70))
        #expect(isClose(dragged.lines.map(\.share), [0.4, 0.6]))
        #expect(isClose(dragged.lines[0].panes, [0.6, 0.4]) && isClose(dragged.lines[1].panes, [0.6, 0.4]))
        #expect(crossings(handles(dragged)) == [Self.cross])
    }

    @Test func aTMovesTwo() throws {
        let shape = try columns([[0.5, 0.5], [0.7, 0.3]])
        let handle = Handle(borders: [.between(0), .inside(line: 1, pane: 0)])
        let dragged = handles(shape).dragged(handle, by: CGSize(width: 100, height: -70))
        #expect(isClose(dragged.lines.map(\.share), [0.6, 0.4]))
        #expect(dragged.lines[0].panes == [0.5, 0.5] && isClose(dragged.lines[1].panes, [0.6, 0.4]))
    }

    @Test func itStopsAtTheSmallest() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1008, height: 916)
        let shape = try columns([[0.3, 0.4, 0.3], [1]])
        let before = shape.frames(in: bounds, smallest: Self.smallest)
        let dragged = handles(shape, in: bounds).dragged(inside(0), by: CGSize(width: 0, height: 10_000))
        let frames = dragged.frames(in: bounds, smallest: Self.smallest)
        #expect(abs(frames[1].height - 200) < 0.001)
        #expect(abs(frames[2].minY - before[2].minY) < 0.001 && abs(frames[2].height - before[2].height) < 0.001)
        // A cross goes as far as both of its columns let it.
        let cross = handles(ControlRoomGridLayout.twoByTwo.shape).dragged(Self.cross, by: CGSize(width: 10_000, height: -10_000))
        let corner = cross.frames(in: Self.bounds, smallest: Self.smallest)
        #expect(abs(corner[1].width - 300) < 0.001 && abs(corner[0].height - 200) < 0.001 && abs(corner[1].height - 200) < 0.001)
    }

    @Test func itLinesUpWithTheNextColumn() throws {
        let shape = try columns([[0.6, 0.4], [0.4, 0.6]])
        // The borders are 140 pt apart.
        let near = handles(shape).dragged(inside(1), by: CGSize(width: 0, height: 133))
        #expect(isClose(near.lines[1].panes, [0.6, 0.4]))
        #expect(crossings(handles(near)) == [Self.cross])
        let far = handles(shape).dragged(inside(1), by: CGSize(width: 0, height: 131))
        #expect(!isClose(far.lines[1].panes, [0.6, 0.4]))
        #expect(crossings(handles(far)).count == 2)
    }

    @Test func itLinesUpWithTheMiddle() throws {
        // 70 pt from the middle; the other column's border is nowhere near.
        let heights = handles(try columns([[0.3, 0.7], [0.6, 0.4]]))
        #expect(isClose(heights.dragged(inside(1), by: CGSize(width: 0, height: -63)).lines[1].panes, [0.5, 0.5]))
        #expect(!isClose(heights.dragged(inside(1), by: CGSize(width: 0, height: -61)).lines[1].panes, [0.5, 0.5]))

        let widths = handles(try columns([[1], [1]], shares: [0.6, 0.4]))
        let between = Handle(borders: [.between(0)])
        #expect(isClose(widths.dragged(between, by: CGSize(width: -107, height: 0)).lines.map(\.share), [0.5, 0.5]))
        #expect(!isClose(widths.dragged(between, by: CGSize(width: -109, height: 0)).lines.map(\.share), [0.5, 0.5]))

        // Halfway between the borders beside it, not the middle of the column: 67.5 pt from there.
        let three = handles(try columns([[0.4, 0.25, 0.35]]), in: CGRect(x: 0, y: 0, width: 1008, height: 916))
        #expect(isClose(three.dragged(inside(0), by: CGSize(width: 0, height: -62)).lines[0].panes, [0.325, 0.325, 0.35]))
    }

    @Test func aDragStartsFromWhatIsDrawn() throws {
        // 500 pt are shared: the lower pane's 150 are drawn as 200.
        let bounds = CGRect(x: 0, y: 0, width: 1008, height: 508)
        let shape = try columns([[0.7, 0.3], [0.3, 0.7]])
        let handles = handles(shape, in: bounds)
        let dragged = handles.dragged(inside(0), by: CGSize(width: 0, height: -10))
        #expect(abs(dragged.frames(in: bounds, smallest: Self.smallest)[0].height - 290) < 0.001)
        // The column that was not dragged keeps the shares the window has no room for.
        #expect(dragged.lines[1] == shape.lines[1])
        // And so does the dragged one when nothing came of it: back where it began, or pushed on at its limit.
        #expect(handles.dragged(inside(0), by: .zero) == shape)
        #expect(handles.dragged(inside(0), by: CGSize(width: 0, height: 40)) == shape)
        let widths = handles.dragged(Handle(borders: [.between(0)]), by: CGSize(width: 50, height: 0))
        #expect(widths.lines.map(\.panes) == shape.lines.map(\.panes))
    }

    /// A border near the middle is not pulled there by a press, nor by a drag of a crossing the other way.
    @Test func aDirectionWithoutADragStays() throws {
        let shape = try columns([[0.505, 0.495], [0.8, 0.2]], shares: [0.504, 0.496])
        let handle = Handle(borders: [.between(0), .inside(line: 0, pane: 0)])
        #expect(handles(shape).dragged(handle, by: .zero) == shape)
        let sideways = handles(shape).dragged(handle, by: CGSize(width: 100, height: 0))
        #expect(sideways.lines[0].panes == [0.505, 0.495] && isClose(sideways.lines.map(\.share), [0.604, 0.396]))
    }

    // MARK: Double-click and VoiceOver

    @Test func doubleClickMakesEqual() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1008, height: 916)
        let column = handles(try columns([[0.3, 0.4, 0.3], [1]]), in: bounds).evened(inside(0))
        #expect(isClose(column.lines[0].panes, [0.35, 0.35, 0.3]))
        #expect(column.lines[0].panes[2] == 0.3)

        let cross = handles(try columns([[0.6, 0.4], [0.6, 0.4]], shares: [0.4, 0.6])).evened(Self.cross)
        #expect(isClose(cross.lines.map(\.share), [0.5, 0.5]))
        #expect(isClose(cross.lines[0].panes, [0.5, 0.5]) && isClose(cross.lines[1].panes, [0.5, 0.5]))
    }

    @Test func aStepMovesByItsShare() throws {
        let handles = handles(ControlRoomGridLayout.twoByTwo.shape)
        #expect(isClose(handles.moved(.inside(line: 0, pane: 0), by: 0.05).lines[0].panes, [0.55, 0.45]))
        #expect(isClose(handles.moved(.between(0), by: -0.05).lines.map(\.share), [0.45, 0.55]))
        // It stops where a drag does.
        #expect(isClose(handles.moved(.between(0), by: 0.5).lines.map(\.share), [0.7, 0.3]))
    }

    @Test func rowsDoTheSame() throws {
        let shape = try #require(Shape.equal(.rows, [1, 3]))
        let handles = handles(shape)
        #expect(handles.all.map(\.handle.borders.count) == [2, 2, 1, 1, 1])
        let handle = Handle(borders: [.between(0), .inside(line: 1, pane: 1)])
        // The second border of the lower row: 992 pt are shared by three.
        #expect(handles.handle(at: CGPoint(x: 673, y: 354)) == handle)
        #expect(handles.marks(of: handle).lines[0] == CGRect(x: 0, y: 353, width: 1008, height: 2))
        let dragged = handles.dragged(handle, by: CGSize(width: -20, height: 70))
        #expect(isClose(dragged.lines.map(\.share), [0.6, 0.4]))
        let (third, moved) = (1.0 / 3, 20.0 / 992)
        #expect(isClose(dragged.lines[1].panes, [third, third - moved, third + moved]))
    }
}
