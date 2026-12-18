import Foundation
import SwiftUI

/// Workdeck's entry point. Opened with `TmuxJobInstance.argument` alone, it is only the separate instance that
/// bootstraps the tmux server's launchd job, and it ends before any of the app starts (no menu bar item, no windows,
/// no helper connection); with that argument among others it ends at once. Otherwise it notes the build it runs from,
/// then runs the app.
@main
enum WorkdeckMain {
    static func main() {
        switch TmuxJobInstance.launch(CommandLine.arguments) {
        case .instance: exit(TmuxJobInstance.runAsInstance())
        case .refused: exit(2)
        case .app: break
        }
        TmuxJobInstance.noteLaunch()
        WorkdeckApp.main()
    }
}
