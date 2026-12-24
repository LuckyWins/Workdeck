import SwiftUI

/// Shared state rendered by the notch views; DynamicNotchKit captures the views once, so they observe this.
@Observable
final class LimitsNotchModel {
    var state = LimitsViewState.hidden
    /// The flash playing now; cleared when it ends so recreated views do not replay it.
    var flash: NotchFlashEvent?
    /// Alerts expanding the notch now; the first decides the single-alert layout (flash spec §2.1).
    var alerts: [LimitsAlert] = []
    var alert: LimitsAlert? {
        alerts.first
    }
    /// Last week's recap while it is pending: shown when the notch expands, `◆` on the compact notch (recap spec §3.2).
    var recap: WeeklyRecapSummary?
    /// The time left of the expanded alert or recap, for the countdown bar (notch polish spec §3).
    var countdown: NotchCountdown?
    /// The pointer is on the notch, after the hover delays; the countdown bar hides meanwhile.
    var isHovering = false
    /// The tab the expanded notch shows: on hover the picked tab, for an alert Sessions (notch tabs spec §1, polish
    /// batch spec §4.1).
    var tab: NotchTab = .sessions
    /// The tab last clicked, in the notch or the notes panel: hover opens on it (polish batch spec §4.1). Kept in
    /// memory only; alerts and the shortcut leave it alone.
    @ObservationIgnored var pickedTab: NotchTab = .sessions
    /// Hover on a picked Notes tab: the notes panel opens without the keyboard; false when it cannot, and the notch
    /// opens on Sessions instead.
    @ObservationIgnored var onHoverNotes: (() -> Bool)?

    /// A click on a tab: hover remembers it; Notes hand over to the quick notes panel, the others switch here.
    func pick(_ tab: NotchTab) {
        pickedTab = tab
        if tab == .notes {
            onOpenNotes?()
        } else {
            self.tab = tab
        }
    }
    /// The current week for the Stats tab; nil until the recap has read its days.
    var weekStats: WeeklyRecapSummary?
    @ObservationIgnored var onRefresh: (() -> Void)?
    @ObservationIgnored var onActivateSession: ((String) -> Void)?
    @ObservationIgnored var onActivateProject: ((String, String?, AgentKind) -> Void)?
    @ObservationIgnored var onOpenChats: ((String) -> Void)?
    /// Opens the Release Notes window on a version (in-app updates spec §2.3).
    @ObservationIgnored var onOpenReleaseNotes: ((String) -> Void)?
    /// Opens Settings at the Macs (other Macs spec §5).
    @ObservationIgnored var onOpenMacsSettings: (() -> Void)?
    @ObservationIgnored var onToggleAccounts: (() -> Void)?
    @ObservationIgnored var onDismissRecap: (() -> Void)?
    @ObservationIgnored var onRecapDetails: (() -> Void)?
    /// The Notes icon: the quick notes panel takes over, on Notes (notch tabs spec §4).
    @ObservationIgnored var onOpenNotes: (() -> Void)?
    /// `Details` on the Stats tab: the Statistics window on the current week.
    @ObservationIgnored var onStatsDetails: (() -> Void)?
}

extension LimitsLevel {
    /// Ring colors on the notch's black background.
    var notchColor: Color {
        switch self {
        case .noData: .white.opacity(0.5)
        case .normal: .green
        case .warning: .orange
        case .critical: .red
        }
    }

    /// Compact text stays neutral until a threshold is reached, so a calm state does not shout green.
    var compactTextColor: Color {
        self == .normal ? .white : notchColor
    }
}

/// A circular gauge: a dim track with an arc filled to the used percent, starting at the top.
struct UsageRing: View {
    let percent: Double?
    let color: Color
    var lineWidth: CGFloat = 2.5
    /// An alert's flash: the arc takes its color and glows once (flash spec §2).
    var flash: NotchFlashEvent? = nil

    static func fraction(for percent: Double?) -> Double {
        min(max((percent ?? 0) / 100, 0), 1)
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(.white.opacity(0.2), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: Self.fraction(for: percent))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .flashMark(flash, color: flash?.ring) {
            Circle()
                .stroke(lineWidth: lineWidth)
        }
        .padding(lineWidth / 2)
        .animation(.easeInOut(duration: 0.3), value: percent)
    }
}

private func level(of state: LimitsViewState) -> LimitsLevel {
    switch state.display {
    case let .notch(level), let .menuBar(_, level): level
    case .hidden: .noData
    }
}

struct LimitsCompactLeading: View {
    let model: LimitsNotchModel

    var body: some View {
        if model.state.showsLimits {
            HStack(spacing: 6) {
                if let agent = model.state.compactAgent {
                    AgentIcon(agent: agent, size: 13)
                }
                UsageRing(
                    percent: model.state.pressing?.usedPercent ?? (model.state.hasData ? 0 : nil),
                    color: level(of: model.state).notchColor,
                    flash: model.flash
                )
                .frame(width: 14, height: 14)
                if let label = model.state.compactLabel {
                    // An extra account's letter in the purple of its session tags (agent marks spec §4).
                    Text(label.uppercased())
                        .font(Terminal.font(9, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 3)
                        .padding(.vertical, 1)
                        .background(.purple, in: RoundedRectangle(cornerRadius: 3))
                }
                let text = LimitsPresentation.compactNotchText(pressing: model.state.pressing, hasData: model.state.hasData, thresholds: model.state.thresholds)
                if !text.isEmpty {
                    Text(text)
                        .font(Terminal.font(12, weight: .semibold))
                        .foregroundStyle(level(of: model.state).compactTextColor)
                        .contentTransition(.numericText(value: model.state.pressing?.usedPercent ?? 0))
                        .animation(.snappy, value: model.state.pressing?.usedPercent)
                }
            }
        }
    }
}

struct LimitsCompactTrailing: View {
    let model: LimitsNotchModel

    var body: some View {
        SessionsCounter(state: model.state.sessions, flash: model.flash, showsRecap: model.recap != nil)
            .font(Terminal.font(12, weight: .semibold))
    }
}

struct LimitsExpandedView: View {
    let model: LimitsNotchModel
    /// Set when the quick notes panel draws a tab with this view: only that tab's content, without the tab bar, the
    /// alerts, the recap card, the wash or the countdown (notch tabs spec §7).
    var embeddedTab: NotchTab?

    @State private var hoveredRefresh: String?
    @State private var isToggleHovered = false
    /// Which alert line the pointer is over, for clickable alerts.
    @State private var hoveredAlert: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Cells in a usage bar; with the percent and reset time a row stays within about 40 characters.
    static let barWidth = 16

    var body: some View {
        if let embeddedTab {
            tabContent(embeddedTab)
                .font(Terminal.font())
                .foregroundStyle(Terminal.text)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(width: 300, alignment: .leading)
        } else {
            notch
        }
    }

    private var notch: some View {
        Group {
            if model.alerts.count > 1 {
                batchView(model.alerts)
            } else if let alert = model.alert {
                alertView(alert)
            } else if let recap = model.recap {
                RecapView(
                    recap: recap,
                    thresholds: model.state.thresholds,
                    onDetails: { model.onRecapDetails?() },
                    onDismiss: { model.onDismissRecap?() }
                )
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    NotchTabBar(selected: model.tab, onSelect: select)
                    tabContent(model.tab)
                }
            }
        }
        .font(Terminal.font())
        .foregroundStyle(Terminal.text)
        .padding(.horizontal, 16)
        // The tab bar sits right under the notch's top edge (notch tabs spec §2).
        .padding(.top, showsTabs ? 2 : 10)
        .padding(.bottom, 10)
        .background {
            // The animation stays on the wash: content swaps follow DynamicNotchKit's own resizing.
            ZStack {
                if let wash = washColor {
                    NotchWash(color: wash)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: washColor)
        }
        .overlay(alignment: .bottom) {
            if let countdown = model.countdown, !model.isHovering, !reduceMotion {
                CountdownBar(countdown: countdown)
                    // 7–9 pt above the notch's bottom edge, inside DynamicNotchKit's 15 pt inset.
                    .offset(y: 8)
                    .transition(.opacity)
            }
        }
        .frame(width: 300, alignment: .leading)
    }

    /// The tabs show unless an alert or the recap card takes the notch.
    private var showsTabs: Bool {
        model.alerts.isEmpty && model.recap == nil
    }

    /// Notes hands over to the quick notes panel; the other tabs switch here, the notch resizing smoothly.
    private func select(_ tab: NotchTab) {
        if tab == .notes {
            model.pick(tab)
        } else {
            withAnimation(reduceMotion ? nil : NotesPanelStyle.tabSwitchAnimation) {
                model.pick(tab)
            }
        }
    }

    @ViewBuilder
    private func tabContent(_ tab: NotchTab) -> some View {
        switch tab {
        case .sessions, .notes:
            details
        case .stats:
            WeekStatsView(summary: model.weekStats, thresholds: model.state.thresholds, onDetails: { model.onStatsDetails?() })
        }
    }

    /// The wash under an expanded alert, a batch or the recap; none in the usual view (notch polish spec §2).
    private var washColor: Color? {
        if !model.alerts.isEmpty {
            return NotchFlash.color(of: model.alerts, thresholds: model.state.thresholds)?.color
        }
        return model.recap != nil ? .indigo : nil
    }

    /// One about the app has no agent; one of another Mac has that Mac's badge there.
    private func showsMark(_ alert: LimitsAlert) -> Bool {
        guard alert.mac == nil else { return false }
        return !alert.isAboutApp && (model.state.showsAgentMarks || (alert.sessionID != nil && model.state.sessions.showsAgentMarks))
    }

    /// An alert's title, after its agent's icon while more than one agent shows.
    private func headline(_ alert: LimitsAlert) -> Text {
        let title = LimitsText.alertTitle(alert, showsAccount: model.state.showsClaudeAccounts)
        return showsMark(alert) ? alert.agent.marked(title, size: 12) : Text(title)
    }

    /// A project cut in its middle, then what is never cut.
    private func projectLine(_ project: String, _ rest: String) -> some View {
        HStack(spacing: 0) {
            Text(verbatim: project).lineLimit(1).truncationMode(.middle)
            Text(verbatim: rest).lineLimit(1).fixedSize()
        }
    }

    /// A line of an alert batch, after its agent's icon while more than one agent shows.
    private func batchLine(_ alert: LimitsAlert) -> Text {
        let line = LimitsText.batchLine(alert, now: model.state.now, showsAccount: model.state.showsClaudeAccounts)
        return showsMark(alert) ? alert.agent.marked(line, size: 12) : Text(line)
    }

    /// The other Mac an alert is about, first in its line and never cut.
    @ViewBuilder
    private func badge(_ alert: LimitsAlert) -> some View {
        if let mac = alert.mac {
            ControlRoomMacBadge(name: mac.name, fullName: mac.fullName, icon: mac.icon, size: .notch)
        }
    }

    /// The title cut at its end, then ` · rest` which is never cut.
    private func detailLine(title: String?, rest: String) -> some View {
        HStack(spacing: 0) {
            if let title {
                Text(title).lineLimit(1).truncationMode(.tail)
            }
            if !rest.isEmpty {
                Text(title == nil ? rest : " · \(rest)").lineLimit(1).fixedSize()
            }
        }
    }

    private func alertView(_ alert: LimitsAlert) -> some View {
        let isNewMac = if case .macConnected = alert { true } else { false }
        return openable(alert, id: "single") {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    AlertBadge(symbol: LimitsText.alertSymbol(alert), color: flashColor(alert))
                    badge(alert)
                    if alert.mac != nil, let headline = LimitsText.alertHeadline(alert) {
                        projectLine(headline.project, " \(headline.event)")
                            .fontWeight(.semibold)
                    } else {
                        headline(alert)
                            .fontWeight(.semibold)
                            // A new Mac's long name is cut, not that it connected.
                            .lineLimit(isNewMac || alert.mac != nil ? 1 : nil)
                            .truncationMode(isNewMac ? .middle : .tail)
                    }
                    Spacer(minLength: 6)
                    if hoveredAlert == "single", let hint = clickTarget(alert)?.hint {
                        Text(hint)
                    }
                }
                if let detail = LimitsText.alertDetail(alert, now: model.state.now) {
                    detailLine(title: detail.title, rest: detail.rest)
                        .padding(.leading, 24)
                        .foregroundStyle(Terminal.dim)
                } else if let subtitle = LimitsText.alertSubtitle(alert, now: model.state.now) {
                    Text(subtitle)
                        .padding(.leading, 24)
                        .foregroundStyle(Terminal.dim)
                }
            }
        }
    }

    /// Session alerts open their project and limit alerts open Chats on click, with the hover cues of session rows.
    @ViewBuilder
    private func openable(_ alert: LimitsAlert, id: String, @ViewBuilder content: () -> some View) -> some View {
        if let target = clickTarget(alert) {
            Button(action: target.action) {
                content()
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4)
                            .fill(.white.opacity(hoveredAlert == id ? 0.1 : 0))
                    )
                    .padding(.horizontal, -4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .onHover { hovering in
                if hovering {
                    hoveredAlert = id
                } else if hoveredAlert == id {
                    hoveredAlert = nil
                }
            }
            .animation(.easeOut(duration: 0.12), value: hoveredAlert)
            .help(target.help)
        } else {
            content()
        }
    }

    private func clickTarget(_ alert: LimitsAlert) -> (action: () -> Void, help: String, hint: String)? {
        if let project = LimitsText.alertProject(alert) {
            return ({ model.onActivateProject?(project, alert.sessionID, alert.agent) }, "Open \(project)", "↗ open")
        }
        if LimitsText.opensChats(alert), let account = LimitsText.alertAccount(alert), let open = model.onOpenChats {
            return ({ open(account) }, "Open Chats", "↗ chats")
        }
        if case let .updateAvailable(version) = alert, let open = model.onOpenReleaseNotes {
            return ({ open(version) }, "Show release notes", "↗ notes")
        }
        if case .macConnected = alert, let open = model.onOpenMacsSettings {
            return (open, "Open Settings", "↗ settings")
        }
        if case let .macIsBack(_, _, id?) = alert, let open = model.onActivateSession {
            return ({ open(id) }, "Open Control Room", "↗ open")
        }
        return nil
    }

    /// Several alerts that arrived together: a header and one line each, at most three.
    private func batchView(_ alerts: [LimitsAlert]) -> some View {
        let isUrgent = alerts.contains { LimitsText.alertSymbol($0) == "!" }
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                AlertBadge(symbol: isUrgent ? "!" : "✓", color: NotchFlash.color(of: alerts, thresholds: model.state.thresholds) ?? .green)
                Text(LimitsText.batchTitle(alerts))
                    .fontWeight(.semibold)
            }
            ForEach(Array(alerts.prefix(Self.maxBatchLines).enumerated()), id: \.offset) { index, alert in
                openable(alert, id: "line\(index)") {
                    HStack(spacing: 6) {
                        Text(LimitsText.alertSymbol(alert))
                            .foregroundStyle(flashColor(alert).color)
                        badge(alert)
                        if alert.mac != nil, let parts = LimitsText.batchParts(alert, now: model.state.now) {
                            if let title = parts.title {
                                // Neither hides the other.
                                HStack(spacing: 0) {
                                    Text(verbatim: parts.project).truncationMode(.middle)
                                    Text(verbatim: "  \(title)")
                                }
                                .lineLimit(1)
                            } else {
                                projectLine(parts.project, "  \(parts.event)")
                            }
                        } else {
                            batchLine(alert)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        Spacer(minLength: 6)
                        if hoveredAlert == "line\(index)" {
                            Text(clickTarget(alert)?.hint ?? "")
                        }
                    }
                }
                .padding(.leading, 24)
            }
            if alerts.count > Self.maxBatchLines {
                Text(SessionsText.moreSessions(alerts.count - Self.maxBatchLines))
                    .foregroundStyle(Terminal.dim)
                    .padding(.leading, 24)
            }
        }
        .animation(.snappy, value: alerts.count)
    }

    static let maxBatchLines = 3

    /// A limit flash glows the block of the account it is about (flash spec §2.3).
    private func ringFlash(for account: AccountLimitsViewState) -> NotchFlashColor? {
        model.flash?.accounts.contains(account.name) == true ? model.flash?.ring : nil
    }

    @ViewBuilder
    private var details: some View {
        if model.state.showsNothing {
            // Opened from the quick notes panel with nothing to show (notch tabs spec §3).
            Text("No sessions").foregroundStyle(Terminal.dim)
        } else {
            limitsAndSessions
        }
    }

    private var limitsAndSessions: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.state.showsLimits {
                let blocks = model.state.limitBlocks
                if model.state.collapsesOtherAccounts, blocks.count > 1 {
                    // The short view: one line per account, in the accounts' fixed order.
                    accountsHeader(title: "limits", mark: nil, trailing: nil, help: nil, collapsed: true)
                    let width = blocks.map { $0.name.count }.max() ?? 0
                    ForEach(blocks) { account in
                        summaryRow(account, nameWidth: width)
                            .flashGlow(model.flash, color: ringFlash(for: account))
                    }
                } else {
                    let full = model.state.fullBlocks
                    ForEach(full) { account in
                        let isFirst = account.id == full.first?.id
                        if blocks.count > 1, isFirst {
                            accountsHeader(title: LimitsPresentation.blockTitle(account, isOnlyBlock: false), mark: model.state.showsAgentMarks ? account.agent : nil, trailing: LimitsPresentation.headerTrailing(account), help: LimitsPresentation.freeResetsHelp(account), collapsed: false)
                                .flashGlow(model.flash, color: ringFlash(for: account))
                        } else {
                            TerminalHeader(title: LimitsPresentation.blockTitle(account, isOnlyBlock: blocks.count == 1), trailing: LimitsPresentation.headerTrailing(account), mark: model.state.showsAgentMarks && blocks.count > 1 ? account.agent : nil, help: LimitsPresentation.freeResetsHelp(account))
                                .flashGlow(model.flash, color: ringFlash(for: account))
                                .padding(.top, isFirst ? 0 : 4)
                        }
                        ForEach(LimitsPresentation.shownKinds(account), id: \.self) { kind in
                            windowRow(kind, in: account)
                        }
                        if let problem = account.problem {
                            Text(problem)
                                .foregroundStyle(.orange)
                                .lineLimit(2)
                        }
                        if account.age != nil || account.refresh != .hidden || account.isWaiting {
                            ageRow(account)
                        }
                    }
                    // Accounts without sessions: one dim line each, with how old their figures are.
                    let quiet = model.state.quietBlocks
                    if !quiet.isEmpty {
                        let width = quiet.map { $0.name.count }.max() ?? 0
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(quiet) { account in
                                summaryRow(account, nameWidth: width, showsAge: true)
                                    .opacity(0.45)
                                    .flashGlow(model.flash, color: ringFlash(for: account))
                            }
                        }
                        .padding(.top, 4)
                    }
                }
            }
            if !model.state.sessions.rows.isEmpty {
                SessionsList(state: model.state.sessions, flash: model.flash) { id in
                    model.onActivateSession?(id)
                }
                .padding(.top, model.state.showsLimits ? 4 : 0)
            }
        }
    }

    /// The limits header with the control that switches between the short view and the full one.
    private func accountsHeader(title: String, mark: AgentKind?, trailing: String?, help: String?, collapsed: Bool) -> some View {
        HStack(spacing: 4) {
            (Text("─ ") + (mark.map { $0.marked(title, size: 10) } ?? Text(title)))
                .lineLimit(1)
                .fixedSize()
            Rectangle()
                .fill(Terminal.faint)
                .frame(height: 1)
            if let trailing {
                Text(trailing)
                    .lineLimit(1)
                    .fixedSize()
                    .help(help ?? "")
            }
            Button {
                model.onToggleAccounts?()
            } label: {
                Text(collapsed ? "▸" : "▾")
                    .font(Terminal.font(11, weight: .semibold))
                    .foregroundStyle(isToggleHovered ? Terminal.text : Terminal.dim)
                    .padding(.horizontal, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 3)
                            .fill(.white.opacity(isToggleHovered ? 0.1 : 0))
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .onHover { isToggleHovered = $0 }
            .animation(.easeOut(duration: 0.12), value: isToggleHovered)
            .help(collapsed ? "Show full limits" : "Show short limits")
            Text("─")
        }
        .font(Terminal.font(10))
        .foregroundStyle(Terminal.dim)
    }

    /// An account in the short view: "main      7d 96% · 5h 41%", each percent in its level's color.
    private func summaryRow(_ account: AccountLimitsViewState, nameWidth: Int, showsAge: Bool = false) -> some View {
        let windows = LimitsPresentation.summaryWindows(account, now: model.state.now)
        return HStack(spacing: 6) {
            // The mark in its color; the name padded so the figures line up.
            let name = Text(account.name.padding(toLength: nameWidth, withPad: " ", startingAt: 0))
            model.state.showsAgentMarks ? account.agent.markText(size: 12) + Text(" ") + name : name
            if windows.isEmpty {
                Text(account.hasData ? "5h 0%" : "—")
                    .foregroundStyle(Terminal.dim)
            }
            ForEach(Array(windows.enumerated()), id: \.offset) { index, window in
                if index > 0 {
                    Text("·")
                        .foregroundStyle(Terminal.dim)
                }
                Text(UsageFormatting.compactText(window))
                    .foregroundStyle(LimitsPresentation.level(of: window, thresholds: model.state.thresholds).notchColor)
            }
            if account.problem != nil {
                Text("!")
                    .fontWeight(.bold)
                    .foregroundStyle(.orange)
                    .help(account.problem ?? "")
            }
            Spacer(minLength: 0)
            if showsAge, let age = account.age {
                Text(LimitsText.shortAge(age))
                    .foregroundStyle(Terminal.dim)
            }
        }
    }

    /// The flash color of an alert, so the expanded alert matches the flash after it (alert badge spec §2).
    private func flashColor(_ alert: LimitsAlert) -> NotchFlashColor {
        NotchFlash.color(of: alert, thresholds: model.state.thresholds)
    }

    /// "updated 2 min ago ↻": with the usage API on, the whole line refreshes on click.
    @ViewBuilder
    private func ageRow(_ account: AccountLimitsViewState) -> some View {
        let age = LimitsText.notchAgeText(account.age, isWaiting: account.isWaiting)
        let isRefreshHovered = hoveredRefresh == account.name
        switch account.refresh {
        case .hidden:
            Text(age)
                .foregroundStyle(Terminal.dim)
                .lineLimit(1)
        case .fetching:
            HStack(spacing: 6) {
                Text("refreshing…")
                    .foregroundStyle(Terminal.dim)
                Spacer(minLength: 8)
                ProgressView()
                    .controlSize(.mini)
                    .tint(.white)
                    .frame(width: 14, height: 14)
            }
        case .unavailable:
            HStack(spacing: 6) {
                Text(age)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("↻")
            }
            .foregroundStyle(Terminal.faint)
            .help("Anthropic asked to wait before the next refresh")
        case .ready:
            Button {
                model.onRefresh?()
            } label: {
                HStack(spacing: 6) {
                    Text(isRefreshHovered ? "click to refresh" : age)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text("↻")
                        .fontWeight(.semibold)
                }
                .foregroundStyle(isRefreshHovered ? Terminal.text : Terminal.dim)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(.white.opacity(isRefreshHovered ? 0.1 : 0))
                )
                .padding(.horizontal, -4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .onHover { hoveredRefresh = $0 ? account.name : nil }
            .animation(.easeOut(duration: 0.12), value: isRefreshHovered)
            .help(LimitsText.refreshHelp(isWaiting: account.isWaiting))
        }
    }

    private func windowRow(_ kind: UsageWindowKind, in account: AccountLimitsViewState) -> some View {
        let window = account.windows.first { $0.kind == kind }
        let isCurrent = window.map { $0.resetsAt > model.state.now } ?? false
        let notStarted = !isCurrent && account.hasData
        let percent = isCurrent ? window?.usedPercent : (notStarted ? 0 : nil)
        let level = notStarted ? .normal : LimitsPresentation.level(of: isCurrent ? window : nil, thresholds: model.state.thresholds)
        let color = percent == nil ? Terminal.dim : level.notchColor
        let bar = TerminalBar.bar(percent: percent, width: Self.barWidth)
        let percentText = percent.map(UsageFormatting.percentText) ?? "—"
        let reset = LimitsText.windowResetLabel(
            resetsAt: isCurrent ? window?.resetsAt : nil,
            notStarted: notStarted,
            now: model.state.now
        )
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 0) {
                Text("\(kind.shortLabel) ")
                // The bar keeps its width; a long label on the right never squeezes it onto two lines.
                HStack(spacing: 0) {
                    Text("[")
                        .foregroundStyle(Terminal.dim)
                    Text(bar.filled)
                        .foregroundStyle(color)
                    Text(bar.empty)
                        .foregroundStyle(Terminal.faint)
                    Text("]")
                        .foregroundStyle(Terminal.dim)
                }
                .fixedSize()
                Text(String(repeating: " ", count: max(1, 5 - percentText.count)) + percentText)
                    .fontWeight(.semibold)
                    .foregroundStyle(color)
                    .contentTransition(.numericText(value: percent ?? 0))
                    .animation(.snappy, value: percent)
                Spacer(minLength: 6)
                Text(reset)
                    .foregroundStyle(Terminal.dim)
                    .lineLimit(1)
                    .help(notStarted ? LimitsText.notStartedText : "")
            }
            if isCurrent, let window, let forecast = account.forecasts[kind] {
                Text("   " + LimitsText.forecastText(forecast, now: model.state.now))
                    .foregroundStyle(LimitsPresentation.forecastLevel(of: window, thresholds: model.state.thresholds).notchColor)
            }
        }
    }
}

/// An alert's mark as a glowing badge in its color that pulses three times, then rests (alert badge spec §2).
struct AlertBadge: View {
    static let pulses = 3
    static let pulseDuration = 1.6

    let symbol: String
    let color: NotchFlashColor

    @State private var isSwelling = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(symbol)
            .fontWeight(.bold)
            .foregroundStyle(color.color)
            .frame(width: 18, height: 18)
            .background(Circle().fill(color.color.opacity(0.18)))
            .shadow(color: color.color.opacity(isSwelling ? 0.75 : 0.35), radius: isSwelling ? 7 : 3)
            .task {
                // Reduce Motion keeps the resting glow. Runs only while the alert is shown; closing it cancels the task.
                guard !reduceMotion else { return }
                for _ in 0..<Self.pulses {
                    for swelling in [true, false] {
                        guard !Task.isCancelled else { return }
                        withAnimation(.easeInOut(duration: Self.pulseDuration / 2)) {
                            isSwelling = swelling
                        }
                        try? await Task.sleep(for: .seconds(Self.pulseDuration / 2))
                    }
                }
            }
    }
}
