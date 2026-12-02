import XCTest
@testable import RDPKit
@testable import AetherScreensCore
import CoreVideo

final class RDPClientSessionTests: XCTestCase {

    func testRDPClientInitialStateAndProperties() {
        let client = RDPClient(host: "192.0.2.50", port: 3389, username: "rdpuser", password: "secretpassword")
        XCTAssertEqual(client.host, "192.0.2.50")
        XCTAssertEqual(client.port, 3389)
        XCTAssertEqual(client.username, "rdpuser")
        XCTAssertEqual(client.password, "secretpassword")
        XCTAssertEqual(client.state, .disconnected)
        XCTAssertNotNil(client.framebuffer)
        XCTAssertEqual(client.framebuffer.width, 1920)
        XCTAssertEqual(client.framebuffer.height, 1080)
    }

    func testRDPClientPublishLocalFilesSafeWhenDisconnected() {
        let client = RDPClient(host: "192.0.2.50", port: 3389, username: "rdpuser", password: "123")
        let file = RDPClipboardLocalFile(fileName: "test.txt", contents: Data("hello".utf8))
        XCTAssertFalse(client.publishLocalFiles([file]))
    }

    func testRemoteDeviceDesktopResolutionCodable() throws {
        let device = RemoteDevice(
            name: "Win11 Workstation",
            host: "192.168.1.50",
            port: 3389,
            deviceType: .windows,
            remoteProtocol: .rdp,
            authMethod: .windowsCredentials,
            username: "admin",
            desktopWidth: 2560,
            desktopHeight: 1440
        )
        let data = try JSONEncoder().encode(device)
        let decoded = try JSONDecoder().decode(RemoteDevice.self, from: data)
        XCTAssertEqual(decoded.desktopWidth, 2560)
        XCTAssertEqual(decoded.desktopHeight, 1440)

        // Backward compatibility: JSON without desktopWidth/desktopHeight decodes nil
        let legacyJSON = """
        {
            "id": "\(UUID().uuidString)",
            "name": "Legacy Box",
            "host": "192.168.1.60",
            "port": 3389,
            "deviceType": "Windows",
            "remoteProtocol": "RDP",
            "isOnline": true,
            "isTailscaleNode": false,
            "isFavorite": false,
            "tags": []
        }
        """.data(using: .utf8)!
        let legacyDecoded = try JSONDecoder().decode(RemoteDevice.self, from: legacyJSON)
        XCTAssertNil(legacyDecoded.desktopWidth)
        XCTAssertNil(legacyDecoded.desktopHeight)
        XCTAssertNil(legacyDecoded.remoteAudioEnabled)
        XCTAssertNil(legacyDecoded.autoFitResolution)
    }

    func testRemoteDeviceAudioAndAutoFitCodable() throws {
        let device = RemoteDevice(
            name: "Win11 Workstation",
            host: "192.168.1.50",
            port: 3389,
            deviceType: .windows,
            remoteProtocol: .rdp,
            authMethod: .windowsCredentials,
            username: "admin",
            desktopWidth: 2560,
            desktopHeight: 1440,
            remoteAudioEnabled: true,
            autoFitResolution: true
        )
        let data = try JSONEncoder().encode(device)
        let decoded = try JSONDecoder().decode(RemoteDevice.self, from: data)
        XCTAssertEqual(decoded.remoteAudioEnabled, true)
        XCTAssertEqual(decoded.autoFitResolution, true)
    }

    func testRDPClientAudioCallbackAndSimulation() throws {
        let client = RDPClient(host: "192.0.2.50", port: 3389, username: "rdpuser", password: "123", audioEnabled: true)
        XCTAssertTrue(client.audioEnabled)

        let box = Box<RDPAudioSample?>(nil)
        client.onAudioSampleReceived = { sample in
            box.value = sample
        }

        let format = try RDPAudioFormat(
            formatTag: RDPAudioFormatTag.pcm,
            channelCount: 2,
            samplesPerSecond: 44100,
            averageBytesPerSecond: 176400,
            blockAlign: 4,
            bitsPerSample: 16
        )
        let sample = RDPAudioSample(
            format: format,
            timestamp: 0,
            blockNo: 0,
            data: Data(repeating: 0x12, count: 64),
            receivedAt: Date()
        )
        client.simulateAudioSampleForTesting(sample)
        XCTAssertEqual(box.value?.data.count, 64)
    }

    func testRDPClientConnectWithoutCredentialsFailsImmediately() {
        let client = RDPClient(host: "192.0.2.50", port: 3389, username: "", password: "")
        client.connect()

        if case .failed(let reason) = client.state {
            XCTAssertTrue(reason.contains("username") || reason.contains("credential") || reason.contains("account"))
        } else {
            XCTFail("Expected .failed state due to missing credentials, got \(client.state)")
        }
    }

    func testRDPClientDisconnectResetsState() {
        let client = RDPClient(host: "192.0.2.50", port: 3389, username: "rdpuser", password: "123")
        client.disconnect()
        XCTAssertEqual(client.state, .disconnected)
    }

    func testRDPClientPointerAndKeyboardEventsDoNotCrashWhenDisconnected() {
        let client = RDPClient(host: "192.0.2.50", port: 3389, username: "rdpuser", password: "123")
        // Should safely no-op when disconnected without crashing
        client.sendPointerEvent(buttonMask: .left, x: 100, y: 100)
        client.sendKeyEvent(down: true, keySym: 0xff0d) // Enter
        client.sendKeyEvent(down: false, keySym: 0xff0d)
        client.sendText("hello")
        XCTAssertEqual(client.state, .disconnected)
    }

    func testRDPClipboardFileDownloaderZeroByteFileAndDirectoryStructure() async throws {
        let downloader = RDPClipboardFileDownloader()
        final class MockSession: RDPClipboardFileRangeRequester, @unchecked Sendable {
            func requestRemoteFileRange(streamID: UInt32, fileIndex: Int32, position: UInt64, requestedByteCount: UInt32) throws {}
        }
        let session = MockSession()

        let dirDesc = RDPClipboardFileDescriptorW(
            flags: RDPClipboardFileDescriptorFlags.attributes | RDPClipboardFileDescriptorFlags.unicode,
            fileAttributes: RDPClipboardFileAttributes.directory,
            fileSize: 0,
            fileName: "MyFolder"
        )
        let fileDesc = RDPClipboardFileDescriptorW(
            flags: RDPClipboardFileDescriptorFlags.attributes | RDPClipboardFileDescriptorFlags.fileSize | RDPClipboardFileDescriptorFlags.unicode,
            fileAttributes: RDPClipboardFileAttributes.archive,
            fileSize: 0,
            fileName: "MyFolder\\empty.txt"
        )

        let exp = expectation(description: "Directory and zero-byte file created")
        let box = Box<[URL]>([])
        downloader.downloadFiles(descriptors: [dirDesc, fileDesc], session: session) { urls in
            box.value = urls
            exp.fulfill()
        }

        await fulfillment(of: [exp], timeout: 2.0)
        XCTAssertEqual(box.value.count, 1)
        XCTAssertEqual(box.value.first?.lastPathComponent, "MyFolder")
        if let topURL = box.value.first {
            let nestedFile = topURL.appendingPathComponent("empty.txt")
            XCTAssertTrue(FileManager.default.fileExists(atPath: nestedFile.path))
            try? FileManager.default.removeItem(at: topURL.deletingLastPathComponent())
        }
    }

    func testRDPClipboardFileDownloaderChunkStreaming() async throws {
        let downloader = RDPClipboardFileDownloader()
        final class MockSession: RDPClipboardFileRangeRequester, @unchecked Sendable {
            weak var downloader: RDPClipboardFileDownloader?
            func requestRemoteFileRange(streamID: UInt32, fileIndex: Int32, position: UInt64, requestedByteCount: UInt32) throws {
                let testData = Data("hello world chunk payload".utf8)
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) { [weak self] in
                    self?.downloader?.handleFileContentsResponse(
                        RDPClipboardFileContentsResponse(streamID: streamID, ok: true, data: testData)
                    )
                }
            }
        }
        let session = MockSession()
        session.downloader = downloader

        let payloadData = Data("hello world chunk payload".utf8)
        let fileDesc = RDPClipboardFileDescriptorW(
            flags: RDPClipboardFileDescriptorFlags.attributes | RDPClipboardFileDescriptorFlags.fileSize | RDPClipboardFileDescriptorFlags.unicode,
            fileAttributes: RDPClipboardFileAttributes.archive,
            fileSize: UInt64(payloadData.count),
            fileName: "data.bin"
        )

        let exp = expectation(description: "Chunk file streamed successfully")
        let box = Box<[URL]>([])
        downloader.downloadFiles(descriptors: [fileDesc], session: session) { urls in
            box.value = urls
            exp.fulfill()
        }

        await fulfillment(of: [exp], timeout: 2.0)
        XCTAssertEqual(box.value.count, 1)
        XCTAssertEqual(box.value.first?.lastPathComponent, "data.bin")
        if let fileURL = box.value.first {
            let readData = try? Data(contentsOf: fileURL)
            XCTAssertEqual(readData, payloadData)
            try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
        }
    }

    func testRDPClientSharedDirectoryAndLoopbackForwardingConfiguration() {
        let client = RDPClient(
            host: "winbox.example.com",
            port: 3389,
            username: "rdpuser",
            password: "secret",
            sharedDirectoryPath: "  /tmp/share-folder  ",
            sharedDirectoryReadOnly: true,
            requiresLoopbackForwarding: true
        )

        XCTAssertEqual(client.host, "winbox.example.com")
        XCTAssertEqual(client.port, 3389)
        XCTAssertEqual(client.sharedDirectoryPath, "/tmp/share-folder")
        XCTAssertEqual(client.sharedDirectoryURL?.path, "/tmp/share-folder")
        XCTAssertTrue(client.sharedDirectoryReadOnly)
        XCTAssertTrue(client.requiresLoopbackForwarding)

        // Fail closed when requiresLoopbackForwarding == true and no port configured
        client.connect()
        XCTAssertEqual(client.state, .failed("SSH forwarding is not ready"))

        // Reject port 0; accept valid loopback port when disconnected/failed
        XCTAssertFalse(client.configureLoopbackForwarding(port: 0))
        XCTAssertTrue(client.configureLoopbackForwarding(port: 54321))

        // Reject retargeting while connected
        client.simulateStateForTesting(.connected)
        XCTAssertFalse(client.configureLoopbackForwarding(port: 54322))
        client.disconnect()
        XCTAssertTrue(client.configureLoopbackForwarding(port: nil))
    }

    func testRDPConnectionConfigurationSharedDriveAndLoopbackChannels() {
        let shareURL = URL(fileURLWithPath: "/tmp/aether-share", isDirectory: true)
        let config = RDPConnectionConfiguration(
            host: "win11.internal",
            port: 3389,
            audioPlaybackEnabled: false,
            sharedDirectoryURL: shareURL,
            sharedDirectoryReadOnly: true,
            transportHost: "127.0.0.1",
            transportPort: 45678
        )
        XCTAssertEqual(config.host, "win11.internal")
        XCTAssertEqual(config.port, 3389)
        XCTAssertEqual(config.identity.host, "win11.internal")
        XCTAssertEqual(config.sharedDirectoryPath, shareURL.standardizedFileURL.path)
        XCTAssertTrue(config.sharedDirectoryReadOnly)
        XCTAssertEqual(config.transportHost, "127.0.0.1")
        XCTAssertEqual(config.transportPort, 45678)
        XCTAssertTrue(config.staticVirtualChannels.contains(where: { $0.name == "rdpdr" }))
    }

    func testRDPClientMediaKeysMapToExtendedScancodes() {
        XCTAssertEqual(RDPClient.mapKeySymToScancode(MacKeyMap.RemoteSystemKey.volumeUp.keySym), RDPKeyboardScancode(code: 0x30, isExtended: true))
        XCTAssertEqual(RDPClient.mapKeySymToScancode(MacKeyMap.RemoteSystemKey.volumeDown.keySym), RDPKeyboardScancode(code: 0x2E, isExtended: true))
        XCTAssertEqual(RDPClient.mapKeySymToScancode(MacKeyMap.RemoteSystemKey.volumeMute.keySym), RDPKeyboardScancode(code: 0x20, isExtended: true))
        XCTAssertEqual(RDPClient.mapKeySymToScancode(MacKeyMap.RemoteSystemKey.mediaPlayPause.keySym), RDPKeyboardScancode(code: 0x22, isExtended: true))
        XCTAssertEqual(RDPClient.mapKeySymToScancode(MacKeyMap.RemoteSystemKey.mediaPreviousTrack.keySym), RDPKeyboardScancode(code: 0x10, isExtended: true))
        XCTAssertEqual(RDPClient.mapKeySymToScancode(MacKeyMap.RemoteSystemKey.mediaNextTrack.keySym), RDPKeyboardScancode(code: 0x19, isExtended: true))
    }

    func testDecodedVideoSurfaceCompositorCropsMacroblockPaddedBufferToLogicalOutputRect() throws {
        var paddedBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            1440,
            912,
            kCVPixelFormatType_32BGRA,
            [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary,
            &paddedBuffer
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        let pixelBuffer = try XCTUnwrap(paddedBuffer)

        let logicalRect = RDPFrameRect(left: 0, top: 0, right: 1440, bottom: 900)
        let frame = RDPGraphicsFrameSnapshot(
            frameID: 1,
            surfaceID: 1,
            codecID: RDPGFXCodecID.avc444,
            codecName: "avc444",
            videoCodec: .h264,
            pixelFormat: 0x20,
            graphicsOutputRect: logicalRect,
            surfaceRect: logicalRect,
            mappedOutputRect: nil,
            destinationRect: logicalRect,
            regionRects: [logicalRect],
            encodedVideoData: Data(),
            avc444SubframeLayout: .yuv420Only,
            contentKind: .video
        )

        let compositor = RDPDecodedVideoSurfaceCompositor()
        let presentation = try compositor.presentation(for: frame, decodedImageBuffer: pixelBuffer)
        XCTAssertEqual(CVPixelBufferGetWidth(presentation.imageBuffer), 1440)
        XCTAssertEqual(CVPixelBufferGetHeight(presentation.imageBuffer), 900)
    }
}

private final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

