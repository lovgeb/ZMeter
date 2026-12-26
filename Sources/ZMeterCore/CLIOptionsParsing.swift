import Foundation

private struct DiagnoseFlags {
    var format: CLIOutputFormat = .text
    var provider: String?
    var noFetch = false
    var outputURL: URL?
    var defaultsDomain: String?
    var showHelp = false
}

private struct ConfigPreferencesFlags {
    var format: CLIOutputFormat = .text
    var fileURL: URL?
    var defaultsDomain: String?
    var showHelp = false
}

private struct ConfigProviderActionFlags {
    var format: CLIOutputFormat = .text
    var defaultsDomain: String?
    var provider: String?
    var readFromStdin = false
    var showHelp = false
}

extension ZMeterCLIOptions {
    static func parseDiagnoseCommand(_ arguments: [String]) throws -> ZMeterCLIOptions {
        var flags = DiagnoseFlags()
        var index = 1
        while index < arguments.count {
            try applyDiagnoseFlag(arguments: arguments, index: &index, flags: &flags)
            if flags.showHelp {
                return ZMeterCLIOptions(command: .help)
            }
            index += 1
        }
        return ZMeterCLIOptions(
            command: .diagnose,
            format: flags.format,
            defaultsDomain: flags.defaultsDomain,
            provider: flags.provider,
            noFetch: flags.noFetch,
            outputURL: flags.outputURL
        )
    }

    static func parseConfigCommand(_ arguments: [String]) throws -> ZMeterCLIOptions {
        guard arguments.count >= 2 else {
            return ZMeterCLIOptions(command: .help)
        }
        let subcommand = arguments[1]
        if subcommand == "-h" || subcommand == "--help" {
            return ZMeterCLIOptions(command: .help)
        }
        switch subcommand {
        case "preferences":
            return try parseConfigPreferencesSubcommand(arguments)
        case "providers":
            return try parseConfigProvidersSubcommand(arguments)
        case "validate":
            return try parseConfigValidateSubcommand(arguments)
        default:
            throw ZMeterCLIParseError.unknownCommand("config \(subcommand)")
        }
    }
}

private extension ZMeterCLIOptions {
    static func applyDiagnoseFlag(
        arguments: [String],
        index: inout Int,
        flags: inout DiagnoseFlags
    ) throws {
        let arg = arguments[index]
        if arg == "-h" || arg == "--help" {
            flags.showHelp = true
            return
        }
        if arg == "--no-fetch" {
            flags.noFetch = true
            return
        }
        if let raw = try matchFormatOption(arg: arg, arguments: arguments, index: &index) {
            flags.format = try parseFormatValue(raw)
            return
        }
        if let raw = try matchNamedOption(
            arg: arg,
            flag: "--provider",
            arguments: arguments,
            index: &index
        ) {
            flags.provider = try parseNonEmptyOptionValue(raw, flag: "--provider")
            return
        }
        if let raw = try matchNamedOption(
            arg: arg,
            flag: "--output",
            arguments: arguments,
            index: &index
        ) {
            flags.outputURL = try parseFileURLValue(raw, flag: "--output")
            return
        }
        if let raw = try matchNamedOption(
            arg: arg,
            flag: "--defaults-domain",
            arguments: arguments,
            index: &index
        ) {
            flags.defaultsDomain = try parseNonEmptyOptionValue(raw, flag: "--defaults-domain")
            return
        }
        throw ZMeterCLIParseError.unknownFlag(arg)
    }

    static func parseConfigPreferencesSubcommand(_ arguments: [String]) throws -> ZMeterCLIOptions {
        guard arguments.count >= 3 else {
            return ZMeterCLIOptions(command: .help)
        }
        let action = arguments[2]
        if action == "-h" || action == "--help" {
            return ZMeterCLIOptions(command: .help)
        }
        let command: ZMeterCLICommand
        switch action {
        case "export":
            command = .configPreferencesExport
        case "import":
            command = .configPreferencesImport
        default:
            throw ZMeterCLIParseError.unknownCommand("config preferences \(action)")
        }
        return try parseConfigPreferencesOptions(arguments, command: command)
    }

    static func parseConfigPreferencesOptions(
        _ arguments: [String],
        command: ZMeterCLICommand
    ) throws -> ZMeterCLIOptions {
        var flags = ConfigPreferencesFlags()
        var index = 3
        while index < arguments.count {
            try applyConfigPreferencesFlag(arguments: arguments, index: &index, flags: &flags)
            if flags.showHelp {
                return ZMeterCLIOptions(command: .help)
            }
            index += 1
        }
        if command == .configPreferencesImport, flags.fileURL == nil {
            throw ZMeterCLIParseError.missingRequiredOption("--file")
        }
        return ZMeterCLIOptions(
            command: command,
            format: flags.format,
            fileURL: flags.fileURL,
            defaultsDomain: flags.defaultsDomain
        )
    }

    static func applyConfigPreferencesFlag(
        arguments: [String],
        index: inout Int,
        flags: inout ConfigPreferencesFlags
    ) throws {
        let arg = arguments[index]
        if arg == "-h" || arg == "--help" {
            flags.showHelp = true
            return
        }
        if let raw = try matchFormatOption(arg: arg, arguments: arguments, index: &index) {
            flags.format = try parseFormatValue(raw)
            return
        }
        if let raw = try matchNamedOption(arg: arg, flag: "--file", arguments: arguments, index: &index) {
            flags.fileURL = try parseFileURLValue(raw, flag: "--file")
            return
        }
        if let raw = try matchNamedOption(
            arg: arg,
            flag: "--defaults-domain",
            arguments: arguments,
            index: &index
        ) {
            flags.defaultsDomain = try parseNonEmptyOptionValue(raw, flag: "--defaults-domain")
            return
        }
        throw ZMeterCLIParseError.unknownFlag(arg)
    }

    static func parseConfigProvidersSubcommand(_ arguments: [String]) throws -> ZMeterCLIOptions {
        guard arguments.count >= 3 else {
            return ZMeterCLIOptions(command: .help)
        }
        let action = arguments[2]
        if action == "-h" || action == "--help" {
            return ZMeterCLIOptions(command: .help)
        }
        switch action {
        case "list":
            return try parseFormatAndDomainCommand(arguments, startIndex: 3, command: .configProvidersList)
        case "enable":
            return try parseProviderActionOptions(
                arguments,
                command: .configProvidersEnable,
                actionLabel: "config providers enable",
                requiresStdin: false
            )
        case "disable":
            return try parseProviderActionOptions(
                arguments,
                command: .configProvidersDisable,
                actionLabel: "config providers disable",
                requiresStdin: false
            )
        case "set-key":
            return try parseProviderActionOptions(
                arguments,
                command: .configProvidersSetKey,
                actionLabel: "config providers set-key",
                requiresStdin: true
            )
        case "clear-key":
            return try parseProviderActionOptions(
                arguments,
                command: .configProvidersClearKey,
                actionLabel: "config providers clear-key",
                requiresStdin: false
            )
        default:
            throw ZMeterCLIParseError.unknownCommand("config providers \(action)")
        }
    }

    static func parseConfigValidateSubcommand(_ arguments: [String]) throws -> ZMeterCLIOptions {
        try parseFormatAndDomainCommand(arguments, startIndex: 2, command: .configValidate)
    }

    static func parseFormatAndDomainCommand(
        _ arguments: [String],
        startIndex: Int,
        command: ZMeterCLICommand
    ) throws -> ZMeterCLIOptions {
        var format: CLIOutputFormat = .text
        var defaultsDomain: String?
        var index = startIndex
        while index < arguments.count {
            let arg = arguments[index]
            if arg == "-h" || arg == "--help" {
                return ZMeterCLIOptions(command: .help)
            }
            if let raw = try matchFormatOption(arg: arg, arguments: arguments, index: &index) {
                format = try parseFormatValue(raw)
            } else if let raw = try matchNamedOption(
                arg: arg,
                flag: "--defaults-domain",
                arguments: arguments,
                index: &index
            ) {
                defaultsDomain = try parseNonEmptyOptionValue(raw, flag: "--defaults-domain")
            } else {
                throw ZMeterCLIParseError.unknownFlag(arg)
            }
            index += 1
        }
        return ZMeterCLIOptions(command: command, format: format, defaultsDomain: defaultsDomain)
    }

    static func parseProviderActionOptions(
        _ arguments: [String],
        command: ZMeterCLICommand,
        actionLabel: String,
        requiresStdin: Bool
    ) throws -> ZMeterCLIOptions {
        var flags = ConfigProviderActionFlags()
        var index = 3
        while index < arguments.count {
            try applyProviderActionArg(
                arguments: arguments,
                index: &index,
                flags: &flags,
                actionLabel: actionLabel,
                allowsStdin: requiresStdin
            )
            if flags.showHelp {
                return ZMeterCLIOptions(command: .help)
            }
            index += 1
        }
        guard let provider = flags.provider else {
            throw ZMeterCLIParseError.missingProvider(actionLabel)
        }
        if requiresStdin, !flags.readFromStdin {
            throw ZMeterCLIParseError.missingRequiredOption("--stdin")
        }
        return ZMeterCLIOptions(
            command: command,
            format: flags.format,
            defaultsDomain: flags.defaultsDomain,
            provider: provider,
            readFromStdin: flags.readFromStdin
        )
    }

    static func applyProviderActionArg(
        arguments: [String],
        index: inout Int,
        flags: inout ConfigProviderActionFlags,
        actionLabel: String,
        allowsStdin: Bool
    ) throws {
        let arg = arguments[index]
        if arg == "-h" || arg == "--help" {
            flags.showHelp = true
            return
        }
        if allowsStdin, arg == "--stdin" {
            flags.readFromStdin = true
            return
        }
        if let raw = try matchFormatOption(arg: arg, arguments: arguments, index: &index) {
            flags.format = try parseFormatValue(raw)
            return
        }
        if let raw = try matchNamedOption(
            arg: arg,
            flag: "--defaults-domain",
            arguments: arguments,
            index: &index
        ) {
            flags.defaultsDomain = try parseNonEmptyOptionValue(raw, flag: "--defaults-domain")
            return
        }
        if arg.hasPrefix("-") {
            throw ZMeterCLIParseError.unknownFlag(arg)
        }
        if flags.provider == nil {
            let trimmed = arg.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw ZMeterCLIParseError.missingProvider(actionLabel)
            }
            flags.provider = trimmed
            return
        }
        if allowsStdin {
            throw ZMeterCLIParseError.unexpectedArgument(
                "Unexpected argument for '\(actionLabel)'. API keys must be piped via --stdin."
            )
        }
        throw ZMeterCLIParseError.unexpectedArgument(
            "Unexpected argument '\(arg)' for '\(actionLabel)'."
        )
    }

    static func matchFormatOption(
        arg: String,
        arguments: [String],
        index: inout Int
    ) throws -> String? {
        if arg == "--format" || arg == "-f" {
            return try nextOptionValue(arguments: arguments, index: &index, flag: arg)
        }
        if arg.hasPrefix("--format=") {
            return String(arg.dropFirst("--format=".count))
        }
        return nil
    }

    static func matchNamedOption(
        arg: String,
        flag: String,
        arguments: [String],
        index: inout Int
    ) throws -> String? {
        if arg == flag {
            return try nextOptionValue(arguments: arguments, index: &index, flag: arg)
        }
        let prefix = "\(flag)="
        if arg.hasPrefix(prefix) {
            return String(arg.dropFirst(prefix.count))
        }
        return nil
    }

    static func parseFileURLValue(_ raw: String, flag: String) throws -> URL {
        let trimmed = try parseNonEmptyOptionValue(raw, flag: flag)
        return URL(filePath: (trimmed as NSString).expandingTildeInPath)
    }
}
