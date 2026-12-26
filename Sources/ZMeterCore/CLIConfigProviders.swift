import Foundation

extension ZMeterCLIRunner {
    func executeConfigCommand(_ options: ZMeterCLIOptions) -> ZMeterCLIOutput {
        switch options.command {
        case .configPreferencesExport:
            runConfigPreferencesExport(options: options)
        case .configPreferencesImport:
            runConfigPreferencesImport(options: options)
        case .configProvidersList:
            runConfigProvidersList(options: options)
        case .configProvidersEnable:
            runConfigProvidersToggle(options: options, enable: true)
        case .configProvidersDisable:
            runConfigProvidersToggle(options: options, enable: false)
        case .configProvidersSetKey:
            runConfigProvidersSetKey(options: options)
        case .configProvidersClearKey:
            runConfigProvidersClearKey(options: options)
        case .configValidate:
            runConfigValidate(options: options)
        default:
            ZMeterCLIOutput(exitCode: 2, stderr: "Error: Unsupported command.")
        }
    }

    func resolveTargetDefaults(for options: ZMeterCLIOptions) throws -> UserDefaults {
        try options.defaultsDomain.map {
            try ZMeterDefaults.resolveUserDefaults(forDomain: $0)
        } ?? defaults
    }

    func resolveService(for targetDefaults: UserDefaults) -> TokscaleService {
        dependencies.tokscaleService ?? TokscaleService(userDefaults: targetDefaults)
    }

    func describeCLIError(_ error: Error) -> String {
        switch error {
        case let tokError as TokscaleError:
            tokError.localizedDescription(chinese: false)
        case let prefError as PortablePreferencesError:
            prefError.localizedDescription(chinese: false)
        case let quotaFailure as QuotaFetchFailure:
            (quotaFailure.underlying as? TokscaleError)?.localizedDescription(chinese: false)
                ?? quotaFailure.localizedDescription
        default:
            error.localizedDescription
        }
    }

    func buildProviderInfoList(
        service: TokscaleService,
        settings: QuotaDisplaySettings
    ) -> [CLIProviderInfo] {
        ProviderCredentialRegistry.builtInProviders.map { descriptor in
            let resolved = service.resolveAPIKeyWithSource(forProvider: descriptor.canonicalKey)
            let hidden = settings.isProviderHidden(descriptor.canonicalKey)
            return CLIProviderInfo(
                key: descriptor.canonicalKey,
                displayName: descriptor.displayName(chinese: false),
                enabled: !hidden,
                hidden: hidden,
                credentialSource: resolved.source.rawValue,
                hasKeychainKey: resolved.source == .keychain,
                environmentVariables: descriptor.environmentVariables,
                supportsLocalConfig: descriptor.supportsLocalZCodeConfig
            )
        }
    }

    func runConfigProvidersList(options: ZMeterCLIOptions) -> ZMeterCLIOutput {
        do {
            let targetDefaults = try resolveTargetDefaults(for: options)
            let service = resolveService(for: targetDefaults)
            let settings = QuotaDisplayPersistence.load(from: targetDefaults)
            let providers = buildProviderInfoList(service: service, settings: settings)
            let payload = CLIProvidersListPayload(
                defaultsDomain: options.defaultsDomain,
                providers: providers
            )
            let output = try options.format == .json
                ? CLIFormatter.formatProvidersListJSON(payload)
                : CLIFormatter.formatProvidersListText(payload)
            return ZMeterCLIOutput(exitCode: 0, stdout: output)
        } catch {
            return errorOutput(error)
        }
    }

    func runConfigProvidersToggle(options: ZMeterCLIOptions, enable: Bool) -> ZMeterCLIOutput {
        do {
            let descriptor = try resolveRequiredProviderDescriptor(
                options.provider,
                actionLabel: enable ? "config providers enable" : "config providers disable"
            )
            let targetDefaults = try resolveTargetDefaults(for: options)
            let service = resolveService(for: targetDefaults)
            var settings = QuotaDisplayPersistence.load(from: targetDefaults)
            if enable {
                settings.unhideProvider(descriptor.canonicalKey)
            } else {
                settings.hideProvider(descriptor.canonicalKey)
            }
            QuotaDisplayPersistence.save(settings, to: targetDefaults)

            let resolved = service.resolveAPIKeyWithSource(forProvider: descriptor.canonicalKey)
            let hidden = settings.isProviderHidden(descriptor.canonicalKey)
            let payload = CLIProviderMutationPayload(
                action: enable ? "enable" : "disable",
                provider: descriptor.canonicalKey,
                displayName: descriptor.displayName(chinese: false),
                enabled: !hidden,
                hidden: hidden,
                credentialSource: resolved.source.rawValue,
                hasKeychainKey: resolved.source == .keychain,
                defaultsDomain: options.defaultsDomain
            )
            return try emitMutationOutput(payload: payload, format: options.format)
        } catch {
            return errorOutput(error)
        }
    }

    func runConfigProvidersSetKey(options: ZMeterCLIOptions) -> ZMeterCLIOutput {
        do {
            guard options.readFromStdin else {
                throw ZMeterCLIParseError.missingRequiredOption("--stdin")
            }
            let descriptor = try resolveRequiredProviderDescriptor(
                options.provider,
                actionLabel: "config providers set-key"
            )
            let rawInput = dependencies.readStdin?() ?? ""
            let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw CLIProviderCommandError.emptyStdinKey(descriptor.canonicalKey)
            }

            let targetDefaults = try resolveTargetDefaults(for: options)
            let service = resolveService(for: targetDefaults)
            ZMeterLogger.registerSensitiveValue(trimmed, forKey: descriptor.keychainAccount)

            guard service.saveAPIKeyToKeychain(trimmed, forProvider: descriptor.canonicalKey) else {
                _ = service.resolveAPIKeyWithSource(forProvider: descriptor.canonicalKey)
                throw CLIProviderCommandError.keychainSaveFailed(
                    provider: descriptor.canonicalKey,
                    environmentVariables: descriptor.environmentVariables
                )
            }

            let settings = QuotaDisplayPersistence.load(from: targetDefaults)
            let hidden = settings.isProviderHidden(descriptor.canonicalKey)
            let payload = CLIProviderMutationPayload(
                action: "set-key",
                provider: descriptor.canonicalKey,
                displayName: descriptor.displayName(chinese: false),
                enabled: !hidden,
                hidden: hidden,
                credentialSource: APIKeySource.keychain.rawValue,
                hasKeychainKey: true,
                defaultsDomain: options.defaultsDomain
            )
            return try emitMutationOutput(payload: payload, format: options.format)
        } catch {
            return errorOutput(error)
        }
    }

    func runConfigProvidersClearKey(options: ZMeterCLIOptions) -> ZMeterCLIOutput {
        do {
            let descriptor = try resolveRequiredProviderDescriptor(
                options.provider,
                actionLabel: "config providers clear-key"
            )
            let targetDefaults = try resolveTargetDefaults(for: options)
            let service = resolveService(for: targetDefaults)

            guard service.deleteAPIKeyFromKeychain(forProvider: descriptor.canonicalKey) else {
                throw CLIProviderCommandError.keychainDeleteFailed(provider: descriptor.canonicalKey)
            }

            let resolved = service.resolveAPIKeyWithSource(forProvider: descriptor.canonicalKey)
            let settings = QuotaDisplayPersistence.load(from: targetDefaults)
            let hidden = settings.isProviderHidden(descriptor.canonicalKey)
            let payload = CLIProviderMutationPayload(
                action: "clear-key",
                provider: descriptor.canonicalKey,
                displayName: descriptor.displayName(chinese: false),
                enabled: !hidden,
                hidden: hidden,
                credentialSource: resolved.source.rawValue,
                hasKeychainKey: resolved.source == .keychain,
                defaultsDomain: options.defaultsDomain
            )
            return try emitMutationOutput(payload: payload, format: options.format)
        } catch {
            return errorOutput(error)
        }
    }
}

private extension ZMeterCLIRunner {
    func resolveRequiredProviderDescriptor(
        _ rawProvider: String?,
        actionLabel: String
    ) throws -> ProviderCredentialDescriptor {
        guard let rawProvider, !rawProvider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ZMeterCLIParseError.missingProvider(actionLabel)
        }
        guard let descriptor = ProviderCredentialRegistry.descriptor(for: rawProvider) else {
            throw CLIProviderCommandError.unknownProvider(rawProvider)
        }
        return descriptor
    }

    func emitMutationOutput(
        payload: CLIProviderMutationPayload,
        format: CLIOutputFormat
    ) throws -> ZMeterCLIOutput {
        let output = try format == .json
            ? CLIFormatter.formatProviderMutationJSON(payload)
            : CLIFormatter.formatProviderMutationText(payload)
        return ZMeterCLIOutput(exitCode: 0, stdout: output)
    }
}
