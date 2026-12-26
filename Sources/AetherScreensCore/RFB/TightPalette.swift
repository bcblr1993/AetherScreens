import Foundation

enum TightPalette {
    static func decode(indices: Data, palette: Data, colorDepth: RFBColorDepth,
                       width: Int, height: Int) -> Data? {
        let pixelBytes = colorDepth.compactBytesPerPixel
        guard let outputBytes = TightPixels.outputByteCount(width: width, height: height),
              palette.count % pixelBytes == 0 else { return nil }
        let colors = palette.count / pixelBytes
        guard (2...256).contains(colors),
              let expanded = TightPixels.expand(palette, colorDepth: colorDepth) else { return nil }
        let rowBytes = colors == 2 ? (width + 7) / 8 : width
        guard indices.count == rowBytes * height else { return nil }
        let pixelCount = outputBytes / 4
        let output = UnsafeMutablePointer<UInt32>.allocate(capacity: pixelCount)
        let valid = indices.withUnsafeBytes { source in
            expanded.withUnsafeBytes { table -> Bool in
                guard let srcBase = source.bindMemory(to: UInt8.self).baseAddress,
                      let entriesBase = table.bindMemory(to: UInt32.self).baseAddress else { return false }
                if colors == 2 {
                    let c0 = entriesBase[0]
                    let c1 = entriesBase[1]
                    for y in 0..<height {
                        let srcRow = srcBase.advanced(by: y &* rowBytes)
                        let dstRow = output.advanced(by: y &* width)
                        var x = 0
                        for byteIdx in 0..<rowBytes {
                            let packed = srcRow[byteIdx]
                            var bit = 7
                            while bit >= 0 && x < width {
                                dstRow[x] = ((packed &>> bit) & 1) == 0 ? c0 : c1
                                x &+= 1
                                bit &-= 1
                            }
                        }
                    }
                    return true
                } else {
                    for y in 0..<height {
                        let srcRow = srcBase.advanced(by: y &* rowBytes)
                        let dstRow = output.advanced(by: y &* width)
                        for x in 0..<width {
                            let index = Int(srcRow[x])
                            if index >= colors { return false }
                            dstRow[x] = entriesBase[index]
                        }
                    }
                    return true
                }
            }
        }
        guard valid else { output.deallocate(); return nil }
        return Data(bytesNoCopy: output, count: outputBytes,
                    deallocator: .custom { pointer, _ in pointer.deallocate() })
    }
}
