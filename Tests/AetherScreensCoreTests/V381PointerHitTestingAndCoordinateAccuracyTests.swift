import XCTest
import CoreGraphics
#if os(macOS)
import AppKit
#endif
@testable import AetherScreensCore
import RDPKit

final class V381PointerHitTestingAndCoordinateAccuracyTests: XCTestCase {

    #if os(macOS)
    @MainActor
    func testSidebarScrollInsetNormalizerRemovesRogueAppKitTopInsetAndResetsRestingNegativeOrigin() {
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 216, height: 740))
        let docView = NSView(frame: NSRect(x: 0, y: 0, width: 216, height: 500))
        let normalizer = SidebarScrollInsetNormalizerView(frame: .zero)
        docView.addSubview(normalizer)
        scrollView.documentView = docView

        // Simulate AppKit NSSplitViewController injecting a 38pt hidden-titlebar inset
        scrollView.automaticallyAdjustsContentInsets = true
        scrollView.contentInsets = NSEdgeInsets(top: 38, left: 0, bottom: 0, right: 0)
        scrollView.contentView.automaticallyAdjustsContentInsets = true
        scrollView.contentView.contentInsets = NSEdgeInsets(top: 38, left: 0, bottom: 0, right: 0)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: -38))

        let changed = SidebarScrollInsetNormalizerView.normalizeEnclosingScrollView(from: normalizer)
        XCTAssertTrue(changed)
        XCTAssertFalse(scrollView.automaticallyAdjustsContentInsets)
        XCTAssertEqual(scrollView.contentInsets.top, 0, accuracy: 0.001)
        XCTAssertFalse(scrollView.contentView.automaticallyAdjustsContentInsets)
        XCTAssertEqual(scrollView.contentView.contentInsets.top, 0, accuracy: 0.001)
        XCTAssertEqual(scrollView.contentView.bounds.origin.y, 0, accuracy: 0.001)
    }

    @MainActor
    func testHUDHitShieldOccludesUnderlyingMacNativeInputViewHover() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1080, height: 720),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 1080, height: 720))
        let inputView = MacNativeInputView(frame: NSRect(x: 0, y: 0, width: 1080, height: 720))
        // AppKit origin is bottom-left: floating top bar near top of window (y = 660..708)
        let hudShield = AetherHUDHitShieldView(frame: NSRect(x: 80, y: 660, width: 920, height: 48))

        container.addSubview(inputView)
        container.addSubview(hudShield)
        window.contentView = container

        // Point inside floating HUD bar must be detected as occluded so hover/scroll never leaks to remote desktop
        XCTAssertTrue(inputView.isOccludedByOverlay(at: NSPoint(x: 540, y: 684)))
        // Point on exposed remote desktop canvas must NOT be occluded
        XCTAssertFalse(inputView.isOccludedByOverlay(at: NSPoint(x: 540, y: 360)))
    }

    @MainActor
    func testMacMenuIconProducesFullHitTargetBoxSizeAndCachesTemplateImage() {
        let icon34 = AetherMacMenuIcon.image(symbol: "arrow.up.arrow.down", width: 34, height: 34)
        XCTAssertEqual(icon34.size.width, 34, accuracy: 0.001)
        XCTAssertEqual(icon34.size.height, 34, accuracy: 0.001)
        XCTAssertTrue(icon34.isTemplate)

        let cached = AetherMacMenuIcon.image(symbol: "arrow.up.arrow.down", width: 34, height: 34)
        XCTAssertTrue(icon34 === cached)

        let cardMenuIcon = AetherMacMenuIcon.image(symbol: "ellipsis", width: 26, height: 22, pointSize: 11)
        XCTAssertEqual(cardMenuIcon.size.width, 26, accuracy: 0.001)
        XCTAssertEqual(cardMenuIcon.size.height, 22, accuracy: 0.001)
    }

    @MainActor
    func testHiDPIRemoteCursorScalesSizeAndHotSpotProportionally() {
        // 1x cursor on 1:1 canvas keeps exact 1.0 scale
        let scale1x = MacNativeInputView.cursorPointScale(
            cursorSize: CGSize(width: 24, height: 24),
            canvasBounds: CGSize(width: 1080, height: 720),
            remoteSize: CGSize(width: 1080, height: 720),
            backingScaleFactor: 2.0
        )
        XCTAssertEqual(scale1x, 1.0, accuracy: 0.001)

        // 64x64 Retina 2x cursor on 3840x2160 remote Mac fitted into 1080x608 local canvas scales to 0.5 (32x32 pt)
        let scaleRetina = MacNativeInputView.cursorPointScale(
            cursorSize: CGSize(width: 64, height: 64),
            canvasBounds: CGSize(width: 1080, height: 608),
            remoteSize: CGSize(width: 3840, height: 2160),
            backingScaleFactor: 2.0
        )
        XCTAssertEqual(scaleRetina, 0.5, accuracy: 0.001)

        let inputView = MacNativeInputView(frame: NSRect(x: 0, y: 0, width: 1080, height: 608))
        inputView.remoteSize = CGSize(width: 3840, height: 2160)
        let pixels = Data(repeating: 0xFF, count: 64 * 64 * 4)
        let shape = RFBRemoteCursor(width: 64, height: 64, hotspotX: 16, hotspotY: 24, pixels: pixels)
        inputView.setRemoteCursor(shape)

        let cursorImageSize = inputView.remoteCursor.image.size
        let hotSpot = inputView.remoteCursor.hotSpot
        // Ratio of hotspot to cursor image dimensions must remain invariant (16/64 = 0.25, 24/64 = 0.375)
        XCTAssertEqual(hotSpot.x / cursorImageSize.width, 16.0 / 64.0, accuracy: 0.001)
        XCTAssertEqual(hotSpot.y / cursorImageSize.height, 24.0 / 64.0, accuracy: 0.001)
    }

    @MainActor
    func testMacNativeInputTranslatePointExactPixelCorrespondence() {
        let inputView = MacNativeInputView(frame: NSRect(x: 0, y: 0, width: 1080, height: 720))
        inputView.remoteSize = CGSize(width: 1080, height: 720)

        // AppKit top-left is (0, bounds.height) -> remote (0, 0)
        let topLeft = inputView.translatePoint(NSPoint(x: 0, y: 720))
        XCTAssertEqual(topLeft.0, 0)
        XCTAssertEqual(topLeft.1, 0)

        // Center (540, 360) -> remote (540, 360)
        let center = inputView.translatePoint(NSPoint(x: 540, y: 360))
        XCTAssertEqual(center.0, 540)
        XCTAssertEqual(center.1, 360)

        // AppKit bottom-right (1079.9, 0.1) -> remote (1079, 719)
        let bottomRight = inputView.translatePoint(NSPoint(x: 1079.9, y: 0.1))
        XCTAssertEqual(bottomRight.0, 1079)
        XCTAssertEqual(bottomRight.1, 719)
    }
    #endif

    func testRDPCursorDecodesBottomUpDIBWithExactClampedHotSpot() {
        // Per MS-RDPBCGR 2.2.9.1.1.4.4 / 2.2.9.1.1.4.5, TS_COLORPOINTERATTRIBUTE bitmaps are bottom-up DIBs.
        // 32-bpp 1x2 DIB cursor: wire row 0 is bottom (y=1), wire row 1 is top (y=0)
        let colorXor = Data([
            0x00, 0x00, 0x00, 0x00, // wire row 0 (bottom pixel y=1): transparent
            0xFF, 0xFF, 0xFF, 0xFF  // wire row 1 (top pixel y=0): opaque white
        ])
        let colorAnd = Data([0x00, 0x00, 0x00, 0x00])
        let colorImage = RDPRemotePointerImage(
            cacheIndex: 1,
            hotSpot: RDPRemotePoint(x: 99, y: 99),
            width: 1,
            height: 2,
            xorBitsPerPixel: 32,
            xorMaskData: colorXor,
            andMaskData: colorAnd
        )
        guard let colorCursor = RDPClient.decodeRemotePointerImage(colorImage) else {
            return XCTFail("Expected decoded 32-bpp cursor")
        }
        XCTAssertEqual(colorCursor.hotspotX, 0)
        XCTAssertEqual(colorCursor.hotspotY, 1)
        XCTAssertEqual(colorCursor.pixels[3], 255, "32-bpp bottom-up DIB wire row 1 must map to top pixel y=0")
        XCTAssertEqual(colorCursor.pixels[7], 0, "32-bpp bottom-up DIB wire row 0 must map to bottom pixel y=1")
    }
}
