import SwiftUI

/// How a chat's ring moves (control room spec §12.8).
nonisolated enum ControlRoomRingMotion: Equatable, Sendable {
    /// An ended chat: no ring.
    case none
    /// Whole and still: idle, compacting, or anything with Reduce Motion on.
    case still
    /// Working: a short arc runs around the ring, as the notch's spinner turns.
    case arc
    /// Waiting: the orange ring breathes, slowly.
    case breathing
}

/// How Control Room moves (control room spec §12.8): short, quiet, native animations, and none with Reduce Motion on,
/// where changes appear at once and the pulses, dots and rings stay still. The clocked parts (pulses, dots, the ring's
/// arc and breath) are pure functions of the time, drawn by `ControlRoomClock` while the window shows them.
nonisolated struct ControlRoomMotion: Equatable, Sendable {
    let reduceMotion: Bool

    /// How far a live arrival rises from, below its place.
    static let riseDistance: CGFloat = 10
    /// A live arrival's rise and fade.
    static let arrivalDuration: TimeInterval = 0.25
    /// A change in place: a count rolling, a tag cross-fading, capsules dimming, a row moving in the list.
    static let changeDuration: TimeInterval = 0.25
    /// A new "needs you" border's glow settles over this.
    static let glowDuration: TimeInterval = 1.2
    /// A running step's symbol and the working dots pulse once per this, as the notch's working dot does.
    static let pulsePeriod: TimeInterval = 1.2
    /// The working ring's arc goes round once per this: a turn of the notch's spinner (ten frames of 0.1 s).
    static let arcPeriod: TimeInterval = 1.0
    /// The arc's length, a fraction of the ring.
    static let arcLength: CGFloat = 0.28
    /// A waiting ring breathes once per this, as the notch's waiting dot does.
    static let breathPeriod: TimeInterval = 2
    /// Each working dot lights up this long after the one before it.
    static let dotLag: TimeInterval = 0.2

    /// Whether anything runs on a clock: the pulses, dots and rings.
    var moves: Bool {
        !reduceMotion
    }

    /// A live arrival rising into place with a fade, a soft spring; `nil`: it is there at once.
    var arrival: Animation? {
        reduceMotion ? nil : .spring(duration: Self.arrivalDuration, bounce: 0.15)
    }

    /// How far below its place an arrival starts.
    var rise: CGFloat {
        reduceMotion ? 0 : Self.riseDistance
    }

    /// A change in place; `nil`: at once.
    var change: Animation? {
        reduceMotion ? nil : .smooth(duration: Self.changeDuration)
    }

    /// A new "needs you" border settling from its glow; `nil`: no glow.
    var glow: Animation? {
        reduceMotion ? nil : .easeOut(duration: Self.glowDuration).delay(0.1)
    }


    /// How the ring of a chat in `status` moves (`nil`: ended).
    func ring(for status: SessionStatus?) -> ControlRoomRingMotion {
        guard let status else { return .none }
        guard moves else { return .still }
        return switch status {
        case .working: .arc
        case .waiting: .breathing
        case .idle, .compacting: .still
        }
    }

    /// A running step's symbol's opacity at `date`; whole when still (`nil`).
    static func pulse(at date: Date?) -> Double {
        date.map { TerminalPulse.opacity(at: $0, period: pulsePeriod, minimum: 0.35) } ?? 1
    }

    /// The working dot `index`'s opacity at `date`, each a little after the one before; still dots are even.
    static func dot(_ index: Int, at date: Date?) -> Double {
        guard let date else { return 0.7 }
        return TerminalPulse.opacity(at: date.addingTimeInterval(-Double(index) * dotLag), period: pulsePeriod, minimum: 0.3)
    }

    /// Where the working ring's arc starts at `date`, in degrees clockwise from the top.
    static func arcAngle(at date: Date) -> Double {
        let turns = date.timeIntervalSinceReferenceDate / arcPeriod
        let fraction = turns - turns.rounded(.down)
        return fraction * 360
    }

    /// A waiting ring's opacity at `date`; whole when still (`nil`).
    static func breath(at date: Date?) -> Double {
        date.map { TerminalPulse.opacity(at: $0, period: breathPeriod, minimum: 0.3) } ?? 1
    }
}

extension EnvironmentValues {
    /// Draws Control Room's clocked parts as they are at this instant instead of on a clock: for still frames of them.
    /// `nil` in the app.
    @Entry var controlRoomFrame: Date? = nil
    /// Tells the feed that the user opens or closes a row, so it holds still while the row's height moves.
    @Entry var controlRoomHold = ControlRoomHold.none
}

/// What the user's opening or closing calls before a row's height moves (Show more and Show less, a steps row): the
/// feed does not scroll while it moves. A scroll to the bottom then could lay the feed out again and again, the lazy
/// stack answering each with another height, until AppKit ended the app (the user, 2026-12-16). Outside a feed,
/// nothing.
///
/// Equal by the feed that made it, not by its closure, which is new on each pass of the feed's body: the rows that read
/// it run again only for another feed.
struct ControlRoomHold: Equatable {
    /// Outside a feed: does nothing, with an identity of its own.
    static var none: ControlRoomHold {
        ControlRoomHold(owner: ObjectIdentifier(ControlRoomHold.self)) { _ in }
    }

    /// Which feed made it: an object the feed keeps for its life.
    private let owner: ObjectIdentifier
    /// Takes how far up the content above the row's end moves (`rising`).
    let action: (CGFloat) -> Void

    init(owner: ObjectIdentifier, _ action: @escaping (CGFloat) -> Void) {
        self.owner = owner
        self.action = action
    }

    static func == (lhs: ControlRoomHold, rhs: ControlRoomHold) -> Bool {
        lhs.owner == rhs.owner
    }

    /// The row is about to open or close; closing, its end is about to move `rising` points up, which the feed scrolls
    /// along, so the row's end stays where it was clicked.
    func callAsFunction(rising: CGFloat = 0) {
        action(rising)
    }
}

/// Draws `content` on each frame while `runs` (a `TimelineView`, which lives only in the window's views, so nothing
/// ticks while the window is closed), else once, still (`nil`).
struct ControlRoomClock<Content: View>: View {
    let runs: Bool
    @ViewBuilder let content: (Date?) -> Content

    /// The clocked parts are small and slow: thirty frames a second are plenty.
    static var frameInterval: TimeInterval {
        1.0 / 30
    }

    @Environment(\.controlRoomFrame) private var frame

    var body: some View {
        if !runs {
            content(nil)
        } else if let frame {
            content(frame)
        } else {
            TimelineView(.animation(minimumInterval: Self.frameInterval)) { context in
                content(context.date)
            }
        }
    }
}

/// A live arrival rises into place from below with a fade, once (spec §12.8): decided when the row is made, so a row
/// made again later (scrolled back to) is simply there, as is everything with Reduce Motion on.
struct ControlRoomArrival: ViewModifier {
    /// Called as the arrival starts: it plays once.
    let onArrived: () -> Void

    @State private var isPlaced: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(isArriving: Bool, onArrived: @escaping () -> Void = {}) {
        self.onArrived = onArrived
        _isPlaced = State(initialValue: !isArriving)
    }

    func body(content: Content) -> some View {
        let motion = ControlRoomMotion(reduceMotion: reduceMotion)
        let rising = !isPlaced && motion.arrival != nil
        content
            .offset(y: rising ? motion.rise : 0)
            .opacity(rising ? 0 : 1)
            .onAppear {
                guard !isPlaced else { return }
                onArrived()
                withAnimation(motion.arrival) {
                    isPlaced = true
                }
            }
    }
}

/// A chat's status ring (spec §12.8): a working chat's has a short arc running around it, a waiting chat's breathes in
/// orange; idle and compacting rings, and every ring with Reduce Motion on, are whole and still.
struct ControlRoomRing: View {
    let status: SessionStatus
    let lineWidth: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let motion = ControlRoomMotion(reduceMotion: reduceMotion).ring(for: status)
        ControlRoomClock(runs: motion == .arc || motion == .breathing) { date in
            ControlRoomRingFrame(color: status.ringColor, motion: motion, lineWidth: lineWidth, date: date)
        }
    }
}

/// The ring as it is at `date`.
private struct ControlRoomRingFrame: View {
    let color: Color
    let motion: ControlRoomRingMotion
    let lineWidth: CGFloat
    let date: Date?

    var body: some View {
        switch motion {
        case .arc:
            ZStack {
                Circle()
                    .strokeBorder(color.opacity(0.3), lineWidth: lineWidth)
                Circle()
                    .inset(by: lineWidth / 2)
                    .trim(from: 0, to: ControlRoomMotion.arcLength)
                    .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    // `trim` starts at the trailing side; the angle counts from the top.
                    .rotationEffect(.degrees((date.map(ControlRoomMotion.arcAngle) ?? 0) - 90))
            }
        case .breathing:
            Circle()
                .strokeBorder(color, lineWidth: lineWidth)
                .opacity(ControlRoomMotion.breath(at: date))
        case .still, .none:
            Circle()
                .strokeBorder(color, lineWidth: lineWidth)
        }
    }
}

/// Three dots lighting up one after another, while chats work (spec §12.8); still and even with Reduce Motion on.
struct ControlRoomWorkingDots: View {
    var size: CGFloat = 5

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ControlRoomClock(runs: ControlRoomMotion(reduceMotion: reduceMotion).moves) { date in
            HStack(spacing: size * 0.7) {
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .frame(width: size, height: size)
                        .opacity(ControlRoomMotion.dot(index, at: date))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// The bottom of the feed while chats work (spec §12.8): in Everyone the dots and the chats at work, `Workdeck › Review
/// screen is working`; in a chat's own feed a small bubble of dots on the agent's side.
struct ControlRoomWorkingView: View {
    let working: ControlRoomWorking

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch working {
        case let .line(line):
            HStack(alignment: .center, spacing: 8) {
                ControlRoomWorkingDots()
                Text(verbatim: line.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .contentTransition(.opacity)
                Spacer(minLength: 0)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .animation(ControlRoomMotion(reduceMotion: reduceMotion).change, value: line)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(line.spoken)
        case .dots:
            ControlRoomSideLayout {
                ControlRoomWorkingDots(size: 6)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 5)
                    .bubble()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(SessionsText.statusText(.working))
            }
        }
    }
}

/// `↓ N new` over the feed while messages not seen yet came below. A view of its own: the feed's body does not run again
/// as the number goes down under a scroll.
struct ControlRoomNewBelow: View {
    let arrivals: ControlRoomFeedArrivals
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if arrivals.newBelow > 0 {
                ControlRoomNewBelowButton(count: arrivals.newBelow, action: action)
                    .transition(.opacity)
            }
        }
        .padding(.bottom, 12)
        .animation(ControlRoomMotion(reduceMotion: reduceMotion).change, value: arrivals.newBelow)
    }
}

/// `↓ N new` above the feed's bottom edge while it is scrolled up and messages came below (spec §12.8); a click
/// shows the first of them. Blue with white text, like the bubbles of what you sent, with a soft shadow, so it shows at
/// once over any message under it (the user, 2026-12-16: the gray chip was easy to miss).
struct ControlRoomNewBelowButton: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(verbatim: ControlRoomText.newBelow(count))
                .font(.callout.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .contentTransition(.numericText(value: Double(count)))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.blue))
                .compositingGroup()
                .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .help("Scroll to the newest")
        .accessibilityLabel(ControlRoomText.newBelowSpoken(count))
    }
}
