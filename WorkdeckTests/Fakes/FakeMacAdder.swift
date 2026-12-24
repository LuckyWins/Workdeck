import Foundation
import Testing
@testable import Workdeck

/// Signs in to other Macs and adds them, in memory.
@MainActor
final class FakeMacAdder: MacAdding {
    enum Call: Equatable {
        case look(MacTarget), signIn(MacTarget, user: String, password: String), redeem(MacID), add(MacID)
    }

    private(set) var calls: [Call] = []
    /// Why the next ways in do not open, in their order; the ones after them do.
    var refusals: [MacAddError] = []
    /// The same for the adding.
    var addRefusals: [MacAddError] = []
    var through: String?
    /// Whom the user's SSH configuration has for a Mac.
    var configuredUser: String?
    var onAdded: (AddedMac) -> Void = { _ in }
    /// What each way in, and each adding, waits for.
    var gate: () async -> Void = {}
    var addGate: () async -> Void = {}
    /// The `ssh` of each login.
    private var connections: [FakeSSH.Process] = []

    var openLogins: Int { connections.count { !$0.hasEnded } }

    func look(_ target: MacTarget) async -> Result<MacLogin, MacAddError> { await login(.look(target)) }

    func signIn(_ target: MacTarget, user: String, password: String) async -> Result<MacLogin, MacAddError> {
        await login(.signIn(target, user: user, password: password))
    }

    func redeem(_ invitation: MacInvitation) async -> Result<MacLogin, MacAddError> { await login(.redeem(invitation.mac)) }

    func add(_ login: MacLogin) async -> Result<AddedMac, MacAddError> {
        defer { login.close() }
        calls.append(.add(login.mac.id))
        await addGate()
        guard addRefusals.isEmpty else { return .failure(addRefusals.removeFirst()) }
        onAdded(login.mac)
        return .success(login.mac)
    }

    func configuredUser(of target: MacTarget) async -> String? { configuredUser }

    private func login(_ call: Call) async -> Result<MacLogin, MacAddError> {
        calls.append(call)
        await gate()
        guard refusals.isEmpty else { return .failure(refusals.removeFirst()) }
        let process = FakeSSH.Process(read: -1, write: -1) {}
        connections.append(process)
        let ssh = PairingSSH(process: process, channel: MemoryChannel.pair().0, clock: ManualClock(), means: .keys)
        return .success(MacLogin(hello: .made(), through: through, mac: .made(), ssh: ssh))
    }
}

/// Other Macs for Control Room's list and its cards: two on the network, one in the SSH configuration, and those added. Nothing
/// looks at the network or runs `ssh`.
@MainActor
final class ControlRoomMacsFixture {
    private struct Facts: MacFacts {
        var computerName = "MacBook Pro"
        var userName = "sam"
        var model = "Mac16,7"
        var chip = "M5 Pro"
        var hardwareID = "HARDWARE-ONE"
        var appVersion = "1.5.0"
        var addresses = ["macbook-pro.local"]
    }

    private final class Browser: ServiceBrowsing {
        var onChange: (@MainActor ([FoundService], Bool) -> Void)?
        func start(_ onChange: @escaping @MainActor ([FoundService], _ refused: Bool) -> Void) { self.onChange = onChange }
        func stop() { onChange = nil }
    }

    private final class Network: NetworkChanges {
        var onChange: (() -> Void)?
        func start() {}
    }

    static let mini = "network/mac-mini.local"
    static let studio = "network/studio.local"
    static let office = "config/office-mini"

    let adder = FakeMacAdder()
    let clock = ManualClock()
    let ssh = FakeSSH()
    let controller: MacsController
    let finder: MacFinder
    private let browser = Browser()
    private let store: MacsStore
    /// How often Settings → Macs was opened.
    private(set) var settingsOpened = 0
    /// The `workdeck` command looks for Macs.
    var isCommandLooking = false

    /// `added` is in the list already; `start()` connects it as `ssh.answers` say.
    init(added: [AddedMac] = []) throws {
        let (folder, home) = (MacsFolder.made(), makeTemporaryDirectory())
        store = MacsStore(folder: folder, facts: Facts())
        try added.forEach(store.save)
        let resolver = SSHResolver(ssh: ssh, configuration: nil)
        controller = MacsController(store: store, folder: folder, facts: Facts(), ssh: ssh, resolver: resolver, network: Network(), clock: clock,
                                    now: { fixedNow })
        finder = MacFinder(browser: browser, resolver: resolver, facts: Facts(), home: home)
        try FileManager.default.createDirectory(at: home.appending(path: ".ssh"), withIntermediateDirectories: true)
        try Data("Host office-mini\n".utf8).write(to: home.appending(path: ".ssh/config"))
        ssh.routes["office-mini"] = "hostname 10.0.0.9\nport 22\nuser sam\nproxyjump gate.example.com\n"
    }

    /// As in the list's file.
    var stored: [AddedMac] { store.macs }
    var isLooking: Bool { browser.onChange != nil }

    /// Who is on the network now.
    func announce(_ names: [String] = ["Mac mini", "Studio"]) {
        browser.onChange?(names.map { name in
            FoundService(name: name, address: SSHAddress("\(name.lowercased().replacing(" ", with: "-")).local")!)
        }, false)
    }

    var sources: AddMacSources {
        AddMacSources(finder: finder, adder: adder, macs: controller, added: { [store] in store.macs },
                      isCommandLooking: { [unowned self] in isCommandLooking }, now: { fixedNow }, clock: clock)
    }

    /// Mac mini gets into the list as it is added, and connects. The test stops `controller`.
    func addsForReal() {
        ssh.answers["mac-mini.local"] = .mac(.made())
        adder.onAdded = { [controller] in try? controller.add($0) }
    }

    /// The added Mac says how it is there, once it is connected.
    func says(hooks: Bool, tmux: Bool) async {
        #expect(await yields { if case .connected? = controller.macs.first?.status { true } else { false } })
        controller.others.receive(MacState(chats: [], hasTmux: tmux, hasClaudeHooks: hooks, hasCodexHooks: false), from: .mini)
    }

    var macs: ControlRoomMacs {
        ControlRoomMacs(controller: controller, adding: sources, openMacsSettings: { [weak self] in self?.settingsOpened += 1 })
    }

    /// An invitation from Mac mini, good for as many more seconds.
    static func invitation(for seconds: TimeInterval = 9 * 60 + 41) -> String {
        MacInvitation(mac: .mini, name: "Mac mini", user: "sam", addresses: [SSHAddress("mac-mini.local")!],
                      hostKey: SSHKeyPair(seed: Data(0..<32))!.publicKey, key: SSHKeyPair(), until: fixedNow.addingTimeInterval(seconds)).text
    }
}
