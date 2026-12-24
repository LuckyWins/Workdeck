import Foundation

/// Which feed the composer writes from (part 3 spec §3): Everyone, or one chat's.
nonisolated enum ComposerFeed: Hashable, Sendable {
    case everyone
    case chat(String)

    init(_ filter: FeedFilter) {
        self = filter.chat.map(ComposerFeed.chat) ?? .everyone
    }
}

/// An address in Everyone's field: a chip, never text.
nonisolated enum ComposerAddress: Hashable, Sendable {
    case all
    case chat(String)
}

/// A live chat as the composer sees it. `name` is display-only: the description and the mirror leave it out.
nonisolated struct ComposerChat: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    let sessionID: String
    let project: String
    /// Its title on one line, or `new chat`.
    let name: String
    let status: SessionStatus
    /// One of Workdeck's tmux sessions shows it now.
    let isInTmux: Bool
    let lastActivity: Date
    /// Set while its plan limit has it stopped.
    var stop: ControlRoomChatState.Stop?

    var description: String { "ComposerChat(\(sessionID))" }

    var customMirror: Mirror {
        Mirror(self, children: ["sessionID": sessionID, "status": status, "isInTmux": isInTmux, "stop": stop as Any], displayStyle: .struct)
    }
}

/// One line of the `@` picker. `name` is display-only.
nonisolated struct ComposerPickerEntry: Identifiable, Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// Why a line is dimmed and cannot be picked.
    enum Dimmed: Equatable, Sendable {
        /// The chat waits for you: typing would land in its menu.
        case waiting
        case notInTmux
        /// `@all` while no chat runs in Workdeck's tmux.
        case nobody
    }

    let address: ComposerAddress
    let name: String
    /// The chat's project; `nil` for `@all`.
    let project: String?
    let note: String
    let dimmed: Dimmed?

    var id: ComposerAddress { address }
    var isPickable: Bool { dimmed == nil }

    var description: String { "ComposerPickerEntry(\(address))" }

    var customMirror: Mirror {
        Mirror(self, children: ["address": address, "dimmed": dimmed as Any], displayStyle: .struct)
    }
}

/// An added Mac under this Mac's lines of the `@` picker (other Macs clarity spec §5). It is no `ComposerPickerEntry`, and its
/// chats have no `ComposerAddress`: nothing typed or picked can address them. The names are display-only.
nonisolated struct ComposerOtherMac: Identifiable, Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    let id: MacID
    /// The short one, and the computer's own.
    let name: String
    let fullName: String
    var icon = MacIcon.display
    /// None while it is not connected.
    var chats: [ComposerOtherChat]

    var description: String { "ComposerOtherMac(\(chats.count) chats)" }
    var customMirror: Mirror { Mirror(self, children: ["chats": chats], displayStyle: .struct) }
}

/// A chat of another Mac, written to in its terminal only.
nonisolated struct ComposerOtherChat: Identifiable, Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// Its `MacChatID`.
    let id: String
    let project: String
    /// Its title on one line, or `new chat`.
    let name: String
    /// A pane can show it.
    let canOpen: Bool

    var description: String { "ComposerOtherChat(\(id))" }
    var customMirror: Mirror { Mirror(self, children: ["id": id, "canOpen": canOpen], displayStyle: .struct) }
}

/// The `@` picker as it shows: its lines, the one Return picks, and under them the chats of other Macs, which it passes over.
nonisolated struct ComposerPicker: Equatable, Sendable {
    let entries: [ComposerPickerEntry]
    let highlighted: ComposerAddress?
    var others: [ComposerOtherMac] = []
}

/// The field as it is drawn: whether it takes typing, its placeholder, whether `↑` sends and why not.
nonisolated struct ComposerField: Equatable, Sendable {
    let isEnabled: Bool
    let placeholder: String
    let canSend: Bool
    let help: String?
}

/// What Enter does with the field as it is. The text is display-only: the description and the mirror leave it out.
nonisolated enum ComposerSubmission: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// A message to these chats, in this order.
    case send(String, to: [String], address: SentAddress)
    /// The words after `3 · No`, typed into that chat's empty prompt box.
    case instead(String, sessionID: String)

    var description: String {
        switch self {
        case let .send(_, to, _): "ComposerSubmission.send(\(to.count) chats)"
        case let .instead(_, sessionID): "ComposerSubmission.instead(\(sessionID))"
        }
    }

    var customMirror: Mirror {
        Mirror(self, children: [])
    }
}

/// The composer at the foot of the chat panel (part 3 spec §3), pure: a draft per feed (Everyone and each chat), the
/// addresses in Everyone, the `@` picker, the field's state per feed and chat, what Enter sends, and the "instead" state
/// after `3 · No`. The controller holds it while the window is open and drops it when it closes. Drafts are never
/// stored, logged or described: the description and the mirror carry counts only.
///
/// Carets are UTF-16 offsets into the feed's text, as the field's text view counts them. In Everyone an `@` that begins
/// a word before the caret opens the picker; in a chat's feed `@` is the agent's own (Claude Code's file mentions).
nonisolated struct ComposerModel: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// A feed's text and, in Everyone, its chips in the order picked.
    private struct Draft: Equatable, Sendable {
        var text = ""
        var addresses: [ComposerAddress] = []

        var isEmpty: Bool { text.isEmpty && addresses.isEmpty }
    }

    /// The words after `3 · No` for one chat (C27), typed in the feed it began in; the feed's draft waits aside.
    private struct Instead: Equatable, Sendable {
        let sessionID: String
        let feed: ComposerFeed
        var text = ""
    }

    /// The `@word` the caret is in: where its `@` is, where the word ends, and what is typed after the `@` up to the
    /// caret.
    private struct Mention: Equatable {
        let start: Int
        let end: Int
        let query: String
    }

    /// The line ↑↓ moved to, for the mention it was moved in.
    private struct Pick: Equatable, Sendable {
        let start: Int
        let query: String
        let address: ComposerAddress
    }

    private var drafts: [ComposerFeed: Draft] = [:]
    private var instead: Instead?
    private var pick: Pick?
    /// The `@` in Everyone whose picker Esc closed: it stays closed for that mention.
    private var dismissed: Int?
    /// Turned when the field is to take the keyboard.
    private(set) var focusTurn = 0

    init() {}

    // MARK: Reading

    /// The text the field shows in `feed`: the "instead" words while that state is on there.
    func text(in feed: ComposerFeed) -> String {
        if let instead, instead.feed == feed { return instead.text }
        return drafts[feed]?.text ?? ""
    }

    /// The chips: Everyone's only, none while the "instead" state puts them aside.
    func addresses(in feed: ComposerFeed) -> [ComposerAddress] {
        guard feed == .everyone, !isInstead(in: feed) else { return [] }
        return drafts[feed]?.addresses ?? []
    }

    func isInstead(in feed: ComposerFeed) -> Bool {
        instead?.feed == feed
    }

    /// The chat the "instead" words go to, while that state is on.
    var insteadChat: String? {
        instead?.sessionID
    }

    // MARK: Editing

    /// The field's text after the user changed it, with the caret where it is now; the caret to show. An `@all` the
    /// user follows with a space at the start of Everyone's text (nothing but spaces before it; chips are not text)
    /// becomes its chip (unless Esc closed the picker on it), so writing it out addresses as picking does: the caret then
    /// moves to where the `@` was. Later in the text it stays text ("ping @all reviewers" to one chat is no message to
    /// every chat); the picker still makes it a chip there.
    @discardableResult
    mutating func edit(_ text: String, caret: Int, in feed: ComposerFeed) -> Int {
        if var instead, instead.feed == feed {
            instead.text = text
            self.instead = instead
            return caret
        }
        var draft = drafts[feed] ?? Draft()
        draft.text = text
        var caret = caret
        if feed == .everyone {
            if let dismissed, !Self.hasAt(text, at: dismissed) {
                self.dismissed = nil
            }
            if let start = Self.allBeforeSpace(text, caret: caret), start != dismissed {
                draft.text = (text as NSString).replacingCharacters(in: NSRange(start..<caret), with: "")
                if !draft.addresses.contains(.all) {
                    draft.addresses.append(.all)
                }
                caret = start
                pick = nil
            }
        }
        store(draft, in: feed)
        return caret
    }

    /// The `@` picker for the mention at `caret`; `nil` when it is closed: outside Everyone, while the "instead" state is
    /// on, with no mention at the caret, after Esc on it, or when nothing matches (an `@file` for the agent types
    /// through). `@all` comes first, then the live chats newest first, those whose name or project holds what is typed;
    /// what is picked already is left out. A chat waiting for you and one outside Workdeck's tmux show dimmed and
    /// cannot be picked, nor `@all` while no chat runs there. Return picks `@all` when what is typed begins it, else the
    /// first chat that can be picked, unless ↑↓ moved. Under them stand the chats of `others`, the added Macs, that match by
    /// name, project or the beginning of a word of their Mac's names; with an added Mac `@all`'s note says it is this Mac's chats.
    func picker(in feed: ComposerFeed, caret: Int, chats: [ComposerChat], others: [ComposerOtherMac] = []) -> ComposerPicker? {
        guard feed == .everyone, !isInstead(in: feed), let mention = Self.mention(in: text(in: feed), caret: caret),
              mention.start != dismissed else { return nil }
        let addressed = Set(addresses(in: feed))
        let query = mention.query
        let showsAll = !addressed.contains(.all)
        let allMatches = query.isEmpty || "all".hasPrefix(query.lowercased())
        let matching = Self.newestFirst(chats).filter { chat in
            !addressed.contains(.chat(chat.sessionID))
                && (query.isEmpty || chat.name.localizedCaseInsensitiveContains(query) || chat.project.localizedCaseInsensitiveContains(query))
        }
        let there = others.compactMap { Self.matching($0, query) }
        guard (showsAll && allMatches) || !matching.isEmpty || !there.isEmpty else { return nil }
        let entries = (showsAll ? [Self.allEntry(chats, isOneOfMacs: !others.isEmpty)] : []) + matching.map(Self.entry)
        let pickable = entries.filter(\.isPickable).map(\.address)
        let highlighted: ComposerAddress?
        if let pick, pick.start == mention.start, pick.query == query, pickable.contains(pick.address) {
            highlighted = pick.address
        } else if allMatches, pickable.contains(.all) {
            highlighted = .all
        } else {
            highlighted = matching.lazy.map { ComposerAddress.chat($0.sessionID) }.first(where: pickable.contains)
        }
        return ComposerPicker(entries: entries, highlighted: highlighted, others: there)
    }

    /// `mac` with the chats that match, all of them when a word of its own names begins with `query`; `nil` without any.
    private static func matching(_ mac: ComposerOtherMac, _ query: String) -> ComposerOtherMac? {
        func matches(_ words: String...) -> Bool {
            query.isEmpty || words.contains { $0.localizedCaseInsensitiveContains(query) }
        }
        var mac = mac
        if !beginsWord(of: mac.name, query), !beginsWord(of: mac.fullName, query) {
            mac.chats.removeAll { !matches($0.name, $0.project) }
        }
        return mac.chats.isEmpty ? nil : mac
    }

    /// A word begins after anything but a letter or a digit: "riv" and "sam.riv" begin one of "sam.rivers", "ivers" none.
    private static func beginsWord(of name: String, _ query: String) -> Bool {
        name.indices.contains { index in
            let isStart = index == name.startIndex || !(name[name.index(before: index)].isLetter || name[name.index(before: index)].isNumber)
            return isStart && name[index...].range(of: query, options: [.caseInsensitive, .anchored], locale: .current) != nil
        }
    }

    /// ↑ (`-1`) or ↓ (`1`) in the open picker: over the lines that can be picked, stopping at the ends.
    mutating func movePick(by offset: Int, in feed: ComposerFeed, caret: Int, chats: [ComposerChat], others: [ComposerOtherMac] = []) {
        guard let picker = picker(in: feed, caret: caret, chats: chats, others: others),
              let mention = Self.mention(in: text(in: feed), caret: caret) else { return }
        let pickable = picker.entries.filter(\.isPickable).map(\.address)
        guard !pickable.isEmpty else { return }
        let next: Int
        if let current = picker.highlighted.flatMap(pickable.firstIndex(of:)) {
            next = min(max(current + offset, 0), pickable.count - 1)
        } else {
            next = offset > 0 ? 0 : pickable.count - 1
        }
        pick = Pick(start: mention.start, query: mention.query, address: pickable[next])
    }

    /// Makes `address` a chip and takes the mention at `caret` (and a space after it) out of the text; the caret, now
    /// where the `@` was. `nil`, changing nothing, when the picker does not offer it as a line that can be picked.
    mutating func pick(
        _ address: ComposerAddress, in feed: ComposerFeed, caret: Int, chats: [ComposerChat], others: [ComposerOtherMac] = []
    ) -> Int? {
        guard let picker = picker(in: feed, caret: caret, chats: chats, others: others),
              picker.entries.contains(where: { $0.address == address && $0.isPickable }),
              var draft = drafts[feed], let mention = Self.mention(in: draft.text, caret: caret) else { return nil }
        let text = draft.text as NSString
        var end = mention.end
        if end < text.length, text.character(at: end) == Self.space {
            end += 1
        }
        draft.text = text.replacingCharacters(in: NSRange(mention.start..<end), with: "")
        draft.addresses.append(address)
        store(draft, in: feed)
        pick = nil
        return mention.start
    }

    /// Esc in the open picker: it closes for the mention at `caret`, which stays text.
    mutating func closePicker(in feed: ComposerFeed, caret: Int) {
        guard feed == .everyone, let mention = Self.mention(in: text(in: feed), caret: caret) else { return }
        dismissed = mention.start
        pick = nil
    }

    /// ⌫ at the start of the field: the last chip goes. Whether there was one.
    @discardableResult
    mutating func removeLastAddress(in feed: ComposerFeed) -> Bool {
        guard !addresses(in: feed).isEmpty, var draft = drafts[feed] else { return false }
        draft.addresses.removeLast()
        store(draft, in: feed)
        return true
    }

    /// A chip's own button.
    mutating func remove(_ address: ComposerAddress, in feed: ComposerFeed) {
        guard addresses(in: feed).contains(address), var draft = drafts[feed] else { return }
        draft.addresses.removeAll { $0 == address }
        store(draft, in: feed)
    }

    // MARK: The field

    /// The field in `feed` as the chats stand. A chat's feed takes typing while the chat is live, in Workdeck's tmux and
    /// does not wait for you (else its placeholder says which; outside tmux before waiting, as 0K draws it); Everyone
    /// always, and sends once it has an address. The "instead" state takes typing although its chat reads as waiting.
    /// `↑` sends text that is more than spaces; a command (`/` or `!` first) goes to one chat only.
    ///
    /// `answeredNo`: chats whose waiting permission was answered `No` from Control Room. Claude Code sends no hook on
    /// No, so such a chat still reads as waiting; its own feed's field takes what to do instead, as right after `No`,
    /// whichever feed that was answered from (the "instead" state ends when the feed changes).
    func field(in feed: ComposerFeed, chats: [ComposerChat], answeredNo: Set<String> = []) -> ComposerField {
        let hasText = !Self.trimmed(text(in: feed)).isEmpty
        if let instead, instead.feed == feed {
            if let off = Self.offReason(chats.first { $0.sessionID == instead.sessionID }, waitingIsOff: false) {
                return ComposerField(isEnabled: false, placeholder: off, canSend: false, help: nil)
            }
            return ComposerField(isEnabled: true, placeholder: ControlRoomText.composerInstead, canSend: hasText, help: nil)
        }
        switch feed {
        case let .chat(id):
            if Self.waitsAfterNo(id, chats: chats, answeredNo: answeredNo) {
                if let off = Self.offReason(chats.first { $0.sessionID == id }, waitingIsOff: false) {
                    return ComposerField(isEnabled: false, placeholder: off, canSend: false, help: nil)
                }
                return ComposerField(isEnabled: true, placeholder: ControlRoomText.composerInstead, canSend: hasText, help: nil)
            }
            if let off = Self.offReason(chats.first { $0.sessionID == id }, waitingIsOff: true) {
                return ComposerField(isEnabled: false, placeholder: off, canSend: false, help: nil)
            }
            return ComposerField(isEnabled: true, placeholder: ControlRoomText.composerChat, canSend: hasText, help: nil)
        case .everyone:
            let addresses = addresses(in: feed)
            let help: String?
            var canSend = false
            if addresses.isEmpty {
                help = ControlRoomText.composerNeedsAddress
            } else if !hasText {
                help = nil
            } else if Self.isCommand(text(in: feed)), !Self.isOneChat(addresses) {
                help = ControlRoomText.composerCommands
            } else if Self.recipients(addresses, chats: chats).isEmpty {
                // `@all` alone with no chat in Workdeck's tmux (C29).
                help = ControlRoomText.composerNoChatsInTmux
            } else {
                help = nil
                canSend = true
            }
            return ComposerField(isEnabled: true, placeholder: ControlRoomText.composerEveryone, canSend: canSend, help: help)
        }
    }

    /// What Enter sends now, `nil` when `↑` is off. The text loses the spaces and line breaks at its edges; the
    /// addresses are resolved as the chats stand: `@all` is every live chat in Workdeck's tmux, Claude Code's and
    /// Codex's, a waiting one too (the writer skips it and says so); the chats go in the picker's order, newest first,
    /// and a picked chat that ended since goes last (the writer says it ended). `.all(count:)` counts the chats the
    /// message will be tried in: live, in Workdeck's tmux and not waiting.
    func submission(in feed: ComposerFeed, chats: [ComposerChat], answeredNo: Set<String> = []) -> ComposerSubmission? {
        let field = field(in: feed, chats: chats, answeredNo: answeredNo)
        guard field.isEnabled, field.canSend else { return nil }
        let text = Self.trimmed(text(in: feed))
        if let instead, instead.feed == feed {
            return .instead(text, sessionID: instead.sessionID)
        }
        switch feed {
        case let .chat(id):
            if Self.waitsAfterNo(id, chats: chats, answeredNo: answeredNo) {
                return .instead(text, sessionID: id)
            }
            return .send(text, to: [id], address: .chat)
        case .everyone:
            let addresses = addresses(in: feed)
            let ids = Self.recipients(addresses, chats: chats)
            let address: SentAddress = addresses.contains(.all)
                ? .all(count: Self.tried(ids, chats: chats))
                : .chats(addresses.compactMap { if case let .chat(id) = $0 { id } else { nil } })
            return .send(text, to: ids, address: address)
        }
    }

    /// What Enter sent from `feed` went out: the "instead" state ends there (the draft put aside comes back), or the
    /// feed's draft goes, chips included.
    mutating func sent(in feed: ComposerFeed) {
        if let instead, instead.feed == feed {
            self.instead = nil
        } else {
            drafts[feed] = nil
        }
        if feed == .everyone {
            pick = nil
            dismissed = nil
        }
    }

    // MARK: Instead

    /// After `3 · No` (C27): the field in `feed` takes the words for `sessionID` and asks for the keyboard; the
    /// feed's draft waits aside.
    mutating func beginInstead(sessionID: String, in feed: ComposerFeed) {
        instead = Instead(sessionID: sessionID, feed: feed)
        pick = nil
        focusTurn &+= 1
    }

    /// Esc, or the feed changed: the words typed after `No` go, the draft comes back.
    mutating func endInstead() {
        instead = nil
    }

    // MARK: Rules

    private mutating func store(_ draft: Draft, in feed: ComposerFeed) {
        drafts[feed] = draft.isEmpty ? nil : draft
    }

    private static let space: unichar = 0x20
    private static let at: unichar = 0x40

    /// Why a chat's field is off, `nil` when it takes typing: ended, outside Workdeck's tmux, or, `waitingIsOff`,
    /// waiting for you.
    private static func offReason(_ chat: ComposerChat?, waitingIsOff: Bool) -> String? {
        guard let chat else { return ControlRoomText.composerEnded }
        guard chat.isInTmux else { return ControlRoomText.composerNotInTmux }
        if waitingIsOff, chat.status == .waiting { return ControlRoomText.composerAnswerFirst }
        return nil
    }

    /// The chat still reads as waiting after its permission was answered `No` from here (`field`'s `answeredNo`).
    private static func waitsAfterNo(_ id: String, chats: [ComposerChat], answeredNo: Set<String>) -> Bool {
        answeredNo.contains(id) && chats.contains { $0.sessionID == id && $0.status == .waiting }
    }

    static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A slash command or bash mode: `/` or `!` first.
    static func isCommand(_ text: String) -> Bool {
        guard let first = trimmed(text).first else { return false }
        return first == "/" || first == "!"
    }

    private static func isOneChat(_ addresses: [ComposerAddress]) -> Bool {
        guard addresses.count == 1, case .chat = addresses[0] else { return false }
        return true
    }

    /// The live chats newest first, as the picker lists them.
    private static func newestFirst(_ chats: [ComposerChat]) -> [ComposerChat] {
        chats.sorted { ($0.lastActivity, $1.sessionID) > ($1.lastActivity, $0.sessionID) }
    }

    /// The session IDs `addresses` reach as `chats` stand, each once.
    private static func recipients(_ addresses: [ComposerAddress], chats: [ComposerChat]) -> [String] {
        let all = addresses.contains(.all)
        let picked = addresses.compactMap { if case let .chat(id) = $0 { id } else { nil } }
        let live = newestFirst(chats)
        var ids = live.filter { (all && $0.isInTmux) || picked.contains($0.sessionID) }.map(\.sessionID)
        for id in picked where !live.contains(where: { $0.sessionID == id }) && !ids.contains(id) {
            ids.append(id)
        }
        return ids
    }

    /// How many of `ids` a message will be tried in: live, in Workdeck's tmux and not waiting (a waiting one is skipped).
    private static func tried(_ ids: [String], chats: [ComposerChat]) -> Int {
        ids.count { id in chats.contains { $0.sessionID == id && isTried($0) } }
    }

    private static func isTried(_ chat: ComposerChat) -> Bool {
        chat.isInTmux && chat.status != .waiting
    }

    /// `@all` with how many chats it is tried in now (`isTried`) and, apart, how many of those in Workdeck's tmux wait
    /// for you (C33): they are addressed, and the writer lists them under `Not sent:`. Dimmed only while no live chat is
    /// in Workdeck's tmux.
    private static func allEntry(_ chats: [ComposerChat], isOneOfMacs: Bool) -> ComposerPickerEntry {
        let tried = chats.count(where: isTried)
        let waiting = chats.count { $0.isInTmux && $0.status == .waiting }
        let nobody = !chats.contains(where: \.isInTmux)
        return ComposerPickerEntry(
            address: .all, name: "all", project: nil, note: ControlRoomText.composerAllReach(tried, waiting: waiting, isOneOfMacs: isOneOfMacs),
            dimmed: nobody ? .nobody : nil
        )
    }

    private static func entry(_ chat: ComposerChat) -> ComposerPickerEntry {
        let dimmed: ComposerPickerEntry.Dimmed? = !chat.isInTmux ? .notInTmux : chat.status == .waiting ? .waiting : nil
        let state = switch dimmed {
        case .notInTmux: ControlRoomText.composerPickerNotInTmux
        case .waiting: ControlRoomText.composerPickerWaits
        case .nobody, nil: ControlRoomChatState(chat.status, stop: chat.stop).word
        }
        return ComposerPickerEntry(
            address: .chat(chat.sessionID), name: chat.name, project: chat.project, note: "\(chat.project) · \(state)", dimmed: dimmed
        )
    }

    /// The `@word` the caret is in or at the end of; `nil` when the word before the caret does not begin with `@`.
    private static func mention(in text: String, caret: Int) -> Mention? {
        let string = text as NSString
        let caret = min(max(caret, 0), string.length)
        var start = caret
        while start > 0, !isSpace(string.character(at: start - 1)) {
            start -= 1
        }
        guard start < caret, string.character(at: start) == at else { return nil }
        var end = caret
        while end < string.length, !isSpace(string.character(at: end)) {
            end += 1
        }
        return Mention(start: start, end: end, query: string.substring(with: NSRange(start + 1..<caret)))
    }

    /// Where the `@` is of an `@all` (any case) that is a word right before a space right before `caret`, with nothing
    /// but spaces before it.
    private static func allBeforeSpace(_ text: String, caret: Int) -> Int? {
        let string = text as NSString
        guard caret >= 5, caret <= string.length, string.character(at: caret - 1) == space,
              let mention = mention(in: text, caret: caret - 1), mention.end == caret - 1,
              mention.query.lowercased() == "all",
              (0..<mention.start).allSatisfy({ isSpace(string.character(at: $0)) }) else { return nil }
        return mention.start
    }

    private static func hasAt(_ text: String, at offset: Int) -> Bool {
        let string = text as NSString
        return offset < string.length && string.character(at: offset) == at
    }

    private static func isSpace(_ unit: unichar) -> Bool {
        // A surrogate half is part of a character that is no space.
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return scalar.properties.isWhitespace
    }

    var description: String {
        "ComposerModel(\(drafts.count) drafts\(instead == nil ? "" : ", instead"))"
    }

    var customMirror: Mirror {
        Mirror(self, children: ["drafts": drafts.count, "instead": instead != nil], displayStyle: .struct)
    }
}
