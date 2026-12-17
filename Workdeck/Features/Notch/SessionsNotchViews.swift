import SwiftUI

extension SessionStatus {
    var notchColor: Color {
        switch self {
        case .waiting: .orange
        case .working: .green
        case .idle: .white.opacity(0.4)
        case .compacting: .cyan
        }
    }
}

extension SessionsLevel {
    var notchColor: Color? {
        switch self {
        case .none: nil
        case .idle: .white.opacity(0.4)
        case .working: .green
        case .waiting: .orange
        }
    }
}

/// "●2 ✦3" on the right of the compact notch: active sessions (working, compacting or waiting for you),
/// and running subagents when there are any. Numbers roll when they change.
struct SessionsCounter: View {
    let state: SessionsViewState
    /// An alert's flash; session alerts flash the dot, "needs you" blinking (flash spec §2.1).
    var flash: NotchFlashEvent? = nil
    /// Last week's recap waits to be seen (recap spec §3.2).
    var showsRecap = false

    var body: some View {
        let dotFlash = flash?.dot
        let blinks = flash?.dotBlinks == true
        HStack(spacing: 6) {
            if showsRecap {
                Text("◆")
                    .foregroundStyle(.white)
                    .transition(.opacity)
            }
            // The dot also shows for its flash when no session is active, e.g. right after the last one finished.
            if let color = state.activeCount > 0 ? state.level.notchColor : (dotFlash != nil ? Color.clear : nil) {
                HStack(spacing: 1) {
                    Text("●")
                        .foregroundStyle(color)
                        .flashMark(flash, color: dotFlash, blinks: blinks) {
                            Text("●")
                        }
                    if state.activeCount > 0 {
                        Text("\(state.activeCount)")
                            .foregroundStyle(.white)
                            .contentTransition(.numericText(value: Double(state.activeCount)))
                    }
                }
                // A dot shown only for a flash fades in and out instead of popping (flash spec §2.1).
                .transition(.opacity)
            }
            if state.agentCount > 0 {
                HStack(spacing: 1) {
                    Text("✦")
                        .foregroundStyle(.cyan)
                    Text("\(state.agentCount)")
                        .foregroundStyle(.white)
                        .contentTransition(.numericText(value: Double(state.agentCount)))
                }
            }
        }
        .animation(.snappy, value: state.activeCount)
        .animation(.snappy, value: showsRecap)
        .animation(.snappy, value: dotFlash != nil)
        .animation(.snappy, value: state.agentCount)
        .animation(.snappy, value: state.level)
    }
}

/// Sessions with their running agents as a tree; a click brings the session's window forward.
/// Shown only in the expanded notch, so its animations run only while someone is looking.
struct SessionsList: View {
    let state: SessionsViewState
    /// An alert's flash: the status dots of the sessions it is about glow (flash spec §2.3).
    var flash: NotchFlashEvent? = nil
    let onActivate: (String) -> Void

    @State private var hoveredID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: TerminalSpinner.frameInterval)) { context in
            VStack(alignment: .leading, spacing: 3) {
                ForEach(state.groups) { group in
                    let header = Self.groupHeader(group)
                    TerminalHeader(title: header.title, trailing: header.count)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    ForEach(group.rows) { row in
                        Button {
                            onActivate(row.id)
                        } label: {
                            rowView(row, at: context.date)
                        }
                        .buttonStyle(.plain)
                        .pointerStyle(.link)
                        .onHover { hovering in
                            if hovering {
                                hoveredID = row.id
                            } else if hoveredID == row.id {
                                hoveredID = nil
                            }
                        }
                        .help(Self.helpText(row))
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                if state.hiddenSessionCount > 0 {
                    Text(SessionsText.moreSessions(state.hiddenSessionCount))
                        .foregroundStyle(Terminal.dim)
                }
            }
            .animation(.snappy, value: state.rows.map(\.id))
            .animation(.snappy, value: state.groups.map(\.id))
            .animation(.snappy, value: state.rows.flatMap { $0.agents.map(\.id) })
            // Rows below a growing ticker slide with it (notch polish spec §4).
            .animation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.38), value: state.rows.map { $0.steps.map(\.id) })
            .animation(.snappy, value: state.rows.map(\.isFocused))
            .animation(.snappy, value: state.rows.map { [$0.actionLines, $0.turn?.lines] + $0.steps.map(\.lines) + $0.agents.map(\.actionLines) })
        }
    }

    /// A project's line: its name and how many of the shown chats are in it.
    static func groupHeader(_ group: SessionGroup) -> (title: String, count: String) {
        (group.id, "\(group.rows.count)")
    }

    /// The characters of an action that always show.
    static let actionMinimumChars = 10
    /// That many characters of the notch's 11 pt monospaced font.
    static let actionMinimumWidth: CGFloat = {
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        return CGFloat(actionMinimumChars) * ("0" as NSString).size(withAttributes: [.font: font]).width
    }()

    /// The chat's name: its title (semibold), or `new chat` dim and regular before it has one.
    static func name(_ row: SessionRow) -> (text: String, weight: Font.Weight, isDim: Bool) {
        if let title = row.title { return (title, .semibold, false) }
        return (SessionsText.newChat, .regular, true)
    }

    /// The project lines the list draws, in order.
    static func headerTitles(_ state: SessionsViewState) -> [String] {
        state.groups.map { groupHeader($0).title }
    }

    static func helpText(_ row: SessionRow) -> String {
        "Open \(row.title ?? row.projectName)"
    }

    private func rowView(_ row: SessionRow, at date: Date) -> some View {
        let isHovered = hoveredID == row.id
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Group {
                    if state.showsAgentMarks {
                        AgentIcon(agent: row.agent, size: 12)
                    } else {
                        Text(row.status == .idle ? "○" : "●")
                            .foregroundStyle(row.status.notchColor)
                    }
                }
                .opacity(Self.leadingOpacity(row.status, at: date, isAgentMark: state.showsAgentMarks, isFlashing: flash?.projects.contains(row.projectName) == true))
                .flashGlow(
                    flash,
                    color: flash?.projects.contains(row.projectName) == true ? flash?.dot : nil,
                    blinks: flash?.dotBlinks == true,
                    radius: 4
                )
                let name = Self.name(row)
                Text(name.text)
                    .fontWeight(name.weight)
                    .foregroundStyle(name.isDim ? AnyShapeStyle(Terminal.dim) : AnyShapeStyle(.foreground))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    // The title is cut at its end before the state word and the time, which are never cut; a
                    // working row's action in the state's place may be cut but keeps `actionMinimumWidth`.
                    .layoutPriority(1)
                if let account = row.account {
                    Text(account)
                        .foregroundStyle(.purple)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Text(showsAction(row) ? (row.action ?? "") : SessionsText.statusText(row.status))
                    .foregroundStyle(row.status == .idle ? Terminal.dim : row.status.notchColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: !showsAction(row), vertical: false)
                    .frame(minWidth: showsAction(row) ? Self.actionMinimumWidth : nil, alignment: .leading)
                if showsAction(row), let lines = row.actionLines {
                    LineCountsText(lines: lines)
                }
                Text(isHovered ? "↗ open" : (row.status == .waiting ? "" : SessionsText.duration(from: row.since, to: state.now)))
                    .foregroundStyle(isHovered ? Terminal.text : Terminal.dim)
                    .frame(minWidth: 44, alignment: .trailing)
                    .fixedSize(horizontal: true, vertical: false)
            }
            if !row.steps.isEmpty {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(row.steps) { step in
                        stepView(step, at: date)
                            // A new step slides in from below; the oldest rises and fades out (notch polish spec §4).
                            .transition(reduceMotion ? .opacity : .asymmetric(
                                insertion: .opacity.combined(with: .move(edge: .bottom)),
                                removal: .opacity.combined(with: .move(edge: .top))
                            ))
                    }
                }
                .padding(.vertical, 2)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black, location: 0.16),
                            .init(color: .black, location: 0.92),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
            ForEach(Array(row.agents.enumerated()), id: \.element.id) { index, agent in
                agentView(agent, isLast: index == row.agents.count - 1 && row.hiddenAgentCount == 0, at: date)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if row.hiddenAgentCount > 0 {
                HStack(spacing: 6) {
                    Text(SessionsText.branch(isLast: true))
                        .foregroundStyle(Terminal.faint)
                    Text(SessionsText.moreAgents(row.hiddenAgentCount))
                        .foregroundStyle(Terminal.dim)
                }
                .font(Terminal.font(10))
            }
            if let turn = row.turn {
                turnView(turn)
            }
        }
        .opacity(row.status == .idle && !isHovered ? 0.7 : 1)
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(.white.opacity(isHovered ? 0.1 : 0))
        )
        .padding(.horizontal, -4)
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }

    /// The focused session's action is in its ticker; other working sessions show it in the row.
    private func showsAction(_ row: SessionRow) -> Bool {
        row.status == .working && !row.isFocused && row.action != nil
    }

    /// One ticker line, lined up with the project name: the current step bright with `▸` and a shimmer, finished
    /// ones faint with `✓`, a little smaller and to the left (notch polish spec §4).
    private func stepView(_ step: StepRow, at date: Date) -> some View {
        let isCurrent = step.age == 0
        return HStack(spacing: 6) {
            // Takes the status dot's width.
            Text("●").hidden()
            HStack(spacing: 6) {
                // Only the mark and text step back; the counts keep their column.
                HStack(spacing: 6) {
                    Text(SessionsText.stepMark(step))
                        .foregroundStyle(isCurrent ? Terminal.text : Terminal.faint)
                    stepText(step, isCurrent: isCurrent, at: date)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .scaleEffect(isCurrent || reduceMotion ? 1 : 0.92, anchor: .leading)
                .offset(x: isCurrent || reduceMotion ? 0 : -4)
                Spacer(minLength: 6)
                if let lines = step.lines {
                    LineCountsText(lines: lines)
                        .opacity(isCurrent ? 1 : 0.4)
                }
            }
            .font(Terminal.font(10))
        }
    }

    @ViewBuilder
    private func stepText(_ step: StepRow, isCurrent: Bool, at date: Date) -> some View {
        if isCurrent {
            shimmeringText(step.action, at: date)
        } else {
            Text(step.action)
                .foregroundStyle(Terminal.faint)
        }
    }

    /// What is running now: a light band crosses the text every `TickerShimmer.period` (notch polish spec §4);
    /// with Reduce Motion, plain bright text.
    @ViewBuilder
    private func shimmeringText(_ text: String, at date: Date) -> some View {
        if !reduceMotion {
            let phase = TickerShimmer.phase(at: date)
            Text(text)
                .foregroundStyle(
                    LinearGradient(
                        stops: [
                            .init(color: Terminal.dim, location: 0),
                            .init(color: Terminal.text, location: 0.5),
                            .init(color: Terminal.dim, location: 1),
                        ],
                        startPoint: UnitPoint(x: phase - 0.3, y: 0.5),
                        endPoint: UnitPoint(x: phase + 0.3, y: 0.5)
                    )
                )
        } else {
            Text(text)
                .foregroundStyle(Terminal.text)
        }
    }

    /// The turn's edits, the last line of the session's block (spec §3.4).
    private func turnView(_ turn: TurnRow) -> some View {
        HStack(spacing: 6) {
            Text("●").hidden()
            HStack(spacing: 6) {
                Text(SessionsText.turn(turn))
                    .foregroundStyle(Terminal.dim)
                    .lineLimit(1)
                Spacer(minLength: 6)
                LineCountsText(lines: turn.lines)
            }
            .font(Terminal.font(10))
        }
    }

    /// Two lines per agent: what it works on (description or type, model, custom type, background) and what it
    /// does now (action, steps).
    private func agentView(_ agent: AgentRow, isLast: Bool, at date: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(SessionsText.branch(isLast: isLast))
                    .foregroundStyle(Terminal.faint)
                Text(TerminalSpinner.frame(at: date))
                    .foregroundStyle(.cyan)
                HStack(spacing: 0) {
                    Text(agent.name)
                        .foregroundStyle(Terminal.text)
                    if let model = agent.model {
                        Text(" · \(model)")
                            .foregroundStyle(Terminal.dim)
                    }
                    if let customType = agent.customType {
                        Text(" · \(customType)")
                            .foregroundStyle(Terminal.dim)
                    }
                }
                .lineLimit(1)
                .truncationMode(.tail)
                if agent.isBackground {
                    Text("bg")
                        .foregroundStyle(.cyan.opacity(0.7))
                }
                Spacer(minLength: 6)
                Text(SessionsText.duration(from: agent.startedAt, to: state.now))
                    .foregroundStyle(Terminal.dim)
            }
            HStack(spacing: 6) {
                // Continue the tree line past this agent unless it is the last branch.
                Text(isLast ? " " : "│")
                    .foregroundStyle(Terminal.faint)
                Text(" ")
                agentDetail(agent, at: date)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let lines = agent.actionLines {
                    LineCountsText(lines: lines)
                }
                Spacer(minLength: 6)
                if agent.steps > 0 {
                    Text(SessionsText.steps(agent.steps))
                        .foregroundStyle(Terminal.dim)
                }
            }
        }
        .font(Terminal.font(10))
        .help([agent.type, agent.description, agent.model, agent.isBackground ? "background" : "foreground"].compactMap { $0 }.joined(separator: " · "))
    }

    /// An agent's current action shimmers like the focused session's current step; its description, before the
    /// first action, stays dim.
    @ViewBuilder
    private func agentDetail(_ agent: AgentRow, at date: Date) -> some View {
        if agent.action != nil {
            shimmeringText(agent.detail, at: date)
        } else {
            Text(agent.detail)
                .foregroundStyle(Terminal.dim)
        }
    }

    /// Working sessions pulse, sessions waiting for you blink slowly, idle ones stay still.
    /// The leading mark's strength: the dot pulses while working and waiting; an agent's icon pulses while working,
    /// stays full while it waits for you and dims while idle (agent marks spec §3.1). A flashing icon stays full: its
    /// glow is drawn from it.
    static func leadingOpacity(_ status: SessionStatus, at date: Date, isAgentMark: Bool, isFlashing: Bool = false) -> Double {
        if isAgentMark, isFlashing {
            return 1
        }
        return switch status {
        case .working, .compacting: TerminalPulse.opacity(at: date, period: 1.2, minimum: 0.4)
        case .waiting: isAgentMark ? 1 : TerminalPulse.opacity(at: date, period: 2, minimum: 0.25)
        case .idle: isAgentMark ? 0.4 : 1
        }
    }
}

/// "+12 −3" in green and red; a zero part is left out, and the counts are never truncated (spec §3.3).
struct LineCountsText: View {
    let lines: LineCounts

    var body: some View {
        HStack(spacing: 4) {
            if let added = SessionsText.added(lines) {
                Text(added)
                    .foregroundStyle(.green)
            }
            if let removed = SessionsText.removed(lines) {
                Text(removed)
                    .foregroundStyle(.red)
            }
        }
        .fixedSize()
        .transition(.opacity)
    }
}
