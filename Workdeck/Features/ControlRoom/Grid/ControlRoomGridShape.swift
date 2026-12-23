import CoreGraphics

/// How a grid is made (control room pane sizes spec §1): columns of panes, or rows of panes, each with its share of the
/// grid and its panes' shares of it. The shares are what the user set; a window too small for one of them draws that
/// pane at the smallest size and leaves the shares alone, so a larger window brings them back (§4).
nonisolated struct ControlRoomGridShape: Equatable, Sendable {
    enum Axis: String, Sendable { case columns, rows }

    /// A column of panes, or a row: its share of the grid, and its panes' shares of it.
    struct Line: Equatable, Sendable {
        var share: Double
        var panes: [Double]
    }

    static let paneLimits = 2...6
    /// The gap between panes, taken off before the rest is shared.
    static let spacing: CGFloat = 8

    let axis: Axis
    let lines: [Line]

    /// `nil` past a limit, for a share that is not finite and above zero, or a sum more than 0.001 from 1.
    init?(axis: Axis, lines: [Line]) {
        guard (1...Self.lineLimit(axis)).contains(lines.count),
              lines.allSatisfy({ $0.panes.count <= Self.paneLimit(axis) }),
              Self.paneLimits.contains(lines.reduce(0) { $0 + $1.panes.count }),
              Self.areShares(lines.map(\.share)), lines.allSatisfy({ Self.areShares($0.panes) })
        else { return nil }
        self.init(checked: axis, lines)
    }

    private init(checked axis: Axis, _ lines: [Line]) {
        self.axis = axis
        self.lines = lines
    }

    /// Lines of so many panes each, all of one size; `nil` past a limit.
    static func equal(_ axis: Axis, _ counts: [Int]) -> ControlRoomGridShape? {
        guard counts.allSatisfy({ $0 > 0 }) else { return nil }
        return ControlRoomGridShape(axis: axis, lines: counts.map {
            Line(share: 1 / Double(counts.count), panes: equalShares($0))
        })
    }

    static func lineLimit(_ axis: Axis) -> Int { axis == .columns ? 4 : 3 }

    /// The most panes in one line.
    static func paneLimit(_ axis: Axis) -> Int { axis == .columns ? 3 : 4 }

    var counts: [Int] { lines.map(\.panes.count) }
    var paneCount: Int { counts.reduce(0, +) }

    /// What it is made of: "Columns of 1, 2 and 1 panes", "Rows of 1 and 3 panes"; a single line is "Row of 3 panes".
    var label: String {
        let numbers = counts.map(String.init)
        let name = axis == .columns ? "Column" : "Row"
        guard numbers.count > 1 else { return "\(name) of \(numbers[0]) panes" }
        return "\(name)s of \(numbers.dropLast().joined(separator: ", ")) and \(numbers[numbers.count - 1]) panes"
    }

    /// Which line and pane slot `slot` (from 0) is: line by line, but across columns that all have the same number of
    /// panes, as 2×2 and 3×2 are numbered (§6).
    func place(of slot: Int) -> (line: Int, pane: Int) {
        let counts = counts
        if axis == .columns, Set(counts).count == 1 {
            return (slot % counts.count, slot / counts.count)
        }
        var line = 0
        var pane = slot
        while line < counts.count - 1, pane >= counts[line] {
            pane -= counts[line]
            line += 1
        }
        return (line, pane)
    }

    /// By slot, `spacing` between them. A pane whose share is under `smallest` is drawn at it, and the others in that
    /// direction give the room; without room for all of them they are equal (§4).
    func frames(in bounds: CGRect, smallest: CGSize) -> [CGRect] {
        let isColumns = axis == .columns
        let along = Self.spans(
            lines.map(\.share), from: isColumns ? bounds.minX : bounds.minY, length: lineLength(bounds), smallest: lineLength(smallest)
        )
        let across = lines.map {
            Self.spans($0.panes, from: isColumns ? bounds.minY : bounds.minX, length: paneLength(bounds), smallest: paneLength(smallest))
        }
        return (0..<paneCount).map { slot in
            let (line, pane) = place(of: slot)
            let (lineSpan, paneSpan) = (along[line], across[line][pane])
            return isColumns
                ? CGRect(x: lineSpan.start, y: paneSpan.start, width: lineSpan.length, height: paneSpan.length)
                : CGRect(x: paneSpan.start, y: lineSpan.start, width: paneSpan.length, height: lineSpan.length)
        }
    }

    /// Whether the borders between the lines have the room to move.
    func canResize(lineBordersIn bounds: CGRect, smallest: CGSize) -> Bool {
        lines.count > 1 && Self.hasRoom(for: lines.count, in: lineLength(bounds), smallest: lineLength(smallest))
    }

    /// Whether the borders inside `line` have the room to move.
    func canResize(panesOf line: Int, in bounds: CGRect, smallest: CGSize) -> Bool {
        let count = lines[line].panes.count
        return count > 1 && Self.hasRoom(for: count, in: paneLength(bounds), smallest: paneLength(smallest))
    }

    /// The shares that draw `frames` as they are now: where a drag begins.
    func asDrawn(in bounds: CGRect, smallest: CGSize) -> ControlRoomGridShape {
        let shares = Self.drawn(lines.map(\.share), in: lineLength(bounds), smallest: lineLength(smallest))
        return ControlRoomGridShape(checked: axis, zip(lines, shares).map { line, share in
            Line(share: share, panes: Self.drawn(line.panes, in: paneLength(bounds), smallest: paneLength(smallest)))
        })
    }

    /// Whether `other` has the same lines of as many panes: only the sizes may differ.
    func hasForm(of other: ControlRoomGridShape) -> Bool {
        axis == other.axis && counts == other.counts
    }

    // MARK: Stored

    /// Its form in `UserDefaults`: `["axis": String, "lines": [["share": Double, "panes": [Double]]]]`.
    var stored: [String: Any] {
        ["axis": axis.rawValue, "lines": lines.map { ["share": $0.share, "panes": $0.panes] as [String: Any] }]
    }

    /// `nil` for what is not that form, and for what is no shape.
    init?(stored: Any?) {
        guard let form = stored as? [String: Any],
              let axis = (form["axis"] as? String).flatMap(Axis.init(rawValue:)),
              let entries = form["lines"] as? [[String: Any]]
        else { return nil }
        let lines = entries.compactMap { entry -> Line? in
            guard let share = entry["share"] as? Double, let panes = entry["panes"] as? [Double] else { return nil }
            return Line(share: share, panes: panes)
        }
        guard lines.count == entries.count else { return nil }
        self.init(axis: axis, lines: lines)
    }

    // MARK: One direction

    /// The direction the lines share: the width for columns, the height for rows.
    private func lineLength(_ size: CGSize) -> CGFloat { axis == .columns ? size.width : size.height }
    private func lineLength(_ bounds: CGRect) -> CGFloat { lineLength(bounds.size) }
    /// The direction the panes of a line share.
    private func paneLength(_ size: CGSize) -> CGFloat { axis == .columns ? size.height : size.width }
    private func paneLength(_ bounds: CGRect) -> CGFloat { paneLength(bounds.size) }

    private static func equalShares(_ count: Int) -> [Double] {
        Array(repeating: 1 / Double(count), count: count)
    }

    private static func areShares(_ shares: [Double]) -> Bool {
        shares.allSatisfy { $0.isFinite && $0 > 0 } && abs(shares.reduce(0, +) - 1) <= 0.001
    }

    /// What is left for `count` panes once the gaps are taken off.
    private static func room(for count: Int, in length: CGFloat) -> CGFloat {
        max(0, length - spacing * CGFloat(count - 1))
    }

    private static func hasRoom(for count: Int, in length: CGFloat, smallest: CGFloat) -> Bool {
        room(for: count, in: length) > smallest * CGFloat(count)
    }

    private static func drawn(_ shares: [Double], in length: CGFloat, smallest: CGFloat) -> [Double] {
        guard hasRoom(for: shares.count, in: length, smallest: smallest) else { return equalShares(shares.count) }
        let least = Double(smallest / room(for: shares.count, in: length))
        var drawn = shares
        var free = Array(shares.indices)
        // What one pane is given is taken from the others, which can put another one under the smallest: until none is.
        while true {
            let left = 1 - least * Double(shares.count - free.count)
            let total = free.reduce(0) { $0 + shares[$1] }
            for index in free { drawn[index] = shares[index] / total * left }
            let short = free.filter { drawn[$0] < least }
            if short.isEmpty { return drawn }
            for index in short { drawn[index] = least }
            free.removeAll(where: short.contains)
        }
    }

    private static func spans(_ shares: [Double], from start: CGFloat, length: CGFloat, smallest: CGFloat) -> [(start: CGFloat, length: CGFloat)] {
        let room = room(for: shares.count, in: length)
        var next = start
        return drawn(shares, in: length, smallest: smallest).map { share in
            let span = (start: next, length: room * CGFloat(share))
            next += span.length + spacing
            return span
        }
    }
}
