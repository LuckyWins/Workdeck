import Foundation
import Observation
import OSLog

/// An invitation that is open. Whoever has its text can connect, so the descriptions leave it out.
nonisolated struct OpenInvitation: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    let text: String
    let until: Date

    var description: String { "OpenInvitation" }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// The Macs that see this one (other Macs spec §4, §5, §10): who is let in, their links, and how one is added and removed.
/// Who is let in is what `authorized_keys` says at that moment; nothing here remembers it.
@Observable
final class VisitorsController: VisitorsControlling {
    nonisolated struct Visitor: Identifiable, Equatable, Sendable {
        let id: MacID
        var name: String
        /// `nil` while it has no link.
        var connectedSince: Date?
        /// `nil` when it never had one.
        var lastSeen: Date?
    }

    /// A Mac's link from its first moment, before the hello, so that Remove ends one that is only opening.
    private final class Link {
        let id: MacID
        /// The fingerprint of the key it came by.
        let key: String
        let channel: any LineChannel
        var session: LinkSession?
        /// Both have said hello.
        var since: Date?
        /// It is over once the answer that is on its way is out.
        var endsWithAnswer = false
        /// The chats of this Mac it shows: each lasts as long as the command that runs its tmux client, and no longer than the link.
        var terminals: [any LineChannel] = []
        /// Those that may open. Weak, so one whose connection never comes takes no place.
        var places: [Place] = []

        struct Place { weak var place: TerminalPlace? }

        init(id: MacID, key: String, channel: any LineChannel) {
            (self.id, self.key, self.channel) = (id, key, channel)
        }

        func end() {
            endTerminals()
            if let session { session.end() } else { channel.close() }
        }

        func endTerminals() {
            terminals.forEach { $0.close() }
            terminals = []
        }
    }

    /// Macs linked at once.
    nonisolated static let maxLinks = 8
    /// Of one Mac at once.
    nonisolated static let maxTerminals = 10
    /// A key that was let in has this long for its first link.
    nonisolated static let firstLinkLimit: TimeInterval = 60
    nonisolated static let invitationLimit: TimeInterval = 600
    nonisolated static let hostKeysLimit: TimeInterval = 60
    /// When a Mac was last here is written at a link's end, and as one begins only when what is written is older than this: a Mac
    /// that comes and goes would keep the disk busy.
    nonisolated static let lastSeenLimit: TimeInterval = 60
    /// A Mac's new name is taken this long after its last one at the earliest: each is written to `authorized_keys`.
    nonisolated static let renameLimit: TimeInterval = 60
    private nonisolated static let notChanged = "Workdeck could not change authorized_keys."

    private(set) var visitors: [Visitor] = []
    private(set) var invitation: OpenInvitation?
    /// Settings put it on the pasteboard.
    var isInvitationCopied = false
    /// `nil` until it was looked for.
    private(set) var isRemoteLoginOn: Bool?
    /// Settings is still to scroll to the Macs (`SettingsReveal`); a click on the notch's alert asks for it.
    var asksForSettings = false
    /// A new Mac has its first link; told with its name.
    @ObservationIgnored var onNewVisitor: ((String) -> Void)?
    /// Whether Workdeck's tmux has a session of this name now; `nil` when it could not be listed.
    @ObservationIgnored var hasSession: (String) async -> Bool? = { _ in nil }

    /// This Mac's chats, for every Mac with a link.
    @ObservationIgnored var states: MacStateSource? {
        didSet { states?.onState = { [weak self] in self?.tell($0) } }
    }

    @ObservationIgnored private let store: MacsStore
    @ObservationIgnored private let facts: any MacFacts
    @ObservationIgnored private let keys: AuthorizedKeys
    @ObservationIgnored private let hostKeys: any HostKeyReading
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let now: () -> Date
    /// Begins an activity and returns what ends it.
    @ObservationIgnored private let beginActivity: () -> () -> Void

    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var links: [MacID: Link] = [:] {
        didSet {
            if links.isEmpty {
                endActivity?()
                endActivity = nil
            } else if endActivity == nil {
                endActivity = beginActivity()
            }
            watchStates()
        }
    }
    @ObservationIgnored private var endActivity: (() -> Void)?
    /// Those that were let in and had no link yet, each with what takes its line out again.
    @ObservationIgnored private var unproven: [MacID: Task<Void, Never>] = [:]
    /// The open invitation's name in `authorized_keys`, and what ends it.
    @ObservationIgnored private var invited: (id: String, end: Task<Void, Never>)?
    @ObservationIgnored private var renamedAt: [MacID: Date] = [:]
    @ObservationIgnored private var keptHostKeys: (keys: [SSHPublicKey], at: Date)?
    @ObservationIgnored private var readingHostKeys: Task<[SSHPublicKey]?, any Error>?

    init(
        store: MacsStore, facts: any MacFacts, keys: AuthorizedKeys, hostKeys: any HostKeyReading,
        clock: any Clock<Duration> = ContinuousClock(), now: @escaping () -> Date = { Date() },
        beginActivity: @escaping () -> () -> Void = MacsController.holdOffAppNap
    ) {
        self.store = store
        self.facts = facts
        self.keys = keys
        self.hostKeys = hostKeys
        self.clock = clock
        self.now = now
        self.beginActivity = beginActivity
    }

    /// An invitation a crash left behind goes, and the keys' lines follow the app if it has moved.
    func start() {
        isRunning = true
        change("old invitations") { try keys.removeInvitations { _ in true } }
        change("paths") { try keys.correctPaths() }
        updateList()
    }

    func stop() {
        isRunning = false
        cancelInvitation()
        // Their minute would end with Workdeck, and the keys stay good.
        for (id, end) in unproven {
            end.cancel()
            takeOutUnproven(id)
        }
        links.keys.forEach(endLink)
    }

    /// What changed outside of Workdeck: the lines, which are the list, and Remote Login; `isFresh` passes over the kept keys.
    func refresh(isFresh: Bool = false) async {
        for link in links.values where mayLink(link.id, key: link.key) == .notPaired { endLink(link.id) }
        updateList()
        _ = await currentHostKeys(isFresh: isFresh)
    }

    func hello() async -> MacHello {
        let hostKeys = await currentHostKeys() ?? []
        return MacHello(
            id: store.id, name: facts.computerName, user: facts.userName, model: facts.model, chip: facts.chip, version: facts.appVersion,
            oldest: MacHello.versions.lowerBound, newest: MacHello.versions.upperBound, addresses: facts.addresses, hostKeys: hostKeys)
    }

    // MARK: Links

    func mayLink(_ id: MacID, key: String) -> LinkRefusal? {
        do {
            // The key too: `sshd` looks at it only as a connection begins, and one that an older key opened may ask again.
            guard try keys.fingerprints(of: id).contains(key) else { return .notPaired }
            // Its own link does not count: this one takes its place, and that one may be dead without a word.
            return links.keys.count(where: { $0 != id }) < Self.maxLinks ? nil : .tooMany
        } catch {
            // Not "not paired": the Mac there would take this one for gone and not come back by itself.
            log("a link", error)
            return .failed
        }
    }

    func open(_ id: MacID, key: String, over channel: any LineChannel) {
        // The line may have gone since the request was answered.
        guard isRunning, mayLink(id, key: key) == nil else { return channel.close() }
        endLink(id)
        let link = Link(id: id, key: key, channel: channel)
        links[id] = link
        Task {
            let hello = await hello()
            // Removed, replaced or stopped meanwhile.
            if links[id] === link { begin(link, with: hello) }
        }
    }

    private func begin(_ link: Link, with hello: MacHello) {
        let id = link.id
        let session = LinkSession(channel: link.channel, hello: hello, speaksFirst: true, expects: id, clock: clock)
        session.onReady = { [weak self, weak link] hello in
            if let link { self?.linkIsReady(link, name: hello.name) }
        }
        session.onAsk = { [weak self, weak link] request in
            guard let self, let link else { return .unknownRequest }
            return refusal(of: link) ?? answer(request, of: link)
        }
        session.onAnswered = { [weak link] _, _ in
            if let link, link.endsWithAnswer { link.end() }
        }
        session.onEnd = { [weak self, weak link] end in
            if let link { self?.linkEnded(link, end) }
        }
        link.session = session
        session.start()
    }

    private func linkIsReady(_ link: Link, name: String) {
        guard links[link.id] === link else { return }
        rename(link.id, to: name)
        WorkdeckLog.macs.notice("a Mac that sees this one connected")
        let since = now(), seen = store.visitorsSeen[link.id]
        link.since = since
        // One whose Workdeck here crashed meanwhile is no longer in `unproven`, and was never here.
        let isNew = unproven[link.id] != nil || seen == nil
        unproven.removeValue(forKey: link.id)?.cancel()
        if seen.map({ abs(since.timeIntervalSince($0)) >= Self.lastSeenLimit }) ?? true { note(link.id, at: since) }
        updateList()
        if isNew, let visitor = visitors.first(where: { $0.id == link.id }) { onNewVisitor?(visitor.name) }
        if let sent = states?.sent { tell(MacStateLine(sent), to: link) }
        watchStates()
    }

    /// The chats are worked out only while a Mac is there to see them. From the first one on they go out by themselves.
    private func watchStates() {
        states?.isWatched = links.values.contains { $0.since != nil }
    }

    private func tell(_ state: MacState) {
        let state = MacStateLine(state)
        for link in links.values where link.since != nil { tell(state, to: link) }
    }

    /// A link that may not have it ends: one that stayed would show chats as they were. When only the file could not be read, the
    /// Mac there comes back by itself.
    private func tell(_ state: MacStateLine, to link: Link) {
        guard refusal(of: link) == nil else { return endLink(link.id) }
        link.session?.tell(state)
    }

    /// It may have been renamed there since. One without a name keeps the one it had.
    private func rename(_ id: MacID, to name: String) {
        guard !name.allSatisfy(\.isWhitespace), renamedAt[id].map({ abs(now().timeIntervalSince($0)) >= Self.renameLimit }) ?? true else { return }
        change("a Mac's name") {
            guard let entry = try keys.entries().first(where: { $0.id == id }), entry.name != name else { return }
            try keys.rename(id, to: name)
            renamedAt[id] = now()
        }
    }

    private func endLink(_ id: MacID) {
        links[id]?.end()
        // One that had no session yet did not take itself out.
        links[id] = nil
    }

    private func linkEnded(_ link: Link, _ end: LinkEnd) {
        link.endTerminals()
        guard links[link.id] === link else { return }
        WorkdeckLog.macs.notice("the link of a Mac that sees this one ended: \(String(describing: end), privacy: .public)")
        links[link.id] = nil
        if link.since != nil { note(link.id, at: now()) }
        updateList()
    }

    /// Everything a link asks for or is told goes through here: `nil` while it is its Mac's link, by the key that Mac has now. The line may
    /// have been replaced since it began.
    private func refusal(of link: Link) -> LinkAnswer? {
        let refusal = links[link.id] === link ? mayLink(link.id, key: link.key) : .notPaired
        switch refusal {
        case nil: return nil
        case .notPaired:
            link.endsWithAnswer = true
            return .failed("This Mac's key was replaced or removed.")
        // The file cannot be read at the moment: nothing is done, and the link stays.
        default: return .failed(Self.notChanged)
        }
    }

    private func answer(_ request: LinkRequest, of link: Link) -> LinkAnswer {
        switch request {
        case .forget:
            guard takeOut(link.id) else { return .failed(Self.notChanged) }
            link.endsWithAnswer = true
            return .done
        // A key is let in for someone signed in to this Mac, or invited, and never over a link.
        case .pair, .unknown: return .unknownRequest
        }
    }

    // MARK: Terminals

    func mayAttach(_ id: MacID, key: String, session: String) async -> Result<TerminalPlace, LinkRefusal> {
        // Nothing is run for one that may not anyway.
        if case .failure(let refusal) = linkWithRoom(id, key: key) { return .failure(refusal) }
        guard let isListed = await hasSession(session) else { return .failure(.failed) }
        guard isListed else { return .failure(.noSession) }
        // The Mac may have been removed meanwhile, or its last place taken.
        return linkWithRoom(id, key: key).map { link in
            let place = TerminalPlace()
            link.places.append(.init(place: place))
            return place
        }
    }

    func openTerminal(_ place: TerminalPlace, over channel: any LineChannel) {
        // As with a link, what was true as the request was answered may have changed.
        guard let link = links.values.first(where: { $0.places.contains { $0.place === place } }), mayLink(link.id, key: link.key) == nil
        else { return channel.close() }
        link.places.removeAll { $0.place === place }
        link.terminals.append(channel)
        Task { [weak link] in
            // The command says nothing: this waits for its end.
            for await _ in channel.lines {}
            link?.terminals.removeAll { $0 === channel }
        }
    }

    /// Only beside its Mac's link, and by the same key: whatever ends the link ends the terminals.
    private func linkWithRoom(_ id: MacID, key: String) -> Result<Link, LinkRefusal> {
        if let refusal = mayLink(id, key: key) { return .failure(refusal) }
        guard let link = links[id], link.since != nil, link.key == key else { return .failure(.failed) }
        link.places.removeAll { $0.place == nil }
        return link.terminals.count + link.places.count < Self.maxTerminals ? .success(link) : .failure(.tooMany)
    }

    // MARK: Adding and removing

    func pair(_ request: MacPairRequest, invitation id: String?) async -> LinkRefusal? {
        if let id {
            guard let invited, let invitation, id == invited.id, now() < invitation.until else { return .invitationEnded }
        }
        let isAdded = change("a new Mac") { try keys.add(request.id, name: request.name, key: request.key) }
        guard isAdded else { return .failed }
        if id != nil { cancelInvitation() }
        // One that is added again: its old key is gone, and so is the link that came with it.
        endLink(request.id)
        unproven[request.id]?.cancel()
        unproven[request.id] = after(Self.firstLinkLimit) { $0.takeOutUnproven(request.id) }
        updateList()
        return nil
    }

    /// Nobody will use a key whose adding was broken off: it must not stay good.
    private func takeOutUnproven(_ id: MacID) {
        unproven[id] = nil
        // Listed when it could not be done, so that it can be removed by hand.
        if !remove(id) { updateList() }
    }

    /// `false` when its line could not be taken out; the Mac still sees this one then.
    func remove(_ id: MacID) -> Bool {
        guard takeOut(id) else { return false }
        endLink(id)
        return true
    }

    /// The line, before the link is ended: the other way round the Mac would be back at once.
    private func takeOut(_ id: MacID) -> Bool {
        guard change("a removed Mac", { try keys.remove(id) }) else { return false }
        unproven.removeValue(forKey: id)?.cancel()
        updateList()
        return true
    }

    // MARK: Invitations

    func invite() async -> Result<OpenInvitation, LinkRefusal> {
        guard let hostKeys = await currentHostKeys() else { return .failure(isRemoteLoginOn == false ? .remoteLoginOff : .failed) }
        guard isRunning, let hostKey = hostKeys.first(where: { $0.type == SSHPublicKey.ed25519 }) else { return .failure(.failed) }
        cancelInvitation()
        let id = String(format: "%016llx", UInt64.random(in: .min ... .max))
        let key = SSHKeyPair(), until = now() + Self.invitationLimit
        let isAdded = change("an invitation") { try keys.addInvitation(id, key: key.publicKey, until: until) }
        guard isAdded else { return .failure(.failed) }
        let text = MacInvitation(
            mac: store.id, name: facts.computerName, user: facts.userName, addresses: facts.addresses.compactMap { SSHAddress($0) },
            hostKey: hostKey, key: key, until: until).text
        let open = OpenInvitation(text: text, until: until)
        invitation = open
        invited = (id, after(Self.invitationLimit) { $0.cancelInvitation() })
        return .success(open)
    }

    func cancelInvitation() {
        guard let invited else { return }
        invited.end.cancel()
        self.invited = nil
        isInvitationCopied = false
        invitation = nil
        // When it cannot be taken out, `sshd` refuses it once its time is over.
        change("an ended invitation") { try keys.removeInvitations { _ in true } }
    }

    // MARK: Parts

    /// The lines are the list. When the file cannot be read it stays as it was.
    private func updateList() {
        let entries: [AuthorizedKeys.Entry]
        do {
            entries = try keys.entries()
        } catch {
            log("the list", error)
            return
        }
        let listed = Set(entries.map(\.id))
        for id in store.visitorsSeen.keys where !listed.contains(id) { note(id, at: nil) }
        visitors = entries.filter { unproven[$0.id] == nil }.map {
            Visitor(id: $0.id, name: $0.name.allSatisfy(\.isWhitespace) ? MacName.none : $0.name,
                    connectedSince: links[$0.id]?.since, lastSeen: store.visitorsSeen[$0.id])
        }
    }

    private func note(_ id: MacID, at date: Date?) {
        do {
            try store.noteVisitor(id, at: date)
        } catch {
            WorkdeckLog.macs.error("When a Mac was last here could not be written")
        }
    }

    /// Kept for a minute, as macOS runs its key maker at each look. That nothing answered is not kept: Remote Login may be
    /// turned on any moment. Nor is a list without an ed25519 key: the first look may come before macOS has made them all.
    private func currentHostKeys(isFresh: Bool = false) async -> [SSHPublicKey]? {
        if !isFresh, let keptHostKeys, abs(now().timeIntervalSince(keptHostKeys.at)) < Self.hostKeysLimit { return keptHostKeys.keys }
        let reading = readingHostKeys ?? Task { [hostKeys] in try await hostKeys.read() }
        readingHostKeys = reading
        let look = await reading.result
        readingHostKeys = nil
        // One that failed says nothing of Remote Login.
        guard case .success(let keys) = look else {
            (keptHostKeys, isRemoteLoginOn) = (nil, nil)
            return nil
        }
        let isWhole = keys?.contains { $0.type == SSHPublicKey.ed25519 } ?? false
        keptHostKeys = isWhole ? keys.map { ($0, now()) } : nil
        isRemoteLoginOn = keys != nil
        return keys
    }

    private func after(_ limit: TimeInterval, _ work: @escaping (VisitorsController) -> Void) -> Task<Void, Never> {
        Task { [weak self, clock] in
            guard (try? await clock.sleep(for: .seconds(limit))) != nil, !Task.isCancelled, let self else { return }
            work(self)
        }
    }

    /// `false` when it was not done.
    @discardableResult
    private func change(_ what: String, _ work: () throws -> Void) -> Bool {
        do {
            try work()
            return true
        } catch {
            log(what, error)
            return false
        }
    }

    private func log(_ what: String, _ error: any Error) {
        // Another error's text could name a path.
        let reason = (error as? AuthorizedKeysError).map { "\($0)" } ?? "failed"
        WorkdeckLog.macs.error("authorized_keys, \(what, privacy: .public): \(reason, privacy: .public)")
    }
}
