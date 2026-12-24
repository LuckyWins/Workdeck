/// What the bar shows of the Mac's load (load bar spec §1, §2): the last numbers, whether they have been too high for long
/// enough to color it, the graph and who loads it most.
nonisolated struct LoadState: Equatable, Sendable, LoadUntold {
    enum Level: Int, Comparable, Sendable {
        case calm, high, critical

        static func < (one: Self, other: Self) -> Bool { one.rawValue < other.rawValue }
    }

    enum Reason: Sendable { case processor, memory }

    /// How long a load lasts before the bar is colored, and is over before it is not; also how long the last numbers stand
    /// without a new reading.
    static let hold: Duration = .seconds(10)
    /// From here on the processor is busy.
    static let highProcessor = 0.85
    static let graphBar: Duration = .seconds(6)
    static let graphBars = 40

    private struct Moment: Equatable {
        let at: ContinuousClock.Instant
        let tick: LoadTick

        var processorLevel: Level { tick.processor >= LoadState.highProcessor ? .high : .calm }
        var memoryLevel: Level {
            switch tick.pressure {
            case .enough: .calm
            case .short: .high
            case .veryShort: .critical
            }
        }
    }

    /// The last ten seconds, and the reading before them.
    private var moments: [Moment] = []
    private var bars: [(start: ContinuousClock.Instant, sum: Double, count: Int)] = []
    /// Calm or high.
    private(set) var processorLevel = Level.calm
    private(set) var memoryLevel = Level.calm

    static func == (one: Self, other: Self) -> Bool {
        one.moments == other.moments && one.graph == other.graph && one.processorLevel == other.processorLevel
            && one.memoryLevel == other.memoryLevel
    }

    mutating func take(_ tick: LoadTick, at: ContinuousClock.Instant) {
        // Nothing is known of the time between: what was before says nothing of now.
        missed(at: at)
        moments.append(Moment(at: at, tick: tick))
        while moments.count > 1, moments[1].at <= at - Self.hold { moments.removeFirst() }
        if moments[0].at <= at - Self.hold {
            processorLevel = Self.level(after: processorLevel, moments.map(\.processorLevel))
            memoryLevel = Self.level(after: memoryLevel, moments.map(\.memoryLevel))
        }

        if let bar = bars.last, at - bar.start < Self.graphBar {
            bars[bars.count - 1] = (bar.start, bar.sum + tick.processor, bar.count + 1)
        } else {
            bars = (bars + [(at, tick.processor, 1)]).suffix(Self.graphBars)
        }
    }

    /// A reading failed: the numbers stay for a while, then nothing is known.
    mutating func missed(at: ContinuousClock.Instant) {
        if let last = moments.last, at - last.at >= Self.hold { self = LoadState() }
    }

    /// It rises to what every reading reached, and falls to the highest any of them did.
    private static func level(after level: Level, _ readings: [Level]) -> Level {
        let (lowest, highest) = (readings.min() ?? level, readings.max() ?? level)
        return lowest > level ? lowest : min(level, highest)
    }

    // MARK: What it shows

    var tick: LoadTick? { moments.last?.tick }
    /// `nil`: a dash.
    var processor: Double? { tick?.processor }
    var pressure: LoadReading.Pressure? { tick?.pressure }
    var swap: UInt64? { tick?.swap }
    /// At most 40, the newest last, of 6 s each.
    var graph: [Double] { bars.map { $0.sum / Double($0.count) } }

    /// The worse one.
    var level: Level { max(processorLevel, memoryLevel) }

    /// What colors the bar; the processor when both do alike.
    var reason: Reason? {
        guard level > .calm else { return nil }
        return processorLevel == level ? .processor : .memory
    }

    /// Who had the most of the reason over the last ten seconds, with what it had on average; `nil` while calm. Only one that
    /// is still there.
    var most: LoadRow? {
        guard let reason, let last = moments.last else { return nil }
        let recent = moments.filter { $0.at > last.at - Self.hold }
        var sums: [LoadRow.ID: (processor: Double, memory: UInt64)] = [:]
        for row in recent.flatMap(\.tick.rows) {
            let sum = sums[row.id] ?? (0, 0)
            sums[row.id] = (sum.processor + row.processor, sum.memory + (row.memory ?? 0))
        }
        let rows = last.tick.rows.map { row in
            var row = row
            let sum = sums[row.id] ?? (0, 0)
            row.processor = sum.processor / Double(recent.count)
            row.memory = row.memory.map { _ in sum.memory / UInt64(recent.count) }
            return row
        }
        return Self.sorted(rows, by: reason).first
    }

    /// The last reading's: at most six, then the others.
    func rows() -> [LoadRow] {
        guard let rows = tick?.rows else { return [] }
        return Self.sorted(rows.filter { $0.owner != .others }, by: reason).prefix(6) + rows.filter { $0.owner == .others }
    }

    private static func sorted(_ rows: [LoadRow], by reason: Reason?) -> [LoadRow] {
        // The others have no memory to be told: they come last by it.
        rows.sorted {
            let (one, other) = (($0.processor, $0.memory ?? 0), ($1.processor, $1.memory ?? 0))
            return reason == .memory ? (one.1, one.0) > (other.1, other.0) : one > other
        }
    }
}

nonisolated extension LoadRow: Identifiable {
    /// A tested app has the name of the installed one.
    struct ID: Hashable, Sendable {
        let owner: LoadOwner
        let isFromBuild: Bool
    }

    var id: ID { ID(owner: owner, isFromBuild: isFromBuild) }
}
