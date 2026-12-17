import Foundation
import ZMeterCore

let result = ZMeterCLIRunner.run(arguments: Array(CommandLine.arguments.dropFirst()))

if !result.stdout.isEmpty {
    let line = result.stdout.hasSuffix("\n") ? result.stdout : result.stdout + "\n"
    if let data = line.data(using: .utf8) {
        FileHandle.standardOutput.write(data)
    }
}

if !result.stderr.isEmpty {
    let line = result.stderr.hasSuffix("\n") ? result.stderr : result.stderr + "\n"
    if let data = line.data(using: .utf8) {
        FileHandle.standardError.write(data)
    }
}

exit(result.exitCode)
