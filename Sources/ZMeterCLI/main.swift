import Foundation
import ZMeterCore

let result = ZMeterCLIRunner.run(
    arguments: Array(CommandLine.arguments.dropFirst()),
    stdinProvider: {
        guard let read = try? BoundedPipeReader.readUpToLimit(
            from: FileHandle.standardInput,
            maxBytes: 64 * 1024,
            drainOnLimit: false
        ) else {
            return nil
        }
        return String(bytes: read.data, encoding: .utf8)
    }
)

if !result.stdout.isEmpty {
    let line = result.stdout.hasSuffix("\n") ? result.stdout : result.stdout + "\n"
    if let data = line.data(using: .utf8) {
        try? FileHandle.standardOutput.write(contentsOf: data)
    }
}

if !result.stderr.isEmpty {
    let line = result.stderr.hasSuffix("\n") ? result.stderr : result.stderr + "\n"
    if let data = line.data(using: .utf8) {
        try? FileHandle.standardError.write(contentsOf: data)
    }
}

exit(result.exitCode)
