import Foundation

/// Reads what the view shows with part 1's readers; it never writes, deletes or trims a file. One `ChatIndex` is kept,
/// so its cache of transcript peeks makes each later scan read only the chats that changed.
struct InteractiveDataSource {
    /// The instances, their chats and each project's Default Account, read together since the chats depend on both.
    struct Chats {
        var instances: [ClaudeInstance]
        var off: Set<String>
        var chats: [ChatSummary]
        var defaultAccounts: [String: String]
    }

    private let index = ChatIndex()

    func load(_ environment: CLIEnvironment) async -> InteractiveData {
        let chats = await self.chats(environment)
        var data = loadWithoutChats(environment)
        data.instances = chats.instances
        data.off = chats.off
        data.chats = chats.chats
        data.defaultAccounts = chats.defaultAccounts
        data.chatsScanned = true
        return data
    }

    /// Everything but the chats, read at once without scanning a transcript, so the view shows before the scan ends.
    func loadWithoutChats(_ environment: CLIEnvironment) -> InteractiveData {
        let store = ClaudeInstanceStore(defaults: environment.appDefaults, home: environment.home)
        var data = InteractiveData(
            macName: environment.macName(),
            home: environment.home,
            instances: store.instances,
            off: InteractiveData.off(in: store),
            limits: limits(environment),
            defaultAccounts: ChatDefaultAccounts.all(in: environment.appDefaults),
            thresholds: thresholds(environment),
            chatsScanned: false,
            tmux: environment.currentTmux(),
            userName: environment.userName,
            isSSH: environment.isSSH,
            availableUpdate: availableUpdate(environment)
        )
        loadSessions(into: &data, environment)
        return data
    }

    func chats(_ environment: CLIEnvironment) async -> Chats {
        let store = ClaudeInstanceStore(defaults: environment.appDefaults, home: environment.home)
        let instances = store.instances
        let enabled = store.enabledInstances
        let links = ChatLinkStore(defaults: environment.appDefaults).links
        // Every account is scanned; the list is what the Chats window lists (a chat linked into an account that is on
        // stays).
        let scanned = ChatAccounts.listed(await index.scan(instances, links: links), enabled: enabled)
        return Chats(
            instances: instances,
            off: InteractiveData.off(in: store),
            chats: scanned,
            defaultAccounts: ChatDefaultAccounts.all(in: environment.appDefaults)
        )
    }

    /// The live sessions, those without a prompt yet too, and each one's ancestors (`WorkdeckTmux.ancestors(of:parent:)`) as process → parent, which
    /// `InteractiveData.tmuxName(for:)` matches against the tmux panes.
    func loadSessions(into data: inout InteractiveData, _ environment: CLIEnvironment) {
        let open = CLISessions.open(in: environment)
        data.sessions = open.filter { !$0.isBlank }
        data.blankSessions = open.filter(\.isBlank)
        var parents: [Int32: Int32] = [:]
        var walked: Set<Int32> = []
        for case let pid? in open.map(\.pid) where walked.insert(pid).inserted {
            var child = pid
            for ancestor in WorkdeckTmux.ancestors(of: pid, parent: environment.parentPID) {
                parents[child] = ancestor
                child = ancestor
            }
        }
        data.parentPIDs = parents
    }

    /// The sessions in Workdeck's tmux, listed on a dispatch queue (it waits for a process, up to
    /// `TmuxSessions.callTimeout`, which must not hold a thread of the cooperative pool); empty when tmux is missing
    /// or no server runs.
    func tmuxSessions(_ environment: CLIEnvironment) async -> [TmuxSession] {
        guard let tmux = environment.currentTmux() else { return [] }
        let call = environment.tmuxCall
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: TmuxSessions.panes(tmux: tmux, call: call) ?? [])
            }
        }
    }

    /// The update the app remembers in its defaults, kept only when its build is newer than this command's app: the
    /// app forgets one only at launch, on "not found" or on skip. None outside an app (build 0), where `/update`
    /// refuses. Never the network.
    func availableUpdate(_ environment: CLIEnvironment) -> AvailableUpdate? {
        guard environment.appBuild > 0 else { return nil }
        return AvailableUpdate.remembered(in: environment.appDefaults).flatMap { $0.build > environment.appBuild ? $0 : nil }
    }

    func limits(_ environment: CLIEnvironment) -> [CLILimitsBlock] {
        CLILimits.blocks(in: environment)
    }

    func thresholds(_ environment: CLIEnvironment) -> [Int] {
        LimitsThresholds.read(from: environment.appDefaults)
    }
}
