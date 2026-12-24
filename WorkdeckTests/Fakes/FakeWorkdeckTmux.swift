import Foundation
@testable import Workdeck

/// `WorkdeckTmuxing` answering as told, recording what it was asked.
@MainActor
final class FakeWorkdeckTmux: WorkdeckTmuxing {
    /// One `run` call.
    struct Run: Equatable {
        var command: String
        var baseName: String
        var directory: URL
    }

    var isAvailable: Bool {
        get { looks += 1; return isInstalled }
        set { isInstalled = newValue }
    }
    private var isInstalled = true
    /// How often it was asked whether tmux is there, which the app's own looks up on disk.
    private(set) var looks = 0
    /// The tmux session name by session ID; a session not listed is not in Workdeck's tmux.
    var names: [String: String] = [:]
    var attachResult = true
    /// `run` starts a session; when `false` it answers `nil`, as when the server or the session did not start.
    var runSucceeds = true
    private(set) var refreshes = 0
    private(set) var attached: [String] = []
    private(set) var runs: [Run] = []
    /// The names `run` answered with.
    private(set) var started: [String] = []

    /// Set to hold `refresh`, after it is counted, until the test resumes it.
    var refreshGate: (() async -> Void)?

    /// What `refresh` answers: `false` as when tmux's listing failed.
    var refreshSucceeds = true
    /// The sessions the last `refresh()` that succeeded listed: `names` then. What `isListed` answers from, as the real
    /// list is the last listing's.
    private(set) var listed: Set<String> = []
    /// Sessions that run and whose chat reads as in none yet: those `run` started, until the test ends them. The next
    /// `refresh()` that succeeds lists them too.
    var starting: Set<String> = []
    /// `run` starts a session though it answers `nil`, as when tmux took too long to say so.
    var startsUnanswered = false
    /// The process of each session's pane; a session `run` starts gets one of its own.
    var panePIDs: [String: Int32] = [:]
    /// The panes of the sessions listed last: each one's own, then its `morePanes`.
    private(set) var panes: [TmuxSession] = []
    /// The panes a session has besides its chat's (a split window, another window), by name; a listed session has one
    /// pane plus these. The next `refresh()` that succeeds lists them, as it does `names`.
    var morePanes: [String: Int] = [:]
    private var listedMorePanes: [String: Int] = [:]

    @discardableResult
    func refresh() async -> Bool {
        refreshes += 1
        await refreshGate?()
        if refreshSucceeds {
            listed = Set(names.values).union(starting)
            panes = listed.sorted().flatMap { name in
                [TmuxSession(name: name, panePID: panePIDs[name])]
                    + Array(repeating: TmuxSession(name: name, panePID: nil), count: morePanes[name] ?? 0)
            }
            listedMorePanes = morePanes
        }
        return refreshSucceeds
    }

    /// The server starts `startServer` was asked for.
    private(set) var serverStarts = 0
    /// Whether a server answers after `startServer`.
    var serverStart: () -> Bool = { true }

    func startServer() async -> Bool {
        serverStarts += 1
        return serverStart()
    }

    func sessionName(for session: ClaudeSession) -> String? { names[session.id] }
    /// Set to hold `attach` until the test resumes it.
    var attachGate: (() async -> Void)?
    /// Set to hold `run`, after it is recorded, until the test resumes it.
    var runGate: (() async -> Void)?

    func attach(name: String) async -> Bool {
        attached.append(name)
        await attachGate?()
        return attachResult
    }

    func openInTerminal(name: String) async -> Bool {
        openedInTerminal.append(name)
        return attachResult
    }

    /// Every name `endSession` was asked to end, in order, whether tmux ended it or not.
    private(set) var endRequests: [String] = []
    /// `endSession` ends a session `names` holds; when `false` it answers `false`, as when tmux could not.
    var endSucceeds = true
    /// Set to hold `endSession`, after it is recorded, until the test resumes it.
    var endGate: (() async -> Void)?

    /// A session not in `names` is not in tmux, and ending it fails as `kill-session -t =<name>` does. A session it ends
    /// leaves `names` and `listed`, as it leaves tmux and the real list.
    func endSession(name: String) async -> Bool {
        endRequests.append(name)
        await endGate?()
        guard endSucceeds, names.values.contains(name) || starting.contains(name) else { return false }
        names = names.filter { $0.value != name }
        starting.remove(name)
        listed.remove(name)
        panes.removeAll { $0.name == name }
        return true
    }

    func isListed(_ name: String) -> Bool {
        listed.contains(name)
    }

    func paneCount(inSession name: String) -> Int {
        listed.contains(name) ? 1 + (listedMorePanes[name] ?? 0) : 0
    }

    /// Control Room's grid, as the app wires it to the real one.
    var showsInControlRoom: ((_ name: String, _ isNew: Bool) -> Bool)?
    /// The sessions opened in a Terminal window without asking the grid (again): `openInTerminal`'s, and those `run`
    /// started and no grid showed.
    private(set) var openedInTerminal: [String] = []

    /// The panes `run` started, until their process reports.
    private(set) var unreportedPanes: [TmuxSession] = []

    func noteReport(from process: Int32) {
        unreportedPanes.removeAll { $0.panePID == process }
    }

    func forgetUnreportedPanes() {
        unreportedPanes = []
    }

    /// Names the session as Workdeck's tmux does: `baseName`, or the first free `<baseName>-N` when a listed session
    /// has it. The started session is offered to Control Room, else opened in Terminal.
    func run(_ command: String, baseName: String, in directory: URL) async -> String? {
        runs.append(Run(command: command, baseName: baseName, directory: directory))
        await runGate?()
        guard runSucceeds || startsUnanswered,
              let name = WorkdeckTmux.newSessionName(forChat: baseName, taken: Set(names.values).union(started))
        else { return nil }
        starting.insert(name)
        panePIDs[name] = 9000 + Int32(runs.count)
        guard runSucceeds else { return nil }
        started.append(name)
        unreportedPanes.append(TmuxSession(name: name, panePID: panePIDs[name]))
        if showsInControlRoom?(name, true) != true {
            openedInTerminal.append(name)
        }
        return name
    }
}
