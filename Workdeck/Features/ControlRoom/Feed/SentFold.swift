import Foundation

/// Which rows a message sent from the field stands for (part 3 spec §4, C31). Pure: the controller gives it the prompts
/// read so far, and the feed's rows leave out what it hides. Claude Code (and Codex) records a message as the chat's
/// prompt, a "You" of its own: so a message shows once.
///
/// A message's "You" is the first of each chat it went to (a chat on its `Not sent:` line did not get it) within
/// `window` after it was sent whose prompt reads the same text, give or take the spaces and line breaks around it; a
/// prompt not read yet counts as the message's until read, so a "You" never shows and then goes again. Each "You"
/// stands for one message. In Everyone the bubble folds its chats' "You"s; in a chat's own feed the "You" replaces the
/// bubble once read, and until then the bubble stands for it.
nonisolated enum SentFold {
    /// How long after sending a chat's prompt may be the message's.
    static let window: TimeInterval = 120

    /// What the feed leaves out. Session IDs, times and message IDs only.
    struct Hidden: Equatable, Sendable {
        /// "You" rows a sent bubble stands for.
        var prompts: Set<PromptKey> = []
        /// Bubbles (by message ID) a chat's own "You" replaced.
        var sent: Set<Int> = []
        /// The "You" rows that replaced a bubble: they show in its place at once, not rising in as new rows.
        var replacing: Set<PromptKey> = []
    }

    /// `items` are the feed's: its sent bubbles, from the feed they were sent from, and its "You"s. `prompt` gives a
    /// turn's prompt once read, `nil` before; `isNotYours` the turns the user did not start, which are never a message's.
    static func hidden(
        _ items: [FeedItem], prompt: (PromptKey) -> String?, isNotYours: (PromptKey) -> Bool = { _ in false }
    ) -> Hidden {
        var messages: [SentMessage] = []
        var prompts: [String: [Date]] = [:]
        for item in items {
            switch item {
            case let .sent(message):
                messages.append(message)
            case let .you(chat, at):
                prompts[chat.sessionID, default: []].append(at)
            default:
                break
            }
        }
        var hidden = Hidden()
        guard !messages.isEmpty else { return hidden }
        var taken: Set<PromptKey> = []
        for message in messages.sorted(by: { ($0.at, $0.id) < ($1.at, $1.id) }) {
            let skipped = Set(message.result.notSent.map(\.0))
            let end = message.at.addingTimeInterval(window)
            for sessionID in message.sessionIDs where !skipped.contains(sessionID) {
                var found: PromptKey?
                for at in (prompts[sessionID] ?? []).sorted() where at >= message.at && at <= end {
                    let key = PromptKey(sessionID: sessionID, at: at)
                    guard !taken.contains(key), !isNotYours(key) else { continue }
                    if prompt(key).map({ matches(message.text, $0) }) ?? true {
                        found = key
                        break
                    }
                }
                guard let key = found else { continue }
                taken.insert(key)
                if message.feed == .chat(sessionID), prompt(key) != nil {
                    // C31: once read, the chat's own "You" shows in the bubble's place.
                    hidden.sent.insert(message.id)
                    hidden.replacing.insert(key)
                } else {
                    hidden.prompts.insert(key)
                }
            }
        }
        return hidden
    }

    /// The same text: exact once the spaces and line breaks around each are left out.
    static func matches(_ sent: String, _ prompt: String) -> Bool {
        sent.trimmingCharacters(in: .whitespacesAndNewlines) == prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
