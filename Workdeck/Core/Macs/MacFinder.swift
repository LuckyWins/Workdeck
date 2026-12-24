import Foundation
import Observation

/// An `ssh` server on this network, with the name its Mac announces, which is a stranger's.
nonisolated struct FoundService: Equatable, Sendable {
    var name: String
    var address: SSHAddress
}

nonisolated extension FoundService {
    /// `host` as Bonjour gives it, with a dot at its end; `nil` for one that is no plain name.
    init?(name: String, host: String, port: UInt16) {
        guard let address = SSHAddress("[\(host.hasSuffix(".") ? String(host.dropLast()) : host)]:\(port)") else { return nil }
        self.init(name: name, address: address)
    }
}

/// Looks for `ssh` servers on this network. `BonjourBrowser`; tests use a fake.
protocol ServiceBrowsing {
    /// `onChange` gets all there are now, one that is on several interfaces more than once, and whether macOS keeps Workdeck
    /// from the network.
    func start(_ onChange: @escaping @MainActor ([FoundService], _ refused: Bool) -> Void)
    func stop()
}

/// The Macs to pick from while one is added (other Macs spec §5): those on this network, then the hosts of the user's SSH
/// configuration.
@Observable
final class MacFinder {
    /// macOS keeps Workdeck from the network.
    private(set) var isRefused = false
    private var services: [FoundService] = []
    private var hosts: [String] = []
    /// Those of `hosts` that `ssh` has told of so far.
    private var routes: [String: SSHRoute] = [:]
    private var added: [AddedMac] = []

    @ObservationIgnored private let browser: any ServiceBrowsing
    @ObservationIgnored private let resolver: SSHResolver
    @ObservationIgnored private let facts: any MacFacts
    @ObservationIgnored private let home: URL
    /// This Mac's `.local` name.
    @ObservationIgnored private var ownName: String?
    /// Set from start to stop.
    @ObservationIgnored private var reading: Task<Void, Never>?
    /// What the browser had on the way when it was stopped is not for the next search.
    @ObservationIgnored private var search = 0

    init(browser: any ServiceBrowsing, resolver: SSHResolver, facts: any MacFacts, home: URL) {
        self.browser = browser
        self.resolver = resolver
        self.facts = facts
        self.home = home
    }

    var candidates: [MacCandidate] { rows.map(\.candidate) }

    func target(_ id: String) -> MacTarget? { rows.first { $0.candidate.id == id }?.target }

    /// While it looks already, only `added` is new.
    func start(leavingOut added: [AddedMac]) {
        self.added = added
        guard reading == nil else { return }
        ownName = facts.addresses.first(where: Self.isLocal)?.lowercased()
        browser.start { [weak self, search] services, refused in
            guard let self, self.search == search else { return }
            self.services = services
            isRefused = refused
        }
        reading = Task { await readConfiguration() }
    }

    func stop() {
        search += 1
        reading?.cancel()
        reading = nil
        browser.stop()
        (services, hosts, routes, isRefused) = ([], [], [:], false)
    }

    private var rows: [(candidate: MacCandidate, target: MacTarget)] {
        var rows: [(candidate: MacCandidate, target: MacTarget)] = []
        for service in services.sorted(using: [KeyPathComparator(\.name, comparator: .localizedStandard), KeyPathComparator(\.address.text)]) {
            // The address, not the name: what was picked never turns into another Mac that took its name.
            let (host, id) = (service.address.host, "network/\(service.address.text)")
            guard !isOwn(host), !added.contains(where: { isAt(host, $0) }), !rows.contains(where: { $0.candidate.id == id }) else { continue }
            let announced = MacName.clean(service.name)
            let name = MacName.isUnseen(announced) ? host : announced
            rows.append((MacCandidate(id: id, name: name, detail: host, kind: .network), .found(name: name, address: service.address)))
        }
        for host in hosts {
            // `git` is the user of a code host, not of a Mac.
            guard let route = routes[host], route.user != "git", let address = SSHAddress("[\(route.host)]:\(route.port)"),
                  !added.contains(where: { $0.configHost == host }) else { continue }
            // Behind a jump a `.local` name is one of another network.
            if route.way == .direct, isOwn(route.host) || added.contains(where: { $0.user == route.user && isAt(route.host, $0) }) { continue }
            let detail = route.through.map { "through \($0)" } ?? address.text
            rows.append((MacCandidate(id: "config/\(host)", name: host, detail: detail, kind: .config), .configHost(host)))
        }
        return rows
    }

    private func isOwn(_ host: String) -> Bool { host.lowercased() == ownName }

    /// By its `.local` name: an IP address may be another Mac's on this network.
    private func isAt(_ host: String, _ mac: AddedMac) -> Bool {
        Self.isLocal(host) && mac.addresses.contains { $0.host.lowercased() == host.lowercased() }
    }

    private static func isLocal(_ host: String) -> Bool { host.lowercased().hasSuffix(".local") }

    /// Asks `ssh` about four hosts at a time; each is listed as soon as it is known.
    private func readConfiguration() async {
        let hosts = await Self.hosts(in: resolver.configuration ?? home.appending(path: ".ssh/config"), home: home)
        guard !Task.isCancelled else { return }
        self.hosts = hosts
        await withTaskGroup(of: (String, SSHRoute?).self) { [resolver] group in
            var left = hosts[...]
            func askNext() {
                guard let host = left.popFirst() else { return }
                group.addTask { (host, await resolver.route(host, within: .seconds(2))) }
            }
            for _ in 0..<4 { askNext() }
            for await (host, route) in group {
                guard !Task.isCancelled else { return }
                routes[host] = route
                askNext()
            }
        }
    }

    @concurrent
    private nonisolated static func hosts(in file: URL, home: URL) async -> [String] { SSHConfigHosts.read(file, home: home) }
}
