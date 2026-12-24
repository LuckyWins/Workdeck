import Foundation

/// The load bar during the demo (load bar spec §5): made-up programs, one of them busy for half a minute.
final class LoadDemo: DemoParticipant {
    private let load: LoadModel
    private var real: LoadReading.Source?

    init(load: LoadModel) {
        self.load = load
    }

    var demoLength: TimeInterval { 60 }

    func demoDidStart() {
        real = load.read
        let start = ContinuousClock.now
        load.read = { Self.reading(at: .now, since: start) }
    }

    func demoTick(elapsed: TimeInterval, previous: TimeInterval?) {}

    func demoDidStop() {
        if let real { load.read = real }
        real = nil
    }

    nonisolated static func reading(at: ContinuousClock.Instant, since start: ContinuousClock.Instant) -> LoadReading {
        let time = (at - start) / .seconds(1), cores = 10.0
        /// The busy half minute, as far as it is over.
        let busy = min(max(time - 8, 0), 30)
        // Of the whole Mac: always, and more in that half minute.
        let programs: [(file: String, always: Double, more: Double, gigabytes: Double)] = [
            ("/Applications/Photos.app/Contents/MacOS/Photos", 0.02, 0.64, 2.4), ("/Applications/Safari.app/Contents/MacOS/Safari", 0.06, 0, 3.1),
            ("/Applications/Xcode.app/Contents/MacOS/Xcode", 0.05, 0.03, 4.2), ("/Applications/Music.app/Contents/MacOS/Music", 0.01, 0, 0.4),
        ]
        let spent = programs.map { $0.always * time + $0.more * busy }
        return LoadReading(
            at: at, busyTicks: UInt64((spent.reduce(0, +) + 0.08 * time + 0.08 * busy) * cores * 1000), allTicks: UInt64(time * cores * 1000),
            cores: Int(cores), pressure: .enough, swap: 858_993_459,
            processes: zip(programs, spent).enumerated().map { index, program in
                LoadProcess(id: .init(pid: Int32(index + 100), start: 1), parent: 1, time: UInt64(program.1 * cores * 1e9), endedChildrenTime: 0,
                            memory: UInt64(program.0.gigabytes * 1_073_741_824), file: program.0.file, responsible: nil)
            }
        )
    }
}
