import Foundation

/// Reads bytes from a `FileHandle` in fixed-size chunks with an explicit upper bound.
public enum BoundedPipeReader {
    public static let defaultChunkSize = 64 * 1024

    public struct ReadResult: Equatable, Sendable {
        public let data: Data
        public let truncated: Bool

        public init(data: Data, truncated: Bool) {
            self.data = data
            self.truncated = truncated
        }
    }

    /// Reads up to `maxBytes` from `handle` in chunks of `chunkSize`.
    ///
    /// - Parameters:
    ///   - handle: The readable pipe `FileHandle`.
    ///   - maxBytes: Maximum number of bytes to retain in memory.
    ///   - chunkSize: Maximum bytes requested per `read(upToCount:)` call.
    ///   - drainOnLimit: When `true`, continues reading and discarding excess bytes until EOF
    ///     so the child process does not block on a full pipe buffer. When `false`, stops as
    ///     soon as the stream exceeds `maxBytes`.
    public static func readUpToLimit(
        from handle: FileHandle,
        maxBytes: Int,
        chunkSize: Int = defaultChunkSize,
        drainOnLimit: Bool = false
    ) throws -> ReadResult {
        let limit = max(0, maxBytes)
        let step = max(1, chunkSize)
        var buffer = Data()
        var truncated = false

        while true {
            let remaining = limit - buffer.count
            if remaining > 0 {
                let toRead = min(step, remaining)
                guard let chunk = try handle.read(upToCount: toRead), !chunk.isEmpty else {
                    break
                }
                buffer.append(chunk)
            } else {
                let probeSize = drainOnLimit ? step : 1
                guard let chunk = try handle.read(upToCount: probeSize), !chunk.isEmpty else {
                    break
                }
                truncated = true
                if !drainOnLimit {
                    break
                }
            }
        }

        return ReadResult(data: buffer, truncated: truncated)
    }
}

/// Coordinates idempotent `SIGTERM` termination with `SIGKILL` escalation for a child process.
final class SubprocessTerminator {
    private let process: Process
    private let killGracePeriod: TimeInterval
    private let lock = NSLock()
    private var triggered = false
    private let killItem: DispatchWorkItem

    init(process: Process, killGracePeriod: TimeInterval) {
        self.process = process
        self.killGracePeriod = killGracePeriod
        let targetPID = process.processIdentifier
        killItem = DispatchWorkItem {
            if process.isRunning {
                kill(targetPID, SIGKILL)
            }
        }
    }

    func terminate() {
        lock.lock()
        let shouldTerminate = !triggered
        triggered = true
        lock.unlock()
        guard shouldTerminate else { return }
        if process.isRunning {
            process.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(
                deadline: .now() + killGracePeriod,
                execute: killItem
            )
        }
    }

    func cancelPendingKill() {
        killItem.cancel()
    }
}
