import Observation

/// Reads the Mac's load while Control Room is to be seen, and keeps what the bar and its list show (load bar spec §4, §5).
/// In memory only, and dropped as the window goes.
@MainActor @Observable
final class LoadModel {
    static let interval: Duration = .seconds(2)

    /// The window is open and to be seen: nothing is read otherwise, and it starts anew each time.
    var isShown = false {
        didSet {
            guard isShown != oldValue else { return }
            reading?.cancel()
            reading = isShown ? start() : nil
            old = nil
            names = LoadNames()
            misses = 0
            state = LoadState()
            closeList()
            arrange()
        }
    }
    private(set) var state = LoadState()
    private(set) var isListOpen = false
    /// The pointer is over the list: the rows keep their places.
    var holdsRows = false {
        didSet {
            if oldValue, !holdsRows { arrange() }
        }
    }
    private(set) var listRows: [LoadRow] = []
    /// Of `listRows`, those that ended while held: they keep their places until the pointer leaves.
    private(set) var goneRows: Set<LoadRow.ID> = []

    /// The demo's while it plays: the count starts anew with another.
    @ObservationIgnored var read: LoadReading.Source {
        didSet {
            guard isShown else { return }
            isShown = false
            isShown = true
        }
    }
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let chats: () -> [Int32: [String]]
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var old: LoadReading?
    @ObservationIgnored private var names = LoadNames()
    /// Failed readings since `old`.
    @ObservationIgnored private var misses = 0

    init(read: @escaping LoadReading.Source, clock: any Clock<Duration> = ContinuousClock(), chats: @escaping () -> [Int32: [String]]) {
        self.read = read
        self.clock = clock
        self.chats = chats
    }

    func toggleList() {
        if !closeList() { isListOpen = true }
    }

    /// `true` when it was open.
    @discardableResult
    func closeList() -> Bool {
        defer {
            isListOpen = false
            holdsRows = false
        }
        return isListOpen
    }

    // MARK: Reading

    private func start() -> Task<Void, Never> {
        Task { [weak self, read, clock] in
            while !Task.isCancelled, let (old, chats, names) = self.map({ ($0.old, $0.chats(), $0.names) }) {
                let sums = await Self.sums(read, since: old, chats: chats, names: names)
                // Hidden meanwhile: it is not of this showing.
                guard !Task.isCancelled else { return }
                self?.take(sums)
                try? await clock.sleep(for: Self.interval)
            }
        }
    }

    private struct Sums: Sendable {
        let reading: LoadReading?
        var tick: LoadTick?
        var names: LoadNames
    }

    /// Off the main actor: some 400 processes are read and summed up.
    @concurrent private static func sums(
        _ read: LoadReading.Source, since old: LoadReading?, chats: [Int32: [String]], names: LoadNames
    ) async -> Sums {
        var sums = Sums(reading: read(), names: names)
        if let old, let reading = sums.reading { sums.tick = LoadSums.tick(from: old, to: reading, chats: chats, names: &sums.names) }
        return sums
    }

    private func take(_ sums: Sums) {
        defer { arrange() }
        names = sums.names
        guard let reading = sums.reading else {
            misses += 1
            if let old { state.missed(at: old.at + Self.interval * misses) }
            return
        }
        defer {
            old = reading
            misses = 0
        }
        guard let old else { return }
        // The Mac slept, or nothing could be read: that time is not what loads it now.
        guard reading.at - old.at < LoadState.hold else {
            state = LoadState()
            return
        }
        if let tick = sums.tick {
            state.take(tick, at: reading.at)
        } else {
            state.missed(at: reading.at)
        }
    }

    /// The list's rows as they are now; held, those it has, where they were, with their new numbers. New ones wait, or a row
    /// would move under the pointer.
    private func arrange() {
        guard holdsRows, !listRows.isEmpty else {
            listRows = state.rows()
            goneRows = []
            return
        }
        let now = Dictionary(uniqueKeysWithValues: (state.tick?.rows ?? []).map { ($0.id, $0) })
        goneRows = Set(listRows.map(\.id)).subtracting(now.keys)
        listRows = listRows.map { now[$0.id] ?? $0 }
    }
}
