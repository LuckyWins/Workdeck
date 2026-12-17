import Foundation

/// Which rows a message sent from the field stands for (part 3 spec §4, C31). Pure: the controller gives it the prompts
/// read so far, and the feed's rows leave out what it hides. Claude Code (and Codex) records a message as the chat's
/// prompt, a "You" of its own: so a message shows once.
///
/// Each chat a message went to (one on its `Not sent:` line did not get it) has one "You" of it at most: a "You" of that
/// chat within `window` after the message, not a turn the user did not start. Prompts that read the message's text
/// (`matches`) are taken first, in time order, each by the newest such message sent before it, so an older message
/// whose prompt was lost never takes a newer one's. Then a prompt not read yet may stand for a message still without
/// its "You" in that chat, while the reader awaits it and for `unreadGrace` after its own time: so a "You" does not show
/// bare and then go again a moment later, nor stay hidden when its prompt is never found.
///
/// In Everyone a bubble folds its chats' "You"s. In a chat's own feed the chat's "You" replaces the bubble once read
/// with the same text; until then the bubble stands for it.
nonisolated enum SentFold {
    /// How long after sending a chat's prompt may be the message's.
    static let window: TimeInterval = 120
    /// How long after its own time a prompt not read yet may still stand for a message.
    static let unreadGrace: TimeInterval = 60

    /// What the feed leaves out. Session IDs, times and message IDs only.
    struct Hidden: Equatable, Sendable {
        /// "You" rows a sent bubble stands for.
        var prompts: Set<PromptKey> = []
        /// Bubbles (by message ID) a chat's own "You" replaced.
        var sent: Set<Int> = []
        /// The "You" rows that replaced a bubble: they show in its place at once, not rising in as new rows.
        var replacing: Set<PromptKey> = []
        /// When the first prompt not read yet that a bubble stands for now stops doing so: the feed looks again then.
        var relooksAt: Date?
    }

    /// A message's place for one chat's "You".
    private struct Slot: Hashable {
        let message: Int
        let sessionID: String
    }

    /// `items` are the feed's: its sent bubbles, from the feed they were sent from, and its "You"s. `prompt` gives a
    /// turn's prompt once read, `nil` before; `isNotYours` the turns the user did not start; `isAwaited` whether a prompt
    /// not read yet may still be read. Costs a pass over `items` when they hold no bubble.
    static func hidden(
        _ items: [FeedItem], now: Date, prompt: (PromptKey) -> String?, isNotYours: (PromptKey) -> Bool = { _ in false },
        isAwaited: (PromptKey) -> Bool = { _ in true }
    ) -> Hidden {
        let messages = items.compactMap { item -> SentMessage? in
            if case let .sent(message) = item { message } else { nil }
        }
        guard let earliest = messages.map(\.at).min() else { return Hidden() }
        var reached: [Int: Set<String>] = [:]
        for message in messages {
            let skipped = Set(message.result.notSent.map(\.0))
            reached[message.id] = Set(message.sessionIDs).subtracting(skipped)
        }
        let chats = reached.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        let keys = items.compactMap { item -> PromptKey? in
            guard case let .you(chat, at) = item, at >= earliest, chats.contains(chat.sessionID) else { return nil }
            return PromptKey(sessionID: chat.sessionID, at: at)
        }.sorted { ($0.at, $0.sessionID) < ($1.at, $1.sessionID) }

        var taken: Set<Slot> = []
        /// The newest message sent at or before `key` to its chat, within `window`, whose slot is free, that `fits`.
        func owner(of key: PromptKey, fits: (SentMessage) -> Bool) -> SentMessage? {
            messages.filter { message in
                message.at <= key.at && key.at <= message.at.addingTimeInterval(window)
                    && reached[message.id]?.contains(key.sessionID) == true
                    && !taken.contains(Slot(message: message.id, sessionID: key.sessionID)) && fits(message)
            }.max { ($0.at, $0.id) < ($1.at, $1.id) }
        }

        var hidden = Hidden()
        var unread: [PromptKey] = []
        for key in keys where !isNotYours(key) {
            guard let text = prompt(key) else {
                unread.append(key)
                continue
            }
            guard let message = owner(of: key, fits: { matches($0.text, text) }) else { continue }
            taken.insert(Slot(message: message.id, sessionID: key.sessionID))
            if message.feed == .chat(key.sessionID) {
                // C31: the chat's own "You" shows in the bubble's place.
                hidden.sent.insert(message.id)
                hidden.replacing.insert(key)
            } else {
                hidden.prompts.insert(key)
            }
        }
        for key in unread where now.timeIntervalSince(key.at) < unreadGrace && isAwaited(key) {
            guard let message = owner(of: key, fits: { _ in true }) else { continue }
            taken.insert(Slot(message: message.id, sessionID: key.sessionID))
            hidden.prompts.insert(key)
            let lapses = key.at.addingTimeInterval(unreadGrace)
            hidden.relooksAt = min(hidden.relooksAt ?? lapses, lapses)
        }
        return hidden
    }

    /// The same text: exact once the spaces and line breaks around each are left out.
    static func matches(_ sent: String, _ prompt: String) -> Bool {
        sent.trimmingCharacters(in: .whitespacesAndNewlines) == prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
