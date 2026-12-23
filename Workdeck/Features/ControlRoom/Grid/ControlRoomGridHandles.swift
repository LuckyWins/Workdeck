import CoreGraphics

/// A border between two of a grid's panes, or between two of its columns or rows, and so all their panes.
nonisolated enum ControlRoomGridBorder: Hashable, Sendable {
    /// Between lines `i` and `i + 1`.
    case between(Int)
    /// Between panes `pane` and `pane + 1` of a line.
    case inside(line: Int, pane: Int)
}

/// What a drag takes hold of: one border; or, where they meet, a `between` first with one `inside` (a T) or two (a cross).
nonisolated struct ControlRoomGridHandle: Hashable, Sendable {
    let borders: [ControlRoomGridBorder]
}

/// A grid's borders and crossings as it is drawn, and what a drag, a double-click or a step does to its shape (control
/// room pane sizes spec §2). Made as a drag begins and kept until it ends. What a change does not touch keeps its shares,
/// also where the window is too small to draw them (§4).
nonisolated struct ControlRoomGridHandles {
    private static let markWidth: CGFloat = 2
    /// Borders less than a pixel apart look like one, and move as one.
    private static let sameHeight: CGFloat = 0.5

    /// Crossings first: they win over the borders under them. None for borders that cannot move. What a crossing's area
    /// covers of the panes' corners is still the panes' (`handle(at:)`).
    let all: [(handle: ControlRoomGridHandle, area: CGRect)]

    private let shape: ControlRoomGridShape
    private let bounds: CGRect
    /// The lines side by side, and the panes of each.
    private let lines: Track
    private let panes: [Track]

    init(shape: ControlRoomGridShape, bounds: CGRect, smallest: CGSize, crossing: CGFloat = 20) {
        self.shape = shape
        self.bounds = bounds
        let drawn = shape.asDrawn(in: bounds, smallest: smallest).lines
        let horizontal = (start: bounds.minX, length: bounds.width, smallest: smallest.width)
        let vertical = (start: bounds.minY, length: bounds.height, smallest: smallest.height)
        let (along, across) = shape.axis == .columns ? (horizontal, vertical) : (vertical, horizontal)
        let lines = Track(
            shares: drawn.map(\.share), start: along.start, length: along.length, smallest: along.smallest,
            canMove: shape.canResize(lineBordersIn: bounds, smallest: smallest)
        )
        let panes = drawn.indices.map { line in
            Track(shares: drawn[line].panes, start: across.start, length: across.length, smallest: across.smallest,
                  canMove: shape.canResize(panesOf: line, in: bounds, smallest: smallest))
        }
        self.lines = lines
        self.panes = panes

        let spacing = ControlRoomGridShape.spacing
        var crossings: [(handle: ControlRoomGridHandle, area: CGRect)] = []
        var borders: [(handle: ControlRoomGridHandle, area: CGRect)] = []
        for index in lines.borders {
            let border = ControlRoomGridBorder.between(index)
            let center = lines.center(index)
            for meeting in Self.meetings(panes, at: index) {
                crossings.append((
                    ControlRoomGridHandle(borders: [border] + meeting.borders),
                    Self.rect(shape.axis, along: Self.span(center, crossing), across: Self.span(meeting.center, crossing))
                ))
            }
            borders.append((ControlRoomGridHandle(borders: [border]),
                            Self.rect(shape.axis, along: Self.span(center, spacing), across: (across.start, across.length))))
        }
        for line in panes.indices {
            for pane in panes[line].borders {
                borders.append((ControlRoomGridHandle(borders: [.inside(line: line, pane: pane)]),
                                Self.rect(shape.axis, along: lines.span(line), across: Self.span(panes[line].center(pane), spacing))))
            }
        }
        all = crossings + borders
    }

    /// Only in a gap, at no point of a pane. Of two crossings that lie over each other, the one whose middle is nearer.
    func handle(at point: CGPoint) -> ControlRoomGridHandle? {
        let hits = all.filter { $0.area.contains(point) }
        guard hits.contains(where: { $0.handle.borders.count == 1 }) else { return nil }
        func distance(_ area: CGRect) -> CGFloat { hypot(area.midX - point.x, area.midY - point.y) }
        return hits.filter { $0.handle.borders.count > 1 }.min { distance($0.area) < distance($1.area) }?.handle
            ?? hits.first?.handle
    }

    /// The gaps cut up by what is taken there, for the pointer: the crossings, and the borders without them.
    var pointerAreas: [(area: CGRect, handle: ControlRoomGridHandle)] {
        let crossings = all.filter { $0.handle.borders.count > 1 }
        return all.filter { $0.handle.borders.count == 1 }.flatMap { border, area in
            let isWide = area.width > area.height
            let cuts = crossings.map { (area: $0.area.intersection(area), handle: $0.handle) }.filter { !$0.area.isEmpty }
                .sorted { isWide ? $0.area.minX < $1.area.minX : $0.area.minY < $1.area.minY }
            var pieces = cuts
            var rest = area
            for cut in cuts {
                let edge: CGRectEdge = isWide ? .minXEdge : .minYEdge
                func distance(to end: CGFloat) -> CGFloat { max(0, end - (isWide ? rest.minX : rest.minY)) }
                pieces.append((rest.divided(atDistance: distance(to: isWide ? cut.area.minX : cut.area.minY), from: edge).slice, border))
                rest = rest.divided(atDistance: distance(to: isWide ? cut.area.maxX : cut.area.maxY), from: edge).remainder
            }
            return (pieces + [(rest, border)]).filter { !$0.area.isEmpty }
        }
    }

    /// How far along the grid, or its line, a border is, from 0 to 1.
    func position(of border: ControlRoomGridBorder) -> Double {
        track(of: border).shares[...index(of: border)].reduce(0, +)
    }

    /// The lines to draw for it, 2 pt wide, and where the dot is (`nil` for a border alone). At a crossing the lines
    /// inside a column or row reach the one they meet, and lie over it there.
    func marks(of handle: ControlRoomGridHandle) -> (lines: [CGRect], dot: CGPoint?) {
        var meeting: CGFloat?
        var dot: CGPoint?
        let marks = handle.borders.map { border -> CGRect in
            switch border {
            case .between(let index):
                let center = lines.center(index)
                meeting = center
                let whole = shape.axis == .columns ? (bounds.minY, bounds.height) : (bounds.minX, bounds.width)
                return Self.rect(shape.axis, along: Self.span(center, Self.markWidth), across: whole)
            case .inside(let line, let pane):
                let center = panes[line].center(pane)
                var (start, length) = lines.span(line)
                if let meeting {
                    let end = max(start + length, meeting)
                    start = min(start, meeting)
                    length = end - start
                    dot = shape.axis == .columns ? CGPoint(x: meeting, y: center) : CGPoint(x: center, y: meeting)
                }
                return Self.rect(shape.axis, along: (start, length), across: Self.span(center, Self.markWidth))
            }
        }
        return (marks, dot)
    }

    /// From the shape as drawn when the drag began; `translation` since then. Each direction goes by itself, and one the
    /// drag is back at its start in is left as it was.
    func dragged(_ handle: ControlRoomGridHandle, by translation: CGSize) -> ControlRoomGridShape {
        let (along, across) = shape.axis == .columns
            ? (translation.width, translation.height) : (translation.height, translation.width)
        return changed(handle) { borders in
            switch borders[0] {
            case .between(let index):
                return lines.move(index, by: along, holdingAt: [lines.toMiddle(index)])
            case .inside:
                // The borders of a cross are at one height and keep it: they go as far as both can.
                let own = borders.compactMap(place(inside:))
                let center = panes[own[0].line].center(own[0].pane)
                let targets = own.flatMap { place in
                    [panes[place.line].toMiddle(place.pane)] + [place.line - 1, place.line + 1]
                        .filter { line in panes.indices.contains(line) && !own.contains { $0.line == line } }
                        .flatMap { line in panes[line].centers.map { $0 - center } }
                }
                let limits = own.map { panes[$0.line].limits($0.pane) }
                return Track.move(by: across, holdingAt: targets,
                                  within: limits.map(\.lowerBound).max()!...limits.map(\.upperBound).min()!)
            }
        }
    }

    /// Both sides of each of its borders equal.
    func evened(_ handle: ControlRoomGridHandle) -> ControlRoomGridShape {
        handle.borders.reduce(shape) { result, border in
            changed(ControlRoomGridHandle(borders: [border]), from: result) { _ in
                track(of: border).toMiddle(index(of: border))
            }
        }
    }

    /// VoiceOver's steps: `share` of what the panes on that line, or the lines, have together. It holds nowhere.
    func moved(_ border: ControlRoomGridBorder, by share: Double) -> ControlRoomGridShape {
        changed(ControlRoomGridHandle(borders: [border])) { _ in
            let track = track(of: border)
            return track.move(index(of: border), by: CGFloat(share) * track.room, holdingAt: [])
        }
    }

    // MARK: Private

    /// `from` with the borders of `handle` moved, those of one direction at a time by what `distance` says for them. The
    /// tracks that move take their shares as drawn; all others, and one that does not move, keep theirs.
    private func changed(_ handle: ControlRoomGridHandle, from shape: ControlRoomGridShape? = nil,
                         distance: ([ControlRoomGridBorder]) -> CGFloat) -> ControlRoomGridShape {
        let shape = shape ?? self.shape
        var result = shape.lines
        let borders = handle.borders.filter { track(of: $0).borders.contains(index(of: $0)) }
        for group in [borders.filter { place(inside: $0) == nil }, borders.filter { place(inside: $0) != nil }] where !group.isEmpty {
            let distance = distance(group)
            guard abs(distance) > 0.001 else { continue }
            for border in group {
                let shares = track(of: border).shares(moving: index(of: border), by: distance)
                if let place = place(inside: border) {
                    result[place.line].panes = shares
                } else {
                    for line in result.indices { result[line].share = shares[line] }
                }
            }
        }
        return ControlRoomGridShape(axis: shape.axis, lines: result) ?? shape
    }

    private func place(inside border: ControlRoomGridBorder) -> (line: Int, pane: Int)? {
        if case .inside(let line, let pane) = border { (line, pane) } else { nil }
    }

    private func track(of border: ControlRoomGridBorder) -> Track {
        place(inside: border).map { panes[$0.line] } ?? lines
    }

    private func index(of border: ControlRoomGridBorder) -> Int {
        switch border {
        case .between(let index), .inside(_, let index): index
        }
    }

    /// Where borders inside lines `index` and `index + 1` meet the one between them: those at one height together.
    private static func meetings(_ panes: [Track], at index: Int) -> [(borders: [ControlRoomGridBorder], center: CGFloat)] {
        let (before, after) = (panes[index], panes[index + 1])
        var rest = Array(after.borders)
        var meetings = before.borders.map { pane -> (borders: [ControlRoomGridBorder], center: CGFloat) in
            let own = ControlRoomGridBorder.inside(line: index, pane: pane)
            let center = before.center(pane)
            guard let match = rest.firstIndex(where: { abs(after.center($0) - center) <= sameHeight }) else { return ([own], center) }
            return ([own, .inside(line: index + 1, pane: rest.remove(at: match))], center)
        }
        meetings += rest.map { ([.inside(line: index + 1, pane: $0)], after.center($0)) }
        return meetings
    }

    private static func span(_ center: CGFloat, _ length: CGFloat) -> (start: CGFloat, length: CGFloat) {
        (center - length / 2, length)
    }

    private static func rect(_ axis: ControlRoomGridShape.Axis, along: (start: CGFloat, length: CGFloat),
                             across: (start: CGFloat, length: CGFloat)) -> CGRect {
        axis == .columns
            ? CGRect(x: along.start, y: across.start, width: along.length, height: across.length)
            : CGRect(x: across.start, y: along.start, width: across.length, height: along.length)
    }
}

nonisolated extension ControlRoomGridShape {
    /// A border's name, by the numbers the panes show: "Between panes 2 and 4", "Between columns 1 and 2".
    func label(of border: ControlRoomGridBorder) -> String {
        switch border {
        case .between(let line):
            return "Between \(axis == .columns ? "columns" : "rows") \(line + 1) and \(line + 2)"
        case .inside(let line, let pane):
            let numbers = (0..<paneCount).filter { place(of: $0).line == line }.map { $0 + 1 }
            return "Between panes \(numbers[pane]) and \(numbers[pane + 1])"
        }
    }
}

/// Panes, or lines, side by side in one direction, with their shares as drawn.
private nonisolated struct Track {
    /// How near a border holds at the next line's border or at the middle.
    private static let hold: CGFloat = 8

    let shares: [Double]
    let start: CGFloat
    /// What the gaps leave.
    let room: CGFloat
    let smallest: CGFloat
    /// The borders that can move, each by the number of the pane before it.
    let borders: Range<Int>

    init(shares: [Double], start: CGFloat, length: CGFloat, smallest: CGFloat, canMove: Bool) {
        self.shares = shares
        self.start = start
        self.smallest = smallest
        room = length - ControlRoomGridShape.spacing * CGFloat(shares.count - 1)
        borders = 0..<(canMove ? shares.count - 1 : 0)
    }

    /// Every border's place, also of those that cannot move.
    var centers: [CGFloat] { (0..<shares.count - 1).map(center) }

    /// The middle of the gap after pane `index`.
    func center(_ index: Int) -> CGFloat {
        let span = span(index)
        return span.start + span.length + ControlRoomGridShape.spacing / 2
    }

    func span(_ index: Int) -> (start: CGFloat, length: CGFloat) {
        let before = CGFloat(shares[..<index].reduce(0, +)) * room + ControlRoomGridShape.spacing * CGFloat(index)
        return (start + before, CGFloat(shares[index]) * room)
    }

    /// How far border `index` is from halfway between its neighbors, where the two beside it are equal.
    func toMiddle(_ index: Int) -> CGFloat {
        CGFloat(shares[index + 1] - shares[index]) / 2 * room
    }

    /// How far border `index` can go either way: to the smallest pane.
    func limits(_ index: Int) -> ClosedRange<CGFloat> {
        min(0, smallest - CGFloat(shares[index]) * room)...max(0, CGFloat(shares[index + 1]) * room - smallest)
    }

    func move(_ index: Int, by distance: CGFloat, holdingAt targets: [CGFloat]) -> CGFloat {
        Self.move(by: distance, holdingAt: targets, within: limits(index))
    }

    /// How far a border goes for a pointer that went `distance`: to the nearest target it is near to, all as distances
    /// from where it began, and never past `limits`.
    static func move(by distance: CGFloat, holdingAt targets: [CGFloat], within limits: ClosedRange<CGFloat>) -> CGFloat {
        guard distance != 0 else { return 0 }
        let near = targets.filter { limits.contains($0) && abs($0 - distance) <= hold }
        return near.min { abs($0 - distance) < abs($1 - distance) } ?? min(max(distance, limits.lowerBound), limits.upperBound)
    }

    func shares(moving index: Int, by distance: CGFloat) -> [Double] {
        var moved = shares
        moved[index] += Double(distance / room)
        moved[index + 1] -= Double(distance / room)
        return moved
    }
}
