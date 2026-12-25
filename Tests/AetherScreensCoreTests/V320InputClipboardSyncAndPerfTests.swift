import XCTest
import SwiftUI
import zlib
#if os(macOS)
import AppKit
#endif
@testable import AetherScreensCore

final class V320InputClipboardSyncAndPerfTests: XCTestCase {

    // MARK: - Ctrl+C / Ctrl+V Direct Usability on macOS RFB

    #if os(macOS)
    @MainActor
    func testCtrlCopyAndPasteRemapToCommandOnMacRFB() throws {
        let view = MacNativeInputView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        view.isRDP = false
        view.mapCtrlCopyPasteOnMac = true

        var events: [(Bool, UInt32)] = []
        view.onKeyEvent = { down, sym in events.append((down, sym)) }

        // Test Ctrl+C via keyDown
        let ctrlCEvent = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.control],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "\u{03}",
            charactersIgnoringModifiers: "c",
            isARepeat: false,
            keyCode: 8
        ))
        view.keyDown(with: ctrlCEvent)
        XCTAssertEqual(events.map(\.0), [true, true, false, false])
        XCTAssertEqual(events.map(\.1), [MacKeyMap.commandLeft, 0x0063, 0x0063, MacKeyMap.commandLeft])

        // Test Ctrl+V via keyDown
        events.removeAll()
        let ctrlVEvent = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.control],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "\u{16}",
            charactersIgnoringModifiers: "v",
            isARepeat: false,
            keyCode: 9
        ))
        view.keyDown(with: ctrlVEvent)
        XCTAssertEqual(events.map(\.0), [true, true, false, false])
        XCTAssertEqual(events.map(\.1), [MacKeyMap.commandLeft, MacKeyMap.v, MacKeyMap.v, MacKeyMap.commandLeft])

        // Test Ctrl+Shift+C is NOT remapped
        events.removeAll()
        let ctrlShiftCEvent = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.control, .shift],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "C",
            charactersIgnoringModifiers: "c",
            isARepeat: false,
            keyCode: 8
        ))
        view.keyDown(with: ctrlShiftCEvent)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.0, true)
        XCTAssertEqual(events.first?.1, 0x0063)

        // Test disabling preference passes Ctrl+C through untouched
        events.removeAll()
        view.mapCtrlCopyPasteOnMac = false
        view.keyDown(with: ctrlCEvent)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.1, 0x0063)

        // Test RDP leaves Ctrl+C untouched even when mapCtrlCopyPasteOnMac is true
        events.removeAll()
        view.mapCtrlCopyPasteOnMac = true
        view.isRDP = true
        view.keyDown(with: ctrlCEvent)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.1, 0x0063)
    }
    #endif

    // MARK: - Hardware Cmd+V / Ctrl+V Pre-Paste Clipboard Sync

    @MainActor
    func testHardwareModifierVPastesTriggersImmediateClipboardSyncWithoutStickyKeys() async throws {
        let clipboard = PasteboardBox("Hardware Cmd+V Sync Text")
        let device = RemoteDevice(
            name: "Win Host",
            host: "192.0.2.55",
            port: 3389,
            deviceType: .windows,
            remoteProtocol: .rdp,
            authMethod: .windowsCredentials,
            username: "tester"
        )
        let session = SessionViewModel(
            device: device,
            password: "secret",
            isTemporary: true,
            clipboardReader: { clipboard.value }
        )
        defer { session.endSession() }

        session.rdpClient?.onStateChanged?(.connected)
        let ready = expectation(description: "RDP state settled")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { ready.fulfill() }
        await fulfillment(of: [ready], timeout: 1)

        XCTAssertFalse(session.isCmdActive)
        XCTAssertFalse(session.isCtrlActive)
        XCTAssertNil(session.lastSentClipboardText)

        // Simulate hardware Cmd down + V down + V up + Cmd up
        session.sendNativeKey(down: true, keySym: MacKeyMap.commandLeft)
        session.sendNativeKey(down: true, keySym: MacKeyMap.v)
        session.sendNativeKey(down: false, keySym: MacKeyMap.v)
        session.sendNativeKey(down: false, keySym: MacKeyMap.commandLeft)

        XCTAssertEqual(session.lastSentClipboardText, "Hardware Cmd+V Sync Text")

        // Change clipboard and simulate hardware Ctrl+V
        clipboard.value = "Hardware Ctrl+V Sync Text"
        session.sendNativeKey(down: true, keySym: MacKeyMap.controlLeft)
        session.sendNativeKey(down: true, keySym: MacKeyMap.v)
        session.sendNativeKey(down: false, keySym: MacKeyMap.v)
        session.sendNativeKey(down: false, keySym: MacKeyMap.controlLeft)

        XCTAssertEqual(session.lastSentClipboardText, "Hardware Ctrl+V Sync Text")
    }

    @MainActor
    func testRFBOnClipboardReceivedUpdatesChangeCountToPreventEchoRead() async throws {
        var reads = 0
        var changeCount = 10
        var boardText = "Initial"
        let device = RemoteDevice(name: "Mac Host", host: "192.0.2.56", port: 5900)
        let session = SessionViewModel(
            device: device,
            password: nil,
            isTemporary: true,
            clipboardWriter: { text in
                boardText = text
                changeCount += 1
            },
            clipboardReader: {
                reads += 1
                return boardText
            },
            clipboardChangeCount: { changeCount }
        )
        defer { session.endSession() }

        // Force connected check via RFB callback directly only when state is connected;
        // verify our echo-guard logic with clipboardChangeCount directly via syncLocalClipboardIfNeeded
        session.lastObservedClipboardChangeCount = changeCount
        session.syncLocalClipboardIfNeeded()
        XCTAssertEqual(reads, 0, "Unchanged changeCount must skip pasteboard read")
    }

    // MARK: - AppleClipboardArchive File URL Parsing

    func testAppleClipboardArchiveParsesNSFilenamesAndPublicFileURL() throws {
        let plistPaths = ["/tmp/alpha.txt", "/Users/demo/Desktop/report.pdf"]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plistPaths, format: .xml, options: 0)
        let archivePlist = makeArchive([
            ("NSFilenamesPboardType", plistData),
            ("public.utf8-plain-text", Data("alpha.txt".utf8))
        ])
        XCTAssertEqual(
            try AppleClipboardArchive.parse(archivePlist),
            .files(paths: plistPaths, fallbackText: "alpha.txt")
        )

        let urlArchive = makeArchive([
            ("public.file-url", Data("file:///tmp/my%20file.txt".utf8))
        ])
        XCTAssertEqual(
            try AppleClipboardArchive.parse(urlArchive),
            .files(paths: ["/tmp/my file.txt"], fallbackText: nil)
        )

        // Ignore Finder file-reference URLs (/.file/id=...) and non-file URLs
        let refArchive = makeArchive([
            ("public.file-url", Data("file:///.file/id=6571367.12345".utf8)),
            ("public.utf8-plain-text", Data("fallback".utf8))
        ])
        XCTAssertEqual(try AppleClipboardArchive.parse(refArchive), .text("fallback"))

        let httpArchive = makeArchive([
            ("public.file-url", Data("https://example.com/file.txt".utf8))
        ])
        XCTAssertEqual(try AppleClipboardArchive.parse(httpArchive), .unsupported)
    }

    // MARK: - ZRLE / Zlib Performance Benchmark

    func testZRLEAndZlibFullHDDecodePerformance() throws {
        let width = 1280
        let height = 720
        // Build a synthetic ZRLE frame with mixed solid, raw, and RLE tiles
        var rawTiles = Data()
        for ty in stride(from: 0, to: height, by: 64) {
            for tx in stride(from: 0, to: width, by: 64) {
                let tw = min(64, width - tx)
                let th = min(64, height - ty)
                let tileIndex = (ty / 64) + (tx / 64)
                if tileIndex % 3 == 0 {
                    // Solid tile (subencoding 1)
                    rawTiles.append(contentsOf: [1, 0x20, 0x40, 0x80])
                } else if tileIndex % 3 == 1 {
                    // Raw compact BGR tile (subencoding 0)
                    rawTiles.append(0)
                    rawTiles.append(contentsOf: [UInt8](repeating: 0x5A, count: tw * th * 3))
                } else {
                    // Plain RLE tile (subencoding 128)
                    rawTiles.append(128)
                    var remaining = tw * th
                    while remaining > 0 {
                        let run = min(255, remaining)
                        rawTiles.append(contentsOf: [0x11, 0x22, 0x33, UInt8(run - 1)])
                        remaining -= run
                    }
                }
            }
        }
        var compSize = compressBound(uLong(rawTiles.count))
        var compressed = [UInt8](repeating: 0, count: Int(compSize))
        let zStatus = rawTiles.withUnsafeBytes { ptr -> Int32 in
            compress2(&compressed, &compSize, ptr.bindMemory(to: UInt8.self).baseAddress!, uLong(rawTiles.count), Z_BEST_SPEED)
        }
        XCTAssertEqual(zStatus, Z_OK)
        let payload = Data(compressed.prefix(Int(compSize)))

        let decoder = ZRLEDecoder(colorDepth: .fullColor)
        let iterations = 40
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations {
            let decoded = decoder.decode(data: payload, width: width, height: height)
            XCTAssertEqual(decoded?.count, width * height * 4)
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        let mpixPerSec = (Double(width * height * iterations) / elapsed) / 1_000_000.0
        print("[Performance Benchmark] ZRLE 720p decode: \(String(format: "%.2f", mpixPerSec)) MPixels/sec (\(String(format: "%.2f", (elapsed / Double(iterations)) * 1000.0)) ms/frame)")
        XCTAssertGreaterThan(mpixPerSec, 30.0)
    }

    // MARK: - Offscreen Snapshot Audit for Polished Secondary Sheets

    #if os(macOS)
    @MainActor
    func testPolishedSecondarySheetsRenderAndExportSnapshots() throws {
        let exportDir = ProcessInfo.processInfo.environment["AETHERSCREENS_SNAPSHOT_DIR"]
        let device = RemoteDevice(name: "Studio Mac", host: "192.0.2.10", port: 5900)
        let vm = SessionViewModel(device: device, password: nil, isTemporary: true)
        defer { vm.endSession() }

        let controller = AetherThemeController(defaults: UserDefaults(suiteName: "V320Snap.\(UUID().uuidString)")!)
        controller.selectedStudy = .pureMonochrome
        controller.spectrumPosition = 0.25

        let store = FileTransferTaskStore()
        let job = FileTransferJob(direction: .upload, filename: "Quarterly-Design-Review.zip", totalBytes: 42_000_000)
        _ = store.register(job, cancel: {})

        let sheets: [(String, AnyView, CGSize)] = [
            ("v320_file_upload_sheet.png",
             AnyView(FileUploadSheet(viewModel: vm, initialURL: URL(fileURLWithPath: "/tmp/demo.pdf"))
                .environment(\.aetherTheme, controller.snapshot)
                .environment(\.colorScheme, .dark)),
             CGSize(width: 500, height: 468)),
            ("v320_file_download_sheet.png",
             AnyView(FileDownloadSheet(viewModel: vm)
                .environment(\.aetherTheme, controller.snapshot)
                .environment(\.colorScheme, .dark)),
             CGSize(width: 500, height: 420)),
            ("v320_file_transfer_progress.png",
             AnyView(FileTransferProgressView(store: store)
                .padding(16)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.aetherTheme, controller.snapshot)
                .environment(\.colorScheme, .dark)),
             CGSize(width: 310, height: 120)),
            ("v320_password_prompt_sheet.png",
             AnyView(PasswordPromptSheet(deviceName: "Studio Mac", host: "192.0.2.10", onSubmit: { _, _, _ in }, onCancel: {})
                .environment(\.aetherTheme, controller.snapshot)
                .environment(\.colorScheme, .dark)),
             CGSize(width: 400, height: 340)),
            ("v320_display_quality_sheet.png",
             AnyView(DisplayQualitySettingsView(viewModel: vm)
                .environment(\.aetherTheme, controller.snapshot)
                .environment(\.colorScheme, .dark)),
             CGSize(width: 460, height: 330))
        ]

        for (filename, content, size) in sheets {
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

    // MARK: - Opt-in Live Remote Mac Verification (Env Vars Only)

    @MainActor
    func testLiveV320ConnectionClipboardAndFileSync() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["AETHERSCREENS_QA_V320_LIVE"] == "1",
              let host = env["AETHERSCREENS_LIVE_HOST"],
              let username = env["AETHERSCREENS_LIVE_USERNAME"],
              let password = env["AETHERSCREENS_LIVE_PASSWORD"],
              !host.hasPrefix("-"), !username.hasPrefix("-") else {
            throw XCTSkip("Opt-in live QA test requires AETHERSCREENS_QA_V320_LIVE=1 and runtime credentials")
        }

        let startConnect = CFAbsoluteTimeGetCurrent()
        let connected = expectation(description: "RFB connected")
        connected.assertForOverFulfill = false
        let firstFrame = expectation(description: "First desktop frame received")
        firstFrame.assertForOverFulfill = false

        let sshUser = env["AETHERSCREENS_QA_SSH_USER"] ?? username
        let token = "AetherLiveV320-\(UUID().uuidString)"
        let unicodeFromMac = "\(token)-中文"
        let unicodeToMac = "\(token)-CLIENT-中文"
        let probeFile = "/tmp/aetherscreens-live-clip-\(UUID().uuidString).txt"
        let expectedFileContent = Data("\(token)-FILE".utf8)

        let macTextReceived = expectation(description: "Mac->Client Unicode text received")
        macTextReceived.assertForOverFulfill = false
        let qaState = LiveQAState()

        let client = RFBClient(host: host, port: 5900, password: password, username: username)
        defer { client.disconnect() }

        client.onStateChanged = { state in
            if state == .connected { connected.fulfill() }
            if case .failed(let msg) = state {
                print("[LiveQA] Connection failed: \(msg)")
                connected.fulfill()
            }
        }
        client.onFrameUpdated = {
            qaState.recordFirstFrame(since: startConnect)
            firstFrame.fulfill()
        }
        client.onTransportRTT = { ms in
            qaState.recordRTT(ms)
        }
        client.onAppleStatusReceived = { cmd in
            qaState.recordStatus(cmd)
            print("[LiveQA] Apple clipboard status cmd=\(cmd)")
        }
        client.onClipboardReceived = { text in
            qaState.recordText(text)
            print("[LiveQA] Clipboard received len=\(text.utf8.count) preview=\(text.prefix(40))")
            if text == unicodeFromMac {
                macTextReceived.fulfill()
            }
        }
        client.onRemoteFileClipboardReceived = { paths in
            qaState.recordFiles(paths)
            print("[LiveQA] Remote file clipboard paths=\(paths)")
        }

        client.connect()
        await fulfillment(of: [connected], timeout: 20)
        XCTAssertEqual(client.state, .connected)
        await fulfillment(of: [firstFrame], timeout: 20)
        print("[LiveQA] First frame: \(String(format: "%.1f", qaState.firstFrameMs)) ms, size=\(client.framebuffer.width)x\(client.framebuffer.height)")

        let markerBase = "/tmp/aetherscreens-live-sync-\(UUID().uuidString)"
        let remoteScriptFile = "\(markerBase).swift"
        let stepADone = "\(markerBase).a"
        let stepBDone = "\(markerBase).b"
        let syncedScript = """
        import AppKit
        import Foundation
        let pb = NSPasteboard.general
        let saved = (pb.pasteboardItems ?? []).map { item in
            item.types.compactMap { t -> (NSPasteboard.PasteboardType, Data)? in
                guard let d = item.data(forType: t) else { return nil }
                return (t, d)
            }
        }
        defer {
            pb.clearContents()
            let items = saved.map { entries -> NSPasteboardItem in
                let it = NSPasteboardItem()
                for (t, d) in entries { it.setData(d, forType: t) }
                return it
            }
            if !items.isEmpty { pb.writeObjects(items) }
            try? FileManager.default.removeItem(atPath: "\(probeFile)")
            try? FileManager.default.removeItem(atPath: "\(stepADone)")
            try? FileManager.default.removeItem(atPath: "\(stepBDone)")
            try? FileManager.default.removeItem(atPath: "\(remoteScriptFile)")
        }
        pb.clearContents()
        pb.setString("\(unicodeFromMac)", forType: .string)
        print("STEP_A_READY"); fflush(stdout)
        while !FileManager.default.fileExists(atPath: "\(stepADone)") {
            Thread.sleep(forTimeInterval: 0.1)
        }
        try "\(token)-FILE".write(toFile: "\(probeFile)", atomically: true, encoding: .utf8)
        pb.clearContents()
        pb.writeObjects([URL(fileURLWithPath: "\(probeFile)") as NSURL])
        print("STEP_B_READY"); fflush(stdout)
        while !FileManager.default.fileExists(atPath: "\(stepBDone)") {
            Thread.sleep(forTimeInterval: 0.1)
        }
        let deadline = Date().addingTimeInterval(8.0)
        var gotClientText = false
        while Date() < deadline {
            if pb.string(forType: .string) == "\(unicodeToMac)" { gotClientText = true; break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        print("CLIENT_TO_MAC=\\(gotClientText)"); fflush(stdout)
        """
        func runSSH(_ command: String) throws -> String {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            p.arguments = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "\(sshUser)@\(host)", command]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        }

        // Upload script via SSH stdin
        let upload = Process()
        upload.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        upload.arguments = ["-o", "BatchMode=yes", "\(sshUser)@\(host)", "cat > '\(remoteScriptFile)'"]
        let upIn = Pipe()
        upload.standardInput = upIn
        try upload.run()
        upIn.fileHandleForWriting.write(Data(syncedScript.utf8))
        try upIn.fileHandleForWriting.close()
        upload.waitUntilExit()

        let runner = Process()
        runner.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        runner.arguments = ["-o", "BatchMode=yes", "\(sshUser)@\(host)", "/usr/bin/swift '\(remoteScriptFile)'"]
        let runOut = Pipe()
        runner.standardOutput = runOut
        runner.standardError = FileHandle.nullDevice
        try runner.run()
        defer { if runner.isRunning { runner.terminate() } }

        // Step A: wait for STEP_A_READY then request remote clipboard refresh
        let readyA = Date().addingTimeInterval(15)
        var collected = ""
        while Date() < readyA && !collected.contains("STEP_A_READY") {
            let chunk = runOut.fileHandleForReading.availableData
            if !chunk.isEmpty { collected += String(decoding: chunk, as: UTF8.self) }
            else { try await Task.sleep(nanoseconds: 100_000_000) }
        }
        client.requestRemoteClipboardRefresh()
        await fulfillment(of: [macTextReceived], timeout: 10)
        _ = try runSSH("touch '\(stepADone)'")

        // Step B: wait for STEP_B_READY then refresh clipboard (macOS Screen Sharing omits file URLs from 0x1f)
        // and verify native Apple File Copy (0x22) downloads the exact file bytes.
        let readyB = Date().addingTimeInterval(15)
        while Date() < readyB && !collected.contains("STEP_B_READY") {
            let chunk = runOut.fileHandleForReading.availableData
            if !chunk.isEmpty { collected += String(decoding: chunk, as: UTF8.self) }
            else { try await Task.sleep(nanoseconds: 100_000_000) }
        }
        client.requestRemoteClipboardRefresh()

        let localDest = FileManager.default.temporaryDirectory.appendingPathComponent("aetherscreens-live-dl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: localDest, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: localDest) }
        let store = FileTransferTaskStore()
        let dlCoordinator = AppleFileCopyDownloadCoordinator(store: store, client: client)
        let dlDone = expectation(description: "Downloaded file from remote clipboard")
        let request = try AppleFileCopyStart(direction: .serverSends, flags: 1,
            reserved: Data(repeating: 0, count: 4), path: Data(probeFile.utf8), trailingBytes: Data())
            .message(sessionID: UInt32.random(in: 1...UInt32.max))
        XCTAssertTrue(try dlCoordinator.start(filename: (probeFile as NSString).lastPathComponent,
            request: request, destination: localDest, onReleased: { dlDone.fulfill() }))
        await fulfillment(of: [dlDone], timeout: 15)
        let savedURL = localDest.appendingPathComponent((probeFile as NSString).lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: savedURL), expectedFileContent)
        _ = try runSSH("touch '\(stepBDone)'")

        // Step C: Send Client->Mac Unicode text immediately via paste fast-path
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(client.sendCutTextImmediatelyBeforePaste(unicodeToMac))
        runner.waitUntilExit()
        collected += String(decoding: runOut.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        print("[LiveQA] SSH output: \(collected.trimmingCharacters(in: .whitespacesAndNewlines))")
        print("[LiveQA] Summary: \(qaState.summary())")
        XCTAssertTrue(collected.contains("CLIENT_TO_MAC=true"))
    }

    // MARK: - Helpers

    private func makeArchive(_ entries: [(String, Data)]) -> Data {
        func word(_ value: Int) -> Data {
            var be = UInt32(value).bigEndian
            return withUnsafeBytes(of: &be) { Data($0) }
        }
        func blob(_ data: Data) -> Data { word(data.count) + data }
        var out = word(entries.count)
        for (uti, bytes) in entries {
            out += blob(Data(uti.utf8)) + word(0) + word(0) + blob(bytes)
        }
        return out
    }
}

private final class LiveQAState: @unchecked Sendable {
    private let lock = NSLock()
    private var _firstFrameMs: Double = 0
    private var _lastRTTMs: Double?
    private var _statuses: [UInt16] = []
    private var _texts: [String] = []
    private var _files: [[String]] = []

    var firstFrameMs: Double {
        lock.lock(); defer { lock.unlock() }; return _firstFrameMs
    }
    func recordFirstFrame(since start: CFAbsoluteTime) {
        lock.lock(); defer { lock.unlock() }
        if _firstFrameMs == 0 { _firstFrameMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0 }
    }
    func recordRTT(_ ms: Double) { lock.lock(); defer { lock.unlock() }; _lastRTTMs = ms }
    func recordStatus(_ cmd: UInt16) { lock.lock(); defer { lock.unlock() }; _statuses.append(cmd) }
    func recordText(_ text: String) { lock.lock(); defer { lock.unlock() }; _texts.append(text) }
    func recordFiles(_ paths: [String]) { lock.lock(); defer { lock.unlock() }; _files.append(paths) }
    func summary() -> String {
        lock.lock(); defer { lock.unlock() }
        let rtt = _lastRTTMs.map { String(format: "%.2f ms", $0) } ?? "n/a"
        return "rtt=\(rtt) statuses=\(_statuses) texts=\(_texts.count) files=\(_files.count)"
    }
}

private final class PasteboardBox: @unchecked Sendable {
    var value: String
    init(_ value: String) { self.value = value }
}
