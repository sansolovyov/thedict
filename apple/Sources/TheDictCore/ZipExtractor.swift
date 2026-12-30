import Compression
import Foundation

/// Zero-dependency ZIP archive extractor using Apple's `Compression` framework.
///
/// Supports standard ZIP archives with method 0 (STORE) and method 8 (raw DEFLATE),
/// parses the Central Directory so data descriptors (bit 3) are handled accurately,
/// and protects against Zip Slip path traversal.
public enum ZipExtractor {
    private static let eocdSignature: UInt32 = 0x0605_4b50
    private static let centralDirSignature: UInt32 = 0x0201_4b50
    private static let localHeaderSignature: UInt32 = 0x0403_4b50
    private static let methodStore: UInt16 = 0
    private static let methodDeflate: UInt16 = 8
    private static let ioChunkSize = 65_536

    private struct CentralDirectoryEntry {
        let name: String
        let compressionMethod: UInt16
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64
        let isDirectory: Bool
    }

    /// Extracts `archiveURL` into a newly created temporary directory and returns its URL.
    /// Automatically cleans up the temporary directory if extraction fails.
    public static func extractToTemporaryDirectory(archiveURL: URL) throws -> URL {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("thedict-zip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        do {
            try extract(archiveURL: archiveURL, to: tempDir, cleanupDestinationOnError: true)
            return tempDir
        } catch {
            try? FileManager.default.removeItem(at: tempDir)
            throw error
        }
    }

    /// Extracts `archiveURL` into `destinationURL`.
    public static func extract(
        archiveURL: URL,
        to destinationURL: URL,
        cleanupDestinationOnError: Bool = false
    ) throws {
        let fm = FileManager.default
        let destinationExisted = fm.fileExists(atPath: destinationURL.path)
        if !destinationExisted {
            try fm.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        }

        do {
            try performExtract(archiveURL: archiveURL, to: destinationURL)
        } catch {
            if cleanupDestinationOnError || !destinationExisted {
                try? fm.removeItem(at: destinationURL)
            }
            throw error
        }
    }

    private static func performExtract(archiveURL: URL, to destinationURL: URL) throws {
        let fm = FileManager.default
        let fileHandle = try FileHandle(forReadingFrom: archiveURL)
        defer { try? fileHandle.close() }

        let fileSize = try fileHandle.seekToEnd()
        guard fileSize >= 22 else {
            throw TheDictError("Invalid ZIP archive: file is too small.")
        }

        let (centralDirOffset, centralDirSize, totalEntries) = try findEOCD(
            fileHandle: fileHandle,
            fileSize: fileSize
        )

        guard centralDirOffset + centralDirSize <= fileSize else {
            throw TheDictError("Invalid ZIP archive: Central Directory extends past end of file.")
        }

        try fileHandle.seek(toOffset: centralDirOffset)
        guard let cdData = try fileHandle.read(upToCount: Int(centralDirSize)),
              cdData.count == Int(centralDirSize) else {
            throw TheDictError("Invalid ZIP archive: could not read Central Directory.")
        }

        let entries = try parseCentralDirectory(cdData, expectedCount: totalEntries)
        let canonicalDest = destinationURL.standardizedFileURL
        let destPrefix = canonicalDest.path.hasSuffix("/") ? canonicalDest.path : canonicalDest.path + "/"

        for entry in entries {
            if shouldSkipEntry(named: entry.name) {
                continue
            }

            let targetURL = try validatedDestinationURL(
                for: entry.name,
                baseURL: canonicalDest,
                basePrefix: destPrefix
            )

            if entry.isDirectory {
                try fm.createDirectory(at: targetURL, withIntermediateDirectories: true)
                continue
            }

            let parentDir = targetURL.deletingLastPathComponent()
            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

            let dataOffset = try resolveLocalDataOffset(
                fileHandle: fileHandle,
                localHeaderOffset: entry.localHeaderOffset,
                fileSize: fileSize
            )
            guard dataOffset + entry.compressedSize <= fileSize else {
                throw TheDictError("Invalid ZIP archive: entry \"\(entry.name)\" extends past end of file.")
            }

            try extractEntry(
                entry,
                from: fileHandle,
                dataOffset: dataOffset,
                to: targetURL
            )
        }
    }

    // MARK: - ZIP Structure Parsing

    private static func findEOCD(
        fileHandle: FileHandle,
        fileSize: UInt64
    ) throws -> (centralDirOffset: UInt64, centralDirSize: UInt64, totalEntries: Int) {
        let maxSearchLen = min(fileSize, UInt64(65_557))
        let searchStart = fileSize - maxSearchLen
        try fileHandle.seek(toOffset: searchStart)
        guard let tail = try fileHandle.read(upToCount: Int(maxSearchLen)),
              tail.count >= 22 else {
            throw TheDictError("Invalid ZIP archive: failed to read End of Central Directory.")
        }

        var pos = tail.count - 22
        while true {
            if readUInt32LE(tail, at: pos) == eocdSignature {
                let commentLen = Int(readUInt16LE(tail, at: pos + 20))
                if pos + 22 + commentLen == tail.count {
                    let entriesCount = readUInt16LE(tail, at: pos + 10)
                    let cdSize = readUInt32LE(tail, at: pos + 12)
                    let cdOffset = readUInt32LE(tail, at: pos + 16)
                    if entriesCount == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF {
                        throw TheDictError("ZIP64 archives are not supported.")
                    }
                    return (UInt64(cdOffset), UInt64(cdSize), Int(entriesCount))
                }
            }
            if pos == 0 { break }
            pos -= 1
        }

        throw TheDictError("Invalid ZIP archive: End of Central Directory record not found.")
    }

    private static func parseCentralDirectory(
        _ data: Data,
        expectedCount: Int
    ) throws -> [CentralDirectoryEntry] {
        var entries: [CentralDirectoryEntry] = []
        entries.reserveCapacity(expectedCount)
        var offset = 0

        for _ in 0..<expectedCount {
            guard offset + 46 <= data.count else {
                throw TheDictError("Invalid ZIP archive: truncated Central Directory entry.")
            }
            guard readUInt32LE(data, at: offset) == centralDirSignature else {
                throw TheDictError("Invalid ZIP archive: bad Central Directory signature.")
            }

            let method = readUInt16LE(data, at: offset + 10)
            let compressedSize = UInt64(readUInt32LE(data, at: offset + 20))
            let uncompressedSize = UInt64(readUInt32LE(data, at: offset + 24))
            let nameLen = Int(readUInt16LE(data, at: offset + 28))
            let extraLen = Int(readUInt16LE(data, at: offset + 30))
            let commentLen = Int(readUInt16LE(data, at: offset + 32))
            let localHeaderOffset = UInt64(readUInt32LE(data, at: offset + 42))

            let nameStart = offset + 46
            let nameEnd = nameStart + nameLen
            let nextOffset = nameEnd + extraLen + commentLen
            guard nextOffset <= data.count else {
                throw TheDictError("Invalid ZIP archive: Central Directory entry extends past bounds.")
            }

            let nameData = data.subdata(in: nameStart..<nameEnd)
            let name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
                ?? ""

            entries.append(
                CentralDirectoryEntry(
                    name: name,
                    compressionMethod: method,
                    compressedSize: compressedSize,
                    uncompressedSize: uncompressedSize,
                    localHeaderOffset: localHeaderOffset,
                    isDirectory: name.hasSuffix("/")
                )
            )
            offset = nextOffset
        }

        return entries
    }

    private static func resolveLocalDataOffset(
        fileHandle: FileHandle,
        localHeaderOffset: UInt64,
        fileSize: UInt64
    ) throws -> UInt64 {
        guard localHeaderOffset + 30 <= fileSize else {
            throw TheDictError("Invalid ZIP archive: local file header out of bounds.")
        }
        try fileHandle.seek(toOffset: localHeaderOffset)
        guard let header = try fileHandle.read(upToCount: 30), header.count == 30 else {
            throw TheDictError("Invalid ZIP archive: truncated local file header.")
        }
        guard readUInt32LE(header, at: 0) == localHeaderSignature else {
            throw TheDictError("Invalid ZIP archive: bad local file header signature.")
        }
        let nameLen = UInt64(readUInt16LE(header, at: 26))
        let extraLen = UInt64(readUInt16LE(header, at: 28))
        return localHeaderOffset + 30 + nameLen + extraLen
    }

    // MARK: - Zip Slip Protection

    private static func shouldSkipEntry(named rawName: String) -> Bool {
        if rawName.isEmpty { return true }
        let normalized = rawName.replacingOccurrences(of: "\\", with: "/")
        let components = normalized.split(separator: "/")
        if components.first == "__MACOSX" {
            return true
        }
        if components.last == ".DS_Store" {
            return true
        }
        return false
    }

    private static func validatedDestinationURL(
        for rawName: String,
        baseURL: URL,
        basePrefix: String
    ) throws -> URL {
        if rawName.contains("\0") {
            throw TheDictError("Unsafe ZIP archive: entry name contains null byte.")
        }
        let normalized = rawName.replacingOccurrences(of: "\\", with: "/")
        if normalized.hasPrefix("/") {
            throw TheDictError("Unsafe ZIP archive: absolute path \"\(rawName)\" is not allowed.")
        }

        let parts = normalized.split(separator: "/", omittingEmptySubsequences: false)
        for part in parts {
            if part == ".." {
                throw TheDictError("Unsafe ZIP archive: path traversal in \"\(rawName)\" is not allowed.")
            }
        }

        let candidate = baseURL.appendingPathComponent(normalized).standardizedFileURL
        let candidatePath = candidate.path
        guard candidatePath == baseURL.path || candidatePath.hasPrefix(basePrefix) else {
            throw TheDictError("Unsafe ZIP archive: entry \"\(rawName)\" escapes destination directory.")
        }
        return candidate
    }

    // MARK: - Entry Extraction

    private static func extractEntry(
        _ entry: CentralDirectoryEntry,
        from source: FileHandle,
        dataOffset: UInt64,
        to destinationURL: URL
    ) throws {
        FileManager.default.createFile(atPath: destinationURL.path, contents: nil)
        let output = try FileHandle(forWritingTo: destinationURL)
        defer { try? output.close() }

        try source.seek(toOffset: dataOffset)

        switch entry.compressionMethod {
        case methodStore:
            try copyBytes(from: source, to: output, count: entry.compressedSize)
        case methodDeflate:
            try inflateRawDeflate(
                from: source,
                to: output,
                compressedSize: entry.compressedSize
            )
        default:
            throw TheDictError(
                "Unsupported ZIP compression method (\(entry.compressionMethod)) for \"\(entry.name)\"."
            )
        }
    }

    private static func copyBytes(
        from source: FileHandle,
        to output: FileHandle,
        count: UInt64
    ) throws {
        var remaining = count
        while remaining > 0 {
            let toRead = Int(min(remaining, UInt64(ioChunkSize)))
            guard let chunk = try source.read(upToCount: toRead), !chunk.isEmpty else {
                throw TheDictError("Unexpected end of ZIP archive while reading stored entry.")
            }
            try output.write(contentsOf: chunk)
            remaining -= UInt64(chunk.count)
        }
    }

    private static func inflateRawDeflate(
        from source: FileHandle,
        to output: FileHandle,
        compressedSize: UInt64
    ) throws {
        let streamPtr = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { streamPtr.deallocate() }

        let initStatus = compression_stream_init(streamPtr, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        guard initStatus == COMPRESSION_STATUS_OK else {
            throw TheDictError("Failed to initialize DEFLATE decompressor.")
        }
        defer { compression_stream_destroy(streamPtr) }

        let dstCapacity = ioChunkSize
        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: dstCapacity)
        defer { dstBuffer.deallocate() }

        var remaining = compressedSize
        var finished = false

        while !finished {
            let chunk: Data
            if remaining > 0 {
                let toRead = Int(min(remaining, UInt64(ioChunkSize)))
                guard let readData = try source.read(upToCount: toRead), !readData.isEmpty else {
                    throw TheDictError("Unexpected end of ZIP archive while decompressing entry.")
                }
                chunk = readData
                remaining -= UInt64(chunk.count)
            } else {
                chunk = Data()
            }

            let flags: Int32 = (remaining == 0) ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0

            try chunk.withUnsafeBytes { rawBuf in
                let basePtr = rawBuf.bindMemory(to: UInt8.self).baseAddress
                streamPtr.pointee.src_ptr = basePtr ?? UnsafePointer<UInt8>(dstBuffer)
                streamPtr.pointee.src_size = chunk.count

                while true {
                    streamPtr.pointee.dst_ptr = dstBuffer
                    streamPtr.pointee.dst_size = dstCapacity

                    let status = compression_stream_process(streamPtr, flags)
                    let produced = dstCapacity - streamPtr.pointee.dst_size
                    if produced > 0 {
                        let outData = Data(bytesNoCopy: dstBuffer, count: produced, deallocator: .none)
                        try output.write(contentsOf: outData)
                    }

                    switch status {
                    case COMPRESSION_STATUS_OK:
                        if streamPtr.pointee.src_size == 0 && produced < dstCapacity {
                            return
                        }
                    case COMPRESSION_STATUS_END:
                        finished = true
                        return
                    default:
                        throw TheDictError("ZIP DEFLATE decompression failed (status \(status.rawValue)).")
                    }
                }
            }

            if remaining == 0 && !finished {
                // Finalize loop if input ended without hitting COMPRESSION_STATUS_END yet
                streamPtr.pointee.src_size = 0
                while !finished {
                    streamPtr.pointee.dst_ptr = dstBuffer
                    streamPtr.pointee.dst_size = dstCapacity
                    let status = compression_stream_process(
                        streamPtr,
                        Int32(COMPRESSION_STREAM_FINALIZE.rawValue)
                    )
                    let produced = dstCapacity - streamPtr.pointee.dst_size
                    if produced > 0 {
                        let outData = Data(bytesNoCopy: dstBuffer, count: produced, deallocator: .none)
                        try output.write(contentsOf: outData)
                    }
                    if status == COMPRESSION_STATUS_END {
                        finished = true
                    } else if status != COMPRESSION_STATUS_OK || produced == 0 {
                        throw TheDictError("ZIP DEFLATE stream ended prematurely.")
                    }
                }
            }
        }
    }

    // MARK: - Little-Endian Helpers

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        let b0 = UInt16(data[offset])
        let b1 = UInt16(data[offset + 1]) << 8
        return b0 | b1
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let b0 = UInt32(data[offset])
        let b1 = UInt32(data[offset + 1]) << 8
        let b2 = UInt32(data[offset + 2]) << 16
        let b3 = UInt32(data[offset + 3]) << 24
        return b0 | b1 | b2 | b3
    }
}
