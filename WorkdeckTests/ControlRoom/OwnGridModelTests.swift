import Testing
@testable import Workdeck

/// What the card that builds a grid does to it (pane sizes spec §6).
@MainActor
struct OwnGridModelTests {
    private typealias Shape = ControlRoomGridShape

    private func model(_ shape: Shape, editing: String? = nil, leaving: Int = 0) -> OwnGridModel {
        OwnGridModel(shape: shape, editing: editing) { _ in leaving }
    }

    private func model(_ axis: Shape.Axis, _ counts: [Int]) throws -> OwnGridModel {
        model(try #require(.equal(axis, counts)))
    }

    /// 0V's: columns of 1, 2 and 1.
    private func drawn() throws -> Shape {
        try #require(Shape(axis: .columns, lines: [
            .init(share: 0.36, panes: [1]), .init(share: 0.36, panes: [0.62, 0.38]), .init(share: 0.28, panes: [1]),
        ]))
    }

    private func isNear(_ a: [Double], _ b: [Double]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 0.0001 }
    }

    @Test func addingEvensOnlyItsLine() throws {
        let model = model(try #require(Shape(axis: .columns, lines: [
            .init(share: 0.3, panes: [0.7, 0.3]), .init(share: 0.7, panes: [0.2, 0.8]),
        ])))
        model.addPane(to: 0)
        #expect(model.shape.counts == [3, 2])
        #expect(isNear(model.shape.lines[0].panes, [1.0 / 3, 1.0 / 3, 1.0 / 3]))
        #expect(isNear(model.shape.lines[1].panes, [0.2, 0.8]) && isNear(model.shape.lines.map(\.share), [0.3, 0.7]))
        // Taking one does the same.
        model.takePane(from: 1)
        #expect(model.shape.counts == [3, 1] && isNear(model.shape.lines.map(\.share), [0.3, 0.7]))
    }

    @Test func aNewLineTakesAnEqualShare() throws {
        let model = model(try drawn())
        model.addLine()
        #expect(model.shape.counts == [1, 2, 1, 1])
        #expect(isNear(model.shape.lines.map(\.share), [0.27, 0.27, 0.21, 0.25]))
        #expect(isNear(model.shape.lines[1].panes, [0.62, 0.38]))
    }

    @Test func takingTheLastPaneTakesTheLine() throws {
        let model = model(try drawn())
        model.takePane(from: 0)
        #expect(model.shape.counts == [2, 1])
        #expect(isNear(model.shape.lines.map(\.share), [0.36 / 0.64, 0.28 / 0.64]))
        #expect(isNear(model.shape.lines[0].panes, [0.62, 0.38]))
        // Down to one column of two, which keeps both.
        model.takePane(from: 1)
        #expect(model.shape.counts == [2] && !model.canTakePane(from: 0) && model.canAddPane(to: 0) && model.canAddLine)
    }

    /// Two to six panes, up to 4 columns of up to 3, or up to 3 rows of up to 4. A step that would pass one does nothing.
    @Test func theLimits() throws {
        func expect(_ axis: Shape.Axis, _ counts: [Int], adds: [Bool], takes: Bool, line: Bool) throws {
            let model = try model(axis, counts)
            let before = model.shape
            #expect(counts.indices.map(model.canAddPane) == adds && model.canAddLine == line, "\(axis) \(counts)")
            for index in counts.indices {
                #expect(model.canTakePane(from: index) == takes, "\(axis) \(counts)")
                if !adds[index] { model.addPane(to: index) }
                if !takes { model.takePane(from: index) }
            }
            if !line { model.addLine() }
            #expect(model.shape == before, "\(axis) \(counts)")
        }
        try expect(.columns, [1, 1], adds: [true, true], takes: false, line: true)
        try expect(.rows, [2], adds: [true], takes: false, line: true)
        try expect(.columns, [3, 1], adds: [false, true], takes: true, line: true)
        try expect(.rows, [4, 1], adds: [false, true], takes: true, line: true)
        try expect(.columns, [1, 1, 1, 1], adds: [true, true, true, true], takes: true, line: false)
        try expect(.rows, [1, 1, 1], adds: [true, true, true], takes: true, line: false)
        try expect(.columns, [2, 2, 2], adds: [false, false, false], takes: true, line: false)
        try expect(.rows, [3, 3], adds: [false, false], takes: true, line: false)
    }

    @Test func turningKeepsTheCountsUpToTheLimit() throws {
        func turned(_ axis: Shape.Axis, _ counts: [Int]) throws -> Shape {
            let model = try model(axis, counts)
            model.turn(axis == .columns ? .rows : .columns)
            return model.shape
        }
        #expect(try turned(.columns, [3, 1, 1]) == .equal(.rows, [3, 1, 1]))
        #expect(try turned(.rows, [3, 1, 1]) == .equal(.columns, [3, 1, 1]))
        #expect(try turned(.columns, [1, 1, 1, 1]) == .equal(.rows, [1, 1, 1]))
        #expect(try turned(.columns, [1, 1, 1, 3]) == .equal(.rows, [1, 1, 1]))
        #expect(try turned(.rows, [4, 2]) == .equal(.columns, [3, 2]))
        #expect(try turned(.rows, [4]) == .equal(.columns, [3]))
        // Every grid there can be stays one.
        for axis in [Shape.Axis.columns, .rows] {
            for code in 0..<625 {
                let counts = [code / 125, code / 25 % 5, code / 5 % 5, code % 5].filter { $0 > 0 }
                guard Shape.equal(axis, counts) != nil else { continue }
                #expect(try Shape.paneLimits.contains(turned(axis, counts).paneCount) && turned(axis, counts).axis != axis, "\(axis) \(counts)")
            }
        }
        // The way it is made already: nothing, its sizes included.
        let same = model(try drawn())
        same.turn(.columns)
        #expect(try same.shape == drawn())
    }

    @Test func aDragSetsTheSizes() throws {
        let model = try model(.columns, [1, 2, 1])
        model.resize(to: try drawn())
        #expect(try model.shape == drawn())
        // One the grid changed under is of another form.
        model.resize(to: try #require(.equal(.columns, [1, 1])))
        #expect(try model.shape == drawn())
    }

    @Test func theNotes() throws {
        let shape = try drawn()
        #expect(model(shape).note == "4 of 6 panes" && !model(shape).isEditing)
        #expect(model(shape, editing: "own-1").isEditing)
        // Asked for the grid as it is now.
        let model = OwnGridModel(shape: shape, editing: nil) { max(0, 4 - $0.paneCount) }
        model.takePane(from: 0)
        #expect(model.note == "3 of 6 panes · 1 chat leaves the screen and keeps running")
        model.takePane(from: 0)
        #expect(model.note == "2 of 6 panes · 2 chats leave the screen and keep running")
    }
}
