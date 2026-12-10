import Foundation

/// Reads what the view shows with part 1's readers; it never writes, deletes or trims a file. One `ChatIndex` is kept,
/// so its cache of transcript peeks makes each later scan read only the chats that changed.
struct InteractiveDataSource {
    /// The instances, their chats and each project's Default Account, read together since the chats depend on both.
    struct Chats {
        var instances: [ClaudeInstance]
        var chats: [ChatSummary]
        var defaultAccounts: [String: String]
    }

    private let index = ChatIndex()

    func load(_ environment: CLIEnvironment) async -> InteractiveData {
        let chats = await self.chats(environment)
        var data = loadWithoutChats(environment)
        data.instances = chats.instances
        data.chats = chats.chats
        data.defaultAccounts = chats.defaultAccounts
        data.chatsScanned = true
        return data
    }

    /// Everything but the chats, read at once without scanning a transcript, so the view shows before the scan ends.
    func loadWithoutChats(_ environment: CLIEnvironment) -> InteractiveData {
        InteractiveData(
            macName: environment.macName(),
            instances: ClaudeInstanceStore(defaults: environment.appDefaults, home: environment.home).instances,
            sessions: sessions(environment),
            limits: limits(environment),
            defaultAccounts: ChatDefaultAccounts.all(in: environment.appDefaults),
            thresholds: thresholds(environment),
            chatsScanned: false,
            tmux: environment.currentTmux(),
            isSSH: environment.isSSH
        )
    }

    func chats(_ environment: CLIEnvironment) async -> Chats {
        let instances = ClaudeInstanceStore(defaults: environment.appDefaults, home: environment.home).instances
        let links = ChatLinkStore(defaults: environment.appDefaults).links
        return Chats(
            instances: instances,
            chats: await index.scan(instances, links: links),
            defaultAccounts: ChatDefaultAccounts.all(in: environment.appDefaults)
        )
    }

    func sessions(_ environment: CLIEnvironment) -> [ClaudeSession] {
        CLISessions.live(in: environment)
    }

    /// The sessions in Workdeck's tmux, listed off the main actor (it spawns a process); empty when tmux is missing or
    /// no server runs.
    func tmuxSessions(_ environment: CLIEnvironment) async -> Set<String> {
        guard let tmux = environment.currentTmux() else { return [] }
        let call = environment.tmuxCall
        return await Task.detached { TmuxRunner.sessions(tmux: tmux, call: call) ?? [] }.value
    }

    func limits(_ environment: CLIEnvironment) -> [CLILimitsBlock] {
        CLILimits.blocks(in: environment)
    }

    func thresholds(_ environment: CLIEnvironment) -> [Int] {
        LimitsThresholds.read(from: environment.appDefaults)
    }
}
