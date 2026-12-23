import AppKit
import Combine
import DynamicNotchKit
import SwiftUI

protocol LimitsPresenting: AnyObject {
    /// The resting state: compact notch, hidden, or menu bar text (which the presenter ignores).
    func show(_ state: LimitsViewState)
    /// Expands the notch with the text of alerts that happened together, then flashes its ring or dot once
    /// (flash spec §2.1).
    func flash(_ alerts: [LimitsAlert])
    /// Expands the notch for `duration`, then lets it rest (demo mode spec §2.1).
    func expand(for duration: Duration)
    /// What the refresh button in the expanded notch does.
    func setRefreshAction(_ action: @escaping () -> Void)
    /// What clicking a session in the expanded notch does.
    func setSessionAction(_ action: @escaping (String) -> Void)
    /// What clicking a session alert does, by project name and the alert's session ID.
    func setProjectAction(_ action: @escaping (String, String?, AgentKind) -> Void)
    /// What clicking a limit alert does, by account label: open the Chats window (spec §4.4).
    func setChatsAction(_ action: @escaping (String) -> Void)
    func setReleaseNotesAction(_ action: @escaping (String) -> Void)
    /// What clicking a new Mac's alert does: Settings at the Macs (other Macs spec §5).
    func setMacsSettingsAction(_ action: @escaping () -> Void)
    /// What the control that hides or shows the other accounts' limits does.
    func setToggleAccountsAction(_ action: @escaping () -> Void)
    /// Shows last week's recap expanded for `duration` (`nil`: the usual minute), then as `◆`; `nil` removes it
    /// (recap spec §3.2).
    func showRecap(_ recap: WeeklyRecapSummary?, for duration: Duration?)
    /// Drops alerts and holds on screen or waiting, and their flash: the demo's start and stop (demo mode spec §2.1).
    func clearAlerts()
    /// Collapses the alerts on screen or waiting and hands them back, to be flashed again later: the quick notes panel
    /// opens where the notch is (quick notes spec §3). Nothing changes when there are none.
    func takeAlerts() -> [LimitsAlert]
    /// The recap is expanded or about to expand, not only its `◆` mark.
    var isRecapExpanded: Bool { get }
    /// What `Got it` on the recap does.
    func setRecapDismissAction(_ action: @escaping () -> Void)
    /// What `Details…` on the recap does (statistics spec §4).
    func setRecapDetailsAction(_ action: @escaping () -> Void)
    /// The current week for the Stats tab (notch tabs spec §5).
    func showWeekStats(_ summary: WeeklyRecapSummary?)
    /// What `Details…` on the Stats tab does.
    func setStatsDetailsAction(_ action: @escaping () -> Void)
    /// What the Notes icon in the expanded notch does: the quick notes panel opens on Notes (notch tabs spec §4).
    func setOpenNotesAction(_ action: @escaping () -> Void)
    /// What hover on a picked Notes tab does: the notes panel opens without the keyboard; false when it cannot
    /// (polish batch spec §4.2).
    func setHoverNotesAction(_ action: @escaping () -> Bool)
    /// Called with true when the pointer has rested on the hidden notch's place, false when it has left (spec §5).
    func setPeekAction(_ action: @escaping (Bool) -> Void)
    /// Whether the pointer is on the notch or at its place right now.
    func isPointerOnNotch() -> Bool
}

extension LimitsPresenting {
    func showRecap(_ recap: WeeklyRecapSummary?) {
        showRecap(recap, for: nil)
    }
}

/// The notch operations the presenter needs; DynamicNotchKit in the app, a fake in tests.
protocol NotchSurface: AnyObject {
    var onHoverChange: ((Bool) -> Void)? { get set }
    func expand(on screen: NSScreen) async
    func compact(on screen: NSScreen) async
    func hide() async
    /// Drops the library's window, including one it re-created on its own after a screen change.
    func closeWindow()
}

enum NotchTarget: Equatable {
    case hidden
    case compact
    case expanded
}

/// The display the notch is drawn on; virtual when it has no camera housing.
struct NotchScreen {
    let screen: NSScreen
    let isVirtual: Bool
}

nonisolated struct NotchTargetIndex: Equatable, Sendable {
    var index: Int
    var isVirtual: Bool
}

/// The time an alert and the recap stay up: now, and a wait until a moment, which ends early when its task is cancelled.
/// Tests turn it by hand.
struct NotchTime {
    let now: @MainActor () -> ContinuousClock.Instant
    let sleep: @MainActor (_ deadline: ContinuousClock.Instant) async -> Void

    static let system = NotchTime(now: { .now }, sleep: { try? await Task.sleep(until: $0, clock: .continuous) })
}

/// Drives the notch on the display with a camera housing, or the virtual notch on the main display (spec virtual
/// notch §3). All notch operations run one at a time
/// in a single loop that re-reads the desired state after each step, so quick hovers, alerts and
/// screen changes cannot interleave inside DynamicNotchKit.
final class NotchPresenter: LimitsPresenting {
    let model: LimitsNotchModel

    private(set) var appliedTarget: NotchTarget = .hidden
    private let makeSurface: @MainActor (LimitsNotchModel) -> any NotchSurface
    private let screen: @MainActor () -> NotchScreen?
    private let fullScreen: any FullScreenDetecting
    private let pointer: any PointerMonitoring
    private let hoverEnterDelay: Duration
    private let hoverExitDelay: Duration
    private let haptics: any HapticPerforming
    private let isHapticsEnabled: @MainActor () -> Bool
    private var hoverTask: Task<Void, Never>?
    private var peekTask: Task<Void, Never>?
    private var isPointerRunning = false
    private var isPointerInZone = false
    private var isPeeking = false
    /// DynamicNotchKit's hover signal as it arrives; `isHovering` follows it after the hover delays.
    private var isPointerOnNotchWindow = false
    /// The peek zone of the current target screen, kept until the state or the screens change (`.some(nil)`: no
    /// target screen).
    private var cachedZone: CGRect??
    private let flashDuration: Duration
    private let alertDuration: Duration
    private let recapDuration: Duration
    private let time: NotchTime
    private var isShowingRecap = false
    /// `expand(for:)` holds the notch open.
    private var isHolding = false
    private var holdTask: Task<Void, Never>?
    private var recapTask: Task<Void, Never>?
    private let rebuildDelay: Duration
    private let workspaceSettleDelay: Duration
    private var surface: (any NotchSurface)?
    private var isHovering = false {
        didSet {
            if model.isHovering != isHovering {
                model.isHovering = isHovering
            }
        }
    }
    private var flashTask: Task<Void, Never>?
    private var flashCount = 0
    /// A flash waiting for the notch to settle; a new one merges into it.
    private var pendingFlash: NotchFlashEvent?
    private var isShowingAlert = false
    /// The alerts on screen hold one that taps, not yet felt: it taps once the notch is expanded (haptics spec §2.2).
    private var isAlertTapPending = false
    /// The alerts on screen already tapped; alerts joining them tap nothing.
    private var didTapAlerts = false
    private var pendingAlerts: [LimitsAlert] = []
    /// When the shown alerts close; an alert that joins them moves it to a full `alertDuration` from then.
    private var alertDeadline: ContinuousClock.Instant?
    private var alertTask: Task<Void, Never>?
    private var reconcileTask: Task<Void, Never>?
    private var rebuildTask: Task<Void, Never>?
    private var workspaceTask: Task<Void, Never>?
    private var needsReconcile = false
    private var needsRebuild = false
    private var screenObserver: (any NSObjectProtocol)?
    private var workspaceObservers: [any NSObjectProtocol] = []
    private var onPeekChange: ((Bool) -> Void)?

    init(
        model: LimitsNotchModel = LimitsNotchModel(),
        makeSurface: @escaping @MainActor (LimitsNotchModel) -> any NotchSurface = { DynamicNotchSurface(model: $0) },
        screen: @escaping @MainActor () -> NotchScreen?,
        fullScreen: any FullScreenDetecting = SystemFullScreenDetector(),
        pointer: any PointerMonitoring = GlobalPointerMonitor(),
        flashDuration: Duration = NotchFlash.duration,
        alertDuration: Duration = .seconds(6),
        recapDuration: Duration = .seconds(60),
        time: NotchTime = .system,
        rebuildDelay: Duration = .milliseconds(500),
        workspaceSettleDelay: Duration = .seconds(1),
        hoverEnterDelay: Duration = .milliseconds(250),
        hoverExitDelay: Duration = .milliseconds(500),
        haptics: any HapticPerforming = SystemHaptics(),
        isHapticsEnabled: @escaping @MainActor () -> Bool = { true },
        observeScreenChanges: Bool = true
    ) {
        self.model = model
        self.makeSurface = makeSurface
        self.screen = screen
        self.fullScreen = fullScreen
        self.pointer = pointer
        self.hoverEnterDelay = hoverEnterDelay
        self.hoverExitDelay = hoverExitDelay
        self.haptics = haptics
        self.isHapticsEnabled = isHapticsEnabled
        self.flashDuration = flashDuration
        self.alertDuration = alertDuration
        self.recapDuration = recapDuration
        self.time = time
        self.rebuildDelay = rebuildDelay
        self.workspaceSettleDelay = workspaceSettleDelay
        if observeScreenChanges {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { @Sendable [weak self] _ in
                MainActor.assumeIsolated { self?.screenParametersChanged() }
            }
            let workspace = NSWorkspace.shared.notificationCenter
            workspaceObservers = [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification].map { name in
                workspace.addObserver(forName: name, object: nil, queue: .main) { @Sendable [weak self] _ in
                    MainActor.assumeIsolated { self?.workspaceChanged() }
                }
            }
        }
    }

    /// A display with a camera housing wins; without one, the virtual notch goes on the first screen (the one with
    /// the menu bar), unless the menu bar text is chosen.
    nonisolated static func targetIndex(cameraHousings: [Bool], notchless: NotchlessDisplay) -> NotchTargetIndex? {
        if let index = cameraHousings.firstIndex(of: true) {
            return NotchTargetIndex(index: index, isVirtual: false)
        }
        guard notchless == .virtualNotch, !cameraHousings.isEmpty else { return nil }
        return NotchTargetIndex(index: 0, isVirtual: true)
    }

    static func targetScreen(notchless: NotchlessDisplay) -> NotchScreen? {
        let screens = NSScreen.screens
        guard let target = targetIndex(cameraHousings: screens.map { $0.safeAreaInsets.top > 0 }, notchless: notchless) else {
            return nil
        }
        return NotchScreen(screen: screens[target.index], isVirtual: target.isVirtual)
    }

    static func hasCameraHousingScreen() -> Bool {
        NSScreen.screens.contains { $0.safeAreaInsets.top > 0 }
    }

    /// `hidesResting`: the virtual notch's display shows a full-screen app, so only an alert may show the notch.
    static func target(display: LimitsDisplay, isHovering: Bool, isShowingAlert: Bool, hasScreen: Bool, hidesResting: Bool = false) -> NotchTarget {
        guard hasScreen else { return .hidden }
        if isShowingAlert {
            return .expanded
        }
        guard case .notch = display, !hidesResting else { return .hidden }
        return isHovering ? .expanded : .compact
    }

    /// True while a flash, a rebuild, or notch operations are still pending.
    var isBusy: Bool {
        reconcileTask != nil || flashTask != nil || alertTask != nil || recapTask != nil || rebuildTask != nil || workspaceTask != nil || hoverTask != nil || peekTask != nil || holdTask != nil
    }

    func show(_ state: LimitsViewState) {
        model.state = state
        cachedZone = nil
        // The controller kept a notch the pointer was on when its reason to show ended; follow that peek.
        if state.isPeeking, !isPeeking {
            isPeeking = true
            isPointerInZone = isPointerAtNotchPlace(pointer.location)
        } else if !state.isPeeking, !state.isPeekable, isPeeking {
            // The controller dropped the peek (another mode, the indicator off): stop following the pointer.
            isPeeking = false
            peekTask?.cancel()
            peekTask = nil
        }
        updatePointerMonitor()
        requestReconcile()
    }

    /// Expands the notch with the alerts' text, then flashes the ring or dot on the compact notch once they close
    /// (flash spec §2.1, every alert expands again since 2026-10-13).
    func flash(_ alerts: [LimitsAlert]) {
        if !alerts.isEmpty {
            present(alerts)
        }
        flashCount += 1
        guard var event = NotchFlash.event(for: alerts, thresholds: model.state.thresholds, id: flashCount) else {
            return
        }
        // A flash waiting or playing absorbs this one, so no alert is lost (spec §2.2).
        if let earlier = pendingFlash ?? model.flash {
            event = NotchFlash.merge(earlier, event, id: flashCount)
        }
        pendingFlash = event
        flashTask?.cancel()
        flashTask = Task {
            // Let the reconcile show a notch the alert just made visible, and the expanded alert close, then flash
            // only what is on the compact notch.
            // An alert waiting behind the recap counts as on screen: its flash plays after it (recap spec §3.2).
            while reconcileTask != nil || isShowingAlert || isShowingRecap || alertTask != nil, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(10))
            }
            guard !Task.isCancelled else { return }
            pendingFlash = nil
            guard appliedTarget != .hidden else {
                flashTask = nil
                return
            }
            var playing = event
            playing.startedAt = Date()
            model.flash = playing
            try? await Task.sleep(for: flashDuration)
            if model.flash?.id == event.id {
                model.flash = nil
            }
            if !Task.isCancelled {
                flashTask = nil
            }
        }
    }

    /// Expands the notch with alerts for `alertDuration`; alerts arriving meanwhile join them and keep them up a while
    /// longer.
    private func present(_ alerts: [LimitsAlert]) {
        // An alert shows on Sessions: when it ends under the pointer, the notch is back on Sessions (notch tabs spec §6).
        model.tab = .sessions
        // "Needs you" waits for nothing: an expanded recap steps back to its mark (recap spec §3.2).
        if isShowingRecap, alerts.contains(where: { if case .sessionNeedsYou = $0 { true } else { false } }) {
            endRecapExpansion()
        }
        guard screen() != nil else { return }
        if isShowingAlert {
            model.alerts.append(contentsOf: alerts)
            restartAlertTime()
            // A reset on screen tapped nothing: an alert that taps, joining it, still does.
            if !didTapAlerts, alerts.contains(where: \.tapsHaptic) {
                isAlertTapPending = true
                requestReconcile()
            }
            return
        }
        pendingAlerts.append(contentsOf: alerts)
        guard alertTask == nil else { return }
        alertTask = Task {
            // Other alerts wait for the recap's minute to end.
            while isShowingRecap, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(10))
            }
            // Alerts that arrive together are shown together.
            while !pendingAlerts.isEmpty, screen() != nil {
                model.alerts = pendingAlerts
                // One tap per batch, felt once it is expanded; alerts joining it later tap nothing (haptics spec §2.2).
                isAlertTapPending = pendingAlerts.contains(where: \.tapsHaptic)
                didTapAlerts = false
                pendingAlerts.removeAll()
                isShowingAlert = true
                restartAlertTime()
                requestReconcile()
                // Sleeps to the deadline; a joining alert moves it, and the loop sleeps again.
                while let deadline = alertDeadline, time.now() < deadline, screen() != nil, !Task.isCancelled {
                    await time.sleep(deadline)
                }
            }
            // `clearAlerts()` already cleaned up, and a newer alert may be on screen.
            guard !Task.isCancelled else { return }
            pendingAlerts.removeAll()
            alertDeadline = nil
            model.countdown = nil
            model.alerts = []
            isShowingAlert = false
            isAlertTapPending = false
            didTapAlerts = false
            alertTask = nil
            requestReconcile()
        }
    }

    /// Shows the alerts a full `alertDuration` from now, with the countdown from full.
    private func restartAlertTime() {
        alertDeadline = time.now() + alertDuration
        model.countdown = NotchCountdown(start: Date(), duration: alertDuration)
    }

    var isRecapExpanded: Bool {
        isShowingRecap || recapTask != nil
    }

    func takeAlerts() -> [LimitsAlert] {
        let taken = model.alerts + pendingAlerts
        guard !taken.isEmpty else { return [] }
        clearAlerts()
        return taken
    }

    func clearAlerts() {
        holdTask?.cancel()
        holdTask = nil
        isHolding = false
        alertTask?.cancel()
        alertTask = nil
        pendingAlerts.removeAll()
        alertDeadline = nil
        model.alerts = []
        isShowingAlert = false
        isAlertTapPending = false
        didTapAlerts = false
        flashTask?.cancel()
        flashTask = nil
        pendingFlash = nil
        model.flash = nil
        if !isShowingRecap {
            model.countdown = nil
        }
        requestReconcile()
    }

    func expand(for duration: Duration) {
        holdTask?.cancel()
        guard screen() != nil else { return }
        // No countdown bar: nothing in normal use expands this way.
        isHolding = true
        requestReconcile()
        holdTask = Task {
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            isHolding = false
            holdTask = nil
            requestReconcile()
        }
    }

    func showRecap(_ recap: WeeklyRecapSummary?, for duration: Duration?) {
        let recapDuration = duration ?? self.recapDuration
        endRecapExpansion()
        model.recap = recap
        // A zero duration shows only the mark.
        guard recap != nil, recapDuration > .zero, screen() != nil else {
            requestReconcile()
            return
        }
        recapTask = Task {
            // An alert on screen goes first.
            while isShowingAlert, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(10))
            }
            guard !Task.isCancelled else { return }
            isShowingRecap = true
            requestReconcile()
            repeat {
                model.countdown = NotchCountdown(start: Date(), duration: recapDuration)
                await time.sleep(time.now() + recapDuration)
            } while isHovering && !Task.isCancelled
            guard !Task.isCancelled else { return }
            model.countdown = nil
            isShowingRecap = false
            recapTask = nil
            requestReconcile()
        }
    }

    func setRecapDismissAction(_ action: @escaping () -> Void) {
        model.onDismissRecap = action
    }

    func setRecapDetailsAction(_ action: @escaping () -> Void) {
        model.onRecapDetails = action
    }

    func showWeekStats(_ summary: WeeklyRecapSummary?) {
        if model.weekStats != summary {
            model.weekStats = summary
        }
    }

    func setStatsDetailsAction(_ action: @escaping () -> Void) {
        model.onStatsDetails = action
    }

    func setOpenNotesAction(_ action: @escaping () -> Void) {
        model.onOpenNotes = action
    }

    func setHoverNotesAction(_ action: @escaping () -> Bool) {
        model.onHoverNotes = action
    }

    private func endRecapExpansion() {
        recapTask?.cancel()
        recapTask = nil
        if isShowingRecap {
            model.countdown = nil
            isShowingRecap = false
            requestReconcile()
        }
    }

    func setRefreshAction(_ action: @escaping () -> Void) {
        model.onRefresh = action
    }

    func setSessionAction(_ action: @escaping (String) -> Void) {
        model.onActivateSession = action
    }

    func setProjectAction(_ action: @escaping (String, String?, AgentKind) -> Void) {
        model.onActivateProject = action
    }

    func setChatsAction(_ action: @escaping (String) -> Void) {
        model.onOpenChats = action
    }

    func setReleaseNotesAction(_ action: @escaping (String) -> Void) {
        model.onOpenReleaseNotes = action
    }

    func setMacsSettingsAction(_ action: @escaping () -> Void) {
        model.onOpenMacsSettings = action
    }

    func setToggleAccountsAction(_ action: @escaping () -> Void) {
        model.onToggleAccounts = action
    }

    func setPeekAction(_ action: @escaping (Bool) -> Void) {
        onPeekChange = action
    }

    func isPointerOnNotch() -> Bool {
        isPointerOnNotchWindow || isPointerAtNotchPlace(pointer.location)
    }

    private func isPointerAtNotchPlace(_ point: CGPoint) -> Bool {
        if cachedZone == nil {
            cachedZone = .some(screen().map { NotchPeekZone.rect(for: $0) })
        }
        guard let zone = cachedZone ?? nil else { return false }
        return NotchPeekZone.contains(zone, point)
    }

    /// DynamicNotchKit rebuilds its window on `NSScreen.screens.first` after a screen change, in any
    /// state. Once it has, put the notch back where it belongs (or remove the stray window).
    func screenParametersChanged() {
        cachedZone = nil
        rebuildTask?.cancel()
        rebuildTask = Task {
            try? await Task.sleep(for: rebuildDelay)
            guard !Task.isCancelled else { return }
            needsRebuild = true
            rebuildTask = nil
            requestReconcile()
        }
    }

    /// The active Space or app changed: a full-screen app may have appeared on or left the virtual notch's display.
    /// Checks now and once more after the Space animation, when the window has its final size.
    func workspaceChanged() {
        requestReconcile()
        workspaceTask?.cancel()
        workspaceTask = Task {
            try? await Task.sleep(for: workspaceSettleDelay)
            guard !Task.isCancelled else { return }
            workspaceTask = nil
            requestReconcile()
        }
    }

    /// Waits `hoverEnterDelay` before expanding and `hoverExitDelay` before collapsing, so a pointer passing by
    /// or slipping off the edge changes nothing (spec §4).
    private func hoverChanged(_ hovering: Bool) {
        isPointerOnNotchWindow = hovering
        schedulePeek()
        hoverTask?.cancel()
        hoverTask = nil
        guard hovering != isHovering else { return }
        hoverTask = Task {
            try? await Task.sleep(for: hovering ? hoverEnterDelay : hoverExitDelay)
            guard !Task.isCancelled else { return }
            hoverTask = nil
            isHovering = hovering
            // Leaving a peeked notch away from its place ends the peek now, so it hides without collapsing first.
            if !hovering, isPeeking, !isPointerInZone {
                endPeek()
            }
            requestReconcile()
        }
    }

    /// Taps for the alerts on screen once the notch shows them expanded: an expansion still running (a collapse, a
    /// rebuild) would leave the tap ahead of what it announces.
    private func tapPendingAlert() {
        guard isAlertTapPending, isShowingAlert, appliedTarget == .expanded else { return }
        isAlertTapPending = false
        didTapAlerts = true
        tap(.alert)
    }

    /// The setting is read at tap time, so turning it off stops a tap already on its way.
    private func tap(_ haptic: NotchHaptic) {
        if isHapticsEnabled() {
            haptics.perform(haptic)
        }
    }

    private func endPeek() {
        peekTask?.cancel()
        peekTask = nil
        isPeeking = false
        onPeekChange?(false)
        updatePointerMonitor()
    }

    private func updatePointerMonitor() {
        let wanted = model.state.isPeekable || isPeeking
        if wanted, !isPointerRunning {
            isPointerRunning = true
            pointer.start { [weak self] point in self?.pointerMoved(to: point) }
        } else if !wanted, isPointerRunning {
            isPointerRunning = false
            isPointerInZone = false
            peekTask?.cancel()
            peekTask = nil
            pointer.stop()
        }
    }

    private func pointerMoved(to point: CGPoint) {
        let inside = isPointerAtNotchPlace(point)
        guard inside != isPointerInZone else { return }
        isPointerInZone = inside
        schedulePeek()
    }

    /// A peek starts after the pointer rests in the zone and ends after it has left both the zone and the notch.
    private func schedulePeek() {
        let wanted = isPointerInZone || (isPeeking && isPointerOnNotchWindow)
        peekTask?.cancel()
        peekTask = nil
        guard wanted != isPeeking else { return }
        peekTask = Task {
            try? await Task.sleep(for: wanted ? hoverEnterDelay : hoverExitDelay)
            // The pointer or the state may have changed while waiting; act only if the peek is still wanted.
            guard !Task.isCancelled, wanted == (isPointerInZone || (isPeeking && isPointerOnNotchWindow)) else { return }
            peekTask = nil
            isPeeking = wanted
            onPeekChange?(wanted)
            updatePointerMonitor()
        }
    }

    private func requestReconcile() {
        needsReconcile = true
        guard reconcileTask == nil else { return }
        reconcileTask = Task {
            while needsReconcile {
                needsReconcile = false
                await reconcileOnce()
            }
            reconcileTask = nil
        }
    }

    private func reconcileOnce() async {
        let screen = screen()
        // Reading the window list costs a window server round trip; only a resting notch needs it.
        let isNotch: Bool = if case .notch = model.state.display { true } else { false }
        // The recap shows only while the notch does: turning the indicator off ends it (recap spec §3.1).
        let showsRecap = isShowingRecap && isNotch
        // A hold (the demo's start) expands like an alert, only while the notch shows.
        let holds = isHolding && isNotch
        let mayRest = isNotch && !isShowingAlert && !showsRecap && !holds
        let target = Self.target(
            display: model.state.display,
            isHovering: isHovering,
            isShowingAlert: isShowingAlert || showsRecap || holds,
            hasScreen: screen != nil,
            hidesResting: mayRest && screen.map { $0.isVirtual && fullScreen.isFullScreen($0.screen) } ?? false
        )
        let opensByHover = target == .expanded && appliedTarget != .expanded && isHovering && !isShowingAlert && !showsRecap && !holds
        // Hover on a picked Notes tab: the notes panel opens over the notch instead, without the keyboard (polish
        // batch spec §4.2); its opening hides the notch.
        if opensByHover, model.pickedTab == .notes, model.onHoverNotes?() == true {
            tap(.hover)
            hoverTask?.cancel()
            hoverTask = nil
            isHovering = false
            return
        }
        // Hover opens on the tab last clicked, an alert on Sessions (polish batch spec §4.1); a collapsing notch keeps
        // its content while it shrinks.
        if target == .expanded, appliedTarget != .expanded {
            model.tab = opensByHover ? PanelTabRules.hoverTab(picked: model.pickedTab) : .sessions
        }
        let rebuild = needsRebuild
        needsRebuild = false
        guard target != appliedTarget || rebuild else {
            tapPendingAlert()
            return
        }
        // Hover alone opened it: an alert, the recap or the demo's hold keeping it open taps nothing (haptics spec §2.1).
        if opensByHover {
            tap(.hover)
        }

        switch target {
        case .hidden:
            // A hidden notch is not hovered: shown again, it starts compact, not expanded.
            hoverTask?.cancel()
            hoverTask = nil
            isHovering = false
            guard let surface else { break }
            await surface.hide()
            if rebuild {
                surface.closeWindow()
            }
        case .compact, .expanded:
            guard let screen = screen?.screen else { break }
            let surface = activeSurface()
            if rebuild {
                await surface.hide()
                surface.closeWindow()
            }
            if target == .compact {
                await surface.compact(on: screen)
            } else {
                await surface.expand(on: screen)
            }
        }
        appliedTarget = target
        tapPendingAlert()
    }

    private func activeSurface() -> any NotchSurface {
        if let surface {
            return surface
        }
        let surface = makeSurface(model)
        surface.onHoverChange = { [weak self] hovering in
            self?.hoverChanged(hovering)
        }
        self.surface = surface
        return surface
    }
}

/// DynamicNotchKit behind `NotchSurface`.
final class DynamicNotchSurface: NotchSurface {
    var onHoverChange: ((Bool) -> Void)?

    private typealias Notch = DynamicNotch<LimitsExpandedView, LimitsCompactLeading, LimitsCompactTrailing>
    private let notch: Notch
    private var hoverSubscription: AnyCancellable?

    init(model: LimitsNotchModel) {
        // No `.keepVisible`: the presenter owns hover, and with it `hide()` would wait forever on a stuck hover.
        notch = Notch(
            hoverBehavior: [.increaseShadow],
            style: .notch,
            expanded: { LimitsExpandedView(model: model) },
            compactLeading: { LimitsCompactLeading(model: model) },
            compactTrailing: { LimitsCompactTrailing(model: model) }
        )
        // Converting compact <-> expanded without an intermediate hide keeps hover exits from being dropped.
        notch.transitionConfiguration.skipIntermediateHides = true
        hoverSubscription = notch.$isHovering
            .removeDuplicates()
            .sink { [weak self] hovering in
                self?.onHoverChange?(hovering)
            }
    }

    func expand(on screen: NSScreen) async {
        await notch.expand(on: screen)
    }

    func compact(on screen: NSScreen) async {
        await notch.compact(on: screen)
    }

    func hide() async {
        await notch.hide()
    }

    func closeWindow() {
        notch.windowController?.close()
        notch.windowController = nil
    }
}
