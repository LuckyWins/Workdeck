import Foundation

/// An account's limits as last known.
nonisolated struct AccountUsage: Equatable, Sendable {
    var name: String
    var windows: [UsageWindow]
}

/// An account to choose for a chat, with how much of its limits is used (dialogs spec §4, §5): the New chat card's cards
/// and the limit card's.
nonisolated struct AccountChoice: Equatable, Sendable, Identifiable {
    enum Level: Equatable, Sendable {
        case normal, high, full
    }

    /// From this share on the bar is orange, whatever Workdeck's own alert thresholds say.
    static let highPercent: Double = 80
    static let fullPercent: Double = 100

    var name: String
    /// The fuller of the 5-hour and weekly windows, the one that stops the account first; `nil` without data: no bar.
    var usedPercent: Double?
    /// When that window starts again.
    var resetsAt: Date?
    /// The account with the most left, when there are others to compare it with.
    var isMostLeft: Bool

    var id: String { name }

    var level: Level {
        switch usedPercent ?? 0 {
        case Self.fullPercent...: .full
        case Self.highPercent...: .high
        default: .normal
        }
    }

    /// `accounts` in their order. A window that reset since it was read counts nothing: its usage is not known.
    static func all(accounts: [AccountUsage], now: Date) -> [AccountChoice] {
        var choices = accounts.map { account in
            // Of two equally full, the one that lasts longer.
            let fuller = account.windows.filter { $0.resetsAt > now }
                .max { ($0.usedPercent, $0.resetsAt) < ($1.usedPercent, $1.resetsAt) }
            return AccountChoice(name: account.name, usedPercent: fuller?.usedPercent, resetsAt: fuller?.resetsAt, isMostLeft: false)
        }
        let known = choices.indices.filter { choices[$0].usedPercent != nil && choices[$0].level != .full }
        if choices.count > 1, let lowest = known.min(by: { choices[$0].usedPercent ?? 0 < choices[$1].usedPercent ?? 0 }) {
            choices[lowest].isMostLeft = true
        }
        return choices
    }

    /// The one picked when nothing else says which: the one with the most left; when none has any, one not known to be
    /// full.
    static func firstPick(in choices: [AccountChoice]) -> String? {
        (choices.first(where: \.isMostLeft) ?? choices.first { $0.level != .full } ?? choices.first)?.name
    }
}
