import XCTest
import SwiftUI
import Metal
#if os(macOS)
import AppKit
#endif
@testable import AetherScreensCore

final class V330SmoothnessAndUIPolishTests: XCTestCase {

    // MARK: - Pointer Deduplication & 120Hz Hover Coalescing

    #if os(macOS)
    @MainActor
    func testPointerDeduplicationAnd120HzHoverCoalescingWithImmediateClicks() throws {
        let view = MacNativeInputView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        view.remoteSize = CGSize(width: 400, height: 300)
        view.hoverCoalesceInterval = 0.02

        var events: [(RFBConstants.ButtonMask, UInt16, UInt16)] = []
        view.onPointerEvent = { mask, x, y in
            events.append((mask, x, y))
        }

        func makeMouseEvent(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: type,
                location: NSPoint(x: x, y: y),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0
            ))
        }

        // First hover delivers immediately
        view.mouseMoved(with: try makeMouseEvent(.mouseMoved, x: 100, y: 150))
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].1, 100)

        // Sub-pixel duplicate at same integer coordinate produces zero extra packets
        view.mouseMoved(with: try makeMouseEvent(.mouseMoved, x: 100.4, y: 150.2))
        XCTAssertEqual(events.count, 1)

        // Rapid burst of hovers coalesces into a single trailing flush with the final position
        view.mouseMoved(with: try makeMouseEvent(.mouseMoved, x: 110, y: 150))
        view.mouseMoved(with: try makeMouseEvent(.mouseMoved, x: 120, y: 150))
        view.mouseMoved(with: try makeMouseEvent(.mouseMoved, x: 145, y: 150))
        XCTAssertEqual(events.count, 1, "Intermediate burst hover events must coalesce")

        let flushed = expectation(description: "Trailing hover position flushed")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            flushed.fulfill()
        }
        wait(for: [flushed], timeout: 1.0)
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events[1].1, 145, "Final resting coordinate must always be delivered")

        // Button press/release always dispatches synchronously with 0ms latency
        view.mouseMoved(with: try makeMouseEvent(.mouseMoved, x: 160, y: 150))
        view.mouseMoved(with: try makeMouseEvent(.mouseMoved, x: 170, y: 150))
        view.mouseDown(with: try makeMouseEvent(.leftMouseDown, x: 180, y: 150))
        view.mouseUp(with: try makeMouseEvent(.leftMouseUp, x: 180, y: 150))
        XCTAssertEqual(events.last?.0, [])
        XCTAssertEqual(events.last?.1, 180)
        XCTAssertTrue(events.contains { $0.0 == [.left] && $0.1 == 180 })
    }
    #endif

    // MARK: - Batched Multi-Rect Metal GPU Upload

    func testBatchedMultiRectUploadPacksIntoSingleBufferLeaseAndPreservesPixels() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Requires a Metal device") }
        let renderer = try XCTUnwrap(MetalScreenRenderer(device: device))
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let fb = Framebuffer(width: 256, height: 256)

        // Initial full upload
        let initCmd = try XCTUnwrap(queue.makeCommandBuffer())
        XCTAssertEqual(renderer.encodeFramebufferUpload(framebuffer: fb, commandBuffer: initCmd), 256 * 256 * 4)
        initCmd.commit()
        initCmd.waitUntilCompleted()

        // Create 4 disjoint dirty rects
        fb.updateRect(x: 10, y: 10, width: 2, height: 2, rawData: Data(repeating: 0xAA, count: 16))
        fb.updateRect(x: 100, y: 20, width: 2, height: 2, rawData: Data(repeating: 0xBB, count: 16))
        fb.updateRect(x: 20, y: 120, width: 2, height: 2, rawData: Data(repeating: 0xCC, count: 16))
        fb.updateRect(x: 200, y: 200, width: 2, height: 2, rawData: Data(repeating: 0xDD, count: 16))

        let batchCmd = try XCTUnwrap(queue.makeCommandBuffer())
        XCTAssertEqual(renderer.encodeFramebufferUpload(framebuffer: fb, commandBuffer: batchCmd), 4 * 16)
        batchCmd.commit()
        batchCmd.waitUntilCompleted()
        XCTAssertNil(batchCmd.error)

        // Verify each disjoint rect landed at exact destination coordinates
        func readPixel(_ x: Int, _ y: Int) throws -> [UInt8] {
            let cmd = try XCTUnwrap(queue.makeCommandBuffer())
            let buf = try XCTUnwrap(device.makeBuffer(length: 256, options: .storageModeShared))
            let enc = try XCTUnwrap(cmd.makeBlitCommandEncoder())
            enc.copy(from: try XCTUnwrap(renderer.texture), sourceSlice: 0, sourceLevel: 0,
                     sourceOrigin: MTLOrigin(x: x, y: y, z: 0), sourceSize: MTLSize(width: 1, height: 1, depth: 1),
                     to: buf, destinationOffset: 0, destinationBytesPerRow: 256, destinationBytesPerImage: 0)
            enc.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
            return Array(UnsafeBufferPointer(start: buf.contents().assumingMemoryBound(to: UInt8.self), count: 4))
        }

        XCTAssertEqual(try readPixel(10, 10), [0xAA, 0xAA, 0xAA, 0xAA])
        XCTAssertEqual(try readPixel(100, 20), [0xBB, 0xBB, 0xBB, 0xBB])
        XCTAssertEqual(try readPixel(20, 120), [0xCC, 0xCC, 0xCC, 0xCC])
        XCTAssertEqual(try readPixel(200, 200), [0xDD, 0xDD, 0xDD, 0xDD])
        XCTAssertEqual(try readPixel(50, 50), [0, 0, 0, 0])
    }

    // MARK: - Top Bar Auto-Hide Snappier Tuning

    func testTopBarAutoHideSnappierRevealParameters() {
        XCTAssertEqual(SessionTopBarAutoHide.revealZone, 10)
        XCTAssertEqual(SessionTopBarAutoHide.revealDelay, 0.18, accuracy: 0.001)

        var state = SessionTopBarAutoHide()
        state.setPinned(false)
        state.timerFired(.hide, generation: state.timerGeneration)
        XCTAssertFalse(state.isRevealed)

        state.pointerMoved(toY: 9)
        XCTAssertEqual(state.pendingTimer, .reveal)
        state.timerFired(.reveal, generation: state.timerGeneration)
        XCTAssertTrue(state.isRevealed)
    }

    // MARK: - Offscreen Visual Audit Snapshots

    #if os(macOS)
    @MainActor
    func testV330PolishedComponentsRenderAndExportSnapshots() throws {
        let exportDir = ProcessInfo.processInfo.environment["AETHERSCREENS_SNAPSHOT_DIR"]
        let controller = AetherThemeController(defaults: UserDefaults(suiteName: "V330Snap.\(UUID().uuidString)")!)
        controller.selectedStudy = .pureMonochrome
        controller.spectrumPosition = 0.25

        let metrics = PerformanceMetrics()
        metrics.recordLatency(ms: 8.0)

        let snippetStore = QuickSnippetStore(defaults: UserDefaults(suiteName: "V330Snip.\(UUID().uuidString)")!)
        let configBinding = Binding.constant(KeyboardToolbarConfiguration())
        let demoDevice = RemoteDevice(name: "Studio Mac", host: "192.0.2.10", port: 5900, deviceType: .mac)

        let views: [(String, AnyView, CGSize)] = [
            ("v330_performance_hud_embedded.png",
             AnyView(
                 HStack(spacing: 10) {
                     Image(systemName: "xmark")
                         .font(.system(size: 11.5, weight: .bold))
                         .foregroundStyle(.white.opacity(0.92))
                         .frame(width: 28, height: 28)
                         .background(Color.white.opacity(0.10), in: Circle())
                     HStack(spacing: 6) {
                         Circle().fill(Color(red: 0.19, green: 0.82, blue: 0.35)).frame(width: 7, height: 7)
                         Text("Studio Mac").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                     }
                     Rectangle().fill(Color.white.opacity(0.14)).frame(width: 0.75, height: 14)
                     PerformanceHUDView(metrics: metrics, isTailscale: false, embeddedInDarkBar: true)
                 }
                 .padding(.horizontal, 12)
                 .padding(.vertical, 7)
                 .background(Color(red: 0.09, green: 0.10, blue: 0.12), in: Capsule())
                 .padding(16)
                 .background(Color.black)
                 .environment(\.aetherTheme, controller.snapshot)
                 .environment(\.colorScheme, .dark)
             ),
             CGSize(width: 340, height: 80)),
            ("v330_diagnostic_log_view.png",
             AnyView(DiagnosticLogView()
                 .environment(\.aetherTheme, controller.snapshot)
                 .environment(\.colorScheme, .dark)),
             CGSize(width: 660, height: 460)),
            ("v330_quick_snippets_sheet.png",
             AnyView(QuickSnippetsSheet(store: snippetStore)
                 .environment(\.aetherTheme, controller.snapshot)
                 .environment(\.colorScheme, .dark)),
             CGSize(width: 520, height: 500)),
            ("v330_keyboard_toolbar_settings.png",
             AnyView(KeyboardToolbarSettingsView(configuration: configBinding)
                 .environment(\.aetherTheme, controller.snapshot)
                 .environment(\.colorScheme, .dark)),
             CGSize(width: 500, height: 560)),
            ("v330_device_card_tile.png",
             AnyView(DeviceCardView(device: demoDevice, latencyMs: 8, isActiveSession: true, isSelected: false, onConnect: {})
                 .padding(24)
                 .background(controller.snapshot.tokens(for: .dark).stageColor)
                 .environment(\.aetherTheme, controller.snapshot)
                 .environment(\.colorScheme, .dark)),
             CGSize(width: 240, height: 210))
        ]

        for (filename, content, size) in views {
            let hosting = NSHostingView(rootView: content.frame(width: size.width, height: size.height))
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.appearance = NSAppearance(named: .darkAqua)
            hosting.layoutSubtreeIfNeeded()
            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                XCTFail("Failed to allocate bitmap for \(filename)")
                continue
            }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(png.count, 500)
            if let exportDir {
                let url = URL(fileURLWithPath: exportDir).appendingPathComponent(filename)
                try png.write(to: url)
            }
        }
    }
    #endif
}
