import Foundation

/// A descriptor watched by dispatch sources, one or two (reading and writing). It is closed only once every source on it
/// has been cancelled, so it is never reused under one. Used on its owner's queue only.
nonisolated final class SourcedDescriptor: @unchecked Sendable {
    let descriptor: Int32
    private var sources = 0

    init(_ descriptor: Int32) {
        self.descriptor = descriptor
    }

    func retain() {
        sources += 1
    }

    func release() {
        sources -= 1
        if sources == 0 {
            Darwin.close(descriptor)
        }
    }
}
