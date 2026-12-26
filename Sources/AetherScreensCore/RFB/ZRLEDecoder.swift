import Foundation
import Accelerate

/// Decodes negotiated full-color BGR or RGB565 tiles to opaque four-byte BGRA.
/// RFBClient confines dictionary access to its serial decode worker and replaces
/// the entire context on reconnect.
final class ZRLEDecoder {
    private let decompressor = ZlibDecompressor()
    private let colorDepth: RFBColorDepth
    private var paletteScratch = [UInt32](repeating: 0, count: 128)
    init(colorDepth: RFBColorDepth = .fullColor) { self.colorDepth = colorDepth }
    static let maximumPixelBytes = 256 * 1024 * 1024

    func reset() { decompressor.reset() }

    static func maximumTileBytes(width: Int, height: Int) -> Int? {
        guard width > 0, height > 0, width <= maximumPixelBytes / 4 / height else { return nil }
        let tiles = ((width + 63) / 64) * ((height + 63) / 64)
        // Plain RLE needs at most four bytes per pixel; each tile can also carry
        // a 127-entry three-byte palette and its subencoding byte.
        return width * height * 4 + tiles * 384
    }

    func decode(data: Data, width: Int, height: Int) -> Data? {
        guard let maximum = Self.maximumTileBytes(width: width, height: height),
              data.count <= maximum * 2 + 1024,
              let tiles = decompressor.decompress(data: data, maximumBytes: maximum) else { return nil }
        // Typed allocation guarantees pixel alignment, including tiny rectangles;
        // Data's inline byte storage is not a typed pixel allocation.
        // Every pixel is written before returning non-nil, so skip redundant zero-init.
        let output = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: width * height)
        let outBase = output.baseAddress!
        let isRGB565 = (colorDepth == .rgb565)
        let valid = tiles.withUnsafeBytes { source -> Bool in
            let decodeBody: (UnsafePointer<UInt32>?) -> Bool = { lutBase in
                var reader = TileReader(colorDepth: self.colorDepth, bytes: source.bindMemory(to: UInt8.self), lutBase: lutBase)
                do {
                    for y in stride(from: 0, to: height, by: 64) {
                        for x in stride(from: 0, to: width, by: 64) {
                            let tileWidth = min(64, width - x), tileHeight = min(64, height - y)
                            let count = tileWidth * tileHeight
                            let type = Int(try reader.byte())
                            var position = 0
                            var curRow = 0
                            var curCol = 0
                            func write(_ color: UInt32, length: Int) {
                                let pixel = color.littleEndian
                                var remaining = length
                                while remaining > 0 {
                                    let span = min(remaining, tileWidth - curCol)
                                    outBase.advanced(by: (y + curRow) * width + x + curCol)
                                        .update(repeating: pixel, count: span)
                                    position += span
                                    curCol += span
                                    if curCol == tileWidth {
                                        curCol = 0
                                        curRow += 1
                                    }
                                    remaining -= span
                                }
                            }
                            switch type {
                            case 0:
                                // Validate a complete compact-pixel tile once, then expand it
                                // without throwing byte reads or array bounds checks per pixel.
                                let compact = try reader.take(count * self.colorDepth.compactBytesPerPixel)
                                if isRGB565, let compactBase = compact.baseAddress {
                                    guard RFBColorDepth.convertRGB565BufferToBGRA8888(
                                        srcBase: compactBase,
                                        srcRowBytes: tileWidth * 2,
                                        dstBase: outBase.advanced(by: y * width + x),
                                        dstRowBytes: width * 4,
                                        width: tileWidth,
                                        height: tileHeight
                                    ) else {
                                        throw TileError.invalid
                                    }
                                } else {
                                    // RFB compact pixels are BGR. This byte-preserving
                                    // RGB->RGBA operation therefore produces BGRA directly.
                                    // Disable internal tiling for these already-small tiles.
                                    var sourceBuf = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: compact.baseAddress!),
                                        height: vImagePixelCount(tileHeight), width: vImagePixelCount(tileWidth),
                                        rowBytes: tileWidth * 3)
                                    var destinationBuf = vImage_Buffer(data: outBase.advanced(by: y * width + x),
                                        height: vImagePixelCount(tileHeight), width: vImagePixelCount(tileWidth),
                                        rowBytes: width * 4)
                                    guard vImageConvert_RGB888toRGBA8888(&sourceBuf, nil, 255, &destinationBuf,
                                        false, vImage_Flags(kvImageDoNotTile)) == kvImageNoError else {
                                        throw TileError.invalid
                                    }
                                }
                            case 1:
                                write(try reader.pixel(), length: count)
                            case 2...16:
                                try reader.readPalette(size: type, into: &self.paletteScratch)
                                let bits = type == 2 ? 1 : (type <= 4 ? 2 : 4)
                                let rowBytes = (tileWidth * bits + 7) / 8
                                let packedData = try reader.take(rowBytes * tileHeight)
                                guard let packedBase = packedData.baseAddress else { throw TileError.invalid }
                                let fieldsPerByte = 8 / bits
                                let fieldMask = (1 << bits) - 1
                                let validTile = self.paletteScratch.withUnsafeBufferPointer { palBuf -> Bool in
                                    guard let palBase = palBuf.baseAddress else { return false }
                                    for row in 0..<tileHeight {
                                        let dstRow = outBase.advanced(by: (y &+ row) &* width &+ x)
                                        let srcRow = packedBase.advanced(by: row &* rowBytes)
                                        var col = 0
                                        for packedIndex in 0..<rowBytes {
                                            let packed = Int(srcRow[packedIndex])
                                            var shift = 8 - bits
                                            var field = 0
                                            while field < fieldsPerByte && col < tileWidth {
                                                let index = (packed >> shift) & fieldMask
                                                if index >= type { return false }
                                                dstRow[col] = palBase[index].littleEndian
                                                col &+= 1
                                                field &+= 1
                                                shift &-= bits
                                            }
                                        }
                                    }
                                    return true
                                }
                                if !validTile { throw TileError.invalid }
                            case 128:
                                while position < count {
                                    let color = try reader.pixel()
                                    write(color, length: try reader.runLength(remaining: count - position))
                                }
                            case 130...255:
                                let paletteSize = type - 128
                                try reader.readPalette(size: paletteSize, into: &self.paletteScratch)
                                while position < count {
                                    let code = Int(try reader.byte()), index = code & 127
                                    guard index < paletteSize else { throw TileError.invalid }
                                    let length = code & 128 == 0 ? 1 : try reader.runLength(remaining: count - position)
                                    write(self.paletteScratch[index], length: length)
                                }
                            default: throw TileError.invalid
                            }
                        }
                    }
                    return reader.offset == reader.bytes.count
                } catch { return false }
            }
            if isRGB565 {
                return RFBColorDepth.rgb565LittleEndianLookup.withUnsafeBufferPointer { table in
                    decodeBody(table.baseAddress)
                }
            } else {
                return decodeBody(nil)
            }
        }
        guard valid else { output.deallocate(); return nil }
        return Data(bytesNoCopy: outBase, count: output.count * 4,
                    deallocator: .custom { pointer, _ in pointer.deallocate() })
    }

    private enum TileError: Error { case invalid }
    private struct TileReader {
        let colorDepth: RFBColorDepth
        let bytes: UnsafeBufferPointer<UInt8>
        let lutBase: UnsafePointer<UInt32>?
        var offset = 0
        mutating func take(_ count: Int) throws -> UnsafeBufferPointer<UInt8> {
            guard count >= 0, count <= bytes.count - offset else { throw TileError.invalid }
            let end = offset + count
            defer { offset = end }
            return UnsafeBufferPointer(rebasing: bytes[offset..<end])
        }
        mutating func byte() throws -> UInt8 {
            guard offset < bytes.count else { throw TileError.invalid }
            defer { offset += 1 }
            return bytes[offset]
        }
        mutating func pixel() throws -> UInt32 {
            if colorDepth == .rgb565, let lutBase {
                let low = Int(try byte()), high = Int(try byte())
                return UInt32(littleEndian: lutBase[low | (high &<< 8)])
            }
            let blue = UInt32(try byte()), green = UInt32(try byte()), red = UInt32(try byte())
            return blue | green << 8 | red << 16 | 0xff000000
        }
        mutating func readPalette(size: Int, into scratch: inout [UInt32]) throws {
            for index in 0..<size {
                scratch[index] = try pixel()
            }
        }
        mutating func runLength(remaining: Int) throws -> Int {
            var length = 1
            while true {
                let part = Int(try byte())
                guard part <= remaining - length else { throw TileError.invalid }
                length += part
                if part != 255 { return length }
            }
        }
    }
}
