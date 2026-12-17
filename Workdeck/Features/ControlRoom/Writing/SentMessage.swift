import Foundation

/// Who a sent message was addressed to (part 3 spec §4): `@all` with how many chats that was when it was sent, the
/// chats picked in Everyone (in the order of their chips), or the chat whose feed it was sent from.
nonisolated enum SentAddress: Equatable, Sendable {
    case all(count: Int)
    case chats([String])
    case chat
}

/// A message sent from the composer (part 3 spec §4), kept in memory while the window is open and dropped when it
/// closes: the feed draws it as a `you → …` bubble with its `Not sent:` line. `result` fills in as each chat is done, in
/// the order sent; `isDone` once every chat was. The text is display-only: the description and the mirror leave it
/// out.
nonisolated struct SentMessage: Identifiable, Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    let id: Int
    let text: String
    let to: SentAddress
    /// The feed it was sent from: the bubble shows there.
    let feed: ComposerFeed
    /// The chats it went out to, in the order they were written to.
    let sessionIDs: [String]
    let at: Date
    var result = SendResult()
    var isDone = false

    var description: String {
        "SentMessage(\(id), \(sessionIDs.count) chats, sent \(result.sent.count), not sent \(result.notSent.count)\(isDone ? ", done" : ""))"
    }

    var customMirror: Mirror {
        Mirror(self, children: [
            "id": id, "to": to, "feed": feed, "sessionIDs": sessionIDs, "at": at, "result": result, "isDone": isDone,
        ], displayStyle: .struct)
    }
}
