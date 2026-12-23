import Foundation
import OSLog

/// The link to one other Mac (other Macs spec §4): an `ssh` that runs `workdeck remote` there. From `start` to `stop` it tries
/// the ways there in rounds, with pauses that grow, and one `ssh` at a time.
final class MacConnection {
    /// Between two rounds; the last one from then on.
    static let pauses: [Duration] = [.seconds(1), .seconds(2), .seconds(5), .seconds(10), .seconds(30), .seconds(60)]
    /// A link that lasted this long starts over with them.
    static let steady: TimeInterval = 60
    /// How long an `ssh` that is over gets for each step: its last words, its shared connection's exit, its own end after that,
    /// and one on SIGTERM.
    static let patience: Duration = .seconds(2)

    /// As its last hello has it.
    var mac: AddedMac
    private(set) var status = MacStatus.connecting
    /// With the hello when it connected.
    var onChange: ((MacStatus, MacHello?) -> Void)?
    /// Its chats, while it is connected.
    var onState: ((MacState) -> Void)?

    /// Where someone signed in to it again while it did not answer. Nothing has shown yet that this is the Mac: it is tried first,
    /// and is a part of `mac` only once a link came over it.
    enum NewWay: Equatable {
        case address(SSHAddress)
        case configHost(String)
    }
    var newWay: NewWay?

    /// What may end a pause.
    private enum Call {
        /// This Mac woke, or is on another network.
        case change
        case tryNow
    }

    /// What came of one `ssh`.
    private struct Attempt {
        var reason = MacOffline.noAnswer
        /// Only when it linked.
        var hello: MacHello?
        var lasted: TimeInterval = 0
    }

    private let folder: MacsFolder
    private let ssh: any SSHRunning
    private let resolver: SSHResolver
    private let clock: any Clock<Duration>
    private let now: () -> Date
    private let hello: () -> MacHello
    private let writeKnownHosts: () throws -> Void

    private var running: Task<Void, Never>?
    private var isStopping = false
    /// Stopped to go on soon: it reads as connecting meanwhile.
    private var isSuspended = false
    /// Between two rounds.
    private(set) var pause: Task<Void, Never>?
    /// One that came during a round: the next follows at once.
    private var called: Call?
    private var process: (any SSHProcess)?
    private var session: LinkSession?

    /// `hello` is this Mac's.
    init(mac: AddedMac, folder: MacsFolder, ssh: any SSHRunning, resolver: SSHResolver, clock: any Clock<Duration>,
         now: @escaping () -> Date, hello: @escaping () -> MacHello, writeKnownHosts: @escaping () throws -> Void) {
        self.mac = mac
        self.folder = folder
        self.ssh = ssh
        self.resolver = resolver
        self.clock = clock
        self.now = now
        self.hello = hello
        self.writeKnownHosts = writeKnownHosts
    }

    private var isConnected: Bool {
        if case .connected = status { true } else { false }
    }
    /// Tries by itself, or has a link.
    var isRunning: Bool { running != nil }

    func start() {
        guard running == nil else { return }
        (isStopping, isSuspended) = (false, false)
        set(.connecting)
        running = Task {
            await run()
            running = nil
        }
    }

    /// The user asks: the app there is started too, and a Mac that removed this one is tried again.
    func tryNow() {
        // One that is being removed would start over, without a row.
        guard !isConnected, !isStopping else { return }
        call(.tryNow)
        set(.connecting)
        start()
    }

    /// This Mac woke, or its network changed.
    func tryAgain() {
        guard !isConnected, running != nil, called == nil else { return }
        call(.change)
    }

    private func call(_ call: Call) {
        called = call
        pause?.cancel()
    }

    /// `nil` without a link, or when it ended before the answer.
    func ask(_ request: LinkRequest) async -> LinkAnswer? {
        await session?.ask(request)
    }

    /// Returns once its `ssh` has ended.
    func stop() async {
        isStopping = true
        pause?.cancel()
        // Without a link there is nothing to end in good order.
        if !isConnected { process?.terminate() }
        session?.end()
        await running?.value
    }

    /// Stops until the next `start`, for another connection to the same Mac.
    func suspend() async {
        isSuspended = true
        if !isConnected { set(.connecting) }
        await stop()
    }

    /// As Workdeck quits, which waits for nothing.
    func quit() {
        isStopping = true
        pause?.cancel()
        process?.terminate()
    }

    /// One round, for a Mac that is about to be added: its hello, once the link that brought it has ended. That waits for
    /// `onHello`; a caller cancelled from the hello on changes nothing any more.
    func check(onHello: @escaping (MacHello) async -> Void) async -> MacHello? {
        onChange = { [unowned self] _, hello in
            guard let hello else { return }
            Task {
                await onHello(hello)
                session?.end()
            }
        }
        // Of its own, so that a cancelled caller ends it in order.
        let round = Task { await self.round(startsApp: false).hello }
        return await withTaskCancellationHandler { await round.value } onCancel: {
            Task { if await !self.isConnected { await self.stop() } }
        }
    }

    // MARK: Rounds

    private func run() async {
        var failures = 0
        while !isStopping {
            let startsApp = called == .tryNow
            if called != nil { failures = 0 }
            called = nil
            var attempt = await round(startsApp: startsApp)
            if isStopping { return }
            // Only a Mac that is to start the app says that nobody is logged in there.
            if attempt.reason == .notRunning, !startsApp, case .offline(.nobodyLoggedIn, _) = status { attempt.reason = .nobodyLoggedIn }
            if attempt.lasted >= Self.steady { failures = 0 }
            if called != .tryNow {
                set(.offline(attempt.reason, since: mac.lastContact))
                // `sshd` there holds repeated refusals against this Mac, and an ID that is gone does not come back.
                if [.removedThere, .newInstallation].contains(attempt.reason) { return }
                if called == nil { await rest(Self.pauses[min(failures, Self.pauses.count - 1)]) }
            }
            failures += 1
        }
    }

    private func rest(_ duration: Duration) async {
        let pause = Task { [clock] in _ = try? await clock.sleep(for: duration) }
        self.pause = pause
        await pause.value
        self.pause = nil
    }

    /// Every way there in turn. Returns when none led to a link, or once that has ended.
    private func round(startsApp: Bool) async -> Attempt {
        let newWay = newWay
        let new: SSHRoute? = switch newWay {
        case .address(let address): route(to: address)
        case .configHost(let host): await route(to: host)
        case nil: nil
        }
        var ways = new.map { [$0] } ?? []
        if let host = mac.configHost, let route = await route(to: host), !ways.contains(route) { ways.append(route) }
        for route in mac.addresses.map(route) where !ways.contains(route) { ways.append(route) }
        var found = Attempt()
        for way in ways where !isStopping {
            let attempt = await self.attempt(way, by: way == new ? newWay : nil, startsApp: startsApp)
            if attempt.hello != nil { return attempt }
            if attempt.reason.rank < found.reason.rank { found = attempt }
            // It led to another Mac, which is not to be spoken of each time.
            if way == new, attempt.reason == .otherMac, self.newWay == newWay { self.newWay = nil }
            // The Mac itself has answered for this user: at its other addresses it would say the same, and hold each refusal
            // against this Mac.
            if attempt.reason.isTheMacs, way.user == mac.user { break }
        }
        return found
    }

    /// In lowercase, as `ssh` prints those of the user's configuration.
    private func route(to address: SSHAddress) -> SSHRoute {
        SSHRoute(host: address.host.lowercased(), port: address.port, user: mac.user, way: .direct)
    }

    private func route(to host: String) async -> SSHRoute? {
        guard var route = await resolver.route(host) else { return nil }
        // The link checks the Mac's key by a file of its own.
        (route.keyAlias, route.keyCheck) = (nil, nil)
        return route
    }

    /// One `ssh`, from its start to its end.
    private func attempt(_ route: SSHRoute, by newWay: NewWay?, startsApp: Bool) async -> Attempt {
        var attempt = Attempt()
        guard let configuration = SSHConfiguration.text(route, id: mac.id, folder: folder) else {
            WorkdeckLog.macs.error("a way to a Mac does not fit in a configuration for ssh")
            return attempt
        }
        let process: any SSHProcess
        do {
            try PrivateFile.write(Data(configuration.utf8), to: folder.configURL(mac.id))
            try writeKnownHosts()
            await exitSharedConnection()
            if isStopping { return attempt }
            process = try ssh.start(
                ["-F", folder.configURL(mac.id).path, "-oControlMaster=yes", "-T", mac.id.text, startsApp ? "link start" : "link"],
                environment: SSHEnvironment.variables(usersConfiguration: route.way != .direct))
        } catch {
            // The error itself names paths.
            WorkdeckLog.macs.error("ssh for a Mac could not be started")
            return attempt
        }
        let channel = DescriptorChannel(read: process.read, write: process.write, waitsForMarker: true)
        let session = LinkSession(channel: channel, hello: hello(), speaksFirst: false, expects: mac.id, clock: clock)
        (self.process, self.session) = (process, session)
        defer { (self.process, self.session) = (nil, nil) }
        let end = await withCheckedContinuation { ended in
            session.onReady = { [unowned self] hello in
                // What was asked for is here. Kept until the link ends, it would start the app that the user has just quit there.
                called = nil
                attempt.hello = hello
                learn(hello, over: route, by: newWay)
                set(.connected(since: now()), hello)
            }
            session.onSignOfLife = { [unowned self] in mac.lastContact = now() }
            session.onState = { [unowned self] in onState?($0) }
            session.onEnd = { ended.resume(returning: $0) }
            session.start()
        }
        if case .connected(let since) = status {
            attempt.lasted = now().timeIntervalSince(since)
            attempt.reason = Self.reason(end, saidBySSH: nil)
            if isSuspended { set(.connecting) } else if !isStopping { set(.offline(attempt.reason, since: mac.lastContact)) }
            await close(process)
            return attempt
        }
        if let version = session.theirs?.version, version != mac.version {
            mac.version = version
            onChange?(status, nil)
        }
        let outcome = await close(process)
        // With the marker it was Workdeck there that ended, as it quit in that moment.
        attempt.reason = Self.reason(end, saidBySSH: channel.isMarked ? nil : outcome)
        return attempt
    }

    /// Why there is no link: the app there says it itself, else it is read from how `ssh` ended.
    private static func reason(_ end: LinkEnd, saidBySSH outcome: SSHOutcome?) -> MacOffline {
        switch end {
        case .refused(.notPaired): return .removedThere
        case .refused(.notRunning): return .notRunning
        case .refused(.nobodyLoggedIn): return .nobodyLoggedIn
        case .updateThere: return .updateThere
        case .updateHere: return .updateHere
        // `ssh` found the right key.
        case .wrongMac: return .newInstallation
        // `ssh` that is ended for its silence ends as the command there does, which says nothing.
        case .refused, .garbled, .silent: return .noAnswer
        case .closed: break
        }
        guard let outcome else { return .noAnswer }
        return switch SSHFailure.read(outcome) {
        case .refusedKey: .removedThere
        case .otherKey, .unknownKey: .otherMac
        // Workdeck is away there, as in the moment of an update.
        case .noCommand: .notRunning
        // Once the disk of a Mac is open that was still locked, the key counts there.
        case .noAnswer, .refusedWithoutKeys, .tooManyTries: .noAnswer
        // It got in, and what ran there was not Workdeck: another key opened a shell.
        case .other: outcome.status == 255 ? .noAnswer : .removedThere
        }
    }

    private func learn(_ hello: MacHello, over route: SSHRoute, by newWay: NewWay?) {
        (mac.name, mac.chip, mac.version) = (hello.name, hello.chip, hello.version)
        if !hello.hostKeys.isEmpty { mac.hostKeys = hello.hostKeys }
        let told = hello.addresses.compactMap { SSHAddress($0) }
        switch newWay {
        case .address(let address):
            mac.addresses.append(address)
            // One that the Mac names itself needs no keeping, so the one before is not given up for it.
            if !told.contains(address) { mac.addedAddress = address }
        case .configHost(let host): mac.configHost = host
        case nil: break
        }
        // One that this link did not come over is still to be tried.
        if self.newWay == newWay { self.newWay = nil }
        // The last one that worked stays first, also one that the Mac there does not know of. By a host of the user's configuration
        // none has: the old one is only better than nothing.
        let worked = mac.addresses.first { route.way == .direct && $0.host.lowercased() == route.host && $0.port == route.port }
        let first = worked ?? (told.isEmpty ? mac.addresses.first : nil)
        mac.addresses = (first.map { [$0] } ?? []) + told.filter { $0 != first }
        // One, so the list does not grow with the places this Mac has been.
        if let added = mac.addedAddress, !mac.addresses.contains(added) { mac.addresses.append(added) }
        mac.lastContact = now()
    }

    // MARK: The end of ssh

    /// Returns once `ssh` has ended, with what it said when it did so by itself.
    @discardableResult
    private func close(_ process: any SSHProcess) async -> SSHOutcome? {
        let outcome = await self.outcome(of: process)
        await exitSharedConnection()
        if outcome == nil, await self.outcome(of: process) == nil {
            process.terminate()
            if await self.outcome(of: process) == nil {
                process.kill()
                _ = await process.ended()
            }
        }
        return outcome
    }

    /// `nil` when it still runs after `patience`.
    private func outcome(of process: any SSHProcess) async -> SSHOutcome? {
        let (outcomes, ended) = AsyncStream.makeStream(of: SSHOutcome.self)
        Task { ended.yield(await process.ended()) }
        let limit = Task { [clock] in
            _ = try? await clock.sleep(for: Self.patience)
            ended.finish()
        }
        defer { limit.cancel() }
        for await outcome in outcomes { return outcome }
        return nil
    }

    /// Ends one that Workdeck left behind as it crashed, or that a terminal still uses, and every terminal on it.
    private func exitSharedConnection() async {
        guard FileManager.default.fileExists(atPath: folder.controlURL(mac.id).path) else { return }
        _ = await ssh.run(["-F", folder.configURL(mac.id).path, "-O", "exit", mac.id.text], limit: Self.patience)
        try? FileManager.default.removeItem(at: folder.controlURL(mac.id))
    }

    private func set(_ new: MacStatus, _ hello: MacHello? = nil) {
        guard new != status else { return }
        status = new
        onChange?(new, hello)
    }
}

private extension MacOffline {
    /// Of all that came up in a round the lowest is told.
    var rank: Int {
        switch self {
        case .removedThere: 0
        case .notRunning, .nobodyLoggedIn, .updateThere, .updateHere: 1
        case .newInstallation: 2
        case .otherMac: 3
        case .noAnswer: 4
        }
    }

    /// Told by the Mac that was looked for.
    var isTheMacs: Bool { rank < 2 }
}
