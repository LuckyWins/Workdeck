import AppKit
import SwiftUI

/// How a Mac's chats fold: they come from under its heading and go back there in one piece, and what stands under them moves with
/// them. A `List` puts a section's header and its rows in by calls of their own, each with an animation of its own, so some rows
/// came from above and some from below (the user, 2026-12-25). Here the list changes at once and Core Animation moves its rows.
@MainActor
final class ControlRoomFoldMotion {
    static let key = "fold"
    /// Rows past the window's end are made too, as far as this, so that they are seen coming and going.
    private static let reach: CGFloat = 1200

    /// In the heading's row.
    fileprivate weak var anchor: NSView?

    /// Where a row is, from the top of what the list shows.
    private struct Place {
        let minY: CGFloat
        let maxY: CGFloat
    }

    /// `change` folds or unfolds the heading's chats.
    func run(isAnimated: Bool, _ change: @escaping () -> Void) {
        guard isAnimated, let anchor, let table = Self.table(of: anchor), let scroll = table.enclosingScrollView else { return change() }
        let heading = table.row(for: anchor)
        guard heading >= 0 else { return change() }
        Self.prepare(table)
        let before = Self.places(in: table)
        let picture = Self.picture(of: table, from: table.rect(ofRow: heading).maxY)
        change()
        // The list has its new rows once SwiftUI laid it out. The run loop's own blocks come before it draws; the main queue's may
        // come after, and the rows would show in their new places for a frame.
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated {
            table.window?.contentView?.layoutSubtreeIfNeeded()
            Self.prepare(table)
            let after = Self.places(in: table)
            let count = after.count - before.count
            guard count != 0, heading < min(before.count, after.count) else { return }
            // What the change took or gave, by the first row under it, else by its own rows.
            let (longer, last) = (count > 0 ? after : before, heading + abs(count))
            guard last < longer.count else { return }
            let height = longer[last].maxY - longer[heading].maxY
            for row in after.indices where row > heading {
                guard let view = table.rowView(atRow: row, makeIfNecessary: false), !Self.keepsToTheBottom(view) else { continue }
                if count > 0, row <= last {
                    Self.come(view, by: height, under: table.rect(ofRow: heading).maxY, in: table)
                } else {
                    Self.move(view.layer, by: before[row - count].minY - after[row].minY)
                }
            }
            if count < 0, let picture {
                Leaving.show(picture, height: height, in: scroll, over: table, from: table.rect(ofRow: heading).maxY)
            }
        } }
    }

    /// "Add a Mac" stands at the window's bottom by itself.
    private static func keepsToTheBottom(_ row: NSView) -> Bool {
        row is ControlRoomListPlace.Probe || row.subviews.contains(where: keepsToTheBottom)
    }

    private static func table(of view: NSView) -> NSTableView? {
        sequence(first: view, next: \.superview).lazy.compactMap { $0 as? NSTableView }.first
    }

    private static func prepare(_ table: NSTableView) {
        var rect = table.visibleRect
        rect.size.height += reach
        table.prepareContent(in: rect.intersection(table.bounds))
        table.layoutSubtreeIfNeeded()
    }

    private static func places(in table: NSTableView) -> [Place] {
        let top = table.visibleRect.minY
        return (0..<table.numberOfRows).map { row in
            let rect = table.rect(ofRow: row)
            return Place(minY: rect.minY - top, maxY: rect.maxY - top)
        }
    }

    /// From `distance` over its place.
    private static func move(_ layer: CALayer?, by distance: CGFloat) {
        guard let layer, abs(distance) > 0.5 else { return }
        let animation = CABasicAnimation(keyPath: "transform.translation.y")
        animation.fromValue = distance
        animation.toValue = CGFloat(0)
        animation.isAdditive = true
        animation.duration = ControlRoomMotion.changeDuration
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(animation, forKey: key)
    }

    /// A new row: from `height` over its place, unseen as long as it is over `edge`, the heading's end.
    private static func come(_ view: NSView, by height: CGFloat, under edge: CGFloat, in table: NSTableView) {
        guard let layer = view.layer else { return }
        let mask = CALayer()
        mask.backgroundColor = .black
        // It stands still in the list while the row moves under it.
        let top = view.convert(CGPoint(x: 0, y: edge), from: table).y
        mask.frame = CGRect(x: -view.bounds.width, y: top, width: view.bounds.width * 3, height: view.bounds.height - top + height)
        layer.mask = mask
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak layer] in
            // A second click may have given it another.
            if layer?.mask === mask { layer?.mask = nil }
        }
        move(layer, by: -height)
        move(mask, by: height)
        CATransaction.commit()
    }

    /// The list from `top` to the window's end as it is drawn now.
    private static func picture(of table: NSTableView, from top: CGFloat) -> NSImage? {
        var rect = table.visibleRect
        rect.size.height = rect.maxY - max(top, rect.minY)
        rect.origin.y = max(top, rect.minY)
        guard rect.height > 1, rect.width > 1, let bitmap = table.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        table.cacheDisplay(in: rect, to: bitmap)
        let image = NSImage(size: rect.size)
        image.addRepresentation(bitmap)
        return image
    }

    /// The rows that left the list, as they looked, on their way up under the heading. It takes no click.
    final class Leaving: NSView {
        let picture = CALayer()

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        fileprivate static func show(_ image: NSImage, height: CGFloat, in scroll: NSScrollView, over table: NSTableView, from top: CGFloat) {
            let height = min(height, image.size.height)
            let view = Leaving(frame: scroll.convert(CGRect(x: table.visibleRect.minX, y: top, width: image.size.width, height: height), from: table))
            view.wantsLayer = true
            view.layer?.masksToBounds = true
            view.setAccessibilityElement(false)
            // Its top: the rest of the picture is of rows that are still there.
            view.picture.contents = image
            view.picture.contentsGravity = .resize
            view.picture.contentsRect = CGRect(x: 0, y: 0, width: 1, height: height / image.size.height)
            view.picture.frame = CGRect(x: 0, y: -height, width: image.size.width, height: height)
            view.layer?.addSublayer(view.picture)
            scroll.addSubview(view)
            CATransaction.begin()
            CATransaction.setCompletionBlock { view.removeFromSuperview() }
            ControlRoomFoldMotion.move(view.picture, by: height)
            CATransaction.commit()
        }
    }
}

/// Tells the motion which row of the list the heading is in.
struct ControlRoomFoldAnchor: NSViewRepresentable {
    let motion: ControlRoomFoldMotion

    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { motion.anchor = view }
}
