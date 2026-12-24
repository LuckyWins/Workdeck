import AppKit
import SwiftUI

/// The bar's and its list's measures and colors: artboards 0W and 0W′.
nonisolated enum ControlRoomLoadMetrics {
    static let height: CGFloat = 30
    static let padding: CGFloat = 14
    static let tile: CGFloat = 15
    /// "100%" is 34 pt, the artboard's 32 cut it.
    static let percent: CGFloat = 36
    static let bar = CGSize(width: 2, height: 16)
    static let barGap: CGFloat = 1

    static let gray = color((0x98, 0x98, 0x9D), light: (0x6E, 0x6E, 0x73))
    static let text = color((0xEC, 0xEC, 0xEE), light: (0x1D, 0x1D, 0x1F))
    static let orange = color((0xFF, 0x9F, 0x0A), light: (0xB2, 0x5E, 0x00))
    /// The light one is not drawn there: the red the window has for text.
    static let red = NSColor(name: nil) { ControlRoomPaneMetrics.isDark($0) ? rgb(0xFF, 0x69, 0x61) : ControlRoomTextColor.resolved(.systemRed, in: $0) }
    static let line = color((0x2E, 0x2F, 0x35), light: (0xD2, 0xD2, 0xD7))
    /// A program's tile, and the bars that color nothing.
    static let programTile = color((0x48, 0x48, 0x4E), light: (0xC7, 0xC7, 0xCC))
    static let quietBar = NSColor(name: nil) { ControlRoomPaneMetrics.isDark($0) ? NSColor(white: 1, alpha: 0.32) : NSColor(white: 0, alpha: 0.25) }
    static let hover = NSColor(name: nil) { ControlRoomPaneMetrics.isDark($0) ? NSColor(white: 1, alpha: 0.08) : NSColor(white: 0, alpha: 0.06) }

    static let calmBackground = color((0x1B, 0x1C, 0x20), light: (0xF6, 0xF6, 0xF7))
    static let highBackground = color((0x2A, 0x23, 0x18), light: (0xFB, 0xEB, 0xD3))
    static let criticalBackground = color((0x33, 0x20, 0x1F), light: (0xFB, 0xE0, 0xDD))

    static func hue(_ level: LoadState.Level) -> Color {
        switch level {
        case .calm: Color(nsColor: gray)
        case .high: Color(nsColor: orange)
        case .critical: Color(nsColor: red)
        }
    }

    static func background(_ level: LoadState.Level) -> Color {
        switch level {
        case .calm: Color(nsColor: calmBackground)
        case .high: Color(nsColor: highBackground)
        case .critical: Color(nsColor: criticalBackground)
        }
    }

    static func color(_ dark: (Int, Int, Int), light: (Int, Int, Int)) -> NSColor {
        NSColor(name: nil) { ControlRoomPaneMetrics.isDark($0) ? rgb(dark.0, dark.1, dark.2) : rgb(light.0, light.1, light.2) }
    }

    private static func rgb(_ red: Int, _ green: Int, _ blue: Int) -> NSColor { ControlRoomPaneMetrics.rgb(red, green, blue) }
}

/// One chat or program as the bar and the list draw it. Titles are for the eyes only.
struct ControlRoomLoadItem: Identifiable, LoadUntold {
    let row: LoadRow
    let name: String
    /// Set for a chat: a click goes there.
    let chat: String?
    let project: String?
    /// The pane a chat is in, from 0.
    let slot: Int?
    /// It ended while the list held its rows: nowhere to go, and nothing to tell.
    let isGone: Bool

    var id: LoadRow.ID { row.id }

    /// `nil` for a chat that ended since the reading. One that ended in a held list keeps `known`, the name it had.
    init?(
        _ row: LoadRow, controller: ControlRoomController, grid: ControlRoomGridController, isGone: Bool = false,
        known: (project: String, title: String?)? = nil
    ) {
        self.row = row
        switch row.owner {
        case let .chat(id):
            let live = controller.loadName(of: id)
            guard let chat = live ?? known else { return nil }
            name = ControlRoomText.chat(project: chat.project, title: ControlRoomText.chatName(chat.title))
            self.isGone = isGone || live == nil
            (self.chat, project) = (self.isGone ? nil : id, chat.project)
            slot = Self.slot(of: id, controller: controller, grid: grid)
        case let .program(program): (name, chat, project, slot, self.isGone) = (program, nil, nil, nil, isGone)
        case .others: (name, chat, project, slot, self.isGone) = (ControlRoomText.loadOthers, nil, nil, nil, isGone)
        }
    }

    /// Picks the chat in the list, its Mac unfolded, and gives its pane the keyboard, unless the zoom hides it; nothing
    /// opens or moves. A chat that ended meanwhile is nowhere to go.
    static func go(to id: String, load: LoadModel, controller: ControlRoomController, grid: ControlRoomGridController) {
        guard controller.loadName(of: id) != nil else { return }
        load.closeList()
        if controller.listedLive.contains(where: { $0.id == id }) {
            grid.unfold(partOf: id)
            controller.filter.chat = id
        }
        if let slot = slot(of: id, controller: controller, grid: grid), grid.zoomedSlot == nil || grid.zoomedSlot == slot { grid.focus(slot) }
    }

    private static func slot(of id: String, controller: ControlRoomController, grid: ControlRoomGridController) -> Int? {
        grid.paneNumbers.first { controller.tmuxChats[$0.key]?.chat.sessionID == id }?.value
    }
}

/// The whole Mac's load at the bottom of the window (load bar spec §1–§3): gray while all is well; colored, it also says who
/// loads it most. None of it takes the keyboard.
struct ControlRoomLoadBar: View {
    let load: LoadModel
    let controller: ControlRoomController
    let grid: ControlRoomGridController
    /// Tells VoiceOver.
    var say: (String) -> Void = { AccessibilityNotification.Announcement($0).post() }

    /// The words, "Mostly" and the swap have no room.
    @State private var isNarrow = false

    private typealias Metrics = ControlRoomLoadMetrics

    var body: some View {
        let state = load.state
        let most = state.most.flatMap { ControlRoomLoadItem($0, controller: controller, grid: grid) }
        let value = most.map { state.reason == .memory ? ControlRoomText.loadGigabytes($0.row.memory) : ControlRoomText.loadPercent($0.row.processor) } ?? ""
        let sentence = ControlRoomText.loadSentence(state, most: most.map { "\($0.name), \(value)" })
        HStack(spacing: isNarrow ? 12 : 18) {
            numbers(state)
                .fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(sentence)
            Spacer(minLength: 0)
            if let most {
                mostly(most, value: value)
            }
            Button(action: load.toggleList) {
                Text(verbatim: (isNarrow ? "" : ControlRoomText.loadWhatRuns + " ") + (load.isListOpen ? "▾" : "▴"))
            }
            .buttonStyle(ControlRoomLoadButtonStyle())
            .fixedSize()
            .help(ControlRoomText.loadListTitle)
            .accessibilityLabel(ControlRoomText.loadWhatRuns)
            .accessibilityValue(load.isListOpen ? ControlRoomText.loadListOpen : ControlRoomText.loadListClosed)
        }
        .font(.system(size: 11.5))
        .foregroundStyle(Color(nsColor: Metrics.gray))
        .lineLimit(1)
        .padding(.horizontal, Metrics.padding)
        .frame(maxWidth: .infinity)
        .frame(height: Metrics.height)
        .background { Metrics.background(state.level) }
        .overlay(alignment: .top) { Color(nsColor: Metrics.line).frame(height: 1) }
        .overlay { ControlRoomPickerScrim(grid: grid) }
        .onGeometryChange(for: Bool.self) { [railBelow = ControlRoomWindow.railBelow] in $0.size.width < railBelow } action: { isNarrow = $0 }
        // Not each new number; and a window that goes is no news.
        .onChange(of: state.level) {
            if load.isShown { say(sentence) }
        }
    }

    @ViewBuilder
    private func numbers(_ state: LoadState) -> some View {
        HStack(spacing: isNarrow ? 12 : 18) {
            HStack(spacing: 7) {
                Image(systemName: "cpu")
                if !isNarrow { Text(ControlRoomText.loadProcessor) }
                Text(ControlRoomText.loadPercent(state.processor))
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .frame(width: Metrics.percent, alignment: .trailing)
                ControlRoomLoadGraph(bars: state.graph, isColored: state.processorLevel > .calm)
            }
            .foregroundStyle(Metrics.hue(state.processorLevel))
            HStack(spacing: 7) {
                Image(systemName: "memorychip")
                if !isNarrow { Text(ControlRoomText.loadMemory) }
                Text(ControlRoomText.loadPressure(state.pressure)).fontWeight(.semibold)
            }
            .foregroundStyle(Metrics.hue(state.memoryLevel))
            if !isNarrow {
                Text(ControlRoomText.loadSwap(state.swap))
                    .monospacedDigit()
                    .foregroundStyle(Metrics.hue(state.memoryLevel))
            }
        }
    }

    @ViewBuilder
    private func mostly(_ most: ControlRoomLoadItem, value: String) -> some View {
        let label = HStack(spacing: 7) {
            if !isNarrow { Text(ControlRoomText.loadMostly) }
            if let slot = most.slot, let project = most.project {
                ControlRoomLoadTile(slot: slot, color: RepositoryColor.color(for: project), size: Metrics.tile)
            }
            Text(most.name).foregroundStyle(Color(nsColor: Metrics.text)).truncationMode(.middle)
            Text(value).monospacedDigit().fixedSize()
        }
        if let chat = most.chat {
            Button { ControlRoomLoadItem.go(to: chat, load: load, controller: controller, grid: grid) } label: { label }
                .buttonStyle(ControlRoomLoadButtonStyle())
                .help(most.name)
        } else {
            label.padding(ControlRoomLoadButtonStyle.insets)
        }
    }
}

/// Four minutes of the processor, the newest at the right; it fills from there.
struct ControlRoomLoadGraph: View {
    let bars: [Double]
    let isColored: Bool

    private typealias Metrics = ControlRoomLoadMetrics
    static let width = CGFloat(LoadState.graphBars) * (Metrics.bar.width + Metrics.barGap) - Metrics.barGap

    var body: some View {
        HStack(alignment: .bottom, spacing: Metrics.barGap) {
            ForEach(bars.indices, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1)
                    .fill(isColored && bars[index] >= LoadState.highProcessor ? Color(nsColor: Metrics.orange) : Color(nsColor: Metrics.quietBar))
                    .frame(width: Metrics.bar.width, height: max(2, (bars[index] * Metrics.bar.height).rounded()))
            }
        }
        .frame(width: Self.width, height: Metrics.bar.height, alignment: .bottomTrailing)
    }
}

/// A chat's pane number on its repository's color; without a pane or a chat, the color alone.
struct ControlRoomLoadTile: View {
    let slot: Int?
    let color: Color
    let size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(color)
            .frame(width: size, height: size)
            .overlay {
                if let slot {
                    Text(verbatim: "\(slot + 1)").font(.system(size: size * 0.6, weight: .bold)).foregroundStyle(.white)
                }
            }
            .accessibilityHidden(true)
    }
}

/// A soft fill under the pointer. Plain SwiftUI, as `ControlRoomHeaderButtonStyle`: an AppKit-backed button would take the
/// keyboard from a pane.
struct ControlRoomLoadButtonStyle: ButtonStyle {
    static let insets = EdgeInsets(top: 3, leading: 7, bottom: 3, trailing: 7)

    var insets = Self.insets
    var radius: CGFloat = 7

    func makeBody(configuration: Configuration) -> some View { Fill(configuration: configuration, insets: insets, radius: radius) }

    private struct Fill: View {
        let configuration: Configuration
        let insets: EdgeInsets
        let radius: CGFloat
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .padding(insets)
                .background {
                    if isHovered || configuration.isPressed {
                        RoundedRectangle(cornerRadius: radius).fill(Color(nsColor: ControlRoomLoadMetrics.hover))
                    }
                }
                .contentShape(Rectangle())
                .onHover { isHovered = $0 }
        }
    }
}

/// Tells whether the window is to be seen: not closed, minimized or wholly covered.
struct ControlRoomSeen: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> SeenView { SeenView() }
    func updateNSView(_ view: SeenView, context: Context) { view.onChange = onChange }

    final class SeenView: NSView {
        var onChange: (Bool) -> Void = { _ in }
        private var observer: NSObjectProtocol?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observer.map(NotificationCenter.default.removeObserver)
            observer = nil
            if let window {
                observer = NotificationCenter.default.addObserver(
                    forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: nil
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.tell() }
                }
            }
            // Not while SwiftUI is still making its views.
            Task { [weak self] in self?.tell() }
        }

        private func tell() { onChange(window?.occlusionState.contains(.visible) == true) }
    }
}
