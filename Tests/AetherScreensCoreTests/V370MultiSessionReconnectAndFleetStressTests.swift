import XCTest
import SwiftUI
import Metal
#if os(macOS)
import AppKit
#endif
@testable import AetherScreensCore

final class V370MultiSessionReconnectAndFleetStressTests: XCTestCase {

    // MARK: - 1. Zero-Idle Background Session Timer Management

    @MainActor
    func testBackgroundObserveAndLockedSessionsPauseClipboardPollingTimers() {
        let registry = SessionRegistry()
        // Closed localhost port 9 or dummy IP; we only exercise lifecycle state & timer management before socket completion
        let d1 = RemoteDevice(name: "Session 1", host: "127.0.0.1", port: 65530)
        let d2 = RemoteDevice(name: "Session 2", host: "127.0.0.1", port: 65531)
        let d3 = RemoteDevice(name: "Session 3", host: "127.0.0.1", port: 65532)

        let s1 = SessionViewModel(device: d1, password: nil, isTemporary: true)
        let s2 = SessionViewModel(device: d2, password: nil, isTemporary: true)
        let s3 = SessionViewModel(device: d3, password: nil, isTemporary: true)
        defer {
            s1.endSession()
            s2.endSession()
            s3.endSession()
        }

        let id1 = registry.register(s1)
        let id2 = registry.register(s2)
        let id3 = registry.register(s3)

        s1.isAutoClipboardSyncEnabled = true
        s2.isAutoClipboardSyncEnabled = true
        s3.isAutoClipboardSyncEnabled = true

        s1.startSession()
        s2.startSession()
        s3.startSession()

        // Activate Session 1: only Session 1 may hold a 500ms polling timer
        _ = registry.activate(id1)
        XCTAssertTrue(s1.isClipboardPollingActiveForTesting)
        XCTAssertFalse(s2.isClipboardPollingActiveForTesting, "Background Session 2 must have zero polling timers")
        XCTAssertFalse(s3.isClipboardPollingActiveForTesting, "Background Session 3 must have zero polling timers")

        // Switch foreground to Session 2
        _ = registry.activate(id2)
        XCTAssertFalse(s1.isClipboardPollingActiveForTesting)
        XCTAssertTrue(s2.isClipboardPollingActiveForTesting)
        XCTAssertFalse(s3.isClipboardPollingActiveForTesting)

        // Observe Only pauses polling on foreground session
        s2.isObserveOnly = true
        XCTAssertFalse(s2.isClipboardPollingActiveForTesting)
        s2.isObserveOnly = false
        XCTAssertTrue(s2.isClipboardPollingActiveForTesting)

        // App Lock pauses polling on foreground session
        s2.setSuspendedByAppLock(true)
        XCTAssertFalse(s2.isClipboardPollingActiveForTesting)
        s2.setSuspendedByAppLock(false)
        XCTAssertTrue(s2.isClipboardPollingActiveForTesting)

        // Return to library pauses all sessions
        registry.returnToLibrary()
        XCTAssertFalse(s1.isClipboardPollingActiveForTesting)
        XCTAssertFalse(s2.isClipboardPollingActiveForTesting)
        XCTAssertFalse(s3.isClipboardPollingActiveForTesting)
        _ = id3
    }

    // MARK: - 2. Multi-Session 4K Memory Reclamation & Window Subtitle Metadata

    @MainActor
    func testMultiSession4KMemoryReclamationAndTailscaleWindowSubtitle() throws {
        let tsDevice = RemoteDevice(
            name: "Tailnet 4K Mac",
            host: "100.64.99.99",
            port: 5900,
            deviceType: .mac,
            remoteProtocol: .rfb,
            isTailscaleNode: true
        )
        let rdpDevice = RemoteDevice(
            name: "Tailnet Win11",
            host: "100.64.99.100",
            port: 3389,
            deviceType: .windows,
            remoteProtocol: .rdp,
            username: "qa",
            isTailscaleNode: true,
            desktopWidth: 3840,
            desktopHeight: 2160
        )

        let sMac = SessionViewModel(device: tsDevice, password: "p", isTemporary: true)
        let sWin = SessionViewModel(device: rdpDevice, password: "p", isTemporary: true)

        sMac.framebuffer.resize(newWidth: 3840, newHeight: 2160)
        XCTAssertEqual(sMac.framebuffer.allocatedByteCount, 3840 * 2160 * 4)
        XCTAssertEqual(sWin.framebuffer.allocatedByteCount, 3840 * 2160 * 4)

        if let mtlDevice = MTLCreateSystemDefaultDevice(),
           let queue = mtlDevice.makeCommandQueue() {
            for session in [sMac, sWin] {
                if let renderer = session.metalRenderer, let cmd = queue.makeCommandBuffer() {
                    renderer.setUploadBufferCachingEnabled(true)
                    _ = renderer.encodeFramebufferUpload(framebuffer: session.framebuffer, commandBuffer: cmd)
                    cmd.commit()
                    cmd.waitUntilCompleted()
                    XCTAssertTrue(renderer.hasUploadedTexture)
                }
            }
        }

        #if os(macOS)
        let subtitle = SessionWindowManager.windowSubtitle(for: sWin)
        XCTAssertEqual(subtitle, "RDP · Tailscale · 3840×2160")
        #endif

        // Reclaim all multi-session 4K CPU & GPU resources on session end
        sMac.endSession()
        sWin.endSession()

        XCTAssertEqual(sMac.framebuffer.allocatedByteCount, 4, "Disconnected 4K RFB framebuffer must shrink to 4 bytes")
        XCTAssertEqual(sWin.framebuffer.allocatedByteCount, 4, "Disconnected 4K RDP framebuffer must shrink to 4 bytes")
        XCTAssertEqual(sMac.metalRenderer?.cachedUploadBufferBytes ?? 0, 0)
        XCTAssertEqual(sWin.metalRenderer?.cachedUploadBufferBytes ?? 0, 0)
        XCTAssertFalse(sMac.metalRenderer?.hasUploadedTexture ?? false)
        XCTAssertFalse(sWin.metalRenderer?.hasUploadedTexture ?? false)
    }

    // MARK: - 3. Offscreen Visual Self-Audit Snapshot (Seamless Reconnect Pill)

    #if os(macOS)
    @MainActor
    func testV370SeamlessReconnectPillRendersCleanSnapshot() throws {
        let exportDir = ProcessInfo.processInfo.environment["AETHERSCREENS_SNAPSHOT_DIR"]
        let defaults = UserDefaults(suiteName: "V370Snap.\(UUID().uuidString)")!
        let controller = AetherThemeController(defaults: defaults)
        controller.selectedStudy = .pureMonochrome
        controller.spectrumPosition = 0.25

        let pillPreview = ZStack {
            LinearGradient(
                colors: [Color(red: 0.11, green: 0.13, blue: 0.17), Color(red: 0.06, green: 0.07, blue: 0.09)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            SeamlessReconnectPillView(
                statusKey: "Connection lost. Retrying automatically…",
                onReconnect: {}
            )
        }
        .environment(\.aetherTheme, controller.snapshot)
        .environment(\.colorScheme, .dark)

        let size = CGSize(width: 480, height: 96)
        let hosting = NSHostingView(rootView: pillPreview.frame(width: size.width, height: size.height))
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.appearance = NSAppearance(named: .darkAqua)
        hosting.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(png.count, 500)
        if let exportDir {
            let url = URL(fileURLWithPath: exportDir).appendingPathComponent("v370_seamless_reconnect_pill.png")
            try png.write(to: url)
        }
    }
    #endif

    // MARK: - 4. Opt-In Simultaneous Multi-Machine Fleet Concurrency & Reclamation Stress QA

    @MainActor
    func testOptInSimultaneousMultiMachineFleetStressAndMemoryReclamation() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["AETHERSCREENS_V370_FLEET_STRESS_LIVE"] == "1" else {
            throw XCTSkip("Set AETHERSCREENS_V370_FLEET_STRESS_LIVE=1 to run simultaneous multi-machine fleet stress QA")
        }

        let lanMacHost = try XCTUnwrap(env["AETHERSCREENS_LIVE_HOST"])
        let lanMacUser = try XCTUnwrap(env["AETHERSCREENS_LIVE_USERNAME"])
        let lanMacPass = try XCTUnwrap(env["AETHERSCREENS_LIVE_PASSWORD"])
        let tailscaleMacHost = try XCTUnwrap(env["AETHERSCREENS_LIVE_TAILSCALE_MAC_HOST"])
        let bonjourMacHost = try XCTUnwrap(env["AETHERSCREENS_LIVE_BONJOUR_MAC_HOST"])
        let windowsRDPHost = try XCTUnwrap(env["AETHERSCREENS_RDP_LIVE_HOST"])

        let suiteName = "com.aetherqa.v370.fleet.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let isolatedKeychain = KeychainStore(
            serviceName: "com.aetherqa.v370.kc.\(UUID().uuidString)",
            legacyServiceName: nil,
            readOverride: { _, _ in nil },
            deleteOverride: { _, _ in errSecSuccess },
            writeOverride: { _, _, _ in true }
        )
        let tempStore = DeviceStore(userDefaults: defaults, keychain: isolatedKeychain)
        let qualityStore = DisplayQualityStore(defaults: defaults)

        let d1 = RemoteDevice(name: "Fleet-1 LAN 4K Mac", host: lanMacHost, port: 5900, authMethod: .macAccount, username: lanMacUser)
        let d2 = RemoteDevice(name: "Fleet-2 Tailscale Relay Mac", host: tailscaleMacHost, port: 5900, authMethod: .macAccount, username: lanMacUser, isTailscaleNode: true)
        let d3 = RemoteDevice(name: "Fleet-3 Bonjour 4K Mac", host: bonjourMacHost, port: 5900, authMethod: .macAccount, username: lanMacUser)
        defer {
            for id in [d1.id, d2.id, d3.id] {
                ThumbnailStore.shared.removeThumbnail(for: id)
            }
        }
        qualityStore.save(.rgb565, for: d2.id)

        let clip1 = V370Box<String?>("FleetClip1")
        let clip2 = V370Box<String?>("FleetClip2")
        let clip3 = V370Box<String?>("FleetClip3")

        let s1 = SessionViewModel(device: d1, password: lanMacPass, isTemporary: false, deviceStore: tempStore,
                                  clipboardWriter: { clip1.value = $0 }, clipboardReader: { clip1.value }, displayQualityStore: qualityStore)
        let s2 = SessionViewModel(device: d2, password: lanMacPass, isTemporary: false, deviceStore: tempStore,
                                  clipboardWriter: { clip2.value = $0 }, clipboardReader: { clip2.value }, displayQualityStore: qualityStore)
        let s3 = SessionViewModel(device: d3, password: lanMacPass, isTemporary: false, deviceStore: tempStore,
                                  clipboardWriter: { clip3.value = $0 }, clipboardReader: { clip3.value }, displayQualityStore: qualityStore)

        let registry = SessionRegistry()
        let id1 = registry.register(s1, reuseExisting: false)
        let id2 = registry.register(s2, reuseExisting: false)
        let id3 = registry.register(s3, reuseExisting: false)

        // Also run a concurrent live Windows RDP protocol handshake on Machine 3 while all 3 Mac sessions connect simultaneously!
        let rdpProbe = RDPClient(host: windowsRDPHost, port: 3389, username: "FleetProbe", password: "Invalid_\(UUID().uuidString.prefix(6))")
        let rdpDone = V370Box<Bool>(false)
        rdpProbe.onStateChanged = { st in
            if case .failed = st { rdpDone.value = true }
            if st == .connected { rdpDone.value = true }
        }

        let prevHistory = UserDefaults.standard.object(forKey: ConnectionHistoryStore.storageKey)
        defer {
            if let prevHistory {
                UserDefaults.standard.set(prevHistory, forKey: ConnectionHistoryStore.storageKey)
            } else {
                UserDefaults.standard.removeObject(forKey: ConnectionHistoryStore.storageKey)
            }
            ConnectionHistoryStore.shared.load()
        }

        let fleetStart = ProcessInfo.processInfo.systemUptime
        s1.startSession()
        s2.startSession()
        s3.startSession()
        rdpProbe.connect()
        _ = registry.activate(id1)

        let deadline = Date().addingTimeInterval(25)
        while Date() < deadline {
            let allMacsReady = s1.sessionState == RFBClient.State.connected && s1.hasReceivedFirstFrame
                && s2.sessionState == RFBClient.State.connected && s2.hasReceivedFirstFrame
                && s3.sessionState == RFBClient.State.connected && s3.hasReceivedFirstFrame
            if allMacsReady && rdpDone.value {
                break
            }
            try await Task.sleep(nanoseconds: 80_000_000)
        }
        let fleetConnectMs = Int((ProcessInfo.processInfo.systemUptime - fleetStart) * 1000)

        XCTAssertEqual(s1.sessionState, RFBClient.State.connected)
        XCTAssertEqual(s2.sessionState, RFBClient.State.connected)
        XCTAssertEqual(s3.sessionState, RFBClient.State.connected)
        XCTAssertTrue(s1.hasReceivedFirstFrame && s2.hasReceivedFirstFrame && s3.hasReceivedFirstFrame)
        XCTAssertTrue(rdpDone.value, "Concurrent Windows RDP Tailscale handshake must complete alongside 3 active 4K RFB sessions")

        let totalActiveBytes = s1.framebuffer.allocatedByteCount + s2.framebuffer.allocatedByteCount + s3.framebuffer.allocatedByteCount
        print("[v3.7.0 Concurrent Fleet Stress] All 3 live 4K sessions + Windows RDP active simultaneously in \(fleetConnectMs)ms! Combined framebuffer RAM=\(totalActiveBytes / (1024 * 1024)) MiB")
        XCTAssertGreaterThan(totalActiveBytes, 30 * 1024 * 1024)

        // Verify foreground switching isolates polling & remote input across live concurrent connections
        XCTAssertTrue(s1.isClipboardPollingActiveForTesting)
        XCTAssertFalse(s2.isClipboardPollingActiveForTesting)
        XCTAssertFalse(s3.isClipboardPollingActiveForTesting)

        _ = registry.activate(id2)
        XCTAssertFalse(s1.isClipboardPollingActiveForTesting)
        XCTAssertTrue(s2.isClipboardPollingActiveForTesting)
        XCTAssertFalse(s3.isClipboardPollingActiveForTesting)
        XCTAssertFalse(s1.canSendRemoteCommands)
        XCTAssertTrue(s2.canSendRemoteCommands)

        // Tear down entire fleet and verify complete memory reclamation
        rdpProbe.disconnect()
        registry.close(id1)
        registry.close(id2)
        registry.close(id3)
        let reclaimDeadline = Date().addingTimeInterval(4)
        while Date() < reclaimDeadline {
            if s1.framebuffer.allocatedByteCount == 4
                && s2.framebuffer.allocatedByteCount == 4
                && s3.framebuffer.allocatedByteCount == 4 {
                break
            }
            try await Task.sleep(nanoseconds: 80_000_000)
        }

        XCTAssertEqual(s1.framebuffer.allocatedByteCount, 4)
        XCTAssertEqual(s2.framebuffer.allocatedByteCount, 4)
        XCTAssertEqual(s3.framebuffer.allocatedByteCount, 4)
        XCTAssertEqual(s1.metalRenderer?.cachedUploadBufferBytes ?? 0, 0)
        XCTAssertEqual(s2.metalRenderer?.cachedUploadBufferBytes ?? 0, 0)
        XCTAssertEqual(s3.metalRenderer?.cachedUploadBufferBytes ?? 0, 0)
        print("[v3.7.0 Concurrent Fleet Teardown] All 3 live 4K framebuffers reclaimed to 4 bytes each and 0 GPU upload staging bytes")
    }
}

private final class V370Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T
    init(_ initial: T) { self.storage = initial }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return storage }
        set { lock.lock(); storage = newValue; lock.unlock() }
    }
}
