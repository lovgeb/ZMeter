import Foundation

/// Streams UTF-8 JSONL lines from a byte offset in fixed chunks so large
/// transcripts never materialize whole-file strings in memory, and appended
/// files only scan newly written bytes.
public enum JSONLStream {
    public enum StreamError: Error, Equatable {
        case unexpectedEOF
    }

    private static let newline = UInt8(ascii: "\n")
    private static let carriageReturn = UInt8(ascii: "\r")

    /// Streams complete lines starting at `startOffset`. `handle` receives the
    /// raw line bytes (without trailing `\r\n`) and returns `true` if accepted.
    /// Unterminated trailing bytes at EOF only advance the returned offset when
    /// `handle` returns `true` (so an incomplete line flushed mid-write is
    /// retried on the next refresh).
    /// Throws on file open, seek, or read failures so callers never mistake
    /// I/O errors for EOF.
    @discardableResult
    public static func forEachLine(
        in file: URL,
        fromOffset startOffset: UInt64 = 0,
        chunkSize: Int = 64 * 1024,
        handle: (Data) -> Bool
    ) throws -> UInt64 {
        let fh = try FileHandle(forReadingFrom: file)
        defer { try? fh.close() }

        if startOffset > 0 {
            try fh.seek(toOffset: startOffset)
        }

        var buffer = Data()
        var consumedOffset = startOffset

        while true {
            var eof = false
            try autoreleasepool {
                guard let chunk = try fh.read(upToCount: chunkSize), !chunk.isEmpty else {
                    eof = true
                    return
                }
                buffer.append(chunk)
                var lineStart = buffer.startIndex
                while let nl = buffer[lineStart...].firstIndex(of: newline) {
                    let rawLen = buffer.distance(from: lineStart, to: nl) + 1
                    var lineEnd = nl
                    if lineEnd > lineStart, buffer[buffer.index(before: lineEnd)] == carriageReturn {
                        lineEnd = buffer.index(before: lineEnd)
                    }
                    if lineEnd > lineStart {
                        let lineData = buffer[lineStart ..< lineEnd]
                        _ = autoreleasepool { handle(lineData) }
                    }
                    consumedOffset += UInt64(rawLen)
                    lineStart = buffer.index(after: nl)
                }
                if lineStart > buffer.startIndex {
                    buffer.removeSubrange(buffer.startIndex ..< lineStart)
                }
            }
            if eof { break }
        }

        if !buffer.isEmpty {
            var lineEnd = buffer.endIndex
            if lineEnd > buffer.startIndex, buffer[buffer.index(before: lineEnd)] == carriageReturn {
                lineEnd = buffer.index(before: lineEnd)
            }
            if lineEnd > buffer.startIndex {
                let tailData = buffer[buffer.startIndex ..< lineEnd]
                if autoreleasepool(invoking: { handle(tailData) }) {
                    consumedOffset += UInt64(buffer.count)
                }
            } else {
                consumedOffset += UInt64(buffer.count)
            }
        }

        return consumedOffset
    }

    /// Streams lines from EOF backwards in fixed chunks (never materializing
    /// the whole file in memory). Stops immediately when `handle` returns `true`.
    /// Throws on file open, seek, or read failures instead of silently returning.
    public static func forEachLineReversed(
        in file: URL,
        chunkSize: Int = 64 * 1024,
        handle: (Data) -> Bool
    ) throws {
        let fh = try FileHandle(forReadingFrom: file)
        defer { try? fh.close() }

        let fileSize = try fh.seekToEnd()
        guard fileSize > 0 else { return }

        var remaining = fileSize
        var carry = Data()
        var stopped = false

        while remaining > 0, !stopped {
            let readSize = Int(min(UInt64(chunkSize), remaining))
            remaining -= UInt64(readSize)

            try autoreleasepool {
                try fh.seek(toOffset: remaining)
                guard let chunk = try fh.read(upToCount: readSize), !chunk.isEmpty else {
                    throw StreamError.unexpectedEOF
                }

                var combined = chunk
                if !carry.isEmpty {
                    combined.append(carry)
                }

                var end = combined.endIndex
                while let nl = combined[combined.startIndex ..< end].lastIndex(of: newline) {
                    let start = combined.index(after: nl)
                    var lineEnd = end
                    if lineEnd > start, combined[combined.index(before: lineEnd)] == carriageReturn {
                        lineEnd = combined.index(before: lineEnd)
                    }
                    if lineEnd > start {
                        let lineData = combined[start ..< lineEnd]
                        if autoreleasepool(invoking: { handle(lineData) }) {
                            stopped = true
                            return
                        }
                    }
                    end = nl
                }

                if remaining == 0 {
                    var lineEnd = end
                    if lineEnd > combined.startIndex, combined[combined.index(before: lineEnd)] == carriageReturn {
                        lineEnd = combined.index(before: lineEnd)
                    }
                    if lineEnd > combined.startIndex {
                        let firstLine = combined[combined.startIndex ..< lineEnd]
                        if autoreleasepool(invoking: { handle(firstLine) }) {
                            stopped = true
                            return
                        }
                    }
                    carry = Data()
                } else {
                    carry = end > combined.startIndex ? combined.subdata(in: combined.startIndex ..< end) : Data()
                }
            }
        }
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
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path(percentEncoded: false)) {
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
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
