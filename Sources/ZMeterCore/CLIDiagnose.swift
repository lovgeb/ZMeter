import Foundation

private struct DiagnoseFetchOutcome {
    let sourceHealth: [SourceHealth]
    let detectedKeys: Set<String>
    let fetchError: String?
}

extension ZMeterCLIRunner {
    func runDiagnose(options: ZMeterCLIOptions, now: Date) -> ZMeterCLIOutput {
        do {
            let targetDefaults = try resolveTargetDefaults(for: options)
            let service = resolveService(for: targetDefaults)
            let descriptors = try resolveDiagnoseDescriptors(providerFilter: options.provider)
            let filterKey = options.provider.flatMap { ProviderCredentialRegistry.descriptor(for: $0)?.canonicalKey }

            let binaries = collectBinaryDiagnostics(service: service)
            let fetchOutcome = runDiagnoseQuotaFetch(
                options: options,
                service: service,
                targetDefaults: targetDefaults,
                now: now
            )
            let settings = QuotaDisplayPersistence.load(from: targetDefaults)
            let providers = collectProviderDiagnostics(
                descriptors: descriptors,
                service: service,
                settings: settings,
                detectedKeys: options.noFetch ? nil : fetchOutcome.detectedKeys
            )
            let recentErrors = collectRecentRedactedErrors()
            let healthy = evaluateDiagnoseHealth(
                binaries: binaries,
                fetchSkipped: options.noFetch,
                fetchOutcome: fetchOutcome
            )
            let nextSteps = buildDiagnoseNextSteps(
                binaries: binaries,
                providers: providers,
                fetchOutcome: fetchOutcome,
                providerFilter: filterKey
            )

            let payload = CLIDiagnosePayload(
                generatedAt: now,
                healthy: healthy,
                fetchSkipped: options.noFetch,
                providerFilter: filterKey,
                defaultsDomain: options.defaultsDomain,
                binaries: binaries,
                providers: providers,
                sourceHealth: fetchOutcome.sourceHealth,
                fetchError: fetchOutcome.fetchError,
                recentErrors: recentErrors,
                nextSteps: nextSteps
            )
            return try emitDiagnoseOutput(payload: payload, options: options)
        } catch {
            return errorOutput(error)
        }
    }
}

private extension ZMeterCLIRunner {
    func resolveDiagnoseDescriptors(providerFilter: String?) throws -> [ProviderCredentialDescriptor] {
        guard let providerFilter else {
            return ProviderCredentialRegistry.builtInProviders
        }
        guard let descriptor = ProviderCredentialRegistry.descriptor(for: providerFilter) else {
            throw CLIProviderCommandError.unknownProvider(providerFilter)
        }
        return [descriptor]
    }

    func collectBinaryDiagnostics(service: TokscaleService) -> [CLIBinaryDiagnostic] {
        let specs: [(tool: TokscaleService.CLITool, required: Bool)] = [
            (.tokscale, true),
            (.omp, false),
            (.agy, false)
        ]
        return specs.map { spec in
            let path = service.resolveBinary(for: spec.tool)
            return CLIBinaryDiagnostic(
                name: spec.tool.command,
                installed: path != nil,
                resolvedPath: path.map { ZMeterLogger.redact($0) },
                required: spec.required
            )
        }
    }

    func collectProviderDiagnostics(
        descriptors: [ProviderCredentialDescriptor],
        service: TokscaleService,
        settings: QuotaDisplaySettings,
        detectedKeys: Set<String>?
    ) -> [CLIProviderDiagnostic] {
        descriptors.map { descriptor in
            let resolved = service.resolveAPIKeyWithSource(forProvider: descriptor.canonicalKey)
            let hidden = settings.isProviderHidden(descriptor.canonicalKey)
            let quotaDetected = detectedKeys.map { $0.contains(descriptor.canonicalKey) }
            return CLIProviderDiagnostic(
                key: descriptor.canonicalKey,
                displayName: descriptor.displayName(chinese: false),
                enabled: !hidden,
                hidden: hidden,
                credentialSource: resolved.source.rawValue,
                hasKeychainKey: resolved.source == .keychain,
                environmentVariables: descriptor.environmentVariables,
                supportsLocalConfig: descriptor.supportsLocalZCodeConfig,
                quotaDetected: quotaDetected
            )
        }
    }

    func runDiagnoseQuotaFetch(
        options: ZMeterCLIOptions,
        service: TokscaleService,
        targetDefaults: UserDefaults,
        now: Date
    ) -> DiagnoseFetchOutcome {
        guard !options.noFetch else {
            return DiagnoseFetchOutcome(sourceHealth: [], detectedKeys: [], fetchError: nil)
        }
        let result: Result<QuotaFetchResult, Error> = if let customFetch = dependencies.fetchQuotaDiagnostics {
            customFetch(service, targetDefaults)
        } else {
            fetchQuotaSynchronously(service: service, defaults: targetDefaults)
        }
        switch result {
        case let .success(fetchResult):
            let redactedHealth = fetchResult.sourceHealth.map(redactSourceHealth)
            let keys = Set(fetchResult.quotas.map {
                SubscriptionAttribution.canonicalKey(for: $0.canonicalKey)
            })
            return DiagnoseFetchOutcome(sourceHealth: redactedHealth, detectedKeys: keys, fetchError: nil)
        case let .failure(error):
            let rawHealth: [SourceHealth] = if let quotaFailure = error as? QuotaFetchFailure {
                quotaFailure.sourceHealth
            } else {
                [SourceHealth.failed(source: .tokscale, error: error, at: now)]
            }
            let redactedHealth = rawHealth.map(redactSourceHealth)
            let message = ZMeterLogger.redact(describeCLIError(error))
            return DiagnoseFetchOutcome(sourceHealth: redactedHealth, detectedKeys: [], fetchError: message)
        }
    }

    func fetchQuotaSynchronously(
        service: TokscaleService,
        defaults: UserDefaults
    ) -> Result<QuotaFetchResult, Error> {
        let profiles = AccountProfilePersistence.load(from: defaults)
        let semaphore = DispatchSemaphore(value: 0)
        var captured: Result<QuotaFetchResult, Error> = .failure(TokscaleError.binaryNotFound)
        service.fetchQuota(profiles: profiles) { result in
            captured = result
            semaphore.signal()
        }
        semaphore.wait()
        return captured
    }

    func redactSourceHealth(_ entry: SourceHealth) -> SourceHealth {
        SourceHealth(
            source: entry.source,
            status: entry.status,
            timestamp: entry.timestamp,
            errorCategory: entry.errorCategory,
            exitCode: entry.exitCode,
            message: entry.message.map { ZMeterLogger.redact($0) }
        )
    }

    func collectRecentRedactedErrors() -> [String] {
        let lines = dependencies.logger.recentLines(maxLines: 30)
        let errorLines = lines.filter { line in
            line.contains("\"level\":\"error\"") || line.contains("\"level\":\"warning\"")
        }
        return Array(errorLines.suffix(5)).map { ZMeterLogger.redact($0) }
    }

    func evaluateDiagnoseHealth(
        binaries: [CLIBinaryDiagnostic],
        fetchSkipped: Bool,
        fetchOutcome: DiagnoseFetchOutcome
    ) -> Bool {
        let requiredInstalled = binaries.allSatisfy { !$0.required || $0.installed }
        guard requiredInstalled else { return false }
        if fetchSkipped {
            return true
        }
        if fetchOutcome.fetchError != nil {
            return false
        }
        return !fetchOutcome.sourceHealth.contains { $0.status == .failed }
    }

    func buildDiagnoseNextSteps(
        binaries: [CLIBinaryDiagnostic],
        providers: [CLIProviderDiagnostic],
        fetchOutcome: DiagnoseFetchOutcome,
        providerFilter: String?
    ) -> [String] {
        var steps: [String] = []
        if let tokscale = binaries.first(where: { $0.name == "tokscale" }), !tokscale.installed {
            steps.append("Install tokscale (npm install -g tokscale) or set its path in ZMeter Settings.")
        }
        if fetchOutcome.sourceHealth.contains(where: { $0.errorCategory == .authExpired }) {
            steps.append(
                "Refresh provider credentials or run 'zmeter config providers set-key <provider> --stdin'."
            )
        }
        if fetchOutcome.sourceHealth.contains(where: { $0.errorCategory == .timeout }) {
            steps.append("Check network connectivity and retry 'zmeter diagnose'.")
        }
        if let providerFilter {
            let matched = providers.first { $0.key == providerFilter }
            if matched?.credentialSource == APIKeySource.none.rawValue {
                steps.append(
                    "Configure '\(providerFilter)' via 'zmeter config providers set-key \(providerFilter) --stdin'."
                )
            }
        }
        return steps.map { ZMeterLogger.redact($0) }
    }

    func emitDiagnoseOutput(
        payload: CLIDiagnosePayload,
        options: ZMeterCLIOptions
    ) throws -> ZMeterCLIOutput {
        let exitCode: Int32 = payload.healthy ? 0 : 1
        if let outputURL = options.outputURL {
            let writeJSON = options.format == .json || outputURL.pathExtension.lowercased() == "json"
            let report = try writeJSON
                ? CLIFormatter.formatDiagnoseJSON(payload)
                : CLIFormatter.formatDiagnoseText(payload)
            try writeRedactedFile(report, to: outputURL)
            let displayPath = ZMeterLogger.redact(outputURL.path(percentEncoded: false))
            return ZMeterCLIOutput(
                exitCode: exitCode,
                stdout: "Wrote redacted diagnostic report to \(displayPath)"
            )
        }
        let output: String = switch options.format {
        case .text:
            CLIFormatter.formatDiagnoseText(payload)
        case .json:
            try CLIFormatter.formatDiagnoseJSON(payload)
        }
        return ZMeterCLIOutput(exitCode: exitCode, stdout: output)
    }

    func writeRedactedFile(_ content: String, to url: URL) throws {
        let path = url.path(percentEncoded: false)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
            throw CLIProviderCommandError.outputWriteFailed("'\(path)' is a directory.")
        }
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let data = Data(ZMeterLogger.redact(content).utf8)
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }
}
