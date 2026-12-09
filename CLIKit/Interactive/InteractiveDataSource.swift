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
        return InteractiveData(
            macName: environment.macName(),
            instances: chats.instances,
            chats: chats.chats,
            sessions: sessions(environment),
            limits: limits(environment),
            defaultAccounts: chats.defaultAccounts,
            thresholds: thresholds(environment)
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

    func limits(_ environment: CLIEnvironment) -> [CLILimitsBlock] {
        CLILimits.blocks(in: environment)
    }

    func thresholds(_ environment: CLIEnvironment) -> [Int] {
        LimitsThresholds.read(from: environment.appDefaults)
    }
}
