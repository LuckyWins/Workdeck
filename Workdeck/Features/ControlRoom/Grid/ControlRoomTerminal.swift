import AppKit
import SwiftTerm
import SwiftUI

/// A client's output up to its ending (control room terminals spec §5). A tmux client that ends (detached, its session
/// ended, the server gone) clears the screen (`ESC [ H ESC [ 2 J`), resets what it set (modes `ESC [ ? … l`, the cursor
/// shape `ESC [ 2 SP q`, with extended keys `ESC [ > 4 m`), leaves the alternate screen (`ESC [ ? 1049 l`) and prints
/// `[exited]` or `[detached …]`. A pane keeps the chat's last screen instead: from a clear that only escape sequences
/// follow up to a leave (or from a leave that comes without one), nothing is drawn. A clear followed by text or a
/// control character (a redraw) is drawn as usual. Bytes that could still turn out to be an ending wait for the next
/// read, at most `holdLimit` of them.
nonisolated struct ControlRoomScreenFreeze {
    /// `ESC [ ? 1049 l` (tmux's `rmcup`), `ESC [ ? 1047 l` and `ESC [ ? 47 l`.
    static let leaveSequences: [[UInt8]] = ["\u{1B}[?1049l", "\u{1B}[?1047l", "\u{1B}[?47l"].map { Array($0.utf8) }
    /// `clear` of `xterm-256color`, the panes' `TERM`.
    static let clear = Array("\u{1B}[H\u{1B}[2J".utf8)
    /// tmux's ending is under 200 bytes; a longer run after a clear is drawn without waiting.
    static let holdLimit = 4096

    private(set) var isFrozen = false
    /// The end of the last read that could still be an ending.
    private var held: [UInt8] = []

    /// What to draw of the next read.
    mutating func pass(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        guard !isFrozen else { return [] }
        let input = held + bytes
        held = []
        var index = input.startIndex
        while let escape = input[index...].firstIndex(of: 0x1B) {
            switch Self.ending(in: input[escape...]) {
            case .complete:
                isFrozen = true
                return Array(input[..<escape])
            case .incomplete where input.endIndex - escape <= Self.holdLimit:
                held = Array(input[escape...])
                return Array(input[..<escape])
            case .incomplete, .mismatch:
                index = escape + 1
            }
        }
        return input
    }

    private enum Match {
        case complete, incomplete, mismatch
    }

    private enum Escape {
        case found(length: Int), incomplete, absent
    }

    /// Whether `bytes` begin with an ending: a clear, escape sequences only and a leave, or a leave alone.
    /// `incomplete` when they stop before it can be told.
    private static func ending(in bytes: ArraySlice<UInt8>) -> Match {
        var rest = bytes
        switch prefix(clear, of: rest) {
        case .complete:
            rest = rest.dropFirst(clear.count)
        case .incomplete:
            return .incomplete
        case .mismatch:
            // Without a clear, only a leave right here.
            return leave(at: rest)
        }
        while true {
            let leaving = leave(at: rest)
            guard leaving == .mismatch else { return leaving }
            switch escape(at: rest) {
            case .found(let length): rest = rest.dropFirst(length)
            case .incomplete: return .incomplete
            // Text or a control character: the clear was a redraw's.
            case .absent: return .mismatch
            }
        }
    }

    private static func leave(at bytes: ArraySlice<UInt8>) -> Match {
        let matches = leaveSequences.map { prefix($0, of: bytes) }
        if matches.contains(.complete) { return .complete }
        return matches.contains(.incomplete) ? .incomplete : .mismatch
    }

    /// `sequence` at the start of `bytes`, or `bytes` ending inside it.
    private static func prefix(_ sequence: [UInt8], of bytes: ArraySlice<UInt8>) -> Match {
        if bytes.starts(with: sequence) { return .complete }
        return bytes.count < sequence.count && sequence.starts(with: bytes) ? .incomplete : .mismatch
    }

    /// One complete escape sequence at the start of `bytes`: a CSI (`ESC [`, parameters with any private marker,
    /// intermediates such as the space of `ESC [ 2 SP q`, a final byte), a string (`ESC ]`, `ESC P`, `ESC X`, `ESC ^`,
    /// `ESC _`, ended by BEL or `ESC \`), or ESC with intermediates and a final byte (`ESC ( B`, `ESC >`).
    private static func escape(at bytes: ArraySlice<UInt8>) -> Escape {
        let start = bytes.startIndex
        guard start < bytes.endIndex, bytes[start] == 0x1B else { return .absent }
        var index = start + 1
        guard index < bytes.endIndex else { return .incomplete }
        let kind = bytes[index]
        index += 1
        func ended(at last: Int) -> Escape {
            .found(length: last + 1 - start)
        }
        switch kind {
        case UInt8(ascii: "["):
            while index < bytes.endIndex, (0x30...0x3F).contains(bytes[index]) { index += 1 }
            while index < bytes.endIndex, (0x20...0x2F).contains(bytes[index]) { index += 1 }
            guard index < bytes.endIndex else { return .incomplete }
            return (0x40...0x7E).contains(bytes[index]) ? ended(at: index) : .absent
        case UInt8(ascii: "]"), UInt8(ascii: "P"), UInt8(ascii: "X"), UInt8(ascii: "^"), UInt8(ascii: "_"):
            while index < bytes.endIndex {
                if bytes[index] == 0x07 { return ended(at: index) }
                if bytes[index] == 0x1B {
                    guard index + 1 < bytes.endIndex else { return .incomplete }
                    return bytes[index + 1] == UInt8(ascii: "\\") ? ended(at: index + 1) : .absent
                }
                index += 1
            }
            return .incomplete
        case 0x20...0x2F:
            while index < bytes.endIndex, (0x20...0x2F).contains(bytes[index]) { index += 1 }
            guard index < bytes.endIndex else { return .incomplete }
            return (0x30...0x7E).contains(bytes[index]) ? ended(at: index) : .absent
        case 0x30...0x7E:
            return ended(at: start + 1)
        default:
            return .absent
        }
    }
}

/// One pane's terminal: a SwiftTerm `TerminalView` that runs the pane's tmux client in its own `LocalProcess` (the
/// pattern SwiftTerm documents for a host that handles the bytes), with the pane's font and colors, Option as Meta, a
/// plain left press, drag and release that go to a chat tracking the mouse with a button held (Claude Code's own
/// selection), and other clicks and drags that stay in the pane (mouse reporting off while one of the pane's buttons is
/// held; ⌥ for its own selection there) while the wheel still goes to tmux, and so does a plain click once it is over
/// in a chat that takes only clicks (`clickThrough`). The client's output is drawn up to its ending
/// (`ControlRoomScreenFreeze`), so an ended or detached client leaves the chat's last screen. What it shows lives in
/// SwiftTerm's buffer only while the view does: never logged, stored or copied elsewhere.
final class ControlRoomTerminal: TerminalView, TerminalViewDelegate {
    /// SF Mono 11.5 pt, as artboard 0 draws a pane.
    static let paneFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
    /// The artboards' line: 1.5 times the font's size.
    static let lineHeight: CGFloat = 11.5 * 1.5
    static let darkBackground = NSColor(srgbRed: 0x12 / 255, green: 0x12 / 255, blue: 0x14 / 255, alpha: 1)
    static let darkText = NSColor(srgbRed: 0xC7 / 255, green: 0xC7 / 255, blue: 0xCC / 255, alpha: 1)

    /// Whether the pane is the first responder, called later on the main queue when that changes, and once at the end
    /// of every focus request (`true` when the pane already had the keyboard, `false` when the window refused it):
    /// AppKit also changes the first responder during SwiftUI's updates (a pane leaving its window), and the callback
    /// writes the grid's state.
    var onFirstResponder: ((Bool) -> Void)?
    /// A focus request is over, whatever came of it: called later on the main queue, after its `onFirstResponder`. Only
    /// this ends a request: a report that the pane left the keyboard may come late, after a newer request was made.
    var onFocusRequestEnded: (() -> Void)?
    /// The client ended (detached, tmux gone, the session ended) or did not start.
    var onProcessEnd: (() -> Void)?
    /// Shows the context menu; `NSMenu.popUpContextMenu` returns once the menu closes. Tests replace it.
    var presentMenu: (NSMenu, NSEvent, NSView) -> Void = { NSMenu.popUpContextMenu($0, with: $1, for: $2) }
    /// What it shows comes from another Mac, a stranger's words: it gets the pasteboard only as the user's own copy
    /// (`takesCopy`), and none of its links but the web's opens.
    var showsAnotherMac = false
    /// The client entered the alternate screen, as tmux does before it draws: called later on the main queue.
    var onDrew: (() -> Void)?
    /// What SwiftTerm may do for the programs in a pane, whatever its defaults become: none reads or writes the pasteboard by
    /// Kitty's protocol (OSC 5522), nor has a file of this Mac read, or removed, as an image. Another Mac gets little memory: no
    /// Kitty images, and no sequence much longer than the copy that may come (`copyLimit`, in base64).
    static func options(showsAnotherMac: Bool) -> TerminalOptions {
        var options = TerminalOptions.default
        options.kittyClipboardPolicy = []
        options.kittyGraphics.localMediaPolicy = []
        if showsAnotherMac {
            options.kittyGraphics.storageLimitBytesPerScreen = 0
            options.maximumOscBytes = 2 << 20
            options.inlineImages.maximumDecodedBytes = 16 << 20
        }
        return options
    }

    /// How long after the user's mouse or key in the pane a copy still counts as theirs, and the most one may hold.
    static let copyWindow: TimeInterval = 2
    static let copyLimit = 1 << 20
    /// When the user last used the mouse or a key in the pane, by the time since the Mac started.
    private var lastUsed: TimeInterval?
    // Tests give their own.
    var pasteboard = NSPasteboard.general
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var currentEvent: () -> NSEvent? = { NSApp.currentEvent }

    /// The pane's client. Its delivery is the main queue, so every callback of `ClientEvents` runs there.
    let process: LocalProcess
    /// Held here: the process keeps its delegate weakly.
    private let events: ClientEvents

    private struct Client {
        let executable: String
        let arguments: [String]
        let environment: [String]
    }

    /// Set by `attach` until the view is in a window with a size.
    private var pendingClient: Client?
    private var screen = ControlRoomScreenFreeze()
    /// The rows and columns the client was last given.
    private var clientSize: TerminalDimensions?
    /// Runs for `sizeInterval` after a size went out; what the pane is by its end goes out then.
    private var sizePause: Task<Void, Never>?
    private let clock: any Clock<Duration>
    /// A dragged border changes a pane many times a second, and each size has tmux and the agent draw everything again.
    private static let sizeInterval: Duration = .milliseconds(100)
    private var focusPending = false
    private var reportedFocus = false
    private var appliedDark: Bool?
    /// The mouse buttons held down for the pane's own gestures (`button(of:)`): tmux hears none while any is.
    private var heldButtons: Set<Int> = []
    /// The left press of the pane's gesture under way, which goes on to tmux if the gesture ends as a plain click.
    private var leftPress: NSEvent?
    /// The left button is down in a gesture that goes to the chat (`chatTakes(_:)`): its drag and release go there too.
    private var chatGesture = false
    /// Right and middle buttons pressed during the chat's gesture (`button(of:)`): ignored, with their drags and their
    /// releases, whenever those come, so the chat's drag goes on with reporting on and its release reaches the chat.
    private var ignoredButtons: Set<Int> = []

    init(clock: any Clock<Duration> = ContinuousClock(), showsAnotherMac: Bool = false) {
        self.clock = clock
        self.showsAnotherMac = showsAnotherMac
        let events = ClientEvents()
        self.events = events
        process = LocalProcess(delegate: events, dispatchQueue: .main)
        super.init(frame: .zero, options: Self.options(showsAnotherMac: showsAnotherMac))
        events.terminal = self
        terminalDelegate = self
        font = Self.paneFont
        // SwiftTerm's spacing multiplies the font's own line (ascent, descent and leading), not its size; a cell then
        // rounds the line up to a whole point.
        let line = Self.paneFont as CTFont
        lineSpacing = Self.lineHeight / (CTFontGetAscent(line) + CTFontGetDescent(line) + CTFontGetLeading(line))
        // The agents' key bindings (spec §8); the window's own shortcuts are taken before the terminal sees them.
        optionAsMetaKey = true
        // On the alternate screen with mouse reporting off (a button held), SwiftTerm's Alternate Scroll Mode, on by
        // default, would turn the wheel into ↑↓ keys for the agent, which scroll its prompt history. Off: the wheel goes
        // to tmux as a mouse report, or nowhere. tmux 3.8 sends neither `ESC [ ? 1007 h` nor a full reset, which would
        // turn it back on.
        feed(text: "\u{1B}[?1007l")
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

    nonisolated override func bufferActivated(source: SwiftTerm.Terminal) {
        super.bufferActivated(source: source)
        guard source.isCurrentBufferAlternate else { return }
        DispatchQueue.main.async { [weak self] in self?.onDrew?() }
    }

    /// Starts the client once the view is in a window with a size, so tmux (`window-size latest`) never sizes the
    /// session to the default 80 × 25 first.
    func attach(_ command: (executable: String, arguments: [String]), environment: [String]) {
        pendingClient = Client(executable: command.executable, arguments: command.arguments, environment: environment)
        startWhenSized()
    }

    /// Sends the client `SIGTERM`, which detaches it; the session and its agent keep running. The process's own deinit
    /// does the same, then `SIGKILL`, when the view goes.
    func terminate() {
        dropWaitingSize()
        process.terminate()
    }

    /// Ends the client: a start still waiting is dropped, a running client is terminated.
    func stop() {
        pendingClient = nil
        terminate()
    }

    /// Makes the pane the first responder once it is in a window, after the current update.
    func requestFocus() {
        focusPending = true
        focusWhenInWindow()
    }

    /// Lets go of the keyboard, after the current update, when it still has it: the zoom hides the pane (R20), and no
    /// pane takes the keyboard instead when the zoomed one has no terminal.
    func resignKeyboardSoon() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, window.firstResponder === self else { return }
            window.makeFirstResponder(nil)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // A release that never came (a modal session mid-drag) leaves no button held.
        heldButtons = []
        leftPress = nil
        chatGesture = false
        ignoredButtons = []
        if !allowMouseReporting {
            allowMouseReporting = true
        }
        focusWhenInWindow()
        startWhenSized()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        startWhenSized()
    }

    /// Out of the key view loop, so neither a window that opens nor Tab hands a pane the keyboard: keys reach a pane
    /// only after a click in it or a focus request (terminals spec §8), which make it first responder directly.
    override var canBecomeKeyView: Bool {
        false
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

    // Clicks and drags (spec §8). A chat that tracks the mouse with a button held (Claude Code: its own selection over
    // the whole conversation, which scrolls past the edges and copies on release) gets a plain left press, its drag and
    // its release as SwiftTerm reports them (`chatTakes(_:)`). Everything else is the pane's own: an ⌥-drag there, and
    // any drag elsewhere, selects in the pane, copied with ⌘C; a right click opens the pane's menu; neither a right nor a
    // middle click reaches tmux, whose pane menu could kill or respawn the chat's pane; during the chat's drag both are
    // ignored (`ignoredButtons`), so the drag and its release still reach the chat. tmux hears no press, drag,
    // release or wheel while one of the pane's buttons is held. The wheel still goes to tmux, which scrolls the chat's
    // history: SwiftTerm reads `allowMouseReporting` on every event, and it is back on once every button is up; during
    // the chat's drag it goes to the chat as SwiftTerm reports it (its `scrollWheel` is public, not open). In a chat that
    // takes only clicks, a plain left click goes on to tmux once it is over (`clickThrough`).

    override func mouseDown(with event: NSEvent) {
        lastUsed = uptime()
        leftPress = nil
        chatGesture = chatTakes(event)
        if chatGesture {
            // A selection the pane made goes, as a plain click in the pane clears it.
            selectNone()
            super.mouseDown(with: event)
            return
        }
        press(event)
        if event.modifierFlags.contains(.option), currentMouseMode.sendButtonTracking() {
            // The pane's own selection in place of the chat's: a stream as a plain drag makes, not the block SwiftTerm
            // selects on ⌥.
            super.mouseDown(with: Self.event(event, without: .option))
            return
        }
        leftPress = event
        super.mouseDown(with: event)
    }

    /// The chat's drag carries no modifier pressed on the way: tmux binds ⌥ and ⌃ drags (moving the pane, a new pane).
    override func mouseDragged(with event: NSEvent) {
        super.mouseDragged(with: chatGesture ? Self.event(event, without: Self.paneClickModifiers) : event)
    }

    override func mouseUp(with event: NSEvent) {
        lastUsed = uptime()
        if chatGesture {
            chatGesture = false
            // No modifier either: ⌘ would open a link in place of the release.
            super.mouseUp(with: Self.event(event, without: Self.paneClickModifiers))
            return
        }
        super.mouseUp(with: event)
        release(event)
        guard let press = leftPress else { return }
        leftPress = nil
        clickThrough(press: press, release: event)
    }

    /// Never SwiftTerm's, which would send the press to tmux: the pane's menu, whose tracking takes the release.
    /// During the chat's drag, nothing: the menu's tracking would take the left release.
    override func rightMouseDown(with event: NSEvent) {
        guard !ignoresDuringChatGesture(event) else { return }
        press(event)
        if let menu = menu(for: event) {
            presentMenu(menu, event, self)
        }
        release(event)
    }

    override func rightMouseDragged(with event: NSEvent) {
        guard !ignoredButtons.contains(Self.button(of: event)) else { return }
        super.rightMouseDragged(with: event)
    }

    override func rightMouseUp(with event: NSEvent) {
        guard ignoredButtons.remove(Self.button(of: event)) == nil else { return }
        release(event)
    }

    override func otherMouseDown(with event: NSEvent) {
        guard !ignoresDuringChatGesture(event) else { return }
        press(event)
        super.otherMouseDown(with: event)
    }

    override func otherMouseDragged(with event: NSEvent) {
        guard !ignoredButtons.contains(Self.button(of: event)) else { return }
        super.otherMouseDragged(with: event)
    }

    override func otherMouseUp(with event: NSEvent) {
        guard ignoredButtons.remove(Self.button(of: event)) == nil else { return }
        super.otherMouseUp(with: event)
        release(event)
    }

    /// Copy (with a selection) and Paste, as a text view offers them; SwiftTerm has no menu of its own.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard window != nil else { return nil }
        let menu = NSMenu()
        for (title, action) in [(ControlRoomText.copy, #selector(TerminalView.copy(_:))),
                                (ControlRoomText.paste, #selector(TerminalView.paste(_:)))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        return menu
    }

    // MARK: The client

    /// A read of the client's output: drawn up to the client's ending.
    fileprivate func clientWrote(_ bytes: ArraySlice<UInt8>) {
        let shown = screen.pass(bytes)
        if !shown.isEmpty {
            feed(byteArray: shown[...])
        }
    }

    func clientEnded() {
        dropWaitingSize()
        onProcessEnd?()
    }

    /// SwiftTerm sends no `processTerminated` after a failed start.
    func clientFailedToStart(_ error: LocalProcessError) {
        onProcessEnd?()
    }

    /// Asked by the process as it starts; resizes go through `sizeChanged`. tmux needs the rows and columns only, so
    /// the pixel sizes stay 0 (unknown).
    fileprivate func clientWindowSize() -> winsize {
        let dimensions = terminalDimensions
        clientSize = dimensions
        return Self.windowSize(dimensions)
    }

    private static func windowSize(_ dimensions: TerminalDimensions) -> winsize {
        winsize(ws_row: UInt16(clamping: dimensions.rows), ws_col: UInt16(clamping: dimensions.cols), ws_xpixel: 0,
                ws_ypixel: 0)
    }

    private func sendSize() {
        let dimensions = terminalDimensions
        guard dimensions != clientSize else { return }
        var size = Self.windowSize(dimensions)
        // Only while the client runs; one that starts later asks for its size.
        guard process.updateWindowSize(&size) else { return }
        clientSize = dimensions
        sizePause = Task { [weak self, clock] in
            guard (try? await clock.sleep(for: Self.sizeInterval)) != nil, !Task.isCancelled, let self else { return }
            self.sizePause = nil
            self.sendSize()
        }
    }

    private func dropWaitingSize() {
        sizePause?.cancel()
        sizePause = nil
    }

    // MARK: TerminalViewDelegate

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard sizePause == nil else { return }
        sendSize()
    }

    /// tmux asks the terminal for its size on each resize (`CSI 18 t`). SwiftTerm answers with the pane's, which may still
    /// wait to go out; the client gets the one it was sent, or it would keep the other when the pane goes back.
    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        // SwiftTerm lets no one see its keys go down. Its own answers to the client come here too: by then the key is as old as
        // it is.
        if showsAnotherMac, let event = currentEvent(), event.type == .keyDown, event.window === window, window?.firstResponder === self {
            lastUsed = max(lastUsed ?? 0, event.timestamp)
        }
        if let clientSize, data.starts(with: Array("\u{1B}[8;".utf8)), data.last == UInt8(ascii: "t") {
            process.send(data: Array("\u{1B}[8;\(clientSize.rows);\(clientSize.cols)t".utf8)[...])
        } else {
            process.send(data: data)
        }
    }

    /// A copy made in the client (OSC 52, tmux's copy mode) reaches the pasteboard, as in Terminal. The client never
    /// reads the pasteboard (`clipboardRead` stays SwiftTerm's `nil`).
    func clipboardCopy(source: TerminalView, content: Data) {
        guard takesCopy(of: content.count), let text = String(data: content, encoding: .utf8) else { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// Another Mac may send one at any moment, also for a copy made there: only one that comes right after the user's own mouse
    /// or key here is theirs.
    private func takesCopy(of bytes: Int) -> Bool {
        guard showsAnotherMac else { return true }
        guard bytes <= Self.copyLimit, let lastUsed else { return false }
        return uptime() - lastUsed <= Self.copyWindow
    }

    /// Of another Mac only a web page: its files and folders are not this Mac's.
    func opens(_ link: String) -> Bool {
        !showsAnotherMac || ["http", "https"].contains(URL(string: link)?.scheme?.lowercased())
    }

    func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
        if opens(request.link) { request.openDefault() }
    }

    override func pointerShowsHand(overLink link: String, isExplicit: Bool) -> Bool {
        opens(link) && super.pointerShowsHand(overLink: link, isExplicit: isExplicit)
    }

    func setTerminalTitle(source: TerminalView, title: String) {}

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func scrolled(source: TerminalView, position: Double) {}

    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

    // MARK: Private

    private func press(_ event: NSEvent) {
        heldButtons.insert(Self.button(of: event))
        allowMouseReporting = false
    }

    private func release(_ event: NSEvent) {
        heldButtons.remove(Self.button(of: event))
        if heldButtons.isEmpty {
            allowMouseReporting = true
        }
    }

    /// The modifiers that keep a click in the pane: ⌘ opens a link, ⌥ and ⇧ select, ⌃ is the menu's.
    private static let paneClickModifiers: NSEvent.ModifierFlags = [.command, .option, .shift, .control]

    /// A left press with no modifier and none of the pane's buttons held goes to the chat, with its drag and release,
    /// when the chat tracks the mouse with a button held (button-event or any-event tracking: tmux always asks for one
    /// with its mouse on, and its `MouseDrag1Pane` hands a drag to a program that takes the mouse). SwiftTerm reports
    /// the press, every motion and the release; the pane selects nothing.
    private func chatTakes(_ event: NSEvent) -> Bool {
        heldButtons.isEmpty && event.modifierFlags.isDisjoint(with: Self.paneClickModifiers)
            && currentMouseMode.sendButtonTracking()
    }

    /// `event` without `modifiers`, or `event` when AppKit makes no copy.
    private static func event(_ event: NSEvent, without modifiers: NSEvent.ModifierFlags) -> NSEvent {
        guard !event.modifierFlags.isDisjoint(with: modifiers) else { return event }
        return NSEvent.mouseEvent(
            with: event.type, location: event.locationInWindow, modifierFlags: event.modifierFlags.subtracting(modifiers),
            timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil, eventNumber: event.eventNumber,
            clickCount: event.clickCount, pressure: event.pressure
        ) ?? event
    }

    /// A left click the pane kept, with no drag, no selection left and no modifier, goes on to tmux once every button
    /// is up, when the chat asks for clicks but not for a held button's motion (a chat that does gets the click as it
    /// happens, `chatTakes(_:)`): an agent's menu takes clicks as it does in a terminal. SwiftTerm sends it as it would
    /// have without the pane's own handling, a press and a release at the click's cell; tmux hands them to the chat.
    private func clickThrough(press: NSEvent, release: NSEvent) {
        guard heldButtons.isEmpty, allowMouseReporting, !selectionActive,
              press.modifierFlags.isDisjoint(with: Self.paneClickModifiers),
              release.modifierFlags.isDisjoint(with: Self.paneClickModifiers),
              currentMouseMode.sendButtonPress() else { return }
        super.mouseDown(with: press)
        super.mouseUp(with: release)
    }

    /// A right or middle press during the chat's drag: ignored, with the rest of its button's gesture
    /// (`ignoredButtons`), so it turns no reporting off and opens no menu.
    private func ignoresDuringChatGesture(_ event: NSEvent) -> Bool {
        guard chatGesture else { return false }
        ignoredButtons.insert(Self.button(of: event))
        return true
    }

    /// 0 left, 1 right, 2 and up the others, by the event's type, so a press, its drags and its release always match.
    private static func button(of event: NSEvent) -> Int {
        switch event.type {
        case .leftMouseDown, .leftMouseDragged, .leftMouseUp: 0
        case .rightMouseDown, .rightMouseDragged, .rightMouseUp: 1
        default: max(2, event.buttonNumber)
        }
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
            } else if !window.makeFirstResponder(self) {
                // Refused: whoever asked still learns the request is over.
                self.report(focus: false)
            }
            let ended = self.onFocusRequestEnded
            DispatchQueue.main.async {
                ended?()
            }
        }
    }

    /// After the layout pass that gave the view its size.
    private func startWhenSized() {
        guard pendingClient != nil, window != nil, bounds.width > 0, bounds.height > 0 else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let client = self.pendingClient, self.window != nil else { return }
            self.pendingClient = nil
            self.screen = ControlRoomScreenFreeze()
            self.process.startProcess(executable: client.executable, args: client.arguments,
                                      environment: client.environment)
        }
    }
}

/// The pane's `LocalProcessDelegate`. The process delivers on the main queue (`dispatchQueue: .main`, no direct
/// delivery), so each callback runs on the main actor; the terminal is weak, as a pane that went hears nothing.
private nonisolated final class ClientEvents: LocalProcessDelegate {
    weak var terminal: ControlRoomTerminal?

    func dataReceived(slice: ArraySlice<UInt8>) {
        let terminal = terminal
        MainActor.assumeIsolated {
            terminal?.clientWrote(slice)
        }
    }

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        let terminal = terminal
        MainActor.assumeIsolated {
            terminal?.clientEnded()
        }
    }

    func processFailedToStart(_ source: LocalProcess, error: LocalProcessError) {
        let terminal = terminal
        MainActor.assumeIsolated {
            terminal?.clientFailedToStart(error)
        }
    }

    func getWindowSize() -> winsize {
        let terminal = terminal
        return MainActor.assumeIsolated {
            terminal?.clientWindowSize() ?? winsize()
        }
    }
}

/// A pane's terminal in SwiftUI. It attaches once, to the session it was made with: a pane that shows another session
/// gives this view a new identity (`.id`). Colors follow the window's appearance.
struct ControlRoomTerminalView: NSViewRepresentable {
    let session: String
    let tmux: URL
    var socketName = WorkdeckTmux.socketName
    /// The client of another Mac's chat, in place of tmux's.
    var remote: (executable: String, arguments: [String])?
    /// Makes it the first responder once each time it turns on.
    let focusRequested: Bool
    /// The zoom hides the pane: typing never goes there (R20), so the terminal lets go of the keyboard.
    var isHidden = false
    /// Only its last screen is still shown: a newer terminal attaches.
    var isOver = false
    let onFirstResponder: (Bool) -> Void
    let onProcessEnd: () -> Void
    /// A focus request is over (`ControlRoomTerminal.onFocusRequestEnded`).
    var onFocusRequestEnded: () -> Void = {}
    var onDrew: () -> Void = {}

    final class Coordinator {
        var focusRequested = false
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> ControlRoomTerminal {
        let terminal = ControlRoomTerminal(showsAnotherMac: remote != nil)
        if let remote {
            terminal.attach(remote, environment: ControlRoomPaneClient.environment(SSHEnvironment.variables(usersConfiguration: false)))
        } else {
            terminal.attach(ControlRoomPaneClient.command(tmux: tmux, session: session, socketName: socketName),
                            environment: ControlRoomPaneClient.environment(ProcessInfo.processInfo.environment))
        }
        return terminal
    }

    func updateNSView(_ terminal: ControlRoomTerminal, context: Context) {
        terminal.onFirstResponder = onFirstResponder
        terminal.onProcessEnd = onProcessEnd
        terminal.onFocusRequestEnded = onFocusRequestEnded
        terminal.onDrew = onDrew
        if isOver { terminal.stop() }
        terminal.apply(dark: context.environment.colorScheme == .dark)
        if focusRequested && !context.coordinator.focusRequested {
            terminal.requestFocus()
        }
        context.coordinator.focusRequested = focusRequested
        if isHidden {
            terminal.resignKeyboardSoon()
        }
    }

    /// The pane is gone (the window closed, the pane emptied or shows another session): its client ends, and that end
    /// is no news for a pane that is not there. The keyboard leaving it still is.
    static func dismantleNSView(_ terminal: ControlRoomTerminal, coordinator: Coordinator) {
        terminal.onProcessEnd = nil
        terminal.stop()
    }
}
