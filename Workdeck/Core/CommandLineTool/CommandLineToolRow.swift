import SwiftUI

/// The Settings → General row for the `workdeck` command (CLI spec §4).
struct CommandLineToolRow: View {
    let controller: CommandLineToolController

    var body: some View {
        LabeledContent("Command Line Tool") {
            VStack(alignment: .trailing, spacing: 2) {
                HStack {
                    switch controller.status {
                    case .installed:
                        Text("~/.local/bin/workdeck").foregroundStyle(.secondary)
                        Label("Installed", systemImage: "checkmark").foregroundStyle(.green)
                    case .missing:
                        Text("Run Workdeck from a terminal, also over SSH.").foregroundStyle(.secondary)
                        Button("Install") { Task { await controller.install() } }
                    case .translocated:
                        Text("Move Workdeck to Applications first.").foregroundStyle(.secondary)
                    case .otherCopy:
                        Text("Points to another copy of Workdeck.").foregroundStyle(.secondary)
                        Button("Fix") { Task { await controller.install() } }
                    case .foreignFile:
                        Text("~/.local/bin/workdeck is another program; Workdeck leaves it alone.")
                            .foregroundStyle(.secondary)
                    }
                }
                if controller.status == .installed, controller.pathHint {
                    Text("~/.local/bin is not on your PATH. Add export PATH=\"$HOME/.local/bin:$PATH\" to ~/.zshrc.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let message = controller.errorMessage {
                    Text(message).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .task { await controller.refresh() }
    }
}
