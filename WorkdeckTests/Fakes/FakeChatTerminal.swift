import Foundation
import Synchronization
@testable import Workdeck

/// One call `FakeChatTerminal` was asked.
enum FakeChatTerminalCall: Equatable, Sendable {
    case pane(Int32)
    case mode(String)
    case capture(String)
    case paste(String, pane: String)
    case keys([String], pane: String)

    var pane: String? {
        switch self {
        case .pane: nil
        case .mode(let pane), .capture(let pane), .paste(_, let pane), .keys(_, let pane): pane
        }
    }
}

/// `ChatTerminal` answering from a script, recording every call (control room part 3). A pane shows `screens[pane][n]`
/// after `n` writes to it (keys or a paste, whatever their outcome), the last one staying; captures queued for the
/// pane's current write count answer first, in order, `nil` for a capture that fails.
final class FakeChatTerminal: ChatTerminal {
    typealias Call = FakeChatTerminalCall

    private struct State {
        var calls: [Call] = []
        var panes: [Int32: String] = [:]
        var modes: [String: Bool?] = [:]
        var queuedModes: [String: [Bool?]] = [:]
        var screens: [String: [[String]]] = [:]
        var queued: [String: [Int: [[String]?]]] = [:]
        var writes: [String: Int] = [:]
        var pasteOutcomes: [String: PasteOutcome] = [:]
        var failingKeys: Set<String> = []
    }

    private let state = Mutex(State())

    /// The process `pid` runs in `pane`, which shows `screens` (see the type's note); not in copy mode.
    func add(pid: Int32, pane: String, screens: [[String]]) {
        state.withLock {
            $0.panes[pid] = pane
            $0.screens[pane] = screens
        }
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
        state.withLock { state in
            state.calls.append(.capture(pane))
            let written = state.writes[pane, default: 0]
            if var waiting = state.queued[pane]?[written], !waiting.isEmpty {
                let next = waiting.removeFirst()
                state.queued[pane]?[written] = waiting
                return next
            }
            guard let shown = state.screens[pane], !shown.isEmpty else { return nil }
            return shown[min(written, shown.count - 1)]
        }
    }

    func paste(_ text: String, pane: String) async -> PasteOutcome {
        state.withLock {
            $0.calls.append(.paste(text, pane: pane))
            $0.writes[pane, default: 0] += 1
            return $0.pasteOutcomes[pane] ?? .sent
        }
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
