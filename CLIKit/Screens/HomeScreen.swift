import Foundation

/// `workdeck` with no arguments (spec §5.1): the box of limits, Live, Recent chats and the hints.
nonisolated enum HomeScreen {
    /// A row ↑↓ can select: Live rows first, then Recent chats.
    nonisolated enum Item: Equatable, Sendable {
        case session(ClaudeSession)
        case chat(ChatSummary)

        /// The identity the selection follows when the data changes: a session by its ID, a chat by its row ID.
        var key: String {
            switch self {
            case .session(let session): "session:" + session.id
            case .chat(let chat): "chat:" + chat.rowID
            }
        }
    }

    static let recentCount = 8
    static let limitBarCells = 12

    static let hint = ScreenParts.hint([
        ("↑↓", "select"), ("⏎", "open"), ("tab", "account"), ("/", "commands"), (nil, "type to filter"),
    ])

    /// The eight newest chats the filter finds, by title or project, like the Chats window's search.
    static func recentChats(_ state: InteractiveState) -> [ChatSummary] {
        let titles = ChatGroups.titles(state.data.chats)
        return Array(state.data.chats.lazy.filter { ChatGroups.matches($0, query: state.filter, titles: titles) }.prefix(recentCount))
    }

    static func items(_ state: InteractiveState) -> [Item] {
        state.data.sessions.map(Item.session) + recentChats(state).map(Item.chat)
    }

    /// The frame for a terminal of `width` × `height`: at most 64 columns wide (one less than the terminal) and one row
    /// shorter than the terminal.
    static func lines(_ state: InteractiveState, width: Int, height: Int, now: Date,
                      calendar: Calendar = .current) -> [StyledLine] {
        let contentWidth = ScreenParts.contentWidth(width)
        let maxLines = max(0, height - 1)
        let sessions = state.data.sessions
        let selectedSession = sessions.indices.contains(state.selection) ? state.selection : nil
        let selectedChat = selectedSession == nil ? state.selection - sessions.count : nil

        let box = boxLines(state.data, width: contentWidth, now: now, calendar: calendar) + tmuxWarning(state.data)
        // The update line belongs with the hints: it stays when the lists are cut to fit.
        let footer = updateLine(state.data) + ScreenParts.footer(hint: hint, state: state)
        let live = Section(
            header: StyledLine([StyledSpan(" "), StyledSpan("Live", .bold)]),
            rows: sessions.enumerated().map { index, session in
                ScreenParts.sessionRow(session, isSelected: index == selectedSession, spinnerFrame: state.spinnerFrame,
                                       instances: state.data.instances, width: contentWidth, now: now)
            },
            selected: selectedSession
        )
        let recent = Section(
            header: recentHeader(filter: state.filter),
            rows: chatRows(state, selected: selectedChat, contentWidth: contentWidth, now: now),
            selected: selectedChat
        )
        let sections = sessions.isEmpty ? [recent] : [live, recent]

        var full = box
        for section in sections {
            full += [ScreenParts.blank, section.header] + section.rows
        }
        full += [ScreenParts.blank] + footer
        if full.count <= maxLines {
            return full.map { $0.cut(to: contentWidth) }
        }
        // Too tall: blank lines go, then each list keeps the rows around its selection, then the box goes.
        let compact = compacted(sections, box: box, footer: footer, maxLines: maxLines)
            ?? compacted(sections, box: [], footer: footer, maxLines: maxLines)
            ?? Array(footer.prefix(maxLines))
        return compact.map { $0.cut(to: contentWidth) }
    }

    // MARK: Box

    static func boxLines(_ data: InteractiveData, width: Int, now: Date, calendar: Calendar) -> [StyledLine] {
        let macName = CLIText.sanitized(data.macName)
        let title = macName.isEmpty ? "Workdeck" : "Workdeck · " + macName
        let inside = max(0, width - 4)
        let widest = data.limits.map { CLIText.displayWidth(displayName(of: $0)) }.max() ?? 0
        let nameWidth = min(max(widest, 5), 12)
        let lines = data.limits.map {
            limitsLine($0, data: data, nameWidth: nameWidth, inside: inside, now: now, calendar: calendar)
        }
        return ScreenParts.box(title: title, lines: lines, width: width)
    }

    /// Under the box while tmux is missing (spec §5.5).
    static func tmuxWarning(_ data: InteractiveData) -> [StyledLine] {
        guard data.tmux == nil else { return [] }
        return [
            StyledLine([StyledSpan(" ! tmux is not installed: chats over SSH need it.", .waiting)]),
            StyledLine([StyledSpan("   Press i to install it with Homebrew.", .dim)]),
        ]
    }

    /// One dim line above the hints while the app remembers a newer version (settings spec §5.6).
    static func updateLine(_ data: InteractiveData) -> [StyledLine] {
        guard let update = data.availableUpdate else { return [] }
        return [StyledLine([StyledSpan(" "), StyledSpan(CLIUpdate.available(CLIText.sanitized(update.version)), .dim)])]
    }

    /// `codex` for Codex's block, otherwise the instance's name.
    static func displayName(of block: CLILimitsBlock) -> String {
        block.name == CLILimits.codexName ? "codex" : CLIText.sanitized(block.name)
    }

    /// `main  5h ███████░░░░░ 62%  ↺ 1h 20m   week 41%`, the name in `nameWidth` columns; Codex shows only the kinds
    /// it reports, a week alone with its reset at the right. Figures older than the window they describe are dim,
    /// with their age.
    static func limitsLine(_ block: CLILimitsBlock, data: InteractiveData, nameWidth: Int, inside: Int, now: Date,
                           calendar: Calendar) -> [StyledSpan] {
        let name = CLIText.truncated(displayName(of: block), to: nameWidth)
        let nameRole: StyleRole = block.name == CLILimits.codexName
            ? .codex : ScreenParts.accountRole(block.name, instances: data.instances)
        let head = [StyledSpan(name, nameRole), ScreenParts.spaces(nameWidth - CLIText.displayWidth(name))]
        guard let windows = block.windows else {
            return head + [StyledSpan(" "), StyledSpan("no data yet", .dim)]
        }
        let fiveHour = windows.first { $0.kind == .fiveHour }
        let week = windows.first { $0.kind == .sevenDay }
        let weekLevel = LimitsLevel.of(week, thresholds: data.thresholds)
        let age = block.isOutdated ? [StyledSpan(" · " + LimitsText.shortAge(block.age ?? 0), .dim)] : []
        var spans: [StyledSpan]
        if block.kinds.contains(.fiveHour) {
            let level = LimitsLevel.of(fiveHour, thresholds: data.thresholds)
            spans = head + [StyledSpan(" "), StyledSpan("5h", .dim), StyledSpan(" ")]
                + ScreenParts.bar(fiveHour, cells: limitBarCells, level: level)
                + ScreenParts.percent(fiveHour, level: level)
                + [ScreenParts.spaces(2)]
            if let fiveHour {
                let reset = "↺ " + LimitsText.shortResetText(fiveHour.resetsAt, now: now, calendar: calendar)
                spans += [StyledSpan(reset, .dim), ScreenParts.spaces(9 - CLIText.displayWidth(reset))]
            } else {
                spans.append(ScreenParts.spaces(9))
            }
            if block.kinds.contains(.sevenDay) {
                spans += [ScreenParts.spaces(2), StyledSpan("week", .dim)] + ScreenParts.percent(week, level: weekLevel)
            }
            spans = ScreenParts.trimmed(spans) + age
        } else if block.kinds.contains(.sevenDay) {
            var tail = [StyledSpan("week", .dim)] + ScreenParts.percent(week, level: weekLevel)
            if let week {
                let reset = "↺ " + LimitsText.shortResetText(week.resetsAt, now: now, calendar: calendar)
                tail += [ScreenParts.spaces(2), StyledSpan(reset, .dim)]
            }
            tail = ScreenParts.trimmed(tail) + age
            let gap = max(1, inside - ScreenParts.width(head) - ScreenParts.width(tail))
            spans = head + [ScreenParts.spaces(gap)] + tail
        } else {
            spans = head
        }
        guard block.isOutdated else { return spans }
        return spans.map { span in
            guard case .level = span.role else { return span }
            return StyledSpan(span.text, .dim)
        }
    }

    // MARK: Lists

    private static func recentHeader(filter: String) -> StyledLine {
        var spans = [StyledSpan(" "), StyledSpan("Recent chats", .bold)]
        if !filter.isEmpty {
            spans += [ScreenParts.spaces(3), StyledSpan("filter: ", .dim), StyledSpan(CLIText.sanitized(filter), .accent),
                      StyledSpan("▏", .accent)]
        }
        return StyledLine(spans)
    }

    /// The columns of Recent chats at `contentWidth`: under 60 columns the age goes, under 50 the project too; the
    /// title takes the rest, less the widest tags of the list (at most `ChatColumns.maxTags`) so the columns line up.
    static func chatColumns(contentWidth: Int, tagsWidth: Int) -> ChatColumns {
        let project: Int? = contentWidth >= 50 ? 12 : nil
        let age: Int? = contentWidth >= 60 ? 4 : nil
        let account = 10
        let fixed = 3 + (project.map { $0 + 2 } ?? 0) + 2 + account + (age.map { $0 + 2 } ?? 0)
        let reserve = tagsWidth > 0 ? min(tagsWidth, ChatColumns.maxTags) + 2 : 0
        return ChatColumns(title: max(1, contentWidth - fixed - reserve), project: project, account: account, age: age)
    }

    private static func chatRows(_ state: InteractiveState, selected: Int?, contentWidth: Int, now: Date) -> [StyledLine] {
        let chats = recentChats(state)
        guard !chats.isEmpty else {
            let text = if !state.data.chatsScanned {
                ScreenParts.readingChats
            } else if state.filter.isEmpty {
                "No chats."
            } else {
                "No chats match \"\(CLIText.sanitized(state.filter))\"."
            }
            return [StyledLine([ScreenParts.spaces(3), StyledSpan(text, .dim)])]
        }
        let open = Set(state.data.sessions.map(\.id))
        let titles = ChatGroups.titles(state.data.chats)
        let tagsWidth = chats.map { ScreenParts.width(ScreenParts.tagSpans($0, isOpen: open.contains($0.id))) }.max() ?? 0
        let columns = chatColumns(contentWidth: contentWidth, tagsWidth: tagsWidth)
        return chats.enumerated().map { index, chat in
            ScreenParts.chatRow(chat, project: titles[chat.projectDirectoryName] ?? chat.projectName, columns: columns,
                                isSelected: index == selected, isOpen: open.contains(chat.id),
                                instances: state.data.instances, now: now)
        }
    }

    // MARK: Fitting

    nonisolated private struct Section {
        var header: StyledLine
        var rows: [StyledLine]
        var selected: Int?
    }

    /// The box, the sections without blank lines, the footer, in `maxLines`: each section takes its header and one
    /// row while there is room, the selection's first, then the rest of the room goes to the selection's section,
    /// then the other; each list keeps its selection in view. `nil` when the selection's row does not fit.
    private static func compacted(_ sections: [Section], box: [StyledLine], footer: [StyledLine], maxLines: Int) -> [StyledLine]? {
        var room = maxLines - box.count - footer.count
        let selectedIndex = sections.firstIndex { $0.selected != nil } ?? sections.count - 1
        let order = [selectedIndex] + sections.indices.filter { $0 != selectedIndex }
        var shown = Array(repeating: 0, count: sections.count)
        for index in order where room >= 2 && !sections[index].rows.isEmpty {
            shown[index] = 1
            room -= 2
        }
        guard shown[selectedIndex] > 0 else { return nil }
        for index in order where shown[index] > 0 {
            let extra = min(sections[index].rows.count - shown[index], room)
            shown[index] += extra
            room -= extra
        }
        var lines = box
        for (index, section) in sections.enumerated() where shown[index] > 0 {
            let range = ScreenParts.visibleRange(count: section.rows.count, selected: section.selected, visible: shown[index])
            lines += [section.header] + section.rows[range]
        }
        return lines + footer
    }
}
