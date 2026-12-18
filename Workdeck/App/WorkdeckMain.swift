import Foundation
import SwiftUI

/// Workdeck's entry point. Opened with `TmuxJobInstance.argument` alone, it is only the separate instance that
/// bootstraps the tmux server's launchd job, and it ends before any of the app starts (no menu bar item, no windows,
/// no helper connection). Otherwise it notes the executable it runs from, then runs the app.
@main
enum WorkdeckMain {
    static func main() {
        if CommandLine.arguments.count == 2, CommandLine.arguments[1] == TmuxJobInstance.argument {
            exit(TmuxJobInstance.runAsInstance())
        }
        TmuxJobInstance.noteLaunch()
        WorkdeckApp.main()
    }
}
