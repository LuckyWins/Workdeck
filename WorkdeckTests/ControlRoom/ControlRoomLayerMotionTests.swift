import AppKit
import SwiftUI
import Testing
@testable import Workdeck

/// What moves in Control Room moves in Core Animation: SwiftUI drew each frame before, and each laid the whole window out
/// again, about a quarter of a core for as long as a chat worked.
@MainActor
@Suite(.serialized)
struct ControlRoomLayerMotionTests {
    /// Counts the layouts of what it shows.
    private final class CountingHost: NSHostingView<AnyView> {
        var layouts = 0

        override func layout() {
            layouts += 1
            super.layout()
        }
    }

    /// Shows `view` in a window off every screen, with Reduce Motion as given, once it has settled.
    private func show(_ view: some View, size: CGSize, reduceMotion: Bool = false, _ body: (NSWindow, CountingHost) async throws -> Void) async rethrows {
        let host = CountingHost(rootView: AnyView(
            view.environment(\._accessibilityReduceMotion, reduceMotion).environment(\.controlRoomPaneTmux, .testEnding)
        ))
        host.sizingOptions = []
        let window = OffscreenWindow(
            contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer {
            window.close()
            window.contentView = nil
        }
        await turn(for: 0.8)
        try await body(window, host)
    }

    private func turn(for seconds: TimeInterval) async {
        let end = Date.now.addingTimeInterval(seconds)
        while Date.now < end {
            ControlRoomHosting.spin(0.02)
            await Task.yield()
        }
    }

    /// Everything that moves: a working and a waiting ring, the dots, a running step.
    private var parts: some View {
        VStack {
            ControlRoomAvatar(agent: .claudeCode, state: .live(.working))
            ControlRoomAvatar(agent: .claudeCode, state: .live(.waiting))
            ControlRoomWorkingDots()
            ControlRoomEventRowView(
                row: .group([FeedStep(summary: "Read a.swift", kind: .read, files: [], added: nil, removed: nil, at: .now)], calendar: .current), pulses: true
            )
        }
        .frame(width: 300)
    }

    @Test func whatMovesLaysNothingOut() async throws {
        try await show(parts, size: CGSize(width: 400, height: 300)) { _, host in
            host.layouts = 0
            await turn(for: 1)
            #expect(host.layouts < 5)
        }
    }

    @Test func aWindowWithChatsAtWorkRests() async throws {
        let feeds = try await SwitchedFeeds(status: .working)
        defer { feeds.controller.isOpen = false }
        let window = ControlRoomWindow(controller: feeds.controller, grid: feeds.makeGrid())
        try await show(window, size: CGSize(width: 1_600, height: 900)) { _, host in
            await turn(for: 1)
            host.layouts = 0
            await turn(for: 1)
            #expect(host.layouts < 10)
        }
    }

    private func moving(in view: NSView) -> [ControlRoomMovingView] {
        ControlRoomGridViewsTests.views(ControlRoomMovingView.self, in: view)
    }

    private func animation(of view: ControlRoomMovingView) -> CAAnimation? {
        ((view as? ControlRoomTurningView)?.arc ?? view.layer)?.animation(forKey: ControlRoomMovingView.key)
    }

    @Test func everyPartMovesAndReduceMotionStillsThem() async throws {
        try await show(parts, size: CGSize(width: 400, height: 300)) { _, host in
            let views = moving(in: host)
            // The arc, the breathing ring, three dots and the step's symbol.
            #expect(views.count == 6)
            #expect(views.allSatisfy { animation(of: $0)?.repeatCount == .infinity })
            #expect(views.allSatisfy { !$0.bounds.isEmpty })
        }
        try await show(parts, size: CGSize(width: 400, height: 300), reduceMotion: true) { _, host in
            #expect(moving(in: host).isEmpty)
        }
    }

    @Test func aFadeRunsThroughItsCurve() throws {
        let period = ControlRoomMotion.pulsePeriod
        let fade = ControlRoomLayerMotion.fade(period: period) { ControlRoomMotion.dot(1, at: $0) }
        let values = try #require(fade.values as? [Double])
        #expect(fade.keyPath == "opacity" && fade.duration == period && fade.repeatCount == .infinity)
        // Between two of its steps, where it is furthest from the curve, no one sees the difference.
        for step in 0..<(values.count - 1) {
            let date = Date(timeIntervalSinceReferenceDate: period * (Double(step) + 0.5) / Double(values.count - 1))
            #expect(abs((values[step] + values[step + 1]) / 2 - ControlRoomMotion.dot(1, at: date)) < 0.01)
        }
    }

    @Test func partsMadeAtAnyMomentKeepOneTime() {
        let period = 1.2
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        // Two parts, one made 7.7 s after the other: their periods began a whole number of periods apart.
        let one = ControlRoomLayerMotion.beginning(ofPeriod: period, at: start, mediaTime: 5_000)
        let other = ControlRoomLayerMotion.beginning(ofPeriod: period, at: start.addingTimeInterval(7.7), mediaTime: 5_007.7)
        let periods = (other - one) / period
        #expect(abs(periods - periods.rounded()) < 0.001)
        #expect(one <= 5_000 && one > 5_000 - period)
        // As the clock's own functions count it.
        let angle = (5_000 - one) / period * 360
        let turns = start.timeIntervalSinceReferenceDate / period
        #expect(abs(angle - (turns - turns.rounded(.down)) * 360) < 0.01)
    }

    @Test func theArcRunsClockwiseFromTheTop() async throws {
        try await show(ControlRoomAvatar(agent: .claudeCode, state: .live(.working), size: 100), size: CGSize(width: 200, height: 200)) { window, host in
            let view = try #require(moving(in: host).first as? ControlRoomTurningView)
            let turn = try #require(animation(of: view) as? CABasicAnimation)
            let root = try #require(window.contentView?.superview?.layer)
            let end = try #require(turn.toValue as? Double)
            /// Where the arc's start is in the window, y up, after `turns` of its turn, from the ring's middle.
            func start(after turns: Double) -> CGPoint {
                let radius = view.bounds.width / 2, angle = Double.pi / 2 + end * turns
                let middle = CGPoint(x: view.arc.bounds.midX, y: view.arc.bounds.midY)
                let point = view.arc.convert(CGPoint(x: middle.x + radius * cos(angle), y: middle.y + radius * sin(angle)), to: root)
                let center = view.arc.convert(middle, to: root)
                return CGPoint(x: (point.x - center.x) / radius, y: (point.y - center.y) / radius * (root.contentsAreFlipped() ? -1 : 1))
            }
            #expect(abs(start(after: 0).x) < 0.01 && start(after: 0).y > 0.99)
            #expect(start(after: 0.25).x > 0.99 && abs(start(after: 0.25).y) < 0.01)
            // It is on the ring's own line: the track's middle.
            let path = try #require(view.arc.path)
            #expect(abs(path.boundingBoxOfPath.maxY - (view.bounds.maxY - view.arc.lineWidth / 2)) < 0.01)
        }
    }

    @Test func aPartBackInAWindowMovesOn() async throws {
        try await show(parts, size: CGSize(width: 400, height: 300)) { _, host in
            for view in moving(in: host) {
                let place = try #require(view.superview)
                view.removeFromSuperview()
                ((view as? ControlRoomTurningView)?.arc ?? view.layer)?.removeAllAnimations()
                place.addSubview(view)
                #expect(animation(of: view) != nil)
            }
        }
    }

    @Test func aClickGoesThroughWhatMoves() async throws {
        try await show(parts, size: CGSize(width: 400, height: 300)) { _, host in
            for view in moving(in: host) {
                let middle = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: host.superview)
                let hit = try #require(host.hitTest(middle))
                #expect(!hit.isDescendant(of: view))
            }
        }
    }

    @Test func whatMovesTakesTheRoomOfWhatIsStill() {
        func sizes(_ reduceMotion: Bool) -> [CGSize] {
            let views: [AnyView] = [
                AnyView(ControlRoomAvatar(agent: .claudeCode, state: .live(.working))), AnyView(ControlRoomAvatar(agent: .claudeCode, state: .live(.waiting))),
                AnyView(ControlRoomWorkingDots()), AnyView(ControlRoomWorkingDots(size: 6)), AnyView(parts),
            ]
            return views.map { ControlRoomHosting.size(of: $0.environment(\._accessibilityReduceMotion, reduceMotion)) }
        }
        #expect(sizes(false) == sizes(true))
    }

    @Test func theArcFollowsTheWindowsAppearance() async throws {
        try await show(ControlRoomRing(status: .working, lineWidth: 2).frame(width: 30, height: 30), size: CGSize(width: 100, height: 100)) { window, host in
            let view = try #require(moving(in: host).first as? ControlRoomTurningView)
            var colors: [CGColor] = []
            for name in [NSAppearance.Name.aqua, .darkAqua] {
                window.appearance = NSAppearance(named: name)
                await turn(for: 0.3)
                colors.append(try #require(view.arc.strokeColor))
            }
            #expect(colors[0] != colors[1])
            #expect(animation(of: view) != nil)
        }
    }
}
