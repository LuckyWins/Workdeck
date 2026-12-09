import Foundation

// workdeck: Workdeck in the terminal. Its logic is CLIRunner in CLIKit.
let result = await CLIRunner.run(Array(CommandLine.arguments.dropFirst()), environment: .standard())
if !result.out.isEmpty {
    try? FileHandle.standardOutput.write(contentsOf: Data(result.out.utf8))
}
if !result.err.isEmpty {
    try? FileHandle.standardError.write(contentsOf: Data(result.err.utf8))
}
exit(result.code)
