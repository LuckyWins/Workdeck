import AppKit
import SwiftUI

/// Opens Activity Monitor; tests give their own.
struct ControlRoomActivityMonitor {
    let open: () -> Void

    static let app = ControlRoomActivityMonitor {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }
}

extension EnvironmentValues {
    @Entry var controlRoomActivityMonitor: ControlRoomActivityMonitor = .app
}

/// What the chats in the open list are called: one that ends while its row is held is known nowhere else. In memory only.
private final class ControlRoomLoadKnownNames {
    var names: [String: (project: String, title: String?)] = [:]
}

/// "What runs", open over the bar's right end (load bar spec §4). Not a popover, which would take the keyboard from a pane.
struct ControlRoomLoadListLayer: View {
    let load: LoadModel
    let controller: ControlRoomController
    let grid: ControlRoomGridController
    @Environment(\.controlRoomActivityMonitor) private var activityMonitor
    @State private var known = ControlRoomLoadKnownNames()

    var body: some View {
        Group {
            if load.isListOpen {
                ControlRoomLoadListHolder(
                    content: ControlRoomLoadList(
                        items: items,
                        reason: load.state.reason, hue: ControlRoomLoadMetrics.hue(load.state.level),
                        onPick: { ControlRoomLoadItem.go(to: $0, load: load, controller: controller, grid: grid) },
                        onActivityMonitor: {
                            load.closeList()
                            activityMonitor.open()
                        }
                    ),
                    load: load
                )
            }
        }
        .ignoresSafeArea()
        // What dims the window has its keys and clicks.
        .onChange(of: grid.pickerSlot != nil || grid.showsCard) { if $1 { load.closeList() } }
        .onChange(of: load.isListOpen) { if !$1 { known.names = [:] } }
    }

    private var items: [ControlRoomLoadItem] {
        load.listRows.compactMap { row in
            var name: (project: String, title: String?)?
            if case let .chat(id) = row.owner {
                name = controller.loadName(of: id) ?? (load.holdsRows ? known.names[id] : nil)
                known.names[id] = name
            }
            return ControlRoomLoadItem(row, controller: controller, grid: grid, isGone: load.goneRows.contains(row.id), known: name)
        }
    }
}

struct ControlRoomLoadList: View {
    let items: [ControlRoomLoadItem]
    let reason: LoadState.Reason?
    let hue: Color
    let onPick: (String) -> Void
    let onActivityMonitor: () -> Void

    static let width: CGFloat = 430
    private static let column: CGFloat = 72
    /// Two lines: a second one that comes or goes moves no row.
    private static let rowHeight: CGFloat = 28
    private static let rowInsets = EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
    private static let background = ControlRoomLoadMetrics.color((0x26, 0x27, 0x2C), light: (0xFB, 0xFB, 0xFB))
    private static let border = ControlRoomLoadMetrics.color((0x48, 0x48, 0x4E), light: (0xD2, 0xD2, 0xD7))
    private typealias Metrics = ControlRoomLoadMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(ControlRoomText.loadListTitle)
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(Color(nsColor: Metrics.text))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(ControlRoomText.loadProcessor).frame(width: Self.column, alignment: .trailing)
                Text(ControlRoomText.loadMemory).frame(width: Self.column, alignment: .trailing)
            }
            .font(.system(size: 11))
            .foregroundStyle(Color(nsColor: Metrics.gray))
            .padding(EdgeInsets(top: 0, leading: 8, bottom: 6, trailing: 8))
            ForEach(items) { item in
                if let chat = item.chat {
                    Button { onPick(chat) } label: { row(item) }
                        .buttonStyle(ControlRoomLoadButtonStyle(insets: Self.rowInsets, radius: 8))
                } else {
                    row(item).padding(Self.rowInsets)
                }
            }
            Color(nsColor: Self.border).frame(height: 1).padding(EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8))
            Button(action: onActivityMonitor) {
                Text(ControlRoomText.loadActivityMonitor).frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(ControlRoomLoadButtonStyle(insets: Self.rowInsets, radius: 8))
        }
        .font(.system(size: 12))
        .foregroundStyle(Color(nsColor: Metrics.text))
        .lineLimit(1)
        .padding(EdgeInsets(top: 10, leading: 8, bottom: 8, trailing: 8))
        .frame(width: Self.width)
        .background(Color(nsColor: Self.background), in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(nsColor: Self.border)) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ControlRoomText.loadListTitle)
    }

    private func row(_ item: ControlRoomLoadItem) -> some View {
        let isFirst = item.id == items.first?.id
        let detail = ControlRoomText.loadDetail(item.row, by: reason)
        return HStack(spacing: 8) {
            ControlRoomLoadTile(
                slot: item.slot, color: item.project.map(RepositoryColor.color) ?? Color(nsColor: Metrics.programTile), size: ControlRoomPaneMetrics.slotSquare
            )
            VStack(alignment: .leading, spacing: 0) {
                Text(item.name).truncationMode(.middle)
                if !detail.isEmpty {
                    Text(detail).font(.system(size: 10.5)).foregroundStyle(Color(nsColor: Metrics.gray))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 0) {
                Text(ControlRoomText.loadPercent(item.isGone ? nil : item.row.processor))
                    .foregroundStyle(isFirst && reason == .processor ? hue : Color(nsColor: Metrics.text))
                    .frame(width: Self.column, alignment: .trailing)
                Text(item.row.memory.map { ControlRoomText.loadGigabytes(item.isGone ? nil : $0) } ?? "")
                    .foregroundStyle(isFirst && reason == .memory ? hue : Color(nsColor: Metrics.text))
                    .frame(width: Self.column, alignment: .trailing)
            }
            .monospacedDigit()
        }
        .frame(height: item.row.owner == .others ? nil : Self.rowHeight)
        .opacity(item.isGone ? 0.45 : 1)
        .accessibilityElement(children: .combine)
    }
}

private struct ControlRoomLoadListHolder: NSViewRepresentable {
    let content: ControlRoomLoadList
    let load: LoadModel

    func makeNSView(context: Context) -> ControlRoomLoadListView { ControlRoomLoadListView(content: content, load: load) }

    func updateNSView(_ view: ControlRoomLoadListView, context: Context) {
        view.host.rootView = content
        view.needsLayout = true
    }
}

/// Lies over the whole window, whose terminals are AppKit views: a click beside the list closes it and goes no further, on
/// the bar's own button too. The list has the pointer, its arrow and its wheel, never the keyboard.
final class ControlRoomLoadListView: NSView {
    final class Host: NSHostingView<ControlRoomLoadList> {
        override var acceptsFirstResponder: Bool { false }
        override var mouseDownCanMoveWindow: Bool { false }
    }

    let host: Host
    private let load: LoadModel
    private var passesWheel = false

    init(content: ControlRoomLoadList, load: LoadModel) {
        host = Host(rootView: content)
        self.load = load
        super.init(frame: .zero)
        host.wantsLayer = true
        host.shadow = {
            let shadow = NSShadow()
            shadow.shadowColor = .black.withAlphaComponent(0.55)
            shadow.shadowOffset = CGSize(width: 0, height: -18)
            shadow.shadowBlurRadius = 50
            return shadow
        }()
        addSubview(host)
        host.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func layout() {
        super.layout()
        let size = host.fittingSize
        host.frame = CGRect(x: bounds.maxX - 10 - size.width, y: bounds.maxY - ControlRoomLoadMetrics.height - 8 - size.height, width: size.width, height: size.height)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { passesWheel ? nil : super.hitTest(point) }

    /// As the list's own buttons do.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { closeUnlessInside(event) }
    override func rightMouseDown(with event: NSEvent) { closeUnlessInside(event) }
    override func otherMouseDown(with event: NSEvent) { closeUnlessInside(event) }

    private func isInside(_ event: NSEvent) -> Bool { host.frame.contains(convert(event.locationInWindow, from: nil)) }

    private func closeUnlessInside(_ event: NSEvent) {
        if !isInside(event) { load.closeList() }
    }

    /// Beside the list what lies there scrolls on.
    override func scrollWheel(with event: NSEvent) {
        guard !isInside(event), let root = window?.contentView?.superview else { return }
        passesWheel = true
        defer { passesWheel = false }
        root.hitTest(root.convert(event.locationInWindow, from: nil))?.scrollWheel(with: event)
    }

    override func mouseEntered(with event: NSEvent) { load.holdsRows = true }
    override func mouseExited(with event: NSEvent) { load.holdsRows = false }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }
}
