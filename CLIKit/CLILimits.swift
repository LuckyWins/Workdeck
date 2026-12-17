import Foundation

/// One account's limits as `workdeck limits` prints them.
nonisolated struct CLILimitsBlock: Equatable, Sendable {
    var name: String
    var age: TimeInterval?
    /// The running windows; `nil` when there is no data yet (no snapshot, or one that belongs to another account).
    var windows: [UsageWindow]?
    /// The window kinds the account reports: all for Claude Code; for Codex only those it sent (Pro Lite has just the week).
    var kinds: [UsageWindowKind] = UsageWindowKind.allCases
    /// A window the snapshot reported has ended since: its figures are older than the window they describe (spec §5.1).
    var isOutdated = false
}

enum CLILimits {
    /// Codex's block; instance names are lowercase, so no instance can take it.
    nonisolated static let codexName = "Codex"

    /// One block per Claude Code instance that is on, then Codex when its session folder exists.
    static func blocks(in environment: CLIEnvironment) -> [CLILimitsBlock] {
        let now = environment.now()
        var blocks = ClaudeInstanceStore(defaults: environment.appDefaults, home: environment.home).enabledInstances.map { instance in
            let store = ClaudeUsageStore(
                fileURL: environment.paths.snapshotURL(for: instance.isMain ? nil : instance.name),
                accountFile: instance.accountFile,
                clock: environment.now
            )
            store.reload()
            guard store.snapshot != nil else { return CLILimitsBlock(name: instance.name, age: nil, windows: nil) }
            return CLILimitsBlock(
                name: instance.name,
                age: store.age,
                windows: store.currentWindows,
                isOutdated: store.allWindows.contains { $0.resetsAt <= store.now }
            )
        }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: environment.codexRoot.path, isDirectory: &isDirectory), isDirectory.boolValue {
            if let limits = CodexSessionFiles.latestLimits(in: environment.codexRoot) {
                blocks.append(CLILimitsBlock(
                    name: codexName,
                    age: max(0, now.timeIntervalSince(limits.capturedAt)),
                    windows: limits.windows.filter { $0.resetsAt > now },
                    kinds: limits.windows.map(\.kind),
                    isOutdated: limits.windows.contains { $0.resetsAt <= now }
                ))
            } else {
                blocks.append(CLILimitsBlock(name: codexName, age: nil, windows: nil))
            }
        }
        return blocks
    }

    nonisolated static let barWidth = 16

    /// The printed lines, a blank line between blocks.
    nonisolated static func lines(_ blocks: [CLILimitsBlock], now: Date, calendar: Calendar = .current) -> [String] {
        var lines: [String] = []
        for (index, block) in blocks.enumerated() {
            if index > 0 { lines.append("") }
            let name = CLIText.sanitized(block.name)
            guard let windows = block.windows else {
                lines.append(name)
                lines.append("  no data yet")
                continue
            }
            if let age = block.age {
                lines.append(CLIText.padded(name, to: 43) + (CLIText.displayWidth(name) >= 43 ? " " : "") + "updated " + LimitsText.shortAge(age))
            } else {
                lines.append(name)
            }
            for (kind, label) in [(UsageWindowKind.fiveHour, "5h"), (.sevenDay, "week")] where block.kinds.contains(kind) {
                let prefix = "  " + CLIText.padded(label, to: 6)
                if let window = windows.first(where: { $0.kind == kind }) {
                    lines.append(prefix + bar(window.usedPercent) + " " + percent(window.usedPercent) + "%   "
                        + LimitsText.resetText(window.resetsAt, now: now, calendar: calendar))
                } else {
                    lines.append(prefix + LimitsText.notStartedText)
                }
            }
        }
        return lines
    }

    nonisolated private static func bar(_ usedPercent: Double) -> String {
        let filled = filledCells(usedPercent, of: barWidth)
        return String(repeating: "█", count: filled) + String(repeating: "░", count: barWidth - filled)
    }

    /// How many of a bar's `cells` the percentage fills, rounded.
    nonisolated static func filledCells(_ usedPercent: Double, of cells: Int) -> Int {
        let clamped = min(max(usedPercent, 0), 100)
        return Int((clamped / 100 * Double(max(0, cells))).rounded())
    }

    nonisolated private static func percent(_ usedPercent: Double) -> String {
        let text = String(wholePercent(usedPercent))
        return String(repeating: " ", count: max(0, 3 - text.count)) + text
    }

    /// The percentage as shown: whole, from 0 to 100.
    nonisolated static func wholePercent(_ usedPercent: Double) -> Int {
        Int(min(max(usedPercent, 0), 100).rounded())
    }
}
