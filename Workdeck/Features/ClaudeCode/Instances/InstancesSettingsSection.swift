import AppKit
import SwiftUI

struct InstancesSettingsSection: View {
    @Bindable var controller: ClaudeInstancesController
    let claudeCode: ClaudeCodeController
    @Environment(\.openWindow) private var openWindow
    @State private var isAdding = false
    @State private var removing: ClaudeInstance?
    @State private var settingUpVSCode: ClaudeInstance?
    @State private var powerError: String?

    var body: some View {
        Section {
            ForEach(controller.instances) { instance in
                row(instance)
            }
            if let powerError {
                Text(powerError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            HStack {
                Button("Add Instance…") { isAdding = true }
                Spacer()
                Button("Compare…") {
                    openWindow(id: InstancesWindow.id)
                    NSApp.activate()
                }
                .help("Compare skills, MCP servers, plugins and instructions across instances")
                Button("Open Chats…") {
                    openWindow(id: ChatsWindow.id)
                    NSApp.activate()
                }
            }
        } header: {
            SettingsHeader("Claude Code · Instances", agent: .claudeCode)
        } footer: {
            Text("Each instance has its own login, settings, skills and plugins. Workdeck does not copy them.")
                .foregroundStyle(.secondary)
        }
        .sheet(isPresented: $isAdding) {
            AddInstanceSheet(controller: controller)
        }
        .sheet(item: $settingUpVSCode) { instance in
            VSCodeSetupSheet(instance: instance, account: controller.accounts[instance.name])
        }
        .alert(InstanceText.removeTitle(removing?.name ?? ""), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { instance in
            Button(InstanceText.removeButton, role: .destructive) { controller.remove(instance) }
            Button("Cancel", role: .cancel) {}
        } message: { instance in
            Text(InstanceText.removeMessage(instance, home: controller.home))
        }
        .terminalFailureAlert($controller.failedCommand)
        .alert(
            "Remove the alias yourself",
            isPresented: Binding(get: { controller.aliasLeftBehind != nil }, set: { if !$0 { controller.aliasLeftBehind = nil } }),
            presenting: controller.aliasLeftBehind
        ) { line in
            Button("Copy Line") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(line, forType: .string)
            }
            Button("OK", role: .cancel) {}
        } message: { line in
            Text(InstanceText.aliasLeftBehind + "\n" + line)
        }
        .onChange(of: controller.enabledInstances.map(\.name)) { powerError = nil }
        .task { await controller.refreshAccounts() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await controller.refreshAccounts() }
        }
    }

    /// What a row shows about its account being on or off; the row's body reads it.
    struct RowState: Equatable {
        let switchLabel: String
        let isOn: Bool
        let isSwitchEnabled: Bool
        let switchHelp: String?
        /// Replaces the connection line while the account is off.
        let offCaption: String?
        let isDimmed: Bool
    }

    static func rowState(for instance: ClaudeInstance, in controller: ClaudeInstancesController) -> RowState {
        let isOn = controller.isOn(instance)
        let isLastOn = isOn && controller.enabledInstances.count <= 1
        return RowState(
            switchLabel: InstanceText.switchLabel(instance.name),
            isOn: isOn,
            isSwitchEnabled: !isLastOn,
            switchHelp: isLastOn ? InstanceText.lastOnHelp : nil,
            offCaption: isOn ? nil : InstanceText.offCaption,
            isDimmed: !isOn
        )
    }

    /// Turns an account on or off; returns the text to show when the controller refuses.
    @discardableResult
    static func setOn(_ on: Bool, for instance: ClaudeInstance, in controller: ClaudeInstancesController) -> String? {
        do {
            try controller.setOn(instance, on)
            return nil
        } catch {
            return error.message
        }
    }

    private func row(_ instance: ClaudeInstance) -> some View {
        let state = Self.rowState(for: instance, in: controller)
        return LabeledContent {
            HStack {
                if !instance.isMain, controller.accounts[instance.name] == nil {
                    Button("Sign In…") { Task { await controller.signIn(instance) } }
                }
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([instance.directory])
                }
                if !instance.isMain {
                    Button("VS Code…") { settingUpVSCode = instance }
                        .help("Set up a VS Code profile that uses this account")
                    Button(InstanceText.removeAction, role: .destructive) { removing = instance }
                }
                // Last, at the row's trailing edge, so every row's switch lines up whatever buttons come before it.
                Toggle(state.switchLabel, isOn: Binding(
                    get: { controller.isOn(instance) },
                    set: { powerError = Self.setOn($0, for: instance, in: controller) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(!state.isSwitchEnabled)
                .helpIfAny(state.switchHelp)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(instance.name)
                    .foregroundStyle(state.isDimmed ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                Text("\(instance.displayPath(home: controller.home)) · \(instance.command)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(controller.accounts[instance.name].map { email in
                    "Signed in as \(email)" + (controller.plans[instance.name].map { " · \($0)" } ?? "")
                } ?? "Not signed in")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let off = state.offCaption {
                    Text(off)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !state.isDimmed, let summary = claudeCode.connectionSummary(for: instance) {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(summary.hasSuffix("✓") ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                }
                if let note = controller.aliasNotes[instance.name] {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                }
            }
        }
    }
}

private extension View {
    /// A tooltip only when there is text, so a control without help has none.
    @ViewBuilder
    func helpIfAny(_ text: String?) -> some View {
        if let text { help(text) } else { self }
    }
}

private struct AddInstanceSheet: View {
    let controller: ClaudeInstancesController
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var isAdding = false

    var body: some View {
        let problem = name.isEmpty ? nil : controller.validate(name)
        let preview = ClaudeInstance.extra(named: name.isEmpty ? InstanceText.namePrompt : name, home: controller.home)
        VStack(alignment: .leading, spacing: 0) {
            Form {
                TextField(InstanceText.nameLabel, text: $name, prompt: Text(InstanceText.namePrompt))
                if let message = problem?.message ?? controller.error {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                LabeledContent("Folder", value: preview.displayPath(home: controller.home))
                LabeledContent("Command", value: preview.command)
                Text("Workdeck adds the alias to ~/.zshrc (a backup is saved next to it) and opens Terminal so you can sign in with /login.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add") {
                    isAdding = true
                    Task {
                        if await controller.add(named: name) {
                            dismiss()
                        }
                        isAdding = false
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.isEmpty || problem != nil || isAdding)
            }
            .padding()
        }
        .frame(width: 420)
        .onAppear { controller.error = nil }
    }
}
