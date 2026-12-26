import Foundation

enum TightGradient {
    static func decode(_ residuals: Data, width: Int, height: Int,
                       colorDepth: RFBColorDepth) -> Data? {
        // RFB rectangle dimensions are UInt16. Bound row scratch space as well
        // as the final image, even when this helper is called outside the reader.
        guard width <= Int(UInt16.max), height <= Int(UInt16.max),
              let outputBytes = TightPixels.outputByteCount(width: width, height: height),
              residuals.count == outputBytes / 4 * colorDepth.compactBytesPerPixel else { return nil }
        let pixelCount = outputBytes / 4
        let output = UnsafeMutablePointer<UInt32>.allocate(capacity: pixelCount)
        let scratchCount = width * 3
        let prevBuf = UnsafeMutablePointer<Int>.allocate(capacity: scratchCount)
        let currBuf = UnsafeMutablePointer<Int>.allocate(capacity: scratchCount)
        prevBuf.initialize(repeating: 0, count: scratchCount)
        currBuf.initialize(repeating: 0, count: scratchCount)
        defer {
            prevBuf.deallocate()
            currBuf.deallocate()
        }

        residuals.withUnsafeBytes { source in
            guard let srcBase = source.bindMemory(to: UInt8.self).baseAddress else { return }
            var prevRow = prevBuf
            var currRow = currBuf
            if colorDepth == .fullColor {
                var wire = 0
                for y in 0..<height {
                    let dstRow = output.advanced(by: y &* width)
                    var leftR = 0, leftG = 0, leftB = 0
                    var aboveLeftR = 0, aboveLeftG = 0, aboveLeftB = 0
                    for x in 0..<width {
                        let cx = x &* 3
                        let aboveR = prevRow[cx]
                        let aboveG = prevRow[cx &+ 1]
                        let aboveB = prevRow[cx &+ 2]
                        let predR = min(max(leftR &+ aboveR &- aboveLeftR, 0), 255)
                        let predG = min(max(leftG &+ aboveG &- aboveLeftG, 0), 255)
                        let predB = min(max(leftB &+ aboveB &- aboveLeftB, 0), 255)
                        let valR = (predR &+ Int(srcBase[wire])) & 255
                        let valG = (predG &+ Int(srcBase[wire &+ 1])) & 255
                        let valB = (predB &+ Int(srcBase[wire &+ 2])) & 255
                        wire &+= 3
                        currRow[cx] = valR
                        currRow[cx &+ 1] = valG
                        currRow[cx &+ 2] = valB
                        leftR = valR; leftG = valG; leftB = valB
                        aboveLeftR = aboveR; aboveLeftG = aboveG; aboveLeftB = aboveB
                        dstRow[x] = (UInt32(valB) | (UInt32(valG) &<< 8) | (UInt32(valR) &<< 16) | 0xff00_0000).littleEndian
                    }
                    swap(&prevRow, &currRow)
                }
            } else {
                RFBColorDepth.rgb565LittleEndianLookup.withUnsafeBufferPointer { table in
                    guard let lutBase = table.baseAddress else { return }
                    var wire = 0
                    for y in 0..<height {
                        let dstRow = output.advanced(by: y &* width)
                        var leftR = 0, leftG = 0, leftB = 0
                        var aboveLeftR = 0, aboveLeftG = 0, aboveLeftB = 0
                        for x in 0..<width {
                            let cx = x &* 3
                            let packed = Int(srcBase[wire]) | (Int(srcBase[wire &+ 1]) &<< 8)
                            wire &+= 2
                            let aboveR = prevRow[cx]
                            let aboveG = prevRow[cx &+ 1]
                            let aboveB = prevRow[cx &+ 2]
                            let predR = min(max(leftR &+ aboveR &- aboveLeftR, 0), 31)
                            let predG = min(max(leftG &+ aboveG &- aboveLeftG, 0), 63)
                            let predB = min(max(leftB &+ aboveB &- aboveLeftB, 0), 31)
                            let valR = (predR &+ ((packed &>> 11) & 31)) & 31
                            let valG = (predG &+ ((packed &>> 5) & 63)) & 63
                            let valB = (predB &+ (packed & 31)) & 31
                            currRow[cx] = valR
                            currRow[cx &+ 1] = valG
                            currRow[cx &+ 2] = valB
                            leftR = valR; leftG = valG; leftB = valB
                            aboveLeftR = aboveR; aboveLeftG = aboveG; aboveLeftB = aboveB
                            dstRow[x] = lutBase[(valR &<< 11) | (valG &<< 5) | valB]
                        }
                        swap(&prevRow, &currRow)
                    }
                }
            }
        }
        return Data(bytesNoCopy: output, count: outputBytes,
                    deallocator: .custom { pointer, _ in pointer.deallocate() })
    }
}
