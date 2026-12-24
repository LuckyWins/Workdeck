import AppKit
import SwiftUI

/// Opens Settings in the app's place: a test's, which may show no window.
///
/// Equal by who opens it, not by its closure, as `ControlRoomCopy` is.
struct ControlRoomSettingsOpener: Equatable {
    private let opener: ObjectIdentifier
    private let open: () -> Void

    init(opener: ObjectIdentifier, _ open: @escaping () -> Void) {
        self.opener = opener
        self.open = open
    }

    static func == (lhs: ControlRoomSettingsOpener, rhs: ControlRoomSettingsOpener) -> Bool {
        lhs.opener == rhs.opener
    }

    func callAsFunction() {
        open()
    }
}

extension EnvironmentValues {
    /// `nil` opens the app's own Settings window.
    @Entry var controlRoomSettingsOpener: ControlRoomSettingsOpener?
}

/// The shapes and colors of the setup card (artboards 0Y and, on first run, 0E) beside those every card shares: its own on a
/// dark window, on a light one the system's.
nonisolated enum ControlRoomSetupCardMetrics {
    static let width: CGFloat = 600
    /// With the introduction.
    static let firstRunWidth: CGFloat = 720
    static let top: CGFloat = 40
    static let highlightRadius: CGFloat = 12
    static let markSize: CGFloat = 22
    /// Between a section's rows, and its title and the first.
    static let rowSpacing: CGFloat = 14

    /// The three cards' symbols: `#4DA3FF`, `#BF5AF2` and `#30D158`.
    static let chat = ControlRoomDialogCardMetrics.color(0x4D, 0xA3, 0xFF, light: .systemBlue)
    static let grid = ControlRoomDialogCardMetrics.color(0xBF, 0x5A, 0xF2, light: .systemPurple)
    /// Also what is done: `#30D158` with a check in `#101114`; the system green with a white one.
    static let done = ControlRoomDialogCardMetrics.color(0x30, 0xD1, 0x58, light: .systemGreen)
    static let check = ControlRoomDialogCardMetrics.color(0x10, 0x11, 0x14, light: .white)

    /// The space between lines that makes a line of `size` pt text `height` times as tall as its size.
    static func lineSpacing(size: CGFloat, height: CGFloat) -> CGFloat {
        let font = NSFont.systemFont(ofSize: size)
        return max(0, size * height - (font.ascender - font.descender + font.leading))
    }
}

/// The setup card (other Macs clarity spec §6, artboard 0Y) on the shell every card shares: what Control Room needs on this
/// Mac, for its own chats and for seeing it from others, each as it is now, with the button that does it in its row. On first
/// run (dialogs spec §6, artboard 0E) what Control Room is and what it found come first. Return, ⌘↩, Esc and a click on the
/// dim do as its button: they close it, and so does ⌘N, which starts a chat then. The card itself has the keyboard; Tab goes
/// to the rows' buttons, Space presses them, and none closes the card.
struct ControlRoomSetupCard: View {
    let model: SetupModel
    let dialogs: ControlRoomDialogs

    @Environment(\.controlRoomSettingsOpener) private var opener
    @Environment(\.openSettings) private var openSettings

    private typealias Metrics = ControlRoomDialogCardMetrics
    private typealias Card = ControlRoomSetupCardMetrics
    private typealias Words = ControlRoomText

    var body: some View {
        let isFirstRun = model.isFirstRun, rows = model.rows
        ControlRoomDialogCard(
            label: Words.setupTitle, width: isFirstRun ? Card.firstRunWidth : Card.width, top: Card.top, canDismiss: true,
            onCancel: close, onConfirm: close
        ) {
            if isFirstRun {
                introduction
                highlights
                ControlRoomSetupStep(title: Words.welcomeMac, note: Text(verbatim: Words.welcomeFound(model.found)), step: .done)
            }
            header(rows, size: isFirstRun ? 16 : 20)
            section(Words.setupChats, rows.filter { !$0.item.isForOtherMacs })
            section(Words.setupOthers, rows.filter(\.item.isForOtherMacs))
        } buttons: {
            HStack(spacing: 10) {
                Text(verbatim: isFirstRun ? Words.welcomePrivacy : Words.setupAgain)
                    .font(.system(size: isFirstRun ? 11.5 : 12))
                    .lineSpacing(ControlRoomCloseCardMetrics.lineSpacing(size: 11.5))
                    .foregroundStyle(Color(nsColor: Metrics.note))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ControlRoomCardButton(title: isFirstRun ? Words.welcomeOpen : Words.setupDone, kind: isFirstRun ? .main : .plain, action: close)
            }
        }
        .background { ControlRoomSetupSight(onSeen: model.seen).allowsHitTesting(false) }
    }

    /// Answered, it was seen, whatever the window said.
    private func close() {
        model.seen()
        dialogs.close()
    }

    private func act(on row: SetupRow) {
        guard model.act(on: row.item) else { return }
        // The review waits in Settings, as it does after the popover's switch.
        if let opener {
            opener()
        } else {
            openSettings()
            NSApp.activate()
        }
    }

    // MARK: Its rows

    private func header(_ rows: [SetupRow], size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: Words.setupTitle)
                .font(.system(size: size, weight: .bold))
                .foregroundStyle(Color(nsColor: Metrics.text))
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: Words.setupLeft(model.left, of: rows.count, isAllSet: model.isAllSet))
                .font(.system(size: 13))
                .foregroundStyle(Color(nsColor: Metrics.note))
        }
    }

    private func section(_ title: String, _ rows: [SetupRow]) -> some View {
        VStack(alignment: .leading, spacing: Card.rowSpacing) {
            Text(verbatim: title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(nsColor: Metrics.note))
                .accessibilityAddTraits(.isHeader)
            ForEach(rows, id: \.item) { row in
                ControlRoomSetupStep(
                    title: Words.setupName(row.item), note: note(of: row), step: row.step, button: Words.setupButton(row.step),
                    action: { act(on: row) }
                )
            }
        }
    }

    private func note(of row: SetupRow) -> Text {
        if row.item == .launchAtLogin, row.step == .turnOn, let problem = model.launchProblem { return Text(verbatim: problem) }
        if row.step == .connect, let problem = model.connectProblem(of: row.item) { return Text(verbatim: problem) }
        if row.step == .installTmux, model.terminalFailed { return Text(verbatim: Words.setupTerminalFailed) }
        let note = Words.setupNote(row, userName: model.userName, isRemoteLoginOn: model.isRemoteLoginOn)
        guard row.step == .installing || row.step == .stillInstalling, let command = note.range(of: Words.setupInstallCommand) else { return Text(verbatim: note) }
        let code = Text(verbatim: Words.setupInstallCommand).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Color(nsColor: Metrics.text))
        return Text("\(Text(verbatim: String(note[..<command.lowerBound])))\(code)")
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: Words.welcomeNew.uppercased())
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(nsColor: ControlRoomChoiceMetrics.link))
                .accessibilityLabel(Words.welcomeNew)
            Text(verbatim: Words.title)
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(Color(nsColor: Metrics.text))
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: Words.welcomeSubtitle)
                .font(.system(size: 14))
                .foregroundStyle(Color(nsColor: ControlRoomCloseCardMetrics.message))
        }
    }

    private var highlights: some View {
        HStack(alignment: .top, spacing: 10) {
            highlight("number", Card.chat, Words.welcomeChat, Words.welcomeChatNote)
            highlight("square.grid.2x2.fill", Card.grid, Words.welcomeGrid, Words.welcomeGridNote)
            highlight("play.fill", Card.done, Words.welcomeRuns, Words.welcomeRunsNote, isComing: true)
        }
        // As tall as the tallest, not as the card.
        .fixedSize(horizontal: false, vertical: true)
    }

    private func highlight(_ symbol: String, _ color: NSColor, _ title: String, _ note: String, isComing: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color(nsColor: color))
                    .frame(height: 22)
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                if isComing {
                    Text(verbatim: Words.newChatComingSoon)
                        .font(.system(size: 11))
                        .foregroundStyle(Color(nsColor: Metrics.note))
                }
            }
            Text(verbatim: title)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Color(nsColor: Metrics.text))
            Text(verbatim: note)
                .font(.system(size: 12))
                .lineSpacing(Card.lineSpacing(size: 12, height: 1.45))
                .foregroundStyle(Color(nsColor: Metrics.note))
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: Card.highlightRadius, style: .continuous).fill(Color(nsColor: Metrics.box)))
        .opacity(isComing ? ControlRoomChoiceMetrics.dimmed : 1)
        .accessibilityElement(children: .combine)
    }
}

/// A row of the setup card, and of what an added Mac has: whether it is done, what it is and how it stands, and the button that does it.
struct ControlRoomSetupStep: View {
    let title: String
    /// `nil` for a title that says it all.
    let note: Text?
    let step: SetupStep
    /// `nil` when there is nothing to press.
    var button: String?
    var action: () -> Void = {}

    @State private var hasKeyboard = false

    private typealias Metrics = ControlRoomDialogCardMetrics
    private typealias Card = ControlRoomSetupCardMetrics

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                mark.accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(Color(nsColor: Metrics.text))
                    note?
                        .font(.system(size: 12))
                        .lineSpacing(Card.lineSpacing(size: 12, height: 1.4))
                        .foregroundStyle(Color(nsColor: Metrics.note))
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
            .accessibilityValue(ControlRoomText.setupState(step))
            if let button {
                ControlRoomCardButton(title: button, kind: isMain ? .main : .plain, isSmall: true, action: action)
                    .accessibilityHidden(true)
                    .modifier(ControlRoomChoiceFocus(isOn: hasKeyboard, radius: Metrics.buttonRadius))
                    .overlay {
                        ControlRoomCardStop(label: "\(button), \(title)", onFocusChange: { hasKeyboard = $0 }, action: action)
                    }
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: ControlRoomChoiceMetrics.radius, style: .continuous).fill(Color(nsColor: Metrics.box)))
    }

    private var isMain: Bool { ![.installing, .stillInstalling, .needsBrew].contains(step) }

    private var mark: some View {
        ZStack {
            switch step {
            case .done:
                Circle().fill(Color(nsColor: Card.done))
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color(nsColor: Card.check))
            case .unknown:
                Circle().strokeBorder(Color(nsColor: ControlRoomLimitCardMetrics.caption), lineWidth: 1.5)
            default:
                Circle().strokeBorder(Color(nsColor: ControlRoomChoiceMetrics.high), lineWidth: 1.5)
                Text(verbatim: "!")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color(nsColor: ControlRoomChoiceMetrics.high))
            }
        }
        .frame(width: Card.markSize, height: Card.markSize)
    }
}

/// Lies behind the setup card and says when it is on screen: its window visible, not only made or ordered in under others,
/// on another Space or a dark display.
private struct ControlRoomSetupSight: NSViewRepresentable {
    let onSeen: () -> Void

    final class Sight: NSView {
        var onSeen: (() -> Void)?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            NotificationCenter.default.addObserver(
                self, selector: #selector(look), name: NSWindow.didChangeOcclusionStateNotification, object: window
            )
            look()
        }

        @objc private func look() {
            if window?.occlusionState.contains(.visible) == true { onSeen?() }
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }

    func makeNSView(context: Context) -> Sight {
        let sight = Sight()
        sight.setAccessibilityElement(false)
        sight.onSeen = onSeen
        return sight
    }

    func updateNSView(_ sight: Sight, context: Context) {
        sight.onSeen = onSeen
    }
}
