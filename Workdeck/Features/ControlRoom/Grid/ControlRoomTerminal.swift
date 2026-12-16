import AppKit
import SwiftTerm
import SwiftUI

/// The tmux client a pane runs (control room terminals spec §10): `workdeck attach`'s, on Workdeck's server, never
/// starting one (`-N`). Its arguments carry the session's name and nothing else of the chat (spec §9).
nonisolated enum ControlRoomPaneClient {
    /// `/usr/bin/env` and its arguments: `WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.attach(name: session), socketName:)`.
    static func command(tmux: URL, session: String,
                        socketName: String = WorkdeckTmux.socketName) -> (executable: String, arguments: [String]) {
        let line = WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.attach(name: session), socketName: socketName)
        return (line[0], Array(line.dropFirst()))
    }

    /// `KEY=VALUE` lines: `base` without `TMUX` and `TMUX_TMPDIR`, with `TERM=xterm-256color` and `COLORTERM=truecolor`.
    static func environment(_ base: [String: String]) -> [String] {
        var values = WorkdeckTmux.environment(base)
        values["TERM"] = "xterm-256color"
        values["COLORTERM"] = "truecolor"
        return values.map { $0.key + "=" + $0.value }.sorted()
    }
}

/// One pane's terminal: SwiftTerm's `LocalProcessTerminalView` with the pane's font and colors, Option as Meta, and a
/// drag that selects in the pane (mouse reporting off from `mouseDown` to `mouseUp`) while the wheel still goes to tmux.
/// What it shows lives in SwiftTerm's buffer only while the view does: never logged, stored or copied elsewhere.
final class ControlRoomTerminal: LocalProcessTerminalView {
    /// SF Mono 11.5 pt, as artboard 0 draws a pane.
    static let paneFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
    /// The artboards' line: 1.5 times the font's size.
    static let lineHeight: CGFloat = 11.5 * 1.5
    static let darkBackground = NSColor(srgbRed: 0x12 / 255, green: 0x12 / 255, blue: 0x14 / 255, alpha: 1)
    static let darkText = NSColor(srgbRed: 0xC7 / 255, green: 0xC7 / 255, blue: 0xCC / 255, alpha: 1)

    /// Whether the pane is the first responder, called later on the main queue when that changes (and once more for a
    /// focus request it was already done for): AppKit also changes the first responder during SwiftUI's updates (a
    /// pane leaving its window), and the callback writes the grid's state.
    var onFirstResponder: ((Bool) -> Void)?
    /// The client ended (detached, tmux gone, the session ended) or did not start.
    var onProcessEnd: (() -> Void)?

    private struct Client {
        let executable: String
        let arguments: [String]
        let environment: [String]
    }

    /// Set by `attach` until the view is in a window with a size.
    private var pendingClient: Client?
    private var focusPending = false
    private var reportedFocus = false
    private var appliedDark: Bool?

    init() {
        super.init(frame: .zero)
        font = Self.paneFont
        // SwiftTerm's spacing multiplies the font's own line (ascent, descent and leading), not its size; a cell then
        // rounds the line up to a whole point.
        let line = Self.paneFont as CTFont
        lineSpacing = Self.lineHeight / (CTFontGetAscent(line) + CTFontGetDescent(line) + CTFontGetLeading(line))
        // The agents' key bindings (spec §8); the window's own shortcuts are taken before the terminal sees them.
        optionAsMetaKey = true
        apply(dark: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Dark: the artboards' near-black and light gray; light: Terminal's Basic profile, black on white (spec §5). The
    /// block caret is the text's color; a selection is the system's for that appearance.
    func apply(dark: Bool) {
        guard appliedDark != dark else { return }
        appliedDark = dark
        let text = dark ? Self.darkText : .black
        nativeBackgroundColor = dark ? Self.darkBackground : .white
        nativeForegroundColor = text
        caretColor = text
        var selection = NSColor.selectedTextBackgroundColor
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            selection = NSColor.selectedTextBackgroundColor.usingColorSpace(.sRGB) ?? selection
        }
        selectedTextBackgroundColor = selection
        selectedTextForegroundColor = text
    }

    /// Starts the client once the view is in a window with a size, so tmux (`window-size latest`) never sizes the
    /// session to the default 80 × 25 first.
    func attach(_ command: (executable: String, arguments: [String]), environment: [String]) {
        pendingClient = Client(executable: command.executable, arguments: command.arguments, environment: environment)
        startWhenSized()
    }

    /// Ends the client: a start still waiting is dropped, a running client gets `SIGTERM` (`terminate()`), which
    /// detaches it. The session and its agent keep running.
    func stop() {
        pendingClient = nil
        terminate()
    }

    /// Makes the pane the first responder once it is in a window, after the current update.
    func requestFocus() {
        focusPending = true
        focusWhenInWindow()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusWhenInWindow()
        startWhenSized()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        startWhenSized()
    }

    /// SwiftTerm sets it on becoming and resigning first responder and on moving to or from a window.
    override var hasFocus: Bool {
        get { super.hasFocus }
        set {
            super.hasFocus = newValue
            guard newValue != reportedFocus else { return }
            reportedFocus = newValue
            report(focus: newValue)
        }
    }

    // A drag is the pane's own selection, copied with ⌘C (spec §8): tmux hears no press, drag or release of the left
    // button. The wheel still goes to tmux, which scrolls the chat's history: SwiftTerm reads `allowMouseReporting` on
    // every event, and it is back on at the release.

    override func mouseDown(with event: NSEvent) {
        allowMouseReporting = false
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        allowMouseReporting = true
    }

    override func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        super.processTerminated(source, exitCode: exitCode)
        onProcessEnd?()
    }

    /// SwiftTerm sends no `processTerminated` after a failed start.
    override func processFailedToStart(_ source: LocalProcess, error: LocalProcessError) {
        super.processFailedToStart(source, error: error)
        onProcessEnd?()
    }

    private func report(focus: Bool) {
        guard let onFirstResponder else { return }
        DispatchQueue.main.async {
            onFirstResponder(focus)
        }
    }

    private func focusWhenInWindow() {
        guard focusPending, window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.focusPending, let window = self.window else { return }
            self.focusPending = false
            if window.firstResponder === self {
                self.report(focus: true)
            } else {
                window.makeFirstResponder(self)
            }
        }
    }

    /// After the layout pass that gave the view its size.
    private func startWhenSized() {
        guard pendingClient != nil, window != nil, bounds.width > 0, bounds.height > 0 else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let client = self.pendingClient, self.window != nil else { return }
            self.pendingClient = nil
            self.startProcess(executable: client.executable, args: client.arguments, environment: client.environment)
        }
    }
}

/// A pane's terminal in SwiftUI. It attaches once, to the session it was made with: a pane that shows another session
/// gives this view a new identity (`.id`). Colors follow the window's appearance.
struct ControlRoomTerminalView: NSViewRepresentable {
    let session: String
    let tmux: URL
    var socketName = WorkdeckTmux.socketName
    /// Makes it the first responder once each time it turns on.
    let focusRequested: Bool
    let onFirstResponder: (Bool) -> Void
    let onProcessEnd: () -> Void

    final class Coordinator {
        var focusRequested = false
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> ControlRoomTerminal {
        let terminal = ControlRoomTerminal()
        terminal.attach(ControlRoomPaneClient.command(tmux: tmux, session: session, socketName: socketName),
                        environment: ControlRoomPaneClient.environment(ProcessInfo.processInfo.environment))
        return terminal
    }

    func updateNSView(_ terminal: ControlRoomTerminal, context: Context) {
        terminal.onFirstResponder = onFirstResponder
        terminal.onProcessEnd = onProcessEnd
        terminal.apply(dark: context.environment.colorScheme == .dark)
        if focusRequested && !context.coordinator.focusRequested {
            terminal.requestFocus()
        }
        context.coordinator.focusRequested = focusRequested
    }

    /// The pane is gone (the window closed, the pane emptied or shows another session): its client ends, and that end
    /// is no news for a pane that is not there. The keyboard leaving it still is.
    static func dismantleNSView(_ terminal: ControlRoomTerminal, coordinator: Coordinator) {
        terminal.onProcessEnd = nil
        terminal.stop()
    }
}
