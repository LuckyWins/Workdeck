import Darwin
import Testing
@testable import Workdeck

/// `RLIM_INFINITY`, which Swift does not import.
private let noLimit = rlim_t(Int64.max)

struct DescriptorLimitTests {
    @Test(arguments: [
        (256, noLimit, 1024),
        (256, 512, 512),
        (1024, 4096, 1024),
        // One that has more already keeps it.
        (4096, noLimit, 4096),
        (noLimit, noLimit, noLimit),
    ] as [(rlim_t, rlim_t, rlim_t)])
    func itIsRaisedTo1024AtMostTheHardLimit(soft: rlim_t, hard: rlim_t, raised: rlim_t) {
        let limit = DescriptorLimit.raised(rlimit(rlim_cur: soft, rlim_max: hard))
        #expect(limit.rlim_cur == raised && limit.rlim_max == hard)
    }
}
