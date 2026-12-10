import Foundation

/// `/chats` (spec §5.3): every chat of every account grouped by project, newest project first, like the Chats window.
nonisolated enum ChatsScreen {
    /// A selectable row: a project's header (⏎ starts a new chat there) or one of its chats.
    nonisolated enum Row: Equatable, Sendable {
        /// The project's group and its Default Account while it names an instance.
        case header(ChatGroup, defaultAccount: String?)
        case chat(ChatSummary)

        var key: String {
            switch self {
            case .header(let group, _): "project:" + group.id
            case .chat(let chat): "chat:" + chat.rowID
            }
        }
    }

    /// A little wider than Home's box, so the hint line fits.
    static let maxWidth = 72

    static let hint = ScreenParts.hint([
        ("↑↓", "select"), ("⏎", "open"), ("tab", "account"), ("→", "actions"), ("⇧⇥", "accounts"), ("esc", "back"),
    ])

    /// The chats the filters leave: the period, the account, the typed text.
    static func groups(_ state: InteractiveState, now: Date) -> [ChatGroup] {
        let chats = CLIChats.filtered(state.data.chats, all: state.chatsAll, account: state.chatsAccount, now: now)
        // Labels of every chat, so a `parent/folder` title does not change with the filters.
        return ChatGroups.grouped(chats, query: state.filter, titles: ChatGroups.titles(state.data.chats))
    }

    static func rows(_ state: InteractiveState, now: Date) -> [Row] {
        groups(state, now: now).flatMap { group -> [Row] in
            let account = state.data.defaultAccounts[group.id].flatMap { name in
                state.data.instances.contains { $0.name == name } ? name : nil
            }
            return [.header(group, defaultAccount: account)] + group.chats.map(Row.chat)
        }
    }

    /// Whether the blank lines around the list fit: on a short terminal they go first.
    private static func isRoomy(height: Int, footerCount: Int) -> Bool {
        max(0, height - 1) >= 3 + footerCount + 1
    }

    /// Lines of the list that fit (rows, and the blank lines between projects): the terminal less its spare row, the
    /// header line, the footer, and the blank lines around the list while they fit. PgUp and PgDn move this many rows.
    static func visibleRows(height: Int, state: InteractiveState) -> Int {
        let footerCount = ScreenParts.footer(hint: hint, state: state).count
        return max(0, height - 1 - 1 - footerCount - (isRoomy(height: height, footerCount: footerCount) ? 2 : 0))
    }

    static func lines(_ state: InteractiveState, width: Int, height: Int, now: Date) -> [StyledLine] {
        let contentWidth = max(0, min(width - 1, maxWidth))
        let rows = rows(state, now: now)
        let footer = ScreenParts.footer(hint: hint, state: state)
        let head = headerLine(state, width: contentWidth)

        // The rows as drawn (a blank line between projects) and each one's index among `rows`.
        let columns = chatColumns(rows, state: state, contentWidth: contentWidth)
        let open = Set(state.data.sessions.map(\.id))
        let titles = ChatGroups.titles(state.data.chats)
        var drawn: [StyledLine] = []
        var rowOfLine: [Int] = []
        for (index, row) in rows.enumerated() {
            if case .header = row, index > 0 {
                drawn.append(ScreenParts.blank)
                rowOfLine.append(-1)
            }
            let isSelected = index == state.selection
            switch row {
            case .header(let group, let account):
                drawn.append(headerRow(group, defaultAccount: account, isSelected: isSelected, instances: state.data.instances,
                                       width: contentWidth))
            case .chat(let chat):
                drawn.append(ScreenParts.chatRow(chat, project: titles[chat.projectDirectoryName] ?? chat.projectName,
                                                 columns: columns, isSelected: isSelected, isOpen: open.contains(chat.id),
                                                 instances: state.data.instances, now: now))
            }
            rowOfLine.append(index)
        }
        if rows.isEmpty {
            let text = if !state.filter.isEmpty {
                "No chats match \"\(CLIText.sanitized(state.filter))\"."
            } else if state.chatsAll {
                "No chats."
            } else {
                "No chats in the last 30 days."
            }
            drawn = [StyledLine([ScreenParts.spaces(3), StyledSpan(text, .dim)])]
            rowOfLine = [-1]
        }

        // Blank lines around the list go first when the terminal is short.
        let roomy = isRoomy(height: height, footerCount: footer.count)
        let visible = visibleRows(height: height, state: state)
        let selectedLine = rowOfLine.firstIndex(of: state.selection)
        let range = ScreenParts.visibleRange(count: drawn.count, selected: selectedLine, visible: visible)
        var result = [head]
        if roomy { result.append(ScreenParts.blank) }
        result += drawn[range]
        if roomy { result.append(ScreenParts.blank) }
        return result + footer
    }

    // MARK: Parts

    /// `Chats · all accounts · last 30 days`, and `filter: auth▏` at the right while typing.
    private static func headerLine(_ state: InteractiveState, width: Int) -> StyledLine {
        var left = [StyledSpan(" "), StyledSpan("Chats", .bold), StyledSpan(" · ", .dim)]
        if let account = state.chatsAccount {
            left.append(StyledSpan(CLIText.sanitized(account), ScreenParts.accountRole(account, instances: state.data.instances)))
        } else {
            left.append(StyledSpan("all accounts", .dim))
        }
        left.append(StyledSpan(" · " + (state.chatsAll ? "all time" : "last 30 days"), .dim))
        guard !state.filter.isEmpty else { return StyledLine(spans: left) }
        let right = [StyledSpan("filter: ", .dim), StyledSpan(CLIText.sanitized(state.filter), .accent), StyledSpan("▏", .accent)]
        let gap = max(2, width - ScreenParts.width(left) - ScreenParts.width(right))
        return StyledLine(spans: left + [ScreenParts.spaces(gap)] + right)
    }

    /// ` ▍ api-server` with `default: work` at the right edge; the selected project's name is bold in the accent.
    private static func headerRow(_ group: ChatGroup, defaultAccount: String?, isSelected: Bool, instances: [ClaudeInstance],
                                  width: Int) -> StyledLine {
        let prefix = [StyledSpan(" "), StyledSpan("▍", .accent), StyledSpan(" ")]
        var right: [StyledSpan] = []
        if let defaultAccount {
            right = [StyledSpan("default: ", .dim),
                     StyledSpan(CLIText.sanitized(defaultAccount), ScreenParts.accountRole(defaultAccount, instances: instances))]
        }
        let reserved = right.isEmpty ? 0 : ScreenParts.width(right) + 2
        let name = StyledSpan(CLIText.sanitized(group.title), isSelected ? .selected : .secondary)
        let room = max(1, width - ScreenParts.width(prefix) - reserved)
        let left = ScreenParts.fitted([name], to: min(room, max(1, CLIText.displayWidth(name.text))))
        guard !right.isEmpty else { return StyledLine(spans: ScreenParts.trimmed(prefix + left)) }
        let gap = max(2, width - ScreenParts.width(prefix) - ScreenParts.width(left) - ScreenParts.width(right))
        return StyledLine(spans: prefix + left + [ScreenParts.spaces(gap)] + right)
    }

    /// Marker, title, account, age, tags; no project column, the headers carry it. Under 60 columns the age goes.
    private static func chatColumns(_ rows: [Row], state: InteractiveState, contentWidth: Int) -> ChatColumns {
        let open = Set(state.data.sessions.map(\.id))
        let tagsWidth = rows.compactMap { row -> Int? in
            guard case .chat(let chat) = row else { return nil }
            return ScreenParts.width(ScreenParts.tagSpans(chat, isOpen: open.contains(chat.id)))
        }.max() ?? 0
        let age: Int? = contentWidth >= 60 ? 4 : nil
        let account = 10
        let fixed = 3 + 2 + account + (age.map { $0 + 2 } ?? 0)
        let reserve = tagsWidth > 0 ? min(tagsWidth, ChatColumns.maxTags) + 2 : 0
        return ChatColumns(title: max(1, contentWidth - fixed - reserve), project: nil, account: account, age: age)
    }
}
