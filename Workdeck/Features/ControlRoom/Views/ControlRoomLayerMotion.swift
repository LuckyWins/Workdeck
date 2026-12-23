import AppKit
import SwiftUI

/// How the parts that move on a clock move: Core Animation, outside the app's process. A `TimelineView` drew them
/// before, and each of its frames laid the whole window out again, about a quarter of a core for as long as a chat worked
/// (measured 2026-12-22).
///
/// The animations follow the clock `ControlRoomMotion`'s functions read, so all rings turn together and the dots light up
/// one after another, whenever each was made.
nonisolated enum ControlRoomLayerMotion {
    /// The parts are small and slow: thirty frames a second are plenty.
    static let frameRate = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
    /// How many steps an opacity's curve is drawn in, straight from one to the next.
    static let curveSteps = 24

    /// Runs through `opacity` once per `period`, for good.
    static func fade(period: TimeInterval, opacity: (Date) -> Double) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: "opacity")
        animation.values = (0...curveSteps).map { step in
            opacity(Date(timeIntervalSinceReferenceDate: period * Double(step) / Double(curveSteps)))
        }
        animation.calculationMode = .linear
        repeats(animation, period: period)
        return animation
    }

    /// Goes round once per `period`, clockwise in a layer whose y points up.
    static func turn(period: TimeInterval) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: "transform.rotation.z")
        animation.fromValue = 0
        animation.toValue = -2 * Double.pi
        repeats(animation, period: period)
        return animation
    }

    private static func repeats(_ animation: CAAnimation, period: TimeInterval) {
        animation.duration = period
        animation.repeatCount = .infinity
        animation.preferredFrameRateRange = frameRate
        // Kept while its view is out of a window, as a row scrolled away is.
        animation.isRemovedOnCompletion = false
    }

    /// When, in Core Animation's time, the period that runs at `date` began; `mediaTime` is that time at `date`.
    static func beginning(ofPeriod period: TimeInterval, at date: Date, mediaTime: CFTimeInterval) -> CFTimeInterval {
        let periods = date.timeIntervalSinceReferenceDate / period
        return mediaTime - (periods - periods.rounded(.down)) * period
    }
}

/// `content` as bright as `opacity` says at each moment, over and over once per `period`, while `runs`; else as it is
/// without a clock (`nil`). It takes the room it takes when still.
struct ControlRoomFade<Content: View>: View {
    let runs: Bool
    let period: TimeInterval
    let opacity: (Date?) -> Double
    @ViewBuilder let content: Content

    @Environment(\.controlRoomFrame) private var frame

    var body: some View {
        if runs, frame == nil {
            content
                .hidden()
                .overlay {
                    ControlRoomFadingLayer(period: period, opacity: opacity, content: content)
                }
        } else {
            content
                .opacity(opacity(runs ? frame : nil))
        }
    }
}

/// A working ring's short arc, running around.
struct ControlRoomArc: View {
    let color: Color
    let lineWidth: CGFloat

    @Environment(\.controlRoomFrame) private var frame

    var body: some View {
        if let frame {
            Circle()
                .inset(by: lineWidth / 2)
                .trim(from: 0, to: ControlRoomMotion.arcLength)
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                // `trim` starts at the trailing side; the angle counts from the top.
                .rotationEffect(.degrees(ControlRoomMotion.arcAngle(at: frame) - 90))
        } else {
            ControlRoomTurningLayer(color: color, lineWidth: lineWidth)
        }
    }
}

/// A view Core Animation moves: only seen, so a click goes to what is under it.
class ControlRoomMovingView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = false
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            move()
        }
    }

    /// Sets the view in motion; called each time it comes into a window.
    func move() {}

    /// Runs `animation` on `layer`, in step with the clock.
    func run(_ animation: CAAnimation, on layer: CALayer?) {
        guard let layer else { return }
        let begin = ControlRoomLayerMotion.beginning(ofPeriod: animation.duration, at: .now, mediaTime: CACurrentMediaTime())
        animation.beginTime = layer.convertTime(begin, from: nil)
        layer.add(animation, forKey: Self.key)
    }

    static let key = "controlRoomMotion"
}

/// SwiftUI draws the content once; its opacity is Core Animation's.
private struct ControlRoomFadingLayer<Content: View>: NSViewRepresentable {
    let period: TimeInterval
    let opacity: (Date?) -> Double
    let content: Content

    func makeNSView(context: Context) -> ControlRoomFadingView {
        let host = NSHostingView(rootView: drawn(in: context))
        host.sizingOptions = []
        host.safeAreaRegions = []
        let view = ControlRoomFadingView(host: host)
        view.fade = ControlRoomLayerMotion.fade(period: period) { opacity($0) }
        return view
    }

    func updateNSView(_ view: ControlRoomFadingView, context: Context) {
        (view.host as? NSHostingView<AnyView>)?.rootView = drawn(in: context)
    }

    /// The font, the colors and the rest of what is around it, which another hosting view does not get by itself.
    private func drawn(in context: Context) -> AnyView {
        AnyView(content.environment(\.self, context.environment))
    }
}

final class ControlRoomFadingView: ControlRoomMovingView {
    let host: NSView
    var fade: CAAnimation?

    init(host: NSView) {
        self.host = host
        super.init(frame: .zero)
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    override func move() {
        fade.map { run($0, on: layer) }
    }
}

private struct ControlRoomTurningLayer: NSViewRepresentable {
    let color: Color
    let lineWidth: CGFloat

    func makeNSView(context: Context) -> ControlRoomTurningView {
        ControlRoomTurningView()
    }

    func updateNSView(_ view: ControlRoomTurningView, context: Context) {
        view.draw(color.resolve(in: context.environment).cgColor, lineWidth: lineWidth)
    }
}

/// The arc from the top clockwise, a layer of its own that turns around the view's middle.
final class ControlRoomTurningView: ControlRoomMovingView {
    let arc = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        arc.fillColor = nil
        arc.lineCap = .round
        // Nothing of it changes by itself but its turn.
        arc.actions = ["path": NSNull(), "bounds": NSNull(), "position": NSNull(), "strokeColor": NSNull(), "lineWidth": NSNull(), "contentsScale": NSNull()]
        layer?.addSublayer(arc)
    }

    func draw(_ color: CGColor, lineWidth: CGFloat) {
        arc.strokeColor = color
        arc.lineWidth = lineWidth
        needsLayout = true
    }

    override func layout() {
        super.layout()
        arc.bounds = bounds
        arc.position = CGPoint(x: bounds.midX, y: bounds.midY)
        arc.contentsScale = window?.backingScaleFactor ?? 2
        let path = CGMutablePath()
        path.addArc(
            center: CGPoint(x: bounds.midX, y: bounds.midY), radius: max(0, (min(bounds.width, bounds.height) - arc.lineWidth) / 2),
            startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi * ControlRoomMotion.arcLength, clockwise: true
        )
        arc.path = path
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    override func move() {
        run(ControlRoomLayerMotion.turn(period: ControlRoomMotion.arcPeriod), on: arc)
    }
}
