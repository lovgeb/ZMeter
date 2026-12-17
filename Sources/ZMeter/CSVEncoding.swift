import Foundation

// MARK: - Typed CSV Cells & Formula-Safe RFC 4180 Encoding

enum CSVCell: Equatable {
    case text(String)
    case numeric(String)
}

enum CSVEncoding {
    /// Neutralizes spreadsheet formula triggers (`=`, `+`, `-`, `@`, `\t`, `\r`)
    /// when present as the leading scalar or after leading non-trigger whitespace.
    static func neutralizeFormula(_ field: String) -> String {
        for scalar in field.unicodeScalars {
            switch scalar {
            case "=", "+", "-", "@", "\t", "\r":
                return "'" + field
            default:
                if scalar.properties.isWhitespace {
                    continue
                }
                return field
            }
        }
        return field
    }

    /// Returns true only for strict ASCII decimal numbers matching `^-?[0-9]+(\.[0-9]+)?$`.
    static func isStrictNumeric(_ value: String) -> Bool {
        var bytes = value.utf8[...]
        guard !bytes.isEmpty else { return false }
        if bytes.first == UInt8(ascii: "-") {
            bytes = bytes.dropFirst()
        }
        var integerDigits = 0
        while let byte = bytes.first, byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") {
            integerDigits += 1
            bytes = bytes.dropFirst()
        }
        guard integerDigits > 0 else { return false }
        guard !bytes.isEmpty else { return true }
        guard bytes.first == UInt8(ascii: ".") else { return false }
        bytes = bytes.dropFirst()
        var fractionalDigits = 0
        while let byte = bytes.first, byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") {
            fractionalDigits += 1
            bytes = bytes.dropFirst()
        }
        return fractionalDigits > 0 && bytes.isEmpty
    }

    /// Escapes a typed CSV cell, neutralizing formula triggers on text cells
    /// (and any numeric cell failing strict numeric validation) before applying
    /// RFC 4180 quoting for commas, double quotes, line feeds, or carriage returns.
    static func escape(_ cell: CSVCell) -> String {
        switch cell {
        case let .numeric(value) where isStrictNumeric(value):
            return value
        case let .numeric(value), let .text(value):
            let safe = neutralizeFormula(value)
            let needsQuotes = safe.unicodeScalars.contains { scalar in
                scalar == "," || scalar == "\"" || scalar == "\n" || scalar == "\r"
            }
            guard needsQuotes else { return safe }
            return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
    }

    /// Escapes a single text CSV field with formula neutralization and RFC 4180 quoting.
    static func escape(_ field: String) -> String {
        escape(.text(field))
    }

    /// Encodes a single CSV row of typed cells.
    static func row(_ cells: [CSVCell]) -> String {
        cells.map(escape).joined(separator: ",")
    }

    /// Encodes a single CSV row of text fields.
    static func row(_ fields: [String]) -> String {
        row(fields.map(CSVCell.text))
    }

    /// Encodes CSV lines as UTF-8 with BOM and CRLF line endings so Excel and
    /// Numbers open non-ASCII content cleanly.
    static func encode(lines: [String]) -> Data {
        Data(("\u{FEFF}" + lines.joined(separator: "\r\n")).utf8)
    }
}
