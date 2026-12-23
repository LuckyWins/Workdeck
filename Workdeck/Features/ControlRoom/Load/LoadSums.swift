import Foundation

/// Who loaded the Mac between two readings (load bar spec §3).
nonisolated enum LoadSums {
    /// `chats`: the live chats by their agent's process; a process that several have is no chat's.
    static func tick(from old: LoadReading, to new: LoadReading, chats: [Int32: [String]]) -> LoadTick? {
        let elapsed = (new.at - old.at) / .seconds(1)
        guard elapsed >= 1, new.allTicks > old.allTicks else { return nil }
        let busy = new.busyTicks > old.busyTicks ? new.busyTicks - old.busyTicks : 0
        let processor = min(1, Double(busy) / Double(new.allTicks - old.allTicks))
        let whole = Double(new.cores) * elapsed * 1_000_000_000

        let running = byPID(new.processes)
        let times = times(from: old, to: new, whole: whole)
        var sums: [Key: Sum] = [:]
        for process in new.processes {
            guard let time = times[process.id], let key = key(of: process, in: running, chats: chats) else { continue }
            sums[key, default: Sum()].add(process, time: time)
        }

        let shares = sums.values.reduce(0) { $0 + Double($1.time) } / whole
        // The ticks and the processes are not read at the very same moment.
        let scale = shares > processor ? processor / shares : 1
        var rows = sums.map { key, sum in
            LoadRow(owner: key.owner, processor: Double(sum.time) / whole * scale, memory: sum.memory, heaviest: sum.heaviest, largest: sum.largest,
                    processes: sum.processes, isFromBuild: key.isFromBuild)
        }
        // Equal ones keep an order: a dictionary has another one each time.
        rows.sort { ($0.processor, $0.memory ?? 0, $0.heaviest) > ($1.processor, $1.memory ?? 0, $1.heaviest) }
        rows.append(LoadRow(owner: .others, processor: max(0, processor - shares), memory: nil, heaviest: "", largest: "", processes: 0,
                            isFromBuild: false))
        return LoadTick(processor: processor, pressure: new.pressure, swap: new.swap, rows: rows)
    }

    private struct Key: Hashable {
        let owner: LoadOwner
        var isFromBuild = false
    }

    private struct Sum {
        var time: UInt64 = 0
        var memory: UInt64 = 0
        var processes = 0
        private var programs: [String: (time: UInt64, memory: UInt64)] = [:]

        mutating func add(_ process: LoadProcess, time: UInt64) {
            self.time += time
            memory += process.memory
            processes += 1
            guard let file = process.file else { return }
            let program = programs[LoadSums.name(file)] ?? (0, 0)
            programs[LoadSums.name(file)] = (program.time + time, program.memory + process.memory)
        }

        /// The program with the most time, all its processes together; with the most memory when none did anything.
        var heaviest: String {
            programs.max { ($0.value.time, $0.value.memory, $0.key) < ($1.value.time, $1.value.memory, $1.key) }?.key ?? ""
        }

        /// The one with the most memory.
        var largest: String {
            programs.max { ($0.value.memory, $0.value.time, $0.key) < ($1.value.memory, $1.value.time, $1.key) }?.key ?? ""
        }
    }

    // MARK: How much

    /// What each process took between the readings, in nanoseconds; none for one that cannot be told yet.
    private static func times(from old: LoadReading, to new: LoadReading, whole: Double) -> [LoadProcess.ID: UInt64] {
        let before = Dictionary(old.processes.map { ($0.id, $0) }) { first, _ in first }
        let alive = Set(new.processes.map(\.id))
        // The time of one that ended goes to the process that waited for it, all of it: what was counted while it ran is
        // taken off there. When that one ended as well, it went on to the next above.
        var counted: [LoadProcess.ID: UInt64] = [:]
        let then = byPID(old.processes)
        for ended in old.processes where !alive.contains(ended.id) {
            guard let heir = line(of: ended, in: then).first(where: { alive.contains($0.id) }) else { continue }
            counted[heir.id, default: 0] += ended.time + ended.endedChildrenTime
        }
        // One that is not in the old reading started since when it is younger than all that are.
        let youngest = old.processes.map(\.id.start).max() ?? .max

        var times: [LoadProcess.ID: UInt64] = [:]
        for process in new.processes {
            if let earlier = before[process.id] {
                let own = growth(from: earlier.time, to: process.time)
                let children = growth(from: earlier.endedChildrenTime + counted[process.id, default: 0], to: process.endedChildrenTime)
                // More than the Mac can do is the whole life of one that could not be read, as of a closed Terminal tab,
                // which hangs under root's `login`. The tenth is for readings that take a moment themselves.
                times[process.id] = own + (Double(children) > 1.1 * whole ? 0 : children)
            } else if process.id.start > youngest {
                times[process.id] = process.time + process.endedChildrenTime
            }
        }
        return times
    }

    private static func growth(from old: UInt64, to new: UInt64) -> UInt64 { new > old ? new - old : 0 }

    // MARK: Whose

    /// The chat's or program's; `nil` when nothing names it.
    private static func key(of process: LoadProcess, in running: [Int32: LoadProcess], chats: [Int32: [String]]) -> Key? {
        if let agent = line(of: process, in: running).first(where: { chats[$0.id.pid] != nil }) {
            // One that several chats share is a program, with all it started.
            return chat(of: agent.id.pid, in: chats).map { Key(owner: .chat($0)) } ?? agent.file.map(program)
        }
        // What tmux or an agent started is not theirs: each names itself.
        if let responsible = process.responsible, let file = running[responsible]?.file, name(file) != "tmux",
           chat(of: responsible, in: chats) == nil {
            return program(file)
        }
        return process.file.map(program)
    }

    /// The outermost app the file is in, else the file.
    private static func program(_ file: String) -> Key {
        let parts = file.split(separator: "/")
        guard let app = parts.firstIndex(where: { $0.hasSuffix(".app") }) else { return Key(owner: .program(name(file))) }
        let folder = "/" + parts[..<app].joined(separator: "/") + "/"
        return Key(owner: .program(String(parts[app].dropLast(4))),
                   isFromBuild: folder.contains("/DerivedData/") || folder.contains("/Build/Products/"))
    }

    private static func chat(of pid: Int32, in chats: [Int32: [String]]) -> String? {
        chats[pid].flatMap { $0.count == 1 ? $0[0] : nil }
    }

    /// The file's name. Of one that is only a version, as Claude Code's `claude/versions/2.1.357`, the folder's that holds
    /// the versions.
    private static func name(_ file: String) -> String {
        let parts = file.split(separator: "/")
        let name = parts.last { $0 != "versions" && $0.wholeMatch(of: /\d+(\.\d+)+(-[\w.]+)?/) == nil }
        return (name ?? parts.last).map(String.init) ?? file
    }

    // MARK: The processes

    private static func byPID(_ processes: [LoadProcess]) -> [Int32: LoadProcess] {
        Dictionary(processes.map { ($0.id.pid, $0) }) { first, _ in first }
    }

    /// The process, the one that started it, and so on, below PID 1.
    private static func line(of process: LoadProcess, in processes: [Int32: LoadProcess]) -> [LoadProcess] {
        var line = [process]
        while let parent = line.last?.parent, parent > 1, let next = processes[parent], !line.contains(where: { $0.id == next.id }) {
            line.append(next)
        }
        return line
    }
}
