import SwiftUI

/// One row the feed draws: an item as it is, or an agent's words with the turn's duration as their tag.
nonisolated enum ControlRoomFeedRow: Identifiable, Equatable, Sendable {
    case item(FeedItem)
    case words(FeedChat, key: TurnKey, finished: TimeInterval?)

    var id: String {
        switch self {
        case let .item(item): item.id
        case let .words(chat, key, _): FeedItem.words(chat, key: key).id
        }
    }

    /// The feed's rows: words that were read take the finished line right after them (same chat) as their tag (spec
    /// §12.7); words not read leave their turn with its steps and system lines only (spec §6). Everyone shows messages
    /// and the limit, interrupted and failed rows, so a finished line no words took is left out there. `hidden`: the
    /// "You"s a sent bubble stands for and the bubbles a "You" replaced (part 3 spec §4, `SentFold`), left out here
    /// rather than from the items, as the turns the user did not start are: what decides is read after the items are
    /// built, and the reader reads the prompts of the items' "You"s.
    static func rows(_ items: [FeedItem], everyone: Bool, hasWords: (TurnKey) -> Bool,
                     isNotYours: (PromptKey) -> Bool, hidden: SentFold.Hidden = SentFold.Hidden()) -> [ControlRoomFeedRow] {
        var rows: [ControlRoomFeedRow] = []
        var index = items.startIndex
        while index < items.endIndex {
            defer { index += 1 }
            if case let .you(chat, at) = items[index] {
                let key = PromptKey(sessionID: chat.sessionID, at: at)
                if isNotYours(key) || hidden.prompts.contains(key) { continue }
            }
            if case let .sent(message) = items[index], hidden.sent.contains(message.id) { continue }
            guard case let .words(chat, key) = items[index] else {
                if everyone, case .system(_, .finished, _) = items[index] { continue }
                rows.append(.item(items[index]))
                continue
            }
            guard hasWords(key) else { continue }
            var finished: TimeInterval?
            if index + 1 < items.endIndex, case let .system(next?, .finished(duration), _) = items[index + 1], next.sessionID == chat.sessionID {
                finished = duration
                index += 1
            }
            rows.append(.words(chat, key: key, finished: finished))
        }
        return rows
    }

    /// Between two messages, or a message and an event row.
    static let messageSpacing: CGFloat = 12
    /// Between two event rows, which read as one list.
    static let eventSpacing: CGFloat = 6

    /// How much of a message shows before it counts as seen: its header line and the first line of its words.
    static let beginning: CGFloat = 40

    /// The space above `row`, after `previous` (none above the first).
    static func spacing(after previous: ControlRoomFeedRow?, before row: ControlRoomFeedRow) -> CGFloat {
        guard let previous else { return 0 }
        return previous.isEventRow && row.isEventRow ? eventSpacing : messageSpacing
    }

    /// A steps group or a system line: drawn as an event row.
    var isEventRow: Bool {
        switch self {
        case .item(.steps), .item(.system): true
        case .item, .words: false
        }
    }

    /// Words, a "needs you", "You" or a sent message: what `↓ N new` counts (spec §12.8); not an event row or a day.
    var isMessage: Bool {
        switch self {
        case .words, .item(.you), .item(.needsYou), .item(.sent): true
        case .item: false
        }
    }

    /// The chat the row belongs to; `nil` for a day or a limit.
    var chat: FeedChat? {
        switch self {
        case let .item(item): item.chat
        case let .words(chat, _, _): chat
        }
    }

    /// The steps rows whose turn still runs (spec §12.8): each working chat's newest row, when it is its steps.
    static func runningSteps(_ rows: [ControlRoomFeedRow], working: Set<String>) -> Set<String> {
        var running: Set<String> = []
        var seen: Set<String> = []
        for row in rows.reversed() {
            guard seen.count < working.count else { break }
            guard let chat = row.chat, working.contains(chat.sessionID), seen.insert(chat.sessionID).inserted else { continue }
            if case .item(.steps) = row {
                running.insert(row.id)
            }
        }
        return running
    }
}

/// Tells the feed's live arrivals from what it loaded (spec §12.8), and keeps the messages that came while the feed
/// did not follow its bottom until they are seen (`↓ N new`). Pure: the feed's body hands it the items' IDs on each pass,
/// with the feed they belong to, and asks which rows rise in; the rows that come into view as it scrolls come by `see`.
///
/// A feed shown for the first time (the window opened, the kept days loaded, another chat or filter) is loaded: its
/// items are known, none arrives. Within the same feed, an item not known before arrived live; it rises in once, when
/// its row first shows within `window` (a turn's words show once they are read, a second or so after its end). By item,
/// not row: a turn's words read after the history loaded belong to the history. More days shown keep the feed: what
/// they bring, older than all that showed, is loaded; what comes after the oldest item that showed arrived, also in
/// the same pass; and what arrived before still rises and still counts below.
nonisolated struct ControlRoomArrivals: Equatable, Sendable {
    /// Which feed shows: a change of any part but `shownDays` makes the next items loaded, not arrived.
    struct Feed: Equatable, Sendable {
        var isOpen: Bool
        var isLoading: Bool
        var filter: FeedFilter
        var shownDays: Int

        /// The same feed, perhaps over more or fewer days.
        func isSame(as other: Feed) -> Bool {
            isOpen == other.isOpen && isLoading == other.isLoading && filter == other.filter
        }
    }

    /// An arrival whose row shows later than this is simply there.
    static let window: TimeInterval = 3

    private(set) var feed: Feed?
    /// The last pass began a feed: what shows came with it.
    private(set) var isNewFeed = true
    private var known: Set<String> = []
    /// Live arrivals that have not risen in, by when they came.
    private var arrived: [String: Date] = [:]
    /// Live arrivals while the feed did not follow its bottom, since it last did, that were not seen.
    private var unseen: Set<String> = []

    /// The feed's items now; `isFollowing`: whether it follows its bottom.
    mutating func take(_ ids: [String], feed: Feed, isFollowing: Bool, now: Date) {
        guard let shown = self.feed, feed.isSame(as: shown), feed.isOpen, !feed.isLoading else {
            self = ControlRoomArrivals()
            self.feed = feed
            known = Set(ids)
            return
        }
        isNewFeed = false
        if !arrived.isEmpty {
            arrived = arrived.filter { now.timeIntervalSince($0.value) < Self.window }
        }
        // The feed runs oldest first. When an earlier day loaded (or a new day began), what comes before the oldest
        // item that showed is that day's history; what comes after it came live, in the same pass.
        let history = feed.shownDays == shown.shownDays ? 0 : ids.firstIndex(where: known.contains) ?? ids.count
        self.feed = feed
        for (index, id) in ids.enumerated() where known.insert(id).inserted && index >= history {
            arrived[id] = now
            if !isFollowing {
                unseen.insert(id)
            }
        }
    }

    /// Whether the row of item `id` rises in as it shows now.
    func arrives(_ id: String, now: Date) -> Bool {
        arrived[id].map { now.timeIntervalSince($0) < Self.window } ?? false
    }

    /// The row of item `id` rose in: once.
    mutating func played(_ id: String) {
        arrived[id] = nil
    }

    /// The feed follows its bottom again: nothing is new below.
    mutating func caughtUp() {
        unseen = []
    }

    /// The feed jumps to its newest (`↓ N new`): what came while it was scrolled up is simply there, so no row rises in
    /// as it shows (the user, 2026-12-16: old and new messages showed in one place). It stays new until it is seen.
    mutating func showNewest() {
        arrived = [:]
    }

    /// The rows in view now, by ID: the messages among `rows` down to the lowest of them are seen, for good (the user,
    /// 2026-12-22: the number stayed while they read on). So a jump past messages leaves none of them new.
    mutating func see(_ inView: Set<String>, in rows: [ControlRoomFeedRow]) {
        guard !unseen.isEmpty, let lowest = rows.lastIndex(where: { inView.contains($0.id) }) else { return }
        for row in rows[...lowest] {
            unseen.remove(row.id)
        }
    }

    /// The messages among `rows` not seen yet, by ID and oldest first: `↓ N new` counts them and goes to the first.
    func newBelow(_ rows: [ControlRoomFeedRow]) -> [String] {
        guard !unseen.isEmpty else { return [] }
        return rows.filter { $0.isMessage && unseen.contains($0.id) }.map(\.id)
    }
}

/// Where the feed keeps its `ControlRoomArrivals`: a reference held in `@State`, which the body updates as it runs and
/// the rows change without running it again. Only `newBelow` is observed, by the capsule alone.
@Observable final class ControlRoomFeedArrivals {
    @ObservationIgnored var state = ControlRoomArrivals()
    /// The rows from the first new message on, as of the body's last pass.
    @ObservationIgnored var rows: [ControlRoomFeedRow] = []
    /// Those of them that can be read now, as their `ControlRoomReadMark`s say.
    @ObservationIgnored var inView: Set<String> = []
    /// A count waits for the layout to be done (`recount`).
    @ObservationIgnored var isCounting = false
    /// The number of `↓ N new`; 0 while the feed follows its bottom.
    private(set) var newBelow = 0

    /// Counts what is new below, without what is in view by now. `isAway`: the feed does not follow its bottom.
    func count(isAway: Bool) {
        state.see(inView, in: rows)
        show(isAway ? state.newBelow(rows).count : 0)
    }

    /// The feed follows its bottom.
    func caughtUp() {
        state.caughtUp()
        show(0)
    }

    private func show(_ count: Int) {
        guard newBelow != count else { return }
        newBelow = count
    }
}

/// Lies behind a row and tells when it can be read, not merely when the lazy stack made it: when anything of a message
/// under its first `beginning` points, or of an event row, shows between the header and the message field. A share of the
/// whole row, as SwiftUI's thresholds are, would be far too much of a tall message or nothing but the space over a short
/// one. Only the rows from the first new message on have one, so a scroll with nothing new asks nothing.
private struct ControlRoomReadMark: View {
    let row: ControlRoomFeedRow
    let onChange: (Bool) -> Void

    var body: some View {
        Color.clear
            .onScrollVisibilityChange(threshold: 0.001, onChange)
            .onDisappear { onChange(false) }
            .padding(.top, row.isMessage ? ControlRoomFeedRow.beginning : 0)
    }
}

/// Where the feed's scroll view stands: at its top, at its bottom (both within a slack; the bottom is where the content
/// ends over the message field, not under it), on the content's very end (`atEnd`, the bottom without the slack), how far
/// down it shows (`offset`, the visible top in content points) and how tall the content is.
nonisolated struct ControlRoomScrollEdges: Equatable, Sendable {
    var top: Bool
    var bottom: Bool
    var atEnd = false
    var offset: CGFloat = 0
    var contentHeight: CGFloat
}

/// Keeps the feed on its bottom (spec §5: the view follows the bottom unless scrolled up). Pure: the view hands it
/// each new geometry and each change of whether the user is scrolling, and scrolls when it says so.
///
/// Only the user stops the following: a scroll of theirs (a drag, a wheel, its deceleration) that ends off the bottom.
/// Content that grows or shrinks never does. Inputs that may come without a scroll phase (the scroll bar, the
/// keyboard) still show as the view moving up over content of the same height, which nothing of Workdeck's does:
/// its own scrolls go down. No state waits for a scroll to land, so a scroll that never lands leaves nothing behind;
/// and growth under a view resting on the content's very end follows whatever the scroll phase last said, so an end
/// SwiftUI never reports cannot hold the following either; within the slack above that end it can for `restLimit`, as
/// the user may still hold the view there. What stands under the feed growing over that end (the message
/// field, an ended chat's bar) is followed as well.
///
/// The view keeps it where SwiftUI does not observe it (`ControlRoomFeedScroll`): it changes on every scroll frame.
/// The body reads only `atTop` and `fits`.
nonisolated struct ControlRoomScrollFollow: Equatable, Sendable {
    private(set) var edges = ControlRoomScrollEdges(top: false, bottom: true, atEnd: true, contentHeight: 0)
    /// Growth keeps the view on the bottom.
    private(set) var isFollowing = true
    /// A scroll of the user's began and its end has not been reported.
    private(set) var isUserScrolling = false
    /// Growth waits for the user: set when their scroll begins and whenever the view moves during it; cleared when it
    /// ends, or when the content changes under a view resting on the bottom that no scroll of theirs holds there.
    private(set) var growthWaits = false
    /// The user's scroll under way has moved the view: within the bottom's slack it may be holding the view a few
    /// points above the end, so growth there waits too. Cleared when a scroll of theirs begins and when it ends.
    private(set) var userScrollMoved = false
    /// When it last did, if that left the view within the bottom's slack.
    private var restsAtBottomSince: ContinuousClock.Instant?
    /// A scroll that rests there this long counts as over, though SwiftUI has not said so: it does not always.
    static let restLimit: Duration = .seconds(3)
    /// A row's height moves (`hold()`): the view does not scroll until `release()`.
    private(set) var isHeld = false

    /// The top edge is in view: what the feed's body reads to load earlier days. It changes only when the top comes
    /// into view or leaves it, never on a frame of a scroll in between.
    var atTop: Bool {
        edges.top
    }

    /// Both edges are in view: the feed has nothing to scroll, so the top cannot be reached again by scrolling.
    var fits: Bool {
        edges.top && edges.bottom
    }

    /// Takes the scroll view's new geometry; `true` when the view is to scroll to its bottom.
    mutating func take(_ new: ControlRoomScrollEdges, now: ContinuousClock.Instant = .now) -> Bool {
        defer { edges = new }
        guard !isHeld else { return false }
        // Nothing in the feed changed, but its end went under what stands over its bottom, which grew.
        if isFollowing, !isUserScrolling, edges.atEnd, !new.atEnd, new.offset == edges.offset, new.contentHeight == edges.contentHeight {
            return true
        }
        if new.offset != edges.offset {
            // A scroll of the user's that is under way may be what moved the view.
            growthWaits = isUserScrolling
            if isUserScrolling {
                userScrollMoved = true
            }
            restsAtBottomSince = new.bottom ? now : nil
        } else if let since = restsAtBottomSince, now - since >= Self.restLimit {
            growthWaits = false
        } else if edges.bottom || new.bottom, edges.atEnd || new.atEnd || !userScrollMoved {
            // The content changed under a view resting on the bottom, and no scroll holds it there: it rests on the
            // very end, which no drag holds a view above, or the user's scroll has not moved it. So an end of a scroll
            // that SwiftUI never reports cannot hold the following, and a drag paused within the slack is not undone.
            growthWaits = false
        }
        if new.bottom {
            isFollowing = true
            // Growth that leaves the view within the slack, off the very end, is followed down to it.
            return !growthWaits && !new.atEnd && new.contentHeight > edges.contentHeight
        }
        if new.contentHeight == edges.contentHeight, new.offset < edges.offset - 1 {
            isFollowing = false
            return false
        }
        return isFollowing && !growthWaits && new.contentHeight > edges.contentHeight
    }

    /// Whether the feed goes on showing its end as what stands under it grows. `take` sees that growth too, but SwiftUI
    /// reports two geometries a frame at most: a chat that ends has new rows and its bar in one, and the bar's is left out.
    var keepsEnd: Bool {
        isFollowing && !isUserScrolling && !isHeld
    }

    /// The scroll phase changed: `isScrolling` while the user drags, wheels or the scroll decelerates. A scroll of
    /// theirs that ends off the bottom stops the following; one that ends on it resumes it.
    mutating func userScrolling(_ isScrolling: Bool) {
        if isScrolling {
            if !isUserScrolling {
                userScrollMoved = false
            }
            isUserScrolling = true
            growthWaits = true
        } else if isUserScrolling {
            isUserScrolling = false
            growthWaits = false
            userScrollMoved = false
            isFollowing = edges.bottom
        }
    }

    /// A row's height is about to move: no scroll until it is done. The scroll view keeps a view resting on the bottom
    /// there by itself meanwhile.
    mutating func hold() {
        isHeld = true
    }

    /// The row is done: the feed follows again when the view is on the bottom, as after a scroll of the user's.
    mutating func release() {
        guard isHeld else { return }
        isHeld = false
        isFollowing = edges.bottom
    }

    /// The feed jumps to its bottom (another chat or filter): what was measured before is another feed's.
    mutating func jumpToBottom() {
        self = ControlRoomScrollFollow()
    }

    /// The user asked for the newest (`↓ N new`, spec §12.8): the feed jumps to the first new message. Following
    /// starts again where the jump lands on the bottom (`take`), as when the user scrolls there; a jump that lands above
    /// it, with more new messages than the view holds, leaves the view where they begin. A hold stays: a row's height
    /// still moves, and following its growth then is what ended the app.
    mutating func showNewest() {
        growthWaits = false
    }
}

/// Loads earlier days a day at a time (spec §5): one each time the top comes into view. While it stays in view
/// another follows only when the day loaded brought nothing (an empty day) or when the feed fits in view, where the top
/// cannot be scrolled away from and back to; so a day that moves the top up never runs on through all seven.
nonisolated struct ControlRoomEarlierDays: Equatable, Sendable {
    /// A day was asked for since the top came into view.
    private(set) var hasLoaded = false
    /// The feed's item count when it was asked for.
    private var itemsAtLoad = 0

    /// Whether to load the day before now: `canLoad` while more days can be shown (not while the kept days load).
    mutating func shouldLoad(atTop: Bool, fits: Bool, items: Int, canLoad: Bool) -> Bool {
        guard atTop else {
            hasLoaded = false
            return false
        }
        guard canLoad, !hasLoaded || fits || items == itemsAtLoad else { return false }
        hasLoaded = true
        itemsAtLoad = items
        return true
    }
}

/// Where the feed keeps its `ControlRoomScrollFollow` and `ControlRoomEarlierDays`: a reference held in `@State` and
/// not `Observable`, so SwiftUI does not see it change and a scroll frame re-runs no body.
final class ControlRoomFeedScroll {
    var follow = ControlRoomScrollFollow()
    var earlier = ControlRoomEarlierDays()
    /// Counts the holds (`ControlRoomScrollFollow.hold()`), so only the latest one's end releases the feed.
    var holds = 0
    /// How long a hold lasts: a row's height moving, with some slack.
    static let holdDuration: Duration = .seconds(ControlRoomMotion.changeDuration + 0.25)
}

/// The feed (spec §5): Everyone's messages or one chat's, oldest at the top. A long feed opens on the bottom; the feed
/// follows the bottom unless scrolled up, and reaches back a day at a time when scrolled to the top. It moves as spec
/// §12.8 says: live arrivals rise in, the chats at work show at the bottom, the running turn's step pulses, and `↓ N new`
/// shows over the bottom edge while messages came below a feed scrolled up.
struct ControlRoomFeedView: View {
    let controller: ControlRoomController

    @State private var position = ScrollPosition(idType: String.self)
    /// Made with the first scroll event rather than with every `init` of the view.
    @State private var scroll: ControlRoomFeedScroll?
    /// The following's `atTop` and `fits`, copied only when they change: the parts of it the body reads.
    @State private var atTop = false
    @State private var fits = false
    /// The header's height over the scroll view's top (its top content inset).
    @State private var topInset: CGFloat = 0
    @State private var arrivals = ControlRoomFeedArrivals()
    /// Moves when a prompt not read yet stops standing for a sent bubble (`SentFold.Hidden.relooksAt`): the feed looks
    /// again, and its "You" shows.
    @State private var foldLook = 0

    var body: some View {
        let chats = Dictionary((controller.live + controller.ended).map { ($0.id, $0) }) { first, _ in first }
        // Every pass, also over a placeholder, so a feed that was empty knows what it showed first. During a hold the
        // feed is not known to follow: what arrives counts as new below until the hold's end says it does.
        let _ = arrivals.state.take(
            controller.items.map(\.id),
            feed: ControlRoomArrivals.Feed(
                isOpen: controller.isOpen, isLoading: controller.isLoading, filter: controller.filter, shownDays: controller.shownDays
            ),
            isFollowing: scroll.map { $0.follow.isFollowing && !$0.follow.isHeld } ?? true,
            now: Date()
        )
        Group {
            if !controller.items.isEmpty {
                feed(chats: chats)
                    // A scroll view of its own for each feed: one that went from a long feed to another scrolled to where
                    // the lazy stack had made no rows, and showed nothing (the user, 2026-12-22).
                    .id(controller.filter)
            } else if let placeholder = Self.placeholder(for: controller) {
                ContentUnavailableView(placeholder, systemImage: "bubble.left.and.bubble.right")
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        // The header stays at the top also over a placeholder.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top, spacing: 0) {
            ControlRoomFeedHeader(controller: controller, chats: chats)
        }
        // The message field (part 3 spec §3) or an ended chat's bar, also under a placeholder; the panel goes with it when hidden.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ControlRoomFeedFoot(controller: controller)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { old, new in
                    if new > old, scroll?.follow.keepsEnd == true {
                        position.scrollTo(edge: .bottom)
                    }
                }
        }
        // Here rather than on the scroll view, so a filter changed while a placeholder shows also starts the next feed
        // fresh, on its bottom.
        .onChange(of: controller.filter) {
            let scroll = scrollStorage()
            scroll.follow.jumpToBottom()
            scroll.earlier = ControlRoomEarlierDays()
            scroll.holds += 1
            publish(scroll)
            position.scrollTo(edge: .bottom)
        }
    }

    private func feed(chats: [String: ControlRoomChat]) -> some View {
        let showsChat = controller.filter.chat == nil
        _ = foldLook
        let hidden = controller.sentFold(in: controller.items)
        let rows = ControlRoomFeedRow.rows(controller.items, everyone: showsChat, hasWords: { controller.words(for: $0) != nil },
                                         isNotYours: controller.isNotYours, hidden: hidden)
        let working = ControlRoomWorking.shown(filter: controller.filter, live: controller.live)
        let running = ControlRoomFeedRow.runningSteps(rows, working: Set(controller.live.filter(\.state.isWorking).map(\.id)))
        let arrivals = arrivals
        // A chat's own "You" that took its sent bubble's place (C31) is the same message: it shows there, not rising in.
        for key in hidden.replacing {
            arrivals.state.played(FeedItem.youID(key))
        }
        let new = arrivals.state.newBelow(rows)
        let firstNew = new.first.flatMap { id in rows.firstIndex { $0.id == id } } ?? rows.count
        arrivals.rows = Array(rows[firstNew...])
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    // The lazy stack makes a row when it scrolls into view, perhaps long after this body ran: whether
                    // it arrived recently is decided with the clock as it is made.
                    let isArriving = arrivals.state.arrives(row.id, now: Date())
                    ControlRoomMessage(
                        row: row, controller: controller, chats: chats, showsChat: showsChat,
                        isArriving: isArriving, isRunning: running.contains(row.id)
                    )
                    // An offset and an opacity, which leave the layout and so the following of the bottom alone.
                    .modifier(ControlRoomArrival(isArriving: isArriving) {
                        arrivals.state.played(row.id)
                    })
                    .background {
                        if index >= firstNew {
                            ControlRoomReadMark(row: row) { read(row.id, isInView: $0) }
                        }
                    }
                        .padding(.top, ControlRoomFeedRow.spacing(after: index > 0 ? rows[index - 1] : nil, before: row))
                        // An option's hint below its capsule goes over the rows after it.
                        .modifier(ControlRoomRaisedForHint())
                }
                if let working {
                    // Shown with the feed it is simply there; once a chat sets to work it rises in.
                    ControlRoomWorkingView(working: working)
                        .modifier(ControlRoomArrival(isArriving: !arrivals.state.isNewFeed))
                        .padding(.top, ControlRoomFeedRow.messageSpacing)
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, Self.horizontalPadding)
            .padding(.vertical, 14)
            // The same feed's hold each pass, so the rows that read it do not run again on every refresh.
            .environment(\.controlRoomHold, ControlRoomHold(owner: ObjectIdentifier(arrivals)) { hold(rising: $0) })
            .environment(\.controlRoomMarkdown, ControlRoomMarkdown(controller))
            .environment(\.controlRoomFeedTopInset, topInset)
        }
        // A long feed opens on its newest; a short one starts at the top, like a page.
        .defaultScrollAnchor(.top, for: .alignment)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .scrollPosition($position)
        .onScrollGeometryChange(for: ControlRoomScrollEdges.self) { geometry in
            // The visible rectangle runs on under the message field, where nothing can be read.
            let bottom = geometry.visibleRect.maxY - geometry.contentInsets.bottom
            return ControlRoomScrollEdges(
                top: geometry.visibleRect.minY <= Self.edgeSlack,
                bottom: bottom >= geometry.contentSize.height - Self.edgeSlack,
                atEnd: bottom >= geometry.contentSize.height - 1,
                offset: geometry.visibleRect.minY,
                contentHeight: geometry.contentSize.height
            )
        } action: { _, new in
            // Every scroll frame lands here (the offset is part of the value); only the edges reach the body.
            let scroll = scrollStorage()
            let scrolls = scroll.follow.take(new)
            publish(scroll)
            if scrolls {
                position.scrollTo(edge: .bottom)
            }
        }
        // The header's height over the scroll view's top, for the options' hints; copied only when it changes.
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentInsets.top } action: { _, top in
            topInset = top
        }
        .onScrollPhaseChange { _, phase in
            let scroll = scrollStorage()
            scroll.follow.userScrolling(phase == .tracking || phase == .interacting || phase == .decelerating)
            publish(scroll)
        }
        // Once each look: a wake a moment early looks again rather than waiting for nothing.
        .task(id: FoldLook(at: hidden.relooksAt, look: foldLook)) {
            guard let at = hidden.relooksAt else { return }
            try? await Task.sleep(for: .seconds(max(0, at.timeIntervalSince(controller.now()))))
            guard !Task.isCancelled else { return }
            foldLook += 1
        }
        // At the top, the day before; another once the top left the view and came back (or for an empty day, or a
        // feed that fits in view).
        .task(id: EarlierDays(atTop: atTop, fits: fits, shownDays: controller.shownDays, items: controller.items.count)) {
            if scrollStorage().earlier.shouldLoad(atTop: atTop, fits: fits, items: controller.items.count, canLoad: canLoadEarlier) {
                controller.loadEarlierDays()
            }
        }
        .onChange(of: new) { recount() }
        .overlay(alignment: .bottom) {
            ControlRoomNewBelow(arrivals: arrivals, action: showNewest)
        }
    }

    /// Row `id` can be read now, or no more.
    private func read(_ id: String, isInView: Bool) {
        if isInView {
            arrivals.inView.insert(id)
            recount()
        } else {
            arrivals.inView.remove(id)
        }
    }

    /// Counts `↓ N new` once the layout under way is done, however many rows ask: until then a message that comes into view
    /// at once has not said so, and rows may stand where they do not stay.
    private func recount() {
        guard !arrivals.isCounting else { return }
        arrivals.isCounting = true
        Task {
            arrivals.isCounting = false
            arrivals.count(isAway: scroll.map { !$0.follow.isFollowing } ?? false)
        }
    }

    /// `↓ N new`: the feed shows the first new message at its top at once, or its bottom when what came fits there; what
    /// still lies under the view stays new, and without any the capsule fades out. Not a scroll: over the rows the lazy
    /// feed has not made, it aimed at a height estimated too tall, overshot the end and came back, the newest message
    /// showing alone first (the user, 2026-12-16). A row's place is known once it is made, so the jump lands where it
    /// should. A hold under way stays.
    private func showNewest() {
        let first = arrivals.state.newBelow(arrivals.rows).first
        arrivals.state.showNewest()
        let scroll = scrollStorage()
        scroll.follow.showNewest()
        publish(scroll)
        if let first {
            position.scrollTo(id: first, anchor: .top)
        } else {
            position.scrollTo(edge: .bottom)
        }
    }

    /// A row's height is about to move (`ControlRoomHold`): no scroll until it is done, then the following as before.
    /// A row closing at once scrolls up by as much as its end rises, so Show more comes where Show less was clicked; on
    /// the bottom the scroll view does the same by itself. Not clamped: under the header the content's top may be a
    /// negative offset, and the scroll view clamps by itself.
    private func hold(rising: CGFloat) {
        let scroll = scrollStorage()
        if rising > 0 {
            position.scrollTo(y: scroll.follow.edges.offset - rising)
        }
        scroll.follow.hold()
        scroll.holds += 1
        let hold = scroll.holds
        Task {
            try? await Task.sleep(for: ControlRoomFeedScroll.holdDuration)
            guard scroll.holds == hold else { return }
            scroll.follow.release()
            publish(scroll)
            // What arrived during the hold is new below unless the feed follows again.
            recount()
        }
    }

    private func scrollStorage() -> ControlRoomFeedScroll {
        if let scroll {
            return scroll
        }
        let made = ControlRoomFeedScroll()
        scroll = made
        return made
    }

    /// Copies the top edge and whether the feed fits into observed state when they changed; a frame that leaves them as
    /// they were invalidates nothing. Back on the bottom, nothing is new below.
    private func publish(_ scroll: ControlRoomFeedScroll) {
        if atTop != scroll.follow.atTop {
            atTop = scroll.follow.atTop
        }
        if fits != scroll.follow.fits {
            fits = scroll.follow.fits
        }
        if scroll.follow.isFollowing, !scroll.follow.isHeld {
            arrivals.caughtUp()
        }
    }

    /// Points from an edge that still count as at it.
    private static let edgeSlack: CGFloat = 24
    /// Between the feed's rows and the window's edges.
    static let horizontalPadding: CGFloat = 20

    private struct FoldLook: Equatable {
        var at: Date?
        var look: Int
    }

    private struct EarlierDays: Equatable {
        var atTop: Bool
        var fits: Bool
        var shownDays: Int
        var items: Int
    }

    /// The empty feed's text; `nil` while there are messages, or while the kept days load and may hold some.
    static func placeholder(for controller: ControlRoomController) -> String? {
        guard controller.items.isEmpty, !controller.isLoading else { return nil }
        if controller.filter.needsYouOnly { return ControlRoomText.nothingWaiting }
        return controller.filter.chat.map(controller.isBlank) == true ? ControlRoomText.noMessageYet : ControlRoomText.emptyFeed
    }

    /// More days can be shown: none of "Needs you" (it lists every waiting request) or while the history loads.
    private var canLoadEarlier: Bool {
        controller.isOpen && !controller.isLoading && !controller.filter.needsYouOnly
            && controller.shownDays < ControlRoomController.maxDays
    }
}

/// The feed's header (spec §12.7): a tile, the title and a subtitle. Everyone: the blue `#` tile, "N chats · N waiting";
/// a chat: its repository's tile, its title, "project · agent · account · status", `All`, which returns to Everyone,
/// and Open while it runs.
struct ControlRoomFeedHeader: View {
    let controller: ControlRoomController
    let chats: [String: ControlRoomChat]

    /// The capsules on the header's trailing side.
    enum Action: Hashable {
        case all
        case open
    }

    /// The capsules a header shows: none in Everyone; in a chat `All`, and Open while it runs.
    static func actions(filter: FeedFilter, isLive: Bool) -> [Action] {
        guard filter.chat != nil else { return [] }
        return isLive ? [.all, .open] : [.all]
    }

    /// `All`: back to Everyone; the "Needs you" filter stays as it is.
    static func showEveryone(_ controller: ControlRoomController) {
        controller.filter.chat = nil
    }

    var body: some View {
        HStack(spacing: 10) {
            if let id = controller.filter.chat {
                picked(id)
            } else {
                ControlRoomTile(kind: .everyone)
                titles(ControlRoomText.everyone, subtitle: ControlRoomText.everyoneSummary(
                    live: controller.live.count, waiting: controller.live.filter { $0.status == .waiting }.count
                ))
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(.bar)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    @ViewBuilder
    private func picked(_ id: String) -> some View {
        let row = chats[id] ?? controller.blank.first { $0.id == id }
        let chat = row?.chat ?? controller.items.lazy.compactMap(\.chat).first { $0.sessionID == id }
        if let chat {
            ControlRoomTile(kind: .repository(chat.project))
            titles(row.map(ControlRoomText.rowTitle) ?? chat.project, subtitle: ControlRoomText.chatSubtitle(chat, state: row?.state ?? .ended))
            Spacer(minLength: 0)
            ForEach(Self.actions(filter: controller.filter, isLive: row?.status != nil), id: \.self) { action in
                switch action {
                case .all:
                    Button(ControlRoomText.all) {
                        Self.showEveryone(controller)
                    }
                    .help("Show every chat")
                case .open:
                    Button {
                        controller.open(id)
                    } label: {
                        Label(ControlRoomText.open, systemImage: "arrow.up.forward.app")
                    }
                    .help("Bring its terminal forward")
                }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
        } else {
            Spacer(minLength: 0)
        }
    }

    /// The title, 13 points semibold, over the subtitle, 11 points gray.
    private func titles(_ title: String, subtitle: String?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: title)
                .font(.body.weight(.semibold))
                .lineLimit(1)
            if let subtitle {
                Text(verbatim: subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

nonisolated extension FeedItem {
    /// The chat the item belongs to; `nil` for a day or a limit.
    var chat: FeedChat? {
        switch self {
        case let .you(chat, _), let .steps(chat, _, _, _), let .words(chat, _), let .needsYou(chat, _, _, _, _): chat
        case let .system(chat, _, _): chat
        // A sent message may go to several chats.
        case .day, .sent: nil
        }
    }
}
