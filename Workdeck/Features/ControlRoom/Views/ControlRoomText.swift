import Foundation

/// Control Room's copy and the pure text rules its views follow (control room spec §4, §5). Titles and words pass
/// through here for display only.
nonisolated enum ControlRoomText {
    static let title = "Control Room"
    static let everyone = "Everyone"
    static let ended = "Ended"
    static let needsYou = "Needs you"
    static let noAgents = "No agents are running."
    static let emptyFeed = "Nothing in the last 7 days."
    /// The feed with "Needs you" on when nothing waits.
    static let nothingWaiting = "No agent is waiting for you."
    static let open = "Open"
    static let you = "You"
    static let answered = "Answered"
    static let showMore = "Show more"
    static let showLess = "Show less"
    /// After the capsules of a question that takes several of its options.
    static let chooseAny = "Choose any"
    static let inTmux = "In Workdeck's tmux"
    static let collapseSidebar = "Collapse Sidebar"
    static let expandSidebar = "Expand Sidebar"

    /// Lines of an agent's words shown before "Show more".
    static let collapsedLines = 6
    /// A row's preview is one line; this much of the words is enough to fill it.
    static let previewLength = 200

    /// "3 steps · Edit RateLimiter.swift · +12 −3 in 1 file": the count, the latest step, and the turn's line counts
    /// over its distinct files. The counts are left out when no step has any.
    static func stepsLine(_ steps: [FeedStep]) -> String {
        var parts = [steps.count == 1 ? "1 step" : "\(steps.count) steps"]
        if let latest = steps.last?.summary {
            parts.append(latest)
        }
        if let counts = counts(steps) {
            parts.append(counts)
        }
        return parts.joined(separator: " · ")
    }

    /// "+12 −3 in 1 file", or "+12 −3" when no file was named; `nil` when no step has counts.
    static func counts(_ steps: [FeedStep]) -> String? {
        let counted = steps.filter { $0.added != nil || $0.removed != nil }
        guard !counted.isEmpty else { return nil }
        let added = counted.reduce(0) { $0 + ($1.added ?? 0) }
        let removed = counted.reduce(0) { $0 + ($1.removed ?? 0) }
        let files = Set(steps.flatMap(\.files)).count
        let lines = "+\(added) \u{2212}\(removed)"
        guard files > 0 else { return lines }
        return "\(lines) in \(files == 1 ? "1 file" : "\(files) files")"
    }

    /// One step's counts, expanded: "+10" and "−2", drawn in green and red; `nil` when it has none.
    static func stepCounts(_ step: FeedStep) -> (added: String, removed: String)? {
        guard step.added != nil || step.removed != nil else { return nil }
        return ("+\(step.added ?? 0)", "\u{2212}\(step.removed ?? 0)")
    }

    /// One step's files, expanded, e.g. "a.swift, b.swift": those its summary does not name already ("Edit a.swift"
    /// names its file; Codex's "apply_patch" names none); `nil` when none is left.
    static func stepFiles(_ step: FeedStep) -> String? {
        let files = step.files.filter { !names(step.summary, file: $0) }
        return files.isEmpty ? nil : files.joined(separator: ", ")
    }

    /// Whether `summary` names `file` as a whole name: "Edit RoadMap.swift" does not name "Map.swift".
    static func names(_ summary: String, file: String) -> Bool {
        guard !file.isEmpty else { return true }
        /// Characters a file name goes on with, so a match next to one is part of a longer name.
        func continuesName(_ character: Character) -> Bool {
            character.isLetter || character.isNumber || "_-.".contains(character)
        }
        var searched = summary.startIndex..<summary.endIndex
        while let found = summary.range(of: file, range: searched) {
            let before = found.lowerBound > summary.startIndex ? summary[summary.index(before: found.lowerBound)] : nil
            let after = found.upperBound < summary.endIndex ? summary[found.upperBound] : nil
            if !(before.map(continuesName) ?? false) && !(after.map(continuesName) ?? false) {
                return true
            }
            searched = summary.index(after: found.lowerBound)..<summary.endIndex
        }
        return false
    }

    /// A day header: "Today", "Yesterday", else the weekday and date in the user's locale.
    static func dayHeader(_ day: Date, today: Date, calendar: Calendar, locale: Locale = .autoupdatingCurrent) -> String {
        let start = calendar.startOfDay(for: day)
        let todayStart = calendar.startOfDay(for: today)
        if start == todayStart {
            return "Today"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: todayStart), start == yesterday {
            return "Yesterday"
        }
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .weekday(.wide)
            .month(.wide)
            .day()
        return day.formatted(style)
    }

    /// The chat's title, or its project's name when it has none.
    static func rowTitle(_ chat: ControlRoomChat) -> String {
        if let title = chat.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        return chat.chat.project
    }

    /// Everyone's header: "3 chats, 1 waiting"; `nil` when no chat runs (the list says so).
    static func everyoneSummary(live: Int, waiting: Int) -> String? {
        guard live > 0 else { return nil }
        let chats = live == 1 ? "1 chat" : "\(live) chats"
        return waiting > 0 ? "\(chats), \(waiting) waiting" : chats
    }

    /// "Finished in 45s", "Finished in 12m", "Finished in 1h 5m".
    static func finished(_ duration: TimeInterval) -> String {
        "Finished in \(shortDuration(duration))"
    }

    static func shortDuration(_ duration: TimeInterval) -> String {
        let seconds = max(0, Int(duration.rounded()))
        guard seconds >= 60 else { return "\(seconds)s" }
        let minutes = seconds / 60
        guard minutes >= 60 else { return "\(minutes)m" }
        let rest = minutes % 60
        return rest == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(rest)m"
    }

    static func system(_ line: FeedSystemLine) -> String {
        switch line {
        case let .finished(duration): finished(duration)
        case .interrupted: "Interrupted"
        case .failed: "Failed"
        case .compacting: "Compacting"
        case .ended: "Ended"
        case let .limit(label): label
        }
    }

    /// The agent's words as plain text (spec §5): fences, heading marks and inline markup (bold, italics, code, links)
    /// are dropped, list marks become bullets, and code inside fences is kept as written.
    static func plain(_ markdown: String) -> String {
        var lines: [String] = []
        var inFence = false
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                continue
            }
            lines.append(inFence ? String(line) : plainLine(String(line)))
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A row's preview: the words as plain text on one line, cut to `previewLength`; headings are left out when
    /// there is more.
    static func previewLine(_ text: String) -> String {
        let lines = text.prefix(previewLength * 4).split(separator: "\n", omittingEmptySubsequences: false)
        let body = lines.filter { $0.prefixMatch(of: headingMark) == nil }
        let shown = body.contains { !$0.allSatisfy(\.isWhitespace) } ? body : lines
        let line = plain(shown.joined(separator: "\n"))
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return String(line.prefix(previewLength))
    }

    /// "## " at a line's start.
    private static var headingMark: Regex<Substring> {
        #/ {0,3}#{1,6}\s+/#
    }

    private static func plainLine(_ line: String) -> String {
        var line = line
        if let heading = line.prefixMatch(of: headingMark) {
            line.removeSubrange(heading.range)
        } else if let item = line.prefixMatch(of: #/(\s*)[-*+]\s+/#) {
            line.replaceSubrange(item.range, with: "\(item.1)• ")
        }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard let parsed = try? AttributedString(markdown: line, options: options) else { return line }
        return String(parsed.characters)
    }
}

nonisolated extension FeedStepKind {
    /// The SF Symbol of a step of this kind in an expanded steps line (spec §12.3).
    var symbol: String {
        switch self {
        case .command: "terminal"
        case .edit: "pencil"
        case .read: "doc.text.magnifyingglass"
        case .web: "globe"
        case .subagent: "person.2"
        case .other: "circle.dashed"
        }
    }
}

/// One part of a "needs you" message's bubble, in order (spec §12.4): the hook's summary, a command, or a question
/// whose options sit under it as capsules. It holds the waiting call's text for display only: its description and
/// mirror leave the text out.
nonisolated enum NeedsYouLine: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The hook's one-line summary, e.g. "Bash · Run npm run migrate".
    case request(String)
    /// A question as its own short paragraph, its header left out, with its options.
    case question(NeedsYouQuestion)
    /// A shell command, as written.
    case command(String)

    /// What the message shows for its request and the call it waits on: an `AskUserQuestion`'s questions without the
    /// request line (the tool's name), a command under the request line, else the request line alone.
    static func lines(request: String, call: PendingCall?) -> [NeedsYouLine] {
        let requestLine = request.isEmpty ? [] : [NeedsYouLine.request(request)]
        switch call {
        case let .questions(questions) where !questions.isEmpty:
            return questions.map { .question(NeedsYouQuestion($0)) }
        case let .command(command) where !command.allSatisfy(\.isWhitespace):
            return requestLine + [.command(command)]
        case .questions, .command, nil:
            return requestLine
        }
    }

    /// The state in the message's header line: "Needs you" while the chat waits, "Answered" once it moved on.
    static func tag(answered: Bool) -> String {
        answered ? ControlRoomText.answered : ControlRoomText.needsYou
    }

    var description: String {
        "NeedsYouLine"
    }

    var customMirror: Mirror {
        Mirror(self, children: [])
    }
}

/// A question of a "needs you" message: its text in the bubble, its options as capsules under it, and "Choose any"
/// after them when it takes several. Display only, as `NeedsYouLine`.
nonisolated struct NeedsYouQuestion: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    let text: String
    let options: [NeedsYouOption]
    /// "Choose any" when the question takes several of its options, else `nil`.
    let caption: String?

    init(_ question: AskedQuestion) {
        text = question.question
        options = question.options.enumerated().map { NeedsYouOption(number: $0.offset + 1, label: $0.element.label, detail: $0.element.detail) }
        caption = question.allowsSeveral ? ControlRoomText.chooseAny : nil
    }

    var description: String {
        "NeedsYouQuestion(\(options.count) options)"
    }

    var customMirror: Mirror {
        Mirror(self, children: [])
    }
}

/// An option as a capsule under its question, numbered from 1 as the terminal numbers them. Its description is the
/// capsule's help tag, not a line. Display only, as `NeedsYouLine`.
nonisolated struct NeedsYouOption: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    let number: Int
    let label: String
    /// The option's description, shown as the capsule's help tag and read as its hint.
    let detail: String?

    /// "1 · Postgres".
    var capsule: String {
        "\(number) · \(label)"
    }

    /// What VoiceOver reads: "Option 1, Postgres".
    var spoken: String {
        "Option \(number), \(label)"
    }

    /// The help tag: the description, `nil` when there is none.
    var help: String? {
        guard let detail, !detail.allSatisfy(\.isWhitespace) else { return nil }
        return detail
    }

    var description: String {
        "NeedsYouOption(\(number))"
    }

    var customMirror: Mirror {
        Mirror(self, children: [])
    }
}
