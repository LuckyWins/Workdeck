import SwiftUI

/// Under the list, while something for this Mac's chats is missing (other Macs clarity spec §6): what, the way to the setup
/// card, and an × that hides it until something else goes missing. Clicks only: the keyboard stays where it is.
struct ControlRoomSetupLine: View {
    let model: SetupModel
    let open: () -> Void

    /// The words: `#FFC266`; the orange every other text has.
    private static let text = ControlRoomDialogCardMetrics.color(0xFF, 0xC2, 0x66, light: ControlRoomTextColor.orange)

    var body: some View {
        if let item = model.firstMissing {
            HStack(spacing: 8) {
                Text(verbatim: ControlRoomText.setupLine(SetupRow(item: item, step: model.step(of: item))))
                    .font(.system(size: 11.5))
                    .lineSpacing(ControlRoomSetupCardMetrics.lineSpacing(size: 11.5, height: 1.35))
                    .foregroundStyle(Color(nsColor: Self.text))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ControlRoomCardButton(title: ControlRoomText.setupOpen, isSmall: true, action: open)
                Button(action: model.hideLine) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ControlRoomCardPressStyle())
                .focusable(false)
                .help(ControlRoomText.setupHide)
                .accessibilityLabel(ControlRoomText.setupHide)
            }
            .padding(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 6))
            .background(Color(nsColor: ControlRoomChoiceMetrics.high).opacity(0.14), in: .rect(cornerRadius: 9))
            // The list's rows go by under it.
            .background(.background, in: .rect(cornerRadius: 9))
            .padding(8)
            .accessibilityElement(children: .contain)
        }
    }
}

/// Has the setup check look at this Mac while its card shows or the list has room for its line: as either comes, as the window
/// becomes key, as Workdeck's hooks or accounts change, and every 2 s for tmux while Terminal installs it.
struct ControlRoomSetupWatch: View {
    let grid: ControlRoomGridController
    /// The list is not collapsed.
    let hasLine: Bool
    var clock: any Clock<Duration> = ContinuousClock()

    private static let interval: Duration = .seconds(2)

    /// What a new look is for.
    private struct Occasion: Equatable {
        /// The card's opening; `nil` while it does not show.
        var card: Int?
        var kept: [String]
    }

    var body: some View {
        if let setup = grid.setup, hasLine || isCardOpen {
            let card = isCardOpen
            WindowKeyWatch { Task { await setup.refresh(all: card) } }
                .task(id: Occasion(card: card ? grid.dialogs.openings : nil, kept: setup.kept)) { await setup.refresh(all: card) }
                .task(id: setup.isInstalling) {
                    while setup.isInstalling, (try? await clock.sleep(for: Self.interval)) != nil { setup.lookForTmux() }
                }
        }
    }

    private var isCardOpen: Bool {
        if case .setup = grid.dialogs.open { true } else { false }
    }
}
