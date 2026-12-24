import AppKit
import OSLog

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The Dock and ⌘Tab presence follows Control Room's window (control room spec §3).
    private(set) lazy var presence = ControlRoomPresence(
        policy: SystemActivationPolicy(),
        openWindow: { WindowOpener.shared.open(ControlRoomWindow.id) }
    )

    let settings = AppSettings()
    let demo = DemoMode()
    private(set) lazy var lidSleep = LidSleepController(
        helper: HelperClient(),
        installer: HelperInstaller(),
        powerMonitor: PowerSourceMonitor(),
        thermalMonitor: ThermalMonitor(),
        settings: settings,
        appVersion: HelperConstants.version(of: .main)
    )
    /// The notch every agent tool feeds (Codex spec §4).
    private(set) lazy var notch: NotchComposer = {
        let settings = NotchSettings()
        let demo = self.demo
        return NotchComposer(
            settings: settings,
            // The demo always draws a notch, the virtual one on a screen without one (demo mode spec §2.3).
            presenter: NotchPresenter(screen: { [demo] in
                NotchPresenter.targetScreen(notchless: demo.isActive ? .virtualNotch : settings.notchlessDisplay)
            }, isHapticsEnabled: { settings.hapticFeedback })
        )
    }()

    private(set) lazy var claudeCode: ClaudeCodeController = {
        let settings = ClaudeCodeSettings(notch: notch.settings)
        return ClaudeCodeController(
            settings: settings,
            limits: ClaudeLimitsController(
                settings: settings,
                store: ClaudeUsageStore(
                    fileURL: WorkdeckPaths.standard().snapshotURL,
                    accountFile: ClaudeInstance.main(home: FileManager.default.homeDirectoryForCurrentUser).accountFile
                ),
                connector: ClaudeCodeConnector.standard(),
                poller: UsagePoller(
                    credentials: SecurityCLICredentialsReader(),
                    client: UsageAPIClient(transport: URLSessionTransport()),
                    snapshotURL: WorkdeckPaths.standard().snapshotURL,
                    accountFile: ClaudeInstance.main(home: FileManager.default.homeDirectoryForCurrentUser).accountFile
                ),
                activity: SessionActivityMonitor(),
                makeAccount: { instance in
                    let snapshot = WorkdeckPaths.standard().snapshotURL(for: instance.name)
                    return AccountLimits(
                        name: instance.name,
                        directory: instance.directory,
                        store: ClaudeUsageStore(fileURL: snapshot, accountFile: instance.accountFile),
                        connector: ClaudeCodeConnector.forInstance(instance),
                        poller: UsagePoller(
                            credentials: SecurityCLICredentialsReader(
                                service: ClaudeCredentials.keychainService(forConfigDirectory: instance.directory.path)
                            ),
                            client: UsageAPIClient(transport: URLSessionTransport()),
                            snapshotURL: snapshot,
                            accountFile: instance.accountFile
                        ),
                        mainSettingsURL: ClaudeSettingsFile.standard().url
                    )
                }
            ),
            sessions: ClaudeSessionsController(
                settings: settings,
                store: {
                    let directory = SessionsDirectory.standard()
                    return ClaudeSessionStore(directory: directory, liveness: SystemProcessLiveness(), interrupts: TranscriptInterruptReader.standard(), archiveDirectory: ClaudeSessionStore.archiveDirectory(for: directory))
                }(),
                hooksConnector: SessionHooksConnector.standard(),
                activator: WindowActivator(workspace: SystemWorkspace(), vscodeWorkspaces: WorkdeckPaths.standard().supportDirectory.appending(path: "vscode")),
                tmux: workdeckTmux,
                sleepPreventer: PowerAssertionSleepPreventer(),
                makeHooksConnector: { SessionHooksConnector.forInstance($0) },
                mainSettingsURL: ClaudeSettingsFile.standard().url
            ),
            composer: notch
        )
    }()

    private(set) lazy var codex = CodexController(
        settings: CodexSettings(),
        limits: CodexLimitsSource(
            root: CodexSessionFiles.root(),
            watcher: FSEventsSessionsWatcher(),
            fetcher: CodexAppServerClient(locator: .standard(), runner: SystemCodexProcessRunner())
        ),
        sessions: CodexSessionsController(
            store: {
                let directory = SessionsDirectory.codex()
                return ClaudeSessionStore(directory: directory, liveness: SystemProcessLiveness(), agent: .codex, oneSessionPerProcess: false, archiveDirectory: ClaudeSessionStore.archiveDirectory(for: directory))
            }(),
            hooksConnector: CodexHooksConnector.standard(),
            activator: WindowActivator(workspace: SystemWorkspace()),
            tmux: workdeckTmux,
            sleepPreventer: PowerAssertionSleepPreventer(),
            notch: notch.settings
        ),
        composer: notch
    )

    /// Control Room's terminal grid (terminals spec §4): which tmux session each pane shows. One for the app's life.
    private(set) lazy var controlRoomGrid = ControlRoomGridController(
        controlRoom: controlRoom,
        store: ControlRoomGridStore(),
        bringForward: {
            WindowOpener.shared.open(ControlRoomWindow.id)
            NSApp.activate()
        }
    )

    /// Git worktrees for new chats (dialogs spec §4).
    private lazy var gitCheckouts = SystemGitCheckouts()

    /// The `codex` command while Workdeck's Codex tool is on and the command is installed: the quick notes and Control
    /// Room offer Codex only then.
    private var offeredCodex: URL? { codex.settings.isEnabled ? CodexBinaryLocator.standard().locate() : nil }

    /// Starts the chats asked for in Control Room, always in Workdeck's tmux.
    private(set) lazy var chatStarter = ChatStarter(
        tmux: workdeckTmux,
        git: gitCheckouts,
        panes: controlRoomGrid,
        accounts: { [unowned self] in instances.enabledInstances },
        codexBinary: { [unowned self] in offeredCodex }
    )

    /// Keeps a chat from being started twice: one for all that starts a chat again in Control Room, or they would not see
    /// each other's starts.
    private lazy var chatStarts = ChatStartGuard(
        tmux: workdeckTmux, controlRoom: controlRoom, chats: chats,
        locks: ChatStartLocks(supportDirectory: WorkdeckPaths.standard().supportDirectory)
    )

    /// Continues Control Room's chats on another account.
    private(set) lazy var accountSwitcher = AccountSwitcher(
        tmux: workdeckTmux,
        controlRoom: controlRoom,
        grid: controlRoomGrid,
        chats: chats,
        starts: chatStarts,
        accounts: { [unowned self] in instances.enabledInstances }
    )

    /// Continues chats that ended, always in Workdeck's tmux.
    private(set) lazy var chatContinuer = ChatContinuer(
        tmux: workdeckTmux,
        controlRoom: controlRoom,
        panes: controlRoomGrid,
        chats: chats,
        starts: chatStarts,
        accounts: { [unowned self] in instances.enabledInstances },
        accountsWithoutHooks: { [unowned self] in await claudeCode.sessions.accountsWithoutHooks() },
        processes: SystemClaudeProcesses()
    )

    /// The chats that ended, for Control Room's pane picker and an ended chat's feed.
    private lazy var pastChats: PastChats = {
        let (chats, sessions, controlRoom, starts) = (chats, claudeCode.sessions, controlRoom, chatStarts)
        return PastChats(
            scan: { await chats.scan() },
            liveIDs: { controlRoom.liveClaudeIDs },
            startingIDs: { starts.startingIDs },
            lastAccounts: {
                let ended = controlRoom.ended.filter { $0.chat.agent == .claudeCode }
                return Dictionary(ended.map { ($0.id, $0.chat.account ?? ClaudeInstance.mainName) }) { newer, _ in newer }
            },
            accounts: { [unowned self] in AccountChoice.all(accounts: accountUsages, now: Date()) },
            isTmuxAvailable: { controlRoom.tmuxIsAvailable },
            hasHooks: { sessions.isHooksConnected },
            accountsWithoutHooks: { await sessions.accountsWithoutHooks() }
        )
    }()

    /// The accounts that are on, with their limits as last known.
    private var accountUsages: [AccountUsage] {
        instances.enabledInstances.map {
            AccountUsage(name: $0.name, windows: claudeCode.limits.account(named: $0.name)?.store.allWindows ?? [],
                         isSignedIn: !instances.signedOut.contains($0.name))
        }
    }

    /// What Control Room's limit card of the chat `sessionID` reads and does.
    private func limitSwitchSources(for sessionID: String) -> LimitSwitchSources {
        let (controlRoom, controlRoomGrid, chats) = (controlRoom, controlRoomGrid, chats)
        return LimitSwitchSources(
            chat: { controlRoomGrid.chatToMove(sessionID) },
            limit: { controlRoom.limit(of: sessionID) },
            accounts: { [unowned self] in accountUsages },
            now: { Date() },
            pane: { controlRoomGrid.newChatPane(for: .open) },
            caution: { await controlRoomGrid.caution(forMoving: $0) },
            switcher: accountSwitcher,
            setDefaultAccount: { await chats.setDefaultAccount($0, forProjectOfChat: $1.sessionID, on: $1.account) }
        )
    }

    /// What Control Room's New chat card reads.
    private var newChatSources: NewChatSources {
        let (controlRoom, controlRoomGrid, folders, chats) = (controlRoom, controlRoomGrid, notesFolders, chats)
        let (codex, tmux) = (codex, workdeckTmux)
        return NewChatSources(
            liveChats: { controlRoom.liveChatPlaces },
            chatFolders: { await folders.chatFolders() },
            defaultAccount: { folder in
                chats.defaultAccount(forProject: await folders.projectDirectoryName(of: folder))?.name
            },
            accounts: { [unowned self] in accountUsages },
            now: { Date() },
            codex: { CodexOffer(isInstalled: CodexBinaryLocator.standard().locate() != nil, isOn: codex.settings.isEnabled) },
            version: { agent in
                switch agent {
                case .claudeCode: return await AgentVersion.read(AgentVersion.claude(home: FileManager.default.homeDirectoryForCurrentUser))
                case .codex:
                    if let version = codex.limits.version { return version }
                    return await AgentVersion.read(CodexBinaryLocator.standard().locate())
                }
            },
            isTmuxAvailable: { tmux.isAvailable },
            liveChatCount: { controlRoom.live.count },
            pane: { controlRoomGrid.newChatPane(for: $0) },
            git: gitCheckouts,
            starter: chatStarter
        )
    }

    /// Control Room: every live chat and what its agent did and said (control room spec). One for the app's life; it
    /// reads only while its window is open.
    private(set) lazy var controlRoom: ControlRoomController = {
        let claudeStore = claudeCode.sessions.store
        let codexStore = codex.sessions.store
        let limits = claudeCode.limits
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ControlRoomController(
            claudeSessions: { claudeStore.sessions + claudeStore.blankSessions },
            codexSessions: { codexStore.sessions + codexStore.blankSessions },
            historyDirectories: [
                .claudeCode: [claudeStore.directory, ClaudeSessionStore.archiveDirectory(for: claudeStore.directory)],
                .codex: [codexStore.directory, ClaudeSessionStore.archiveDirectory(for: codexStore.directory)],
            ],
            words: TranscriptWordsSource(
                configDirectory: TranscriptWordsSource.instanceDirectory(home: home),
                codexSessions: CodexSessionFiles.root(home: home)
            ),
            tmux: workdeckTmux,
            activateClaude: { [unowned self] in claudeCode.sessions.activateSession(id: $0) },
            activateCodex: { [unowned self] in codex.sessions.activateSession(id: $0) },
            // Workdeck's tmux, found at each write; without tmux nothing is written.
            terminal: { WorkdeckTmuxController.installedTmux().map { TmuxChatTerminal(tmux: $0) } },
            usage: { limits.account(named: $0)?.store.snapshot },
            // The added Macs come from the support folder, which no test reads.
            otherMacs: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil ? macs.others : nil
        )
    }()

    /// The Mac's load at the bottom of Control Room (load bar spec); nothing is read while tests run.
    private(set) lazy var controlRoomLoad: LoadModel = {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return LoadModel(read: { nil }, chats: { [:] }) }
        let (reader, controlRoom) = (KernelLoadReader(), self.controlRoom)
        return LoadModel(read: { reader.read() }, chats: { controlRoom.loadChats })
    }()

    /// The weekly recap and Statistics across agents (Codex recap spec §5).
    private(set) lazy var recap = RecapController(
        composer: notch,
        settings: RecapSettings(),
        store: RecapStore.standard(),
        activity: SessionActivityMonitor()
    )

    private(set) lazy var instances = ClaudeInstancesController(
        store: ClaudeInstanceStore(),
        aliasFile: .standard(),
        launcher: TerminalAppLauncher.standard()
    )

    /// The chats Workdeck has read, shared by the Chats window and the notes' folder prompt: one cache of transcripts.
    private lazy var chatIndex = ChatIndex()

    private(set) lazy var chats = ChatsController(
        instances: instances,
        index: chatIndex,
        launcher: TerminalAppLauncher.standard(),
        liveSessions: { [unowned self] in
            // A chat resumed and not written to since is not listed, and is open all the same.
            let store = self.claudeCode.sessions.store
            return store.sessions + store.blankSessions
        },
        codexSessions: { [unowned self] in
            let store = self.codex.sessions.store
            return store.sessions + store.blankSessions
        },
        vscode: SystemVSCodeLauncher.standard(),
        tmux: workdeckTmux,
        runsInTmux: { [unowned self] in self.claudeCode.settings.runsTerminalChatsInTmux && self.workdeckTmux.isAvailable },
    )

    /// The Instances window: compares and copies skills, MCP servers, plugins and instructions (Instances spec §2).
    private(set) lazy var instancesCompare = InstancesCompareController(
        accounts: instances,
        launcher: TerminalAppLauncher.standard(),
        copier: SetupCopier(
            replacedRoot: WorkdeckPaths.standard().supportDirectory.appending(path: "Replaced"),
            now: { Date() }
        )
    )

    // MARK: Quick notes (quick notes spec §9)

    /// Reminders, shared by the panel and the cleanup. Asks for access on the first save only, never at launch, and
    /// opens EventKit only once it is needed.
    private lazy var notesStore = EventKitRemindersStore()

    /// Where agents ran: the folder prompt's suggestions.
    private lazy var notesFolders = NotesFolderSource(
        index: chatIndex,
        instances: { [unowned self] in instances.instances },
        liveCwds: { [unowned self] in
            (claudeCode.sessions.store.sessions + codex.sessions.store.sessions).compactMap(\.cwd)
        }
    )

    private(set) lazy var notes: NotesController = {
        let instances = self.instances
        let folders = notesFolders
        return NotesController(
            settings: NotesSettings(),
            store: notesStore,
            launcher: TerminalAppLauncher.standard(),
            instances: { instances.enabledInstances },
            codexBinary: { [unowned self] in offeredCodex },
            folderCandidates: { folders.candidates() },
            now: { Date() },
            tmux: workdeckTmux,
            runsInTmux: { [unowned self] in self.claudeCode.settings.runsTerminalChatsInTmux && self.workdeckTmux.isAvailable }
        )
    }()

    private(set) lazy var notesPanel = NotesPanelPresenter(
        model: NotesPanelModel(controller: notes, now: { Date() }),
        composer: notch,
        notchModel: (notch.presenter as? NotchPresenter)?.model
    )

    /// The key: a tap of right Option or right Command, or a recorded combination (spec §2).
    private(set) lazy var notesShortcuts = NotesShortcutMonitor(
        settings: notes.settings,
        poller: CGEventSourceKeyState(),
        hotKeys: CarbonHotKey(),
        onTap: { [unowned self] in toggleNotesPanel() }
    )

    private lazy var notesCleanup = NotesCleanup(
        store: notesStore,
        settings: notes.settings,
        archiveFolder: NotesCleanup.standardArchiveFolder(),
        now: { Date() }
    )

    private lazy var notesDemo = NotesDemo(
        controller: notes,
        model: notesPanel.model,
        open: { [unowned self] in notesPanel.open(takingKeyboard: false) },
        close: { [unowned self] in notesPanel.close() },
        isOpen: { [unowned self] in notesPanel.isOpen }
    )

    /// Opens the panel, or closes it when open (spec §2.1). While the demo plays in it, the key does nothing.
    private func toggleNotesPanel(opening: PanelTabRules.Opening = .shortcut) {
        guard !notesDemo.isShowing else { return }
        if !notesPanel.isOpen {
            // The folder prompt may ask in a moment: the chats are read meanwhile.
            notesFolders.refresh()
        }
        notesPanel.toggle(opening: opening)
    }

    /// Send Feedback in Settings → About (feedback spec): an email to the developer with the Copy Diagnostics report.
    private(set) lazy var feedback: FeedbackSender = {
        let claudeCode = self.claudeCode
        let codex = self.codex
        let tmuxServer = self.tmuxStarter
        return FeedbackSender(
            system: SystemFeedbackSystem(),
            folder: FileManager.default.temporaryDirectory.appending(path: "Workdeck-Feedback"),
            report: { @MainActor [unowned self] in
                await DiagnosticsReport.recent(claudeCode: claudeCode, codex: codex, tmuxServer: tmuxServer, macs: macs, visitors: visitors)
            },
            appVersion: HelperConstants.version(of: .main),
            macOS: FeedbackMail.macOSVersion(),
            model: FeedbackMail.modelIdentifier()
        )
    }()

    /// The `workdeck` command's link in `~/.local/bin` (CLI spec §4).
    private(set) lazy var commandLineTool = CommandLineToolController(
        link: .standard(home: FileManager.default.homeDirectoryForCurrentUser, bundle: .main)
    )

    /// This Mac's ID and key among other Macs, and what is kept of them (other Macs spec §4, §11).
    private lazy var macsStore = MacsStore(folder: MacsFolder(supportDirectory: WorkdeckPaths.standard().supportDirectory), facts: SystemMacFacts())

    /// The Macs seen from here, each linked while Workdeck runs (other Macs spec §4).
    private(set) lazy var macs = MacsController(
        store: macsStore, folder: MacsFolder(supportDirectory: WorkdeckPaths.standard().supportDirectory), facts: SystemMacFacts(),
        ssh: SystemSSH(), resolver: SSHResolver(ssh: SystemSSH(), configuration: nil), network: SystemNetworkChanges())

    /// What a Mac is added with, one of each for the command and Control Room (other Macs spec §5).
    private lazy var macFinder = MacFinder(
        browser: BonjourBrowser(), resolver: SSHResolver(ssh: SystemSSH(), configuration: nil), facts: SystemMacFacts(),
        home: FileManager.default.homeDirectoryForCurrentUser)
    private lazy var macAdder = MacAdder(
        store: macsStore, facts: SystemMacFacts(), macs: macs, ssh: SystemSSH(), resolver: SSHResolver(ssh: SystemSSH(), configuration: nil),
        home: FileManager.default.homeDirectoryForCurrentUser, isNetworkRefused: { [unowned self] in macFinder.isRefused })

    /// What Control Room shows of them, and adds and removes them with (other Macs spec §5, §6).
    private var controlRoomMacs: ControlRoomMacs {
        let adding = AddMacSources(
            finder: macFinder, adder: macAdder, macs: macs, added: { [macsStore] in macsStore.macs },
            isCommandLooking: { [macsLink] in macsLink.isLooking })
        return ControlRoomMacs(controller: macs, adding: adding, openMacsSettings: { [unowned self] in openMacsSettings() })
    }

    /// The same for the command (other Macs spec §5).
    private lazy var macsLink = AppMacsLink(
        visitors: visitors, macs: macs, adder: macAdder, finder: macFinder, added: { [macsStore] in macsStore.macs },
        isCardLooking: { [unowned self] in controlRoomGrid.dialogs.isAddingMac })

    /// Starts Workdeck's tmux server, for the command's socket and for the chats the app runs there (CLI spec §3.3):
    /// one starter, so starts asked for together run one after another.
    /// A separate instance of Workdeck bootstraps the server's job (`TmuxJobInstance`): one Workdeck bootstrapped itself
    /// is removed by loginwindow, with every chat, when Workdeck quits or crashes in front.
    let tmuxStarter = TmuxServerStarter(supportDirectory: WorkdeckPaths.standard().supportDirectory,
                                        // The instance bootstraps the standard job only.
                                        instance: {
                                            TmuxServerStarter.label(forSocket: WorkdeckTmux.socketName) == TmuxServerStarter.standardLabel
                                                ? TmuxJobInstance.current() : nil
                                        },
                                        call: TmuxSessions.runProcess)

    /// Workdeck's tmux as the notch, Chats and quick notes use it (CLI spec §6).
    private(set) lazy var workdeckTmux: WorkdeckTmuxController = {
        let launcher = TerminalAppLauncher.standard()
        return WorkdeckTmuxController(
            tmux: { WorkdeckTmuxController.installedTmux() },
            starter: tmuxStarter,
            // The bundled command, never one from `PATH`.
            workdeck: CommandLineToolLink.standard(home: FileManager.default.homeDirectoryForCurrentUser, bundle: .main).toolURL,
            launcher: launcher,
            scripts: SystemScriptRunner(),
            // Next to Terminal's own scripts.
            scriptFolder: launcher.directory
        )
    }()

    /// The Macs that see this one: their keys, invitations and links (other Macs spec §4, §5).
    private(set) lazy var visitors: VisitorsController = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return VisitorsController(
            store: macsStore,
            facts: SystemMacFacts(),
            keys: AuthorizedKeys(home: home, command: CommandLineToolLink.standard(home: home, bundle: .main).toolURL),
            hostKeys: LoopbackHostKeys()
        )
    }()

    /// The alerts of the chats this Mac sees on others (other Macs spec §9).
    private lazy var otherMacsAlerts = OtherMacsAlerts(
        others: macs.others, settings: notch.settings,
        isOn: { [unowned self] in notch.isAnyAgentEnabled },
        deliver: { [unowned self] in notch.refresh(alerts: $0) })

    /// What Settings → Macs opens in Control Room: the cards that add and remove a Mac (other Macs spec §5).
    func openAddMac() { controlRoomGrid.openAddMac() }
    func openRemoveMac(_ id: MacID) { controlRoomGrid.openRemoveMac(id) }

    /// Settings → General → Control Room.
    func openSetup() { controlRoomGrid.openSetup() }

    /// What Control Room's setup check reads and does.
    private var setupSources: SetupSources {
        let userName = SystemMacFacts().userName, workspace = SystemWorkspace()
        return SetupSources(
            controlRoom: controlRoom, settings: claudeCode.settings, sessions: claudeCode.sessions, codex: codex.sessions, tmux: workdeckTmux,
            app: settings, visitors: visitors, accounts: { [unowned self] in instances.enabledInstances.map(\.name) },
            userName: userName, facts: SystemSetupFacts(userName: userName), launcher: TerminalAppLauncher.standard(),
            openURL: { NSWorkspace.shared.open($0) },
            showTerminal: { workspace.applicationURL(forBundleID: "com.apple.Terminal").map(workspace.activateApplication) })
    }

    /// Settings, scrolled to its Macs.
    private func openMacsSettings() {
        visitors.asksForSettings = true
        WindowOpener.shared.open(WindowOpener.settings)
    }

    /// In-app updates through Sparkle (in-app updates spec §7); an inert updater while tests run.
    private(set) lazy var updates: UpdateController = {
        let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        let info = Bundle.main.infoDictionary ?? [:]
        let demo = self.demo
        let notch = self.notch
        return UpdateController(
            updater: isTesting ? InertUpdater() : SparkleUpdater(),
            defaults: .standard,
            installedVersion: info["CFBundleShortVersionString"] as? String ?? "",
            installedBuild: Int(info["CFBundleVersion"] as? String ?? "") ?? 0,
            isDemoActive: { demo.isActive },
            showAlert: { version in notch.refresh(alerts: [.updateAvailable(version: version)]) }
        )
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Unit tests are hosted in this app; keep them away from the real privileged helper.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        DescriptorLimit.raise()
        restartSignal = RestartSignal.install { [unowned self] in
            lidSleep.announceRestart()
            // What a quit from the menu would also do, except restoring sleep.
            demo.stop()
            recap.save()
            controlRoomGrid.dialogs.discard()
            macs.stop()
            appLink?.stop()
            visitors.stop()
        }
        Task { await lidSleep.refresh() }
        visitors.share(claude: claudeCode, codex: codex, notch: notch, tmux: workdeckTmux)
        // Before the socket: an old invitation is gone by the first request.
        visitors.start()
        startAppLink()
        instances.onAdded = { [unowned self] in claudeCode.instanceAdded($0) }
        instances.onRemoving = { [unowned self] in claudeCode.instanceRemoving($0) }
        claudeCode.limits.isAccountOn = { [unowned self] name in instances.isOn(named: name ?? ClaudeInstance.mainName) }
        recap.offAccounts = { [unowned self] in Set(instances.instances.filter { !instances.isOn($0) }.map(\.name)) }
        instances.onPowerChanged = { [unowned self] _, _ in
            claudeCode.accountPowerChanged()
            recap.accountPowerChanged()
            // The Chats window follows the accounts on by itself; an open Instances window reads again for the
            // accounts now on, and a closed one reads when it opens.
            instancesCompare.accountsChanged()
        }
        claudeCode.onOpenChats = { [unowned self] sessionID in
            Task { await chats.focus(onChat: sessionID) }
            WindowOpener.shared.open(ChatsWindow.id)
        }
        recap.onOpenStatistics = { WindowOpener.shared.open(StatisticsWindow.id) }
        claudeCode.planLabels = { [unowned self] in instances.plans }
        instances.onAccountsRefreshed = { [unowned self] skipped in
            claudeCode.limits.checkAccounts(skipping: skipped)
            claudeCode.refresh()
        }
        // Accounts the app link holds back stay unread by the refresh a noticed move starts (CLI settings spec §6.3).
        claudeCode.limits.onAccountChanged = { [unowned self] skipped in Task { await instances.refreshAccounts(skipping: skipped) } }
        Task { await instances.refreshAccounts() }
        claudeCode.setInstances(instances.instances)
        // Before the stores' first read: the interrupts they add are in no file.
        let controlRoom = self.controlRoom
        let controlRoomGrid = self.controlRoomGrid
        controlRoom.onOpenChange = { [unowned self] isOpen in
            presence.windowOpenChanged(isOpen)
            controlRoomGrid.windowOpenChanged(isOpen)
        }
        // Already made here, so the hook creates nothing; it is read at each call.
        workdeckTmux.showsInControlRoom = { controlRoomGrid.show(session: $0, isNew: $1) }
        // Asked for as a card opens: someone may have signed in since the accounts were read.
        controlRoomGrid.newChatSources = { [unowned self] in
            Task { await instances.refreshAccounts() }
            return newChatSources
        }
        controlRoomGrid.pastChats = pastChats
        controlRoomGrid.continuer = chatContinuer
        controlRoomGrid.accountsOn = { [unowned self] in instances.enabledInstances.map(\.name) }
        controlRoomGrid.limitSwitchSources = { [unowned self] in
            Task { await instances.refreshAccounts() }
            return limitSwitchSources(for: $0)
        }
        // The setup check and first run's card, for people only: no hosted test comes this far. That one not over the demo: the
        // next opening has it.
        controlRoomGrid.setupSources = { [unowned self] in setupSources }
        controlRoomGrid.mayGreet = { [demo] in !demo.isActive }
        controlRoomGrid.macs = controlRoomMacs
        // Reads the user's processes, so not in a hosted test either.
        controlRoom.unseenChats = UnseenChats(
            processes: SystemClaudeProcesses(),
            connectedAt: { [sessions = claudeCode.sessions] in sessions.isHooksConnected ? sessions.settings.hooksConnectedAt : nil },
            accountsWithoutHooks: { [sessions = claudeCode.sessions] in await sessions.accountsWithoutHooks() },
            known: { [unowned controlRoom] in controlRoom.knownClaudeProcesses })
        claudeCode.sessions.store.onEvents = { [chats] in
            controlRoom.receive($0, from: .claudeCode)
            chats.noteReports($0)
        }
        codex.sessions.store.onEvents = { controlRoom.receive($0, from: .codex) }
        notch.onAlert = { controlRoom.noteAlert($0, at: $1) }
        claudeCode.start()
        codex.start()
        recap.start()
        notes.onOpenPanel = { [unowned self] in
            // Notes opened by hover take the keyboard from the popover's row too.
            guard !notesPanel.isOpen || notesPanel.isGlancing else { return }
            toggleNotesPanel(opening: .popover)
        }
        // The Notes icon in the expanded notch (notch tabs spec §4).
        notch.onOpenNotes = { [unowned self] in
            guard !notesPanel.isOpen, !notesDemo.isShowing else { return }
            notesFolders.refresh()
            notesPanel.openFromNotch()
        }
        // Hover on a picked Notes tab (polish batch spec §4.2).
        notch.onHoverNotes = { [unowned self] in
            guard !notesPanel.isOpen, !notesDemo.isShowing else { return false }
            notesFolders.refresh()
            return notesPanel.openFromHover()
        }
        // Cleanup needs Reminders access; it does nothing until then, and runs once when the first save gets it.
        notes.onAccessGranted = { [unowned self] in Task { await notesCleanup.run() } }
        notesCleanup.start()
        notesShortcuts.start()
        demo.register(claudeCode)
        demo.register(recap)
        demo.register(notesDemo)
        demo.register(LoadDemo(load: controlRoomLoad))
        demo.register(UpdatesDemoParticipant(updates: updates))
        notch.onOpenReleaseNotes = { [unowned self] version in
            updates.showReleaseNotes(version: version)
            WindowOpener.shared.open(ReleaseNotesWindow.id)
        }
        visitors.onNewVisitor = { [unowned self] in notch.refresh(alerts: [.macConnected(name: $0)]) }
        notch.isMacListed = { [unowned self] name in visitors.visitors.contains { $0.name == name } }
        notch.onOpenMacsSettings = { [unowned self] in openMacsSettings() }
        updates.start()
        notch.otherMacs = { [unowned self] in macs.others.notchPart }
        notch.onOpenOtherMacsChat = { controlRoomGrid.showOtherMacsChat($0) }
        macs.others.onChange = { [unowned self] in
            otherMacsAlerts.changed($0)
            controlRoom.otherMacChanged($0)
        }
        MacAdder.removeLeftBehind()
        macs.start()
        // Only the kind is logged; the manual pass reads it after a real login.
        let kind = LaunchKind.detect(arguments: CommandLine.arguments, event: NSAppleEventManager.shared().currentAppleEvent)
        WorkdeckLog.app.notice("launch kind: \(kind.rawValue, privacy: .public)")
        presence.launched(kind)
    }

    /// Spotlight, Launchpad, Finder or the Dock while Workdeck runs.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        presence.reopened()
        return true
    }

    /// Keeps the SIGTERM handler alive (closed-lid persistence spec §3.4).
    private var restartSignal: (any DispatchSourceSignal)?

    /// The `workdeck` command's socket into the app: Closed-Lid Mode, Workdeck's tmux server, the settings and accounts,
    /// and other Macs' links (CLI spec §7.3, CLI settings spec §6, other Macs spec §4).
    private var appLink: AppLinkServer?

    private func startAppLink() {
        let support = WorkdeckPaths.standard().supportDirectory
        let starter = tmuxStarter
        let info = Bundle.main.infoDictionary ?? [:]
        let handler = AppLinkHandler(
            lid: lidSleep,
            tmux: { await starter.startInBackground() },
            settings: AppSettingsLink(
                settings: settings,
                lid: lidSleep,
                claudeCode: claudeCode,
                instances: instances,
                codex: codex,
                chats: chats,
                tmux: workdeckTmux,
                version: info["CFBundleShortVersionString"] as? String ?? "",
                build: Int(info["CFBundleVersion"] as? String ?? "") ?? 0
            ),
            visitors: visitors,
            macs: macsLink
        )
        let server = AppLinkServer(socketURL: AppLink.socketURL(supportDirectory: support), handler: handler)
        do {
            try server.start()
            appLink = server
        } catch {
            // The app goes on; only the command's requests are unavailable. The reason is named without the error's
            // text, which may hold the home folder's path.
            let reason = (error as? AppLinkSocket.Failure).map { "\($0)" } ?? "folder"
            WorkdeckLog.cli.error("socket did not start: \(reason, privacy: .public)")
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        demo.stop()
        recap.save()
        // Not in the tests' host, which has not started them: making them writes this Mac's key.
        if restartSignal != nil {
            controlRoomGrid.dialogs.discard()
            macs.stop()
            visitors.stop()
        }
        appLink?.stop()
        lidSleep.prepareForTermination()
    }
}
