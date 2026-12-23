import Foundation
import Observation
import OSLog

/// An added Mac as the list, Settings and the terminal show it.
nonisolated struct SeenMac: Identifiable, Equatable, Sendable {
    let id: MacID
    /// The one given here, else its own, with its chip when another has the same.
    var name: String
    /// Workdeck's there.
    var version: String
    var status: MacStatus
}

/// The Macs added here, each with its connection while Workdeck runs (other Macs spec §4, §5).
@Observable
final class MacsController {
    /// How long a Mac that is being removed gets to take this one's key out.
    static let forgetLimit: Duration = .seconds(5)

    private(set) var macs: [SeenMac] = []

    @ObservationIgnored private let store: MacsStore
    @ObservationIgnored private let folder: MacsFolder
    @ObservationIgnored private let facts: any MacFacts
    @ObservationIgnored private let ssh: any SSHRunning
    @ObservationIgnored private let resolver: SSHResolver
    @ObservationIgnored private let network: any NetworkChanges
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var connections: [MacConnection] = []
    /// Those of Macs that are about to be added.
    @ObservationIgnored private var checks: [MacID: MacConnection] = [:]

    init(store: MacsStore, folder: MacsFolder, facts: any MacFacts, ssh: any SSHRunning, resolver: SSHResolver, network: any NetworkChanges,
         clock: any Clock<Duration> = ContinuousClock(), now: @escaping () -> Date = { Date() }) {
        self.store = store
        self.folder = folder
        self.facts = facts
        self.ssh = ssh
        self.resolver = resolver
        self.network = network
        self.clock = clock
        self.now = now
    }

    func start() {
        store.macs.forEach(connect)
        network.onChange = { [weak self] in self?.tryAll() }
        network.start()
    }

    /// As Workdeck quits, which waits for nothing.
    func stop() {
        checks.values.forEach { $0.quit() }
        for connection in connections {
            connection.quit()
            save(connection.mac)
        }
    }

    /// Also starts Workdeck there when it does not run.
    func tryNow(_ id: MacID) {
        // A check has its files.
        guard checks[id] == nil else { return }
        connection(id)?.tryNow()
    }

    /// Those that do not answer, at once.
    func tryAll() {
        connections.forEach { $0.tryAgain() }
    }

    /// An empty name gives the Mac's own back.
    func rename(_ id: MacID, to name: String) {
        guard let connection = connection(id) else { return }
        let given = MacName.clean(name.trimmingCharacters(in: .whitespacesAndNewlines))
        connection.mac.givenName = given.isEmpty ? nil : given
        save(connection.mac)
        show()
    }

    // MARK: Adding and removing

    /// One round without a row; `nil` when no way there led to a hello.
    func check(_ mac: AddedMac) async -> MacHello? {
        guard checks[mac.id] == nil else { return nil }
        let check = connection(for: mac)
        checks[mac.id] = check
        // One that waits for Try Now, when the Mac is added again. Both have the same files.
        await connection(mac.id)?.stop()
        let hello = await check.check()
        checks[mac.id] = nil
        if connection(mac.id) == nil { removeFiles(of: mac.id) }
        return hello
    }

    /// Takes the place of the one with its ID, whose given name stays.
    func add(_ mac: AddedMac) throws {
        var mac = mac
        let old = connection(mac.id)
        mac.givenName = mac.givenName ?? old?.mac.givenName
        try store.save(mac)
        guard let old else { return connect(mac) }
        old.mac = mac
        old.start()
        show()
    }

    /// `true` when that Mac took this one's key out. It is gone from here either way.
    func remove(_ id: MacID) async -> Bool {
        guard let connection = connection(id) else { return false }
        let limit = Task { [clock] in
            // An ask has no limit of its own; it ends with the link.
            if (try? await clock.sleep(for: Self.forgetLimit)) != nil { await connection.stop() }
        }
        let isForgotten = await connection.ask(.forget) == .done
        limit.cancel()
        await connection.stop()
        connections.removeAll { $0 === connection }
        do {
            try store.remove(id)
        } catch {
            WorkdeckLog.macs.error("a removed Mac could not be taken out of the list's file")
        }
        removeFiles(of: id)
        show()
        return isForgotten
    }

    // MARK: Parts

    private func connection(_ id: MacID) -> MacConnection? { connections.first { $0.mac.id == id } }

    private func connection(for mac: AddedMac) -> MacConnection {
        MacConnection(mac: mac, folder: folder, ssh: ssh, resolver: resolver, clock: clock, now: now,
                      hello: { [unowned self] in hello }, writeKnownHosts: { [unowned self] in try writeKnownHosts() })
    }

    private func connect(_ mac: AddedMac) {
        let connection = connection(for: mac)
        connection.onChange = { [weak self, unowned connection] status, _ in self?.changed(connection, status) }
        connections.append(connection)
        connection.start()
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
        let connected = macs.count { if case .connected = $0.status { true } else { false } }
        WorkdeckLog.macs.notice("a Mac seen from here: \(state, privacy: .public); \(connected) of \(self.macs.count) connected")
    }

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
        let names = connections.map { $0.mac.givenName ?? $0.mac.name }
        let shown = zip(connections, names).map { connection, name in
            let mac = connection.mac
            let isShared = names.count { $0 == name } > 1 && !mac.chip.isEmpty
            return SeenMac(id: mac.id, name: isShared ? "\(name) (\(mac.chip))" : name, version: mac.version, status: connection.status)
        }
        if shown != macs { macs = shown }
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

    private func removeFiles(of id: MacID) {
        for url in [folder.configURL(id), folder.controlURL(id)] { try? FileManager.default.removeItem(at: url) }
        if connections.isEmpty, checks.isEmpty {
            try? FileManager.default.removeItem(at: folder.knownHostsURL)
        } else {
            try? writeKnownHosts()
        }
    }
}
