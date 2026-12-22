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

/// The shapes and colors of first run's card (artboard 0E) beside those every card shares: its own on a dark window, on a
/// light one the system's.
nonisolated enum ControlRoomWelcomeCardMetrics {
    static let width: CGFloat = 720
    static let top: CGFloat = 40
    static let highlightRadius: CGFloat = 12
    static let markSize: CGFloat = 22

    /// The three cards' symbols: `#4DA3FF`, `#BF5AF2` and `#30D158`.
    static let chat = ControlRoomDialogCardMetrics.color(0x4D, 0xA3, 0xFF, light: .systemBlue)
    static let grid = ControlRoomDialogCardMetrics.color(0xBF, 0x5A, 0xF2, light: .systemPurple)
    static let runs = ControlRoomDialogCardMetrics.color(0x30, 0xD1, 0x58, light: .systemGreen)
    /// A step that is done: `#30D158` with a check in `#101114`; the system green with a white one.
    static let done = runs
    static let check = ControlRoomDialogCardMetrics.color(0x10, 0x11, 0x14, light: .white)

    /// The space between lines that makes a line of `size` pt text `height` times as tall as its size.
    static func lineSpacing(size: CGFloat, height: CGFloat) -> CGFloat {
        let font = NSFont.systemFont(ofSize: size)
        return max(0, size * height - (font.ascender - font.descender + font.leading))
    }
}

/// First run's card (dialogs spec §6, artboard 0E) on the shell every card shares: what Control Room is, in three cards, the
/// one that waits for other Macs dimmed; then what is ready on this Mac and what is left to turn on, each step's button in its
/// row; over the privacy line and "Open Control Room". Return, ⌘↩, Esc and a click on the dim do as that button: they close
/// it, and so does ⌘N, which starts a chat then. The card itself has the keyboard; Tab goes to the steps' buttons, Space
/// presses them, and none closes the card.
struct ControlRoomWelcomeCard: View {
    let model: WelcomeModel
    let dialogs: ControlRoomDialogs

    @Environment(\.controlRoomSettingsOpener) private var opener
    @Environment(\.openSettings) private var openSettings
    /// Read for its change: tmux may be installed in Terminal while the card is open, and nothing tells of that.
    @Environment(\.appearsActive) private var appearsActive

    private typealias Metrics = ControlRoomDialogCardMetrics
    private typealias Card = ControlRoomWelcomeCardMetrics
    private typealias Words = ControlRoomText

    var body: some View {
        let _ = appearsActive
        ControlRoomDialogCard(
            label: Words.welcomeTitle, width: Card.width, top: Card.top, canDismiss: true, onCancel: close, onConfirm: close
        ) {
            header
            highlights
            steps
        } buttons: {
            HStack(spacing: 10) {
                Text(verbatim: Words.welcomePrivacy)
                    .font(.system(size: 11.5))
                    .lineSpacing(ControlRoomCloseCardMetrics.lineSpacing(size: 11.5))
                    .foregroundStyle(Color(nsColor: Metrics.note))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ControlRoomCardButton(title: Words.welcomeOpen, kind: .main, action: close)
            }
        }
        .background { ControlRoomWelcomeSight(onSeen: model.seen).allowsHitTesting(false) }
    }

    /// Answered, it was seen, whatever the window said.
    private func close() {
        model.seen()
        dialogs.close()
    }

    /// The review waits in Settings, as it does after the popover's switch.
    private func connect() {
        model.reviewHooks()
        if let opener {
            opener()
        } else {
            openSettings()
            NSApp.activate()
        }
    }

    // MARK: Its rows

    private var header: some View {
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
            highlight("play.fill", Card.runs, Words.welcomeRuns, Words.welcomeRunsNote, isComing: true)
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

    private var steps: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: Words.welcomeSteps.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.66)
                .foregroundStyle(Color(nsColor: ControlRoomLimitCardMetrics.caption))
                .accessibilityLabel(Words.welcomeSteps)
                .accessibilityAddTraits(.isHeader)
            ControlRoomWelcomeStep(title: Words.welcomeMac, note: Words.welcomeFound(model.found), isDone: true)
            ControlRoomWelcomeStep(
                title: Words.welcomeTmux, note: model.tmuxNote, isDone: model.runsInTmux,
                button: model.runsInTmux ? nil : Words.welcomeTurnOn, isEnabled: model.canTurnOnTmux, action: model.turnOnTmux
            )
            if model.needsHooks {
                ControlRoomWelcomeStep(
                    title: Words.welcomeHooks, note: Words.welcomeHooksNote, isDone: false, button: Words.welcomeConnect, action: connect
                )
            }
        }
    }
}

/// A step of first run's card: done or not, what it is and why, and the button that does it.
private struct ControlRoomWelcomeStep: View {
    let title: String
    let note: String
    let isDone: Bool
    /// `nil` once there is nothing to press.
    var button: String?
    var isEnabled = true
    var action: () -> Void = {}

    @State private var hasKeyboard = false

    private typealias Metrics = ControlRoomDialogCardMetrics
    private typealias Card = ControlRoomWelcomeCardMetrics

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                mark
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(Color(nsColor: Metrics.text))
                    Text(verbatim: note)
                        .font(.system(size: 12))
                        .foregroundStyle(Color(nsColor: Metrics.note))
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title), \(note)")
            .accessibilityValue(isDone ? "done" : "not done")
            if let button {
                ControlRoomCardButton(title: button, isSmall: true, isEnabled: isEnabled, action: action)
                    .accessibilityHidden(true)
                    .modifier(ControlRoomChoiceFocus(isOn: hasKeyboard && isEnabled, radius: Metrics.buttonRadius))
                    .overlay {
                        ControlRoomCardStop(label: "\(button), \(title)", isEnabled: isEnabled, onFocusChange: { hasKeyboard = $0 }, action: action)
                    }
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: ControlRoomChoiceMetrics.radius, style: .continuous).fill(Color(nsColor: Metrics.box)))
    }

    private var mark: some View {
        ZStack {
            if isDone {
                Circle().fill(Color(nsColor: Card.done))
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color(nsColor: Card.check))
            } else {
                Circle().strokeBorder(Color(nsColor: ControlRoomLimitCardMetrics.caption), lineWidth: 1.5)
            }
        }
        .frame(width: Card.markSize, height: Card.markSize)
    }
}

/// Lies behind first run's card and says when it is on screen: its window visible, not only made or ordered in under others,
/// on another Space or a dark display.
private struct ControlRoomWelcomeSight: NSViewRepresentable {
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
