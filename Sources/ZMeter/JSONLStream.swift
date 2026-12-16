import Foundation

/// Streams UTF-8 JSONL lines from a byte offset in fixed chunks so large
/// transcripts never materialize whole-file strings in memory, and appended
/// files only scan newly written bytes.
enum JSONLStream {
    private static let newline = UInt8(ascii: "\n")
    private static let carriageReturn = UInt8(ascii: "\r")

    /// Streams complete lines starting at `startOffset`. `handle` receives the
    /// raw line bytes (without trailing `\r\n`) and returns `true` if accepted.
    /// Unterminated trailing bytes at EOF only advance the returned offset when
    /// `handle` returns `true` (so an incomplete line flushed mid-write is
    /// retried on the next refresh).
    @discardableResult
    static func forEachLine(
        in file: URL,
        fromOffset startOffset: UInt64 = 0,
        chunkSize: Int = 64 * 1024,
        handle: (Data) -> Bool
    ) -> UInt64 {
        guard let fh = try? FileHandle(forReadingFrom: file) else {
            return startOffset
        }
        defer { try? fh.close() }

        if startOffset > 0 {
            do {
                try fh.seek(toOffset: startOffset)
            } catch {
                return startOffset
            }
        }

        var buffer = Data()
        var consumedOffset = startOffset

        while true {
            var eof = false
            autoreleasepool {
                guard let chunk = try? fh.read(upToCount: chunkSize), !chunk.isEmpty else {
                    eof = true
                    return
                }
                buffer.append(chunk)
                var lineStart = buffer.startIndex
                while let nl = buffer[lineStart...].firstIndex(of: newline) {
                    let rawLen = buffer.distance(from: lineStart, to: nl) + 1
                    var lineEnd = nl
                    if lineEnd > lineStart && buffer[buffer.index(before: lineEnd)] == carriageReturn {
                        lineEnd = buffer.index(before: lineEnd)
                    }
                    if lineEnd > lineStart {
                        let lineData = buffer[lineStart..<lineEnd]
                        _ = autoreleasepool { handle(lineData) }
                    }
                    consumedOffset += UInt64(rawLen)
                    lineStart = buffer.index(after: nl)
                }
                if lineStart > buffer.startIndex {
                    buffer.removeSubrange(buffer.startIndex..<lineStart)
                }
            }
            if eof { break }
        }

        if !buffer.isEmpty {
            var lineEnd = buffer.endIndex
            if lineEnd > buffer.startIndex && buffer[buffer.index(before: lineEnd)] == carriageReturn {
                lineEnd = buffer.index(before: lineEnd)
            }
            if lineEnd > buffer.startIndex {
                let tailData = buffer[buffer.startIndex..<lineEnd]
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
    static func forEachLineReversed(
        in file: URL,
        chunkSize: Int = 64 * 1024,
        handle: (Data) -> Bool
    ) {
        guard let fh = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? fh.close() }

        let fileSize: UInt64
        do {
            fileSize = try fh.seekToEnd()
        } catch {
            return
        }
        guard fileSize > 0 else { return }

        var remaining = fileSize
        var carry = Data()
        var stopped = false

        while remaining > 0 && !stopped {
            let readSize = Int(min(UInt64(chunkSize), remaining))
            remaining -= UInt64(readSize)

            autoreleasepool {
                do {
                    try fh.seek(toOffset: remaining)
                } catch {
                    stopped = true
                    return
                }
                guard let chunk = try? fh.read(upToCount: readSize), !chunk.isEmpty else {
                    stopped = true
                    return
                }

                var combined = chunk
                if !carry.isEmpty {
                    combined.append(carry)
                }

                var end = combined.endIndex
                while let nl = combined[combined.startIndex..<end].lastIndex(of: newline) {
                    let start = combined.index(after: nl)
                    var lineEnd = end
                    if lineEnd > start && combined[combined.index(before: lineEnd)] == carriageReturn {
                        lineEnd = combined.index(before: lineEnd)
                    }
                    if lineEnd > start {
                        let lineData = combined[start..<lineEnd]
                        if autoreleasepool(invoking: { handle(lineData) }) {
                            stopped = true
                            return
                        }
                    }
                    end = nl
                }

                if remaining == 0 {
                    var lineEnd = end
                    if lineEnd > combined.startIndex && combined[combined.index(before: lineEnd)] == carriageReturn {
                        lineEnd = combined.index(before: lineEnd)
                    }
                    if lineEnd > combined.startIndex {
                        let firstLine = combined[combined.startIndex..<lineEnd]
                        if autoreleasepool(invoking: { handle(firstLine) }) {
                            stopped = true
                            return
                        }
                    }
                    carry = Data()
                } else {
                    carry = end > combined.startIndex ? combined.subdata(in: combined.startIndex..<end) : Data()
                }
            }
        }
    }
}

/// Lightweight per-reader JSON index cache stored in `~/Library/Caches/ZMeter/`
/// so cold starts skip re-parsing untouched historical JSONL transcripts.
enum ReaderDiskCache {
    static var cacheDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Caches/ZMeter", directoryHint: .isDirectory)
    }

    static func load<T: Decodable>(_ type: T.Type, name: String) -> T? {
        let url = cacheDir.appending(component: name)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func save<T: Encodable>(_ value: T, name: String) {
        let dir = cacheDir
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path(percentEncoded: false)) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: dir.appending(component: name), options: .atomic)
    }
}
