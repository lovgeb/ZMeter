import Foundation

extension ZMeterCLIRunner {
    func runConfigValidate(options: ZMeterCLIOptions) -> ZMeterCLIOutput {
        do {
            let targetDefaults = try resolveTargetDefaults(for: options)
            let service = resolveService(for: targetDefaults)

            let quotaCheck = validateQuotaDisplaySettings(in: targetDefaults)
            let subscriptionCheck = validateSubscriptions(in: targetDefaults)
            let (binaries, binaryCheck) = validateBinaries(service: service, in: targetDefaults)
            let settings = QuotaDisplayPersistence.load(from: targetDefaults)
            let providers = buildProviderInfoList(service: service, settings: settings)
            let credentialCheck = validateCredentials(providers: providers)

            let checks = [quotaCheck, subscriptionCheck, binaryCheck, credentialCheck]
            let valid = !checks.contains { $0.status == "error" }
            let payload = CLIConfigValidatePayload(
                valid: valid,
                defaultsDomain: options.defaultsDomain,
                checks: checks,
                binaries: binaries,
                providers: providers
            )
            let output = try options.format == .json
                ? CLIFormatter.formatConfigValidateJSON(payload)
                : CLIFormatter.formatConfigValidateText(payload)
            return ZMeterCLIOutput(exitCode: valid ? 0 : 1, stdout: output)
        } catch {
            return errorOutput(error)
        }
    }
}

private extension ZMeterCLIRunner {
    func validateQuotaDisplaySettings(in defaults: UserDefaults) -> CLIConfigValidationCheck {
        let key = QuotaDisplayPersistence.defaultsKey
        guard let raw = defaults.object(forKey: key) else {
            return CLIConfigValidationCheck(
                name: "quotaDisplaySettings",
                status: "ok",
                message: "Using default QuotaDisplaySettings (no custom value stored)."
            )
        }
        guard let data = raw as? Data else {
            return CLIConfigValidationCheck(
                name: "quotaDisplaySettings",
                status: "error",
                message: "Stored '\(key)' value is not Data."
            )
        }
        do {
            let decoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: data)
            let hiddenCount = decoded.sanitized.hiddenProviderKeys.count
            return CLIConfigValidationCheck(
                name: "quotaDisplaySettings",
                status: "ok",
                message: "Decoded QuotaDisplaySettings successfully (\(hiddenCount) hidden provider(s))."
            )
        } catch {
            return CLIConfigValidationCheck(
                name: "quotaDisplaySettings",
                status: "error",
                message: ZMeterLogger.redact("Failed to decode '\(key)': \(error.localizedDescription)")
            )
        }
    }

    func validateSubscriptions(in defaults: UserDefaults) -> CLIConfigValidationCheck {
        let key = SubscriptionPersistence.defaultsKey
        guard let raw = defaults.object(forKey: key) else {
            return CLIConfigValidationCheck(
                name: "subscriptions",
                status: "ok",
                message: "No subscriptions configured."
            )
        }
        guard let data = raw as? Data else {
            return CLIConfigValidationCheck(
                name: "subscriptions",
                status: "error",
                message: "Stored '\(key)' value is not Data."
            )
        }
        let rawMap: [String: [AgentSubscription]]
        if let decoded = try? JSONDecoder().decode([String: [AgentSubscription]].self, from: data) {
            rawMap = decoded
        } else if let legacy = try? JSONDecoder().decode([String: AgentSubscription].self, from: data) {
            rawMap = legacy.mapValues { [$0] }
        } else {
            return CLIConfigValidationCheck(
                name: "subscriptions",
                status: "error",
                message: "Stored '\(key)' data is not valid subscription JSON."
            )
        }
        let rawCount = rawMap.values.reduce(0) { $0 + $1.count }
        let sanitized = SubscriptionPersistence.sanitize(rawMap)
        let validCount = sanitized.values.reduce(0) { $0 + $1.count }
        if validCount < rawCount {
            let dropped = rawCount - validCount
            return CLIConfigValidationCheck(
                name: "subscriptions",
                status: "warning",
                message: "\(validCount) valid subscription(s); \(dropped) invalid or duplicate entry(ies)."
            )
        }
        return CLIConfigValidationCheck(
            name: "subscriptions",
            status: "ok",
            message: "\(validCount) valid subscription(s) across \(sanitized.count) agent(s)."
        )
    }

    func validateBinaries(
        service: TokscaleService,
        in defaults: UserDefaults
    ) -> ([CLIBinaryDiagnostic], CLIConfigValidationCheck) {
        let specs: [(tool: TokscaleService.CLITool, required: Bool)] = [
            (.tokscale, true),
            (.omp, false),
            (.agy, false)
        ]
        var staleSaved: [String] = []
        let binaries = specs.map { spec in
            let resolved = service.resolveBinaryReadOnly(for: spec.tool)
            if let saved = defaults.string(forKey: spec.tool.defaultsKey), !saved.isEmpty, resolved != saved {
                staleSaved.append(spec.tool.command)
            }
            return CLIBinaryDiagnostic(
                name: spec.tool.command,
                installed: resolved != nil,
                resolvedPath: resolved.map { ZMeterLogger.redact($0) },
                required: spec.required
            )
        }
        let hasTokscale = binaries.first(where: { $0.name == "tokscale" })?.installed == true
        let check: CLIConfigValidationCheck
        if !hasTokscale {
            check = CLIConfigValidationCheck(
                name: "binaries",
                status: "error",
                message: "Required binary 'tokscale' was not found."
            )
        } else if !staleSaved.isEmpty {
            check = CLIConfigValidationCheck(
                name: "binaries",
                status: "warning",
                message: "Stale saved binary path(s) in defaults for: \(staleSaved.joined(separator: ", "))."
            )
        } else {
            let installedNames = binaries.filter(\.installed).map(\.name).joined(separator: ", ")
            check = CLIConfigValidationCheck(
                name: "binaries",
                status: "ok",
                message: "Resolved binaries: \(installedNames)."
            )
        }
        return (binaries, check)
    }

    func validateCredentials(providers: [CLIProviderInfo]) -> CLIConfigValidationCheck {
        let configured = providers.filter { $0.credentialSource != APIKeySource.none.rawValue }
        let sources = configured.map { "\($0.key)=\($0.credentialSource)" }.joined(separator: ", ")
        let message = configured.isEmpty
            ? "No provider API keys configured across \(providers.count) built-in providers."
            : "\(configured.count)/\(providers.count) provider(s) configured (\(sources))."
        return CLIConfigValidationCheck(
            name: "credentials",
            status: "ok",
            message: ZMeterLogger.redact(message)
        )
    }
}
