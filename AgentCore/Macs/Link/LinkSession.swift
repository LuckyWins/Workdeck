import Foundation

/// How a link ended.
nonisolated enum LinkEnd: Equatable, Sendable {
    /// The connection is gone, or `end()` was called.
    case closed
    case silent
    case refused(LinkRefusal)
    /// No link version in common: the Workdeck that is older needs the update.
    case updateHere, updateThere
    /// Not the Mac that was expected.
    case wrongMac
    /// What came is no message, or more than a Workdeck ever sends.
    case garbled
}

/// One side of a link (other Macs spec §4); both Macs run it. The side there says hello first, the other answers, and only
/// then is anything asked or done. Every way it ends is told once, with `onEnd`. One that is let go ends without a word.
@MainActor
final class LinkSession {
    static let helloLimit: Duration = .seconds(20)
    static let aliveInterval: Duration = .seconds(10)
    static let silenceLimit: Duration = .seconds(30)
    /// Far more than a Workdeck sends, and little enough for this Mac to take.
    static let maxLinesPerSecond = 1000

    private enum State {
        case opening
        case ready
        case over
    }

    /// The other Mac's hello, once both have said theirs.
    var onReady: ((MacHello) -> Void)?
    /// What the other Mac asks. The answer goes out as this returns, so ending the link before that loses it.
    var onAsk: ((LinkRequest) async -> LinkAnswer)?
    /// An answer is out: from here on the link may be ended without losing it.
    var onAnswered: ((LinkRequest, LinkAnswer) -> Void)?
    /// The other Mac's chats, each time it tells them.
    var onState: ((MacState) -> Void)?
    var onEnd: ((LinkEnd) -> Void)?
    /// A line came from the other Mac, after its hello.
    var onSignOfLife: (() -> Void)?

    /// As the other Mac said it, also when no version is in common.
    private(set) var theirs: MacHello?

    private let channel: any LineChannel
    private let hello: MacHello
    private let speaksFirst: Bool
    private let expects: MacID?
    private let clock: any Clock<Duration>
    private let maxLinesPerSecond: Int
    /// How long there has been this session.
    private let passed: () -> Duration
    private var state = State.opening
    private var reading: Task<Void, Never>?
    private var signsOfLife: Task<Void, Never>?
    /// Ends the link when nothing comes for too long.
    private var silence: Task<Void, Never>?
    private var asks: [String: CheckedContinuation<LinkAnswer?, Never>] = [:]

    init(channel: any LineChannel, hello: MacHello, speaksFirst: Bool, expects: MacID?, clock: any Clock<Duration>,
         maxLinesPerSecond: Int = LinkSession.maxLinesPerSecond) {
        self.channel = channel
        self.hello = hello
        self.speaksFirst = speaksFirst
        self.expects = expects
        self.clock = clock
        self.maxLinesPerSecond = maxLinesPerSecond
        passed = Self.stopwatch(clock)
    }

    /// An ask holds the session until its answer, so none waits here.
    deinit {
        reading?.cancel()
        signsOfLife?.cancel()
        silence?.cancel()
        channel.close()
    }

    func start() {
        guard state == .opening, reading == nil else { return }
        if speaksFirst { send(.hello(hello)) }
        endIfSilent(for: Self.helloLimit)
        reading = Task { [weak self, lines = channel.lines, passed, maxLinesPerSecond] in
            var second = passed(), count = 0
            for await line in lines {
                if passed() - second >= .seconds(1) { (second, count) = (passed(), 0) }
                count += 1
                guard count <= maxLinesPerSecond else { return self?.finish(.garbled) ?? () }
                let message = await Self.read(line)
                self?.receive(message)
            }
            self?.finish(.closed)
        }
    }

    /// Off the main actor: a long line takes its time. The next one waits for it, so they stay in their order.
    @concurrent private nonisolated static func read(_ line: Data) async -> LinkMessage? { LinkMessage(line: line) }

    private static func stopwatch<C: Clock>(_ clock: C) -> () -> Duration where C.Duration == Duration {
        let start = clock.now
        return { start.duration(to: clock.now) }
    }

    /// `nil` when the link is not ready, or ended before the answer: it may have been done there all the same.
    func ask(_ request: LinkRequest) async -> LinkAnswer? {
        guard state == .ready else { return nil }
        return await withCheckedContinuation { answered in
            let id = UUID().uuidString
            asks[id] = answered
            send(.ask(id: id, request))
        }
    }

    /// This Mac's chats, once the link is ready. A line over `LinkLine.maxBytes` would end it, so a state that long goes without
    /// its steps, and without its subagents when that is not enough.
    func tell(_ chats: MacState) {
        guard state == .ready else { return }
        var chats = chats
        var line = LinkMessage.state(chats).line
        for shorter in [\MacState.withoutSteps, \.withoutAgents] where line.count > LinkLine.maxBytes {
            chats = chats[keyPath: shorter]
            line = LinkMessage.state(chats).line
        }
        channel.send(line)
    }

    func end() {
        finish(.closed)
    }

    private func finish(_ end: LinkEnd) {
        guard state != .over else { return }
        state = .over
        reading?.cancel()
        signsOfLife?.cancel()
        silence?.cancel()
        channel.close()
        let unanswered = asks.values
        asks = [:]
        unanswered.forEach { $0.resume(returning: nil) }
        onEnd?(end)
    }

    private func send(_ message: LinkMessage) {
        guard state != .over else { return }
        channel.send(message.line)
    }

    /// `nil`: the line was no message.
    private func receive(_ message: LinkMessage?) {
        // Lines that had come before the end are still handed over after it.
        guard state != .over else { return }
        guard let message else { return finish(.garbled) }
        if state == .ready {
            endIfSilent(for: Self.silenceLimit)
            onSignOfLife?()
        }
        switch message {
        case .unknown: break
        case .refused(let refusal): finish(.refused(refusal))
        case .hello(let theirs) where state == .opening: greet(theirs)
        case .alive where state == .ready: break
        case .ask(let id, let request) where state == .ready: answer(request, id: id)
        case .answer(let id, let answer) where state == .ready: asks.removeValue(forKey: id)?.resume(returning: answer)
        case .state(let chats) where state == .ready: onState?(chats)
        // Out of its place: nothing is done for a Mac that has not said who it is.
        default: finish(.garbled)
        }
    }

    private func greet(_ theirs: MacHello) {
        // Before this Mac's hello, which is not for another one.
        if let expects, theirs.id != expects { return finish(.wrongMac) }
        self.theirs = theirs
        // Before the versions are compared, so that the other side can tell as well who needs the update.
        if !speaksFirst { send(.hello(hello)) }
        guard MacHello.common(hello, theirs) != nil else {
            return finish(hello.newest < theirs.newest ? .updateHere : .updateThere)
        }
        state = .ready
        endIfSilent(for: Self.silenceLimit)
        signsOfLife = Task { [weak self, clock] in
            while (try? await clock.sleep(for: Self.aliveInterval)) != nil, !Task.isCancelled { self?.send(.alive) }
        }
        onReady?(theirs)
    }

    /// In a task of its own, so a slow answer holds up no line; what was begun is done even when the link ends meanwhile.
    private func answer(_ request: LinkRequest, id: String) {
        Task { [weak self, onAsk] in
            let answer = (request == .unknown ? nil : await onAsk?(request)) ?? .unknownRequest
            guard let self, state == .ready else { return }
            send(.answer(id: id, answer))
            onAnswered?(request, answer)
        }
    }

    private func endIfSilent(for limit: Duration) {
        silence?.cancel()
        silence = Task { [weak self, clock] in
            guard (try? await clock.sleep(for: limit)) != nil, !Task.isCancelled else { return }
            self?.finish(.silent)
        }
    }
}
