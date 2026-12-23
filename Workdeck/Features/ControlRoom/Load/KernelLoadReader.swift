import Darwin
import Foundation
import Synchronization

/// Reads the Mac's load from the kernel, a couple of milliseconds a time. Of a process only its ID, times, memory and
/// file: its arguments and environment may hold secrets and are never read (load bar spec §5).
nonisolated final class KernelLoadReader: Sendable {
    private struct State {
        var last: [UInt32]?
        var busy: UInt64 = 0
        var all: UInt64 = 0
        var files = LoadFiles()
    }

    private let state = Mutex(State())
    /// Taken once: each call for it adds a right to the port.
    private let host = mach_host_self()

    deinit { mach_port_deallocate(mach_task_self_, host) }

    /// `nil` when the processor's use cannot be read.
    func read() -> LoadReading? {
        state.withLock { state in
            let at = ContinuousClock.now
            guard let ticks = ticks() else { return nil }
            let last = state.last ?? ticks.map { _ in 0 }
            let growth = zip(last, ticks).map(Self.growth)
            state.last = ticks
            state.all += growth.reduce(0, +)
            state.busy += growth.reduce(0, +) - growth[Int(CPU_STATE_IDLE)]

            let processes = UserProcesses.all().compactMap { Self.process($0, files: &state.files) }
            state.files.forget(allBut: Set(processes.map(\.id)))
            return LoadReading(at: at, busyTicks: state.busy, allTicks: state.all, cores: ProcessInfo.processInfo.activeProcessorCount,
                               pressure: Self.pressure(), swap: Self.swap(), processes: processes)
        }
    }

    // MARK: The whole Mac

    /// Of all cores together, by the processor's states.
    private func ticks() -> [UInt32]? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return nil }
        return withUnsafeBytes(of: info.cpu_ticks) { Array($0.bindMemory(to: UInt32.self)) }
    }

    /// The kernel counts in 32 bits and starts again from 0. A count that is a little lower is no such round.
    static func growth(from old: UInt32, to new: UInt32) -> UInt64 {
        let growth = new &- old
        return growth > .max / 2 ? 0 : UInt64(growth)
    }

    private static func pressure() -> LoadReading.Pressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return .enough }
        return switch level {
        case 2: .short
        case 4: .veryShort
        default: .enough
        }
    }

    private static func swap() -> UInt64 {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        return sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 ? usage.xsu_used : 0
    }

    // MARK: A process

    /// `nil` for one that is gone. One that ended is still read until its parent has waited for it: its time is not the
    /// parent's before that.
    private static func process(_ pid: Int32, files: inout LoadFiles) -> LoadProcess? {
        var usage = rusage_info_v4()
        let isRead = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        // The 1 asks for ended ones too.
        guard isRead == 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 1, &info, size) == size else { return nil }
        let id = LoadProcess.ID(pid: pid, start: usage.ri_proc_start_abstime)
        let command = withUnsafeBytes(of: info.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return LoadProcess(
            id: id, parent: Int32(bitPattern: info.pbi_ppid), time: nanoseconds(usage.ri_user_time + usage.ri_system_time),
            endedChildrenTime: nanoseconds(usage.ri_child_user_time + usage.ri_child_system_time), memory: usage.ri_phys_footprint,
            file: files.file(of: id, command: command) { UserProcesses.file(of: pid) }, responsible: responsible(for: pid))
    }

    private static let timebase = {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return timebase
    }()

    /// The kernel tells a process's times in Mach units: on Apple silicon one is about 42 ns.
    private static func nanoseconds(_ units: UInt64) -> UInt64 { units * UInt64(timebase.numer) / UInt64(timebase.denom) }

    /// What Activity Monitor asks, too. Private, so looked up: without it helpers are named by their files.
    private static let responsibility: (@convention(c) (Int32) -> Int32)? = {
        let anywhere = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        return dlsym(anywhere, "responsibility_get_pid_responsible_for_pid").map {
            unsafeBitCast($0, to: (@convention(c) (Int32) -> Int32).self)
        }
    }()

    private static func responsible(for pid: Int32) -> Int32? {
        responsibility.map { $0(pid) }.flatMap { $0 > 0 ? $0 : nil }
    }
}

/// The processes' files, each asked for once while its process lives.
nonisolated struct LoadFiles {
    private var known: [LoadProcess.ID: (command: String, file: String)] = [:]

    /// Asked again when the command's name changed: a shell becomes the program it starts, under the same ID.
    mutating func file(of id: LoadProcess.ID, command: String, read: () -> String?) -> String? {
        if known[id]?.command != command, let file = read() { known[id] = (command, file) }
        return known[id]?.file
    }

    mutating func forget(allBut ids: Set<LoadProcess.ID>) {
        known = known.filter { ids.contains($0.key) }
    }
}
