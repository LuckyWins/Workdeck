import Foundation

/// The color of a tag or of an event row's symbol (control room spec §12.7); the views give each the system's color.
nonisolated enum ControlRoomTint: Hashable, Sendable {
    case secondary, green, orange, red, blue, cyan
    /// Another Mac's.
    case otherMac
}

/// A message's state in its header line (spec §12.7): the turn's words `finished in 50m` in green, a request
/// `needs you` in orange until the chat moves on, then `answered` in gray.
nonisolated enum ControlRoomTag: Hashable, Sendable {
    case finished(TimeInterval)
    case needsYou
    case answered

    /// A "needs you" message's tag: whether the chat moved on.
    static func needs(answered: Bool) -> ControlRoomTag {
        answered ? .answered : .needsYou
    }

    var text: String {
        switch self {
        case let .finished(duration): "finished in \(ControlRoomText.shortDuration(duration))"
        case .needsYou: "needs you"
        case .answered: "answered"
        }
    }

    var tint: ControlRoomTint {
        switch self {
        case .finished: .green
        case .needsYou: .orange
        case .answered: .secondary
        }
    }
}

/// Where a message comes from, as Everyone names it: the project, then the chat's own title when it has one. Titles
/// are display-only: the description and the mirror leave the place out.
nonisolated struct ControlRoomPlace: Hashable, Sendable, CustomStringConvertible, CustomReflectable {
    let project: String
    /// `nil` when the chat has no title of its own: none, a blank one, or the project's name.
    let title: String?

    init(project: String, title: String?) {
        self.project = project
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = trimmed.flatMap { $0.isEmpty || $0 == project ? nil : $0 }
    }

    /// "Workdeck › Review screen polish", or "Workdeck".
    var text: String {
        title.map { "\(project) › \($0)" } ?? project
    }

    /// What VoiceOver reads: "Review screen polish in Workdeck", or "Workdeck".
    var spoken: String {
        title.map { "\($0) in \(project)" } ?? project
    }

    var description: String {
        "ControlRoomPlace"
    }

    var customMirror: Mirror {
        Mirror(self, children: [])
    }
}

/// The line above an agent's message (spec §12.7): `project › title · tag · time` in Everyone, `tag · time` in the
/// chat's own feed. Display-only, as `ControlRoomPlace`.
nonisolated struct ControlRoomMessageLine: Hashable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The chat the message comes from, in Everyone; `nil` in the chat's own feed.
    let place: ControlRoomPlace?
    let tag: ControlRoomTag?
    /// "15:39" (`ControlRoomText.clock`).
    let time: String

    var text: String {
        [place?.text, tag?.text, time].compactMap(\.self).joined(separator: " · ")
    }

    /// What VoiceOver reads: "Review screen polish in Workdeck, finished in 50m, 15:39".
    var spoken: String {
        [place?.spoken, tag?.text, time].compactMap(\.self).joined(separator: ", ")
    }

    var description: String {
        "ControlRoomMessageLine"
    }

    var customMirror: Mirror {
        Mirror(self, children: [])
    }
}

/// The caption above a "You" bubble (spec §12.7): `you → project › title · time` in Everyone, `you · time` in the chat's
/// own feed. Display-only, as `ControlRoomPlace`.
nonisolated struct ControlRoomYouCaption: Hashable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The chat the prompt went to, in Everyone; `nil` in the chat's own feed.
    let place: ControlRoomPlace?
    let time: String

    var text: String {
        place.map { "you → \($0.text) · \(time)" } ?? "you · \(time)"
    }

    /// What VoiceOver reads: "You to Review screen polish in Workdeck, 15:30".
    var spoken: String {
        place.map { "You to \($0.spoken), \(time)" } ?? "You, \(time)"
    }

    var description: String {
        "ControlRoomYouCaption"
    }

    var customMirror: Mirror {
        Mirror(self, children: [])
    }
}

/// Lines added and removed: `+A`, drawn green, and `−R`, drawn red, each gray when zero.
nonisolated struct ControlRoomCounts: Hashable, Sendable {
    let added: Int
    let removed: Int

    var addedText: String {
        "+\(added)"
    }

    var removedText: String {
        "\u{2212}\(removed)"
    }

    var text: String {
        "\(addedText) \(removedText)"
    }

    /// One step's counts; `nil` when it has none.
    static func of(_ step: FeedStep) -> ControlRoomCounts? {
        guard step.added != nil || step.removed != nil else { return nil }
        return ControlRoomCounts(added: step.added ?? 0, removed: step.removed ?? 0)
    }

    /// The steps' counts together; `nil` when none has any.
    static func total(_ steps: [FeedStep]) -> ControlRoomCounts? {
        let counted = steps.compactMap(of)
        guard !counted.isEmpty else { return nil }
        return ControlRoomCounts(added: counted.reduce(0) { $0 + $1.added }, removed: counted.reduce(0) { $0 + $1.removed })
    }
}

/// One event row (spec §12.7, the one-chat panel of the design's 1F): a monospaced time, a symbol in its color, the
/// text, and lines added and removed after it. A turn's steps are one row that expands into a row per step; compacting,
/// interrupted, failed, ended and the limit alerts are rows of the same shape. In Everyone a row names its chat first,
/// whose title is display-only: the description and the mirror leave the row's text out.
nonisolated struct ControlRoomEventRow: Hashable, Sendable, CustomStringConvertible, CustomReflectable {
    /// "19:30" (`ControlRoomText.clock`).
    let time: String
    /// An SF Symbol.
    let symbol: String
    let tint: ControlRoomTint
    /// The chat, in Everyone; `nil` in the chat's own feed and for a limit.
    let place: ControlRoomPlace?
    /// The text before a steps group's count: its latest step; the whole text of any other row.
    let lead: String
    /// A steps group's number of steps, shown after the lead so it can roll as steps come (spec §12.8).
    let stepCount: Int?
    let counts: ControlRoomCounts?

    /// "Edit a.swift · 3 steps", "Interrupted".
    var text: String {
        stepCount.map { "\(lead) · \(ControlRoomText.steps($0))" } ?? lead
    }

    /// The row as read: "Workdeck › Review screen polish · Interrupted", "Edit a.swift · 3 steps · +12 −3".
    var line: String {
        [place?.text, text, counts?.text].compactMap(\.self).joined(separator: " · ")
    }

    /// A turn's steps as one row: `<latest step> · N steps`, then their counts, at the latest step's time with its
    /// kind's symbol. A single step is its own row.
    static func group(_ steps: [FeedStep], calendar: Calendar) -> ControlRoomEventRow {
        guard steps.count > 1, let latest = steps.last else {
            return steps.first.map { step($0, calendar: calendar) }
                ?? ControlRoomEventRow(time: "", symbol: FeedStepKind.other.symbol, tint: .secondary, place: nil, lead: "", stepCount: nil, counts: nil)
        }
        return ControlRoomEventRow(
            time: ControlRoomText.clock(latest.at, calendar: calendar),
            symbol: latest.kind.symbol,
            tint: latest.kind.tint,
            place: nil,
            lead: latest.summary,
            stepCount: steps.count,
            counts: ControlRoomCounts.total(steps)
        )
    }

    /// A turn's only step, a row of its own: its time and kind's symbol, its summary with the files the summary does
    /// not name, and its counts.
    static func step(_ step: FeedStep, calendar: Calendar) -> ControlRoomEventRow {
        ControlRoomEventRow(
            time: ControlRoomText.clock(step.at, calendar: calendar),
            symbol: step.kind.symbol,
            tint: step.kind.tint,
            place: nil,
            lead: ControlRoomText.stepFiles(step).map { "\(step.summary) · \($0)" } ?? step.summary,
            stepCount: nil,
            counts: ControlRoomCounts.of(step)
        )
    }

    /// A step listed under its group: its kind's symbol and its summary with the files the summary does not name; no
    /// time and no counts, which the group's row carries (the user, 2026-12-16).
    static func listed(_ step: FeedStep) -> ControlRoomEventRow {
        ControlRoomEventRow(
            time: "",
            symbol: step.kind.symbol,
            tint: step.kind.tint,
            place: nil,
            lead: ControlRoomText.stepFiles(step).map { "\(step.summary) · \($0)" } ?? step.summary,
            stepCount: nil,
            counts: nil
        )
    }

    /// A system line as a row: finished (a chat's turn whose words were not read), compacting, interrupted, failed,
    /// ended, or a limit; `place` names the chat in Everyone.
    static func system(_ line: FeedSystemLine, at time: Date, place: ControlRoomPlace?, calendar: Calendar) -> ControlRoomEventRow {
        ControlRoomEventRow(
            time: ControlRoomText.clock(time, calendar: calendar),
            symbol: line.symbol,
            tint: line.tint,
            place: place,
            lead: ControlRoomText.system(line),
            stepCount: nil,
            counts: nil
        )
    }

    var description: String {
        "ControlRoomEventRow(\(symbol))"
    }

    var customMirror: Mirror {
        Mirror(self, children: [])
    }
}

/// What the feed's bottom shows while chats work (spec §12.8): Everyone a line naming them, a chat's own feed the dots
/// on the agent's side while it works; nothing under "Needs you", which lists the requests alone.
nonisolated enum ControlRoomWorking: Equatable, Sendable {
    case line(ControlRoomWorkingLine)
    case dots

    /// What the feed shows under `filter` with the live chats `live` (in the list's order).
    static func shown(filter: FeedFilter, live: [ControlRoomChat]) -> ControlRoomWorking? {
        guard !filter.needsYouOnly else { return nil }
        if let id = filter.chat {
            return live.contains { $0.id == id && $0.state.isWorking } ? .dots : nil
        }
        return ControlRoomWorkingLine(live.filter(\.state.isWorking)).map(ControlRoomWorking.line)
    }
}

/// The working line in Everyone (spec §12.8, part 2b §8): `Review screen is working` (the project when a chat has no
/// title), `A and B are working`, `A, B and 2 more are working`, the chats in the list's order. Titles are
/// display-only: the description and the mirror leave the names out.
nonisolated struct ControlRoomWorkingLine: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The first two chats at work.
    let named: [ControlRoomPlace]
    /// How many more work.
    let more: Int

    /// `nil` when no chat works.
    init?(_ working: [ControlRoomChat]) {
        guard !working.isEmpty else { return nil }
        named = working.prefix(2).map { ControlRoomPlace(project: $0.chat.project, title: $0.title) }
        more = working.count - named.count
    }

    var text: String {
        Self.sentence(named.map { $0.title ?? $0.project }, more: more)
    }

    /// What VoiceOver reads: "Review screen in Workdeck is working".
    var spoken: String {
        Self.sentence(named.map(\.spoken), more: more)
    }

    private static func sentence(_ names: [String], more: Int) -> String {
        switch (names.count, more) {
        case (1, _): "\(names[0]) is working"
        case (_, 0): "\(names.joined(separator: " and ")) are working"
        default: "\(names.joined(separator: ", ")) and \(more) more are working"
        }
    }

    var description: String {
        "ControlRoomWorkingLine(\(named.count + more))"
    }

    var customMirror: Mirror {
        Mirror(self, children: [])
    }
}

nonisolated extension FeedStepKind {
    /// The SF Symbol of a step of this kind (spec §12.3).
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

    /// Edits in blue, as the design draws them; the rest gray.
    var tint: ControlRoomTint {
        self == .edit ? .blue : .secondary
    }
}

nonisolated extension FeedSystemLine {
    var symbol: String {
        switch self {
        case .finished: "checkmark.circle"
        case .interrupted: "stop.circle"
        case .failed: "exclamationmark.triangle"
        case .compacting: "arrow.down.right.and.arrow.up.left"
        case .ended: "xmark.circle"
        case .limit, .reached: "gauge.with.dots.needle.67percent"
        }
    }

    /// Compacting in the notch's color for it.
    var tint: ControlRoomTint {
        switch self {
        case .finished: .green
        case .failed: .red
        case .limit, .reached: .orange
        case .compacting: .cyan
        case .interrupted, .ended: .secondary
        }
    }
}

/// The caption above a sent message's bubble (part 3 spec §4, 0K): `you → @all · 4 chats · 20:14`, or the chats picked
/// by name, `you → Review screen polish, new chat · 20:14`, in Everyone; `you · 20:14` in the chat's own feed, as the
/// chat's own "You" there. Display-only, as `ControlRoomPlace`.
nonisolated struct ControlRoomSentCaption: Hashable, Sendable, CustomStringConvertible, CustomReflectable {
    /// Whom it went to, in Everyone; `nil` in the chat's own feed.
    let to: String?
    /// The same for VoiceOver: "all 4 chats".
    let spokenTo: String?
    let time: String

    /// `name`: a chat's name by session ID (`ControlRoomText.chatName`).
    init(to address: SentAddress, time: String, name: (String) -> String) {
        switch address {
        case let .all(count):
            to = ControlRoomText.sentToAll(count)
            spokenTo = ControlRoomText.sentToAllSpoken(count)
        case let .chats(ids):
            let names = ids.map(name).joined(separator: ", ")
            to = names
            spokenTo = names
        case .chat:
            to = nil
            spokenTo = nil
        }
        self.time = time
    }

    var text: String {
        to.map { "you → \($0) · \(time)" } ?? "you · \(time)"
    }

    /// What VoiceOver reads: "You to all 4 chats, 20:14".
    var spoken: String {
        spokenTo.map { "You to \($0), \(time)" } ?? "You, \(time)"
    }

    var description: String {
        "ControlRoomSentCaption"
    }

    var customMirror: Mirror {
        Mirror(self, children: [])
    }
}

/// A chat as a sent message's `Not sent:` line names it: its project, when the chat is still listed, and its name.
/// Display-only, as `ControlRoomPlace`.
nonisolated struct ControlRoomSentChat: Hashable, Sendable, CustomStringConvertible, CustomReflectable {
    let project: String?
    /// Its title on one line, or `new chat`.
    let name: String

    var description: String {
        "ControlRoomSentChat"
    }

    var customMirror: Mirror {
        Mirror(self, children: [])
    }
}

nonisolated extension ControlRoomSentChat {
    /// The chat of a list row; `nil`: one no longer listed, named `new chat`.
    init(_ row: ControlRoomChat?) {
        project = row?.chat.project
        name = ControlRoomText.chatName(row?.title)
    }
}

/// The line under a sent bubble (part 3 spec §4, 0K): the chats that did not get the message and why, in the order they
/// were done, `Not sent: api-server › Add last_seen — waiting for you · docs-site › new chat — not in Workdeck's tmux`.
/// It fills in as each chat is done. Display-only, as `ControlRoomPlace`.
nonisolated struct ControlRoomNotSentLine: Hashable, Sendable, CustomStringConvertible, CustomReflectable {
    struct Entry: Hashable, Sendable {
        let chat: ControlRoomSentChat
        let reason: NotSentReason

        /// "api-server › Add last_seen"; the name alone without a project.
        var name: String {
            chat.project.map { "\($0) › \(chat.name)" } ?? chat.name
        }

        /// "api-server › Add last_seen — waiting for you".
        var text: String {
            "\(name) — \(ControlRoomText.notSentReason(reason))"
        }
    }

    let entries: [Entry]

    /// `nil` while no chat done so far was skipped. `chat`: how each session ID is named.
    init?(_ result: SendResult, chat: (String) -> ControlRoomSentChat) {
        guard !result.notSent.isEmpty else { return nil }
        entries = result.notSent.map { Entry(chat: chat($0.0), reason: $0.1) }
    }

    var text: String {
        "\(ControlRoomText.notSent) " + entries.map(\.text).joined(separator: " · ")
    }

    var description: String {
        "ControlRoomNotSentLine(\(entries.count) skipped)"
    }

    var customMirror: Mirror {
        Mirror(self, children: [])
    }
}
