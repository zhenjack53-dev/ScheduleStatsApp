import Foundation
import Compression

public enum ZipError: LocalizedError {
    case invalidArchive
    case entryNotFound(String)
    case unsupportedCompression(UInt16)
    case decompressionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidArchive:
            return "文件不是有效的 ZIP/XLSX 压缩包"
        case .entryNotFound(let name):
            return "压缩包中缺少文件：\(name)"
        case .unsupportedCompression(let method):
            return "不支持的压缩方式：\(method)"
        case .decompressionFailed(let name):
            return "解压失败：\(name)"
        }
    }
}

/// 纯 Swift 轻量级 ZIP 读取器，零第三方依赖，兼容 iOS / macOS。
public final class ZipReader {
    public struct Entry {
        public let name: String
        public let compressionMethod: UInt16
        public let compressedSize: UInt32
        public let uncompressedSize: UInt32
        public let localHeaderOffset: UInt32
    }

    private let data: Data
    public private(set) var entries: [String: Entry] = [:]

    public init(data: Data) throws {
        self.data = data
        try parseCentralDirectory()
    }

    public convenience init(url: URL) throws {
        let data = try Data(contentsOf: url)
        try self.init(data: data)
    }

    public func contains(_ path: String) -> Bool {
        entries[normalizePath(path)] != nil
    }

    public func readEntry(_ path: String) throws -> Data {
        let key = normalizePath(path)
        guard let entry = entries[key] else {
            throw ZipError.entryNotFound(path)
        }
        return try extract(entry)
    }

    private func normalizePath(_ path: String) -> String {
        var result = path.replacingOccurrences(of: "\\", with: "/")
        while result.hasPrefix("/") {
            result.removeFirst()
        }
        return result
    }

    private func parseCentralDirectory() throws {
        let count = data.count
        guard count >= 22 else { throw ZipError.invalidArchive }

        // EOCD signature: 0x06054b50, search backwards up to 65557 bytes
        let maxSearch = min(count, 65557)
        let searchStart = count - maxSearch
        var eocdOffset: Int? = nil

        var idx = count - 22
        while idx >= searchStart {
            if readUInt32(at: idx) == 0x06054b50 {
                eocdOffset = idx
                break
            }
            idx -= 1
        }

        guard let eocd = eocdOffset else {
            throw ZipError.invalidArchive
        }

        let totalEntries = Int(readUInt16(at: eocd + 10))
        let cdSize = Int(readUInt32(at: eocd + 12))
        let cdOffset = Int(readUInt32(at: eocd + 16))

        guard cdOffset >= 0, cdOffset + cdSize <= count else {
            throw ZipError.invalidArchive
        }

        var cursor = cdOffset
        for _ in 0..<totalEntries {
            guard cursor + 46 <= count, readUInt32(at: cursor) == 0x02014b50 else {
                break
            }
            let method = readUInt16(at: cursor + 10)
            let compSize = readUInt32(at: cursor + 20)
            let uncompSize = readUInt32(at: cursor + 24)
            let nameLen = Int(readUInt16(at: cursor + 28))
            let extraLen = Int(readUInt16(at: cursor + 30))
            let commentLen = Int(readUInt16(at: cursor + 32))
            let localOffset = readUInt32(at: cursor + 42)

            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= count else { throw ZipError.invalidArchive }

            let nameData = data.subdata(in: nameStart..<nameEnd)
            let name = String(data: nameData, encoding: .utf8) ?? String(data: nameData, encoding: .ascii) ?? ""
            let normalized = normalizePath(name)

            entries[normalized] = Entry(
                name: normalized,
                compressionMethod: method,
                compressedSize: compSize,
                uncompressedSize: uncompSize,
                localHeaderOffset: localOffset
            )

            cursor = nameEnd + extraLen + commentLen
        }
    }

    private func extract(_ entry: Entry) throws -> Data {
        let offset = Int(entry.localHeaderOffset)
        guard offset + 30 <= data.count, readUInt32(at: offset) == 0x04034b50 else {
            throw ZipError.invalidArchive
        }

        let nameLen = Int(readUInt16(at: offset + 26))
        let extraLen = Int(readUInt16(at: offset + 28))
        let payloadStart = offset + 30 + nameLen + extraLen
        let payloadEnd = payloadStart + Int(entry.compressedSize)

        guard payloadEnd <= data.count else {
            throw ZipError.invalidArchive
        }

        let compressed = data.subdata(in: payloadStart..<payloadEnd)

        switch entry.compressionMethod {
        case 0:
            return compressed
        case 8:
            return try inflateRawDeflate(compressed, expectedSize: Int(entry.uncompressedSize), entryName: entry.name)
        default:
            throw ZipError.unsupportedCompression(entry.compressionMethod)
        }
    }

    private func inflateRawDeflate(_ compressed: Data, expectedSize: Int, entryName: String) throws -> Data {
        if compressed.isEmpty { return Data() }

        return try compressed.withUnsafeBytes { (rawBuf: UnsafeRawBufferPointer) -> Data in
            guard let srcPtr = rawBuf.bindMemory(to: UInt8.self).baseAddress else {
                return Data()
            }

            let dummyDst = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
            defer { dummyDst.deallocate() }
            let dummySrc = UnsafePointer<UInt8>(srcPtr)

            var stream = compression_stream(
                dst_ptr: dummyDst,
                dst_size: 0,
                src_ptr: dummySrc,
                src_size: 0,
                state: nil
            )
            let initStatus = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
            guard initStatus != COMPRESSION_STATUS_ERROR else {
                throw ZipError.decompressionFailed(entryName)
            }
            defer { compression_stream_destroy(&stream) }

            stream.src_ptr = srcPtr
            stream.src_size = compressed.count

            let chunkSize = max(65536, min(expectedSize + 1024, 1_048_576))
            let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
            defer { dstBuffer.deallocate() }

            var output = Data()
            if expectedSize > 0 {
                output.reserveCapacity(expectedSize)
            }

            while true {
                stream.dst_ptr = dstBuffer
                stream.dst_size = chunkSize

                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    output.append(dstBuffer, count: produced)
                }

                switch status {
                case COMPRESSION_STATUS_OK:
                    continue
                case COMPRESSION_STATUS_END:
                    return output
                default:
                    throw ZipError.decompressionFailed(entryName)
                }
            }
        }
    }

    private func readUInt16(at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private func readUInt32(at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}
