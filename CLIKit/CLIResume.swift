import Foundation

/// `workdeck resume ID` and `workdeck new FOLDER`: continue or start a chat in this terminal. The links, checks and
/// the command come from `ChatLaunch`, as in the interactive view; the exit code is `claude`'s.
enum CLIResume {
    static func resume(id: String, account: String?, force: Bool, environment: CLIEnvironment,
                       launcher: ClaudeLaunching) async -> CLIResult {
        let instances = ClaudeInstanceStore(defaults: environment.appDefaults, home: environment.home).instances
        let links = ChatLinkStore(defaults: environment.appDefaults)
        let chats = await ChatIndex().scan(instances, links: links.links)
        guard let chat = chats.first(where: { $0.id == id }) else { return refusal("No chat with ID \"\(id)\".") }
        if let account, let unknown = unknownAccount(account, in: instances) { return unknown }
        let targetName = account ?? ContinueFlow.defaultTarget(
            for: chat,
            data: InteractiveData(macName: environment.macName(), instances: instances, defaultAccounts: ChatDefaultAccounts.all(in: environment.appDefaults))
        )
        guard let target = instances.first(where: { $0.name == targetName }),
              let owner = instances.first(where: { $0.name == chat.owner }) else {
            return refusal("No account named \"\(targetName)\".")
        }
        if !force, let session = CLISessions.live(in: environment).first(where: { $0.id == chat.id }) {
            // A title is display-only: shown on a terminal, never in piped output.
            let name = environment.isErrorTerminal ? CLIChats.displayTitle(chat) : chat.id
            return refusal("\"\(name)\" is open in \(CLIText.sanitized(session.hostName)) on this Mac. Writing to it from two places corrupts it. Use --force to continue anyway.")
        }
        switch ChatLaunch.prepare(chat: chat, target: target, owner: owner, linkStore: links) {
        case .success(let arguments): return launched(arguments, launcher: launcher)
        case .failure(let error): return refusal(error.message)
        }
    }

    static func new(folder: String, account: String?, environment: CLIEnvironment, launcher: ClaudeLaunching) async -> CLIResult {
        let instances = ClaudeInstanceStore(defaults: environment.appDefaults, home: environment.home).instances
        if let account, let unknown = unknownAccount(account, in: instances) { return unknown }
        let url = resolved(folder, home: environment.home)
        let targetName: String
        if let account {
            targetName = account
        } else {
            let links = ChatLinkStore(defaults: environment.appDefaults).links
            targetName = await defaultAccount(for: url, instances: instances, links: links, defaults: environment.appDefaults)
        }
        guard let target = instances.first(where: { $0.name == targetName }) else {
            return refusal("No account named \"\(targetName)\".")
        }
        switch ChatLaunch.newChat(folder: url, target: target) {
        case .success(let arguments): return launched(arguments, launcher: launcher)
        case .failure: return refusal("No folder at \"\(folder)\".")
        }
    }

    /// The Default Account of the project whose newest chat ran in `folder`, `main` without one.
    private static func defaultAccount(for folder: URL, instances: [ClaudeInstance], links: Set<String>,
                                       defaults: UserDefaults) async -> String {
        let path = folder.path
        let chats = await ChatIndex().scan(instances, links: links)
        let newest = chats.filter { $0.cwd.map { URL(filePath: $0).path } == path }.max { $0.modifiedAt < $1.modifiedAt }
        if let newest, let account = ChatDefaultAccounts.all(in: defaults)[newest.projectDirectoryName],
           instances.contains(where: { $0.name == account }) {
            return account
        }
        return ClaudeInstance.mainName
    }

    /// `~` and relative paths, as the shell would have read them.
    private static func resolved(_ folder: String, home: URL) -> URL {
        if folder == "~" { return home }
        if folder.hasPrefix("~/") { return home.appending(path: String(folder.dropFirst(2))).standardizedFileURL }
        return URL(filePath: folder).standardizedFileURL
    }

    private static func unknownAccount(_ account: String, in instances: [ClaudeInstance]) -> CLIResult? {
        guard !instances.contains(where: { $0.name == account }) else { return nil }
        let known = instances.map(\.name).joined(separator: ", ")
        return refusal("No account named \"\(account)\". Accounts: \(known).")
    }

    /// `claude`'s exit code, or 1 with the message when the login shell could not be started.
    private static func launched(_ arguments: [String], launcher: ClaudeLaunching) -> CLIResult {
        guard let code = launcher.run(arguments) else { return refusal(ChatLaunchError.shellNotStarted.message) }
        return CLIResult(out: "", err: "", code: code)
    }

    private static func refusal(_ message: String) -> CLIResult {
        CLIResult(out: "", err: message + "\n", code: 1)
    }
}
