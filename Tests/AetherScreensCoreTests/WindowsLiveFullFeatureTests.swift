import Combine
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import ImageIO
import RDPKit
import XCTest
@testable import AetherScreensCore

final class WindowsLiveFullFeatureTests: XCTestCase {

    private var targetHost = ""
    private var targetPort: UInt16 = 3389
    private var targetSSHPort: UInt16 = 22
    private var targetUsername = ""
    private var targetPassword = ""
    private var tailscaleHost = ""
    private var unreachableHost = ""
    private var unreachablePort: UInt16 = 0
    private var windowsTempDir = ""

    override func setUpWithError() throws {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["AETHERSCREENS_RDP_LIVE_HOST"], !host.isEmpty else {
            throw XCTSkip("Set AETHERSCREENS_RDP_LIVE_HOST to run live Windows RDP tests")
        }
        targetHost = host
        if let port = env["AETHERSCREENS_RDP_LIVE_PORT"].flatMap(UInt16.init) {
            targetPort = port
        }
        if let sshPort = env["AETHERSCREENS_RDP_LIVE_SSH_PORT"].flatMap(UInt16.init) {
            targetSSHPort = sshPort
        }
        guard let username = env["AETHERSCREENS_RDP_LIVE_USERNAME"], !username.isEmpty,
              let password = env["AETHERSCREENS_RDP_LIVE_PASSWORD"], !password.isEmpty else {
            throw XCTSkip("Set AETHERSCREENS_RDP_LIVE_USERNAME and AETHERSCREENS_RDP_LIVE_PASSWORD to run live Windows RDP tests")
        }
        targetUsername = username
        targetPassword = password
        tailscaleHost = env["AETHERSCREENS_RDP_LIVE_TAILSCALE_HOST"] ?? ""
        unreachableHost = env["AETHERSCREENS_RDP_LIVE_UNREACHABLE_HOST"] ?? ""
        unreachablePort = env["AETHERSCREENS_RDP_LIVE_UNREACHABLE_PORT"].flatMap(UInt16.init) ?? targetPort
    }

    // MARK: - Helpers

    private func makeRDPDevice(
        name: String = "Live Windows QA",
        host: String? = nil,
        port: UInt16? = nil,
        desktopWidth: Int? = 1280,
        desktopHeight: Int? = 720,
        remoteAudioEnabled: Bool? = true,
        autoFitResolution: Bool? = false,
        sharedDirectoryPath: String? = nil,
        sharedDirectoryReadOnly: Bool? = nil,
        ssh: SSHConnectionSettings? = nil
    ) -> RemoteDevice {
        return RemoteDevice(
            name: name,
            host: host ?? targetHost,
            port: port ?? targetPort,
            deviceType: .windows,
            remoteProtocol: .rdp,
            authMethod: .windowsCredentials,
            username: targetUsername,
            ssh: ssh,
            desktopWidth: desktopWidth,
            desktopHeight: desktopHeight,
            remoteAudioEnabled: remoteAudioEnabled,
            autoFitResolution: autoFitResolution,
            sharedDirectoryPath: sharedDirectoryPath,
            sharedDirectoryReadOnly: sharedDirectoryReadOnly
        )
    }

    @MainActor
    private func connectSession(
        _ session: SessionViewModel,
        timeout: TimeInterval = 25
    ) async throws {
        let stateBox = LockedBox<RFBClient.State>(session.sessionState)
        let stateSub = session.$sessionState.sink { state in
            stateBox.value = state
        }
        defer {
            stateSub.cancel()
        }

        session.startSession()

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if session.hasReceivedFirstFrame && session.sessionState == .connected {
                break
            }
            if case .failed(let msg) = stateBox.value {
                XCTFail("RDP session failed unexpectedly: \(msg)")
                return
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual(session.sessionState, .connected, "Expected connected state, got \(session.sessionState)")
        XCTAssertTrue(session.hasReceivedFirstFrame, "Expected first RDP frame within \(timeout)s")
        // Allow dynamic virtual channels (cliprdr, disp, rdpsnd, rdpdr) to finish initialization.
        try await Task.sleep(nanoseconds: 1_200_000_000)
    }

    @MainActor
    private func disconnectAndSettle(_ session: SessionViewModel) async {
        session.requestDisconnect()
        try? await Task.sleep(nanoseconds: 1_500_000_000)
    }

    private func disconnectAndSettle(_ client: RDPClient) async {
        client.disconnect()
        try? await Task.sleep(nanoseconds: 1_500_000_000)
    }

    private func ensureWindowsTempDir() throws -> String {
        if !windowsTempDir.isEmpty {
            return windowsTempDir
        }
        let out = try runSSH("powershell -NoProfile -Command \"$env:TEMP\"")
        let dir = out
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? "C:\\Users\\\(targetUsername)\\AppData\\Local\\Temp"
        windowsTempDir = dir
        return dir
    }

    private func runSSH(_ command: String, timeoutSeconds: TimeInterval = 25) throws -> String {
        let pythonScript = #"""
import os, pty, select, subprocess, sys, time

host, port, user, password, cmd, timeout_s = sys.argv[1:7]
timeout = float(timeout_s)
wrapped = f"echo __AETHER_BEGIN__ && ({cmd}) && echo __AETHER_END__"
pid, fd = pty.fork()
if pid == 0:
    os.execvp("ssh", [
        "ssh",
        "-p", port,
        "-o", "StrictHostKeyChecking=no",
        "-o", "UserKnownHostsFile=/dev/null",
        "-o", "LogLevel=ERROR",
        "-o", "ConnectTimeout=10",
        "-o", "PreferredAuthentications=password",
        "-o", "PubkeyAuthentication=no",
        f"{user}@{host}",
        wrapped,
    ])

out = bytearray()
sent_pw = False
deadline = time.time() + timeout
exit_status = None
while time.time() < deadline:
    r, _, _ = select.select([fd], [], [], 0.25)
    if fd in r:
        try:
            chunk = os.read(fd, 8192)
            if not chunk:
                break
            out.extend(chunk)
            if not sent_pw and b"password:" in out.lower():
                os.write(fd, (password + "\n").encode())
                sent_pw = True
        except OSError:
            break
    else:
        wpid, status = os.waitpid(pid, os.WNOHANG)
        if wpid != 0:
            exit_status = os.waitstatus_to_exitcode(status)
            break

if exit_status is None:
    try:
        wpid, status = os.waitpid(pid, os.WNOHANG)
        if wpid == 0:
            os.kill(pid, 9)
            _, status = os.waitpid(pid, 0)
        exit_status = os.waitstatus_to_exitcode(status)
    except ChildProcessError:
        exit_status = -1

try:
    os.close(fd)
except OSError:
    pass

text = out.decode("utf-8", errors="replace")
begin_idx = text.find("__AETHER_BEGIN__")
end_idx = text.rfind("__AETHER_END__")
if begin_idx != -1:
    start = begin_idx + len("__AETHER_BEGIN__")
    body = text[start:end_idx] if end_idx != -1 and end_idx > start else text[start:]
    sys.stdout.write(body.lstrip("\r\n"))
else:
    sys.stdout.write(text)
sys.exit(exit_status if exit_status is not None else 1)
"""#

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [
            "-c", pythonScript,
            targetHost,
            String(targetSSHPort),
            targetUsername,
            targetPassword,
            command,
            String(timeoutSeconds),
        ]
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        try process.run()
        process.waitUntilExit()
        let stdout = String(data: stdoutPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        if process.terminationStatus != 0 {
            throw NSError(
                domain: "WindowsLiveSSH",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "SSH command failed (\(process.terminationStatus)): \(stdout) \(stderr)"]
            )
        }
        return stdout.replacingOccurrences(of: "\r\n", with: "\n")
    }

    private func writeWindowsFile(remotePath: String, data: Data) throws {
        let base64 = data.base64EncodedString()
        // Split base64 into chunks so cmd.exe command length stays well under 8191 chars.
        let chunkSize = 2000
        let b64RemotePath = remotePath + ".b64"
        _ = try runSSH("powershell -NoProfile -Command \"if (Test-Path '\(b64RemotePath)') { Remove-Item -Force '\(b64RemotePath)' }\"")
        var idx = base64.startIndex
        while idx < base64.endIndex {
            let nextIdx = base64.index(idx, offsetBy: chunkSize, limitedBy: base64.endIndex) ?? base64.endIndex
            let slice = String(base64[idx..<nextIdx])
            _ = try runSSH("powershell -NoProfile -Command \"Add-Content -NoNewline -Path '\(b64RemotePath)' -Value '\(slice)'\"")
            idx = nextIdx
        }
        _ = try runSSH("powershell -NoProfile -Command \"$b64 = Get-Content -Raw '\(b64RemotePath)'; [IO.File]::WriteAllBytes('\(remotePath)', [Convert]::FromBase64String($b64)); Remove-Item -Force '\(b64RemotePath)'\"")
    }

    private func runInteractivePowerShell(
        _ scriptBody: String,
        timeoutSeconds: TimeInterval = 20
    ) async throws -> String {
        let tempDir = try ensureWindowsTempDir()
        let tag = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10)
        let taskName = "AetherQA_\(tag)"
        let psPath = "\(tempDir)\\aether_qa_\(tag).ps1"
        let tmpOutPath = "\(tempDir)\\aether_qa_\(tag).tmp"
        let outPath = "\(tempDir)\\aether_qa_\(tag).out"

        let fullScript = """
        $ErrorActionPreference = 'Stop'
        try {
            $result = & {
        \(scriptBody)
            }
            $text = ($result | Out-String)
            [IO.File]::WriteAllText('\(tmpOutPath)', $text, [Text.UTF8Encoding]::new($false))
        } catch {
            [IO.File]::WriteAllText('\(tmpOutPath)', "ERROR: $($_.Exception.Message)`n$($_.ScriptStackTrace)", [Text.UTF8Encoding]::new($false))
        }
        Move-Item -Force '\(tmpOutPath)' '\(outPath)'
        """

        try writeWindowsFile(remotePath: psPath, data: Data(fullScript.utf8))
        defer {
            _ = try? runSSH("schtasks /Delete /TN \"\(taskName)\" /F >nul 2>&1 & powershell -NoProfile -Command \"Remove-Item -Force -ErrorAction SilentlyContinue '\(psPath)','\(tmpOutPath)','\(outPath)'\"")
        }

        _ = try runSSH("schtasks /Create /TN \"\(taskName)\" /TR \"powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File \\\"\(psPath)\\\"\" /SC ONCE /ST 00:00 /F /IT")
        _ = try runSSH("schtasks /Run /TN \"\(taskName)\"")

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            let check = try runSSH("powershell -NoProfile -Command \"if (Test-Path '\(outPath)') { 'READY:' + [Convert]::ToBase64String([IO.File]::ReadAllBytes('\(outPath)')) } else { 'WAIT' }\"")
            let trimmed = check.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("READY:") {
                let b64 = String(trimmed.dropFirst("READY:".count))
                if let data = Data(base64Encoded: b64), let text = String(data: data, encoding: .utf8) {
                    return text
                }
                return ""
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        throw NSError(domain: "WindowsLiveInteractivePS", code: -1, userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for interactive PowerShell task \(taskName)"])
    }

    private func isTCPReachable(host: String, port: UInt16) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        process.arguments = ["-z", "-G", "2", host, String(port)]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    private func allocateClosedLocalhostPort() throws -> UInt16 {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: "WindowsLiveSocket", code: Int(errno), userInfo: nil)
        }
        defer { Darwin.close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            throw NSError(domain: "WindowsLiveSocket", code: Int(errno), userInfo: nil)
        }
        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &len)
            }
        }
        guard nameResult == 0 else {
            throw NSError(domain: "WindowsLiveSocket", code: Int(errno), userInfo: nil)
        }
        return UInt16(bigEndian: boundAddr.sin_port)
    }

    // MARK: - 1. Auth & Error Handling

    @MainActor
    func test01_Auth_LANLoginReceivesFrames() async throws {
        let device = makeRDPDevice(name: "LAN Windows Host", host: targetHost, port: targetPort)
        let session = SessionViewModel(device: device, password: targetPassword, isTemporary: true)
        defer { Task { @MainActor in session.requestDisconnect() } }

        try await connectSession(session)
        XCTAssertEqual(session.sessionState, .connected)
        XCTAssertTrue(session.hasReceivedFirstFrame)
        XCTAssertGreaterThan(session.framebuffer.width, 0)
        XCTAssertGreaterThan(session.framebuffer.height, 0)
        XCTAssertTrue(session.metrics.hasLatencyMeasurements, "Expected RDP metrics.hasLatencyMeasurements to be true")
        XCTAssertGreaterThan(session.metrics.latencyMs, 0, "Expected RDP metrics.latencyMs > 0")
        XCTAssertGreaterThan(session.metrics.bandwidthKbps, 0, "Expected RDP metrics.bandwidthKbps > 0")

        await disconnectAndSettle(session)
        XCTAssertEqual(session.sessionState, .disconnected)
    }

    @MainActor
    func test02_Auth_TailscaleLoginReceivesFrames() async throws {
        guard !tailscaleHost.isEmpty else {
            throw XCTSkip("Set AETHERSCREENS_RDP_LIVE_TAILSCALE_HOST to test Tailscale RDP login")
        }
        guard isTCPReachable(host: tailscaleHost, port: targetPort) else {
            throw XCTSkip("Tailscale host \(tailscaleHost):\(targetPort) not reachable from this test runner")
        }
        let device = makeRDPDevice(name: "Tailscale Windows Host", host: tailscaleHost, port: targetPort)
        let session = SessionViewModel(device: device, password: targetPassword, isTemporary: true)
        defer { Task { @MainActor in session.requestDisconnect() } }

        try await connectSession(session)
        XCTAssertEqual(session.sessionState, .connected)
        XCTAssertTrue(session.hasReceivedFirstFrame)
        XCTAssertGreaterThan(session.framebuffer.width, 0)

        await disconnectAndSettle(session)
        XCTAssertEqual(session.sessionState, .disconnected)
    }

    func test03_Auth_WrongPasswordFailsCleanly() async throws {
        let client = RDPClient(
            host: targetHost,
            port: targetPort,
            username: targetUsername,
            password: "Invalid_QA_Password_\(UUID().uuidString.prefix(6))"
        )
        let failedExpectation = expectation(description: "Wrong password fails cleanly")
        let failureReason = LockedBox<String?>(nil)
        client.onStateChanged = { state in
            if case .failed(let reason) = state {
                failureReason.value = reason
                failedExpectation.fulfill()
            }
        }
        client.connect()
        await fulfillment(of: [failedExpectation], timeout: 20)
        XCTAssertNotNil(failureReason.value)
        await disconnectAndSettle(client)
    }

    func test04_Auth_EmptyUsernameFailsImmediately() {
        let client = RDPClient(host: targetHost, port: targetPort, username: "   ", password: targetPassword)
        client.connect()
        if case .failed(let reason) = client.state {
            XCTAssertFalse(reason.isEmpty)
        } else {
            XCTFail("Expected .failed immediately for empty username, got \(client.state)")
        }
    }

    func test05_Auth_UnreachablePortFailsCleanlyWithoutHanging() async throws {
        let start = Date()
        let closedHost: String
        let closedPort: UInt16
        if unreachableHost.isEmpty {
            closedHost = "127.0.0.1"
            closedPort = try allocateClosedLocalhostPort()
        } else {
            closedHost = unreachableHost
            closedPort = unreachablePort
        }
        let client = RDPClient(
            host: closedHost,
            port: closedPort,
            username: targetUsername,
            password: targetPassword
        )
        let failedExpectation = expectation(description: "Unreachable RDP port fails without hanging")
        let failureReason = LockedBox<String?>(nil)
        client.onStateChanged = { state in
            if case .failed(let reason) = state {
                failureReason.value = reason
                failedExpectation.fulfill()
            }
        }
        client.connect()
        await fulfillment(of: [failedExpectation], timeout: 20)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertNotNil(failureReason.value)
        XCTAssertLessThan(elapsed, 20, "Unreachable port failure took too long (\(elapsed)s)")
        client.disconnect()
    }

    // MARK: - 2. Graphics & Resolution

    @MainActor
    func test06_Graphics_NonBlankPixelVarianceAndThumbnail() async throws {
        let device = makeRDPDevice(desktopWidth: 1280, desktopHeight: 720)
        let session = SessionViewModel(device: device, password: targetPassword, isTemporary: true)

        try await connectSession(session)
        defer {
            Task { @MainActor in session.requestDisconnect() }
        }

        // Wait briefly for desktop composition to finish painting.
        try await Task.sleep(nanoseconds: 1_000_000_000)

        let pixels = session.framebuffer.pixels
        XCTAssertEqual(pixels.count, session.framebuffer.width * session.framebuffer.height * 4)

        // Sample pixels across the frame to verify non-blank variance > 0.
        var minLuma = Int.max
        var maxLuma = Int.min
        var distinctSamples = Set<UInt32>()
        let stridePixels = max(1, (pixels.count / 4) / 4096)
        var i = 0
        while i + 3 < pixels.count {
            let b = Int(pixels[i])
            let g = Int(pixels[i + 1])
            let r = Int(pixels[i + 2])
            let luma = (r * 299 + g * 587 + b * 114) / 1000
            minLuma = min(minLuma, luma)
            maxLuma = max(maxLuma, luma)
            distinctSamples.insert(UInt32(r << 16 | g << 8 | b))
            i += stridePixels * 4
        }
        XCTAssertGreaterThan(maxLuma - minLuma, 0, "Expected non-blank framebuffer with pixel variance > 0")
        XCTAssertGreaterThan(distinctSamples.count, 1, "Expected multiple distinct pixel colors in live Windows desktop")

        // Screenshot & ThumbnailStore snapshot from live RDP frame.
        guard let screenshot = session.captureScreenshotImage() else {
            XCTFail("captureScreenshotImage() returned nil on live RDP session")
            await disconnectAndSettle(session)
            return
        }
        XCTAssertEqual(screenshot.width, session.framebuffer.width)
        XCTAssertEqual(screenshot.height, session.framebuffer.height)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AetherScreens_LiveThumb_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        guard let pngURL = session.saveScreenshot(toDirectory: tempDir) else {
            XCTFail("saveScreenshot(toDirectory:) returned nil")
            await disconnectAndSettle(session)
            return
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: pngURL.path))
        let pngData = try Data(contentsOf: pngURL)
        XCTAssertGreaterThan(pngData.count, 1024, "Saved PNG screenshot should be non-trivial")

        let thumbStore = ThumbnailStore(cacheDirectory: tempDir.appendingPathComponent("thumbs", isDirectory: true))
        thumbStore.saveThumbnail(screenshot, for: device.id)
        try await Task.sleep(nanoseconds: 400_000_000)
        let loadedThumb = await thumbStore.loadThumbnail(for: device.id)
        XCTAssertNotNil(loadedThumb, "ThumbnailStore should persist and reload thumbnail from live RDP frame")

        await disconnectAndSettle(session)
    }

    @MainActor
    func test07_Graphics_CustomResolutionDynamicResizeAndAutoFit() async throws {
        let device = makeRDPDevice(desktopWidth: 1280, desktopHeight: 720, autoFitResolution: false)
        let session = SessionViewModel(device: device, password: targetPassword, isTemporary: true)

        try await connectSession(session)

        XCTAssertEqual(session.framebuffer.width, 1280)
        XCTAssertEqual(session.framebuffer.height, 720)

        let initialBounds = try await runInteractivePowerShell("""
        Add-Type -AssemblyName System.Windows.Forms
        $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        "$($b.Width)x$($b.Height)"
        """)
        XCTAssertTrue(
            initialBounds.contains("1280x720"),
            "Expected Windows screen bounds 1280x720, got: \(initialBounds)"
        )

        // Dynamic resize via MS-RDPEDISP
        session.updateRemoteDesktopResolution(width: 1440, height: 900)

        let resizeDeadline = Date().addingTimeInterval(12)
        while Date() < resizeDeadline {
            if session.framebuffer.width == 1440 && session.framebuffer.height == 900 {
                break
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        XCTAssertEqual(session.framebuffer.width, 1440, "Expected framebuffer width 1440 after dynamic resize")
        XCTAssertEqual(session.framebuffer.height, 900, "Expected framebuffer height 900 after dynamic resize")

        let resizedBounds = try await runInteractivePowerShell("""
        Add-Type -AssemblyName System.Windows.Forms
        $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        "$($b.Width)x$($b.Height)"
        """)
        XCTAssertTrue(
            resizedBounds.contains("1440x900"),
            "Expected Windows screen bounds 1440x900 after dynamic resize, got: \(resizedBounds)"
        )

        // Auto-Fit resolution toggle
        XCTAssertFalse(session.autoFitResolution)
        session.toggleAutoFitResolution()
        XCTAssertTrue(session.autoFitResolution)
        session.toggleAutoFitResolution()
        XCTAssertFalse(session.autoFitResolution)

        await disconnectAndSettle(session)
    }

    // MARK: - 3. Input & Observe Only

    @MainActor
    func test08_Input_MouseKeyboardSnippetsScrollAndObserveOnly() async throws {
        let device = makeRDPDevice(desktopWidth: 1280, desktopHeight: 720)
        let session = SessionViewModel(device: device, password: targetPassword, isTemporary: true)
        try await connectSession(session)

        let tempDir = try ensureWindowsTempDir()
        let tag = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10)
        let taskName = "AetherQA_InputUI_\(tag)"
        let psPath = "\(tempDir)\\aether_qa_ui_\(tag).ps1"
        let readyPath = "\(tempDir)\\aether_qa_ui_\(tag).ready"
        let logPath = "\(tempDir)\\aether_qa_ui_\(tag).log"
        let textPath = "\(tempDir)\\aether_qa_ui_\(tag).txt"
        let stopPath = "\(tempDir)\\aether_qa_ui_\(tag).stop"

        let uiScript = """
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing

        $form = New-Object System.Windows.Forms.Form
        $form.Text = 'AetherScreens QA Input Target'
        $form.FormBorderStyle = 'None'
        $form.StartPosition = 'Manual'
        $form.Location = New-Object System.Drawing.Point(100, 100)
        $form.Size = New-Object System.Drawing.Size(900, 520)
        $form.TopMost = $true

        $textBox = New-Object System.Windows.Forms.RichTextBox
        $textBox.Multiline = $true
        $textBox.WordWrap = $false
        $textBox.ScrollBars = 'Vertical'
        $textBox.Location = New-Object System.Drawing.Point(20, 20)
        $textBox.Size = New-Object System.Drawing.Size(860, 300)
        $form.Controls.Add($textBox)

        $button = New-Object System.Windows.Forms.Button
        $button.Text = 'ClickTarget'
        $button.Location = New-Object System.Drawing.Point(20, 340)
        $button.Size = New-Object System.Drawing.Size(260, 120)
        $form.Controls.Add($button)

        $label = New-Object System.Windows.Forms.Label
        $label.Location = New-Object System.Drawing.Point(300, 340)
        $label.Size = New-Object System.Drawing.Size(580, 120)
        $label.Text = 'Tick: 0'
        $form.Controls.Add($label)

        $script:tickCount = 0
        $button.Add_Click({
            Add-Content -Path '\(logPath)' -Value 'CLICK'
        })
        $textBox.Add_MouseWheel({
            param($sender, $e)
            Add-Content -Path '\(logPath)' -Value "WHEEL:$($e.Delta)"
        })
        $form.Add_MouseWheel({
            param($sender, $e)
            Add-Content -Path '\(logPath)' -Value "WHEEL:$($e.Delta)"
        })
        $textBox.Add_TextChanged({
            [IO.File]::WriteAllText('\(textPath)', $textBox.Text, [Text.UTF8Encoding]::new($false))
        })

        $timer = New-Object System.Windows.Forms.Timer
        $timer.Interval = 200
        $timer.Add_Tick({
            $script:tickCount++
            $label.Text = "Tick: $($script:tickCount) Cursor: $([System.Windows.Forms.Cursor]::Position.X),$([System.Windows.Forms.Cursor]::Position.Y)"
            if (Test-Path '\(stopPath)') {
                $timer.Stop()
                $form.Close()
            }
        })
        $form.Add_Shown({
            $form.Activate()
            $textBox.Focus() | Out-Null
            $timer.Start()
            [IO.File]::WriteAllText('\(readyPath)', 'READY', [Text.UTF8Encoding]::new($false))
        })
        [System.Windows.Forms.Application]::Run($form)
        """

        try writeWindowsFile(remotePath: psPath, data: Data(uiScript.utf8))
        _ = try runSSH("schtasks /Create /TN \"\(taskName)\" /TR \"powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File \\\"\(psPath)\\\"\" /SC ONCE /ST 00:00 /F /IT")
        _ = try runSSH("schtasks /Run /TN \"\(taskName)\"")

        defer {
            _ = try? runSSH("powershell -NoProfile -Command \"New-Item -ItemType File -Force '\(stopPath)' | Out-Null; Start-Sleep -Milliseconds 400\" & schtasks /Delete /TN \"\(taskName)\" /F >nul 2>&1 & powershell -NoProfile -Command \"Remove-Item -Force -ErrorAction SilentlyContinue '\(psPath)','\(readyPath)','\(logPath)','\(textPath)','\(stopPath)'\"")
        }

        // Wait for WinForms window to be shown and focused.
        let readyDeadline = Date().addingTimeInterval(15)
        var isReady = false
        while Date() < readyDeadline {
            let status = try runSSH("powershell -NoProfile -Command \"if (Test-Path '\(readyPath)') { 'READY' } else { 'WAIT' }\"")
            if status.contains("READY") {
                isReady = true
                break
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        XCTAssertTrue(isReady, "Interactive WinForms QA target did not become ready")

        // 1) Mouse Move verification
        session.sendNativePointer(buttonMask: [], x: 220, y: 490)
        try await Task.sleep(nanoseconds: 350_000_000)
        let cursorPos = try await runInteractivePowerShell("""
        Add-Type -AssemblyName System.Windows.Forms
        $p = [System.Windows.Forms.Cursor]::Position
        "$($p.X),$($p.Y)"
        """)
        XCTAssertTrue(cursorPos.contains("220,490"), "Expected cursor at 220,490, got \(cursorPos)")

        // 2) Mouse Click on Button (button bounds on screen: x=120..380, y=440..560)
        session.sendNativePointer(buttonMask: [.left], x: 220, y: 490)
        try await Task.sleep(nanoseconds: 80_000_000)
        session.sendNativePointer(buttonMask: [], x: 220, y: 490)
        try await Task.sleep(nanoseconds: 400_000_000)

        let clickLog = try runSSH("powershell -NoProfile -Command \"if (Test-Path '\(logPath)') { Get-Content -Raw '\(logPath)' }\"")
        XCTAssertTrue(clickLog.contains("CLICK"), "Expected mouse click to register on Windows button, log: \(clickLog)")

        // 3) Click inside TextBox (screen x=120..980, y=120..420) and test Scroll Wheel
        session.sendNativePointer(buttonMask: [.left], x: 400, y: 240)
        try await Task.sleep(nanoseconds: 80_000_000)
        session.sendNativePointer(buttonMask: [], x: 400, y: 240)
        try await Task.sleep(nanoseconds: 200_000_000)

        session.sendNativePointer(buttonMask: [.scrollDown], x: 400, y: 240)
        try await Task.sleep(nanoseconds: 150_000_000)
        session.sendNativePointer(buttonMask: [.scrollUp], x: 400, y: 240)
        try await Task.sleep(nanoseconds: 400_000_000)

        let wheelLog = try runSSH("powershell -NoProfile -Command \"if (Test-Path '\(logPath)') { Get-Content -Raw '\(logPath)' }\"")
        XCTAssertTrue(wheelLog.contains("WHEEL:"), "Expected scroll wheel events on Windows, log: \(wheelLog)")

        // 4) Keyboard typing, Backspace, sendTextString, Return, Quick Snippet, Ctrl+A
        session.sendCharacter("a")
        try await Task.sleep(nanoseconds: 120_000_000)
        session.sendCharacter("b")
        try await Task.sleep(nanoseconds: 120_000_000)
        session.sendCharacter("c")
        try await Task.sleep(nanoseconds: 150_000_000)
        session.sendKeyTap(MacKeyMap.backspace)
        try await Task.sleep(nanoseconds: 200_000_000)
        session.sendTextString("XY")
        try await Task.sleep(nanoseconds: 200_000_000)
        session.sendKeyTap(MacKeyMap.return)
        try await Task.sleep(nanoseconds: 200_000_000)
        session.executeQuickSnippet(QuickSnippet(title: "QA Snippet", content: "SNIPPET_OK", appendReturn: true))
        try await Task.sleep(nanoseconds: 500_000_000)

        let typedText = try runSSH("powershell -NoProfile -Command \"if (Test-Path '\(textPath)') { Get-Content -Raw '\(textPath)' }\"")
        XCTAssertTrue(typedText.contains("abXY"), "Expected typed + backspaced + sendTextString result 'abXY', got: \(typedText)")
        XCTAssertTrue(typedText.contains("SNIPPET_OK"), "Expected QuickSnippet 'SNIPPET_OK', got: \(typedText)")

        // Ctrl+A + Backspace clears TextBox
        session.sendCommandShortcut("a")
        try await Task.sleep(nanoseconds: 150_000_000)
        session.sendKeyTap(MacKeyMap.backspace)
        try await Task.sleep(nanoseconds: 400_000_000)

        let clearedText = try runSSH("powershell -NoProfile -Command \"if (Test-Path '\(textPath)') { Get-Content -Raw '\(textPath)' }\"")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(clearedText, "", "Expected Ctrl+A + Backspace to clear TextBox, got: \(clearedText)")

        // 5) Observe Only mode blocks input while keeping live frames, toggling back restores input
        let framesWhileObserve = LockedBox<Int>(0)
        let frameSub = session.frameUpdates.sink {
            framesWhileObserve.withValue { $0 += 1 }
        }
        defer { frameSub.cancel() }

        let clicksBeforeObserve = wheelLog.components(separatedBy: "CLICK").count - 1
        session.isObserveOnly = true
        session.sendNativePointer(buttonMask: [.left], x: 220, y: 490)
        try await Task.sleep(nanoseconds: 80_000_000)
        session.sendNativePointer(buttonMask: [], x: 220, y: 490)
        session.sendTextString("BLOCKED_INPUT")
        try await Task.sleep(nanoseconds: 1_200_000_000)

        XCTAssertGreaterThan(framesWhileObserve.value, 0, "Expected live frames to continue arriving while isObserveOnly == true")

        let logDuringObserve = try runSSH("powershell -NoProfile -Command \"if (Test-Path '\(logPath)') { Get-Content -Raw '\(logPath)' }\"")
        let clicksDuringObserve = logDuringObserve.components(separatedBy: "CLICK").count - 1
        XCTAssertEqual(clicksDuringObserve, clicksBeforeObserve, "Observe Only must block remote clicks")

        let textDuringObserve = try runSSH("powershell -NoProfile -Command \"if (Test-Path '\(textPath)') { Get-Content -Raw '\(textPath)' }\"")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertFalse(textDuringObserve.contains("BLOCKED_INPUT"), "Observe Only must block remote keyboard input")

        // Toggle back and verify input restored
        session.isObserveOnly = false
        session.sendNativePointer(buttonMask: [.left], x: 400, y: 240)
        try await Task.sleep(nanoseconds: 80_000_000)
        session.sendNativePointer(buttonMask: [], x: 400, y: 240)
        try await Task.sleep(nanoseconds: 150_000_000)
        session.sendTextString("RESTORED_OK")
        try await Task.sleep(nanoseconds: 500_000_000)

        let textAfterRestore = try runSSH("powershell -NoProfile -Command \"if (Test-Path '\(textPath)') { Get-Content -Raw '\(textPath)' }\"")
        XCTAssertTrue(textAfterRestore.contains("RESTORED_OK"), "Expected input restored after disabling Observe Only, got: \(textAfterRestore)")

        await disconnectAndSettle(session)
    }

    // MARK: - 4. Clipboard Text

    @MainActor
    func test09_Clipboard_TextBidirectional() async throws {
        let localClipboard = LockedBox<String?>("initial")
        let device = makeRDPDevice()
        let session = SessionViewModel(
            device: device,
            password: targetPassword,
            isTemporary: true,
            clipboardWriter: { text in localClipboard.value = text },
            clipboardReader: { localClipboard.value }
        )
        try await connectSession(session)

        // Mac -> Windows (sendCutText / sendLocalClipboardToRemote)
        let macToWinText = "AetherQA_MacToWin_\(UUID().uuidString)"
        localClipboard.value = macToWinText
        session.sendLocalClipboardToRemote()
        try await Task.sleep(nanoseconds: 800_000_000)

        let winClipboard = try await runInteractivePowerShell("Get-Clipboard -Raw")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(winClipboard, macToWinText, "Expected Windows clipboard to receive Mac text")

        // Windows -> Mac (onClipboardReceived)
        let winToMacText = "AetherQA_WinToMac_\(UUID().uuidString)"
        _ = try await runInteractivePowerShell("Set-Clipboard -Value '\(winToMacText)'")

        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            if session.lastReceivedClipboardText?.trimmingCharacters(in: .whitespacesAndNewlines) == winToMacText {
                break
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        XCTAssertEqual(
            session.lastReceivedClipboardText?.trimmingCharacters(in: .whitespacesAndNewlines),
            winToMacText,
            "Expected Mac onClipboardReceived to receive Windows clipboard text"
        )
        XCTAssertEqual(
            localClipboard.value?.trimmingCharacters(in: .whitespacesAndNewlines),
            winToMacText
        )

        await disconnectAndSettle(session)
    }

    // MARK: - 5. Clipboard File Transfer

    @MainActor
    func test10_Clipboard_FileTransferMacToWindows() async throws {
        let payload = Data((0..<(128 * 1024)).map { UInt8($0 % 251) })
        let localTempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AetherUploadQA_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: localTempDir) }

        let fileName = "aether_mac_upload_\(UUID().uuidString.prefix(8)).bin"
        let localFileURL = localTempDir.appendingPathComponent(fileName)
        try payload.write(to: localFileURL)

        let device = makeRDPDevice(desktopWidth: 1280, desktopHeight: 720)
        let session = SessionViewModel(
            device: device,
            password: targetPassword,
            isTemporary: true,
            clipboardWriter: { _ in },
            clipboardReader: { nil },
            clipboardFilesWriter: { _ in },
            clipboardFilesReader: { nil }
        )
        try await connectSession(session)

        let winTemp = try ensureWindowsTempDir()
        let winPasteDir = "\(winTemp)\\aether_qa_paste_\(UUID().uuidString.prefix(8))"
        let taskName = "AetherQA_Explorer_\(UUID().uuidString.prefix(8))"
        _ = try runSSH("powershell -NoProfile -Command \"New-Item -ItemType Directory -Force '\(winPasteDir)' | Out-Null\"")
        defer {
            _ = try? runSSH("schtasks /Delete /TN \"\(taskName)\" /F >nul 2>&1 & powershell -NoProfile -Command \"Get-Process explorer -ErrorAction SilentlyContinue | Out-Null; Remove-Item -Recurse -Force -ErrorAction SilentlyContinue '\(winPasteDir)'\"")
        }

        // Open an Explorer window on the paste destination folder in the interactive session and bring it to foreground.
        _ = try await runInteractivePowerShell("""
        Start-Process explorer.exe -ArgumentList '\(winPasteDir)'
        Start-Sleep -Milliseconds 1500
        $wshell = New-Object -ComObject WScript.Shell
        $wshell.AppActivate((Split-Path -Leaf '\(winPasteDir)')) | Out-Null
        """)

        let ackExpectation = expectation(description: "Windows acknowledged FormatList for uploaded file")
        let uploadProgressMax = LockedBox<UInt64>(0)
        session.rdpClient?.onFileUploadProgress = { name, offset, _ in
            if name == fileName {
                uploadProgressMax.withValue { $0 = max($0, offset) }
            }
        }

        let published = session.publishFilesToRDP(urls: [localFileURL], notify: true) {
            ackExpectation.fulfill()
        }
        XCTAssertTrue(published, "publishFilesToRDP should succeed when connected")
        await fulfillment(of: [ackExpectation], timeout: 10)

        // Click inside the Explorer window center and paste via Ctrl+V
        session.sendNativePointer(buttonMask: [.left], x: 640, y: 360)
        try await Task.sleep(nanoseconds: 80_000_000)
        session.sendNativePointer(buttonMask: [], x: 640, y: 360)
        try await Task.sleep(nanoseconds: 250_000_000)

        session.rdpClient?.sendKeyEvent(down: true, keySym: MacKeyMap.controlLeft)
        session.rdpClient?.sendKeyEvent(down: true, keySym: MacKeyMap.keySym(for: "v")!)
        session.rdpClient?.sendKeyEvent(down: false, keySym: MacKeyMap.keySym(for: "v")!)
        session.rdpClient?.sendKeyEvent(down: false, keySym: MacKeyMap.controlLeft)

        let expectedHash = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let winFile = "\(winPasteDir)\\\(fileName)"
        var matchedHash = false
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            let check = try runSSH("powershell -NoProfile -Command \"if (Test-Path '\(winFile)') { $item = Get-Item '\(winFile)'; if ($item.Length -eq \(payload.count)) { (Get-FileHash -Algorithm SHA256 '\(winFile)').Hash.ToLower() } else { 'SIZE:' + $item.Length } } else { 'MISSING' }\"")
            let trimmed = check.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == expectedHash {
                matchedHash = true
                break
            }
            try await Task.sleep(nanoseconds: 350_000_000)
        }
        XCTAssertTrue(matchedHash, "Expected uploaded file \(fileName) pasted on Windows with exact SHA256 \(expectedHash)")
        XCTAssertGreaterThan(uploadProgressMax.value, 0, "Expected upload progress callback during Mac->Windows file transfer")

        // Close the Explorer window we opened
        _ = try? await runInteractivePowerShell("""
        $shell = New-Object -ComObject Shell.Application
        foreach ($w in $shell.Windows()) {
            if ($w.LocationURL -like "*\(winPasteDir.replacingOccurrences(of: "\\", with: "/"))*") {
                $w.Quit()
            }
        }
        """)

        await disconnectAndSettle(session)
    }

    func test11_Clipboard_FileTransferWindowsToMacAndCancel() async throws {
        let client = RDPClient(
            host: targetHost,
            port: targetPort,
            username: targetUsername,
            password: targetPassword
        )
        let connectedExp = expectation(description: "Connected for Windows->Mac file transfer")
        let frameExp = expectation(description: "First frame received")
        frameExp.assertForOverFulfill = false
        client.onStateChanged = { state in
            if state == .connected { connectedExp.fulfill() }
        }
        client.onFrameUpdated = { frameExp.fulfill() }
        client.connect()
        await fulfillment(of: [connectedExp, frameExp], timeout: 25)
        try await Task.sleep(nanoseconds: 1_200_000_000)

        let winTemp = try ensureWindowsTempDir()
        let tag = UUID().uuidString.prefix(8)
        let smallFileName = "aether_win_download_\(tag).bin"
        let smallWinPath = "\(winTemp)\\\(smallFileName)"
        let largeFileName = "aether_win_cancel_\(tag).bin"
        let largeWinPath = "\(winTemp)\\\(largeFileName)"

        defer {
            _ = try? runSSH("powershell -NoProfile -Command \"Remove-Item -Force -ErrorAction SilentlyContinue '\(smallWinPath)','\(largeWinPath)'\"")
        }

        // Create 200 KB deterministic file on Windows (exercises multi-chunk 64KB streaming + progress)
        let payloadSize = 200 * 1024
        let expectedHashOutput = try runSSH("""
        powershell -NoProfile -Command "$bytes = New-Object byte[] \(payloadSize); for ($i = 0; $i -lt $bytes.Length; $i++) { $bytes[$i] = ($i * 7 + 13) % 256 }; [IO.File]::WriteAllBytes('\(smallWinPath)', $bytes); (Get-FileHash -Algorithm SHA256 '\(smallWinPath)').Hash.ToLower()"
        """)
        let expectedSHA256 = expectedHashOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(expectedSHA256.count, 64, "Failed to create Windows source file: \(expectedHashOutput)")

        let advertisedBox = LockedBox<[RDPClipboardFileDescriptorW]>([])
        let advertisedCount = LockedBox<Int>(0)
        let stateHistory = LockedBox<[String]>([])
        let progressEvents = LockedBox<[(UInt64, UInt64)]>([])
        let receivedURLs = LockedBox<[URL]>([])
        let downloadFailedCount = LockedBox<Int>(0)
        let advertisedExp = expectation(description: "Remote files advertised")
        advertisedExp.assertForOverFulfill = false
        let completedExp = expectation(description: "Windows->Mac clipboard file downloaded")

        client.onStateChanged = { state in
            stateHistory.withValue { $0.append("\(state)") }
        }
        client.onRemoteFilesAdvertised = { descriptors in
            advertisedBox.value = descriptors
            advertisedCount.withValue { $0 += 1 }
            advertisedExp.fulfill()
        }
        client.onFileDownloadProgress = { _, offset, total in
            progressEvents.withValue { $0.append((offset, total)) }
        }
        client.onClipboardFilesReceived = { urls in
            receivedURLs.value = urls
            completedExp.fulfill()
        }
        client.onClipboardFilesDownloadFailed = {
            downloadFailedCount.withValue { $0 += 1 }
        }

        let clipInfo = try await runInteractivePowerShell("""
        Add-Type -AssemblyName System.Windows.Forms
        $shell = New-Object -ComObject Shell.Application
        $folder = $shell.NameSpace('\(winTemp)')
        $item = $folder.ParseName('\(smallFileName)')
        if ($item) {
            $item.InvokeVerb('copy')
            Start-Sleep -Milliseconds 600
        }
        $formats1 = ([System.Windows.Forms.Clipboard]::GetDataObject().GetFormats() -join ',')
        if (-not $formats1.Contains('FileDrop')) {
            $sc = New-Object System.Collections.Specialized.StringCollection
            $sc.Add('\(smallWinPath)') | Out-Null
            [System.Windows.Forms.Clipboard]::SetFileDropList($sc)
            Start-Sleep -Milliseconds 400
        }
        $formats2 = ([System.Windows.Forms.Clipboard]::GetDataObject().GetFormats() -join ',')
        "FORMATS1=$formats1;FORMATS2=$formats2"
        """)
        let deadline1 = Date().addingTimeInterval(15)
        while Date() < deadline1 {
            if !receivedURLs.value.isEmpty || downloadFailedCount.value > 0 { break }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        if advertisedBox.value.isEmpty {
            // Try Explorer Ctrl+C in the interactive session as an alternative trigger
            _ = try? await runInteractivePowerShell("Start-Process explorer.exe -ArgumentList '/select,\(smallWinPath)'; Start-Sleep -Milliseconds 1200")
            client.sendKeyEvent(down: true, keySym: MacKeyMap.controlLeft)
            client.sendKeyEvent(down: true, keySym: MacKeyMap.keySym(for: "c")!)
            client.sendKeyEvent(down: false, keySym: MacKeyMap.keySym(for: "c")!)
            client.sendKeyEvent(down: false, keySym: MacKeyMap.controlLeft)
            let deadline2 = Date().addingTimeInterval(8)
            while Date() < deadline2 {
                if !receivedURLs.value.isEmpty { break }
                try await Task.sleep(nanoseconds: 200_000_000)
            }
            _ = try? await runInteractivePowerShell("""
            $shell = New-Object -ComObject Shell.Application
            foreach ($w in $shell.Windows()) { if ($w.LocationURL -like "*Temp*") { $w.Quit() } }
            """)
        }
        if advertisedBox.value.isEmpty {
            XCTFail("Remote files were not advertised (\(clipInfo))")
        }
        await fulfillment(of: [advertisedExp, completedExp], timeout: 5)

        XCTAssertEqual(advertisedBox.value.first?.fileName, smallFileName)
        XCTAssertGreaterThanOrEqual(progressEvents.value.count, 2, "Expected chunked download progress callbacks")
        XCTAssertEqual(progressEvents.value.last?.0, UInt64(payloadSize))
        XCTAssertEqual(progressEvents.value.last?.1, UInt64(payloadSize))

        let descSummary = advertisedBox.value.map { "(\($0.fileName), size=\($0.fileSize), flags=0x\(String($0.flags, radix: 16)), attr=0x\(String($0.fileAttributes, radix: 16)))" }.joined(separator: "; ")
        if receivedURLs.value.isEmpty {
            let rdpLogs = await MainActor.run {
                AppLogger.shared.entries.filter { $0.category == "RDP" }.suffix(40).map(\.fullLine).joined(separator: "\n")
            }
            XCTFail("Expected downloaded local URL from Windows->Mac clipboard transfer. downloadFailedCount=\(downloadFailedCount.value), progressCount=\(progressEvents.value.count), advertised=[\(descSummary)], stateHistory=\(stateHistory.value), clipInfo=\(clipInfo)\nRDP logs:\n\(rdpLogs)")
            await disconnectAndSettle(client)
            return
        }
        guard let downloadedURL = receivedURLs.value.first else {
            await disconnectAndSettle(client)
            return
        }
        defer { try? FileManager.default.removeItem(at: downloadedURL.deletingLastPathComponent()) }

        let downloadedData = try Data(contentsOf: downloadedURL)
        let downloadedSHA256 = SHA256.hash(data: downloadedData).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(downloadedData.count, payloadSize)
        XCTAssertEqual(downloadedSHA256, expectedSHA256, "Downloaded file bytes must match Windows source exactly")

        // Cancellation test: 16 MB file on Windows, cancel as soon as first progress/advertised arrives
        let bigSize = 16 * 1024 * 1024
        _ = try runSSH("powershell -NoProfile -Command \"$fs = [IO.File]::Create('\(largeWinPath)'); $fs.SetLength(\(bigSize)); $fs.Close()\"")

        let cancelAdvertisedExp = expectation(description: "Large file advertised for cancel test")
        cancelAdvertisedExp.assertForOverFulfill = false
        let cancelFailedExp = expectation(description: "Download failure callback fired after cancel")
        cancelFailedExp.assertForOverFulfill = false
        let unexpectedComplete = LockedBox<Bool>(false)
        let didCancel = LockedBox<Bool>(false)

        client.onRemoteFilesAdvertised = { _ in
            cancelAdvertisedExp.fulfill()
        }
        client.onFileDownloadProgress = { _, _, _ in
            let shouldCancel = didCancel.withValue { flag -> Bool in
                if !flag { flag = true; return true }
                return false
            }
            if shouldCancel {
                client.cancelFileDownload()
            }
        }
        client.onClipboardFilesDownloadFailed = {
            cancelFailedExp.fulfill()
        }
        client.onClipboardFilesReceived = { urls in
            unexpectedComplete.value = true
            for url in urls {
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            }
        }

        _ = try await runInteractivePowerShell("""
        Add-Type -AssemblyName System.Windows.Forms
        $sc = New-Object System.Collections.Specialized.StringCollection
        $sc.Add('\(largeWinPath)') | Out-Null
        [System.Windows.Forms.Clipboard]::SetFileDropList($sc)
        Start-Sleep -Milliseconds 300
        """)
        await fulfillment(of: [cancelAdvertisedExp, cancelFailedExp], timeout: 25)
        XCTAssertFalse(unexpectedComplete.value, "Cancelled download must not report completion")

        await disconnectAndSettle(client)
    }

    // MARK: - 6. Shared Folder / Drive Redirection (RDPDR)

    @MainActor
    func test12_RDPDR_SharedFolderReadWriteAndReadOnly() async throws {
        let localShareDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AetherShareQA_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: localShareDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: localShareDir) }

        let seedFile = localShareDir.appendingPathComponent("from_mac.txt")
        try Data("Hello from Mac RDPDR".utf8).write(to: seedFile)

        // 1) Read-write shared folder
        let rwDevice = makeRDPDevice(
            sharedDirectoryPath: localShareDir.path,
            sharedDirectoryReadOnly: false
        )
        let rwSession = SessionViewModel(device: rwDevice, password: targetPassword, isTemporary: true)
        try await connectSession(rwSession)

        let rwProbe = try await runInteractivePowerShell("""
        $ErrorActionPreference = 'Continue'
        $net = (net use 2>&1 | Out-String)
        $netView = (net view \\\\tsclient 2>&1 | Out-String)
        $drives = (Get-PSDrive -PSProvider FileSystem | Select-Object Name, Root, DisplayRoot | Out-String)
        $hasAether = Test-Path "\\\\tsclient\\AETHER\\from_mac.txt"
        "HAS_AETHER=$hasAether`nNET:`n$net`nNET_VIEW:`n$netView`nDRIVES:`n$drives"
        """)

        let hasTSClient = rwProbe.contains("HAS_AETHER=True") || rwProbe.lowercased().contains("tsclient\\aether")
        guard hasTSClient else {
            let rdpdrLogs = await MainActor.run {
                AppLogger.shared.entries.filter { $0.category == "RDP" }.suffix(40).map(\.fullLine).joined(separator: "\n")
            }
            await disconnectAndSettle(rwSession)
            XCTFail("RDPDR sharedDirectoryPath is not visible under \\\\tsclient\\AETHER in Windows session. Probe output:\n\(rwProbe)\nRDP logs:\n\(rdpdrLogs)")
            return
        }

        // Verify full filesystem ops when readOnly == false: listing, subdir creation, create/write/read/rename/delete.
        let rwCheck = try await runInteractivePowerShell("""
        $root = "\\\\tsclient\\AETHER"
        if (-not (Test-Path "$root\\from_mac.txt")) {
            $shares = (net view \\\\tsclient 2>$null | Select-String 'Disk' | ForEach-Object { ($_ -split '\\s+')[0] })
            if (-not $shares) { throw "No tsclient Disk shares found" }
            $root = "\\\\tsclient\\$($shares[0])"
        }
        $listBefore = ((Get-ChildItem -Name $root) -join ',')
        $readText = Get-Content -Raw "$root\\from_mac.txt"
        New-Item -ItemType Directory -Path "$root\\win_subdir" | Out-Null
        Set-Content -Path "$root\\win_subdir\\nested.txt" -Value "NestedWin" -NoNewline
        $nestedRead = Get-Content -Raw "$root\\win_subdir\\nested.txt"
        Set-Content -Path "$root\\from_win_rw.txt" -Value "WrittenFromWindows" -NoNewline
        $rwRead = Get-Content -Raw "$root\\from_win_rw.txt"
        Rename-Item -Path "$root\\from_win_rw.txt" -NewName "from_win_renamed.txt"
        $listAfter = ((Get-ChildItem -Name $root) -join ',')
        $renamedRead = Get-Content -Raw "$root\\from_win_renamed.txt"
        Remove-Item -Path "$root\\from_win_renamed.txt" -Force
        Remove-Item -Path "$root\\win_subdir" -Recurse -Force
        $listCleaned = ((Get-ChildItem -Name $root) -join ',')
        "LIST_BEFORE=$listBefore`nREAD=$readText`nNESTED=$nestedRead`nRW_READ=$rwRead`nRENAMED=$renamedRead`nLIST_AFTER=$listAfter`nLIST_CLEANED=$listCleaned"
        """)
        if rwCheck.hasPrefix("ERROR:") {
            let rdpLogs = await MainActor.run {
                AppLogger.shared.entries.filter { $0.category == "RDP" }.suffix(60).map(\.fullLine).joined(separator: "\n")
            }
            XCTFail("RDPDR RW filesystem ops failed: \(rwCheck)\nrwProbe:\n\(rwProbe)\nRDP logs:\n\(rdpLogs)")
        } else {
            XCTAssertTrue(rwCheck.contains("LIST_BEFORE=from_mac.txt"), "Expected directory listing of from_mac.txt, got: \(rwCheck)")
            XCTAssertTrue(rwCheck.contains("READ=Hello from Mac RDPDR"), "Expected to read Mac file via \\\\tsclient\\, got: \(rwCheck)")
            XCTAssertTrue(rwCheck.contains("NESTED=NestedWin"), "Expected nested subdir file read via \\\\tsclient\\, got: \(rwCheck)")
            XCTAssertTrue(rwCheck.contains("RW_READ=WrittenFromWindows"), "Expected written file read via \\\\tsclient\\, got: \(rwCheck)")
            XCTAssertTrue(rwCheck.contains("RENAMED=WrittenFromWindows"), "Expected renamed file read via \\\\tsclient\\, got: \(rwCheck)")
            XCTAssertTrue(rwCheck.contains("win_subdir") && rwCheck.contains("from_win_renamed.txt"), "Expected subdir and renamed file in directory listing, got: \(rwCheck)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: localShareDir.appendingPathComponent("from_win_rw.txt").path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: localShareDir.appendingPathComponent("from_win_renamed.txt").path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: localShareDir.appendingPathComponent("win_subdir").path))
        }

        await disconnectAndSettle(rwSession)

        // Seed a Mac subdir before read-only check as well
        let macROSubdir = localShareDir.appendingPathComponent("mac_ro_subdir", isDirectory: true)
        try FileManager.default.createDirectory(at: macROSubdir, withIntermediateDirectories: true)

        // 2) Read-only shared folder: listing/read succeed, create/write/mkdir/rename/delete all rejected
        let roDevice = makeRDPDevice(
            sharedDirectoryPath: localShareDir.path,
            sharedDirectoryReadOnly: true
        )
        let roSession = SessionViewModel(device: roDevice, password: targetPassword, isTemporary: true)
        try await connectSession(roSession)

        let roCheck = try await runInteractivePowerShell("""
        $root = "\\\\tsclient\\AETHER"
        if (-not (Test-Path "$root\\from_mac.txt")) {
            $shares = (net view \\\\tsclient 2>$null | Select-String 'Disk' | ForEach-Object { ($_ -split '\\s+')[0] })
            $root = "\\\\tsclient\\$($shares[0])"
        }
        $listItems = ((Get-ChildItem -Name $root | Sort-Object) -join ',')
        $readText = Get-Content -Raw "$root\\from_mac.txt"
        $writeBlocked = $false
        try {
            [IO.File]::WriteAllText("$root\\blocked_ro.txt", "ShouldFail")
        } catch {
            $writeBlocked = $true
        }
        $mkdirBlocked = $false
        try {
            New-Item -ItemType Directory -Path "$root\\blocked_dir" -ErrorAction Stop | Out-Null
        } catch {
            $mkdirBlocked = $true
        }
        $renameBlocked = $false
        try {
            Rename-Item -Path "$root\\from_mac.txt" -NewName "renamed_ro.txt" -ErrorAction Stop
        } catch {
            $renameBlocked = $true
        }
        $deleteBlocked = $false
        try {
            Remove-Item -Path "$root\\from_mac.txt" -Force -ErrorAction Stop
        } catch {
            $deleteBlocked = $true
        }
        "LIST=$listItems`nREAD=$readText`nWRITE_BLOCKED=$writeBlocked`nMKDIR_BLOCKED=$mkdirBlocked`nRENAME_BLOCKED=$renameBlocked`nDELETE_BLOCKED=$deleteBlocked"
        """)
        XCTAssertTrue(roCheck.contains("from_mac.txt") && roCheck.contains("mac_ro_subdir"), "Expected RO directory listing, got: \(roCheck)")
        XCTAssertTrue(roCheck.contains("READ=Hello from Mac RDPDR"), "Expected read in read-only share, got: \(roCheck)")
        XCTAssertTrue(roCheck.contains("WRITE_BLOCKED=True"), "Expected write blocked in read-only share, got: \(roCheck)")
        XCTAssertTrue(roCheck.contains("MKDIR_BLOCKED=True"), "Expected mkdir blocked in read-only share, got: \(roCheck)")
        XCTAssertTrue(roCheck.contains("RENAME_BLOCKED=True"), "Expected rename blocked in read-only share, got: \(roCheck)")
        XCTAssertTrue(roCheck.contains("DELETE_BLOCKED=True"), "Expected delete blocked in read-only share, got: \(roCheck)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: localShareDir.appendingPathComponent("blocked_ro.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: localShareDir.appendingPathComponent("blocked_dir").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: localShareDir.appendingPathComponent("renamed_ro.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: seedFile.path))

        await disconnectAndSettle(roSession)
    }

    // MARK: - 7. Remote Audio (RDPSND)

    @MainActor
    func test13_Audio_RDPSNDSamplesAndMuteAndDisable() async throws {
        let device = makeRDPDevice(remoteAudioEnabled: true)
        let session = SessionViewModel(device: device, password: targetPassword, isTemporary: true)

        let sampleCount = LockedBox<Int>(0)
        let totalAudioBytes = LockedBox<Int>(0)
        let originalAudioHandler = session.rdpClient?.onAudioSampleReceived
        session.rdpClient?.onAudioSampleReceived = { sample in
            sampleCount.withValue { $0 += 1 }
            totalAudioBytes.withValue { $0 += sample.data.count }
            originalAudioHandler?(sample)
        }

        try await connectSession(session)

        let winTemp = try ensureWindowsTempDir()
        let wavPath = "\(winTemp)\\aether_qa_tone_\(UUID().uuidString.prefix(8)).wav"
        defer {
            _ = try? runSSH("powershell -NoProfile -Command \"Remove-Item -Force -ErrorAction SilentlyContinue '\(wavPath)'\"")
        }

        // Synthesize a 1-second 48kHz stereo 16-bit PCM WAV and play it inside the interactive session
        let playResult = try await runInteractivePowerShell("""
        $sampleRate = 48000
        $channels = 2
        $bits = 16
        $seconds = 1
        $numSamples = $sampleRate * $seconds
        $dataSize = $numSamples * $channels * ($bits / 8)
        $ms = New-Object IO.MemoryStream
        $bw = New-Object IO.BinaryWriter($ms)
        $bw.Write([Text.Encoding]::ASCII.GetBytes('RIFF'))
        $bw.Write([int](36 + $dataSize))
        $bw.Write([Text.Encoding]::ASCII.GetBytes('WAVE'))
        $bw.Write([Text.Encoding]::ASCII.GetBytes('fmt '))
        $bw.Write([int]16)
        $bw.Write([int16]1)
        $bw.Write([int16]$channels)
        $bw.Write([int]$sampleRate)
        $bw.Write([int]($sampleRate * $channels * ($bits / 8)))
        $bw.Write([int16]($channels * ($bits / 8)))
        $bw.Write([int16]$bits)
        $bw.Write([Text.Encoding]::ASCII.GetBytes('data'))
        $bw.Write([int]$dataSize)
        for ($i = 0; $i -lt $numSamples; $i++) {
            $val = [int16]([Math]::Sin(2.0 * [Math]::PI * 440.0 * $i / $sampleRate) * 12000)
            $bw.Write($val)
            $bw.Write($val)
        }
        $bw.Flush()
        [IO.File]::WriteAllBytes('\(wavPath)', $ms.ToArray())
        $player = New-Object System.Media.SoundPlayer('\(wavPath)')
        $player.PlaySync()
        "PLAYED"
        """, timeoutSeconds: 20)
        XCTAssertTrue(playResult.contains("PLAYED"), "WAV playback failed on Windows: \(playResult)")

        // Wait briefly for trailing RDPSND PDUs
        let audioDeadline = Date().addingTimeInterval(5)
        while Date() < audioDeadline && sampleCount.value == 0 {
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        XCTAssertGreaterThan(sampleCount.value, 0, "Expected RDPSND PCM audio samples on Mac when remoteAudioEnabled == true")
        XCTAssertGreaterThan(totalAudioBytes.value, 0, "Expected non-empty RDPSND PCM sample bytes")

        // Mute / unmute toggle
        XCTAssertFalse(session.isRemoteAudioMuted)
        session.toggleRemoteAudioMute()
        XCTAssertTrue(session.isRemoteAudioMuted)
        session.toggleRemoteAudioMute()
        XCTAssertFalse(session.isRemoteAudioMuted)

        await disconnectAndSettle(session)

        // Disabled audio mode: remoteAudioEnabled = false
        let mutedDevice = makeRDPDevice(remoteAudioEnabled: false)
        let mutedSession = SessionViewModel(device: mutedDevice, password: targetPassword, isTemporary: true)
        XCTAssertFalse(mutedSession.isRemoteAudioEnabled)
        XCTAssertEqual(mutedSession.rdpClient?.audioEnabled, false)

        let disabledSampleCount = LockedBox<Int>(0)
        mutedSession.rdpClient?.onAudioSampleReceived = { _ in
            disabledSampleCount.withValue { $0 += 1 }
        }
        try await connectSession(mutedSession)

        _ = try await runInteractivePowerShell("""
        $player = New-Object System.Media.SoundPlayer('\(wavPath)')
        $player.PlaySync()
        "PLAYED_DISABLED"
        """, timeoutSeconds: 20)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(disabledSampleCount.value, 0, "Expected no audio samples when remoteAudioEnabled == false")

        await disconnectAndSettle(mutedSession)
    }

    // MARK: - 8. SSH Tunnel + RDP

    @MainActor
    func test14_SSHTunnel_RDPOverSSHViaSessionViewModel() async throws {
        guard let sshServer = SSHServerAddress(host: targetHost, port: targetSSHPort),
              let sshSettings = SSHConnectionSettings(
                  server: sshServer,
                  username: targetUsername,
                  authentication: .password,
                  remoteHost: "127.0.0.1"
              ) else {
            XCTFail("Failed to construct SSHConnectionSettings")
            return
        }

        let trustDefaultsSuite = "com.aetherqa.sshtrust.\(UUID().uuidString)"
        let trustDefaults = UserDefaults(suiteName: trustDefaultsSuite)!
        defer { trustDefaults.removePersistentDomain(forName: trustDefaultsSuite) }
        let trustStore = SSHHostTrustStore(defaults: trustDefaults)

        let device = makeRDPDevice(
            name: "RDP over SSH QA",
            host: "127.0.0.1",
            port: targetPort,
            ssh: sshSettings
        )
        let session = SessionViewModel(
            device: device,
            password: targetPassword,
            isTemporary: true,
            sshTrust: trustStore,
            initialSSHPassword: targetPassword
        )
        defer { Task { @MainActor in session.requestDisconnect() } }

        // Automatically approve TOFU SSH host prompt after willSet completes.
        let promptSub = session.$sshPrompt.sink { prompt in
            guard let prompt, case .host = prompt.kind else { return }
            Task { @MainActor in
                session.approveSSHHost(promptID: prompt.id)
            }
        }
        defer { promptSub.cancel() }

        session.startSession()
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if session.hasReceivedFirstFrame && session.sessionState == .connected {
                break
            }
            if case .failed = session.sessionState {
                break
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }

        if session.sessionState != .connected || !session.hasReceivedFirstFrame {
            // Diagnostic probe: verify whether SSHForwardingTunnel itself works with RDPClient directly
            let directTunnel = SSHForwardingTunnel()
            var directTunnelResult = "untested"
            do {
                let localPort = try await directTunnel.start(
                    settings: sshSettings,
                    password: targetPassword,
                    remotePort: targetPort,
                    trust: trustStore
                ) { _, _ in true }
                let directClient = RDPClient(host: "127.0.0.1", port: localPort, username: targetUsername, password: targetPassword)
                let directFrameExp = expectation(description: "Direct SSHForwardingTunnel + RDPClient frame")
                directFrameExp.assertForOverFulfill = false
                directClient.onFrameUpdated = { directFrameExp.fulfill() }
                directClient.connect()
                await fulfillment(of: [directFrameExp], timeout: 15)
                directTunnelResult = "direct SSHForwardingTunnel + RDPClient SUCCEEDED on 127.0.0.1:\(localPort) (state=\(directClient.state))"
                await disconnectAndSettle(directClient)
            } catch {
                directTunnelResult = "direct SSHForwardingTunnel failed: \(error)"
            }
            await directTunnel.stop()
            await disconnectAndSettle(session)
            XCTFail("SessionViewModel SSH Tunnel + RDP failed (state=\(session.sessionState), hasReceivedFirstFrame=\(session.hasReceivedFirstFrame)). \(directTunnelResult)")
            return
        }

        XCTAssertEqual(session.sessionState, .connected)
        XCTAssertTrue(session.hasReceivedFirstFrame)
        await disconnectAndSettle(session)
    }

    // MARK: - 9. Lifecycle

    @MainActor
    func test15_Lifecycle_ReconnectCleanDisconnectAndConnectionHistory() async throws {
        // Snapshot ConnectionHistoryStore.shared UserDefaults state so we leave zero leftover test entries
        let defaults = UserDefaults.standard
        let historyKey = ConnectionHistoryStore.storageKey
        let previousHistoryObject = defaults.object(forKey: historyKey)
        defer {
            if let previousHistoryObject {
                defaults.set(previousHistoryObject, forKey: historyKey)
            } else {
                defaults.removeObject(forKey: historyKey)
            }
            ConnectionHistoryStore.shared.load()
        }

        let storeSuite = "com.aetherqa.devicestore.\(UUID().uuidString)"
        let storeDefaults = UserDefaults(suiteName: storeSuite)!
        defer { storeDefaults.removePersistentDomain(forName: storeSuite) }
        let tempDeviceStore = DeviceStore(userDefaults: storeDefaults)

        let device = makeRDPDevice(name: "Lifecycle QA Device")
        tempDeviceStore.addDevice(device)

        let session = SessionViewModel(
            device: device,
            password: targetPassword,
            isTemporary: false,
            deviceStore: tempDeviceStore
        )

        // 1) Initial connect
        try await connectSession(session)
        XCTAssertEqual(session.sessionState, .connected)
        XCTAssertTrue(session.hasReceivedFirstFrame)

        let activeEntries = ConnectionHistoryStore.shared.entries(for: device.id)
        XCTAssertEqual(activeEntries.count, 1)
        XCTAssertEqual(activeEntries.first?.outcome, .active)

        // 2) Reconnect
        session.reconnectSession()
        let reconnectDeadline = Date().addingTimeInterval(25)
        while Date() < reconnectDeadline {
            if session.hasReceivedFirstFrame && session.sessionState == .connected {
                break
            }
            if case .failed(let msg) = session.sessionState {
                XCTFail("reconnectSession() failed: \(msg)")
                break
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual(session.sessionState, .connected)
        XCTAssertTrue(session.hasReceivedFirstFrame)

        // 3) Clean requestDisconnect() & Connection History completed
        await disconnectAndSettle(session)
        XCTAssertEqual(session.sessionState, .disconnected)

        let finishedEntries = ConnectionHistoryStore.shared.entries(for: device.id)
        XCTAssertEqual(finishedEntries.count, 1)
        XCTAssertEqual(finishedEntries.first?.outcome, .completed)
        XCTAssertNotNil(finishedEntries.first?.endedAt)
    }

    // MARK: - 10. Edge-Case Input, Remote Cursors, Shortcuts & Disconnect Flush

    @MainActor
    func test16_Input_CursorShapesStickyModifiersShortcutsHScrollMediaKeys() async throws {
        let device = makeRDPDevice(desktopWidth: 1280, desktopHeight: 720)
        let session = SessionViewModel(device: device, password: targetPassword, isTemporary: true)

        let receivedCursors = LockedBox<[RFBRemoteCursor]>([])
        let cursorSub = session.cursorUpdates.sink { cursor in
            guard let cursor, !cursor.isHidden else { return }
            receivedCursors.withValue { $0.append(cursor) }
        }
        defer { cursorSub.cancel() }

        try await connectSession(session)

        let tempDir = try ensureWindowsTempDir()
        let tag = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10)
        let taskName = "AetherQA_EdgeUI_\(tag)"
        let psPath = "\(tempDir)\\aether_qa_edge_\(tag).ps1"
        let readyPath = "\(tempDir)\\aether_qa_edge_\(tag).ready"
        let logPath = "\(tempDir)\\aether_qa_edge_\(tag).log"
        let textPath = "\(tempDir)\\aether_qa_edge_\(tag).txt"
        let stopPath = "\(tempDir)\\aether_qa_edge_\(tag).stop"

        let uiScript = """
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing
        Add-Type -ReferencedAssemblies System.Windows.Forms @"
        using System;
        using System.IO;
        using System.Windows.Forms;
        public class AetherHWheelFilter : IMessageFilter {
            private readonly string _logPath;
            public AetherHWheelFilter(string logPath) { _logPath = logPath; }
            public bool PreFilterMessage(ref Message m) {
                if (m.Msg == 0x020E) {
                    int delta = (short)((m.WParam.ToInt64() >> 16) & 0xFFFF);
                    File.AppendAllText(_logPath, "HWHEEL:" + delta + "\\n");
                }
                return false;
            }
        }
        "@

        $form = New-Object System.Windows.Forms.Form
        $form.Text = 'AetherScreens QA Edge Input'
        $form.FormBorderStyle = 'None'
        $form.StartPosition = 'Manual'
        $form.Location = New-Object System.Drawing.Point(100, 100)
        $form.Size = New-Object System.Drawing.Size(900, 520)
        $form.TopMost = $true
        $form.Cursor = [System.Windows.Forms.Cursors]::Arrow

        $textBox = New-Object System.Windows.Forms.RichTextBox
        $textBox.Multiline = $true
        $textBox.WordWrap = $false
        $textBox.ScrollBars = 'Both'
        $textBox.Location = New-Object System.Drawing.Point(20, 20)
        $textBox.Size = New-Object System.Drawing.Size(860, 260)
        $textBox.Cursor = [System.Windows.Forms.Cursors]::IBeam
        $form.Controls.Add($textBox)

        $button = New-Object System.Windows.Forms.Button
        $button.Text = 'ArrowTarget'
        $button.Location = New-Object System.Drawing.Point(20, 300)
        $button.Size = New-Object System.Drawing.Size(260, 180)
        $button.Cursor = [System.Windows.Forms.Cursors]::Arrow
        $form.Controls.Add($button)

        $textBox.Add_TextChanged({
            [IO.File]::WriteAllText('\(textPath)', $textBox.Text, [Text.UTF8Encoding]::new($false))
        })

        $filter = New-Object AetherHWheelFilter('\(logPath)')
        [System.Windows.Forms.Application]::AddMessageFilter($filter)

        $timer = New-Object System.Windows.Forms.Timer
        $timer.Interval = 200
        $timer.Add_Tick({
            if (Test-Path '\(stopPath)') {
                $timer.Stop()
                $form.Close()
            }
        })
        $form.Add_Shown({
            $form.Activate()
            $textBox.Focus() | Out-Null
            $timer.Start()
            [IO.File]::WriteAllText('\(readyPath)', 'READY', [Text.UTF8Encoding]::new($false))
        })
        [System.Windows.Forms.Application]::Run($form)
        """

        try writeWindowsFile(remotePath: psPath, data: Data(uiScript.utf8))
        _ = try runSSH("schtasks /Create /TN \"\(taskName)\" /TR \"powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File \\\"\(psPath)\\\"\" /SC ONCE /ST 00:00 /F /IT")
        _ = try runSSH("schtasks /Run /TN \"\(taskName)\"")

        var formClosed = false
        func closeEdgeForm() {
            guard !formClosed else { return }
            formClosed = true
            _ = try? runSSH("powershell -NoProfile -Command \"New-Item -ItemType File -Force '\(stopPath)' | Out-Null; Start-Sleep -Milliseconds 400\" & schtasks /Delete /TN \"\(taskName)\" /F >nul 2>&1 & powershell -NoProfile -Command \"Remove-Item -Force -ErrorAction SilentlyContinue '\(psPath)','\(readyPath)','\(logPath)','\(textPath)','\(stopPath)'\"")
        }
        defer { closeEdgeForm() }

        let readyDeadline = Date().addingTimeInterval(15)
        var isReady = false
        while Date() < readyDeadline {
            let status = try runSSH("powershell -NoProfile -Command \"if (Test-Path '\(readyPath)') { 'READY' } else { 'WAIT' }\"")
            if status.contains("READY") {
                isReady = true
                break
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        XCTAssertTrue(isReady, "Interactive WinForms edge QA target did not become ready")

        // 1) Remote Cursor shapes: Arrow button vs I-Beam RichTextBox
        // Form is at (100,100). Button is (120..380, 400..580). RichTextBox is (120..980, 120..380).
        session.sendNativePointer(buttonMask: [], x: 240, y: 480)
        try await Task.sleep(nanoseconds: 600_000_000)
        let arrowSnapshot = receivedCursors.value.last

        session.sendNativePointer(buttonMask: [], x: 400, y: 240)
        let cursorDeadline = Date().addingTimeInterval(4)
        while Date() < cursorDeadline {
            if let latest = receivedCursors.value.last, latest != arrowSnapshot {
                break
            }
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        let iBeamSnapshot = receivedCursors.value.last

        session.sendNativePointer(buttonMask: [], x: 240, y: 480)
        try await Task.sleep(nanoseconds: 500_000_000)

        var distinctCursors: [RFBRemoteCursor] = []
        for cursor in receivedCursors.value where !distinctCursors.contains(cursor) {
            distinctCursors.append(cursor)
        }
        XCTAssertGreaterThanOrEqual(distinctCursors.count, 2, "Expected distinct remote cursor shapes via onCursorReceived (Arrow vs I-Beam)")
        if let arrowSnapshot, let iBeamSnapshot {
            XCTAssertNotEqual(arrowSnapshot, iBeamSnapshot, "Expected I-Beam cursor over text box to differ from Arrow cursor over button")
            XCTAssertNotNil(iBeamSnapshot.makeCGImage())
            XCTAssertNotNil(arrowSnapshot.makeCGImage())
        }

        // 2) Horizontal scroll (scrollLeft / scrollRight)
        session.sendNativePointer(buttonMask: [.left], x: 400, y: 240)
        try await Task.sleep(nanoseconds: 80_000_000)
        session.sendNativePointer(buttonMask: [], x: 400, y: 240)
        try await Task.sleep(nanoseconds: 150_000_000)

        session.sendNativePointer(buttonMask: [.scrollLeft], x: 400, y: 240)
        try await Task.sleep(nanoseconds: 150_000_000)
        session.sendNativePointer(buttonMask: [.scrollRight], x: 400, y: 240)
        try await Task.sleep(nanoseconds: 400_000_000)

        let hWheelLog = try runSSH("powershell -NoProfile -Command \"if (Test-Path '\(logPath)') { Get-Content -Raw '\(logPath)' }\"")
        XCTAssertTrue(hWheelLog.contains("HWHEEL:-120"), "Expected scrollLeft WM_MOUSEHWHEEL (-120) on Windows, log: \(hWheelLog)")
        XCTAssertTrue(hWheelLog.contains("HWHEEL:120"), "Expected scrollRight WM_MOUSEHWHEEL (120) on Windows, log: \(hWheelLog)")

        // 3) Sticky modifiers: single-use auto-release & double-tap lock
        XCTAssertEqual(session.shiftState, .inactive)
        session.cycleShift()
        XCTAssertEqual(session.shiftState, .activeOnce)
        session.sendCharacter("a")
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(session.shiftState, .inactive, "Single-use sticky Shift should auto-release after key tap")

        session.sendCharacter("b")
        try await Task.sleep(nanoseconds: 150_000_000)

        session.cycleShift()
        XCTAssertEqual(session.shiftState, .activeOnce)
        session.cycleShift()
        XCTAssertEqual(session.shiftState, .locked)
        session.sendCharacter("c")
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(session.shiftState, .locked, "Locked sticky Shift should remain locked after first key")
        session.sendCharacter("d")
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(session.shiftState, .locked, "Locked sticky Shift should remain locked after second key")
        session.cycleShift()
        XCTAssertEqual(session.shiftState, .inactive)
        session.sendCharacter("e")
        try await Task.sleep(nanoseconds: 300_000_000)

        let stickyText = try runSSH("powershell -NoProfile -Command \"if (Test-Path '\(textPath)') { Get-Content -Raw '\(textPath)' }\"")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(stickyText, "AbCDe", "Expected sticky Shift single-use + double-tap lock sequence 'AbCDe', got: \(stickyText)")

        // 4) Media key dispatch without errors
        for mediaKey: MacKeyMap.RemoteSystemKey in [.volumeUp, .volumeDown, .volumeMute, .mediaPlayPause, .mediaNextTrack, .mediaPreviousTrack, .volumeMute] {
            session.executeRemoteSystemKey(mediaKey)
            try await Task.sleep(nanoseconds: 60_000_000)
        }
        XCTAssertEqual(session.sessionState, .connected, "Media keys must dispatch cleanly without dropping session")

        // Close WinForms target before testing desktop Windows shortcuts (Win+R / Win+E)
        closeEdgeForm()
        try await Task.sleep(nanoseconds: 500_000_000)

        // 5) Windows shortcut Win+R opens Run dialog, then Escape dismisses it
        session.executeWindowsShortcut(.runDialog)
        // Give Explorer time to present the Run dialog before launching PowerShell so powershell.exe does not race for focus.
        try await Task.sleep(nanoseconds: 1_000_000_000)
        var runDialogDetected = false
        var lastVisibleDialogs = ""
        let runDeadline = Date().addingTimeInterval(6)
        while Date() < runDeadline {
            let probe = try await runInteractivePowerShell("""
            Add-Type @"
            using System;
            using System.Collections.Generic;
            using System.Runtime.InteropServices;
            using System.Text;
            public static class AetherRunProbe {
                public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
                [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
                [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
                [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder text, int count);
                [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr hWnd, StringBuilder cls, int count);
                public static string ListDialogs() {
                    var found = new List<string>();
                    EnumWindows((hWnd, lParam) => {
                        if (!IsWindowVisible(hWnd)) return true;
                        var cb = new StringBuilder(256);
                        var tb = new StringBuilder(256);
                        GetClassName(hWnd, cb, 256);
                        GetWindowText(hWnd, tb, 256);
                        string cls = cb.ToString();
                        string title = tb.ToString();
                        if (cls == "#32770") found.Add(cls + "|" + title);
                        return true;
                    }, IntPtr.Zero);
                    return string.Join(";", found);
                }
            }
            "@
            [AetherRunProbe]::ListDialogs()
            """)
            lastVisibleDialogs = probe.trimmingCharacters(in: .whitespacesAndNewlines)
            if lastVisibleDialogs.contains("#32770|Run") || lastVisibleDialogs.contains("#32770|运行") {
                runDialogDetected = true
                break
            }
            try await Task.sleep(nanoseconds: 350_000_000)
        }
        XCTAssertTrue(runDialogDetected, "Expected Win+R shortcut to open Windows Run (#32770) dialog, visible #32770: \(lastVisibleDialogs)")
        session.sendKeyTap(MacKeyMap.escape)
        try await Task.sleep(nanoseconds: 350_000_000)

        // 6) Windows shortcut Win+E opens a new File Explorer window, then close only that window
        let beforeExplorerOut = try await runInteractivePowerShell("""
        $shell = New-Object -ComObject Shell.Application
        @($shell.Windows() | ForEach-Object { $_.HWND }) -join ','
        """)
        let beforeHWNDs = Set(
            beforeExplorerOut
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: ",")
                .map(String.init)
        )

        session.executeWindowsShortcut(.fileExplorer)
        var newExplorerHWND: String?
        let explorerDeadline = Date().addingTimeInterval(8)
        while Date() < explorerDeadline {
            let afterOut = try await runInteractivePowerShell("""
            $shell = New-Object -ComObject Shell.Application
            @($shell.Windows() | ForEach-Object { $_.HWND }) -join ','
            """)
            let afterHWNDs = afterOut
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: ",")
                .map(String.init)
                .filter { !$0.isEmpty }
            if let added = afterHWNDs.first(where: { !beforeHWNDs.contains($0) }) {
                newExplorerHWND = added
                break
            }
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        XCTAssertNotNil(newExplorerHWND, "Expected Win+E shortcut to open a new File Explorer window")
        if let hwnd = newExplorerHWND {
            _ = try? await runInteractivePowerShell("""
            $shell = New-Object -ComObject Shell.Application
            foreach ($w in $shell.Windows()) {
                if ("$($w.HWND)" -eq '\(hwnd)') { $w.Quit() }
            }
            """)
        }

        await disconnectAndSettle(session)
    }

    @MainActor
    func test17_Lifecycle_DisconnectActionFlush() async throws {
        let defaults = UserDefaults.standard
        let historyKey = ConnectionHistoryStore.storageKey
        let previousHistoryObject = defaults.object(forKey: historyKey)
        defer {
            if let previousHistoryObject {
                defaults.set(previousHistoryObject, forKey: historyKey)
            } else {
                defaults.removeObject(forKey: historyKey)
            }
            ConnectionHistoryStore.shared.load()
        }

        let storeSuite = "com.aetherqa.disconnectflush.\(UUID().uuidString)"
        let storeDefaults = UserDefaults(suiteName: storeSuite)!
        defer { storeDefaults.removePersistentDomain(forName: storeSuite) }
        let tempDeviceStore = DeviceStore(userDefaults: storeDefaults)

        // 1) DisconnectAction.none completes cleanly
        let deviceNone = makeRDPDevice(name: "Disconnect None QA")
        tempDeviceStore.addDevice(deviceNone)
        DisconnectActionStore.shared.save(.none, for: deviceNone.id)
        defer { DisconnectActionStore.shared.remove(for: deviceNone.id) }

        let sessionNone = SessionViewModel(
            device: deviceNone,
            password: targetPassword,
            isTemporary: false,
            deviceStore: tempDeviceStore
        )
        try await connectSession(sessionNone)
        sessionNone.requestDisconnect()

        let noneDeadline = Date().addingTimeInterval(5)
        while Date() < noneDeadline && sessionNone.sessionState != .disconnected {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual(sessionNone.sessionState, .disconnected, "requestDisconnect() with .none must transition cleanly to .disconnected")
        try await Task.sleep(nanoseconds: 1_000_000_000)

        // 2) DisconnectAction.controlAltDelete flushes sequence and completes cleanly
        let deviceCAD = makeRDPDevice(name: "Disconnect CAD QA")
        tempDeviceStore.addDevice(deviceCAD)
        DisconnectActionStore.shared.save(.controlAltDelete, for: deviceCAD.id)
        defer { DisconnectActionStore.shared.remove(for: deviceCAD.id) }

        let sessionCAD = SessionViewModel(
            device: deviceCAD,
            password: targetPassword,
            isTemporary: false,
            deviceStore: tempDeviceStore
        )
        try await connectSession(sessionCAD)
        sessionCAD.requestDisconnect()

        let cadDeadline = Date().addingTimeInterval(5)
        while Date() < cadDeadline && sessionCAD.sessionState != .disconnected {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual(sessionCAD.sessionState, .disconnected, "requestDisconnect() with .controlAltDelete must flush action and transition cleanly to .disconnected")
        try await Task.sleep(nanoseconds: 1_000_000_000)
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T

    init(_ value: T) {
        self.storage = value
    }

    var value: T {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            storage = newValue
        }
    }

    @discardableResult
    func withValue<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&storage)
    }
}
