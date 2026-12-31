import Foundation

extension LocalRuntimeLogScanner {
    private enum MetricGroup {
        case total
        case prompt
        case completion
    }

    private struct MetricKeySpec {
        let bytes: [UInt8]
        let bit: UInt16
        let group: MetricGroup
        let priority: Int
    }

    private struct LineTokenAccumulator {
        var seenMask: UInt16 = 0
        var totalValue: Int?
        var totalPriority: Int = .max
        var promptValue: Int?
        var promptPriority: Int = .max
        var completionValue: Int?
        var completionPriority: Int = .max

        var hasTopPriorityTotal: Bool {
            totalPriority == 0 && totalValue != nil
        }

        var resolvedTokens: Int {
            if let totalValue {
                return totalValue
            }
            return (promptValue ?? 0).addingSaturating(completionValue ?? 0)
        }

        mutating func record(_ value: Int, group: MetricGroup, priority: Int) {
            switch group {
            case .total:
                if priority < totalPriority {
                    totalValue = value
                    totalPriority = priority
                }
            case .prompt:
                if priority < promptPriority {
                    promptValue = value
                    promptPriority = priority
                }
            case .completion:
                if priority < completionPriority {
                    completionValue = value
                    completionPriority = priority
                }
            }
        }
    }

    private static let tSpecs: [MetricKeySpec] = [
        MetricKeySpec(bytes: Array("total_tokens".utf8), bit: 1 << 0, group: .total, priority: 0),
        MetricKeySpec(bytes: Array("totalTokens".utf8), bit: 1 << 1, group: .total, priority: 1)
    ]

    private static let pSpecs: [MetricKeySpec] = [
        MetricKeySpec(bytes: Array("prompt_tokens".utf8), bit: 1 << 2, group: .prompt, priority: 0),
        MetricKeySpec(bytes: Array("promptTokens".utf8), bit: 1 << 3, group: .prompt, priority: 1),
        MetricKeySpec(bytes: Array("prompt_n".utf8), bit: 1 << 5, group: .prompt, priority: 3),
        MetricKeySpec(bytes: Array("predicted_n".utf8), bit: 1 << 9, group: .completion, priority: 3)
    ]

    private static let iSpecs: [MetricKeySpec] = [
        MetricKeySpec(bytes: Array("input_tokens".utf8), bit: 1 << 4, group: .prompt, priority: 2)
    ]

    private static let cSpecs: [MetricKeySpec] = [
        MetricKeySpec(bytes: Array("completion_tokens".utf8), bit: 1 << 6, group: .completion, priority: 0),
        MetricKeySpec(bytes: Array("completionTokens".utf8), bit: 1 << 7, group: .completion, priority: 1)
    ]

    private static let oSpecs: [MetricKeySpec] = [
        MetricKeySpec(bytes: Array("output_tokens".utf8), bit: 1 << 8, group: .completion, priority: 2)
    ]

    private static let gSpecs: [MetricKeySpec] = [
        MetricKeySpec(bytes: Array("generated_tokens".utf8), bit: 1 << 10, group: .completion, priority: 4)
    ]

    static func extractTokensFromLine(
        in buffer: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> Int {
        var acc = LineTokenAccumulator()
        var index = start

        while index < end {
            if let specs = specsForFirstByte(buffer[index]) {
                let advance = matchSpecs(specs, in: buffer, at: index, end: end, into: &acc)
                if acc.hasTopPriorityTotal {
                    break
                }
                index += advance
            } else {
                index += 1
            }
        }

        return acc.resolvedTokens
    }

    private static func specsForFirstByte(_ byte: UInt8) -> [MetricKeySpec]? {
        switch byte {
        case 0x74: tSpecs
        case 0x70: pSpecs
        case 0x69: iSpecs
        case 0x63: cSpecs
        case 0x6F: oSpecs
        case 0x67: gSpecs
        default: nil
        }
    }

    private static func matchSpecs(
        _ specs: [MetricKeySpec],
        in buffer: UnsafeBufferPointer<UInt8>,
        at index: Int,
        end: Int,
        into acc: inout LineTokenAccumulator
    ) -> Int {
        for spec in specs {
            guard matchesBytes(spec.bytes, in: buffer, at: index, end: end) else { continue }
            if (acc.seenMask & spec.bit) == 0 {
                acc.seenMask |= spec.bit
                let valueStart = index + spec.bytes.count
                if let parsed = parseInteger(in: buffer, from: valueStart, end: end) {
                    acc.record(parsed, group: spec.group, priority: spec.priority)
                }
            }
            return spec.bytes.count
        }
        return 1
    }

    private static func parseInteger(
        in buffer: UnsafeBufferPointer<UInt8>,
        from start: Int,
        end: Int
    ) -> Int? {
        var cursor = start
        while cursor < end, isKeyValueSeparator(buffer[cursor]) {
            cursor += 1
        }
        let digitStart = cursor
        var value = 0
        var overflowed = false
        while cursor < end {
            let byte = buffer[cursor]
            guard byte >= 0x30, byte <= 0x39 else { break }
            let digit = Int(byte - 0x30)
            let (multiplied, mulOverflow) = value.multipliedReportingOverflow(by: 10)
            let (added, addOverflow) = multiplied.addingReportingOverflow(digit)
            if mulOverflow || addOverflow {
                overflowed = true
            } else {
                value = added
            }
            cursor += 1
        }
        guard cursor > digitStart, !overflowed else { return nil }
        return value
    }

    private static func isKeyValueSeparator(_ byte: UInt8) -> Bool {
        byte == 0x22
            || byte == 0x27
            || byte == 0x3A
            || byte == 0x3D
            || byte == 0x20
            || byte == 0x09
    }
}
