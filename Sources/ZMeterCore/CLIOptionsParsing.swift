import Foundation

extension ZMeterCLIOptions {
    static func parseConfigCommand(_ arguments: [String]) throws -> ZMeterCLIOptions {
        guard arguments.count >= 2 else {
            return ZMeterCLIOptions(command: .help)
        }
        let subcommand = arguments[1]
        if subcommand == "-h" || subcommand == "--help" {
            return ZMeterCLIOptions(command: .help)
        }
        guard subcommand == "preferences" else {
            throw ZMeterCLIParseError.unknownCommand("config \(subcommand)")
        }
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
}

private extension ZMeterCLIOptions {
    struct ConfigPreferencesFlags {
        var format: CLIOutputFormat = .text
        var fileURL: URL?
        var defaultsDomain: String?
        var showHelp = false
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
        switch arg {
        case "-h", "--help":
            flags.showHelp = true
        case "--format", "-f":
            let raw = try nextOptionValue(arguments: arguments, index: &index, flag: arg)
            flags.format = try parseFormatValue(raw)
        case let flag where flag.hasPrefix("--format="):
            let raw = String(flag.dropFirst("--format=".count))
            flags.format = try parseFormatValue(raw)
        case "--file":
            let raw = try nextOptionValue(arguments: arguments, index: &index, flag: arg)
            flags.fileURL = try parseFileURLValue(raw, flag: arg)
        case let flag where flag.hasPrefix("--file="):
            let raw = String(flag.dropFirst("--file=".count))
            flags.fileURL = try parseFileURLValue(raw, flag: "--file")
        case "--defaults-domain":
            let raw = try nextOptionValue(arguments: arguments, index: &index, flag: arg)
            flags.defaultsDomain = try parseNonEmptyOptionValue(raw, flag: arg)
        case let flag where flag.hasPrefix("--defaults-domain="):
            let raw = String(flag.dropFirst("--defaults-domain=".count))
            flags.defaultsDomain = try parseNonEmptyOptionValue(raw, flag: "--defaults-domain")
        default:
            throw ZMeterCLIParseError.unknownFlag(arg)
        }
    }

    static func parseFileURLValue(_ raw: String, flag: String) throws -> URL {
        let trimmed = try parseNonEmptyOptionValue(raw, flag: flag)
        return URL(filePath: (trimmed as NSString).expandingTildeInPath)
    }
}
