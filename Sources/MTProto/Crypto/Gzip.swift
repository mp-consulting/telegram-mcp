import Foundation

#if canImport(zlib)
import zlib
#else
import CZlib
#endif

/// `gzip_packed` payloads: the server compresses large answers.
public enum Gzip {
    public static func inflate(_ data: Data) throws -> Data {
        var stream = z_stream()
        // 15 window bits, +32: a zlib or a gzip header.
        guard inflateInit2_(&stream, 15 + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw TLError("zlib could not start")
        }
        defer { inflateEnd(&stream) }
        var output = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        let status: Int32 = data.withUnsafeBytes { (input: UnsafeRawBufferPointer) -> Int32 in
            stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
            stream.avail_in = uInt(input.count)
            while true {
                let result: Int32 = chunk.withUnsafeMutableBufferPointer { buffer in
                    stream.next_out = buffer.baseAddress
                    stream.avail_out = uInt(buffer.count)
                    return inflateChunk(&stream)
                }
                output.append(contentsOf: chunk[0..<chunk.count - Int(stream.avail_out)])
                if result == Z_STREAM_END { return Z_OK }
                if result != Z_OK { return result }
                if stream.avail_in == 0 && stream.avail_out != 0 { return Z_BUF_ERROR }
            }
        }
        guard status == Z_OK else { throw TLError("zlib inflate failed (\(status))") }
        return output
    }

    /// gzip-compressed data (for tests and large requests).
    public static func deflate(_ data: Data) throws -> Data {
        var stream = z_stream()
        // 15 + 16: a gzip header, as Telegram writes.
        guard deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw TLError("zlib could not start")
        }
        defer { deflateEnd(&stream) }
        var output = Data(count: Int(deflateBound(&stream, uLong(data.count))) + 32)
        let capacity = output.count
        let status: Int32 = data.withUnsafeBytes { (input: UnsafeRawBufferPointer) -> Int32 in
            output.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) -> Int32 in
                stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
                stream.avail_in = uInt(input.count)
                stream.next_out = out.bindMemory(to: UInt8.self).baseAddress
                stream.avail_out = uInt(capacity)
                return deflateAll(&stream)
            }
        }
        guard status == Z_STREAM_END else { throw TLError("zlib deflate failed (\(status))") }
        return output.prefix(Int(stream.total_out))
    }

}

// Outside the enum, whose own `inflate` and `deflate` would hide zlib's.
private func inflateChunk(_ stream: inout z_stream) -> Int32 { inflate(&stream, Z_NO_FLUSH) }
private func deflateAll(_ stream: inout z_stream) -> Int32 { deflate(&stream, Z_FINISH) }
