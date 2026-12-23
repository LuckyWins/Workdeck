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
            while !Task.isCancelled {
                let reading = await Self.reading(read)
                // Hidden meanwhile: it is not of this showing.
                guard !Task.isCancelled else { return }
                self?.take(reading)
                try? await clock.sleep(for: Self.interval)
            }
        }
    }

    @concurrent private static func reading(_ read: LoadReading.Source) async -> LoadReading? { read() }

    private func take(_ reading: LoadReading?) {
        defer { arrange() }
        guard let reading else {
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
        if let tick = LoadSums.tick(from: old, to: reading, chats: chats()) {
            state.take(tick, at: reading.at)
        } else {
            state.missed(at: reading.at)
        }
    }

    /// The list's rows as they are now; held, those that are left where they were, with their new numbers.
    private func arrange() {
        guard holdsRows else {
            listRows = state.rows()
            return
        }
        let now = Dictionary(uniqueKeysWithValues: (state.tick?.rows ?? []).map { ($0.id, $0) })
        listRows = listRows.compactMap { now[$0.id] }
    }
}
