import Foundation
import CoreGraphics
import CoreImage
import VideoToolbox
import RDPKit

/// Client managing an RDP remote desktop session using RDPKit.
public final class RDPClient: @unchecked Sendable {

    public enum State: Equatable, Sendable {
        case disconnected
        case connecting
        case authenticating
        case connected
        case failed(String)
    }

    public let host: String
    public let port: UInt16
    public var username: String?
    public var password: String?
    public let framebuffer: Framebuffer

    public var isNativeDisplaySession: Bool { false }
    public var fileCopyTransportGeneration: UUID? { nil }

    private var _state: State = .disconnected
    public var state: State {
        get {
            inputLock.lock()
            defer { inputLock.unlock() }
            return _state
        }
    }

    private func setState(_ newState: State) {
        inputLock.lock()
        _state = newState
        inputLock.unlock()
        onStateChanged?(newState)
    }

    public func simulateStateForTesting(_ newState: State) {
        setState(newState)
    }

    public func simulateAudioSampleForTesting(_ sample: RDPAudioSample) {
        onAudioSampleReceived?(sample)
    }

    public func simulateClipboardFilesForTesting(_ urls: [URL]) {
        onClipboardFilesReceived?(urls)
    }

    /// Simulates Windows CLIPRDR delivering `FileGroupDescriptorW` metadata after a remote file copy (`Ctrl+C`).
    public func simulateRemoteFileGroupDescriptorForTesting(_ descriptors: [RDPClipboardFileDescriptorW]) {
        inputLock.lock()
        latestRemoteFileDescriptors = descriptors
        let shouldAutoDownload = _autoDownloadRemoteFiles
        inputLock.unlock()
        onRemoteClipboardFilesAvailable?(descriptors)
        if shouldAutoDownload {
            _ = downloadAdvertisedRemoteFiles()
        }
    }

    // Callbacks
    public var onStateChanged: (@Sendable (State) -> Void)?
    public var onFrameUpdated: (@Sendable () -> Void)?
    public var onDisplayLayoutReceived: (@Sendable (RFBDisplayLayout?) -> Void)?
    public var onClipboardReceived: (@Sendable (String) -> Void)?
    public var onClipboardFilesReceived: (@Sendable ([URL]) -> Void)?
    public var onClipboardFilesDownloadFailed: (@Sendable () -> Void)?
    public var onRemoteClipboardFilesAvailable: (@Sendable ([RDPClipboardFileDescriptorW]) -> Void)?
    public var onRemoteFilesAdvertised: (@Sendable ([RDPClipboardFileDescriptorW]) -> Void)?
    private var _autoDownloadRemoteFiles: Bool = true
    /// Controls whether incoming remote Windows `FileGroupDescriptorW` copies automatically download file bytes to the local disk.
    /// `SessionViewModel` sets this to `false` by default so remote-only `Ctrl+C` file copies stay strictly inside Windows unless pulled or enabled.
    public var autoDownloadRemoteFiles: Bool {
        get {
            inputLock.lock()
            defer { inputLock.unlock() }
            return _autoDownloadRemoteFiles
        }
        set {
            inputLock.lock()
            _autoDownloadRemoteFiles = newValue
            inputLock.unlock()
        }
    }
    public var onFileUploadProgress: (@Sendable (String, UInt64, UInt64) -> Void)?
    public var onFileDownloadProgress: (@Sendable (String, UInt64, UInt64) -> Void)?
    public var onCursorReceived: (@Sendable (RFBRemoteCursor?) -> Void)?
    public var onBytesReceived: (@Sendable (Int) -> Void)?
    public var onTransportRTT: (@Sendable (Double) -> Void)?
    public var onAudioSampleReceived: (@Sendable (RDPAudioSample) -> Void)?
    public var audioEnabled: Bool = true
    public let sharedDirectoryPath: String?
    public let sharedDirectoryReadOnly: Bool
    public let requiresLoopbackForwarding: Bool

    public var sharedDirectoryURL: URL? {
        guard let sharedDirectoryPath else { return nil }
        let expanded = (sharedDirectoryPath as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
    }

    private var loopbackForwardingPort: UInt16?
    private var pendingTransportRTTMs: Double?
    private var connectionGeneration: UInt64 = 0
    private let initialDesktopSize: (width: Int, height: Int)
    private var activeCancellation: RDPConnectionCancellation?
    private var inputSession: RDPInputSession?
    private var clipboardSession: RDPClipboardSession?
    private var pendingCutText: String?
    private var pendingPublishedFiles: [RDPClipboardLocalFile]?
    private var displayControlSession: RDPDisplayControlSession?
    private var pendingDisplayResolution: (width: Int, height: Int)?
    public private(set) var lastRequestedMonitorLayout: (width: Int, height: Int)?
    private let fileDownloader = RDPClipboardFileDownloader()
    private var latestRemoteFileDescriptors: [RDPClipboardFileDescriptorW] = []
    private var pendingFormatListAck: (@Sendable () -> Void)?
    public private(set) var lastPointerPosition: (UInt16, UInt16)?
    public private(set) var lastPublishedFiles: [RDPClipboardLocalFile] = []
    private var lastButtons: RFBConstants.ButtonMask = []
    private var keyTranslator = RDPKeyTranslator()
    private let inputLock = NSRecursiveLock()
    private var inputEnabled = true
    private var pointerInputEnabled = true
    private let imageContext = CIContext(options: [.useSoftwareRenderer: false])

    public init(
        host: String,
        port: UInt16 = 3389,
        username: String? = nil,
        password: String? = nil,
        width: Int = 1920,
        height: Int = 1080,
        audioEnabled: Bool = true,
        sharedDirectoryPath: String? = nil,
        sharedDirectoryReadOnly: Bool = false,
        requiresLoopbackForwarding: Bool = false
    ) {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.audioEnabled = audioEnabled
        let trimmedShare = sharedDirectoryPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sharedDirectoryPath = (trimmedShare?.isEmpty == false) ? trimmedShare : nil
        self.sharedDirectoryReadOnly = sharedDirectoryReadOnly
        self.requiresLoopbackForwarding = requiresLoopbackForwarding
        let safeWidth = max(200, min(8192, width))
        let safeHeight = max(200, min(8192, height))
        self.initialDesktopSize = (safeWidth, safeHeight)
        self.framebuffer = Framebuffer(width: safeWidth, height: safeHeight)
    }

    /// Route a disconnected client's next socket through a local forwarding
    /// listener while preserving the logical remote host and credentials.
    @discardableResult
    public func configureLoopbackForwarding(port: UInt16?) -> Bool {
        guard port != 0 else { return false }
        inputLock.lock()
        defer { inputLock.unlock() }
        switch _state {
        case .disconnected, .failed:
            loopbackForwardingPort = port
            return true
        default:
            return false
        }
    }

    public func setInputEnabled(_ enabled: Bool) {
        inputLock.lock()
        defer { inputLock.unlock() }
        inputEnabled = enabled
    }

    public func setPointerInputEnabled(_ enabled: Bool) {
        inputLock.lock()
        defer { inputLock.unlock() }
        pointerInputEnabled = enabled
    }

    public func cancelPendingWheelEvents() {
        // Dispatched immediately in RDP
    }

    public func connect() {
        switch state {
        case .disconnected, .failed: break
        default: return
        }

        inputLock.lock()
        let forwardedPort = loopbackForwardingPort
        inputLock.unlock()

        guard !requiresLoopbackForwarding || forwardedPort != nil else {
            setState(.failed("SSH forwarding is not ready"))
            return
        }

        let user = username?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let pass = password ?? ""

        guard !user.isEmpty else {
            setState(.failed("Windows RDP requires a valid username and account credential."))
            return
        }

        var resolvedShareURL: URL?
        if let shareURL = self.sharedDirectoryURL {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: shareURL.path, isDirectory: &isDir), isDir.boolValue {
                resolvedShareURL = shareURL
            } else {
                AppLogger.shared.error("Shared directory does not exist or is not a folder: \(shareURL.path)", category: "RDP")
            }
        }

        setState(.connecting)
        AppLogger.shared.info(
            forwardedPort == nil
                ? "Initiating RDP connection to \(host):\(port) as \(user)"
                : "Initiating RDP connection to \(host):\(port) via loopback port \(forwardedPort!) as \(user)",
            category: "RDP"
        )

        let cancellation = RDPConnectionCancellation()
        inputLock.lock()
        connectionGeneration &+= 1
        let generation = connectionGeneration
        self.activeCancellation = cancellation
        self.pendingTransportRTTMs = nil
        self.pendingCutText = nil
        self.pendingPublishedFiles = nil
        self.lastRequestedMonitorLayout = nil
        inputLock.unlock()
        let isAudioEnabled = self.audioEnabled
        let isShareReadOnly = self.sharedDirectoryReadOnly
        let fallbackSize = self.initialDesktopSize

        let sessionQueue = DispatchQueue(
            label: "com.aethernative.aetherscreens.rdp.session.\(generation)",
            qos: .userInitiated
        )
        sessionQueue.async { [weak self, host, port, forwardedPort, user, pass, isAudioEnabled, resolvedShareURL, isShareReadOnly, fallbackSize, generation] in
            guard let self, self.isCurrentGeneration(generation) else { return }

            let credentials: RDPCredentials?
            do {
                credentials = try RDPCredentials.validated(
                    username: user,
                    domain: nil,
                    password: pass
                )
            } catch {
                self.transition(to: .failed("Invalid RDP credentials: \(error.localizedDescription)"), generation: generation)
                return
            }

            let fbW = self.framebuffer.width
            let fbH = self.framebuffer.height
            let requestedW = (fbW >= 200 && fbW <= Int(UInt16.max)) ? fbW : fallbackSize.width
            let requestedH = (fbH >= 200 && fbH <= Int(UInt16.max)) ? fbH : fallbackSize.height
            let initialWidth = UInt16(max(200, min(8192, requestedW)))
            let initialHeight = UInt16(max(200, min(8192, requestedH)))

            let configuration = RDPConnectionConfiguration(
                host: host,
                port: port,
                credentials: credentials,
                timeoutSeconds: 15,
                hideCertificateWarnings: false,
                graphicsFrameCaptureLimit: nil,
                desktopWidth: initialWidth,
                desktopHeight: initialHeight,
                clipboardEnabled: true,
                audioPlaybackEnabled: isAudioEnabled,
                earlyUserAuthorizationEnabled: false,
                graphicsCapabilityProfile: .automatic,
                sharedDirectoryURL: resolvedShareURL,
                sharedDirectoryReadOnly: isShareReadOnly,
                transportHost: forwardedPort != nil ? "127.0.0.1" : nil,
                transportPort: forwardedPort
            )

            let decodeQueue = RDPLatestFrameDecodeQueue(
                shouldCancel: { cancellation.isCancelled },
                onDecoded: { [weak self] presentation, _, _, _ in
                    guard let self, self.isCurrentGeneration(generation) else { return }
                    self.processDecodedFrame(presentation)
                },
                onDecodeFailed: { _, err in
                    AppLogger.shared.error("RDP decode error: \(err)", category: "RDP")
                },
                onSkippedFrames: { _, _ in }
            )
            defer { decodeQueue.cancel() }

            let report = RDPPreflightClient().run(
                configuration: configuration,
                onGraphicsFrame: { frame in
                    let outcome = decodeQueue.submitAndWait(
                        frame,
                        receivedAt: Date(),
                        shouldContinue: { !cancellation.isCancelled }
                    )
                    if case .cancelled = outcome {
                        try outcome.requireDecoded()
                    }
                },
                onRemotePointer: { [weak self] update in
                    guard let self, self.isCurrentGeneration(generation) else { return }
                    self.handleRemotePointerUpdate(update)
                },
                onInputReady: { [weak self] session in
                    guard let self else { return }
                    self.inputLock.lock()
                    guard self.connectionGeneration == generation else {
                        self.inputLock.unlock()
                        return
                    }
                    self.inputSession = session
                    self.inputLock.unlock()
                    self.transition(to: .connected, generation: generation)
                },
                onDisplayControlReady: { [weak self] session in
                    guard let self else { return }
                    self.inputLock.lock()
                    guard self.connectionGeneration == generation else {
                        self.inputLock.unlock()
                        return
                    }
                    self.displayControlSession = session
                    let pending = self.pendingDisplayResolution
                    self.pendingDisplayResolution = nil
                    self.inputLock.unlock()
                    if let pending {
                        self.sendClampedMonitorLayout(width: pending.width, height: pending.height, via: session)
                    }
                },
                onClipboardReady: { [weak self] session in
                    guard let self else { return }
                    self.inputLock.lock()
                    guard self.connectionGeneration == generation else {
                        self.inputLock.unlock()
                        return
                    }
                    self.clipboardSession = session
                    let queuedFiles = self.pendingPublishedFiles
                    let queuedText = self.pendingCutText
                    self.pendingPublishedFiles = nil
                    self.pendingCutText = nil
                    session.onFormatListResponse = { [weak self] ok in
                        self?.handleFormatListResponse(ok: ok)
                    }
                    session.onFileContentsRangeServed = { [weak self] fileName, offset, total in
                        self?.onFileUploadProgress?(fileName, offset, total)
                    }
                    self.inputLock.unlock()
                    if let queuedFiles {
                        session.publishLocalFiles(queuedFiles)
                    } else if let queuedText {
                        session.publishLocalUnicodeText(queuedText)
                    }
                },
                onClipboardText: { [weak self] text in
                    guard let self, self.isCurrentGeneration(generation) else { return }
                    self.inputLock.lock()
                    self.latestRemoteFileDescriptors.removeAll(keepingCapacity: false)
                    self.inputLock.unlock()
                    self.onClipboardReceived?(text)
                },
                onClipboardFileGroupDescriptor: { [weak self] descriptor in
                    guard let self else { return }
                    self.inputLock.lock()
                    guard self.connectionGeneration == generation else {
                        self.inputLock.unlock()
                        return
                    }
                    self.latestRemoteFileDescriptors = descriptor.descriptors
                    let shouldAutoDownload = self._autoDownloadRemoteFiles
                    self.inputLock.unlock()
                    self.onRemoteClipboardFilesAvailable?(descriptor.descriptors)
                    if shouldAutoDownload {
                        _ = self.downloadAdvertisedRemoteFiles()
                    }
                },
                onClipboardFileContents: { [weak self] response in
                    guard let self, self.isCurrentGeneration(generation) else { return }
                    self.fileDownloader.handleFileContentsResponse(response)
                },
                onAudioSample: { [weak self] sample in
                    guard let self, self.isCurrentGeneration(generation) else { return }
                    self.onAudioSampleReceived?(sample)
                },
                verifyCertificate: { info in
                    if info.trusted { return }
                    let assessment = try RDPServerCertificateTrustStore.shared.assess(
                        host: host,
                        port: port,
                        sha256: info.sha256
                    )
                    switch assessment {
                    case .trusted:
                        return
                    case .unknown:
                        try RDPServerCertificateTrustStore.shared.trust(
                            host: host,
                            port: port,
                            sha256: info.sha256
                        )
                        AppLogger.shared.info(
                            "Pinned self-signed RDP TLS certificate for \(host):\(port) (SHA-256: \(info.sha256 ?? "unknown"))",
                            category: "Security"
                        )
                    case .changed(let previous):
                        AppLogger.shared.error(
                            "RDP TLS certificate fingerprint changed for \(host):\(port)",
                            category: "Security"
                        )
                        throw RDPPreflightError.tls(
                            "Server certificate fingerprint changed for \(host):\(port). Expected \(previous), received \(info.sha256 ?? "unknown"). Connection blocked to protect credentials."
                        )
                    }
                },
                onWireReceive: { [weak self] sample in
                    guard let self, self.isCurrentGeneration(generation) else { return }
                    self.onBytesReceived?(sample.byteCount)
                },
                onTransportRTT: { [weak self] milliseconds in
                    guard let self else { return }
                    self.inputLock.lock()
                    let isCurrent = self.connectionGeneration == generation
                    let shouldEmitNow = isCurrent && self._state == .connected
                    if isCurrent && !shouldEmitNow {
                        self.pendingTransportRTTMs = milliseconds
                    }
                    self.inputLock.unlock()
                    if shouldEmitNow {
                        self.onTransportRTT?(milliseconds)
                    }
                },
                onDiagnostic: { message in
                    AppLogger.shared.info(message, category: "RDP")
                },
                cancellation: cancellation
            )

            self.cleanupSessionResourcesIfCurrent(generation: generation)
            if cancellation.isCancelled {
                self.transition(to: .disconnected, generation: generation)
            } else if report.status == "failure" {
                let errDesc = report.error ?? "Connection failed"
                AppLogger.shared.error("RDP session ended with failure (stage=\(report.stage)): \(errDesc)", category: "RDP")
                self.transition(to: .failed(errDesc), generation: generation)
            } else {
                AppLogger.shared.info("RDP session ended cleanly (stage=\(report.stage))", category: "RDP")
                self.transition(to: .disconnected, generation: generation)
            }
        }
    }

    private func cleanupSessionResourcesIfCurrent(generation: UInt64) {
        inputLock.lock()
        guard connectionGeneration == generation else {
            inputLock.unlock()
            return
        }
        activeCancellation = nil
        inputSession = nil
        clipboardSession = nil
        pendingCutText = nil
        pendingPublishedFiles = nil
        pendingFormatListAck = nil
        displayControlSession = nil
        pendingDisplayResolution = nil
        lastRequestedMonitorLayout = nil
        pendingTransportRTTMs = nil
        lastPublishedFiles.removeAll(keepingCapacity: false)
        latestRemoteFileDescriptors.removeAll(keepingCapacity: false)
        keyTranslator = RDPKeyTranslator()
        inputLock.unlock()
        fileDownloader.cancel()
    }

    public func disconnect() {
        inputLock.lock()
        connectionGeneration &+= 1
        let generation = connectionGeneration
        activeCancellation?.cancel()
        activeCancellation = nil
        inputSession = nil
        clipboardSession = nil
        pendingCutText = nil
        pendingPublishedFiles = nil
        pendingFormatListAck = nil
        displayControlSession = nil
        pendingDisplayResolution = nil
        lastRequestedMonitorLayout = nil
        pendingTransportRTTMs = nil
        lastPublishedFiles.removeAll(keepingCapacity: false)
        latestRemoteFileDescriptors.removeAll(keepingCapacity: false)
        keyTranslator = RDPKeyTranslator()
        inputLock.unlock()

        fileDownloader.cancel()

        transition(to: .disconnected, generation: generation)
        AppLogger.shared.info("Disconnected RDP session with \(host)", category: "RDP")
    }

    @discardableResult
    public func downloadAdvertisedRemoteFiles() -> Bool {
        inputLock.lock()
        let session = clipboardSession
        let descriptors = latestRemoteFileDescriptors
        inputLock.unlock()
        guard let session, !descriptors.isEmpty else { return false }
        onRemoteFilesAdvertised?(descriptors)
        fileDownloader.downloadFiles(
            descriptors: descriptors,
            session: session,
            onProgress: { [weak self] fileName, offset, total in
                self?.onFileDownloadProgress?(fileName, offset, total)
            },
            onCompleted: { [weak self] urls in
                self?.onClipboardFilesReceived?(urls)
            },
            onFailed: { [weak self] in
                self?.onClipboardFilesDownloadFailed?()
            }
        )
        return true
    }

    public var hasAdvertisedRemoteFiles: Bool {
        inputLock.lock()
        defer { inputLock.unlock() }
        return !latestRemoteFileDescriptors.isEmpty
    }

    public func cancelFileDownload() {
        fileDownloader.cancel()
        onClipboardFilesDownloadFailed?()
    }

    public func updateDesktopResolution(width: Int, height: Int) {
        let size = Self.displayControlSize(width: width, height: height)
        inputLock.lock()
        let dc = displayControlSession
        if dc == nil {
            let baseline = lastRequestedMonitorLayout ?? (width: framebuffer.width, height: framebuffer.height)
            if baseline.width == size.width && baseline.height == size.height {
                pendingDisplayResolution = nil
            } else {
                pendingDisplayResolution = size
            }
            inputLock.unlock()
            return
        }
        pendingDisplayResolution = nil
        inputLock.unlock()
        if let dc {
            sendClampedMonitorLayout(width: size.width, height: size.height, via: dc)
        }
    }

    static func clampedMonitorLayoutSize(
        width: Int,
        height: Int,
        capabilities: RDPDisplayControlCapabilities?
    ) -> (width: Int, height: Int) {
        var clamped = displayControlSize(width: width, height: height)
        guard let caps = capabilities else { return clamped }
        let maxArea = UInt64(caps.maxNumMonitors)
            .multipliedReportingOverflow(by: UInt64(caps.maxMonitorAreaFactorA)).partialValue
            .multipliedReportingOverflow(by: UInt64(caps.maxMonitorAreaFactorB)).partialValue
        let requestedArea = UInt64(clamped.width) * UInt64(clamped.height)
        if maxArea >= 40_000, requestedArea > maxArea {
            let scale = sqrt(Double(maxArea) / Double(requestedArea))
            clamped = displayControlSize(
                width: Int((Double(clamped.width) * scale).rounded(.down)),
                height: Int((Double(clamped.height) * scale).rounded(.down))
            )
        }
        return clamped
    }

    private func sendClampedMonitorLayout(width: Int, height: Int, via session: RDPDisplayControlSession) {
        let clamped = Self.clampedMonitorLayoutSize(
            width: width,
            height: height,
            capabilities: session.capabilities
        )
        inputLock.lock()
        let baseline = lastRequestedMonitorLayout ?? (width: framebuffer.width, height: framebuffer.height)
        if baseline.width == clamped.width && baseline.height == clamped.height {
            inputLock.unlock()
            return
        }
        lastRequestedMonitorLayout = clamped
        inputLock.unlock()
        session.sendSingleMonitorLayout(width: UInt32(clamped.width), height: UInt32(clamped.height))
    }

    /// MS-RDPEDISP requires 200...8192 pixels per side and an even width; other layouts are dropped silently.
    static func displayControlSize(width: Int, height: Int) -> (width: Int, height: Int) {
        let clampedWidth = min(max(width, 200), 8192)
        let clampedHeight = min(max(height, 200), 8192)
        return (clampedWidth - clampedWidth % 2, clampedHeight)
    }

    private func isCurrentGeneration(_ generation: UInt64) -> Bool {
        inputLock.lock()
        defer { inputLock.unlock() }
        return connectionGeneration == generation
    }

    private func transition(to newState: State, generation: UInt64) {
        let applyState: () -> Void = { [weak self] in
            guard let self, self.isCurrentGeneration(generation) else { return }
            self.setState(newState)
            if newState == .connected {
                self.inputLock.lock()
                let pendingRTT = self.pendingTransportRTTMs
                self.pendingTransportRTTMs = nil
                self.inputLock.unlock()
                if let pendingRTT {
                    self.onTransportRTT?(pendingRTT)
                }
            }
        }
        if Thread.isMainThread {
            applyState()
        } else {
            Task { @MainActor in
                applyState()
            }
        }
    }

    private func processDecodedFrame(_ presentation: RDPDecodedFramePresentation) {
        let imageBuffer = presentation.imageBuffer
        let width = CVPixelBufferGetWidth(imageBuffer)
        let height = CVPixelBufferGetHeight(imageBuffer)
        guard width > 0, height > 0 else { return }

        let sourceRects = presentation.frame.regionRects.isEmpty
            ? [presentation.frame.destinationRect]
            : presentation.frame.regionRects
        let dirtyRects: [(x: Int, y: Int, width: Int, height: Int)] = sourceRects.compactMap { rect in
            let w = Int(rect.width)
            let h = Int(rect.height)
            guard w > 0, h > 0 else { return nil }
            return (x: Int(rect.left), y: Int(rect.top), width: w, height: h)
        }

        framebuffer.updateFromPixelBuffer(imageBuffer, dirtyRects: dirtyRects, fallbackContext: imageContext)
        onFrameUpdated?()
    }

    private func handleRemotePointerUpdate(_ update: RDPRemotePointerUpdate) {
        switch update {
        case .hidden:
            onCursorReceived?(RFBRemoteCursor(width: 0, height: 0, hotspotX: 0, hotspotY: 0, pixels: Data()))
        case .systemDefault:
            onCursorReceived?(nil)
        case let .image(image), let .cachedImage(image):
            if let cursor = Self.decodeRemotePointerImage(image) {
                onCursorReceived?(cursor)
            }
        case .position, .unresolvedCachedImage:
            break
        }
    }

    static func decodeRemotePointerImage(_ image: RDPRemotePointerImage?) -> RFBRemoteCursor? {
        guard let image else { return nil }
        let width = Int(image.width)
        let height = Int(image.height)
        guard width > 0, height > 0,
              width <= RFBRemoteCursor.maximumDimension,
              height <= RFBRemoteCursor.maximumDimension else { return nil }
        let hotspotX = min(max(0, Int(image.hotSpot.x)), width - 1)
        let hotspotY = min(max(0, Int(image.hotSpot.y)), height - 1)
        let bpp = Int(image.xorBitsPerPixel)
        guard bpp == 1 || bpp == 15 || bpp == 16 || bpp == 24 || bpp == 32 else { return nil }
        let storageBpp = (bpp == 15) ? 16 : bpp
        let xorStride = (((width * storageBpp + 7) / 8) + 1) & ~1
        let andStride = (((width + 7) / 8) + 1) & ~1
        guard image.xorMaskData.count >= xorStride * height,
              image.andMaskData.count >= andStride * height else { return nil }

        var pixels = Data(count: width * height * 4)
        image.xorMaskData.withUnsafeBytes { xorRaw in
            image.andMaskData.withUnsafeBytes { andRaw in
                pixels.withUnsafeMutableBytes { dstRaw in
                    guard let xorBase = xorRaw.bindMemory(to: UInt8.self).baseAddress,
                          let andBase = andRaw.bindMemory(to: UInt8.self).baseAddress,
                          let dstBase = dstRaw.bindMemory(to: UInt8.self).baseAddress else { return }

                    var hasAlphaChannel = false
                    if bpp == 32 {
                        for row in 0..<height where !hasAlphaChannel {
                            let rowPtr = xorBase.advanced(by: row * xorStride)
                            for x in 0..<width {
                                if rowPtr[x * 4 + 3] != 0 {
                                    hasAlphaChannel = true
                                    break
                                }
                            }
                        }
                    }

                    @inline(__always)
                    func writeMaskedBGR(
                        _ dstRow: UnsafeMutablePointer<UInt8>,
                        offset: Int,
                        b: UInt8,
                        g: UInt8,
                        r: UInt8,
                        andBit: Bool
                    ) {
                        if !andBit {
                            dstRow[offset] = b
                            dstRow[offset + 1] = g
                            dstRow[offset + 2] = r
                            dstRow[offset + 3] = 255
                        } else if b != 0 || g != 0 || r != 0 {
                            // Inverted XOR pixel (e.g. I-beam cursor): render with high-contrast dark fill
                            dstRow[offset] = 255 - b
                            dstRow[offset + 1] = 255 - g
                            dstRow[offset + 2] = 255 - r
                            dstRow[offset + 3] = 255
                        } else {
                            dstRow[offset] = 0
                            dstRow[offset + 1] = 0
                            dstRow[offset + 2] = 0
                            dstRow[offset + 3] = 0
                        }
                    }

                    for y in 0..<height {
                        // MS-RDPBCGR 2.2.9.1.1.4.4 / 2.2.9.1.1.4.5 TS_COLORPOINTERATTRIBUTE bitmaps are bottom-up.
                        let srcRow = height - 1 - y
                        let xorRow = xorBase.advanced(by: srcRow * xorStride)
                        let andRow = andBase.advanced(by: srcRow * andStride)
                        let dstRow = dstBase.advanced(by: y * width * 4)
                        for x in 0..<width {
                            let andBit = (andRow[x / 8] & UInt8(0x80 >> (x % 8))) != 0
                            let dstOffset = x * 4
                            switch bpp {
                            case 1:
                                let xorBit = (xorRow[x / 8] & UInt8(0x80 >> (x % 8))) != 0
                                if !andBit {
                                    let fill: UInt8 = xorBit ? 255 : 0
                                    dstRow[dstOffset] = fill
                                    dstRow[dstOffset + 1] = fill
                                    dstRow[dstOffset + 2] = fill
                                    dstRow[dstOffset + 3] = 255
                                } else if xorBit {
                                    // Monochrome inverted XOR pixel (e.g. Windows I-Beam) -> high-contrast dark
                                    dstRow[dstOffset] = 0
                                    dstRow[dstOffset + 1] = 0
                                    dstRow[dstOffset + 2] = 0
                                    dstRow[dstOffset + 3] = 255
                                } else {
                                    dstRow[dstOffset] = 0
                                    dstRow[dstOffset + 1] = 0
                                    dstRow[dstOffset + 2] = 0
                                    dstRow[dstOffset + 3] = 0
                                }
                            case 15:
                                let raw = UInt16(xorRow[x * 2]) | (UInt16(xorRow[x * 2 + 1]) << 8)
                                let b5 = UInt8(raw & 0x1F)
                                let g5 = UInt8((raw >> 5) & 0x1F)
                                let r5 = UInt8((raw >> 10) & 0x1F)
                                writeMaskedBGR(
                                    dstRow,
                                    offset: dstOffset,
                                    b: (b5 << 3) | (b5 >> 2),
                                    g: (g5 << 3) | (g5 >> 2),
                                    r: (r5 << 3) | (r5 >> 2),
                                    andBit: andBit
                                )
                            case 16:
                                let raw = UInt16(xorRow[x * 2]) | (UInt16(xorRow[x * 2 + 1]) << 8)
                                let b5 = UInt8(raw & 0x1F)
                                let g6 = UInt8((raw >> 5) & 0x3F)
                                let r5 = UInt8((raw >> 11) & 0x1F)
                                writeMaskedBGR(
                                    dstRow,
                                    offset: dstOffset,
                                    b: (b5 << 3) | (b5 >> 2),
                                    g: (g6 << 2) | (g6 >> 4),
                                    r: (r5 << 3) | (r5 >> 2),
                                    andBit: andBit
                                )
                            case 32:
                                let b = xorRow[x * 4]
                                let g = xorRow[x * 4 + 1]
                                let r = xorRow[x * 4 + 2]
                                let a = xorRow[x * 4 + 3]
                                if hasAlphaChannel {
                                    // Premultiply BGRA for CoreGraphics (.premultipliedFirst + .byteOrder32Little)
                                    let alpha = UInt16(a)
                                    dstRow[dstOffset] = UInt8((UInt16(b) * alpha + 127) / 255)
                                    dstRow[dstOffset + 1] = UInt8((UInt16(g) * alpha + 127) / 255)
                                    dstRow[dstOffset + 2] = UInt8((UInt16(r) * alpha + 127) / 255)
                                    dstRow[dstOffset + 3] = a
                                } else {
                                    writeMaskedBGR(dstRow, offset: dstOffset, b: b, g: g, r: r, andBit: andBit)
                                }
                            default: // 24
                                writeMaskedBGR(
                                    dstRow,
                                    offset: dstOffset,
                                    b: xorRow[x * 3],
                                    g: xorRow[x * 3 + 1],
                                    r: xorRow[x * 3 + 2],
                                    andBit: andBit
                                )
                            }
                        }
                    }
                }
            }
        }
        return RFBRemoteCursor(width: width, height: height, hotspotX: hotspotX, hotspotY: hotspotY, pixels: pixels)
    }

    // MARK: - Input

    public func sendPointerEvent(buttonMask: RFBConstants.ButtonMask, x: UInt16, y: UInt16, completion: (@Sendable () -> Void)? = nil) {
        inputLock.lock()
        defer {
            inputLock.unlock()
            completion?()
        }

        guard inputEnabled, pointerInputEnabled else { return }
        let positionChanged = lastPointerPosition?.0 != x || lastPointerPosition?.1 != y
        lastPointerPosition = (x, y)

        guard let session = inputSession else { return }

        var events: [RDPSlowPathInputEvent] = []

        // Movement
        if positionChanged {
            events.append(.pointerMove(x: x, y: y))
        }

        // Left button
        let wasLeft = lastButtons.contains(.left)
        let isLeft = buttonMask.contains(.left)
        if wasLeft != isLeft {
            events.append(.pointerButton(button: .left, isDown: isLeft, x: x, y: y))
        }

        // Right button
        let wasRight = lastButtons.contains(.right)
        let isRight = buttonMask.contains(.right)
        if wasRight != isRight {
            events.append(.pointerButton(button: .right, isDown: isRight, x: x, y: y))
        }

        // Middle button
        let wasMiddle = lastButtons.contains(.middle)
        let isMiddle = buttonMask.contains(.middle)
        if wasMiddle != isMiddle {
            events.append(.pointerButton(button: .middle, isDown: isMiddle, x: x, y: y))
        }

        // Wheel
        if buttonMask.contains(.scrollUp) {
            events.append(.verticalWheel(rotation: 120, x: x, y: y))
        } else if buttonMask.contains(.scrollDown) {
            events.append(.verticalWheel(rotation: -120, x: x, y: y))
        }
        if buttonMask.contains(.scrollLeft) {
            events.append(.horizontalWheel(rotation: -120, x: x, y: y))
        } else if buttonMask.contains(.scrollRight) {
            events.append(.horizontalWheel(rotation: 120, x: x, y: y))
        }

        lastButtons = buttonMask

        if !events.isEmpty {
            session.send(events)
        }
    }

    public func sendKeyEvent(down: Bool, keySym: UInt32) {
        inputLock.lock()
        defer { inputLock.unlock() }

        guard inputEnabled, let session = inputSession else { return }

        let events = keyTranslator.events(keySym: keySym, down: down)
        if !events.isEmpty { session.send(events) }
    }

    public func sendText(_ text: String) {
        inputLock.lock()
        defer { inputLock.unlock() }

        guard inputEnabled, let session = inputSession else { return }

        var events: [RDPSlowPathInputEvent] = []
        for char in text.utf16 {
            events.append(.unicode(codeUnit: char, isReleased: false))
            events.append(.unicode(codeUnit: char, isReleased: true))
        }
        session.send(events)
    }

    public func sendCutText(_ text: String) -> String? {
        inputLock.lock()
        defer { inputLock.unlock() }

        lastPublishedFiles = []
        pendingPublishedFiles = nil
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: "\r\n")
        if let clipboard = clipboardSession {
            pendingCutText = nil
            clipboard.publishLocalUnicodeText(normalized)
            return "Copied text to remote clipboard."
        }
        switch _state {
        case .connecting, .authenticating, .connected:
            pendingCutText = normalized
            return "Queued text for remote clipboard."
        case .disconnected, .failed:
            return nil
        }
    }

    private func handleFormatListResponse(ok: Bool) {
        inputLock.lock()
        let handler = pendingFormatListAck
        pendingFormatListAck = nil
        inputLock.unlock()
        if ok { handler?() }
    }

    @discardableResult
    public func publishLocalFiles(
        _ files: [RDPClipboardLocalFile],
        onAcknowledged: (@Sendable () -> Void)? = nil
    ) -> Bool {
        inputLock.lock()
        defer { inputLock.unlock() }

        if let clipboard = clipboardSession {
            lastPublishedFiles = files
            pendingPublishedFiles = nil
            pendingCutText = nil
            pendingFormatListAck = onAcknowledged
            clipboard.publishLocalFiles(files)
            return true
        }
        switch _state {
        case .connecting, .authenticating, .connected:
            lastPublishedFiles = files
            pendingPublishedFiles = files
            pendingCutText = nil
            pendingFormatListAck = onAcknowledged
            return true
        case .disconnected, .failed:
            return false
        }
    }

    static func mapKeySymToScancode(_ keySym: UInt32) -> RDPKeyboardScancode? {
        switch keySym {
        case 0xff0d: return RDPKeyboardScancode(code: 0x1C) // Return
        case 0xff1b: return RDPKeyboardScancode(code: 0x01) // Escape
        case 0xff08: return RDPKeyboardScancode(code: 0x0E) // Backspace
        case 0xff09: return RDPKeyboardScancode(code: 0x0F) // Tab
        case 0x0020: return RDPKeyboardScancode(code: 0x39) // Space
        case 0xffff: return RDPKeyboardScancode(code: 0x53, isExtended: true) // Delete
        case 0xffe1, 0xffe2: return RDPKeyboardScancode(code: 0x2A) // Shift
        case 0xffe3, 0xffe4: return RDPKeyboardScancode(code: 0x1D) // Control
        case 0xffe9, 0xffea: return RDPKeyboardScancode(code: 0x38) // Alt
        case 0xffeb, 0xffec: return RDPKeyboardScancode(code: 0x5B, isExtended: true) // Windows / Super

        // Navigation
        case 0xff51: return RDPKeyboardScancode(code: 0x4B, isExtended: true) // Left
        case 0xff52: return RDPKeyboardScancode(code: 0x48, isExtended: true) // Up
        case 0xff53: return RDPKeyboardScancode(code: 0x4D, isExtended: true) // Right
        case 0xff54: return RDPKeyboardScancode(code: 0x50, isExtended: true) // Down
        case 0xff50: return RDPKeyboardScancode(code: 0x47, isExtended: true) // Home
        case 0xff57: return RDPKeyboardScancode(code: 0x4F, isExtended: true) // End
        case 0xff55: return RDPKeyboardScancode(code: 0x49, isExtended: true) // PageUp
        case 0xff56: return RDPKeyboardScancode(code: 0x51, isExtended: true) // PageDown
        case 0xff63: return RDPKeyboardScancode(code: 0x52, isExtended: true) // Insert

        // Alphabet (lowercase & uppercase) - essential for Ctrl+C, Ctrl+V, Ctrl+A, Ctrl+Z, etc.
        case 0x0061, 0x0041: return RDPKeyboardScancode(code: 0x1E) // A
        case 0x0062, 0x0042: return RDPKeyboardScancode(code: 0x30) // B
        case 0x0063, 0x0043: return RDPKeyboardScancode(code: 0x2E) // C
        case 0x0064, 0x0044: return RDPKeyboardScancode(code: 0x20) // D
        case 0x0065, 0x0045: return RDPKeyboardScancode(code: 0x12) // E
        case 0x0066, 0x0046: return RDPKeyboardScancode(code: 0x21) // F
        case 0x0067, 0x0047: return RDPKeyboardScancode(code: 0x22) // G
        case 0x0068, 0x0048: return RDPKeyboardScancode(code: 0x23) // H
        case 0x0069, 0x0049: return RDPKeyboardScancode(code: 0x17) // I
        case 0x006a, 0x004A: return RDPKeyboardScancode(code: 0x24) // J
        case 0x006b, 0x004B: return RDPKeyboardScancode(code: 0x25) // K
        case 0x006c, 0x004C: return RDPKeyboardScancode(code: 0x26) // L
        case 0x006d, 0x004D: return RDPKeyboardScancode(code: 0x32) // M
        case 0x006e, 0x004E: return RDPKeyboardScancode(code: 0x31) // N
        case 0x006f, 0x004F: return RDPKeyboardScancode(code: 0x18) // O
        case 0x0070, 0x0050: return RDPKeyboardScancode(code: 0x19) // P
        case 0x0071, 0x0051: return RDPKeyboardScancode(code: 0x10) // Q
        case 0x0072, 0x0052: return RDPKeyboardScancode(code: 0x13) // R
        case 0x0073, 0x0053: return RDPKeyboardScancode(code: 0x1F) // S
        case 0x0074, 0x0054: return RDPKeyboardScancode(code: 0x14) // T
        case 0x0075, 0x0055: return RDPKeyboardScancode(code: 0x16) // U
        case 0x0076, 0x0056: return RDPKeyboardScancode(code: 0x2F) // V
        case 0x0077, 0x0057: return RDPKeyboardScancode(code: 0x11) // W
        case 0x0078, 0x0058: return RDPKeyboardScancode(code: 0x2D) // X
        case 0x0079, 0x0059: return RDPKeyboardScancode(code: 0x15) // Y
        case 0x007a, 0x005A: return RDPKeyboardScancode(code: 0x2C) // Z

        // Numbers
        case 0x0031: return RDPKeyboardScancode(code: 0x02) // 1
        case 0x0032: return RDPKeyboardScancode(code: 0x03) // 2
        case 0x0033: return RDPKeyboardScancode(code: 0x04) // 3
        case 0x0034: return RDPKeyboardScancode(code: 0x05) // 4
        case 0x0035: return RDPKeyboardScancode(code: 0x06) // 5
        case 0x0036: return RDPKeyboardScancode(code: 0x07) // 6
        case 0x0037: return RDPKeyboardScancode(code: 0x08) // 7
        case 0x0038: return RDPKeyboardScancode(code: 0x09) // 8
        case 0x0039: return RDPKeyboardScancode(code: 0x0A) // 9
        case 0x0030: return RDPKeyboardScancode(code: 0x0B) // 0

        // Lock, system and keypad keys
        case 0xffe5: return RDPKeyboardScancode(code: 0x3A) // Caps Lock
        case 0xff7f: return RDPKeyboardScancode(code: 0x45) // Num Lock
        case 0xff14: return RDPKeyboardScancode(code: 0x46) // Scroll Lock
        case 0xff67: return RDPKeyboardScancode(code: 0x5D, isExtended: true) // Menu
        case 0xff61: return RDPKeyboardScancode(code: 0x37, isExtended: true) // Print Screen
        case 0xff8d: return RDPKeyboardScancode(code: 0x1C, isExtended: true) // Keypad Enter
        case 0xffaf: return RDPKeyboardScancode(code: 0x35, isExtended: true) // Keypad /
        case 0xffaa: return RDPKeyboardScancode(code: 0x37) // Keypad *
        case 0xffad: return RDPKeyboardScancode(code: 0x4A) // Keypad -
        case 0xffab: return RDPKeyboardScancode(code: 0x4E) // Keypad +
        case 0xffae: return RDPKeyboardScancode(code: 0x53) // Keypad .
        case 0xffb0: return RDPKeyboardScancode(code: 0x52) // Keypad 0
        case 0xffb1: return RDPKeyboardScancode(code: 0x4F) // Keypad 1
        case 0xffb2: return RDPKeyboardScancode(code: 0x50) // Keypad 2
        case 0xffb3: return RDPKeyboardScancode(code: 0x51) // Keypad 3
        case 0xffb4: return RDPKeyboardScancode(code: 0x4B) // Keypad 4
        case 0xffb5: return RDPKeyboardScancode(code: 0x4C) // Keypad 5
        case 0xffb6: return RDPKeyboardScancode(code: 0x4D) // Keypad 6
        case 0xffb7: return RDPKeyboardScancode(code: 0x47) // Keypad 7
        case 0xffb8: return RDPKeyboardScancode(code: 0x48) // Keypad 8
        case 0xffb9: return RDPKeyboardScancode(code: 0x49) // Keypad 9

        // Function keys F1-F12
        case 0xffbe: return RDPKeyboardScancode(code: 0x3B) // F1
        case 0xffbf: return RDPKeyboardScancode(code: 0x3C) // F2
        case 0xffc0: return RDPKeyboardScancode(code: 0x3D) // F3
        case 0xffc1: return RDPKeyboardScancode(code: 0x3E) // F4
        case 0xffc2: return RDPKeyboardScancode(code: 0x3F) // F5
        case 0xffc3: return RDPKeyboardScancode(code: 0x40) // F6
        case 0xffc4: return RDPKeyboardScancode(code: 0x41) // F7
        case 0xffc5: return RDPKeyboardScancode(code: 0x42) // F8
        case 0xffc6: return RDPKeyboardScancode(code: 0x43) // F9
        case 0xffc7: return RDPKeyboardScancode(code: 0x44) // F10
        case 0xffc8: return RDPKeyboardScancode(code: 0x57) // F11
        case 0xffc9: return RDPKeyboardScancode(code: 0x58) // F12

        // XF86 Media & Volume keys
        case 0x1008FF11: return RDPKeyboardScancode(code: 0x2E, isExtended: true) // Volume Down
        case 0x1008FF12: return RDPKeyboardScancode(code: 0x20, isExtended: true) // Volume Mute
        case 0x1008FF13: return RDPKeyboardScancode(code: 0x30, isExtended: true) // Volume Up
        case 0x1008FF14: return RDPKeyboardScancode(code: 0x22, isExtended: true) // Media Play/Pause
        case 0x1008FF16: return RDPKeyboardScancode(code: 0x10, isExtended: true) // Media Previous Track
        case 0x1008FF17: return RDPKeyboardScancode(code: 0x19, isExtended: true) // Media Next Track

        default: return nil
        }
    }
}
