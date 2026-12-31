#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif
import Foundation

/// Serial-queue-confined persistent JSONL log writer that keeps a single verified append
/// descriptor open across writes, tracks byte count for rotation, and periodically validates
/// the file identity against external deletion or replacement.
final class ZMeterLogFileWriter {
    static let defaultValidationInterval = 64

    let logURL: URL
    let maxFileSizeBytes: UInt64
    let maxRotatedFiles: Int
    let validationInterval: Int

    private var fileDescriptor: Int32?
    private var fileDevice: dev_t = 0
    private var fileInode: ino_t = 0
    private var trackedByteCount: UInt64 = 0
    private var writesSinceValidation = 0

    private(set) var openCount = 0

    init(
        logURL: URL,
        maxFileSizeBytes: UInt64,
        maxRotatedFiles: Int,
        validationInterval: Int = ZMeterLogFileWriter.defaultValidationInterval
    ) {
        self.logURL = logURL
        self.maxFileSizeBytes = maxFileSizeBytes
        self.maxRotatedFiles = maxRotatedFiles
        self.validationInterval = max(1, validationInterval)
    }

    deinit {
        closeDescriptor()
    }

    func rotatedURL(index: Int) -> URL {
        logURL.appendingPathExtension("\(index)")
    }

    func closeDescriptor() {
        if let descriptor = fileDescriptor {
            close(descriptor)
            fileDescriptor = nil
        }
        fileDevice = 0
        fileInode = 0
        trackedByteCount = 0
        writesSinceValidation = 0
    }

    func write(_ lineData: Data) {
        let fileManager = FileManager.default
        let lineByteCount = UInt64(lineData.count)

        validateIfNeeded()

        if fileDescriptor == nil {
            guard openForAppend(fileManager: fileManager) else { return }
        }

        if trackedByteCount > 0, trackedByteCount + lineByteCount > maxFileSizeBytes {
            closeDescriptor()
            rotateIfNeeded(appendingBytes: lineByteCount, fileManager: fileManager)
            guard openForAppend(fileManager: fileManager) else { return }
        }

        guard let descriptor = fileDescriptor else { return }
        if POSIXFileSecurity.writeAll(lineData, to: descriptor) == nil {
            trackedByteCount += lineByteCount
            writesSinceValidation += 1
            return
        }

        // Recover once from write failure by closing, re-preparing directory/permissions, and reopening.
        closeDescriptor()
        guard openForAppend(fileManager: fileManager), let reopenedFD = fileDescriptor else { return }
        if POSIXFileSecurity.writeAll(lineData, to: reopenedFD) == nil {
            trackedByteCount += lineByteCount
            writesSinceValidation += 1
        } else {
            closeDescriptor()
        }
    }

    private func validateIfNeeded() {
        guard fileDescriptor != nil, writesSinceValidation >= validationInterval else { return }
        if let currentSize = ZMeterLogFileSecurity.validateOpenAppendDescriptor(
            at: logURL,
            expectedDevice: fileDevice,
            expectedInode: fileInode
        ) {
            trackedByteCount = max(trackedByteCount, currentSize)
            writesSinceValidation = 0
        } else {
            closeDescriptor()
        }
    }

    @discardableResult
    private func openForAppend(fileManager: FileManager) -> Bool {
        guard let opened = ZMeterLogFileSecurity.openSecureAppendDescriptor(
            at: logURL,
            fileManager: fileManager
        ) else {
            return false
        }
        fileDescriptor = opened.fileDescriptor
        fileDevice = opened.device
        fileInode = opened.inode
        trackedByteCount = opened.size
        writesSinceValidation = 0
        openCount += 1
        return true
    }

    private func rotateIfNeeded(appendingBytes: UInt64, fileManager: FileManager) {
        let logPath = logURL.path(percentEncoded: false)
        guard ZMeterLogFileSecurity.isRegularFile(atPath: logPath),
              let attrs = try? fileManager.attributesOfItem(atPath: logPath) else { return }
        let isRegular = (attrs[.type] as? FileAttributeType) == .typeRegular
        let currentSize = attrs[.size] as? UInt64 ?? 0
        guard isRegular, currentSize + appendingBytes > maxFileSizeBytes else { return }

        let rotatedPaths = (1 ... maxRotatedFiles).map { rotatedURL(index: $0).path(percentEncoded: false) }
        guard rotatedPaths.allSatisfy(ZMeterLogFileSecurity.isAbsentOrRegularFile) else { return }

        // Remove oldest rotated file if at limit
        let oldest = rotatedURL(index: maxRotatedFiles)
        if ZMeterLogFileSecurity.isRegularFile(atPath: oldest.path(percentEncoded: false)) {
            try? fileManager.removeItem(at: oldest)
        }

        // Shift .2 -> .3, .1 -> .2
        if maxRotatedFiles > 1 {
            for index in stride(from: maxRotatedFiles - 1, through: 1, by: -1) {
                moveRegularLogFile(from: rotatedURL(index: index), to: rotatedURL(index: index + 1), using: fileManager)
            }
        }

        // Move active zmeter.log -> zmeter.log.1
        moveRegularLogFile(from: logURL, to: rotatedURL(index: 1), using: fileManager)
    }

    private func moveRegularLogFile(from source: URL, to destination: URL, using fileManager: FileManager) {
        guard ZMeterLogFileSecurity.isRegularFile(atPath: source.path(percentEncoded: false)) else { return }
        ZMeterLogFileSecurity.tightenRegularFilePermissions(atPath: source.path(percentEncoded: false))
        if ZMeterLogFileSecurity.isRegularFile(atPath: destination.path(percentEncoded: false)) {
            try? fileManager.removeItem(at: destination)
        }
        try? fileManager.moveItem(at: source, to: destination)
    }
}
