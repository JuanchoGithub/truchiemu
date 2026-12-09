import Foundation
import zlib

/// Reads a zlib stream.
///
/// The app uses the function for the files that the build scripts compress.
enum CompressedData {

    /// The size of one read block.
    private static let blockSize = 256 * 1024

    /// The data of a zlib stream.
    ///
    /// The method returns nil when the stream is broken or when the stream
    /// holds no data.
    static func inflate(_ data: Data) -> Data? {
        var stream = z_stream()
        let initStatus = inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else { return nil }
        defer { inflateEnd(&stream) }

        var output = Data()
        var buffer = [UInt8](repeating: 0, count: blockSize)
        var failed = false

        data.withUnsafeBytes { raw in
            guard let source = raw.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer(mutating: source)
            stream.avail_in = uInt(raw.count)

            while true {
                let status = buffer.withUnsafeMutableBytes { pointer -> Int32 in
                    stream.next_out = pointer.bindMemory(to: Bytef.self).baseAddress!
                    stream.avail_out = uInt(pointer.count)
                    return zlib.inflate(&stream, Z_NO_FLUSH)
                }

                let produced = buffer.count - Int(stream.avail_out)
                if produced > 0 {
                    output.append(buffer, count: produced)
                }

                if status == Z_STREAM_END { break }
                if status != Z_OK && status != Z_BUF_ERROR {
                    failed = true
                    break
                }
                if produced == 0 && stream.avail_in == 0 {
                    failed = true
                    break
                }
            }
        }

        if failed || output.isEmpty { return nil }
        return output
    }
}
