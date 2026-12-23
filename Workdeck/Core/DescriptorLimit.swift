import Darwin

/// How many descriptors this process may have open.
nonisolated enum DescriptorLimit {
    /// The system gives an app 256: too few beside the terminals of other Macs (other Macs spec §4). Past 1024 `select` no longer
    /// takes them.
    static func raise() {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return }
        limit = raised(limit)
        setrlimit(RLIMIT_NOFILE, &limit)
    }

    static func raised(_ limit: rlimit) -> rlimit {
        rlimit(rlim_cur: max(limit.rlim_cur, min(1024, limit.rlim_max)), rlim_max: limit.rlim_max)
    }
}
