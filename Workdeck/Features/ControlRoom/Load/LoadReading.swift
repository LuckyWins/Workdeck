/// What loads the Mac is for the eyes only (load bar spec §6): neither numbers nor names are in a description.
nonisolated protocol LoadUntold: CustomStringConvertible, CustomReflectable {}

nonisolated extension LoadUntold {
    var description: String { "\(Self.self)" }
    var customMirror: Mirror { Mirror(self, children: []) }
}

/// One process of the user's, as the kernel has it.
nonisolated struct LoadProcess: Sendable, LoadUntold {
    /// With the start, as a process ID is used again. Only starts can be compared with each other: a later one is higher.
    struct ID: Hashable, Sendable {
        let pid: Int32
        let start: UInt64
    }

    let id: ID
    let parent: Int32
    /// Nanoseconds since it started: its own, and those of the processes it started that ended and that it waited for.
    let time, endedChildrenTime: UInt64
    /// The footprint, as Activity Monitor shows it.
    let memory: UInt64
    let file: String?
    /// The process macOS holds responsible for it; `nil` when it does not say.
    let responsible: Int32?
}

/// The whole Mac at one moment, and each of the user's processes.
nonisolated struct LoadReading: Sendable, LoadUntold {
    /// macOS's own memory pressure.
    enum Pressure: Int, Comparable, Sendable {
        case enough, short, veryShort

        static func < (one: Self, other: Self) -> Bool { one.rawValue < other.rawValue }
    }

    typealias Source = @Sendable () -> LoadReading?

    let at: ContinuousClock.Instant
    /// Of all cores together, since the Mac started.
    let busyTicks, allTicks: UInt64
    let cores: Int
    let pressure: Pressure
    let swap: UInt64
    let processes: [LoadProcess]
}

nonisolated enum LoadOwner: Hashable, Sendable, LoadUntold {
    case chat(String), program(String), others
}

/// What one chat or program took between two readings.
nonisolated struct LoadRow: Equatable, Sendable, LoadUntold {
    let owner: LoadOwner
    /// Of the whole Mac, 0…1.
    var processor: Double
    /// `nil` for the others.
    var memory: UInt64?
    /// The file names of the programs with the most time and with the most memory; empty for the others.
    var heaviest, largest: String
    var processes: Int
    var isFromBuild: Bool
}

/// What loaded the Mac between two readings.
nonisolated struct LoadTick: Equatable, Sendable, LoadUntold {
    let processor: Double
    let pressure: LoadReading.Pressure
    let swap: UInt64
    /// The last one is `others`.
    let rows: [LoadRow]
}
