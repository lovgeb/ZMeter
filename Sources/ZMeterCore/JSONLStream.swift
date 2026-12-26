import Foundation

/// Streams UTF-8 JSONL lines from a byte offset in fixed chunks so large
/// transcripts never materialize whole-file strings in memory, and appended
/// files only scan newly written bytes.
public enum JSONLStream {
    public static let defaultMaxLineBytes = 4 * 1024 * 1024
    public static let defaultMaxTotalBytes: UInt64 = 512 * 1024 * 1024

    public enum StreamError: Error, Equatable {
        case unexpectedEOF
        case invalidFileURL
        case openFailed(errno: Int32)
        case statFailed(errno: Int32)
        case symlinkDisallowed
        case nonRegularFile
        case maxTotalBytesExceeded(limit: UInt64)
    }

    static let newline = UInt8(ascii: "\n")
    static let carriageReturn = UInt8(ascii: "\r")

    /// Streams complete lines starting at `startOffset`. `handle` receives the
    /// raw line bytes (without trailing `\r\n`) and returns `true` if accepted.
    /// Lines whose content exceeds `maxLineBytes` are skipped without invoking
    /// `handle` while advancing the consumed offset past the oversized bytes.
    /// Unterminated trailing bytes within `maxLineBytes` at EOF only advance
    /// the returned offset when `handle` returns `true` (so an incomplete line
    /// flushed mid-write is retried on the next refresh).
    /// Throws on file open, regular-file validation, total-byte cap, seek, or
    /// read failures so callers never mistake I/O errors for EOF.
    @discardableResult
    public static func forEachLine(
        in file: URL,
        fromOffset startOffset: UInt64 = 0,
        chunkSize: Int = 64 * 1024,
        maxLineBytes: Int = defaultMaxLineBytes,
        maxTotalBytes: UInt64? = defaultMaxTotalBytes,
        followSymlinks: Bool = true,
        handle: (Data) -> Bool
    ) throws -> UInt64 {
        let fileHandle = try openRegularFileHandle(at: file, followSymlinks: followSymlinks)
        defer { try? fileHandle.close() }

        if startOffset > 0 {
            try fileHandle.seek(toOffset: startOffset)
        }

        let effectiveChunkSize = max(1, chunkSize)
        var state = ForwardScanState(
            consumedOffset: startOffset,
            chunkSize: effectiveChunkSize,
            maxLineBytes: max(0, maxLineBytes)
        )
        var totalBytesRead: UInt64 = 0

        while true {
            var reachedEOF = false
            try autoreleasepool {
                let readCount = nextForwardReadCount(
                    chunkSize: effectiveChunkSize,
                    totalBytesRead: totalBytesRead,
                    maxTotalBytes: maxTotalBytes
                )
                guard let chunk = try fileHandle.read(upToCount: readCount), !chunk.isEmpty else {
                    reachedEOF = true
                    return
                }
                if let limit = maxTotalBytes, totalBytesRead >= limit {
                    throw StreamError.maxTotalBytesExceeded(limit: limit)
                }
                totalBytesRead += UInt64(chunk.count)
                state.consume(chunk: chunk, handle: handle)
            }
            if reachedEOF { break }
        }

        state.finish(handle: handle)
        return state.consumedOffset
    }

    /// Streams lines from EOF backwards in fixed chunks (never materializing
    /// the whole file in memory). Lines whose content exceeds `maxLineBytes`
    /// are skipped in bounded memory without invoking `handle`. Stops
    /// immediately when `handle` returns `true`.
    /// Throws on file open, regular-file validation, total-byte cap, seek, or
    /// read failures instead of silently returning.
    public static func forEachLineReversed(
        in file: URL,
        chunkSize: Int = 64 * 1024,
        maxLineBytes: Int = defaultMaxLineBytes,
        maxTotalBytes: UInt64? = defaultMaxTotalBytes,
        followSymlinks: Bool = true,
        handle: (Data) -> Bool
    ) throws {
        let fileHandle = try openRegularFileHandle(at: file, followSymlinks: followSymlinks)
        defer { try? fileHandle.close() }

        let fileSize = try fileHandle.seekToEnd()
        guard fileSize > 0 else { return }

        let effectiveChunkSize = max(1, chunkSize)
        var remaining = fileSize
        var totalBytesRead: UInt64 = 0
        var state = ReverseScanState(maxLineBytes: max(0, maxLineBytes))

        while remaining > 0, !state.stopped {
            let readSize = try nextReverseReadSize(
                chunkSize: effectiveChunkSize,
                remaining: remaining,
                totalBytesRead: totalBytesRead,
                maxTotalBytes: maxTotalBytes
            )
            remaining -= UInt64(readSize)

            try autoreleasepool {
                try fileHandle.seek(toOffset: remaining)
                guard let chunk = try fileHandle.read(upToCount: readSize), !chunk.isEmpty else {
                    throw StreamError.unexpectedEOF
                }
                totalBytesRead += UInt64(chunk.count)
                state.consume(chunk: chunk, isStartOfFile: remaining == 0, handle: handle)
            }
        }
    }

    private static func nextForwardReadCount(
        chunkSize: Int,
        totalBytesRead: UInt64,
        maxTotalBytes: UInt64?
    ) -> Int {
        guard let limit = maxTotalBytes else { return chunkSize }
        if totalBytesRead >= limit {
            return 1
        }
        return Int(min(UInt64(chunkSize), limit - totalBytesRead))
    }

    private static func nextReverseReadSize(
        chunkSize: Int,
        remaining: UInt64,
        totalBytesRead: UInt64,
        maxTotalBytes: UInt64?
    ) throws -> Int {
        guard let limit = maxTotalBytes else {
            return Int(min(UInt64(chunkSize), remaining))
        }
        guard totalBytesRead < limit else {
            throw StreamError.maxTotalBytesExceeded(limit: limit)
        }
        return Int(min(UInt64(chunkSize), min(remaining, limit - totalBytesRead)))
    }
}

private struct ForwardScanState {
    var consumedOffset: UInt64
    let chunkSize: Int
    let maxLineBytes: Int
    private var buffer = Data()
    private var discardingOversizedLine = false

    init(consumedOffset: UInt64, chunkSize: Int, maxLineBytes: Int) {
        self.consumedOffset = consumedOffset
        self.chunkSize = chunkSize
        self.maxLineBytes = maxLineBytes
    }

    mutating func consume(chunk: Data, handle: (Data) -> Bool) {
        var chunkIndex = chunk.startIndex
        while chunkIndex < chunk.endIndex {
            if let newlineIndex = chunk[chunkIndex...].firstIndex(of: JSONLStream.newline) {
                consumeTerminatedLine(
                    segment: chunk[chunkIndex ..< newlineIndex],
                    handle: handle
                )
                chunkIndex = chunk.index(after: newlineIndex)
            } else {
                consumeUnterminatedTail(chunk[chunkIndex...])
                break
            }
        }
    }

    mutating func finish(handle: (Data) -> Bool) {
        guard !discardingOversizedLine, !buffer.isEmpty else { return }
        let hasTrailingCR = buffer.last == JSONLStream.carriageReturn
        let lineEnd = hasTrailingCR ? buffer.index(before: buffer.endIndex) : buffer.endIndex
        if lineEnd > buffer.startIndex {
            let tailData = buffer[buffer.startIndex ..< lineEnd]
            if autoreleasepool(invoking: { handle(tailData) }) {
                consumedOffset += UInt64(buffer.count)
            }
        } else {
            consumedOffset += UInt64(buffer.count)
        }
    }

    private mutating func consumeTerminatedLine(segment: Data.SubSequence, handle: (Data) -> Bool) {
        if discardingOversizedLine {
            consumedOffset += UInt64(segment.count) + 1
            discardingOversizedLine = false
            return
        }

        if buffer.isEmpty {
            emitInlineSegment(segment, handle: handle)
            consumedOffset += UInt64(segment.count) + 1
            return
        }

        let hasTrailingCR = segment.isEmpty
            ? (buffer.last == JSONLStream.carriageReturn)
            : (segment.last == JSONLStream.carriageReturn)
        let trimmedLength = buffer.count + segment.count - (hasTrailingCR ? 1 : 0)
        let rawLineLength = UInt64(buffer.count) + UInt64(segment.count) + 1

        if trimmedLength > maxLineBytes {
            buffer.removeAll(keepingCapacity: false)
        } else if trimmedLength > 0 {
            buffer.append(segment)
            let lineEnd = hasTrailingCR ? buffer.index(before: buffer.endIndex) : buffer.endIndex
            _ = autoreleasepool { handle(buffer[buffer.startIndex ..< lineEnd]) }
            buffer.removeAll(keepingCapacity: buffer.count <= chunkSize)
        } else {
            buffer.removeAll(keepingCapacity: true)
        }
        consumedOffset += rawLineLength
    }

    private func emitInlineSegment(_ segment: Data.SubSequence, handle: (Data) -> Bool) {
        var lineEnd = segment.endIndex
        if lineEnd > segment.startIndex, segment[segment.index(before: lineEnd)] == JSONLStream.carriageReturn {
            lineEnd = segment.index(before: lineEnd)
        }
        let trimmedLength = segment.distance(from: segment.startIndex, to: lineEnd)
        if trimmedLength > 0, trimmedLength <= maxLineBytes {
            _ = autoreleasepool { handle(segment[segment.startIndex ..< lineEnd]) }
        }
    }

    private mutating func consumeUnterminatedTail(_ tail: Data.SubSequence) {
        if discardingOversizedLine {
            consumedOffset += UInt64(tail.count)
            return
        }

        let totalBytes = buffer.count + tail.count
        let lastByte = tail.last ?? buffer.last
        let effectiveLength = (lastByte == JSONLStream.carriageReturn) ? totalBytes - 1 : totalBytes

        if effectiveLength > maxLineBytes {
            consumedOffset += UInt64(buffer.count) + UInt64(tail.count)
            buffer.removeAll(keepingCapacity: false)
            discardingOversizedLine = true
        } else {
            buffer.append(tail)
        }
    }
}

private struct ReverseScanState {
    let maxLineBytes: Int
    var stopped = false
    private var carryChunks: [Data] = []
    private var carryByteCount = 0
    private var discardingOversizedLine = false

    init(maxLineBytes: Int) {
        self.maxLineBytes = maxLineBytes
    }

    mutating func consume(chunk: Data, isStartOfFile: Bool, handle: (Data) -> Bool) {
        var end = chunk.endIndex
        while let newlineIndex = chunk[chunk.startIndex ..< end].lastIndex(of: JSONLStream.newline) {
            let start = chunk.index(after: newlineIndex)
            consumeSegment(chunk[start ..< end], handle: handle)
            if stopped { return }
            end = newlineIndex
        }

        let prefix = chunk[chunk.startIndex ..< end]
        if isStartOfFile {
            consumeSegment(prefix, handle: handle)
        } else {
            bufferPrefix(prefix, wholeChunk: end == chunk.endIndex ? chunk : nil)
        }
    }

    private mutating func consumeSegment(_ segment: Data.SubSequence, handle: (Data) -> Bool) {
        if discardingOversizedLine {
            discardingOversizedLine = false
            return
        }

        if carryChunks.isEmpty {
            emitInlineSegment(segment, handle: handle)
            return
        }

        let hasTrailingCR = carryChunks[0].last == JSONLStream.carriageReturn
        let trimmedLength = segment.count + carryByteCount - (hasTrailingCR ? 1 : 0)
        if trimmedLength > 0, trimmedLength <= maxLineBytes {
            let lineData = assembleCarryLine(prefix: segment, hasTrailingCR: hasTrailingCR)
            clearCarry()
            if autoreleasepool(invoking: { handle(lineData) }) {
                stopped = true
            }
        } else {
            clearCarry()
        }
    }

    private mutating func emitInlineSegment(_ segment: Data.SubSequence, handle: (Data) -> Bool) {
        var lineEnd = segment.endIndex
        if lineEnd > segment.startIndex, segment[segment.index(before: lineEnd)] == JSONLStream.carriageReturn {
            lineEnd = segment.index(before: lineEnd)
        }
        let trimmedLength = segment.distance(from: segment.startIndex, to: lineEnd)
        guard trimmedLength > 0, trimmedLength <= maxLineBytes else { return }
        if autoreleasepool(invoking: { handle(segment[segment.startIndex ..< lineEnd]) }) {
            stopped = true
        }
    }

    private mutating func bufferPrefix(_ prefix: Data.SubSequence, wholeChunk: Data?) {
        guard !discardingOversizedLine, !prefix.isEmpty else { return }

        let newTotal = carryByteCount + prefix.count
        let lastByte = carryChunks.first?.last ?? prefix.last
        let effectiveLength = (lastByte == JSONLStream.carriageReturn) ? newTotal - 1 : newTotal

        if effectiveLength > maxLineBytes {
            clearCarry()
            discardingOversizedLine = true
        } else {
            carryChunks.append(wholeChunk ?? Data(prefix))
            carryByteCount = newTotal
        }
    }

    private func assembleCarryLine(prefix: Data.SubSequence, hasTrailingCR: Bool) -> Data {
        var lineData = Data(capacity: prefix.count + carryByteCount)
        if !prefix.isEmpty {
            lineData.append(prefix)
        }
        for index in carryChunks.indices.reversed() {
            lineData.append(carryChunks[index])
        }
        if hasTrailingCR {
            lineData.removeLast()
        }
        return lineData
    }

    private mutating func clearCarry() {
        carryChunks.removeAll(keepingCapacity: false)
        carryByteCount = 0
    }
}

/// Lightweight per-reader JSON index cache stored in `~/Library/Caches/ZMeter/`
/// so cold starts skip re-parsing untouched historical JSONL transcripts.
public enum ReaderDiskCache {
    public static let maxCacheBytes = BoundedFileReader.maxReaderDiskCacheBytes

    public static var cacheDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Caches/ZMeter", directoryHint: .isDirectory)
    }

    public static func load<T: Decodable>(
        _ type: T.Type,
        name: String,
        in directory: URL = ReaderDiskCache.cacheDir,
        maxBytes: Int = ReaderDiskCache.maxCacheBytes
    ) -> T? {
        let url = directory.appending(component: name)
        guard let data = BoundedFileReader.readData(at: url, maxBytes: maxBytes) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    @discardableResult
    public static func save(
        _ value: some Encodable,
        name: String,
        in directory: URL = ReaderDiskCache.cacheDir
    ) -> Bool {
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: directory.path(percentEncoded: false)) {
            try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        guard let data = try? JSONEncoder().encode(value) else { return false }
        do {
            try data.write(to: directory.appending(component: name), options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
