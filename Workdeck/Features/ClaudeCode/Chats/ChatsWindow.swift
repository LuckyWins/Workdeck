import AppKit
import SwiftUI

/// The Claude Code Chats window (spec §3.2).
struct ChatsWindow: View {
    static let id = "claude-chats"

    @Bindable var controller: ChatsController

    var body: some View {
        VStack(spacing: 0) {
            projectBar
            Divider()
            content
        }
            .searchable(text: $controller.search, placement: .toolbar, prompt: "Title or project")
            .toolbar {
                ToolbarItem {
                    Picker("Period", selection: $controller.period) {
                        ForEach(ChatsController.Period.allCases) { period in
                            Text(period.rawValue).tag(period)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                ToolbarItem {
                    Button {
                        Task { await controller.reload() }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .help("Refresh")
                }
            }
            .safeAreaInset(edge: .bottom) {
                if controller.enabledInstances.count < 2 {
                    Text(controller.noOtherAccountNotice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(8)
                }
            }
            .frame(minWidth: 520, minHeight: 360)
            .background(TmuxRefresh(controller: controller))
            .task { await controller.reload() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await controller.reload() }
            }
            .alert(
                "This chat is open",
                isPresented: Binding(get: { controller.pendingContinue != nil }, set: { if !$0 { controller.pendingContinue = nil } }),
                presenting: controller.pendingContinue
            ) { pending in
                if pending.inTmux {
                    Button("Attach to It") { Task { await controller.attachOrContinue(pending) } }
                }
                Button("Continue Anyway") { Task { await controller.confirm(pending) } }
                Button("Cancel", role: .cancel) { controller.pendingContinue = nil }
            } message: { pending in
                Text(pending.inTmux
                    ? "This chat is open in Workdeck's tmux on this Mac. Writing to it from two places corrupts it."
                    : "This chat is open in \(pending.hostName). Writing to it from two places corrupts it; close it there first.")
            }
            .alert(
                "Couldn’t continue the chat",
                isPresented: Binding(get: { controller.actionError != nil }, set: { if !$0 { controller.actionError = nil } }),
                presenting: controller.actionError
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { message in
                Text(message)
            }
            .modifier(ChatEndAlerts(controller: controller))
            .terminalFailureAlert($controller.failedCommand)
    }

    private var projectBar: some View {
        let chips = controller.projectChips
        let selected = controller.visibleProject
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if controller.showsAccountFilter {
                    ForEach(controller.enabledInstances) { instance in
                        AccountChipButton(
                            name: instance.name,
                            tint: instance.isMain ? Color.secondary : Color.purple,
                            isSelected: controller.selectedAccount == instance.name
                        ) {
                            controller.toggleAccount(instance.name)
                        }
                    }
                    Divider()
                        .frame(height: 16)
                        .padding(.horizontal, 2)
                }
                ProjectChipButton(name: "All", count: chips.reduce(0) { $0 + $1.count }, isSelected: selected == nil) {
                    controller.selectedProject = nil
                }
                ForEach(chips) { chip in
                    ProjectChipButton(name: chip.title, count: chip.count, isSelected: selected == chip.id) {
                        controller.selectedProject = chip.id
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private var content: some View {
        let groups = controller.groups
        if groups.isEmpty, controller.isLoading {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if groups.isEmpty {
            ContentUnavailableView("No chats yet.", systemImage: "bubble.left.and.bubble.right")
        } else {
            List {
                ForEach(groups) { group in
                    Section {
                        ForEach(group.chats, id: \.rowID) { chat in
                            ChatRow(chat: chat, controller: controller)
                        }
                    } header: {
                        ProjectHeader(group: group, controller: controller)
                    }
                }
            }
        }
    }
}

private struct ChatRow: View {
    let chat: ChatSummary
    let controller: ChatsController
    @State private var isHovering = false
    @State private var unlinking: ClaudeInstance?
    /// The account chooser that a Terminal or VS Code button opened.
    @State private var choosing: ChatsController.Destination?

    var body: some View {
        let canOpen = controller.projectExists(chat)
        let inTmux = controller.tmuxName(of: chat) != nil
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(ChatsText.title(of: chat))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    ChatTag(text: chat.owner)
                    ForEach(chat.linkedInto, id: \.self) { name in
                        ChatTag(text: "→ \(name)", tint: .purple)
                    }
                    if controller.liveSession(of: chat) != nil {
                        ChatTag(text: "live", tint: .green)
                    }
                    if inTmux {
                        ChatTag(text: "● tmux")
                            .help("This chat runs in Workdeck's tmux.")
                    }
                    if chat.isSplit {
                        ChatTag(text: "split", tint: .orange)
                            .help("This linked copy split from its chat: a program rewrote one of the two files, so new messages in one no longer show in the other.")
                    }
                    Text("\(ChatsText.age(chat.modifiedAt, now: Date())) · \(ChatsText.size(chat.size))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if isHovering || choosing != nil {
                let account = controller.accountToOpen(for: chat)
                if inTmux {
                    Button("Attach") { Task { await controller.attach(chat) } }
                        .help("Attach to it in Terminal")
                        // Continue with Another Account… in the menu chooses here, among the accounts but the owner.
                        .popover(isPresented: chooserBinding(.terminal), arrowEdge: .bottom) {
                            chooser(.terminal, among: controller.targets(for: chat))
                        }
                } else {
                    Button("Terminal") { open(.terminal, on: account) }
                        .disabled(!canOpen)
                        .help(account.map { "Open in Terminal as \($0.name)" } ?? "Open in Terminal as…")
                        .popover(isPresented: chooserBinding(.terminal), arrowEdge: .bottom) { chooser(.terminal) }
                }
                if controller.canOpenVSCode {
                    Button("VS Code") { open(.vscode, on: account) }
                        .disabled(!canOpen)
                        .help(account.map { "Open in VS Code as \($0.name)" } ?? "Open in VS Code as…")
                        .popover(isPresented: chooserBinding(.vscode), arrowEdge: .bottom) { chooser(.vscode) }
                }
                if hasMenuActions {
                    Menu {
                        menuActions
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("More")
                }
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .contextMenu { menuActions }
        // The Terminal chooser hangs from Terminal or Attach; when one replaces the other it is closed.
        .onChange(of: inTmux) {
            if choosing == .terminal { choosing = nil }
        }
        .help(canOpen ? "" : "The project folder is gone.")
        .alert(
            "Unlink from \(unlinking?.name ?? "")?",
            isPresented: Binding(get: { unlinking != nil }, set: { if !$0 { unlinking = nil } }),
            presenting: unlinking
        ) { target in
            Button("Unlink", role: .destructive) { Task { await controller.unlink(chat, from: target) } }
            Button("Cancel", role: .cancel) {}
        } message: { target in
            Text("Close this chat in \(target.name) first, or it continues there as a separate copy. The chat itself is not changed.")
        }
    }

    /// Opens on the project's default account at once; without one, asks which account.
    private func open(_ destination: ChatsController.Destination, on account: ClaudeInstance?) {
        guard let account else {
            choosing = destination
            return
        }
        Task { await controller.continueChat(chat, in: account, destination: destination) }
    }

    /// Each button anchors its own chooser, so it opens right under the button.
    private func chooserBinding(_ destination: ChatsController.Destination) -> Binding<Bool> {
        Binding(get: { choosing == destination }, set: { if !$0, choosing == destination { choosing = nil } })
    }

    /// `among` is every account unless given.
    private func chooser(_ destination: ChatsController.Destination, among instances: [ClaudeInstance]? = nil) -> some View {
        AccountChooser(
            title: destination == .vscode ? "Open in VS Code as…" : "Open in Terminal as…",
            instances: instances ?? controller.enabledInstances,
            plans: controller.instances.plans
        ) { instance in
            choosing = nil
            Task { await controller.continueChat(chat, in: instance, destination: destination) }
        }
    }

    /// The `…` and context menus: continuing a chat in Workdeck's tmux with an account (its Attach button takes the
    /// place of Terminal), links, and ending a chat there.
    @ViewBuilder
    private var menuActions: some View {
        if controller.canContinueWithAnotherAccount(chat) {
            Button("Continue with Another Account…") { choosing = .terminal }
                .disabled(!controller.projectExists(chat))
            if hasLinkActions {
                Divider()
            }
        }
        linkActions
        if controller.canEnd(chat) {
            if hasLinkActions || controller.canContinueWithAnotherAccount(chat) {
                Divider()
            }
            Button("End Chat…") { Task { await controller.askToEnd(chat) } }
        }
    }

    /// Opening is on the Terminal, Attach and VS Code buttons.
    @ViewBuilder
    private var linkActions: some View {
        ForEach(controller.linkTargets(for: chat)) { target in
            Button("Link to \(target.name)") {
                Task { await controller.link(chat, into: target) }
            }
        }
        let linked = controller.linkedInstances(of: chat)
        if !linked.isEmpty {
            if !controller.linkTargets(for: chat).isEmpty {
                Divider()
            }
            ForEach(linked) { target in
                Button("Unlink from \(target.name)…") {
                    unlinking = target
                }
            }
        }
    }

    private var hasLinkActions: Bool {
        !controller.linkTargets(for: chat).isEmpty || !controller.linkedInstances(of: chat).isEmpty
    }

    private var hasMenuActions: Bool {
        hasLinkActions || controller.canContinueWithAnotherAccount(chat) || controller.canEnd(chat)
    }

}

/// The question before a chat is ended, and why one was not.
private struct ChatEndAlerts: ViewModifier {
    @Bindable var controller: ChatsController

    func body(content: Content) -> some View {
        content
            .alert(
                ChatEnd.title,
                isPresented: Binding(get: { controller.pendingEnd != nil }, set: { if !$0 { controller.pendingEnd = nil } }),
                presenting: controller.pendingEnd
            ) { question in
                Button(ChatEnd.confirm, role: .destructive) { Task { await controller.confirmEnd(question) } }
                // Return pressed by habit ends nothing.
                Button(ChatEnd.cancel, role: .cancel) {}
                    .keyboardShortcut(.defaultAction)
            } message: { question in
                Text(verbatim: ChatsText.endMessage(question))
            }
            .alert(
                controller.endError ?? "",
                isPresented: Binding(get: { controller.endError != nil }, set: { if !$0 { controller.endError = nil } })
            ) {
                Button("OK", role: .cancel) {}
            }
            .background(ChatEndSheets(controller: controller))
            .onDisappear { controller.windowClosed() }
    }
}

/// The window's side of the question: Escape, and what is raised next waits until the sheet before is gone.
struct ChatEndSheets: NSViewRepresentable {
    let controller: ChatsController

    func makeNSView(context: Context) -> SheetsView {
        let view = SheetsView()
        view.controller = controller
        controller.untilAlertsClose = { [weak view] in await view?.untilSheetsClose() }
        return view
    }

    func updateNSView(_ view: SheetsView, context: Context) {}

    final class SheetsView: NSView {
        weak var controller: ChatsController?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            monitor.map(NSEvent.removeMonitor)
            monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return take(event)
            }
        }

        /// A button of an alert has one key: with Return on Cancel, Escape would do nothing. Only this window's and its
        /// sheet's counts, and is taken (`nil`): elsewhere it stops an agent or closes something else.
        func take(_ event: NSEvent) -> NSEvent? {
            guard event.keyCode == 53, let controller, controller.pendingEnd != nil, let window,
                  event.window === window || event.window?.sheetParent === window else { return event }
            controller.pendingEnd = nil
            return nil
        }

        /// At least one turn, in which the view sees that the alert was answered.
        func untilSheetsClose() async {
            repeat {
                try? await Task.sleep(for: .milliseconds(50))
            } while window?.attachedSheet != nil && !Task.isCancelled
        }
    }
}

/// Lists Workdeck's tmux panes again when the window appears and when a live session starts or ends, so the
/// `● tmux` tags follow. A view of its own: session changes then redraw neither the list nor the bar.
private struct TmuxRefresh: View {
    let controller: ChatsController

    var body: some View {
        Color.clear
            .task(id: controller.livePIDs) { await controller.refreshTmux() }
    }
}

/// A project's section header: its title, and on hover a new chat in Terminal or VS Code and the default account (spec §16).
private struct ProjectHeader: View {
    let group: ChatsController.Group
    let controller: ChatsController
    @State private var isHovering = false
    @State private var choosing: ChatsController.Destination?

    var body: some View {
        let canOpen = controller.projectFolder(of: group) != nil
        let account = controller.defaultAccount(forProject: group.id)
        HStack(spacing: 8) {
            Text(group.title)
            if let account {
                ChatTag(text: account.name, tint: account.isMain ? .secondary : .purple)
                    .help("Opens on \(account.name) by default")
            }
            Spacer(minLength: 8)
            if isHovering || choosing != nil {
                Button("Terminal") { open(.terminal, on: account) }
                    .disabled(!canOpen)
                    .help(account.map { "New chat in Terminal as \($0.name)" } ?? "New chat in Terminal as…")
                    .popover(isPresented: chooserBinding(.terminal), arrowEdge: .bottom) { chooser(.terminal) }
                if controller.canOpenVSCode {
                    Button("VS Code") { open(.vscode, on: account) }
                        .disabled(!canOpen)
                        .help(account.map { "New chat in VS Code as \($0.name)" } ?? "New chat in VS Code as…")
                        .popover(isPresented: chooserBinding(.vscode), arrowEdge: .bottom) { chooser(.vscode) }
                }
                if controller.showsDefaultAccountMenu {
                    Menu {
                        defaultAccountPicker
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Project")
                }
            }
        }
        .controlSize(.small)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .contextMenu {
            if controller.showsDefaultAccountMenu {
                defaultAccountPicker
            }
        }
        .help(canOpen ? "" : "The project folder is gone.")
    }

    private var defaultAccountPicker: some View {
        Picker("Default Account", selection: Binding(
            get: { controller.defaultAccount(forProject: group.id)?.name },
            set: { controller.setDefaultAccount($0, forProject: group.id) }
        )) {
            Text("Ask Each Time").tag(String?.none)
            ForEach(controller.enabledInstances) { instance in
                Text(instance.name).tag(Optional(instance.name))
            }
        }
        .pickerStyle(.menu)
    }

    /// Opens on the project's default account at once; without one, asks which account.
    private func open(_ destination: ChatsController.Destination, on account: ClaudeInstance?) {
        guard let account else {
            choosing = destination
            return
        }
        Task { await controller.newChat(in: group, on: account, destination: destination) }
    }

    private func chooserBinding(_ destination: ChatsController.Destination) -> Binding<Bool> {
        Binding(get: { choosing == destination }, set: { if !$0, choosing == destination { choosing = nil } })
    }

    private func chooser(_ destination: ChatsController.Destination) -> some View {
        AccountChooser(
            title: destination == .vscode ? "New chat in VS Code as…" : "New chat in Terminal as…",
            instances: controller.enabledInstances,
            plans: controller.instances.plans
        ) { instance in
            choosing = nil
            Task { await controller.newChat(in: group, on: instance, destination: destination) }
        }
    }
}

/// "Open in … as…": the accounts to open a chat with, colored like their tags (main neutral, others purple).
private struct AccountChooser: View {
    let title: String
    let instances: [ClaudeInstance]
    let plans: [String: String]
    let choose: (ClaudeInstance) -> Void
    @State private var hovered: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.bottom, 4)
            ForEach(instances) { instance in
                Button {
                    choose(instance)
                } label: {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(instance.isMain ? Color.secondary : Color.purple)
                            .frame(width: 8, height: 8)
                        Text(instance.name)
                        Spacer(minLength: 16)
                        Text(plans[instance.name] ?? "")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 5)
                            .fill(hovered == instance.name ? Color.accentColor.opacity(0.15) : .clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? instance.name : nil }
            }
        }
        .padding(8)
        .frame(minWidth: 220)
    }
}

/// An account filter chip: a colored dot and the name, outlined while selected.
private struct AccountChipButton: View {
    let name: String
    let tint: Color
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Circle()
                    .fill(tint)
                    .frame(width: 7, height: 7)
                Text(name)
                    .lineLimit(1)
            }
            .font(.callout)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(isSelected ? AnyShapeStyle(tint.opacity(0.25)) : AnyShapeStyle(.quaternary), in: Capsule())
            .overlay(Capsule().strokeBorder(isSelected ? tint : .clear, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(isSelected ? "Show every account's chats" : "Show the chats \(name) can open")
    }
}

private struct ProjectChipButton: View {
    let name: String
    let count: Int
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(name)
                    .lineLimit(1)
                Text("\(count)")
                    .foregroundStyle(isSelected ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.secondary))
            }
            .font(.callout)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct ChatTag: View {
    let text: String
    var tint: Color = .secondary

    var body: some View {
        Text(text)
            .font(.caption2.monospaced())
            .foregroundStyle(tint)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(tint.opacity(0.12), in: Capsule())
    }
}
