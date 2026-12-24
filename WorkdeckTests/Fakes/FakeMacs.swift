import Foundation
import Synchronization
@testable import Workdeck

/// This Mac as other Macs hear of it.
nonisolated struct FakeMacFacts: MacFacts {
    var computerName = "Mac mini"
    var userName = "sam"
    var model = "Mac16,10"
    var chip = "M5 Pro"
    var hardwareID = "HARDWARE-ONE"
    var appVersion = "1.5.0"
    var addresses = ["mac-mini.local", "192.168.1.5"]
}

nonisolated struct SetHostKeys: HostKeyReading {
    /// `nil`: Remote Login is off.
    let keys: [SSHPublicKey]?

    func read() async -> [SSHPublicKey]? { keys }
}

/// The host's keys as the test last set them.
nonisolated final class ChangingHostKeys: HostKeyReading {
    private let kept = Mutex<Result<[SSHPublicKey]?, HostKeysUnread>>(.success([SSHKeyPair().publicKey]))

    func set(_ keys: Result<[SSHPublicKey]?, HostKeysUnread>) { kept.withLock { $0 = keys } }
    func read() async throws -> [SSHPublicKey]? { try kept.withLock { $0 }.get() }
}

/// Remote Login is off, and how often that was looked for.
@MainActor final class LookedFor: HostKeyReading {
    private(set) var count = 0

    nonisolated func read() async -> [SSHPublicKey]? {
        await MainActor.run { count += 1 }
        return nil
    }
}

private final class NoNetworkChanges: NetworkChanges {
    var onChange: (() -> Void)?
    func start() {}
}

/// Other Macs over a temporary home folder: the Macs seen from here through `ssh`'s fake, and those that see this one.
@MainActor
final class FakeMacs {
    let home = makeTemporaryDirectory()
    let ssh = FakeSSH()
    let macs: MacsController
    let visitors: VisitorsController
    let keys: AuthorizedKeys
    let store: MacsStore

    init(_ added: [AddedMac] = [], isRemoteLoginOn: Bool = true, hostKeys: (any HostKeyReading)? = nil) {
        let folder = MacsFolder.made(), facts = FakeMacFacts()
        store = MacsStore(folder: folder, facts: facts)
        for mac in added { try? store.save(mac) }
        keys = AuthorizedKeys(home: home, command: URL(filePath: "/Applications/Workdeck.app/Contents/Helpers/workdeck"))
        macs = MacsController(
            store: store, folder: folder, facts: facts, ssh: ssh, resolver: SSHResolver(ssh: ssh, configuration: nil),
            network: NoNetworkChanges(), clock: ManualClock())
        visitors = VisitorsController(
            store: store, facts: facts, keys: keys, hostKeys: hostKeys ?? SetHostKeys(keys: isRemoteLoginOn ? [SSHKeyPair().publicKey] : nil),
            clock: ManualClock(), beginActivity: { {} })
        visitors.start()
    }

    /// A Mac that sees this one, last here at `seen`.
    func letIn(_ id: MacID, _ name: String, seen: Date? = nil) async throws {
        try keys.add(id, name: name, key: SSHKeyPair().publicKey)
        try store.noteVisitor(id, at: seen)
        await visitors.refresh()
    }
}
