import Foundation
import Synchronization
@testable import Workdeck

/// One call `FakeChatTerminal` was asked.
enum FakeChatTerminalCall: Equatable, Sendable {
    case pane(Int32)
    case panes([Int32])
    case mode(String)
    case capture(String)
    case paste(String, pane: String)
    /// The Enter after a paste, pressed once its check before Enter passed.
    case enter(pane: String)
    case keys([String], pane: String)

    var pane: String? {
        switch self {
        case .pane, .panes: nil
        case .mode(let pane), .capture(let pane), .paste(_, let pane), .enter(let pane), .keys(_, let pane): pane
        }
    }
}

/// `ChatTerminal` answering from a script, recording every call (control room part 3). A pane shows `screens[pane][n]`
/// after `n` writes to it (keys, a paste, the Enter after a paste, whatever their outcome), the last one staying;
/// captures queued for the pane's current write count answer first, in order, `nil` for a capture that fails. A paste
/// asks its check before Enter once it counted as a write, and presses Enter (another write) only when it passes. A
/// pane given a `whilePasted` screen shows it from a paste to its Enter instead of `screens` (the box holding the text).
final class FakeChatTerminal: ChatTerminal {
    typealias Call = FakeChatTerminalCall

    private struct State {
        var calls: [Call] = []
        var panes: [Int32: String] = [:]
        var modes: [String: Bool?] = [:]
        var queuedModes: [String: [Bool?]] = [:]
        var screens: [String: [[String]]] = [:]
        var whilePasted: [String: [String]] = [:]
        var holdsPaste: Set<String> = []
        var queued: [String: [Int: [[String]?]]] = [:]
        var writes: [String: Int] = [:]
        var pasteOutcomes: [String: PasteOutcome] = [:]
        var failingKeys: Set<String> = []
        var panesFail = false
        var captureGate: (@Sendable () async -> Void)?
    }

    private let state = Mutex(State())

    /// The process `pid` runs in `pane`, which shows `screens` (see the type's note); not in copy mode.
    func add(pid: Int32, pane: String, screens: [[String]], whilePasted: [String]? = nil) {
        state.withLock {
            $0.panes[pid] = pane
            $0.screens[pane] = screens
            $0.whilePasted[pane] = whilePasted
        }
    }

    /// Another process that runs in `pane` (a nested agent), with no screens of its own.
    func addProcess(_ pid: Int32, pane: String) {
        state.withLock { $0.panes[pid] = pane }
    }

    /// The panes cannot be listed for several processes at once.
    func failPanes() {
        state.withLock { $0.panesFail = true }
    }

    /// `nil`: the mode cannot be told.
    func setMode(_ inMode: Bool?, pane: String) {
        state.withLock { $0.modes[pane] = .some(inMode) }
    }

    /// Answers to the pane's next mode checks, in order, before its set mode.
    func queueModes(_ modes: [Bool?], pane: String) {
        state.withLock { $0.queuedModes[pane, default: []] += modes }
    }

    /// Captures answered first once the pane has had `writes` writes, in order.
    func queue(_ captures: [[String]?], pane: String, afterWrites writes: Int = 0) {
        state.withLock { $0.queued[pane, default: [:]][writes, default: []] += captures }
    }

    func setPasteOutcome(_ outcome: PasteOutcome, pane: String) {
        state.withLock { $0.pasteOutcomes[pane] = outcome }
    }

    func failKeys(pane: String) {
        _ = state.withLock { $0.failingKeys.insert(pane) }
    }

    /// Set to hold each capture, after it is recorded and before it is answered, until the test resumes it.
    var captureGate: (@Sendable () async -> Void)? {
        get { state.withLock { $0.captureGate } }
        set { state.withLock { $0.captureGate = newValue } }
    }

    var calls: [Call] {
        state.withLock { $0.calls }
    }

    var pastes: [String] {
        calls.compactMap { if case .paste(let text, _) = $0 { text } else { nil } }
    }

    var keyPresses: [[String]] {
        calls.compactMap { if case .keys(let keys, _) = $0 { keys } else { nil } }
    }

    func calls(for pane: String) -> [Call] {
        calls.filter { $0.pane == pane }
    }

    // MARK: ChatTerminal

    func capture(pane: String) async -> [String]? {
        let gate = state.withLock { state in
            state.calls.append(.capture(pane))
            return state.captureGate
        }
        await gate?()
        return state.withLock { state in
            let written = state.writes[pane, default: 0]
            if var waiting = state.queued[pane]?[written], !waiting.isEmpty {
                let next = waiting.removeFirst()
                state.queued[pane]?[written] = waiting
                return next
            }
            if state.holdsPaste.contains(pane), let pasted = state.whilePasted[pane] { return pasted }
            guard let shown = state.screens[pane], !shown.isEmpty else { return nil }
            return shown[min(written, shown.count - 1)]
        }
    }

    /// A set outcome of `.failed` or `.empty` answers without the check; `.pastedNotSubmitted` stands for an Enter
    /// that failed once the check passed.
    func paste(_ text: String, pane: String, submitIf: @Sendable () async -> Bool) async -> PasteOutcome {
        let outcome = state.withLock {
            $0.calls.append(.paste(text, pane: pane))
            $0.writes[pane, default: 0] += 1
            return $0.pasteOutcomes[pane]
        }
        if let outcome, outcome == .failed || outcome == .empty { return outcome }
        _ = state.withLock { $0.holdsPaste.insert(pane) }
        guard await submitIf() else { return .pastedNotSubmitted }
        state.withLock {
            $0.calls.append(.enter(pane: pane))
            $0.writes[pane, default: 0] += 1
            $0.holdsPaste.remove(pane)
        }
        return outcome ?? .sent
    }

    var enters: [String] {
        calls.compactMap { if case .enter(let pane) = $0 { pane } else { nil } }
    }

    func send(keys: [String], pane: String) async -> Bool {
        state.withLock {
            $0.calls.append(.keys(keys, pane: pane))
            $0.writes[pane, default: 0] += 1
            return !$0.failingKeys.contains(pane)
        }
    }

    func pane(forProcess pid: Int32) async -> String? {
        state.withLock {
            $0.calls.append(.pane(pid))
            return $0.panes[pid]
        }
    }

    func panes(forProcesses pids: [Int32]) async -> [Int32: String]? {
        state.withLock { state in
            state.calls.append(.panes(pids))
            guard !state.panesFail else { return nil }
            return state.panes.filter { pids.contains($0.key) }
        }
    }

    func isInMode(pane: String) async -> Bool? {
        state.withLock {
            $0.calls.append(.mode(pane))
            if var waiting = $0.queuedModes[pane], !waiting.isEmpty {
                let next = waiting.removeFirst()
                $0.queuedModes[pane] = waiting
                return next
            }
            if let mode = $0.modes[pane] { return mode }
            return false
        }
    }
}
