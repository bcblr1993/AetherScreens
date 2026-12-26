import Foundation
import Accelerate

/// Wire color precision. This changes pixel representation, never desktop size.
/// Lower precision can reduce payload size; compressed savings depend on content.
public enum RFBColorDepth: String, Codable, CaseIterable, Sendable {
    case fullColor
    case rgb565

    var pixelFormat: RFBPixelFormat {
        switch self {
        case .fullColor: return .standardBGRA32
        case .rgb565:
            return RFBPixelFormat(bitsPerPixel: 16, depth: 16, redMax: 31, greenMax: 63,
                                  blueMax: 31, redShift: 11, greenShift: 5, blueShift: 0)
        }
    }
    var bytesPerPixel: Int { self == .fullColor ? 4 : 2 }
    var compactBytesPerPixel: Int { self == .fullColor ? 3 : 2 }

    static func bgra565(_ value: UInt16) -> UInt32 {
        let blue = UInt32(value & 31) * 255 / 31
        let green = UInt32((value >> 5) & 63) * 255 / 63
        let red = UInt32((value >> 11) & 31) * 255 / 31
        return blue | green << 8 | red << 16 | 0xff000000
    }

    /// Precomputed 65,536-entry little-endian BGRA lookup table for scalar 16-bit RGB565 wire pixels (RLE / palette / gradient).
    static let rgb565LittleEndianLookup: [UInt32] = (0..<65536).map {
        bgra565(UInt16($0)).littleEndian
    }

    /// Exact L1-cached 256-byte correction tables mapping `vImageConvert_RGB565toBGRA8888`'s rounded 5/6-bit
    /// channels to RFB's integer-truncated `(channel * 255) / max` channels with zero precision drift.
    private static let vImageRGB565CorrectionTables: (lut5: [Pixel_8], lut6: [Pixel_8]) = {
        var lut5 = [Pixel_8](repeating: 0, count: 256)
        var lut6 = [Pixel_8](repeating: 0, count: 256)
        var probeSrc = (0..<64).map { idx -> UInt16 in
            let c5 = UInt16(idx & 31)
            let c6 = UInt16(idx & 63)
            return (c5 | (c6 << 5) | (c5 << 11)).littleEndian
        }
        var probeDst = [UInt8](repeating: 0, count: 64 * 4)
        probeSrc.withUnsafeMutableBytes { sRaw in
            probeDst.withUnsafeMutableBytes { dRaw in
                var sb = vImage_Buffer(data: sRaw.baseAddress!, height: 1, width: 64, rowBytes: 128)
                var db = vImage_Buffer(data: dRaw.baseAddress!, height: 1, width: 64, rowBytes: 256)
                _ = vImageConvert_RGB565toBGRA8888(255, &sb, &db, vImage_Flags(kvImageDoNotTile))
            }
        }
        for i in 0..<32 {
            lut5[Int(probeDst[i * 4])] = Pixel_8((i * 255) / 31)
        }
        for i in 0..<64 {
            lut6[Int(probeDst[i * 4 + 1])] = Pixel_8((i * 255) / 63)
        }
        return (lut5, lut6)
    }()

    /// SIMD-accelerated 2D tile/rect RGB565 -> opaque BGRA8888 conversion via Apple Accelerate (`vImage`).
    @discardableResult
    static func convertRGB565BufferToBGRA8888(
        srcBase: UnsafeRawPointer,
        srcRowBytes: Int,
        dstBase: UnsafeMutableRawPointer,
        dstRowBytes: Int,
        width: Int,
        height: Int
    ) -> Bool {
        guard width > 0, height > 0 else { return true }
        let tables = Self.vImageRGB565CorrectionTables
        var srcBuf = vImage_Buffer(
            data: UnsafeMutableRawPointer(mutating: srcBase),
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: srcRowBytes
        )
        var dstBuf = vImage_Buffer(
            data: dstBase,
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: dstRowBytes
        )
        let flags = vImage_Flags(kvImageDoNotTile)
        guard vImageConvert_RGB565toBGRA8888(255, &srcBuf, &dstBuf, flags) == kvImageNoError else {
            return false
        }
        // In memory, BGRA bytes map to vImageTableLookUp_ARGB8888 channels (alpha=B, red=G, green=R, blue=A).
        return tables.lut5.withUnsafeBufferPointer { p5 in
            tables.lut6.withUnsafeBufferPointer { p6 in
                vImageTableLookUp_ARGB8888(&dstBuf, &dstBuf, p5.baseAddress, p6.baseAddress, p5.baseAddress, nil, flags) == kvImageNoError
            }
        }
    }

    func expandPixels(_ data: Data) -> Data? {
        guard data.count % bytesPerPixel == 0 else { return nil }
        if self == .fullColor { return data }
        let pixelCount = data.count / 2
        if pixelCount == 0 { return Data() }
        let output = UnsafeMutablePointer<UInt32>.allocate(capacity: pixelCount)
        let ok = data.withUnsafeBytes { source -> Bool in
            guard let srcBase = source.baseAddress else { return false }
            return Self.convertRGB565BufferToBGRA8888(
                srcBase: srcBase,
                srcRowBytes: pixelCount * 2,
                dstBase: output,
                dstRowBytes: pixelCount * 4,
                width: pixelCount,
                height: 1
            )
        }
        guard ok else {
            output.deallocate()
            return nil
        }
        return Data(bytesNoCopy: output, count: pixelCount * 4,
                    deallocator: .custom { pointer, _ in pointer.deallocate() })
    }
}
