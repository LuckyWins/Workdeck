import Testing

extension Trait where Self == TimeLimitTrait {
    /// Ends a test that hangs, and says nothing of how long it may take: a test that runs out of its time ends the whole test
    /// host. In a full run one turn of the main actor, which all tests share, comes up to seconds after the last, so a test of a
    /// tenth of a second alone can take a minute there.
    static var hangGuard: Self { .timeLimit(.minutes(5)) }
}
