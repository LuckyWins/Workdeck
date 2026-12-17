import Foundation

/// The extra instances, by name, in `UserDefaults`; the main instance is always first (spec §4).
final class ClaudeInstanceStore {
    static let key = "claudeInstances.list"
    /// The names of the accounts that are off, `main` included; an account off is only hidden.
    static let offKey = "claudeInstances.off"

    let home: URL
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.defaults = defaults
        self.home = home
    }

    var instances: [ClaudeInstance] {
        [.main(home: home)] + names.map { .extra(named: $0, home: home) }
    }

    func validate(_ name: String) -> InstanceNameError? {
        InstanceNameError.check(name, existing: names)
    }

    func add(_ name: String) throws(InstanceNameError) -> ClaudeInstance {
        if let error = validate(name) {
            throw error
        }
        defaults.set(names + [name], forKey: Self.key)
        storeOff(storedOff.subtracting([name]))
        return .extra(named: name, home: home)
    }

    func remove(_ name: String) {
        defaults.set(names.filter { $0 != name }, forKey: Self.key)
        storeOff(storedOff.subtracting([name]))
    }

    /// The instances that are on, in the list's order (`main` first when it is on).
    var enabledInstances: [ClaudeInstance] {
        let off = effectiveOff
        return instances.filter { !off.contains($0.name) }
    }

    /// The names of the accounts that are off: the stored names that are accounts in the list, `main` kept on when
    /// every account would be off.
    var offNames: Set<String> {
        effectiveOff
    }

    func isOn(_ name: String) -> Bool {
        !effectiveOff.contains(name)
    }

    /// Turns an account on or off. The last account on cannot be turned off.
    func setOn(_ name: String, _ on: Bool) throws(AccountPowerError) {
        guard instances.contains(where: { $0.name == name }) else { throw .unknown }
        var off = effectiveOff
        if on {
            off.remove(name)
        } else {
            off.insert(name)
            if off.count >= instances.count { throw .lastOn }
        }
        storeOff(off)
    }

    private var storedOff: Set<String> {
        Set(defaults.stringArray(forKey: Self.offKey) ?? [])
    }

    /// Writes the effective set: names of the current list only, and `main` on when every account would be off.
    private func storeOff(_ off: Set<String>) {
        defaults.set(Self.normalized(off, in: instances).sorted(), forKey: Self.offKey)
    }

    private static func normalized(_ off: Set<String>, in instances: [ClaudeInstance]) -> Set<String> {
        let known = Set(instances.map(\.name))
        var result = off.intersection(known)
        if result.count >= known.count { result.remove("main") }
        return result
    }

    /// The stored names that are accounts in the list; a hand-edited set that turns every account off keeps `main` on.
    private var effectiveOff: Set<String> {
        Self.normalized(storedOff, in: instances)
    }

    /// Stored names that are still valid; anything else in the defaults is ignored.
    private var names: [String] {
        (defaults.stringArray(forKey: Self.key) ?? []).filter { InstanceNameError.check($0, existing: []) == nil }
    }
}

/// Why an account could not be turned on or off.
nonisolated enum AccountPowerError: Error, Equatable {
    case unknown
    case lastOn

    var message: String {
        switch self {
        case .unknown: InstanceText.noSuchAccount
        case .lastOn: InstanceText.lastOnHelp
        }
    }
}
