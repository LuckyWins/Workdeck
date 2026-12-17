import Foundation

/// The tmux calls that write to and read a chat's pane (control room part 3 spec §6). Pure: no argument ever holds a
/// message's text, which goes to `load-buffer`'s standard input; keys are key names only.
nonisolated enum ChatTerminalCommands {
    /// A random ASCII name for the paste buffer that holds one message.
    static func newBufferName() -> String { "workdeck-" + UUID().uuidString }

    static func isPaneID(_ pane: String) -> Bool { WorkdeckTmux.isPaneID(pane) }

    /// `text` without control characters but newline and tab (C0 and DEL, C1; CR and CRLF become one newline): an ESC in it (`ESC[201~`) would end
    /// a bracketed paste early and the rest would arrive as keystrokes.
    static func pasteable(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var afterCR = false
        for scalar in text.unicodeScalars {
            defer { afterCR = scalar == "\r" }
            if scalar == "\r" { out.append("\n"); continue }
            if scalar == "\n" { if !afterCR { out.append(scalar) }; continue }
            if scalar == "\t" || !(scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value)) { out.append(scalar) }
        }
        return String(out)
    }

    static func load(name: String) -> [String] { ["load-buffer", "-b", name, "-"] }

    /// `-p`: bracketed paste when the program asked for it, so a newline in the text is not an Enter; `-d`: the buffer
    /// is deleted by the paste.
    static func paste(name: String, pane: String) -> [String] { ["paste-buffer", "-p", "-d", "-b", name, "-t", pane] }

    static func deleteBuffer(name: String) -> [String] { ["delete-buffer", "-b", name] }

    /// Key names (`1`, `Space`, `Enter`, `Escape`, `Up`) for one pane; `nil` for no key, a name that is not letters
    /// and digits (an option, text) or a target that is no pane ID.
    static func keys(_ keys: [String], pane: String) -> [String]? {
        guard isPaneID(pane), !keys.isEmpty,
              keys.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } }) else { return nil }
        return ["send-keys", "-t", pane] + keys
    }

    /// The visible screen with its attributes (`-e`), which the screen recognizers read.
    static func capture(pane: String) -> [String] { ["capture-pane", "-p", "-e", "-t", pane] }
}

/// What the writing side needs of a chat's terminal. Real in `TmuxChatTerminal`; tests use fakes.
nonisolated enum PasteOutcome: Equatable, Sendable {
    /// Pasted and Enter pressed.
    case sent
    /// Pasted, but Enter was not pressed (the check before it failed) or failed: the text is in the chat's box. A
    /// caller must not retry, or the message is doubled.
    case pastedNotSubmitted
    /// Nothing reached the chat's box (no buffer is left behind).
    case failed
    /// Nothing but control characters: nothing was pasted.
    case empty
}

nonisolated protocol ChatTerminal: Sendable {
    /// The pane's visible screen, one string a line; `nil` when it cannot be read.
    func capture(pane: String) async -> [String]?
    /// Pastes `text` (control characters but newline and tab removed), then presses Enter only when `submitIf`, asked
    /// after the paste, answers `true` (C47: the screen shows the text where it should be); see `PasteOutcome`.
    func paste(_ text: String, pane: String, submitIf: @Sendable () async -> Bool) async -> PasteOutcome
    /// Presses keys by name, in order.
    func send(keys: [String], pane: String) async -> Bool
    /// The ID of the pane that runs the process `pid` or one of its first ancestors; `nil` when none does.
    func pane(forProcess pid: Int32) async -> String?
    /// The panes of these processes, as `pane(forProcess:)` finds each, from one listing: a process in no pane is left
    /// out; `nil` when the panes cannot be listed.
    func panes(forProcesses pids: [Int32]) async -> [Int32: String]?
    /// Whether the pane is in a tmux mode (copy mode); `nil` when it cannot be told. The mode is never left.
    func isInMode(pane: String) async -> Bool?
}

/// Workdeck's tmux (`-N`, its socket), every call off the main actor.
nonisolated struct TmuxChatTerminal: ChatTerminal {
    typealias Run = @Sendable (_ arguments: [String], _ input: Data?) -> TmuxCallResult?

    let tmux: URL
    var socketName: String = WorkdeckTmux.socketName
    var parentPID: @Sendable (Int32) -> Int32? = CodexProcess.parentPID
    var run: Run = { TmuxSessions.runProcess($0, input: $1) }

    /// On a global queue: a call waits on a semaphore for up to `TmuxSessions.callTimeout`, which must hold neither the
    /// main actor nor a thread of the cooperative pool (as `WorkdeckTmuxController.offThePool`).
    private func call(_ command: [String], input: Data? = nil) async -> TmuxCallResult? {
        let arguments = WorkdeckTmux.clientArguments(tmux, command, socketName: socketName)
        let run = run
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: run(arguments, input))
            }
        }
    }

    func capture(pane: String) async -> [String]? {
        guard ChatTerminalCommands.isPaneID(pane),
              let result = await call(ChatTerminalCommands.capture(pane: pane)), result.status == 0 else { return nil }
        var lines = result.output.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    func paste(_ text: String, pane: String, submitIf: @Sendable () async -> Bool) async -> PasteOutcome {
        guard ChatTerminalCommands.isPaneID(pane), let enter = ChatTerminalCommands.keys(["Enter"], pane: pane) else { return .failed }
        let clean = ChatTerminalCommands.pasteable(text)
        guard !clean.isEmpty else { return .empty }
        let name = ChatTerminalCommands.newBufferName()
        guard await call(ChatTerminalCommands.load(name: name), input: Data(clean.utf8))?.status == 0,
              await call(ChatTerminalCommands.paste(name: name, pane: pane))?.status == 0 else {
            _ = await call(ChatTerminalCommands.deleteBuffer(name: name))
            return .failed
        }
        // The paste deleted its buffer: nothing is left behind whether Enter goes or not.
        guard await submitIf() else { return .pastedNotSubmitted }
        return await call(enter)?.status == 0 ? .sent : .pastedNotSubmitted
    }

    func send(keys: [String], pane: String) async -> Bool {
        guard let command = ChatTerminalCommands.keys(keys, pane: pane) else { return false }
        return await call(command)?.status == 0
    }

    func pane(forProcess pid: Int32) async -> String? {
        await panes(forProcesses: [pid])?[pid]
    }

    func panes(forProcesses pids: [Int32]) async -> [Int32: String]? {
        guard let targets = await targets() else { return nil }
        // The pane IDs stand in for session names, so the ancestor walk is the one chats use.
        let panes = targets.map { TmuxSession(name: $0.paneID, panePID: $0.panePID) }
        var found: [Int32: String] = [:]
        for pid in pids {
            found[pid] = WorkdeckTmux.sessionName(runningProcess: pid, parent: parentPID, in: panes)
        }
        return found
    }

    func isInMode(pane: String) async -> Bool? {
        await targets()?.first(where: { $0.paneID == pane })?.inMode
    }

    private func targets() async -> [TmuxPaneTarget]? {
        guard let result = await call(WorkdeckTmux.listPaneTargets), result.status == 0 else { return nil }
        return WorkdeckTmux.paneTargets(fromList: result.output)
    }
}
