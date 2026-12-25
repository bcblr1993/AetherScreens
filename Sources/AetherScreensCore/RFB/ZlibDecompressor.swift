import Foundation
import zlib

/// Persistent stream decompressor for the RFB Zlib encoding extension (type 6).
/// In RFB, a single continuous zlib stream is shared across all rectangles and updates.
public final class ZlibDecompressor: @unchecked Sendable {
    private var stream = z_stream()
    private var isInitialized = false

    public init() {
        let ret = inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        isInitialized = (ret == Z_OK)
    }

    deinit {
        if isInitialized {
            inflateEnd(&stream)
        }
    }

    public func reset() {
        if isInitialized {
            inflateReset(&stream)
        }
    }

    /// Inflate a variable-length tile stream without trusting a remote output size.
    /// ZRLE uses its own instance; its dictionary must not be shared with Zlib rectangles.
    /// Inflates directly into the growing output buffer to eliminate intermediate chunk copies.
    func decompress(data: Data, maximumBytes: Int) -> Data? {
        guard isInitialized, !data.isEmpty, data.count <= Int(uInt.max),
              maximumBytes > 0, maximumBytes < Int.max else { return nil }
        let initialCapacity = min(maximumBytes + 1, max(65_536, min(data.count * 4, 262_144)))
        var output = Data(count: initialCapacity)
        var totalProduced = 0
        let success = data.withUnsafeBytes { input -> Bool in
            guard let base = input.baseAddress?.assumingMemoryBound(to: Bytef.self) else { return false }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(data.count)
            defer { stream.next_in = nil; stream.next_out = nil }
            while true {
                let remainingAllowed = maximumBytes - totalProduced
                let availableCapacity = output.count - totalProduced
                if availableCapacity == 0 {
                    let growBy = min(max(output.count, 65_536), remainingAllowed + 1)
                    output.count += growBy
                }
                // Write directly into output tail; allow at most 1 extra byte to detect overflow.
                let writable = min(output.count - totalProduced, remainingAllowed + 1)
                let previousInput = stream.avail_in
                let status = output.withUnsafeMutableBytes { buffer -> Int32 in
                    let tail = buffer.baseAddress!.advanced(by: totalProduced).assumingMemoryBound(to: Bytef.self)
                    stream.next_out = tail
                    stream.avail_out = uInt(writable)
                    return inflate(&stream, Z_SYNC_FLUSH)
                }
                let produced = writable - Int(stream.avail_out)
                guard produced <= remainingAllowed,
                      status == Z_OK || status == Z_STREAM_END || status == Z_BUF_ERROR else { return false }
                totalProduced += produced
                if status == Z_STREAM_END {
                    guard stream.avail_in == 0 else { return false }
                    inflateReset(&stream)
                    return true
                }
                if stream.avail_in == 0 && produced < writable { return true }
                guard produced > 0 || stream.avail_in < previousInput else { return false }
            }
        }
        guard success else { return nil }
        output.count = totalProduced
        return output
    }

    /// Decode exactly one rectangle, consuming its entire compressed payload.
    public func decompress(data: Data, expectedBytes: Int) -> Data? {
        guard let output = decompress(data: data, maximumBytes: expectedBytes),
              output.count == expectedBytes else { return nil }
        return output
    }
}
