import Foundation

public extension ProviderCredentialRegistry {
    static let defaultGHCLICandidatePaths: [String] = [
        "/opt/homebrew/bin/gh",
        "/usr/local/bin/gh",
        "/usr/bin/gh"
    ]

    /// Resolves a local editor web-session credential (e.g. Cursor's `state.vscdb`) when available.
    static func resolveLocalWebSessionCredential(
        for rawProviderKey: String,
        cursorStateDBURL: URL? = nil
    ) -> WebSessionCredential? {
        let descriptor = resolvedDescriptor(for: rawProviderKey)
        guard descriptor.supportsLocalCursorState,
              let dbURL = cursorStateDBURL,
              let localToken = CursorLocalTokenReader.readAccessToken(at: dbURL) else { return nil }
        return .localToken(localToken)
    }

    /// Runs `gh auth token` with a bounded timeout and output cap to resolve a local GitHub token.
    static func readGitHubCLIToken(
        timeout: TimeInterval = 3,
        maxOutputBytes: Int = 4096,
        candidatePaths: [String] = defaultGHCLICandidatePaths
    ) -> String? {
        guard let executablePath = candidatePaths.first(where: {
            FileManager.default.isExecutableFile(atPath: $0)
        }) else { return nil }
        guard let outputData = runBoundedGHAuthToken(
            executablePath: executablePath,
            timeout: timeout,
            maxOutputBytes: maxOutputBytes
        ) else { return nil }
        guard let raw = String(bytes: outputData, encoding: .utf8) else { return nil }
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, !token.contains("\n"), !token.contains("\r") else { return nil }
        ZMeterLogger.registerSensitiveValue(token, forKey: KeychainStore.providerAccount(for: "copilot"))
        return token
    }
}

private extension ProviderCredentialRegistry {
    static func runBoundedGHAuthToken(
        executablePath: String,
        timeout: TimeInterval,
        maxOutputBytes: Int
    ) -> Data? {
        let process = Process()
        process.executableURL = URL(filePath: executablePath)
        process.arguments = ["auth", "token"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }

        let terminator = SubprocessTerminator(process: process, killGracePeriod: 0.5)
        let timeoutItem = DispatchWorkItem { terminator.terminate() }
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: .now() + max(0.5, timeout),
            execute: timeoutItem
        )

        let readResult = try? BoundedPipeReader.readUpToLimit(
            from: pipe.fileHandleForReading,
            maxBytes: max(1, maxOutputBytes),
            drainOnLimit: false
        )
        if readResult == nil || readResult?.truncated == true {
            timeoutItem.cancel()
            terminator.terminate()
            try? pipe.fileHandleForReading.close()
        }

        process.waitUntilExit()
        timeoutItem.cancel()
        terminator.cancelPendingKill()
        try? pipe.fileHandleForReading.close()

        let exitedCleanly = process.terminationReason == .exit && process.terminationStatus == 0
        guard let readResult, !readResult.truncated, exitedCleanly else { return nil }
        return readResult.data
    }
}
