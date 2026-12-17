import AppKit
import Foundation
import SwiftUI

extension AgentKind {
    /// The mark's color in block headers and short lines.
    var color: Color {
        switch self {
        case .claudeCode: Self.claudeTerracotta
        case .codex: Self.codexMint
        }
    }

    /// Claude Code's color: terracotta, so its mark stays apart from the orange of the first threshold.
    /// Codex's color: the system mint, a darker mint in light appearance so it stands out on a light popover.
    static let codexMint = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .systemMint : NSColor(red: 0, green: 0.6, blue: 0.56, alpha: 1)
    })

    static let claudeTerracotta = Color(red: 0xD9 / 255, green: 0x77 / 255, blue: 0x57 / 255)
}

/// What one agent tool shows in the notch right now (Codex spec §4).
nonisolated struct AgentNotchPart: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    var agent: AgentKind
    /// The tool's popover switch.
    var isEnabled: Bool
    /// Limits or sessions are connected: "With sessions" may peek at a hidden notch.
    var hasSource: Bool
    /// A limits source is on.
    var showsLimits: Bool
    /// Limit blocks in their fixed order; empty when the agent has no limits to show (e.g. Codex signed in with an
    /// API key).
    var accounts: [AccountLimitsViewState]
    /// The block the compact notch shows when this agent has the compact notch.
    var compactIndex: Int
    /// The letter before the compact percent; `nil` for the main account.
    var compactLabel: String?
    /// When the compact block's figures were read.
    var now: Date
    /// Listed sessions in display order.
    var sessions: [ClaudeSession]
    var sessionsNow: Date
    /// Session rows carry their account tag.
    var showsAccounts: Bool
    /// Session hooks are connected; without them there is no sessions list at all.
    var sessionsConnected: Bool
    /// Real sessions at work (the demo shows its own but keeps timing real work).
    var activeCount: Int
    /// Real sessions open, working or not: "With sessions" shows the notch while there is one (polish batch spec §3).
    var openCount = 0
    /// The demo plays: the notch shows whatever the mode.
    var isDemo = false
    /// When the agent's limits last changed; without sessions anywhere, the latest takes the compact notch.
    var limitsChangedAt: Date?
    /// The listed chats' titles, by session ID.
    var sessionTitles: [String: String] = [:]

    /// Titles are display-only: the description and the mirror leave `sessionTitles` out.
    var description: String { "AgentNotchPart(\(agent.rawValue), \(sessions.count) sessions)" }

    var customMirror: Mirror {
        Mirror(self, children: [
            "agent": agent,
            "isEnabled": isEnabled,
            "hasSource": hasSource,
            "showsLimits": showsLimits,
            "accounts": accounts,
            "compactIndex": compactIndex,
            "compactLabel": compactLabel as Any,
            "now": now,
            "sessions": sessions,
            "sessionsNow": sessionsNow,
            "showsAccounts": showsAccounts,
            "sessionsConnected": sessionsConnected,
            "activeCount": activeCount,
            "openCount": openCount,
            "isDemo": isDemo,
            "limitsChangedAt": limitsChangedAt as Any,
        ], displayStyle: .struct)
    }

    var compactBlock: AccountLimitsViewState? {
        accounts.isEmpty ? nil : accounts[min(max(compactIndex, 0), accounts.count - 1)]
    }

    /// The latest session event, which decides the compact notch across agents.
    var lastSessionEvent: Date? {
        sessions.map(\.lastEventAt).max()
    }
}

/// An agent tool that feeds the notch (Codex spec §4).
protocol AgentSource: AnyObject {
    var agent: AgentKind { get }
    var notchPart: AgentNotchPart { get }
    /// What the recap records for this agent on each refresh (Codex recap spec §3.3).
    var recapSample: AgentRecapSample { get }
    /// A session row was clicked; a source that does not know the ID ignores it.
    func activateSession(id: String)
    /// A session alert was clicked: the session with that ID while it is listed, else the project's first.
    func activateProject(named name: String, sessionID: String?)
    /// The refresh button in the expanded notch.
    func refreshNow()
    /// A limit alert was clicked, by account label.
    func openChats(account: String)
}

extension AgentSource {
    var recapSample: AgentRecapSample {
        AgentRecapSample(agent: agent)
    }

    func openChats(account: String) {}
}
