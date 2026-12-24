import SwiftUI

/// The app; `WorkdeckMain` runs it.
struct WorkdeckApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    /// The windows' restoration is off, so that none opens by itself at login; `WindowFrameKeeper` keeps where and how
    /// large each was instead.
    var body: some Scene {
        MenuBarExtra {
            PopoverView(controller: appDelegate.lidSleep, claudeCode: appDelegate.claudeCode, codex: appDelegate.codex, notes: appDelegate.notes, recap: appDelegate.recap, demo: appDelegate.demo, updates: appDelegate.updates)
        } label: {
            MenuBarLabel(lidSleep: appDelegate.lidSleep, claudeCode: appDelegate.claudeCode)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsContent(appDelegate: appDelegate)
        }

        Window(ControlRoomText.title, id: ControlRoomWindow.id) {
            ControlRoomWindow(controller: appDelegate.controlRoom, grid: appDelegate.controlRoomGrid, load: appDelegate.controlRoomLoad)
                .background(WindowFrameKeeper(key: WindowFrameKeeper.key(forWindow: ControlRoomWindow.id)))
        }
        .defaultSize(width: 1400, height: 900)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        Window("Claude Code Chats", id: ChatsWindow.id) {
            ChatsWindow(controller: appDelegate.chats)
                .background(WindowFrameKeeper(key: WindowFrameKeeper.key(forWindow: ChatsWindow.id)))
        }
        .defaultSize(width: 640, height: 520)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        Window("Instances", id: InstancesWindow.id) {
            InstancesWindow(controller: appDelegate.instancesCompare)
                .background(WindowFrameKeeper(key: WindowFrameKeeper.key(forWindow: InstancesWindow.id)))
        }
        .defaultSize(width: 900, height: 600)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        Window("Statistics", id: StatisticsWindow.id) {
            StatisticsWindow(controller: appDelegate.recap.statistics)
                .background(WindowFrameKeeper(key: WindowFrameKeeper.key(forWindow: StatisticsWindow.id)))
        }
        .defaultSize(width: 460, height: 680)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        Window("Release Notes", id: ReleaseNotesWindow.id) {
            ReleaseNotesWindow(updates: appDelegate.updates)
                .background(WindowFrameKeeper(key: WindowFrameKeeper.key(forWindow: ReleaseNotesWindow.id)))
        }
        .defaultSize(width: 560, height: 420)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
    }
}

/// Settings once it is open and not before: the Macs it lists come with this Mac's key, which the tests' host, whose scenes
/// are made too, must not write.
private struct SettingsContent: View {
    let appDelegate: AppDelegate

    var body: some View {
        SettingsView(settings: appDelegate.settings, controller: appDelegate.lidSleep, claudeCode: appDelegate.claudeCode, instances: appDelegate.instances, codex: appDelegate.codex, notes: appDelegate.notes, notesShortcuts: appDelegate.notesShortcuts, demo: appDelegate.demo, updates: appDelegate.updates, feedback: appDelegate.feedback, commandLineTool: appDelegate.commandLineTool, tmux: appDelegate.workdeckTmux, tmuxServer: appDelegate.tmuxStarter, macs: appDelegate.macs, visitors: appDelegate.visitors, openAddMac: appDelegate.openAddMac, openRemoveMac: appDelegate.openRemoveMac, openSetup: appDelegate.openSetup)
    }
}
