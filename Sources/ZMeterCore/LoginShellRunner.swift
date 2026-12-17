import Foundation

/// Runs a command in a login zsh shell (`/bin/zsh -l -c`) with stdout capture,
/// discarded stderr, and timeout termination with `SIGKILL` escalation.
public enum LoginShellRunner {
    public static func run(
        _ command: String,
        timeout: TimeInterval,
        killGracePeriod: TimeInterval = 1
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

        let pid = process.processIdentifier
        let killItem = DispatchWorkItem {
            if process.isRunning {
                kill(pid, SIGKILL)
            }
        }
        let timeoutItem = DispatchWorkItem {
            if process.isRunning {
                process.terminate()
                DispatchQueue.global(qos: .utility).asyncAfter(
                    deadline: .now() + killGracePeriod,
                    execute: killItem
                )
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: .now() + timeout,
            execute: timeoutItem
        )

        let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        timeoutItem.cancel()
        killItem.cancel()

        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            return nil
        }
        return data
    }
}
