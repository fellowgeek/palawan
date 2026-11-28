import CoastCommands
import Foundation

do {
    try await CoastCLI.run(Array(CommandLine.arguments.dropFirst()))
} catch is CancellationError {
    FileHandle.standardError.write(Data("Export cancelled.\n".utf8))
    exit(130)
} catch {
    FileHandle.standardError.write(Data(("palawan-cli: " + error.localizedDescription + "\nRun palawan-cli --help for options and ranges.\n").utf8))
    exit(1)
}
