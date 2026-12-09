import Foundation

/// `/limits` (spec §5.7): one block per account, the bars of part 1's `workdeck limits` in level colors, and the
/// legend of the thresholds. Taller than the terminal, ↑↓ scroll it (`state.selection` is the first row shown).
nonisolated enum LimitsScreen {
    /// The rows under the header: each block's lines, a blank line between blocks. Their count does not depend on the
    /// width or the clock.
    static func rows(_ state: InteractiveState, now: Date, calendar: Calendar = .current) -> [StyledLine] {
        var rows: [StyledLine] = []
        for (index, block) in state.data.limits.enumerated() {
            if index > 0 { rows.append(ScreenParts.blank) }
            rows += blockLines(block, state: state, now: now, calendar: calendar)
        }
        return rows
    }

    static func rowCount(_ state: InteractiveState) -> Int {
        state.data.limits.enumerated().reduce(0) { total, item in
            let lines = item.element.windows == nil ? 2 : 1 + item.element.kinds.filter { $0 == .fiveHour || $0 == .sevenDay }.count
            return total + lines + (item.offset > 0 ? 1 : 0)
        }
    }

    private static func blockLines(_ block: CLILimitsBlock, state: InteractiveState, now: Date, calendar: Calendar) -> [StyledLine] {
        let displayName = HomeScreen.displayName(of: block)
        let nameRole: StyleRole = block.name == CLILimits.codexName
            ? .codex : ScreenParts.accountRole(block.name, instances: state.data.instances)
        let name = StyledSpan(displayName, nameRole)
        guard let windows = block.windows else {
            return [StyledLine([ScreenParts.spaces(1), name]), StyledLine([ScreenParts.spaces(3), StyledSpan("no data yet", .dim)])]
        }
        var head = [ScreenParts.spaces(1), name]
        if let age = block.age {
            let pad = max(1, 43 - CLIText.displayWidth(displayName))
            head += [ScreenParts.spaces(pad), StyledSpan("updated " + LimitsText.shortAge(age), .dim)]
        }
        var lines = [StyledLine(spans: head)]
        for (kind, label) in [(UsageWindowKind.fiveHour, "5h"), (.sevenDay, "week")] where block.kinds.contains(kind) {
            let prefix = [ScreenParts.spaces(3), StyledSpan(CLIText.padded(label, to: 6))]
            guard let window = windows.first(where: { $0.kind == kind }) else {
                lines.append(StyledLine(prefix + [StyledSpan(LimitsText.notStartedText, .dim)]))
                continue
            }
            let level = LimitsLevel.of(window, thresholds: state.data.thresholds)
            let digits = String(CLILimits.wholePercent(window.usedPercent))
            lines.append(StyledLine(
                prefix + ScreenParts.bar(window, cells: CLILimits.barWidth, level: level)
                    + [ScreenParts.spaces(1 + max(0, 3 - digits.count)), StyledSpan(digits + "%", .level(level)),
                       ScreenParts.spaces(3),
                       StyledSpan(LimitsText.resetText(window.resetsAt, now: now, calendar: calendar), .dim)]
            ))
        }
        return lines
    }

    /// `■ under 80%   ■ 80–95%   ■ 95% and over      esc back`, each square in its level's color.
    static func legend(thresholds: [Int]) -> StyledLine {
        let sorted = thresholds.sorted()
        let warning = sorted.first ?? 80
        let critical = sorted.count > 1 ? (sorted.last ?? 95) : 95
        func item(_ level: LimitsLevel, _ text: String) -> [StyledSpan] {
            [StyledSpan("■", .level(level)), StyledSpan(" " + text, .dim)]
        }
        let gap = ScreenParts.spaces(3)
        return StyledLine([ScreenParts.spaces(1)] + item(.normal, "under \(warning)%") + [gap]
            + item(.warning, "\(warning)–\(critical)%") + [gap] + item(.critical, "\(critical)% and over")
            + [ScreenParts.spaces(6), StyledSpan("esc", .key), StyledSpan(" back", .dim)])
    }

    static func lines(_ state: InteractiveState, width: Int, height: Int, now: Date, calendar: Calendar) -> [StyledLine] {
        let footer = ScreenParts.footer(hint: legend(thresholds: state.data.thresholds), state: state)
        let head = [StyledLine([ScreenParts.spaces(1), StyledSpan("Limits", .bold)]), ScreenParts.blank]
        let body = rows(state, now: now, calendar: calendar)
        let blankBeforeFooter = 1
        let visible = max(0, height - 1 - head.count - footer.count - blankBeforeFooter)
        let start = min(max(0, state.selection), max(0, body.count - visible))
        var lines = head
        if body.isEmpty {
            lines.append(StyledLine([ScreenParts.spaces(1), StyledSpan("No accounts.", .dim)]))
        }
        lines += body[start..<min(body.count, start + visible)]
        return lines + [ScreenParts.blank] + footer
    }
}
