import AppKit
import SwiftTerm
import Testing
@testable import Workdeck

/// The shape every layout stands on (control room pane sizes spec §1, §4, §6).
@MainActor
struct ControlRoomGridShapeTests {
    private typealias Shape = ControlRoomGridShape

    private static let smallest = CGSize(width: 300, height: 200)

    private func expect(_ frames: [CGRect], _ expected: [CGRect], sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(frames.count == expected.count, sourceLocation: sourceLocation)
        for (frame, wanted) in zip(frames, expected) {
            let isClose = abs(frame.minX - wanted.minX) < 0.001 && abs(frame.minY - wanted.minY) < 0.001
                && abs(frame.width - wanted.width) < 0.001 && abs(frame.height - wanted.height) < 0.001
            #expect(isClose, "\(frame) is not \(wanted)", sourceLocation: sourceLocation)
        }
    }

    private func places(_ axis: Shape.Axis, _ counts: [Int]) throws -> [[Int]] {
        let shape = try #require(Shape.equal(axis, counts))
        return (0..<shape.paneCount).map { [shape.place(of: $0).line, shape.place(of: $0).pane] }
    }

    @Test func equalSharesAreTodaysPanes() {
        let bounds = CGRect(x: 10, y: 20, width: 1000, height: 700)
        func frames(_ layout: ControlRoomGridLayout) -> [CGRect] { layout.shape.frames(in: bounds, smallest: Self.smallest) }
        expect(frames(.twoByOne), [
            CGRect(x: 10, y: 20, width: 496, height: 700), CGRect(x: 514, y: 20, width: 496, height: 700),
        ])
        expect(frames(.oneAndTwo), [
            CGRect(x: 10, y: 20, width: 496, height: 700), CGRect(x: 514, y: 20, width: 496, height: 346),
            CGRect(x: 514, y: 374, width: 496, height: 346),
        ])
        expect(frames(.twoByTwo), [
            CGRect(x: 10, y: 20, width: 496, height: 346), CGRect(x: 514, y: 20, width: 496, height: 346),
            CGRect(x: 10, y: 374, width: 496, height: 346), CGRect(x: 514, y: 374, width: 496, height: 346),
        ])
        expect(frames(.threeByTwo), [
            CGRect(x: 10, y: 20, width: 328, height: 346), CGRect(x: 346, y: 20, width: 328, height: 346),
            CGRect(x: 682, y: 20, width: 328, height: 346), CGRect(x: 10, y: 374, width: 328, height: 346),
            CGRect(x: 346, y: 374, width: 328, height: 346), CGRect(x: 682, y: 374, width: 328, height: 346),
        ])
    }

    @Test func rowsAreColumnsTurned() throws {
        let shape = try #require(Shape.equal(.rows, [1, 3]))
        expect(shape.frames(in: CGRect(x: 0, y: 0, width: 1000, height: 700), smallest: Self.smallest), [
            CGRect(x: 0, y: 0, width: 1000, height: 346), CGRect(x: 0, y: 354, width: 328, height: 346),
            CGRect(x: 336, y: 354, width: 328, height: 346), CGRect(x: 672, y: 354, width: 328, height: 346),
        ])
    }

    @Test func numbersGoByLinesOrAcross() throws {
        #expect(try places(.columns, [1, 2, 1]) == [[0, 0], [1, 0], [1, 1], [2, 0]])
        #expect(try places(.columns, [2, 2, 2]) == [[0, 0], [1, 0], [2, 0], [0, 1], [1, 1], [2, 1]])
        #expect(try places(.rows, [2, 2]) == [[0, 0], [0, 1], [1, 0], [1, 1]])
    }

    @Test func aSmallWindowKeepsTheShares() throws {
        let shape = try #require(Shape(axis: .columns, lines: [
            .init(share: 0.5, panes: [0.7, 0.3]), .init(share: 0.5, panes: [0.5, 0.5]),
        ]))
        let large = CGRect(x: 0, y: 0, width: 1008, height: 708)
        let small = CGRect(x: 0, y: 0, width: 1008, height: 508)
        let before = shape.frames(in: large, smallest: Self.smallest)
        expect([before[0], before[2]], [CGRect(x: 0, y: 0, width: 500, height: 490), CGRect(x: 0, y: 498, width: 500, height: 210)])

        let held = shape.frames(in: small, smallest: Self.smallest)
        expect([held[0], held[2]], [CGRect(x: 0, y: 0, width: 500, height: 300), CGRect(x: 0, y: 308, width: 500, height: 200)])
        #expect(shape.canResize(panesOf: 0, in: small, smallest: Self.smallest))
        // A drag there starts from the panes as they are, with nothing held.
        expect(shape.asDrawn(in: small, smallest: Self.smallest).frames(in: small, smallest: .zero), held)

        #expect(shape.lines[0].panes == [0.7, 0.3])
        #expect(shape.frames(in: large, smallest: Self.smallest) == before)
        #expect(shape.asDrawn(in: large, smallest: Self.smallest) == shape)
    }

    /// What the smallest pane is given can put the next one under the smallest size too.
    @Test func noPaneIsUnderTheSmallest() throws {
        let shape = try #require(Shape(axis: .columns, lines: [.init(share: 1, panes: [0.05, 0.3, 0.65])]))
        expect(shape.frames(in: CGRect(x: 0, y: 0, width: 500, height: 716), smallest: Self.smallest), [
            CGRect(x: 0, y: 0, width: 500, height: 200), CGRect(x: 0, y: 208, width: 500, height: 200),
            CGRect(x: 0, y: 416, width: 500, height: 300),
        ])
    }

    @Test func tooSmallForAllIsEqual() throws {
        let shape = try #require(Shape(axis: .columns, lines: [
            .init(share: 0.6, panes: [0.7, 0.3]), .init(share: 0.4, panes: [1]),
        ]))
        let bounds = CGRect(x: 0, y: 0, width: 1008, height: 398)
        let frames = shape.frames(in: bounds, smallest: Self.smallest)
        #expect(frames[0].height == 195 && frames[1].height == 195)
        #expect(!shape.canResize(panesOf: 0, in: bounds, smallest: Self.smallest))
        // The widths have the room, and a column of one pane has no border.
        #expect(frames[0].width == 600)
        #expect(shape.canResize(lineBordersIn: bounds, smallest: Self.smallest))
        #expect(!shape.canResize(panesOf: 1, in: CGRect(x: 0, y: 0, width: 1008, height: 708), smallest: Self.smallest))
        #expect(!shape.canResize(lineBordersIn: CGRect(x: 0, y: 0, width: 600, height: 708), smallest: Self.smallest))
    }

    @Test(arguments: [
        (.columns, [[1]]), (.columns, []), (.columns, [[1], []]),
        (.columns, [[0.5, 0.5], [0.5, 0.5], [0.5, 0.5], [1]]),
        (.columns, [[1], [1], [1], [1], [1]]), (.rows, [[1], [1], [1], [1]]),
        (.columns, [[0.25, 0.25, 0.25, 0.25]]), (.columns, [[1, 0]]), (.columns, [[.nan, 0.5]]), (.columns, [[0.5, 0.4]]),
    ] as [(ControlRoomGridShape.Axis, [[Double]])])
    func whatIsNoShape(axis: ControlRoomGridShape.Axis, panes: [[Double]]) {
        #expect(Shape(axis: axis, lines: panes.map { .init(share: 1 / Double(panes.count), panes: $0) }) == nil)
    }

    /// The lines' own shares are checked as the panes' are.
    @Test(arguments: [[1, 0], [.infinity, 0.5], [1.5, -0.5], [0.5, 0.4]] as [[Double]])
    func whatIsNoShareOfTheGrid(shares: [Double]) {
        #expect(Shape(axis: .columns, lines: shares.map { .init(share: $0, panes: [1]) }) == nil)
    }

    @Test func labels() throws {
        #expect(ControlRoomGridLayout.fixed.map(\.label) == ["2×1", "1 + 2", "2×2", "3×2"])
        #expect(ControlRoomGridLayout.own(try #require(.equal(.columns, [1, 2, 1]))).label == "Columns of 1, 2 and 1 panes")
        #expect(ControlRoomGridLayout.own(try #require(.equal(.rows, [1, 3]))).label == "Rows of 1 and 3 panes")
        #expect(ControlRoomGridLayout.own(try #require(.equal(.rows, [3]))).label == "Row of 3 panes")
    }

    @Test func anOwnGridHasAnIdentifierOfItsOwn() {
        let first = ControlRoomGridLayout.own(ControlRoomGridLayout.twoByTwo.shape)
        #expect(first.isOwn && first.id != ControlRoomGridLayout.own(first.shape).id)
        #expect(!ControlRoomGridLayout.twoByTwo.isOwn)
    }

    /// The smallest pane's terminal has just the text it is worked out from.
    @Test func theSmallestPaneHoldsItsText() {
        let pane = ControlRoomPaneMetrics.smallestPane
        let terminal = ControlRoomTerminal()
        terminal.setFrameSize(CGSize(
            width: pane.width - 2 * ControlRoomPaneMetrics.terminalHorizontal,
            height: pane.height - 2 * ControlRoomPaneMetrics.terminalVertical - ControlRoomPaneMetrics.headerHeight
        ))
        #expect(terminal.terminalDimensions.cols == ControlRoomPaneMetrics.smallestColumns)
        #expect(terminal.terminalDimensions.rows == ControlRoomPaneMetrics.smallestRows)
    }
}
