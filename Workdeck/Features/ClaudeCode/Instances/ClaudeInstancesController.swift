import Foundation
import Observation
import OSLog

/// Adds, signs in to and removes Claude Code instances (spec §5.1).
@Observable
final class ClaudeInstancesController {
    private(set) var instances: [ClaudeInstance]
    /// Signed-in account emails by instance name.
    private(set) var accounts: [String: String] = [:]
    /// Plan labels ("Pro", "Team 5x") by instance name.
    private(set) var plans: [String: String] = [:]
    /// The instances known to have no one signed in. One not read yet, or whose file cannot be read, is not among them.
    private(set) var signedOut: Set<String> = []
    /// The Claude Code tool shows plans next to each account's limits; it gets the names that were not read.
    @ObservationIgnored var onAccountsRefreshed: ((Set<String>) -> Void)?
    /// Notes about an instance's alias, e.g. an existing one that Workdeck left alone.
    private(set) var aliasNotes: [String: String] = [:]
    var error: String?
    /// A command Terminal could not run, offered for copying.
    var failedCommand: String?
    /// The alias line Workdeck could not remove from `~/.zshrc`, for the user to delete.
    var aliasLeftBehind: String?
    /// The Claude Code tool connects a new instance and cleans up a removed one.
    @ObservationIgnored var onAdded: ((ClaudeInstance) -> Void)?
    @ObservationIgnored var onRemoving: ((ClaudeInstance) -> Void)?
    /// Called after an account was turned on or off: by its switch, or by the store when an Add or a Remove changed
    /// another account (a Remove of the last account on turns `main` back on).
    @ObservationIgnored var onPowerChanged: ((ClaudeInstance, Bool) -> Void)?
    /// The names of the accounts that are off, as the store holds them.
    private var offNames: Set<String> = []

    @ObservationIgnored let home: URL
    @ObservationIgnored private let store: ClaudeInstanceStore
    @ObservationIgnored private let aliasFile: ShellAliasFile
    @ObservationIgnored private let launcher: any TerminalLaunching

    init(store: ClaudeInstanceStore, aliasFile: ShellAliasFile, launcher: any TerminalLaunching) {
        self.store = store
        self.aliasFile = aliasFile
        self.launcher = launcher
        home = store.home
        instances = store.instances
        syncOff()
    }

    /// The instances that are on, in the list's order.
    var enabledInstances: [ClaudeInstance] {
        instances.filter { isOn($0) }
    }

    func isOn(_ instance: ClaudeInstance) -> Bool {
        isOn(named: instance.name)
    }

    /// Whether the account with this name is on; `main` is the main account.
    func isOn(named name: String) -> Bool {
        !offNames.contains(name)
    }

    func setOn(_ instance: ClaudeInstance, _ on: Bool) throws(AccountPowerError) {
        let wasOn = store.isOn(instance.name)
        try store.setOn(instance.name, on)
        syncOff()
        guard wasOn != on else { return }
        WorkdeckLog.chats.notice("Turned instance \(instance.name, privacy: .public) \(on ? "on" : "off", privacy: .public)")
        onPowerChanged?(instance, on)
    }

    private func syncOff() {
        offNames = store.offNames
    }

    /// Reads the off set again after an Add or a Remove and announces every account in the list whose state differs
    /// from `before` (the off set as it was), as the switch would.
    private func syncOffAnnouncing(since before: Set<String>) {
        syncOff()
        for instance in instances where before.contains(instance.name) != offNames.contains(instance.name) {
            let on = isOn(instance)
            WorkdeckLog.chats.notice("Turned instance \(instance.name, privacy: .public) \(on ? "on" : "off", privacy: .public)")
            onPowerChanged?(instance, on)
        }
    }

    /// `~/.zshrc`, where the aliases go.
    var aliasFileURL: URL {
        aliasFile.url
    }

    func validate(_ name: String) -> InstanceNameError? {
        store.validate(name)
    }

    /// Creates the folder (an existing one is used as it is), adds the alias and the instance, then opens Terminal to
    /// sign in unless the folder is signed in already. Returns whether the instance was added; why not is in `error`.
    @discardableResult
    func add(named name: String) async -> Bool {
        error = addWithoutSignIn(named: name)
        guard error == nil else { return false }
        await refreshAccounts()
        if accounts[name] == nil {
            await signIn(.extra(named: name, home: home))
        }
        return true
    }

    /// The window's Add up to the sign-in, at once: the command line signs in itself and reads the accounts through
    /// its own checks (CLI settings spec §5.4, §6.3). Opens no Terminal, leaves `error` to the window and reads no
    /// account itself, though `onAdded` lets the Claude Code tool read the new account's `.claude.json` (the app link
    /// checks it first); `nil` once added, else why not.
    func addWithoutSignIn(named name: String) -> String? {
        if let problem = store.validate(name) {
            return problem.message
        }
        let instance = ClaudeInstance.extra(named: name, home: home)
        do {
            try FileManager.default.createDirectory(at: instance.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return "Could not create \(instance.displayPath(home: home)): \(error.localizedDescription)"
        }
        do {
            if try aliasFile.add(instance) == .foreignAlias {
                aliasNotes[name] = "Uses your existing \(instance.command) alias."
            }
        } catch {
            aliasNotes[name] = "Could not update ~/.zshrc. Add this line yourself: \(ShellAliasFile.line(for: instance))"
        }
        let offBefore = offNames
        do {
            _ = try store.add(name)
        } catch {
            return error.message
        }
        instances = store.instances
        syncOff()
        onAdded?(instance)
        WorkdeckLog.chats.notice("Added instance \(name, privacy: .public)")
        syncOffAnnouncing(since: offBefore)
        return nil
    }

    func signIn(_ instance: ClaudeInstance) async {
        guard let command = ShellCommand.claude(instance, in: home) else { return }
        if !(await launcher.open(command)) {
            failedCommand = command
            WorkdeckLog.chats.error("Could not open Terminal to sign in to \(instance.name, privacy: .public)")
        }
    }

    /// Removes Workdeck's alias and forgets the instance; its folder and login stay.
    func remove(_ instance: ClaudeInstance) {
        guard !instance.isMain else { return }
        onRemoving?(instance)
        do {
            try aliasFile.remove(instance)
        } catch {
            aliasLeftBehind = ShellAliasFile.line(for: instance)
        }
        let offBefore = offNames
        store.remove(instance.name)
        instances = store.instances
        syncOff()
        accounts[instance.name] = nil
        signedOut.remove(instance.name)
        aliasNotes[instance.name] = nil
        WorkdeckLog.chats.notice("Removed instance \(instance.name, privacy: .public)")
        syncOffAnnouncing(since: offBefore)
    }

    /// Reads each instance's signed-in account off the main actor; the instances named in `skipped` are not read and
    /// keep what was read before.
    func refreshAccounts(skipping skipped: Set<String> = []) async {
        let instances = self.instances.filter { !skipped.contains($0.name) }
        let (found, nowSignedOut) = await Task.detached {
            var found: [String: InstanceAccountReader.Account] = [:]
            var signedOut: Set<String> = []
            for instance in instances {
                switch InstanceAccountReader.signIn(in: instance.accountFile) {
                case let .signedIn(account): found[instance.name] = account
                case .signedOut: signedOut.insert(instance.name)
                case .unknown: break
                }
            }
            return (found, signedOut)
        }.value
        let kept = Set(self.instances.map(\.name)).intersection(skipped)
        accounts = accounts.filter { kept.contains($0.key) }.merging(found.compactMapValues(\.email)) { _, new in new }
        signedOut = signedOut.intersection(kept).union(nowSignedOut)
        plans = plans.filter { kept.contains($0.key) }.merging(found.compactMapValues(\.plan)) { _, new in new }
        onAccountsRefreshed?(skipped)
    }

}
