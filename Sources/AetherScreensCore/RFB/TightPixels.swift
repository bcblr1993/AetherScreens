import Foundation
import Accelerate

/// Tight TPIXEL is RGB for our 24-bit true-color format, unlike ZRLE's BGR.
enum TightPixels {
    static let maximumOutputBytes = 256 * 1024 * 1024

    static func outputByteCount(width: Int, height: Int) -> Int? {
        guard width > 0, height > 0,
              width <= maximumOutputBytes / 4,
              height <= maximumOutputBytes / 4 / width else { return nil }
        return width * height * 4
    }

    static func expand(_ data: Data, colorDepth: RFBColorDepth) -> Data? {
        if colorDepth == .rgb565 {
            guard data.count <= maximumOutputBytes / 2 else { return nil }
            return colorDepth.expandPixels(data)
        }
        guard data.count % 3 == 0, data.count / 3 <= maximumOutputBytes / 4 else { return nil }
        let pixelCount = data.count / 3
        if pixelCount == 0 { return Data() }
        let output = UnsafeMutablePointer<UInt32>.allocate(capacity: pixelCount)
        let ok = data.withUnsafeBytes { source -> Bool in
            guard let srcBase = source.baseAddress else { return false }
            var srcBuf = vImage_Buffer(
                data: UnsafeMutableRawPointer(mutating: srcBase),
                height: 1,
                width: vImagePixelCount(pixelCount),
                rowBytes: pixelCount * 3
            )
            var dstBuf = vImage_Buffer(
                data: output,
                height: 1,
                width: vImagePixelCount(pixelCount),
                rowBytes: pixelCount * 4
            )
            return vImageConvert_RGB888toBGRA8888(&srcBuf, nil, 255, &dstBuf, false, vImage_Flags(kvImageDoNotTile)) == kvImageNoError
        }
        guard ok else {
            output.deallocate()
            return nil
        }
        return Data(bytesNoCopy: output, count: pixelCount * 4,
                    deallocator: .custom { pointer, _ in pointer.deallocate() })
    }

    static func fill(_ pixel: Data, width: Int, height: Int,
                     colorDepth: RFBColorDepth) -> Data? {
        guard pixel.count == colorDepth.compactBytesPerPixel,
              let byteCount = outputByteCount(width: width, height: height),
              let color = expand(pixel, colorDepth: colorDepth) else { return nil }
        var output = Data(count: byteCount)
        color.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { destination in
                guard source.count >= 4, let dstBase = destination.baseAddress else { return }
                let packed = source.loadUnaligned(as: UInt32.self)
                let count = byteCount / 4
                let dstU32 = dstBase.assumingMemoryBound(to: UInt32.self)
                dstU32.update(repeating: packed, count: count)
            }
        }
        return output
    }
}
