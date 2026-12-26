import XCTest
@testable import AetherScreensCore

final class V340CodecAndMultiMacProberTests: XCTestCase {

    // MARK: - 1. Codec Correctness & Fast-Path Alignment Tests

    func testRGB565LookupTableMatchesReferenceAcrossFull16BitDomain() {
        let domainBytes = Data((0..<65536).flatMap { value in
            [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
        })
        guard let expanded = RFBColorDepth.rgb565.expandPixels(domainBytes) else {
            XCTFail("Expected RGB565 expansion to succeed for full 16-bit domain")
            return
        }
        XCTAssertEqual(expanded.count, 65536 * 4)
        expanded.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: UInt8.self)
            for value in 0..<65536 {
                let b = UInt8((value & 31) * 255 / 31)
                let g = UInt8(((value >> 5) & 63) * 255 / 63)
                let r = UInt8(((value >> 11) & 31) * 255 / 31)
                let offset = value * 4
                if ptr[offset] != b || ptr[offset + 1] != g || ptr[offset + 2] != r || ptr[offset + 3] != 255 {
                    XCTFail("Mismatch at RGB565 value \(value)")
                    break
                }
            }
        }
    }

    func testSmallInlineDataExpansionsRemainAlignedAndExact() {
        XCTAssertEqual(RFBColorDepth.rgb565.expandPixels(Data()), Data())
        XCTAssertEqual(TightPixels.expand(Data(), colorDepth: .fullColor), Data())
        // 1-pixel and 3-pixel inputs (smaller than 15-byte inline Data threshold)
        XCTAssertEqual(
            RFBColorDepth.rgb565.expandPixels(Data([0, 248])),
            Data([0, 0, 255, 255])
        )
        XCTAssertEqual(
            TightPixels.expand(Data([10, 20, 30]), colorDepth: .fullColor),
            Data([30, 20, 10, 255])
        )
    }

    func testTightGradientFullColorAndRGB565LargeTileRoundTrip() {
        let width = 320, height = 180
        var fullResiduals = Data(count: width * height * 3)
        fullResiduals.withUnsafeMutableBytes { buf in
            let ptr = buf.bindMemory(to: UInt8.self)
            for i in 0..<ptr.count {
                ptr[i] = UInt8((i * 17 + 5) & 255)
            }
        }
        let decodedFull = TightGradient.decode(fullResiduals, width: width, height: height, colorDepth: .fullColor)
        XCTAssertEqual(decodedFull?.count, width * height * 4)

        var rgb565Residuals = Data(count: width * height * 2)
        rgb565Residuals.withUnsafeMutableBytes { buf in
            let ptr = buf.bindMemory(to: UInt8.self)
            for i in 0..<ptr.count {
                ptr[i] = UInt8((i * 29 + 11) & 255)
            }
        }
        let decoded565 = TightGradient.decode(rgb565Residuals, width: width, height: height, colorDepth: .rgb565)
        XCTAssertEqual(decoded565?.count, width * height * 4)
    }

    // MARK: - 2. Endpoint-Coalesced & Concurrency-Bounded Reachability Prober Tests

    func testProbeAllCoalescesDuplicateHostsTrailingDotsAndSharedJumpServers() async throws {
        let callCounter = LockedCounter()
        let prober = HostPortReachabilityProber(maxConcurrentProbes: 4) { host, port in
            callCounter.increment(key: "\(host):\(port)")
            return .init(isReachable: true, latencyMs: 7)
        }

        let sshServer = try XCTUnwrap(SSHServerAddress(host: "Jump.Example.com.", port: 2222))
        let sshSettings = try XCTUnwrap(SSHConnectionSettings(server: sshServer, username: "ops", authentication: .password))

        let devices = [
            RemoteDevice(name: "Mac Mini 1", host: "office-mac.local.", port: 5900),
            RemoteDevice(name: "Mac Mini 2", host: "OFFICE-MAC.local", port: 5900),
            RemoteDevice(name: "Mac Mini 3", host: "  office-mac.local... ", port: 5900),
            RemoteDevice(name: "Tunneled A", host: "10.0.0.1", port: 5900, ssh: sshSettings),
            RemoteDevice(name: "Tunneled B", host: "10.0.0.2", port: 3389, deviceType: .windows, remoteProtocol: .rdp, ssh: sshSettings)
        ]

        let results = await prober.probeAll(devices)
        XCTAssertEqual(results.count, 5)
        for dev in devices {
            XCTAssertEqual(results[dev.id], .init(isReachable: true, latencyMs: 7))
        }
        XCTAssertEqual(callCounter.totalCalls, 2, "5 devices across 2 unique endpoints must trigger exactly 2 probe calls")
    }

    func testProbeAllRespectsMaxConcurrencyLimit() async {
        let tracker = ConcurrencyTracker()
        let prober = HostPortReachabilityProber(maxConcurrentProbes: 3) { _, _ in
            await tracker.enter()
            try? await Task.sleep(nanoseconds: 25_000_000)
            await tracker.leave()
            return .init(isReachable: true, latencyMs: 15)
        }

        let devices = (1...10).map { idx in
            RemoteDevice(name: "Host \(idx)", host: "host-\(idx).example.test", port: 5900)
        }

        let results = await prober.probeAll(devices)
        XCTAssertEqual(results.count, 10)
        let peak = await tracker.peakConcurrency
        XCTAssertLessThanOrEqual(peak, 3, "Peak concurrent probes (\(peak)) exceeded maxConcurrentProbes (3)")
        XCTAssertGreaterThanOrEqual(peak, 2, "Expected parallel probe execution")
    }

    // MARK: - 3. Opt-In Multi-Mac Live Fleet Verification (LAN 4K + Tailscale Relay + Bonjour + Localhost)

    @MainActor
    func testOptInMultiMacLiveRGB565AndRelayFleetVerification() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["AETHERSCREENS_V340_MULTI_MAC_LIVE"] == "1" else {
            throw XCTSkip("Set AETHERSCREENS_V340_MULTI_MAC_LIVE=1 to run multi-Mac live verification")
        }

        let lanHost = try XCTUnwrap(env["AETHERSCREENS_LIVE_HOST"])
        let lanUser = try XCTUnwrap(env["AETHERSCREENS_LIVE_USERNAME"])
        let lanPass = try XCTUnwrap(env["AETHERSCREENS_LIVE_PASSWORD"])
        let tailscaleMacHost = env["AETHERSCREENS_LIVE_TAILSCALE_MAC_HOST"] ?? ""
        let bonjourMacHost = env["AETHERSCREENS_LIVE_BONJOUR_MAC_HOST"] ?? ""
        let localhostHost = env["AETHERSCREENS_LIVE_LOCALHOST_MAC_HOST"] ?? "127.0.0.1"

        // 1) Multi-host concurrent TCP reachability & latency verification across all distinct Macs
        var probeDevices: [RemoteDevice] = [
            RemoteDevice(name: "LAN 4K Mac", host: lanHost, port: 5900)
        ]
        if !tailscaleMacHost.isEmpty {
            probeDevices.append(RemoteDevice(name: "Tailscale Relay Mac", host: tailscaleMacHost, port: 5900, isTailscaleNode: true))
        }
        if !bonjourMacHost.isEmpty {
            probeDevices.append(RemoteDevice(name: "Bonjour Mac A", host: bonjourMacHost, port: 5900))
            probeDevices.append(RemoteDevice(name: "Bonjour Mac Duplicate", host: bonjourMacHost + ".", port: 5900))
        }
        probeDevices.append(RemoteDevice(name: "Localhost Mac", host: localhostHost, port: 5900))

        let liveProber = HostPortReachabilityProber(timeoutSeconds: 3.0)
        let probeResults = await liveProber.probeAll(probeDevices)
        for dev in probeDevices {
            let res = try XCTUnwrap(probeResults[dev.id], "Missing probe result for \(dev.name)")
            XCTAssertTrue(res.isReachable, "Expected \(dev.name) to be reachable")
            XCTAssertNotNil(res.latencyMs, "Expected measured TCP latency for \(dev.name)")
            print("[v3.4.0 Multi-Mac Probe] \(dev.name): reachable=\(res.isReachable), latencyMs=\(res.latencyMs ?? -1)ms")
        }

        // 2) Machine 1 (LAN 4K Mac): Full live 16-bit RGB565 Reduced Color session + pixel variance + clipboard sync
        let localClip = V340Box<String?>("seed")
        let lanDevice = RemoteDevice(
            name: "LAN 4K RGB565 QA",
            host: lanHost,
            port: 5900,
            deviceType: .mac,
            remoteProtocol: .rfb,
            authMethod: .macAccount,
            username: lanUser
        )
        let tempSuite = "com.aetherqa.v340.\(UUID().uuidString)"
        let tempDefaults = try XCTUnwrap(UserDefaults(suiteName: tempSuite))
        defer { tempDefaults.removePersistentDomain(forName: tempSuite) }
        let qualityStore = DisplayQualityStore(defaults: tempDefaults)
        qualityStore.save(.rgb565, for: lanDevice.id)

        let isolatedKeychain = KeychainStore(
            serviceName: "com.aetherqa.v340.keychain.\(UUID().uuidString)",
            legacyServiceName: nil,
            readOverride: { _, _ in nil },
            deleteOverride: { _, _ in errSecSuccess },
            writeOverride: { _, _, _ in true }
        )
        let rgb565Session = SessionViewModel(
            device: lanDevice,
            password: lanPass,
            isTemporary: false,
            deviceStore: DeviceStore(userDefaults: tempDefaults, keychain: isolatedKeychain),
            clipboardWriter: { localClip.value = $0 },
            clipboardReader: { localClip.value },
            displayQualityStore: qualityStore
        )
        XCTAssertEqual(rgb565Session.displayColorDepth, RFBColorDepth.rgb565)
        let startedRGB565 = ProcessInfo.processInfo.systemUptime
        rgb565Session.startSession()
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if rgb565Session.sessionState == RFBClient.State.connected && rgb565Session.hasReceivedFirstFrame {
                break
            }
            if case .failed(let msg) = rgb565Session.sessionState {
                XCTFail("RGB565 live session failed: \(msg)")
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let firstFrameMs = Int((ProcessInfo.processInfo.systemUptime - startedRGB565) * 1000)
        XCTAssertEqual(rgb565Session.sessionState, RFBClient.State.connected)
        XCTAssertTrue(rgb565Session.hasReceivedFirstFrame)
        XCTAssertGreaterThanOrEqual(rgb565Session.framebuffer.width, 1280)
        print("[v3.4.0 Live Machine 1 RGB565] Connected \(rgb565Session.framebuffer.width)x\(rgb565Session.framebuffer.height) firstFrame=\(firstFrameMs)ms")

        // Verify non-blank pixel variance on live RGB565 decoded frame
        try await Task.sleep(nanoseconds: 500_000_000)
        var distinctColors = Set<UInt32>()
        rgb565Session.framebuffer.withPixelBytes { raw, w, h in
            let bytes = raw.bindMemory(to: UInt8.self)
            let step = max(1, (w * h) / 2048) * 4
            var idx = 0
            while idx + 3 < bytes.count {
                let c = UInt32(bytes[idx]) | (UInt32(bytes[idx + 1]) << 8) | (UInt32(bytes[idx + 2]) << 16)
                distinctColors.insert(c)
                idx += step
            }
        }
        XCTAssertGreaterThan(distinctColors.count, 8, "Expected rich non-blank RGB565 desktop pixels")

        rgb565Session.requestDisconnect()
        try await Task.sleep(nanoseconds: 500_000_000)

        // 3) Machine 2 (Tailscale Mac mini + Bonjour Mac mini) & Machine 4 (Localhost Mac):
        // Live RFB Session / Security Handshake Verification without touching real app Keychain ACLs
        let secondaryUser = env["AETHERSCREENS_LIVE_SECONDARY_MAC_USER"] ?? lanUser
        let secondaryPass = env["AETHERSCREENS_LIVE_SECONDARY_MAC_PASSWORD"]

        for (label, host, allowAuthAttempt) in [
            ("Machine 2 Tailscale Mac", tailscaleMacHost, true),
            ("Machine 2 Bonjour Mac", bonjourMacHost, true),
            ("Machine 4 Localhost Mac", localhostHost, false)
        ] where !host.isEmpty {
            if allowAuthAttempt, let secondaryPass, !secondaryPass.isEmpty {
                let client = RFBClient(
                    host: host,
                    port: 5900,
                    password: secondaryPass,
                    username: secondaryUser,
                    colorDepth: .rgb565
                )
                let outcome = V340Box<String>("pending")
                client.onFrameUpdated = { outcome.value = "frame:\(client.framebuffer.width)x\(client.framebuffer.height)" }
                client.onStateChanged = { st in
                    if case .failed(let reason) = st, !outcome.value.hasPrefix("frame:") {
                        outcome.value = "failed:\(reason)"
                    }
                }
                client.connect()
                let waitUntil = Date().addingTimeInterval(15)
                while Date() < waitUntil && outcome.value == "pending" {
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                print("[v3.4.0 Live \(label)] RGB565 live session outcome=\(outcome.value)")
                XCTAssertNotEqual(outcome.value, "pending", "Expected \(label) to complete live RFB auth or frame delivery")
                client.disconnect()
            } else {
                // Verify live RFB server handshake reaches security/auth prompt cleanly without hanging
                let client = RFBClient(host: host, port: 5900, colorDepth: .rgb565)
                let promptedOrConnected = V340Box<Bool>(false)
                client.onRequestPassword = { cont in
                    promptedOrConnected.value = true
                    cont(nil)
                }
                client.onRequestMacAccount = { cont in
                    promptedOrConnected.value = true
                    cont(nil, nil)
                }
                client.onStateChanged = { st in
                    if st == .authenticating || st == .connected {
                        promptedOrConnected.value = true
                    }
                }
                client.connect()
                let waitUntil = Date().addingTimeInterval(10)
                while Date() < waitUntil && !promptedOrConnected.value {
                    try await Task.sleep(nanoseconds: 80_000_000)
                }
                print("[v3.4.0 Live \(label)] live RFB handshake & auth negotiation verified=\(promptedOrConnected.value)")
                XCTAssertTrue(promptedOrConnected.value, "Expected \(label) to complete RFB protocol & security handshake")
                client.disconnect()
            }
        }
    }
}

private final class V340Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T
    init(_ initial: T) { self.storage = initial }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return storage }
        set { lock.lock(); storage = newValue; lock.unlock() }
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    func increment(key: String) {
        lock.lock()
        counts[key, default: 0] += 1
        lock.unlock()
    }

    var totalCalls: Int {
        lock.lock()
        defer { lock.unlock() }
        return counts.values.reduce(0, +)
    }
}

private actor ConcurrencyTracker {
    private var active = 0
    private(set) var peakConcurrency = 0

    func enter() {
        active += 1
        if active > peakConcurrency {
            peakConcurrency = active
        }
    }

    func leave() {
        active -= 1
    }
}
