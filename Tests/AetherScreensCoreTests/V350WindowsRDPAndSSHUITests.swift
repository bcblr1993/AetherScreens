import XCTest
import SwiftUI
import RDPKit
#if os(macOS)
import AppKit
#endif
@testable import AetherScreensCore

final class V350WindowsRDPAndSSHUITests: XCTestCase {

    // MARK: - 1. RDP Pre-CLIPRDR Clipboard Buffering & Display Control Clamping

    func testRDPClientQueuesCutTextWhileConnectedBeforeClipboardChannelReady() {
        let client = RDPClient(host: "192.0.2.50", port: 3389, username: "rdpuser", password: "secret")
        // Disconnected -> returns nil
        XCTAssertNil(client.sendCutText("disconnected text"))

        // Simulated connected before cliprdr DVC/SVC opens -> queues text and returns non-nil
        client.simulateStateForTesting(.connected)
        let queued = client.sendCutText("hello\nwindows")
        XCTAssertNotNil(queued)

        // Disconnect clears queued state
        client.disconnect()
        XCTAssertNil(client.sendCutText("after disconnect"))
    }

    func testRDPClampedMonitorLayoutEnforcesEvenWidthBoundsAndMaxArea() {
        let caps = RDPDisplayControlCapabilities(
            maxNumMonitors: 1,
            maxMonitorAreaFactorA: 1920,
            maxMonitorAreaFactorB: 1080
        )
        // Odd width clamped to even
        let normal = RDPClient.clampedMonitorLayoutSize(width: 1441, height: 900, capabilities: caps)
        XCTAssertEqual(normal.width, 1440)
        XCTAssertEqual(normal.height, 900)

        // Oversized 4K area scaled down proportionally within 1920*1080 maxArea with even width
        let scaled = RDPClient.clampedMonitorLayoutSize(width: 3840, height: 2160, capabilities: caps)
        XCTAssertLessThanOrEqual(scaled.width * scaled.height, 1920 * 1080)
        XCTAssertEqual(scaled.width % 2, 0)
        XCTAssertEqual(scaled.width, 1920)
        XCTAssertEqual(scaled.height, 1080)
    }

    @MainActor
    func testSessionViewModelDoesNotConsumeClipboardChangeCountWhenDisconnected() {
        var changeCount = 10
        let clipText = V350Box<String?>("ReadyBeforeConnect")
        let device = RemoteDevice(
            name: "Windows Box",
            host: "192.0.2.50",
            port: 3389,
            deviceType: .windows,
            remoteProtocol: .rdp,
            authMethod: .windowsCredentials,
            username: "rdpuser"
        )
        let session = SessionViewModel(
            device: device,
            password: "123",
            isTemporary: true,
            clipboardWriter: { _ in },
            clipboardReader: { clipText.value },
            clipboardChangeCount: { changeCount }
        )
        defer { session.endSession() }

        // While disconnected, sync must not mark changeCount=10 as already sent
        session.syncLocalClipboardIfNeeded()
        XCTAssertNil(session.lastSentClipboardText)

        // Once connected, sync immediately queues/sends the clipboard text and records changeCount=10
        session.rdpClient?.simulateStateForTesting(.connected)
        let drain = expectation(description: "Connected state")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { drain.fulfill() }
        wait(for: [drain], timeout: 1.0)

        session.syncLocalClipboardIfNeeded()
        XCTAssertEqual(session.lastSentClipboardText, "ReadyBeforeConnect")
        XCTAssertEqual(session.lastObservedClipboardChangeCount, 10)
        changeCount += 1
    }

    // MARK: - 2. macOS -> Windows RDP Shortcut Parity (Cmd+Shift+Z -> Ctrl+Y Redo, Cmd+Y/R)

    #if os(macOS)
    @MainActor
    func testMacCmdShiftZMapsToWindowsRedoCtrlYAndCmdYMapsToCtrlYOnRDP() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let view = MacNativeInputView(frame: window.contentView!.bounds)
        view.isRDP = true
        window.contentView = view
        window.makeFirstResponder(view)
        defer {
            window.contentView = NSView()
            window.close()
        }

        var recorded: [(Bool, UInt32)] = []
        view.onKeyEvent = { down, sym in
            recorded.append((down, sym))
        }

        // 1) Simulate Cmd+Shift+Z -> must emit Ctrl+Y (0x79) without leaving Cmd/Shift stuck
        let cmdShiftZ = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command, .shift],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "Z",
            charactersIgnoringModifiers: "Z",
            isARepeat: false,
            keyCode: 6
        ))
        view.flagsChanged(with: cmdShiftZ)
        recorded.removeAll()
        XCTAssertTrue(view.performKeyEquivalent(with: cmdShiftZ))
        XCTAssertEqual(
            recorded.map { "\($0.0 ? "D" : "U"):0x\(String($0.1, radix: 16))" },
            [
                "U:0x\(String(MacKeyMap.commandLeft, radix: 16))",
                "U:0x\(String(MacKeyMap.shiftLeft, radix: 16))",
                "D:0x\(String(MacKeyMap.controlLeft, radix: 16))",
                "D:0x79",
                "U:0x79",
                "U:0x\(String(MacKeyMap.controlLeft, radix: 16))"
            ]
        )

        // 2) Simulate Cmd+R -> Ctrl+R (0x72)
        recorded.removeAll()
        let cmdR = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "r",
            charactersIgnoringModifiers: "r",
            isARepeat: false,
            keyCode: 15
        ))
        XCTAssertTrue(view.performKeyEquivalent(with: cmdR))
        XCTAssertEqual(
            recorded.map { "\($0.0 ? "D" : "U"):0x\(String($0.1, radix: 16))" },
            [
                "D:0x\(String(MacKeyMap.controlLeft, radix: 16))",
                "D:0x72",
                "U:0x72",
                "U:0x\(String(MacKeyMap.controlLeft, radix: 16))"
            ]
        )
    }

    // MARK: - 3. Offscreen Visual Self-Audit Snapshots (SessionSSHSheet, SSHKeyUnlockSheet, Curtain Pill)

    @MainActor
    func testV350SSHSheetsAndCurtainNoticeRenderCleanSnapshots() throws {
        let exportDir = ProcessInfo.processInfo.environment["AETHERSCREENS_SNAPSHOT_DIR"]
        let defaults = UserDefaults(suiteName: "V350Snap.\(UUID().uuidString)")!
        let controller = AetherThemeController(defaults: defaults)
        controller.selectedStudy = .pureMonochrome
        controller.spectrumPosition = 0.25

        let sshServer = try XCTUnwrap(SSHServerAddress(host: "bastion.example.com", port: 22))
        let sshSettings = try XCTUnwrap(SSHConnectionSettings(
            server: sshServer,
            username: "deploy",
            authentication: .password
        ))
        let demoDevice = RemoteDevice(
            name: "Studio Bastion Mac",
            host: "127.0.0.1",
            port: 5900,
            ssh: sshSettings
        )
        let session = SessionViewModel(device: demoDevice, password: nil, isTemporary: true)
        defer { session.endSession() }

        let pwdPrompt = SessionSSHPrompt(settings: sshSettings, kind: .password)
        func makeSSHKeyBlob(_ fill: UInt8) -> Data {
            var blob = Data([0, 0, 0, 11])
            blob.append(Data("ssh-ed25519".utf8))
            blob.append(Data([0, 0, 0, 32]))
            blob.append(Data(repeating: fill, count: 32))
            return blob
        }
        let newKey = try SSHHostKey(validatedKeyBlob: makeSSHKeyBlob(0x42))
        let oldKey = try SSHHostKey(validatedKeyBlob: makeSSHKeyBlob(0x11))
        let hostChangedPrompt = SessionSSHPrompt(
            settings: sshSettings,
            kind: .host(newKey, .changed(previous: oldKey))
        )
        let pem = Data("-----BEGIN ENCRYPTED PRIVATE KEY-----\nMIIB\n-----END ENCRYPTED PRIVATE KEY-----".utf8)
        let unlockReq = try XCTUnwrap(EncryptedSSHKeyImport.request(for: pem))

        let darkTokens = controller.snapshot.tokens(for: .dark)
        let curtainPreview = HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "eye.slash.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(darkTokens.ctaColor)
                Text("Remote screen locked for privacy")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(darkTokens.inkPrimaryColor)
            }
            Button("Dismiss") {}
                .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: darkTokens))
            Button("Reconnect") {}
                .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: darkTokens))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(darkTokens.panelColor.opacity(0.95), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(darkTokens.chipBorderColor, lineWidth: 0.85)
        )
        .padding(20)
        .background(Color(red: 0.055, green: 0.07, blue: 0.09))

        let views: [(String, AnyView, CGSize)] = [
            ("v350_ssh_password_sheet.png",
             AnyView(SessionSSHSheet(viewModel: session, prompt: pwdPrompt)
                 .environment(\.aetherTheme, controller.snapshot)
                 .environment(\.colorScheme, .dark)),
             CGSize(width: 460, height: 340)),
            ("v350_ssh_host_changed_sheet.png",
             AnyView(SessionSSHSheet(viewModel: session, prompt: hostChangedPrompt)
                 .environment(\.aetherTheme, controller.snapshot)
                 .environment(\.colorScheme, .dark)),
             CGSize(width: 460, height: 430)),
            ("v350_ssh_key_unlock_sheet.png",
             AnyView(SSHKeyUnlockSheet(request: unlockReq, imported: { _ in })
                 .environment(\.aetherTheme, controller.snapshot)
                 .environment(\.colorScheme, .dark)),
             CGSize(width: 440, height: 300)),
            ("v350_curtain_notice_pill.png",
             AnyView(curtainPreview
                 .environment(\.aetherTheme, controller.snapshot)
                 .environment(\.colorScheme, .dark)),
             CGSize(width: 520, height: 96))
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

    // MARK: - 4. Opt-In Multi-Machine Cross-OS Live Verification (SSH Tunnel RFB + Tailscale Mac + Tailscale Windows RDP)

    @MainActor
    func testOptInCrossOSMultiMachineLiveSSHTunnelRelayAndWindowsRDP() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["AETHERSCREENS_V350_CROSS_OS_LIVE"] == "1" else {
            throw XCTSkip("Set AETHERSCREENS_V350_CROSS_OS_LIVE=1 to run cross-OS multi-machine live verification")
        }

        let lanMacHost = try XCTUnwrap(env["AETHERSCREENS_LIVE_HOST"])
        let lanMacUser = try XCTUnwrap(env["AETHERSCREENS_LIVE_USERNAME"])
        let lanMacPass = try XCTUnwrap(env["AETHERSCREENS_LIVE_PASSWORD"])
        let tailscaleMacHost = try XCTUnwrap(env["AETHERSCREENS_LIVE_TAILSCALE_MAC_HOST"])
        let windowsRDPHost = try XCTUnwrap(env["AETHERSCREENS_RDP_LIVE_HOST"])
        let windowsRDPPort = env["AETHERSCREENS_RDP_LIVE_PORT"].flatMap(UInt16.init) ?? 3389

        // A) Machine 1 (LAN 4K Mac via NIOSSH Tunnel 22 -> 127.0.0.1:5900 + TOFU Host Key Approval)
        let sshServer = try XCTUnwrap(SSHServerAddress(host: lanMacHost, port: 22))
        let sshSettings = try XCTUnwrap(SSHConnectionSettings(
            server: sshServer,
            username: lanMacUser,
            authentication: .password,
            remoteHost: "127.0.0.1"
        ))
        let trustSuite = "com.aetherqa.v350.sshtrust.\(UUID().uuidString)"
        let trustDefaults = try XCTUnwrap(UserDefaults(suiteName: trustSuite))
        defer { trustDefaults.removePersistentDomain(forName: trustSuite) }
        let trustStore = SSHHostTrustStore(defaults: trustDefaults)

        let sshMacDevice = RemoteDevice(
            name: "SSH Tunneled 4K Mac",
            host: "127.0.0.1",
            port: 5900,
            deviceType: .mac,
            remoteProtocol: .rfb,
            authMethod: .macAccount,
            username: lanMacUser,
            ssh: sshSettings
        )
        let sshSession = SessionViewModel(
            device: sshMacDevice,
            password: lanMacPass,
            isTemporary: true,
            sshTrust: trustStore,
            initialSSHPassword: lanMacPass
        )
        let approvedHostKey = V350Box<Bool>(false)
        let sub = sshSession.$sshPrompt.sink { prompt in
            guard let prompt, case .host = prompt.kind else { return }
            approvedHostKey.value = true
            Task { @MainActor in
                sshSession.approveSSHHost(promptID: prompt.id)
            }
        }
        defer { sub.cancel() }

        let sshStart = ProcessInfo.processInfo.systemUptime
        sshSession.startSession()
        let sshDeadline = Date().addingTimeInterval(22)
        while Date() < sshDeadline {
            if sshSession.sessionState == RFBClient.State.connected && sshSession.hasReceivedFirstFrame {
                break
            }
            if case .failed(let err) = sshSession.sessionState {
                XCTFail("RFB-over-SSH Tunnel live session failed: \(err)")
                break
            }
            try await Task.sleep(nanoseconds: 60_000_000)
        }
        let sshFirstFrameMs = Int((ProcessInfo.processInfo.systemUptime - sshStart) * 1000)
        XCTAssertTrue(approvedHostKey.value, "Expected TOFU SSH host identity prompt to trigger and approve")
        XCTAssertEqual(sshSession.sessionState, RFBClient.State.connected)
        XCTAssertTrue(sshSession.hasReceivedFirstFrame)
        print("[v3.5.0 Live Machine 1 SSH-Tunnel->RFB] Connected \(sshSession.framebuffer.width)x\(sshSession.framebuffer.height) via SSH TOFU in \(sshFirstFrameMs)ms")
        sshSession.requestDisconnect()
        try await Task.sleep(nanoseconds: 400_000_000)

        // B) Machine 2 (Tailscale Relay 4K Mac mini): Full 32-bit session + pre-connect clipboard sync verification
        let tsClip = V350Box<String?>("AetherV350_RelayClip_\(UUID().uuidString.prefix(8))")
        var tsChangeCount = 1
        let tsMacDevice = RemoteDevice(
            name: "Tailscale Relay Mac",
            host: tailscaleMacHost,
            port: 5900,
            deviceType: .mac,
            remoteProtocol: .rfb,
            authMethod: .macAccount,
            username: lanMacUser,
            isTailscaleNode: true
        )
        let tsSession = SessionViewModel(
            device: tsMacDevice,
            password: lanMacPass,
            isTemporary: true,
            clipboardWriter: { tsClip.value = $0 },
            clipboardReader: { tsClip.value },
            clipboardChangeCount: { tsChangeCount }
        )
        // Call sync while disconnected -> must NOT consume tsChangeCount
        tsSession.syncLocalClipboardIfNeeded()
        XCTAssertNil(tsSession.lastObservedClipboardChangeCount)

        tsSession.startSession()
        let tsDeadline = Date().addingTimeInterval(22)
        while Date() < tsDeadline {
            if tsSession.sessionState == RFBClient.State.connected && tsSession.hasReceivedFirstFrame {
                break
            }
            if case .failed(let err) = tsSession.sessionState {
                XCTFail("Tailscale Mac mini live session failed: \(err)")
                break
            }
            try await Task.sleep(nanoseconds: 60_000_000)
        }
        XCTAssertEqual(tsSession.sessionState, RFBClient.State.connected)
        XCTAssertTrue(tsSession.hasReceivedFirstFrame)
        tsSession.syncLocalClipboardIfNeeded(immediateForPaste: true)
        XCTAssertEqual(tsSession.lastObservedClipboardChangeCount, 1)
        tsChangeCount += 1
        print("[v3.5.0 Live Machine 2 Tailscale Mac] Connected \(tsSession.framebuffer.width)x\(tsSession.framebuffer.height), pre-paste clipboard sync verified")
        tsSession.requestDisconnect()
        try await Task.sleep(nanoseconds: 400_000_000)

        // C) Machine 3 (Tailscale Windows RDP Host): Live X.224 / TLS / CredSSP NLA Protocol Negotiation & Clean State Verification
        let rdpUser = env["AETHERSCREENS_RDP_LIVE_USERNAME"] ?? "AetherProbeUser"
        let rdpPass = env["AETHERSCREENS_RDP_LIVE_PASSWORD"] ?? "Invalid_Probe_\(UUID().uuidString.prefix(6))"
        let hasRealRDPCreds = (env["AETHERSCREENS_RDP_LIVE_USERNAME"] != nil && env["AETHERSCREENS_RDP_LIVE_PASSWORD"] != nil)

        let rdpClient = RDPClient(
            host: windowsRDPHost,
            port: windowsRDPPort,
            username: rdpUser,
            password: rdpPass,
            width: 1280,
            height: 720
        )
        let rdpOutcome = V350Box<String>("pending")
        let wireBytes = V350Box<Int>(0)
        rdpClient.onBytesReceived = { count in
            wireBytes.withValue { $0 += count }
        }
        rdpClient.onFrameUpdated = {
            rdpOutcome.value = "frame:\(rdpClient.framebuffer.width)x\(rdpClient.framebuffer.height)"
        }
        rdpClient.onStateChanged = { state in
            if case .failed(let reason) = state, !rdpOutcome.value.hasPrefix("frame:") {
                rdpOutcome.value = "failed:\(reason)"
            }
        }
        let rdpStart = ProcessInfo.processInfo.systemUptime
        rdpClient.connect()
        let rdpWait = Date().addingTimeInterval(20)
        while Date() < rdpWait && rdpOutcome.value == "pending" {
            try await Task.sleep(nanoseconds: 80_000_000)
        }
        let rdpElapsedMs = Int((ProcessInfo.processInfo.systemUptime - rdpStart) * 1000)
        print("[v3.5.0 Live Machine 3 Tailscale Windows RDP] outcome=\(rdpOutcome.value), wireBytes=\(wireBytes.value), elapsed=\(rdpElapsedMs)ms")
        XCTAssertNotEqual(rdpOutcome.value, "pending", "Live Tailscale Windows RDP handshake must complete within timeout without hanging")
        if hasRealRDPCreds {
            XCTAssertTrue(rdpOutcome.value.hasPrefix("frame:"), "Expected live Windows RDP frame with valid credentials")
        }
        rdpClient.disconnect()
        XCTAssertEqual(rdpClient.state, .disconnected)
    }
}

private final class V350Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T
    init(_ initial: T) { self.storage = initial }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return storage }
        set { lock.lock(); storage = newValue; lock.unlock() }
    }
    func withValue(_ body: (inout T) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        body(&storage)
    }
}
