import Foundation

/// Runs a command in a login zsh shell (`/bin/zsh -l -c`) with bounded stdout capture,
/// discarded stderr, and timeout/output-cap termination with `SIGKILL` escalation.
public enum LoginShellRunner {
    public static let defaultMaxOutputBytes = 128 * 1024

    public static func run(
        _ command: String,
        timeout: TimeInterval,
        killGracePeriod: TimeInterval = 1,
        maxOutputBytes: Int = defaultMaxOutputBytes
    ) -> Data? {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/zsh")
        process.arguments = ["-l", "-c", command]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }

        let terminator = SubprocessTerminator(process: process, killGracePeriod: killGracePeriod)
        let timeoutItem = DispatchWorkItem {
            terminator.terminate()
        }
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: .now() + timeout,
            execute: timeoutItem
        )

        let readResult: BoundedPipeReader.ReadResult?
        do {
            readResult = try BoundedPipeReader.readUpToLimit(
                from: pipe.fileHandleForReading,
                maxBytes: maxOutputBytes,
                drainOnLimit: false
            )
        } catch {
            readResult = nil
        }

        if readResult == nil || readResult?.truncated == true {
            timeoutItem.cancel()
            terminator.terminate()
            try? pipe.fileHandleForReading.close()
        }

        process.waitUntilExit()
        timeoutItem.cancel()
        terminator.cancelPendingKill()
        try? pipe.fileHandleForReading.close()

        guard let readResult, !readResult.truncated else { return nil }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            return nil
        }
        return readResult.data
    }
}
