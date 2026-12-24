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
        let parts = state.parts
        TimelineView(.animation(minimumInterval: TerminalSpinner.frameInterval)) { context in
            VStack(alignment: .leading, spacing: 3) {
                ForEach(parts) { part in
                    if let mac = part.mac {
                        TerminalMacHeader(name: mac, fullName: part.macFullName ?? mac, icon: part.macIcon, chats: part.count)
                            .padding(.top, part.id == parts.first?.id ? 0 : 4)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    ForEach(part.groups) { group in
                        let header = Self.groupHeader(group)
                        // A long project name is cut in its middle; the count and the rules keep their size.
                        TerminalHeader(title: header.title, trailing: header.count, cutsTitle: true)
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
                }
                if state.hiddenSessionCount > 0 {
                    Text(SessionsText.moreSessions(state.hiddenSessionCount))
                        .foregroundStyle(Terminal.dim)
                }
            }
            .animation(.snappy, value: state.rows.map(\.id))
            .animation(.snappy, value: parts.map(\.id))
            .animation(.snappy, value: parts.flatMap(\.groups).map(\.id))
            .animation(.snappy, value: state.rows.flatMap { $0.agents.map(\.id) })
            // Rows below a growing ticker slide with it (notch polish spec §4).
            .animation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.38), value: state.rows.map { $0.steps.map(\.id) })
            .animation(.snappy, value: state.rows.map(\.isFocused))
            .animation(.snappy, value: state.rows.map { [$0.actionLines, $0.turn?.lines] + $0.steps.map(\.lines) + $0.agents.map(\.actionLines) })
        }
    }

    /// A project's line: its name and how many of the shown chats are in it.
    static func groupHeader(_ group: SessionGroup) -> (title: String, count: String) {
        (group.project, "\(group.rows.count)")
    }

    /// The characters of an action that always show.
    static let actionMinimumChars = 10
    /// That many characters of the notch's 11 pt monospaced font.
    static let actionMinimumWidth: CGFloat = {
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        return CGFloat(actionMinimumChars) * ("0" as NSString).size(withAttributes: [.font: font]).width
    }()

    /// The characters of a title that always show (final review, 2026-12-17).
    static let titleMinimumChars = 14
    /// That many characters of the title's font, the notch's 11 pt monospaced in semibold, and a point so the last one
    /// (the ellipsis of a cut title) is never dropped by rounding.
    static let titleMinimumWidth: CGFloat = {
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
        return CGFloat(titleMinimumChars) * ("0" as NSString).size(withAttributes: [.font: font]).width + 1
    }()

    /// The chat's name: its title (semibold), or `new chat` dim and regular before it has one.
    static func name(_ row: SessionRow) -> (text: String, weight: Font.Weight, isDim: Bool) {
        if let title = row.title { return (title, .semibold, false) }
        return (SessionsText.newChat, .regular, true)
    }

    static func helpText(_ row: SessionRow) -> String {
        "Open \(row.title ?? row.projectName)"
    }

    private func rowView(_ row: SessionRow, at date: Date) -> some View {
        let isHovered = hoveredID == row.id
        let flashes = flash?.projects.contains(SessionGroup.id(project: row.projectName, chat: row.id)) == true
        return VStack(alignment: .leading, spacing: 1) {
            // The state word, the line counts and the time stay whole at the row's right edge, the account whole, and a
            // title keeps `titleMinimumWidth`; a working row's action, at `actionMinimumWidth` with its counts, shows
            // where it fits beside them, else `working` (`SessionRowLayout`).
            SessionRowLayout(titleMinimum: row.title == nil ? 0 : Self.titleMinimumWidth) {
                Group {
                    if state.showsAgentMarks {
                        AgentIcon(agent: row.agent, size: 12)
                    } else {
                        Text(row.status == .idle ? "○" : "●")
                            .foregroundStyle(row.status.notchColor)
                    }
                }
                .opacity(Self.leadingOpacity(row.status, at: date, isAgentMark: state.showsAgentMarks, isFlashing: flashes))
                .flashGlow(
                    flash,
                    color: flashes ? flash?.dot : nil,
                    blinks: flash?.dotBlinks == true,
                    radius: 4
                )
                .rowPart(.mark)
                let name = Self.name(row)
                Text(name.text)
                    .fontWeight(name.weight)
                    .foregroundStyle(name.isDim ? AnyShapeStyle(Terminal.dim) : AnyShapeStyle(.foreground))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .clipped()
                    .rowPart(.title)
                if let account = row.account {
                    Text(account)
                        .foregroundStyle(.purple)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        .clipped()
                        .rowPart(.account)
                }
                if showsAction(row) {
                    Text(row.action ?? "")
                        .foregroundStyle(row.status.notchColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        .clipped()
                        .rowPart(.action)
                    if let lines = row.actionLines {
                        LineCountsText(lines: lines)
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                            .clipped()
                            .rowPart(.counts)
                    }
                }
                // In a row with an action, shown only when the action gives way.
                Text(SessionsText.statusText(row.status))
                    .foregroundStyle(row.status == .idle ? Terminal.dim : row.status.notchColor)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .clipped()
                    .rowPart(.state)
                let restingTime = row.status == .waiting ? "" : SessionsText.duration(from: row.since, to: state.now)
                Text(isHovered ? "↗ open" : restingTime)
                    .foregroundStyle(isHovered ? Terminal.text : Terminal.dim)
                    .lineLimit(1)
                    .fixedSize()
                    .rowPart(.time)
                if isHovered {
                    Text(restingTime)
                        .fixedSize()
                        .hidden()
                        .rowPart(.restingTime)
                }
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

/// Where a part of a session row's first line goes (`SessionRowLayout`).
nonisolated enum SessionRowPart: Sendable {
    /// The agent's mark or the status dot, at the leading edge; never cut.
    case mark
    /// The chat's name: its title keeps `SessionRowLayout.titleMinimum`; `new chat` keeps nothing.
    case title
    /// The account tag: always whole beside a title at its minimum.
    case account
    /// A working row's action in the state's place: at least `SessionsList.actionMinimumWidth` of it, or the state
    /// word takes its place.
    case action
    /// The action's line counts, shown and hidden with it; never cut.
    case counts
    /// The state word, never cut; in a row with an action it shows only when the action gives way.
    case state
    /// The time, or `↗ open` while hovered; never cut.
    case time
    /// The time a hovered row shows when not hovered, never drawn: whether the action fits is decided with it, so a
    /// hover never swaps the action for the state word.
    case restingTime
}

private nonisolated struct SessionRowPartKey: LayoutValueKey {
    static let defaultValue = SessionRowPart.state
}

extension View {
    /// Where this part goes in a `SessionRowLayout`.
    func rowPart(_ part: SessionRowPart) -> some View {
        layoutValue(key: SessionRowPartKey.self, value: part)
    }
}

/// How a session row's first line shares its width; a cut part of 0 is hidden.
nonisolated struct SessionRowFit: Equatable, Sendable {
    let title: CGFloat
    let account: CGFloat
    /// The action's width; 0 when the state word takes its place.
    let action: CGFloat
    let showsAction: Bool
    /// The time's text and the room left of it, up to `SessionRowLayout.timeColumn` when there is room.
    let timeSlot: CGFloat
}

/// Lays out a session row's first line (spec §3, §7; final review, 2026-12-17): the mark, the name and the account from
/// the leading edge; the state word or the action with its line counts, then the time, from the trailing edge, so
/// nothing is drawn past the row's right edge. The state word, the line counts and the time are never cut, the account
/// stays whole and a title keeps 14 characters. A working row's action, at its 10-character minimum with its line
/// counts, shows only when it fits beside all that; otherwise the row says `working`. Room left goes to the time's
/// column and the gap (so state words line up across rows), then to the rest of the title, then to the rest of the
/// action.
struct SessionRowLayout: Layout {
    static let spacing: CGFloat = 6
    /// Between the names and the trailing parts: at least `spacing`, this much when there is room.
    static let gap: CGFloat = 12
    /// The time's column when there is room: wide enough for `↗ open` and `1h 23m`.
    static let timeColumn: CGFloat = 44
    /// A name narrower than this is not shown: "W…" says nothing.
    static let minimumCut: CGFloat = 20

    /// How much of a title always shows (`SessionsList.titleMinimumWidth`); 0 for `new chat`, which is cut first.
    var titleMinimum: CGFloat

    /// The widths a row of `available` points gives its parts, from their ideal widths (0 for a part not there).
    /// `time` is the time shown, `restingTime` the one shown when the row is not hovered.
    static func fit(
        available: CGFloat, mark: CGFloat, title: CGFloat, titleMinimum: CGFloat, account: CGFloat,
        action: CGFloat, counts: CGFloat, actionMinimum: CGFloat, state: CGFloat, time: CGFloat, restingTime: CGFloat
    ) -> SessionRowFit {
        let s = spacing
        func cut(_ ideal: CGFloat, to room: CGFloat) -> CGFloat {
            if ideal <= room { return ideal }
            return room >= minimumCut ? room : 0
        }
        func leading(_ title: CGFloat, _ account: CGFloat) -> CGFloat {
            mark + s + title + (title > 0 && account > 0 ? s : 0) + account
        }
        func trailing(_ main: CGFloat, _ counts: CGFloat, _ time: CGFloat) -> CGFloat {
            main + (counts > 0 ? s + counts : 0) + (time > 0 ? s + time : 0)
        }
        let keep = min(title, titleMinimum)
        let actionFloor = min(action, actionMinimum)
        // The action with its minimum and its counts beside the title's minimum, the whole account and the time.
        let showsAction = action > 0 && leading(keep, account) + s + trailing(actionFloor, counts, restingTime) <= available
        var room = available - s - (showsAction ? trailing(actionFloor, counts, time) : trailing(state, 0, time))
        // Short of room even so (a long account, `waiting for you`, `↗ open`): the title goes below its minimum,
        // then the account is cut.
        var titleWidth = keep
        var accountWidth = account
        if leading(keep, account) > room {
            titleWidth = cut(keep, to: room - leading(0, account) - (account > 0 ? s : 0))
            if titleWidth == 0 {
                accountWidth = cut(account, to: room - leading(0, 0))
            }
        }
        room -= leading(titleWidth, accountWidth)
        // The time's column (an empty time keeps its spacing too) and the full gap.
        let softTime = min(max(0, timeColumn - time) + (time > 0 ? 0 : s), max(0, room))
        room -= softTime
        room -= min(gap - s, max(0, room))
        // The rest of the title, or `new chat`, which keeps nothing and needs its spacing beside the account.
        if title > titleWidth, room > 0 {
            if titleWidth > 0 {
                let extra = min(title - titleWidth, room)
                titleWidth += extra
                room -= extra
            } else if keep == 0 {
                let spacing = accountWidth > 0 ? s : 0
                titleWidth = cut(title, to: room - spacing)
                room -= titleWidth > 0 ? titleWidth + spacing : 0
            }
        }
        let actionWidth = showsAction ? actionFloor + min(action - actionFloor, max(0, room)) : 0
        return SessionRowFit(title: titleWidth, account: accountWidth, action: actionWidth, showsAction: showsAction, timeSlot: time + softTime)
    }

    /// The row takes the width it is offered (the time sits at its right edge); asked for its ideal or an unbounded
    /// width, every part at its natural width.
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let parts = subviews.map { $0[SessionRowPartKey.self] }
        let height = sizes.map(\.height).max() ?? 0
        if let width = proposal.width, width.isFinite {
            return CGSize(width: width, height: height)
        }
        // Natural: every part but the state word that would give way and the resting time, the time in its column.
        let hasAction = parts.contains(.action)
        let shown = subviews.indices.filter { index in
            switch parts[index] {
            case .restingTime: false
            case .state: !hasAction
            default: sizes[index].width > 0.5
            }
        }
        let widths = shown.map { parts[$0] == .time ? max(sizes[$0].width, Self.timeColumn) : sizes[$0].width }
        // The gap takes the place of one spacing, between the names and the trailing parts.
        let ideal = widths.reduce(0, +) + Self.spacing * CGFloat(max(0, widths.count - 2)) + Self.gap
        return CGSize(width: ideal, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let parts = subviews.map { $0[SessionRowPartKey.self] }
        func index(_ part: SessionRowPart) -> Int? {
            parts.firstIndex(of: part)
        }
        func ideal(_ part: SessionRowPart) -> CGFloat {
            index(part).map { sizes[$0].width } ?? 0
        }
        let time = ideal(.time)
        let fit = Self.fit(
            available: bounds.width, mark: ideal(.mark), title: ideal(.title), titleMinimum: titleMinimum,
            account: ideal(.account), action: ideal(.action), counts: ideal(.counts),
            actionMinimum: SessionsList.actionMinimumWidth, state: ideal(.state), time: time,
            restingTime: index(.restingTime) != nil ? ideal(.restingTime) : time
        )
        func place(_ part: SessionRowPart, at x: CGFloat, width: CGFloat) {
            guard let index = index(part) else { return }
            subviews[index].place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
                                  proposal: ProposedViewSize(width: width, height: sizes[index].height))
        }
        /// A part not shown gets no room: its clipped frame draws nothing.
        func hide(_ part: SessionRowPart) {
            guard let index = index(part) else { return }
            subviews[index].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: .zero)
        }
        var x = bounds.minX
        place(.mark, at: x, width: ideal(.mark))
        x += ideal(.mark) + Self.spacing
        if fit.title > 0 {
            place(.title, at: x, width: fit.title)
            x += fit.title + Self.spacing
        } else {
            hide(.title)
        }
        if fit.account > 0 {
            place(.account, at: x, width: fit.account)
        } else {
            hide(.account)
        }
        var right = bounds.maxX
        place(.time, at: right - time, width: time)
        right -= fit.timeSlot + (time > 0 ? Self.spacing : 0)
        hide(.restingTime)
        if fit.showsAction {
            hide(.state)
            let counts = ideal(.counts)
            if counts > 0 {
                right -= counts
                place(.counts, at: right, width: counts)
                right -= Self.spacing
            }
            place(.action, at: right - fit.action, width: fit.action)
        } else {
            hide(.action)
            hide(.counts)
            place(.state, at: right - ideal(.state), width: ideal(.state))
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
