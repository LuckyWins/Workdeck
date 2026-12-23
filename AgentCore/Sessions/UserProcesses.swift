import Darwin

/// This user's processes, as the kernel has them.
nonisolated enum UserProcesses {
    static func all() -> [Int32] {
        // Told without a buffer: the bytes for every process, other users' too, and some to spare.
        let size = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), nil, 0)
        guard size > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(size) / MemoryLayout<Int32>.stride)
        let filled = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), &pids, size)
        return pids.prefix(max(0, Int(filled)) / MemoryLayout<Int32>.stride).filter { $0 > 0 }
    }

    /// The program's file, links followed. `nil` also when an update has removed it since.
    static func file(of pid: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
    }
}
