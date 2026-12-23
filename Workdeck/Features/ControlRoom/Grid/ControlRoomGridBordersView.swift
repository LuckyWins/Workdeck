import AppKit
import SwiftUI

/// The borders of a grid, to drag (control room pane sizes spec §2, §3): laid over whatever draws `shape` in the same
/// bounds. It takes the pointer in the gaps only.
struct ControlRoomGridBorders: NSViewRepresentable {
    let shape: ControlRoomGridShape
    let smallest: CGSize
    /// Off, no border takes the pointer or shows, and a drag under way ends.
    let isEnabled: Bool
    let onResize: (ControlRoomGridShape) -> Void
    /// A drag, a double-click or a step is over, whatever ended it.
    let onEnd: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func evening(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.2)
    }

    func makeNSView(context: Context) -> ControlRoomGridBordersView {
        ControlRoomGridBordersView()
    }

    func updateNSView(_ view: ControlRoomGridBordersView, context: Context) {
        let (onResize, evening) = (onResize, Self.evening(reduceMotion: reduceMotion))
        view.onResize = { shape, isEvened in
            if isEvened {
                withAnimation(evening) { onResize(shape) }
            } else {
                onResize(shape)
            }
        }
        view.onEnd = onEnd
        view.show(shape, smallest: smallest, isEnabled: isEnabled)
    }
}

/// One AppKit view for all of a grid's borders, as `ControlRoomBorderGrabView` is for one: it gets the press, the drags
/// and the release in order, and never the keyboard.
final class ControlRoomGridBordersView: NSView {
    /// White 55 % on a dark window, black 45 % on a light one (0U).
    static let lineColor = NSColor(name: nil) { appearance in
        ControlRoomPaneMetrics.isDark(appearance) ? NSColor(white: 1, alpha: 0.55) : NSColor(white: 0, alpha: 0.45)
    }
    /// The dot is white on both; on a light window a faint edge tells it from the panes.
    static let dotEdge = NSColor(name: nil) { appearance in
        ControlRoomPaneMetrics.isDark(appearance) ? .clear : NSColor(white: 0, alpha: 0.3)
    }
    static let dotSize: CGFloat = 10

    /// The shape to show; `true` for a double-click's, which eases.
    var onResize: (ControlRoomGridShape, Bool) -> Void = { _, _ in }
    var onEnd: () -> Void = {}

    private struct Drag {
        let handle: ControlRoomGridHandle
        /// As the grid was at the press: the drag is counted from there.
        let handles: ControlRoomGridHandles
        let start: CGPoint
        let cursor: NSCursor
        /// What was last asked for.
        var shape: ControlRoomGridShape
        var hasMoved = false
    }

    private var shape: ControlRoomGridShape?
    private var smallest = CGSize.zero
    private var isEnabled = false
    /// `nil` while no border can be taken.
    private var handles: ControlRoomGridHandles?
    private var hovered: ControlRoomGridHandle?
    private var drag: Drag?
    private var closing: NSObjectProtocol?
    let line = CAShapeLayer()
    let dot = CAShapeLayer()
    /// Kept by border, so VoiceOver stays on one while it moves.
    private var splitters: [ControlRoomGridBorder: ControlRoomBorderSplitter] = [:]

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        for shown in [line, dot] {
            shown.actions = ["path": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull(), "contentsScale": NSNull()]
            layer?.addSublayer(shown)
        }
        dot.lineWidth = 0.5
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func show(_ shape: ControlRoomGridShape, smallest: CGSize, isEnabled: Bool) {
        guard shape != self.shape || smallest != self.smallest || isEnabled != self.isEnabled else { return }
        // Another grid came under the drag, or something over the borders.
        if let drag, !isEnabled || !shape.hasForm(of: drag.shape) { endDrag() }
        self.shape = shape
        self.smallest = smallest
        self.isEnabled = isEnabled
        refresh()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let isNew = newSize != frame.size
        super.setFrameSize(newSize)
        guard isNew else { return }
        // A drag is counted in the size it began in: hiding the list or the panel would take the border off the pointer.
        endDrag()
        refresh()
    }

    private func refresh() {
        handles = shape.flatMap { isEnabled ? ControlRoomGridHandles(shape: $0, bounds: bounds, smallest: smallest) : nil }
        if drag == nil { refreshPointer() }
        drawMarks()
        refreshSplitters()
    }

    // MARK: The pointer

    /// Only in a gap: everything else is the panes'.
    override func hitTest(_ point: NSPoint) -> NSView? {
        handle(at: superview.map { convert(point, from: $0) } ?? point) == nil ? nil : self
    }

    private func handle(at point: CGPoint) -> ControlRoomGridHandle? { handles?.handle(at: point) }

    private func refreshPointer() {
        if let hovered, handles?.all.contains(where: { $0.handle == hovered }) != true { self.hovered = nil }
        updateTrackingAreas()
        window?.invalidateCursorRects(for: self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        for (handle, area) in handles?.all ?? [] where handle.borders.count == 1 {
            addTrackingArea(NSTrackingArea(
                rect: area, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInKeyWindow], owner: self
            ))
        }
    }

    override func resetCursorRects() {
        for (area, handle) in handles?.pointerAreas ?? [] {
            addCursorRect(area, cursor: cursor(for: handle))
        }
    }

    override func cursorUpdate(with event: NSEvent) { hover(event) }
    override func mouseEntered(with event: NSEvent) { hover(event) }
    override func mouseMoved(with event: NSEvent) { hover(event) }
    override func mouseExited(with event: NSEvent) { hover(event) }

    private func hover(_ event: NSEvent) {
        guard drag == nil else { return }
        hovered = handle(at: convert(event.locationInWindow, from: nil))
        if let hovered { cursor(for: hovered).set() }
        drawMarks()
    }

    private func cursor(for handle: ControlRoomGridHandle) -> NSCursor {
        guard handle.borders.count == 1 else { return Self.fourWay }
        let isBetween = if case .between = handle.borders[0] { true } else { false }
        return isBetween == (shape?.axis == .columns) ? .columnResize : .rowResize
    }

    /// AppKit has no public four-way pointer: the symbol, white with a dark outline as the system's pointers are.
    static let fourWay: NSCursor = {
        let configuration = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        func symbol(_ color: NSColor) -> NSImage? {
            NSImage(systemSymbolName: "arrow.up.and.down.and.arrow.left.and.right", accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration.applying(.init(paletteColors: [color])))
        }
        guard let white = symbol(.white), let black = symbol(.black) else { return .openHand }
        let size = CGSize(width: 20, height: 20)
        let place = CGRect(x: 1, y: 1, width: 18, height: 18)
        let outline: [(CGFloat, CGFloat)] = [(-1, 0), (1, 0), (0, -1), (0, 1), (-0.7, -0.7), (0.7, -0.7), (-0.7, 0.7), (0.7, 0.7)]
        let image = NSImage(size: size, flipped: false) { _ in
            for (x, y) in outline { black.draw(in: place.offsetBy(dx: x, dy: y)) }
            white.draw(in: place)
            return true
        }
        return NSCursor(image: image, hotSpot: CGPoint(x: size.width / 2, y: size.height / 2))
    }()

    // MARK: Dragging

    override func mouseDown(with event: NSEvent) {
        endDrag()
        guard let shape, let handles, let handle = handle(at: convert(event.locationInWindow, from: nil)) else {
            super.mouseDown(with: event)
            return
        }
        if event.clickCount == 2 {
            let evened = handles.evened(handle)
            if evened != shape {
                // The border leaves the pointer.
                hovered = nil
                NSCursor.arrow.set()
                drawMarks()
                onResize(evened, true)
            }
            onEnd()
            return
        }
        let cursor = cursor(for: handle)
        cursor.push()
        drag = Drag(handle: handle, handles: handles, start: event.locationInWindow, cursor: cursor, shape: shape)
        drawMarks()
    }

    override func mouseDragged(with event: NSEvent) {
        guard var drag else { return }
        let place = event.locationInWindow
        // The window's points go up, the grid's down.
        let next = drag.handles.dragged(drag.handle, by: CGSize(width: place.x - drag.start.x, height: drag.start.y - place.y))
        drag.cursor.set()
        guard next != drag.shape else { return }
        drag.shape = next
        drag.hasMoved = true
        self.drag = drag
        onResize(next, false)
    }

    override func mouseUp(with event: NSEvent) {
        guard drag != nil else { return }
        endDrag()
        hover(event)
    }

    /// The release, or whatever comes first: the borders turned off, another grid or size, the view or its window gone.
    /// Only a new press begins another.
    private func endDrag() {
        guard drag != nil else { return }
        drag = nil
        // The pointer may be anywhere by now.
        hovered = nil
        NSCursor.pop()
        // What the pop gives back is the border's own pointer, set as it was pointed at.
        NSCursor.arrow.set()
        refreshPointer()
        drawMarks()
        onEnd()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow !== window else { return }
        endDrag()
        closing.map(NotificationCenter.default.removeObserver)
        // A window that closes keeps its views.
        closing = newWindow.map { window in
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.endDrag() }
            }
        }
    }

    // MARK: What shows

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        scaleMarks()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        scaleMarks()
    }

    /// Layers of our own do not follow the screen by themselves.
    private func scaleMarks() {
        guard let scale = window?.backingScaleFactor else { return }
        line.contentsScale = scale
        dot.contentsScale = scale
    }

    private func drawMarks() {
        let lines = CGMutablePath()
        var knob: CGPath?
        if let handles, let handle = drag?.handle ?? hovered {
            let marks = handles.marks(of: handle)
            var rects = marks.lines
            // Held at the next column's border, the line runs on through it (0U′).
            if drag?.hasMoved == true {
                let inside = handle.borders.filter { if case .inside = $0 { true } else { false } }
                for (cross, _) in handles.all where cross.borders.count == 3 && inside.contains(where: cross.borders.contains) {
                    rects += handles.marks(of: cross).lines.dropFirst()
                }
            }
            // One path with one winding, or the half-clear lines would be brighter where they cross.
            rects.forEach { lines.addRect($0) }
            knob = marks.dot.map {
                CGPath(ellipseIn: CGRect(x: $0.x - Self.dotSize / 2, y: $0.y - Self.dotSize / 2, width: Self.dotSize, height: Self.dotSize), transform: nil)
            }
        }
        line.path = lines.isEmpty ? nil : lines
        dot.path = knob
        colorMarks()
    }

    private func colorMarks() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            line.fillColor = Self.lineColor.cgColor
            dot.fillColor = NSColor.white.cgColor
            dot.strokeColor = Self.dotEdge.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        colorMarks()
    }

    // MARK: VoiceOver

    private func refreshSplitters() {
        guard let shape, let handles else {
            splitters = [:]
            return
        }
        var next: [ControlRoomGridBorder: ControlRoomBorderSplitter] = [:]
        for (handle, area) in handles.all where handle.borders.count == 1 {
            let border = handle.borders[0]
            let splitter = splitters[border] ?? ControlRoomBorderSplitter(border: border, view: self)
            splitter.show(label: shape.label(of: border), percent: handles.position(of: border), area: area)
            next[border] = splitter
        }
        splitters = next
    }

    /// The borders, in their order; the crossings are left out, as the borders do the same.
    override func accessibilityChildren() -> [Any]? {
        (handles?.all ?? []).filter { $0.handle.borders.count == 1 }.compactMap { splitters[$0.handle.borders[0]] }
    }

    fileprivate func step(_ border: ControlRoomGridBorder, by share: Double) -> Bool {
        guard drag == nil, let shape, let next = handles?.moved(border, by: share), next != shape else { return false }
        onResize(next, false)
        onEnd()
        return true
    }
}

/// A border for VoiceOver: how far along it is, in percent, moved by steps of 5 %. AppKit declares its elements for no
/// actor and asks them on the main thread.
private nonisolated final class ControlRoomBorderSplitter: NSAccessibilityElement {
    private let border: ControlRoomGridBorder
    private weak var view: ControlRoomGridBordersView?

    @MainActor init(border: ControlRoomGridBorder, view: ControlRoomGridBordersView) {
        self.border = border
        self.view = view
        super.init()
        setAccessibilityRole(.splitter)
        setAccessibilityParent(view)
        setAccessibilityMinValue(0)
        setAccessibilityMaxValue(100)
    }

    @MainActor func show(label: String, percent: Double, area: CGRect) {
        let value = Int((percent * 100).rounded())
        let hasMoved = (accessibilityValue() as? Int).map { $0 != value } ?? false
        setAccessibilityLabel(label)
        setAccessibilityValue(value)
        setAccessibilityValueDescription("\(value) %")
        setAccessibilityOrientation(area.width > area.height ? .horizontal : .vertical)
        // The view's points go down from its top, an element's up from its parent's bottom.
        setAccessibilityFrameInParentSpace(CGRect(
            x: area.minX, y: (view?.bounds.height ?? 0) - area.maxY, width: area.width, height: area.height
        ))
        if hasMoved { NSAccessibility.post(element: self, notification: .valueChanged) }
    }

    override func accessibilityPerformIncrement() -> Bool { step(by: 0.05) }
    override func accessibilityPerformDecrement() -> Bool { step(by: -0.05) }

    private func step(by share: Double) -> Bool {
        let (view, border) = (view, border)
        return MainActor.assumeIsolated { view?.step(border, by: share) ?? false }
    }
}
