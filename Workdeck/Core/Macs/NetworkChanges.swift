import AppKit
import Network

/// Tells when a Mac that did not answer may do so now: this one woke, or its network changed (other Macs spec §4).
protocol NetworkChanges: AnyObject {
    var onChange: (() -> Void)? { get set }
    func start()
}

final class SystemNetworkChanges: NetworkChanges {
    /// A network comes up in several steps: told once it has been quiet for this long.
    static let quiet: Duration = .seconds(1)

    var onChange: (() -> Void)?
    private let workspace: NotificationCenter
    private let clock: any Clock<Duration>
    private let monitor = NWPathMonitor()
    private var waking: (any NSObjectProtocol)?
    private var path: NWPath?
    private var settling: Task<Void, Never>?

    init(workspace: NotificationCenter = NSWorkspace.shared.notificationCenter, clock: any Clock<Duration> = ContinuousClock()) {
        self.workspace = workspace
        self.clock = clock
    }

    func start() {
        waking = workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { @Sendable [weak self] _ in
            MainActor.assumeIsolated { self?.onChange?() }
        }
        monitor.pathUpdateHandler = { @Sendable [weak self] path in
            MainActor.assumeIsolated { self?.take(path) }
        }
        monitor.start(queue: .main)
    }

    private func take(_ new: NWPath) {
        // The first one is how it is, not a change.
        if let path, path != new { networkChanged() }
        path = new
    }

    /// Not private for its test: a path cannot be made up.
    func networkChanged() {
        settling?.cancel()
        settling = Task { [weak self, clock] in
            guard (try? await clock.sleep(for: Self.quiet)) != nil, !Task.isCancelled else { return }
            self?.onChange?()
        }
    }
}
