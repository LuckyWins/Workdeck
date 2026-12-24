import Foundation
import Observation
import OSLog

/// An added Mac as the list, Settings and the terminal show it.
nonisolated struct SeenMac: Identifiable, Equatable, Sendable, DescribedByType {
    let id: MacID
    /// The short one, given here or suggested, with a number when another has the same (`MacShortName`).
    var name: String
    /// The computer's own, with its chip when another has the same.
    var fullName: String
    /// Workdeck's there.
    var version: String
    var status: MacStatus
    var icon = MacIcon.display

    var type: String { "SeenMac" }
}

/// The Macs added here, each with its connection while Workdeck runs (other Macs spec §4, §5).
@Observable
final class MacsController {
    /// How long a Mac that is being removed gets to take this one's key out.
    static let forgetLimit: Duration = .seconds(5)

    private(set) var macs: [SeenMac] = []
    /// Their chats.
    let others: OtherMacs

    @ObservationIgnored private let store: MacsStore
    @ObservationIgnored private let folder: MacsFolder
    @ObservationIgnored private let facts: any MacFacts
    @ObservationIgnored private let ssh: any SSHRunning
    @ObservationIgnored private let resolver: SSHResolver
    @ObservationIgnored private let network: any NetworkChanges
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let now: () -> Date
    /// Begins an activity and returns what ends it.
    @ObservationIgnored private let beginActivity: () -> () -> Void
    @ObservationIgnored private var connections: [MacConnection] = []
    /// Those of Macs that are about to be added.
    @ObservationIgnored private var checks: [MacID: MacConnection] = [:]
    @ObservationIgnored private var removing: Set<MacID> = []
    /// Those added while a check or a removal still had an `ssh` for them, which connect after it: both use the same files.
    @ObservationIgnored private var added: Set<MacID> = []
    /// Held while a Mac is connected.
    @ObservationIgnored private var endActivity: (() -> Void)?

    init(store: MacsStore, folder: MacsFolder, facts: any MacFacts, ssh: any SSHRunning, resolver: SSHResolver, network: any NetworkChanges,
         clock: any Clock<Duration> = ContinuousClock(), now: @escaping () -> Date = { Date() },
         beginActivity: @escaping () -> () -> Void = MacsController.holdOffAppNap) {
        var folder = folder
        folder.salt = store.salt
        self.store = store
        self.folder = folder
        self.facts = facts
        self.ssh = ssh
        self.resolver = resolver
        self.network = network
        self.clock = clock
        self.now = now
        self.beginActivity = beginActivity
        others = OtherMacs(clock: clock)
    }

    /// The Mac may still sleep.
    nonisolated static func holdOffAppNap() -> () -> Void {
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Linked to another Mac")
        return { ProcessInfo.processInfo.endActivity(activity) }
    }

    /// What `ssh` reads of a Mac's connection, for the terminals that share it.
    func configURL(of id: MacID) -> URL { folder.configURL(id) }

    func start() {
        removeLeftBehind()
        store.macs.forEach(connect)
        network.onChange = { [weak self] in self?.tryAll() }
        network.start()
    }

    /// As Workdeck quits, which waits for nothing.
    func stop() {
        checks.values.forEach { $0.quit() }
        checks = [:]
        for connection in connections {
            connection.quit()
            save(connection.mac)
        }
        hold(false)
    }

    /// Also starts Workdeck there when it does not run.
    func tryNow(_ id: MacID) {
        // A check has its files.
        guard checks[id] == nil else { return }
        connection(id)?.tryNow()
    }

    /// Someone signed in to a Mac that is in the list: when it does not answer, it is tried again, that way first. `true` when it
    /// had not been known; it is kept once a link came over it.
    func tryNow(at login: AddedMac) -> Bool {
        guard let connection = connection(login.id), case .offline = connection.status else { return false }
        var isNew = false
        if let address = login.addedAddress {
            isNew = !connection.mac.addresses.contains(address)
            connection.newWay = .address(address)
        } else if let host = login.configHost {
            isNew = host != connection.mac.configHost
            connection.newWay = .configHost(host)
        }
        tryNow(login.id)
        return isNew
    }

    /// Those that do not answer, at once.
    func tryAll() {
        connections.forEach { $0.tryAgain() }
    }

    /// Its short name; an empty one gives the suggestion back.
    func rename(_ id: MacID, to name: String) {
        guard let connection = connection(id) else { return }
        let given = MacShortName.clean(name)
        connection.mac.givenName = given.isEmpty ? nil : given
        save(connection.mac)
        show()
    }

    /// The suggested one is not kept, so that it follows the computer's name.
    func setIcon(_ id: MacID, to icon: MacIcon) {
        guard let connection = connection(id) else { return }
        connection.mac.givenIcon = icon == .suggested(connection.mac.name) ? nil : icon.rawValue
        save(connection.mac)
        show()
    }

    // MARK: Adding and removing

    /// Adds a Mac that has let this one's key in, once a link with that key worked; `false` when none did. From the hello on the
    /// Mac there keeps the key, so it is saved here in that moment, whatever becomes of the caller. When it cannot be, the Mac
    /// there is asked to forget this one while the link holds; `MacAddError.keyStays` when it does not say that it did.
    func addOnceLinked(_ mac: AddedMac) async throws -> Bool {
        var (mac, failure) = (mac, (any Error)?.none)
        let hello = await check(mac) { [self] link, hello in
            do {
                mac = try keep(mac, named: hello.addresses.compactMap { SSHAddress($0) })
            } catch {
                failure = await forget(over: link) ? error : MacAddError.keyStays
            }
        }
        if let failure { throw failure }
        guard hello != nil else { return false }
        try add(mac)
        return true
    }

    /// One round without a row; `nil` when no way there led to a hello. With the hello comes `onHello`, while the link holds.
    func check(_ mac: AddedMac, onHello: @escaping (MacConnection, MacHello) async -> Void = { _, _ in }) async -> MacHello? {
        guard checks[mac.id] == nil else { return nil }
        let check = connection(for: mac)
        checks[mac.id] = check
        // The Mac is added again: both have the same files. One that waits for Try Now goes on waiting.
        let old = connection(mac.id).flatMap { $0.isRunning ? $0 : nil }
        await old?.suspend()
        let hello = await check.check { await onHello(check, $0) }
        // Workdeck quits.
        guard checks.removeValue(forKey: mac.id) != nil else { return hello }
        // Its end does the rest.
        if removing.contains(mac.id) { return hello }
        if let current = connection(mac.id) {
            if added.remove(mac.id) != nil || current === old { current.start() }
        } else {
            removeFiles(of: mac.id)
        }
        return hello
    }

    /// Takes the place of the one with its ID, whose given name stays.
    func add(_ mac: AddedMac) throws {
        let mac = try keep(mac)
        let isBusy = checks[mac.id] != nil || removing.contains(mac.id)
        if isBusy { added.insert(mac.id) }
        guard let old = connection(mac.id) else { return connect(mac) }
        if !isBusy { old.start() }
        show()
    }

    /// `true` when that Mac took this one's key out. It is gone from here either way.
    func remove(_ id: MacID) async -> Bool {
        guard let connection = connection(id), removing.insert(id).inserted else { return false }
        // First, so that one added meanwhile stays.
        do {
            try store.remove(id)
        } catch {
            WorkdeckLog.macs.error("a removed Mac could not be taken out of the list's file")
        }
        let isForgotten = await forget(over: connection)
        await connection.stop()
        connections.removeAll { $0 === connection }
        removing.remove(id)
        if added.contains(id) {
            connect(connection.mac)
        } else if checks[id] == nil {
            removeFiles(of: id)
        }
        show()
        return isForgotten
    }

    // MARK: Parts

    /// In the list's file, as it will be shown. The row it takes the place of has it from now on, and would write its own back.
    /// What only the user knew of the way there stays, unless there is something new of that kind: `named` are the addresses that
    /// the Mac there knows by itself.
    private func keep(_ mac: AddedMac, named: [SSHAddress] = []) throws -> AddedMac {
        var mac = mac
        let old = connection(mac.id)
        mac.givenName = mac.givenName ?? old?.mac.givenName
        mac.givenIcon = mac.givenIcon ?? old?.mac.givenIcon
        mac.configHost = mac.configHost ?? old?.mac.configHost
        if let added = old?.mac.addedAddress {
            if mac.addedAddress.map(named.contains) ?? true { mac.addedAddress = added }
            if mac.addedAddress == added, !mac.addresses.contains(added) { mac.addresses.append(added) }
        }
        try store.save(mac)
        old?.mac = mac
        return mac
    }

    /// `true` when that Mac took this one's key out.
    private func forget(over connection: MacConnection) async -> Bool {
        let limit = Task { [clock] in
            // An ask has no limit of its own; it ends with the link.
            if (try? await clock.sleep(for: Self.forgetLimit)) != nil { await connection.stop() }
        }
        defer { limit.cancel() }
        return await connection.ask(.forget) == .done
    }

    private func connection(_ id: MacID) -> MacConnection? { connections.first { $0.mac.id == id } }

    private func connection(for mac: AddedMac) -> MacConnection {
        MacConnection(mac: mac, folder: folder, ssh: ssh, resolver: resolver, clock: clock, now: now,
                      hello: { [unowned self] in hello }, writeKnownHosts: { [unowned self] in try writeKnownHosts() })
    }

    private func connect(_ mac: AddedMac) {
        let connection = connection(for: mac)
        connection.onChange = { [weak self, unowned connection] status, _ in self?.changed(connection, status) }
        connection.onState = { [weak self, id = mac.id] in self?.others.receive($0, from: id) }
        connections.append(connection)
        if checks[mac.id] == nil {
            added.remove(mac.id)
            connection.start()
        }
        show()
    }

    private func changed(_ connection: MacConnection, _ status: MacStatus) {
        save(connection.mac)
        show()
        let state = switch status {
        case .connecting: "connecting"
        case .connected: "connected"
        case .offline(let reason, _): "offline, \(reason)"
        }
        WorkdeckLog.macs.notice("a Mac seen from here: \(state, privacy: .public); \(self.connected) of \(self.macs.count) connected")
    }

    private var connected: Int { macs.count { if case .connected = $0.status { true } else { false } } }

    /// Only one that is in the list, and when it changed.
    private func save(_ mac: AddedMac) {
        guard let saved = store.macs.first(where: { $0.id == mac.id }), saved != mac else { return }
        do {
            try store.save(mac)
        } catch {
            WorkdeckLog.macs.error("what a Mac said of itself could not be written")
        }
    }

    private func show() {
        let short = MacShortName.distinct(connections.map { connection in
            // One given before 1.5.2 may be longer.
            let given = connection.mac.givenName.map(MacShortName.clean) ?? ""
            return given.isEmpty ? MacShortName.suggested(connection.mac.name) : given
        })
        let own = connections.map { MacName.isUnseen($0.mac.name) ? MacName.none : $0.mac.name }
        let shown = connections.indices.map { index in
            let (connection, name) = (connections[index], own[index])
            let mac = connection.mac
            let isShared = own.count { $0 == name } > 1 && !mac.chip.isEmpty
            return SeenMac(id: mac.id, name: short[index], fullName: isShared ? "\(name) (\(mac.chip))" : name, version: mac.version,
                           status: connection.status, icon: mac.givenIcon.flatMap(MacIcon.init) ?? .suggested(mac.name))
        }
        if shown != macs { macs = shown }
        others.update(shown)
        hold(connected > 0)
    }

    /// App Nap would hold the link's timers back, and the other side takes a silent one for gone.
    private func hold(_ isLinked: Bool) {
        if !isLinked {
            endActivity?()
            endActivity = nil
        } else if endActivity == nil {
            endActivity = beginActivity()
        }
    }

    /// This Mac's. Without its host keys: nobody comes here by this link.
    private var hello: MacHello {
        MacHello(id: store.id, name: facts.computerName, user: facts.userName, model: facts.model, chip: facts.chip, version: facts.appVersion,
                 oldest: MacHello.versions.lowerBound, newest: MacHello.versions.upperBound, addresses: facts.addresses, hostKeys: [])
    }

    /// One file for all of them.
    private func writeKnownHosts() throws {
        let known = connections.map(\.mac).filter { checks[$0.id] == nil } + checks.values.map(\.mac)
        try PrivateFile.write(Data(SSHConfiguration.knownHosts(known).utf8), to: folder.knownHostsURL)
    }

    /// Of a Mac that was being checked or removed as Workdeck ended.
    private func removeLeftBehind() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder.url, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "conf" {
            let id = MacID(file.deletingPathExtension().lastPathComponent)
            if let id, !store.macs.contains(where: { $0.id == id }) { removeFiles(of: id) }
        }
    }

    private func removeFiles(of id: MacID) {
        for url in [folder.configURL(id), folder.controlURL(id)] { try? FileManager.default.removeItem(at: url) }
        if connections.isEmpty, checks.isEmpty {
            try? FileManager.default.removeItem(at: folder.knownHostsURL)
        } else {
            try? writeKnownHosts()
        }
    }
}
