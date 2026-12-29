import Foundation
import SwiftUI
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Combine
import RDPKit

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Manages a live remote screen sharing session with a Mac.
@MainActor
public final class SessionViewModel: ObservableObject, Identifiable {
    public let device: RemoteDevice
    public nonisolated var id: UUID { device.id }
    let fileTransfers = FileTransferTaskStore()
    lazy var fileUploadCoordinator = AppleFileCopyUploadCoordinator(store: fileTransfers, client: client)
    lazy var fileDownloadCoordinator = AppleFileCopyDownloadCoordinator(store: fileTransfers, client: client)
    @Published var isPreparingFileUpload = false
    @Published var fileUploadNotice: String?
    @Published var fileDownloadNotice: String?
    @Published var downloadedRemoteFiles: [URL] = []
    @Published public internal(set) var pendingRemoteClipboardFileNames: [String] = []
    var pendingRemoteMacClipboardPaths: [String] = []
    var activeUploadAttempts: [String: FileTransferTaskStore.Attempt] = [:]
    var activeDownloadAttempts: [String: FileTransferTaskStore.Attempt] = [:]
    var pendingRFBUploadQueue: [(url: URL, destination: String)] = []
    var pendingRFBAutoDownloadQueue: [(remotePath: String, destination: URL)] = []
    var lastSyncedRemoteFilePaths: [String]?
    var fileUploadPreparationTask: Task<Void, Never>?
    var fileUploadNoticeDismissTask: Task<Void, Never>?
    var fileUploadPreparationID = UUID()
    public let client: RFBClient
    public let rdpClient: RDPClient?
    public nonisolated var isRDP: Bool { device.remoteProtocol == .rdp }
    public nonisolated var framebuffer: Framebuffer {
        if isRDP, let rdp = rdpClient {
            return rdp.framebuffer
        }
        return client.framebuffer
    }
    public var remoteUsername: String? {
        if isRDP {
            return rdpClient?.username ?? device.username
        }
        return client.username
    }
    public let trackpadEngine: TrackpadEngine
    public let curtainManager: CurtainModeManager
    public let multiDisplayManager: MultiDisplayManager
    public let remoteInteraction = PassthroughSubject<Void, Never>()
    public let pencilToolbarToggle = PassthroughSubject<CGPoint?, Never>()
    public let metrics: PerformanceMetrics
    public let metalRenderer: MetalScreenRenderer?

    public enum ActiveModalSheet: String, Identifiable, Sendable {
        case logs
        case keyboardCustomization
        case displayQuality
        case fileUpload
        case fileDownload
        case quickSnippets

        public var id: String { rawValue }
    }

    @Published public var activeModalSheet: ActiveModalSheet?
    @Published public var droppedUploadURLs: [URL] = []
    @Published public var passwordSaveNotice: String?
    @Published public var sessionState: RFBClient.State = .disconnected
    @Published public private(set) var isAwaitingAutomaticReconnect = false
    @Published public private(set) var sshPrompt: SessionSSHPrompt?
    private var sshPasswordContinuation: CheckedContinuation<String?, Never>?
    private var sshHostContinuation: CheckedContinuation<Bool, Never>?
    private var sshSetupTask: Task<Void, Never>?
    private var reconnectPolicy = SessionReconnectPolicy()
    private var automaticReconnectTask: Task<Void, Never>?
    private var automaticReconnectIdentity = UUID()
    private var sessionLifecycleActive = false
    private var sshTunnel: SSHForwardingTunnel?
    private var sshGeneration = UUID()
    private let sshCredentials: SSHCredentialStore
    private let sshTrust: SSHHostTrustStore
    private let initialSSHPassword: String?
    private let initialSSHPrivateKey: Data?
    @Published public var currentImage: CGImage?
    @Published public var hasReceivedFirstFrame: Bool = false
    @Published public private(set) var hasEstablishedDesktopInLifecycle: Bool = false
    @Published public var downloadProgress: (current: Double, total: Double)? = nil
    @Published public var inputMode: TrackpadEngine.Mode = .trackpad {
        didSet {
            trackpadEngine.releaseAllButtons()
            trackpadEngine.mode = inputMode
        }
    }
    @Published public var isObserveOnly = false {
        didSet {
            releaseToolbarHeldKeys()
            releaseAllModifiers()
            trackpadEngine.releaseAllButtons()
            if isObserveOnly { stopFileTransfers(); isKeyboardVisible = false }
            updateClipboardPollingActivity()
            client.setInputEnabled(allowsRemoteInput)
            rdpClient?.setInputEnabled(allowsRemoteInput)
            inputGeneration = UUID()
        }
    }
    @Published public var isRemoteAudioEnabled: Bool
    @Published public var isRemoteAudioMuted: Bool = false {
        // The session menu binds this directly, so flush already-queued audio here rather than in the toggle helpers.
        didSet {
            if isRemoteAudioMuted, !oldValue {
                rdpAudioPlayer?.reset()
            }
        }
    }
    @Published public var autoFitResolution: Bool
    private var rdpAudioPlayer: RDPAudioPlayer?
    private var pointerButtonsForModifiers: RFBConstants.ButtonMask = []
    private var toolbarHeldKeys: Set<UInt32> = []
    private var pendingModifierWheels = 0
    private var modifierWheelGeneration = UUID()
    private var cmdGeneration = UUID(), optGeneration = UUID(), ctrlGeneration = UUID(), shiftGeneration = UUID()
    private struct OnceModifierSnapshot: Sendable {
        let cmd: UUID?, opt: UUID?, ctrl: UUID?, shift: UUID?
        var isEmpty: Bool { cmd == nil && opt == nil && ctrl == nil && shift == nil }
    }
    private var onceModifierSnapshot: OnceModifierSnapshot {
        OnceModifierSnapshot(cmd: cmdState == .activeOnce ? cmdGeneration : nil,
            opt: optState == .activeOnce ? optGeneration : nil,
            ctrl: ctrlState == .activeOnce ? ctrlGeneration : nil,
            shift: shiftState == .activeOnce ? shiftGeneration : nil)
    }
    @Published public var isKeyboardVisible: Bool = false {
        didSet { if !isKeyboardVisible { releaseToolbarHeldKeys() } }
    }
    @Published public var showShortcutsMenu: Bool = false
    @Published public var showDisplaysMenu: Bool = false
    @Published public var isTextInputBarVisible: Bool = false
    @Published public var textInputBuffer: String = ""
    @Published public var clipboardTransferNotice: String?

    // Automatic Bidirectional Text Clipboard Sync (Default: ON)
    nonisolated public static let autoClipboardSyncKey = "aetherscreens.auto-clipboard-sync"
    @Published public var isAutoClipboardSyncEnabled: Bool = UserDefaults.standard.object(forKey: SessionViewModel.autoClipboardSyncKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(isAutoClipboardSyncEnabled, forKey: SessionViewModel.autoClipboardSyncKey)
            updateClipboardPollingActivity()
            if isAutoClipboardSyncEnabled {
                syncLocalClipboardIfNeeded()
            }
        }
    }

    // Automatic Remote-to-Local File Download on Remote Copy (Default: OFF so remote file copies do not unexpectedly download to local disk)
    nonisolated public static let autoRemoteFileSyncKey = "aetherscreens.auto-remote-file-sync"
    @Published public var isAutoRemoteFileSyncEnabled: Bool = UserDefaults.standard.object(forKey: SessionViewModel.autoRemoteFileSyncKey) as? Bool ?? false {
        didSet {
            UserDefaults.standard.set(isAutoRemoteFileSyncEnabled, forKey: SessionViewModel.autoRemoteFileSyncKey)
            rdpClient?.autoDownloadRemoteFiles = isAutoRemoteFileSyncEnabled
        }
    }
    public internal(set) var lastSentClipboardText: String?
    public private(set) var lastReceivedClipboardText: String?
    private var clipboardPollingTask: Task<Void, Never>?
    var isClipboardPollingActiveForTesting: Bool { clipboardPollingTask != nil }
    private var pendingRemoteClipboardRefreshTask: Task<Void, Never>?
    private var focusClipboardCancellables = Set<AnyCancellable>()
    private var hardwareHeldModifiers: Set<UInt32> = []
    public var defaultRemoteFileSyncDestination: String {
        if let recent = FileTransferHistoryStore.shared.recentUploadDestinations.first,
           recent.hasPrefix("/") || recent.hasPrefix("~/") {
            return recent
        }
        return "~/Desktop"
    }

    // 3-State Modifiers (Screens Sticky Keys)
    public enum ModifierState: Equatable, Sendable {
        case inactive
        case activeOnce // active for the next key or completed mouse action
        case locked     // double-tapped, stays active indefinitely
    }

    @Published public var cmdState: ModifierState = .inactive { didSet { cmdGeneration = UUID() } }
    @Published public var optState: ModifierState = .inactive { didSet { optGeneration = UUID() } }
    @Published public var ctrlState: ModifierState = .inactive { didSet { ctrlGeneration = UUID() } }
    @Published public var shiftState: ModifierState = .inactive { didSet { shiftGeneration = UUID() } }

    // Backward-compatibility computed booleans
    public var isCmdActive: Bool { cmdState != .inactive }
    public var isOptActive: Bool { optState != .inactive }
    public var isCtrlActive: Bool { ctrlState != .inactive }
    public var isShiftActive: Bool { shiftState != .inactive }

    // Zoom and pan
    @Published public var isFullscreen = false
    @Published public var zoomScale: CGFloat = 1.0
    @Published public var viewOffset: CGSize = .zero

    // Active Display Crop Rect (if specific display is selected)
    @Published public var activeCropRect: CGRect? = nil

    // Password Prompt Sheet State
    @Published public var isPromptingPassword: Bool = false
    @Published public var passwordPromptError: String? = nil
    private var passwordContinuation: ((String?) -> Void)? = nil
    @Published public var requiresMacAccountPrompt = false
    private var macAccountContinuation: ((String?, String?) -> Void)?

    public var allowsOptionalMacAccountPrompt: Bool {
        !isRDP && !requiresMacAccountPrompt && device.deviceType == .mac
            && (client.username ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (client.serverSupportsMacAccountAuth || passwordContinuation == nil)
    }

    @Published public var actualSizeZoomScale: CGFloat = 2
    public let preferredScalingMode: RemoteDevice.DisplayScalingMode
    private var hasAppliedInitialScalingMode = false
    @Published public var isPanningViewport: Bool = false {
        didSet {
            if isPanningViewport {
                trackpadEngine.releaseAllButtons()
                resetPendingModifierWheels()
            }
            pointerButtonsForModifiers = []
            client.setPointerInputEnabled(!isPanningViewport)
            rdpClient?.setPointerInputEnabled(!isPanningViewport)
        }
    }
    @Published public private(set) var inputGeneration = UUID() {
        didSet {
            pointerButtonsForModifiers = []
            client.cancelPendingWheelEvents()
            rdpClient?.cancelPendingWheelEvents()
            resetPendingModifierWheels()
            releaseToolbarHeldKeys()
        }
    }
    private let thumbnailSnapshots = ThumbnailSnapshotScheduler()
    private var thumbnailCadence = ThumbnailSnapshotCadence()
    private let frameUpdateGate = FrameUpdateGate()
    private let fallbackFramePipeline = FallbackFramePipeline()
    /// Additional display surfaces subscribe without invalidating the whole UI per frame.
    public let frameUpdates = PassthroughSubject<Void, Never>()
    public let pointerUpdates = PassthroughSubject<CGPoint, Never>()
    public let cursorUpdates = CurrentValueSubject<RFBRemoteCursor?, Never>(nil)
    @Published public private(set) var remoteDesktopSize = CGSize.zero

    public let isTemporary: Bool
    @Published public var keyboardConfiguration: KeyboardToolbarConfiguration {
        didSet {
            // A hidden sticky key must never leave the remote modifier held.
            if keyboardConfiguration.items != oldValue.items { releaseAllModifiers() }
            if !isTemporary { keyboardStore.save(keyboardConfiguration, for: device.id) }
        }
    }
    private let keyboardStore: KeyboardToolbarStore
    private let displayQualityStore: DisplayQualityStore
    @Published public private(set) var displayColorDepth: RFBColorDepth = .fullColor
    @Published public private(set) var automaticDisplayQuality = false
    private var adaptiveDisplayQuality = AdaptiveDisplayQuality()
    let clipboardReader: @MainActor @Sendable () -> String?
    let clipboardWriter: @MainActor @Sendable (String) -> Void
    let clipboardFilesReader: @MainActor @Sendable () -> [URL]?
    let clipboardChangeCount: @MainActor @Sendable () -> Int?
    let clipboardIsConcealed: @MainActor @Sendable () -> Bool
    var lastObservedClipboardChangeCount: Int?
    let clipboardFilesWriter: @MainActor @Sendable ([URL]) -> Void
    var lastSentClipboardFileURLs: [URL]?
    var lastReceivedClipboardFileURLs: [URL]?
    public var canRememberPassword: Bool { !isTemporary }
    private let deviceStore: DeviceStore
    nonisolated let callbackGeneration = SessionCallbackGeneration()
    private nonisolated let lockShortcutGeneration = SessionCallbackGeneration()
    private nonisolated let foregroundGeneration = SessionCallbackGeneration()
    private nonisolated let qualityGeneration = SessionCallbackGeneration()
    @Published public private(set) var isForegroundSession = true
    /// Set while the app lock hides this session; the connection stays up but nothing crosses it.
    @Published public private(set) var isSuspendedByAppLock = false
    /// Remote input is sent only by the selected, unlocked, controlling session.
    var allowsRemoteInput: Bool { isForegroundSession && !isObserveOnly && !isSuspendedByAppLock }

    public init(device: RemoteDevice, password: String?, isTemporary: Bool = false,
                deviceStore: DeviceStore = .shared, keyboardStore: KeyboardToolbarStore = .shared,
                clipboardWriter: (@MainActor @Sendable (String) -> Void)? = nil,
                clipboardReader: (@MainActor @Sendable () -> String?)? = nil,
                clipboardFilesWriter: (@MainActor @Sendable ([URL]) -> Void)? = nil,
                clipboardFilesReader: (@MainActor @Sendable () -> [URL]?)? = nil,
                clipboardChangeCount: (@MainActor @Sendable () -> Int?)? = nil,
                clipboardIsConcealed: (@MainActor @Sendable () -> Bool)? = nil,
                displayQualityStore: DisplayQualityStore = .shared,
                sshCredentials: SSHCredentialStore = .shared,
                sshTrust: SSHHostTrustStore = .shared,
                initialSSHPassword: String? = nil, initialSSHPrivateKey: Data? = nil,
                sessionPreferences: AppSessionPreferences? = nil) {
        self.device = device
        self.sshCredentials = sshCredentials
        self.sshTrust = sshTrust
        self.initialSSHPassword = initialSSHPassword
        self.initialSSHPrivateKey = initialSSHPrivateKey
        let prefs = sessionPreferences ?? AppSessionPreferences.shared
        self.preferredScalingMode = device.defaultScalingMode ?? prefs.defaultScalingMode
        let initialObserveOnly = device.defaultObserveOnly ?? prefs.defaultObserveOnly
        self.isTemporary = isTemporary
        self.deviceStore = deviceStore
        self.keyboardStore = keyboardStore
        self.displayQualityStore = displayQualityStore
        let initialColorDepth: RFBColorDepth = isTemporary ? .fullColor : displayQualityStore.load(for: device.id)
        self.displayColorDepth = initialColorDepth
        self.automaticDisplayQuality = !isTemporary && displayQualityStore.loadAutomatic(for: device.id)
        self.clipboardReader = clipboardReader ?? {
            #if canImport(UIKit)
            return UIPasteboard.general.string
            #elseif canImport(AppKit)
            return NSPasteboard.general.string(forType: .string)
            #else
            return nil
            #endif
        }
        self.clipboardWriter = clipboardWriter ?? { text in
            #if canImport(UIKit)
            UIPasteboard.general.string = text
            #elseif canImport(AppKit)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            #endif
        }
        self.clipboardFilesReader = clipboardFilesReader ?? (clipboardReader != nil ? { @MainActor in nil } : { @MainActor in
            #if canImport(AppKit)
            return (NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: nil) as? [URL])?.filter { $0.isFileURL }
            #else
            return nil
            #endif
        })
        self.clipboardFilesWriter = clipboardFilesWriter ?? (clipboardWriter != nil ? { @MainActor _ in } : { @MainActor urls in
            #if canImport(AppKit)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects(urls as [NSURL])
            #endif
        })
        // An injected reader replaces the system pasteboard, so its change count and markers do not apply.
        let usesSystemPasteboard = clipboardReader == nil && clipboardFilesReader == nil
        self.clipboardChangeCount = clipboardChangeCount ?? (usesSystemPasteboard ? {
            #if canImport(UIKit)
            return UIPasteboard.general.changeCount
            #elseif canImport(AppKit)
            return NSPasteboard.general.changeCount
            #else
            return nil
            #endif
        } : { nil })
        self.clipboardIsConcealed = clipboardIsConcealed ?? (usesSystemPasteboard ? {
            #if canImport(AppKit)
            let types = Set((NSPasteboard.general.types ?? []).map(\.rawValue))
            return !types.isDisjoint(with: SessionViewModel.concealedPasteboardTypes)
            #else
            return false
            #endif
        } : { false })
        self.keyboardConfiguration = isTemporary ? KeyboardToolbarConfiguration() : keyboardStore.load(for: device.id)
        let rfb = RFBClient(
            host: device.host,
            port: device.port,
            password: password,
            username: device.username,
            colorDepth: initialColorDepth,
            requiresLoopbackForwarding: device.ssh != nil
        )
        self.client = rfb
        let isRDP = device.remoteProtocol == .rdp
        let audioPref = device.remoteAudioEnabled ?? isRDP
        self.isRemoteAudioEnabled = audioPref
        self.isRemoteAudioMuted = false
        self.autoFitResolution = device.autoFitResolution ?? false
        let initialDesktopSize: CGSize
        if isRDP {
            let rdpWidth = device.desktopWidth ?? 1920
            let rdpHeight = device.desktopHeight ?? 1080
            initialDesktopSize = CGSize(width: rdpWidth, height: rdpHeight)
            self.rdpClient = RDPClient(
                host: device.host,
                port: device.port,
                username: device.username,
                password: password,
                width: rdpWidth,
                height: rdpHeight,
                audioEnabled: audioPref,
                sharedDirectoryPath: device.sharedDirectoryPath,
                sharedDirectoryReadOnly: device.sharedDirectoryReadOnly ?? false,
                requiresLoopbackForwarding: device.ssh != nil
            )
            self.rdpAudioPlayer = RDPAudioPlayer()
        } else {
            self.rdpClient = nil
            self.rdpAudioPlayer = nil
            initialDesktopSize = CGSize(width: rfb.framebuffer.width, height: rfb.framebuffer.height)
        }
        self.remoteDesktopSize = initialDesktopSize
        self.trackpadEngine = TrackpadEngine(remoteWidth: initialDesktopSize.width, remoteHeight: initialDesktopSize.height)
        self.curtainManager = CurtainModeManager()
        let displayMgr = MultiDisplayManager()
        if !isTemporary {
            displayMgr.bindDevicePreferences(deviceID: device.id)
        }
        self.multiDisplayManager = displayMgr
        self.metrics = PerformanceMetrics()

        let renderer = MetalScreenRenderer(metrics: self.metrics)
        renderer?.framebuffer = device.remoteProtocol == .rdp ? (self.rdpClient?.framebuffer ?? rfb.framebuffer) : rfb.framebuffer
        self.metalRenderer = renderer

        if initialObserveOnly {
            self.isObserveOnly = true
        }
        setupBindings()
    }

    public func applyInitialScalingModeIfNeeded() {
        guard hasReceivedFirstFrame else { return }
        if preferredScalingMode == .actualSize && !hasAppliedInitialScalingMode && zoomScale == 1.0 {
            zoomScale = actualSizeZoomScale
        }
    }

    public func updateMeasuredActualSizeZoomScale(_ measured: CGFloat) {
        let clamped = max(1, measured)
        if abs(actualSizeZoomScale - clamped) > 0.001 {
            actualSizeZoomScale = clamped
        }
        guard hasReceivedFirstFrame, !hasAppliedInitialScalingMode else { return }
        hasAppliedInitialScalingMode = true
        if preferredScalingMode == .actualSize {
            zoomScale = clamped
        }
    }

    public func markUserAdjustedZoom() {
        hasAppliedInitialScalingMode = true
    }

    private func setupBindings() {
        // Handle pointer events from trackpad engine
        trackpadEngine.onPointerEvent = { [weak self] mask, x, y in
            // Session-owned gestures are delivered by native UI handlers on the
            // main actor. Preserve event order without adding an asynchronous hop.
            MainActor.assumeIsolated {
                self?.sendNativePointer(buttonMask: mask, x: x, y: y)
            }
        }

        // Handle Curtain Mode toggle
        curtainManager.onCurtainStateChanged = { [weak self] isActive in
            guard let self else { return }
            let generation = self.callbackGeneration.capture()
            let foreground = self.foregroundGeneration.capture()
            let shortcut = self.lockShortcutGeneration.advance()
            Task { @MainActor [weak self] in
                guard let self, isActive, self.curtainManager.isCurtainActive,
                      self.callbackGeneration.matches(generation),
                      self.foregroundGeneration.matches(foreground),
                      self.lockShortcutGeneration.matches(shortcut) else { return }
                // Send only the latest intentional Lock Screen shortcut.
                if self.isRDP || self.device.deviceType == .windows {
                    self.executeWindowsShortcut(.lockWorkstation)
                } else {
                    self.executeShortcut(.lockScreen)
                }
            }
        }

        // Selection and server layout callbacks share the session generation guard.
        multiDisplayManager.onDisplaySelected = { [weak self] _ in
            guard let self else { return }
            // Release at the transport's last global position and invalidate queued
            // wheels before the UI task clears local drag state in the new crop.
            self.client.setPointerInputEnabled(false)
            let generation = self.callbackGeneration.capture()
            Task { @MainActor [weak self] in
                guard let self, self.callbackGeneration.matches(generation) else { return }
                self.applyDisplaySelection(resetInput: true)
            }
        }
        client.onDisplayLayoutReceived = { [weak self] layout in
            guard let self else { return }
            let generation = self.callbackGeneration.capture()
            Task { @MainActor [weak self] in
                guard let self, self.callbackGeneration.matches(generation) else { return }
                let fbSize = CGSize(width: self.client.framebuffer.width, height: self.client.framebuffer.height)
                if fbSize.width > 0, fbSize.height > 0, self.remoteDesktopSize != fbSize {
                    self.remoteDesktopSize = fbSize
                }
                if let layout { self.multiDisplayManager.updateFromLayout(layout) }
                else { self.multiDisplayManager.reset(width: self.client.framebuffer.width, height: self.client.framebuffer.height) }
                self.applyDisplaySelection()
            }
        }

        // Handle RFB client state changes
        client.onStateChanged = { [weak self] state in
            guard let self else { return }
            let generation = self.callbackGeneration.capture()
            Task { @MainActor [weak self] in
                guard let self, self.callbackGeneration.matches(generation) else { return }
                self.sessionState = state
                if state == .connected { self.metalRenderer?.setUploadBufferCachingEnabled(true) }
                let stopped: Bool
                switch state {
                case .disconnected, .failed: stopped = true
                default: stopped = false
                }
                if stopped {
                    self.pendingRemoteClipboardFileNames = []
                    self.pendingRemoteMacClipboardPaths = []
                    self.stopFileTransfers()
                    self.cursorUpdates.send(nil)
                    self.metalRenderer?.setUploadBufferCachingEnabled(false)
                    self.resetPendingModifierWheels()
                    self.metrics.reset()
                    self.releaseToolbarHeldKeys()
                    self.releaseAllModifiers()
                    self.trackpadEngine.releaseAllButtons()
                    self.inputGeneration = UUID()
                    self.scheduleAutomaticReconnect()
                }
                if state == .connected {
                    if !self.isTemporary {
                        self.deviceStore.recordConnection(for: self.device)
                    }
                    if !self.isObserveOnly {
                        _ = self.curtainManager.activateForDeviceConnectIfConfigured(self.device)
                    }
                }
            }
        }

        // Handle Interactive VNC Password Prompt from Server
        client.onRequestPassword = { [weak self] continuation in
            guard let self else { continuation(nil); return }
            let generation = self.callbackGeneration.capture()
            Task { @MainActor [weak self] in
                guard let self, self.callbackGeneration.matches(generation) else {
                    continuation(nil)
                    return
                }
                self.passwordContinuation = continuation
                self.cancelAutomaticReconnect()
                self.requiresMacAccountPrompt = false
                self.passwordPromptError = nil
                self.isPromptingPassword = true
            }
        }

        client.onRequestMacAccount = { [weak self] continuation in
            guard let self else { continuation(nil, nil); return }
            let generation = self.callbackGeneration.capture()
            Task { @MainActor [weak self] in
                guard let self, self.callbackGeneration.matches(generation) else { continuation(nil, nil); return }
                self.macAccountContinuation = continuation
                self.cancelAutomaticReconnect()
                self.requiresMacAccountPrompt = true
                self.passwordPromptError = nil
                self.isPromptingPassword = true
            }
        }

        let sessionMetrics = metrics
        client.onBytesReceived = { count in sessionMetrics.recordBytesReceived(count) }
        client.onPixelTransferSample = { [weak self] bytes, duration in
            guard let self else { return }
            let generation = self.callbackGeneration.capture()
            let foreground = self.foregroundGeneration.capture()
            let quality = self.qualityGeneration.capture()
            Task { @MainActor [weak self] in
                guard let self, self.callbackGeneration.matches(generation),
                      self.foregroundGeneration.matches(foreground), self.isForegroundSession,
                      self.qualityGeneration.matches(quality),
                      self.automaticDisplayQuality, self.client.state == .connected,
                      !self.client.isNativeDisplaySession else { return }
                if let level = self.adaptiveDisplayQuality.sample(bytes: bytes, payloadDuration: duration,
                    now: ProcessInfo.processInfo.systemUptime, foreground: true) {
                    self.client.setCompressionQuality(jpegQuality: level.rawValue)
                }
            }
        }
        client.onTransportRTT = { [weak self] milliseconds in
            guard let self else { return }
            let generation = self.callbackGeneration.capture()
            Task { @MainActor [weak self] in
                guard let self, self.callbackGeneration.matches(generation),
                      self.client.state == .connected else { return }
                self.metrics.recordLatency(ms: milliseconds)
            }
        }

        // Handle incoming frame download progress
        client.onDownloadProgress = { [weak self] current, total in
            guard let self else { return }
            let generation = self.callbackGeneration.capture()
            Task { @MainActor [weak self] in
                guard let self, self.callbackGeneration.matches(generation) else { return }
                guard !self.hasReceivedFirstFrame else { return }
                self.downloadProgress = (current, total)
            }
        }

        // Handle incoming screen frame updates
        let renderer = metalRenderer
        client.onFrameUpdated = { [weak self] in
            guard let self else { return }
            renderer?.notifyFrameUpdated()
            guard let generation = self.callbackGeneration.scheduleFrame(gate: self.frameUpdateGate) else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let updates = self.frameUpdateGate.consume(generation: generation)
                guard updates > 0, self.callbackGeneration.matches(generation) else { return }
                self.frameUpdates.send()
                if !self.hasReceivedFirstFrame {
                    self.hasReceivedFirstFrame = true
                    self.hasEstablishedDesktopInLifecycle = true
                    self.reconnectPolicy.receivedDesktop()
                    self.cancelAutomaticReconnect()
                    self.applyInitialScalingModeIfNeeded()
                }
                if self.downloadProgress != nil { self.downloadProgress = nil }
                if self.metalRenderer == nil {
                    self.fallbackFramePipeline.submit(framebuffer: self.client.framebuffer, generation: generation) { [weak self] image, expected in
                        MainActor.assumeIsolated {
                            guard let self, self.callbackGeneration.matches(expected) else { return }
                            self.currentImage = image
                        }
                    }
                }

                let w = self.client.framebuffer.width
                let h = self.client.framebuffer.height
                let size = CGSize(width: w, height: h)
                if self.remoteDesktopSize != size {
                    self.remoteDesktopSize = size
                    if self.activeCropRect == nil {
                        self.trackpadEngine.remoteWidth = CGFloat(w)
                        self.trackpadEngine.remoteHeight = CGFloat(h)
                        self.trackpadEngine.resetCursor()
                    }
                    self.multiDisplayManager.updateFromFramebuffer(width: w, height: h)
                }

                // Periodically save thumbnail for device list view
                if !self.isTemporary && self.thumbnailCadence.shouldCapture(
                    at: ProcessInfo.processInfo.systemUptime) {
                    let framebuffer = self.client.framebuffer
                    let deviceId = self.device.id
                    self.thumbnailSnapshots.schedule {
                        if let image = framebuffer.makeCGImage() {
                            ThumbnailStore.shared.saveThumbnail(image, for: deviceId)
                        }
                    }
                }
            }
        }

        client.onCursorReceived = { [weak self] cursor in
            guard let self else { return }
            let generation = self.callbackGeneration.capture()
            Task { @MainActor [weak self] in
                guard let self, self.callbackGeneration.matches(generation),
                      self.client.state == .connected else { return }
                self.cursorUpdates.send(cursor)
            }
        }

        // Handle incoming clipboard text
        client.onClipboardReceived = { [weak self] text in
            guard let self else { return }
            let generation = self.callbackGeneration.capture()
            let foreground = self.foregroundGeneration.capture()
            Task { @MainActor [weak self] in
                guard let self, self.callbackGeneration.matches(generation),
                      self.foregroundGeneration.matches(foreground), self.isForegroundSession,
                      !self.isSuspendedByAppLock,
                      self.client.state == .connected else { return }
                // Do not wipe the local pasteboard when the remote Mac sends an empty archive
                // (e.g. after copying a file or image that Screen Sharing omits from 0x1f).
                guard !text.isEmpty else { return }
                self.pendingRemoteMacClipboardPaths = []
                self.pendingRemoteClipboardFileNames = []
                self.lastReceivedClipboardText = text
                self.lastReceivedClipboardFileURLs = nil
                self.clipboardWriter(text)
                self.lastObservedClipboardChangeCount = self.clipboardChangeCount()
            }
        }

        // Handle incoming remote Mac clipboard file URLs (staged for on-demand pull by default; auto-downloaded only when isAutoRemoteFileSyncEnabled is explicitly turned ON)
        client.onRemoteFileClipboardReceived = { [weak self] paths in
            guard let self else { return }
            let generation = self.callbackGeneration.capture()
            let foreground = self.foregroundGeneration.capture()
            Task { @MainActor [weak self] in
                guard let self, self.callbackGeneration.matches(generation),
                      self.foregroundGeneration.matches(foreground),
                      self.isForegroundSession,
                      !self.isObserveOnly,
                      !self.isSuspendedByAppLock,
                      self.client.state == .connected else { return }
                let validPaths = paths.filter { $0.hasPrefix("/") && !$0.utf8.contains(0) && Data($0.utf8).count < 200 }
                self.pendingRemoteMacClipboardPaths = validPaths
                self.pendingRemoteClipboardFileNames = validPaths.map { ($0 as NSString).lastPathComponent }
                guard self.isAutoRemoteFileSyncEnabled else { return }
                self.handleRemoteMacClipboardFiles(validPaths)
            }
        }

        if let rdpClient {
            setupRDPBindings(rdpClient)
        }
    }

    private func setupRDPBindings(_ rdp: RDPClient) {
        rdp.autoDownloadRemoteFiles = isAutoRemoteFileSyncEnabled
        rdp.onStateChanged = { [weak self] state in
            guard let self else { return }
            let generation = self.callbackGeneration.capture()
            Task { @MainActor [weak self] in
                guard let self, self.callbackGeneration.matches(generation) else { return }
                switch state {
                case .disconnected: self.sessionState = .disconnected
                case .connecting: self.sessionState = .connecting
                case .authenticating: self.sessionState = .authenticating
                case .connected: self.sessionState = .connected
                case .failed(let err): self.sessionState = .failed(err)
                }
                if self.sessionState == .connected {
                    self.metalRenderer?.setUploadBufferCachingEnabled(true)
                    if !self.isTemporary {
                        self.deviceStore.recordConnection(for: self.device)
                    }
                }
                let stopped: Bool
                switch state {
                case .disconnected, .failed: stopped = true
                default: stopped = false
                }
                if stopped {
                    self.pendingRemoteClipboardFileNames = []
                    self.pendingRemoteMacClipboardPaths = []
                    self.stopFileTransfers()
                    self.cursorUpdates.send(nil)
                    self.metalRenderer?.setUploadBufferCachingEnabled(false)
                    self.resetPendingModifierWheels()
                    self.metrics.reset()
                    self.releaseToolbarHeldKeys()
                    self.releaseAllModifiers()
                    self.trackpadEngine.releaseAllButtons()
                    self.inputGeneration = UUID()
                    self.scheduleAutomaticReconnect()
                }
            }
        }

        rdp.onFrameUpdated = { [weak self] in
            guard let self else { return }
            self.metalRenderer?.notifyFrameUpdated()
            guard let generation = self.callbackGeneration.scheduleFrame(gate: self.frameUpdateGate) else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let updates = self.frameUpdateGate.consume(generation: generation)
                guard updates > 0, self.callbackGeneration.matches(generation) else { return }
                self.frameUpdates.send()
                if !self.hasReceivedFirstFrame {
                    self.hasReceivedFirstFrame = true
                    self.hasEstablishedDesktopInLifecycle = true
                    self.reconnectPolicy.receivedDesktop()
                    self.cancelAutomaticReconnect()
                    self.applyInitialScalingModeIfNeeded()
                }
                if self.downloadProgress != nil { self.downloadProgress = nil }
                if self.metalRenderer == nil {
                    self.fallbackFramePipeline.submit(framebuffer: self.framebuffer, generation: generation) { [weak self] image, expected in
                        MainActor.assumeIsolated {
                            guard let self, self.callbackGeneration.matches(expected) else { return }
                            self.currentImage = image
                        }
                    }
                }

                let w = self.framebuffer.width
                let h = self.framebuffer.height
                let size = CGSize(width: w, height: h)
                if self.remoteDesktopSize != size {
                    self.remoteDesktopSize = size
                    if self.activeCropRect == nil {
                        self.trackpadEngine.remoteWidth = CGFloat(w)
                        self.trackpadEngine.remoteHeight = CGFloat(h)
                        self.trackpadEngine.resetCursor()
                    }
                    self.multiDisplayManager.updateFromFramebuffer(width: w, height: h)
                }

                if !self.isTemporary && self.thumbnailCadence.shouldCapture(at: ProcessInfo.processInfo.systemUptime) {
                    let fb = self.framebuffer
                    let deviceId = self.device.id
                    self.thumbnailSnapshots.schedule {
                        if let image = fb.makeCGImage() {
                            ThumbnailStore.shared.saveThumbnail(image, for: deviceId)
                        }
                    }
                }
            }
        }

        let sessionMetrics = metrics
        rdp.onBytesReceived = { count in sessionMetrics.recordBytesReceived(count) }
        rdp.onTransportRTT = { [weak self] milliseconds in
            guard let self else { return }
            let generation = self.callbackGeneration.capture()
            Task { @MainActor [weak self] in
                guard let self, self.callbackGeneration.matches(generation),
                      self.sessionState == .connected else { return }
                self.metrics.recordLatency(ms: milliseconds)
            }
        }

        rdp.onCursorReceived = { [weak self] cursor in
            guard let self else { return }
            let generation = self.callbackGeneration.capture()
            Task { @MainActor [weak self] in
                guard let self, self.callbackGeneration.matches(generation),
                      self.sessionState == .connected else { return }
                self.cursorUpdates.send(cursor)
            }
        }

        rdp.onClipboardReceived = { [weak self] text in
            guard let self else { return }
            let generation = self.callbackGeneration.capture()
            let foreground = self.foregroundGeneration.capture()
            Task { @MainActor [weak self] in
                guard let self, self.callbackGeneration.matches(generation),
                      self.foregroundGeneration.matches(foreground), self.isForegroundSession,
                      !self.isSuspendedByAppLock,
                      self.sessionState == .connected else { return }
                self.pendingRemoteClipboardFileNames = []
                self.lastReceivedClipboardText = text
                self.lastReceivedClipboardFileURLs = nil
                self.clipboardWriter(text)
                self.lastObservedClipboardChangeCount = self.clipboardChangeCount()
            }
        }

        rdp.onRemoteClipboardFilesAvailable = { [weak self] descriptors in
            guard let self else { return }
            let names = descriptors.filter { !$0.isDirectory }.map(\.fileName)
            let generation = self.callbackGeneration.capture()
            Task { @MainActor [weak self] in
                guard let self, self.callbackGeneration.matches(generation),
                      self.sessionState == .connected else { return }
                self.pendingRemoteClipboardFileNames = names
            }
        }

        rdp.onRemoteFilesAdvertised = { [weak self] descriptors in
            guard let self else { return }
            Task { @MainActor [weak self] in
                guard let self, self.isForegroundSession, self.sessionState == .connected else { return }
                for desc in descriptors where !desc.isDirectory {
                    let job = FileTransferJob(direction: .download, filename: desc.fileName, totalBytes: desc.fileSize)
                    if let attempt = self.fileTransfers.register(job, cancel: { [weak self] in
                        self?.rdpClient?.cancelFileDownload()
                    }) {
                        self.activeDownloadAttempts[desc.fileName] = attempt
                        if desc.fileSize == 0 {
                            self.fileTransfers.recordProgress(0, for: attempt)
                        }
                    }
                }
            }
        }

        let downloadGate = RDPProgressGate()
        rdp.onFileDownloadProgress = { [weak self] fileName, offset, total in
            guard let self, downloadGate.shouldPublish(fileName: fileName, offset: offset, total: total) else { return }
            Task { @MainActor [weak self] in
                guard let self, let attempt = self.activeDownloadAttempts[fileName] else { return }
                self.fileTransfers.recordProgress(offset, for: attempt)
            }
        }

        let uploadGate = RDPProgressGate()
        rdp.onFileUploadProgress = { [weak self] fileName, offset, total in
            guard let self, uploadGate.shouldPublish(fileName: fileName, offset: offset, total: total) else { return }
            Task { @MainActor [weak self] in
                guard let self, let attempt = self.activeUploadAttempts[fileName] else { return }
                self.fileTransfers.recordProgress(offset, for: attempt)
                if offset >= total {
                    self.fileTransfers.complete(attempt)
                    self.activeUploadAttempts.removeValue(forKey: fileName)
                    let jobID = attempt.jobID
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 2_500_000_000)
                        withAnimation(.easeOut(duration: 0.2)) {
                            self?.fileTransfers.dismiss(jobID)
                        }
                    }
                }
            }
        }

        rdp.onClipboardFilesReceived = { [weak self] urls in
            guard let self else { return }
            let generation = self.callbackGeneration.capture()
            let foreground = self.foregroundGeneration.capture()
            Task { @MainActor [weak self] in
                guard let self, self.callbackGeneration.matches(generation),
                      self.foregroundGeneration.matches(foreground), self.isForegroundSession,
                      !self.isSuspendedByAppLock,
                      self.sessionState == .connected else { return }
                self.pendingRemoteClipboardFileNames = []
                self.lastReceivedClipboardFileURLs = urls
                self.downloadedRemoteFiles = urls
                self.clipboardFilesWriter(urls)
                self.lastReceivedClipboardText = self.clipboardReader()
                self.lastObservedClipboardChangeCount = self.clipboardChangeCount()
                for url in urls {
                    let name = url.lastPathComponent
                    let matchingKeys = self.activeDownloadAttempts.keys.filter { key in
                        key == name || key.hasPrefix(name + "\\") || key.hasPrefix(name + "/")
                    }
                    for key in matchingKeys {
                        if let attempt = self.activeDownloadAttempts.removeValue(forKey: key) {
                            let saved = FileTransferTaskStore.SavedFile(url: url, accessRoot: url.deletingLastPathComponent())
                            self.fileTransfers.complete(attempt, savedFile: saved)
                            let jobID = attempt.jobID
                            Task { @MainActor [weak self] in
                                try? await Task.sleep(nanoseconds: 3_500_000_000)
                                withAnimation(.easeOut(duration: 0.2)) {
                                    self?.fileTransfers.dismiss(jobID)
                                }
                            }
                        }
                    }
                }
                let count = urls.count
                let message: String
                if count == 1, let name = urls.first?.lastPathComponent {
                    message = String(format: AppLocalization.string("File \"%@\" received from Windows."), name)
                } else {
                    message = String(format: AppLocalization.string("%d files received from Windows."), count)
                }
                self.showFileUploadNotice(message)
            }
        }

        rdp.onClipboardFilesDownloadFailed = { [weak self] in
            guard let self else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let pending = Array(self.activeDownloadAttempts.values)
                self.activeDownloadAttempts.removeAll()
                for attempt in pending {
                    self.fileTransfers.fail(attempt, message: AppLocalization.string("File transfer cancelled or failed."))
                }
            }
        }

        rdp.onAudioSampleReceived = { [weak self] sample in
            guard let self else { return }
            Task { @MainActor [weak self] in
                guard let self, self.isRemoteAudioEnabled, !self.isRemoteAudioMuted, !self.isSuspendedByAppLock else { return }
                _ = try? self.rdpAudioPlayer?.enqueue(sample)
            }
        }
    }

    public func showFileUploadNotice(_ message: String, durationNanoseconds: UInt64 = 2_500_000_000) {
        fileUploadNoticeDismissTask?.cancel()
        fileUploadNotice = message
        fileUploadNoticeDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: durationNanoseconds)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                self?.fileUploadNotice = nil
            }
        }
    }

    private func applyDisplaySelection(resetInput: Bool = false) {
        let display = multiDisplayManager.currentDisplay
        let crop = display.flatMap { $0.id > 0 ? $0.bounds : nil }
        let width = crop?.width ?? CGFloat(framebuffer.width)
        let height = crop?.height ?? CGFloat(framebuffer.height)
        let geometryChanged = crop != activeCropRect || width != trackpadEngine.remoteWidth || height != trackpadEngine.remoteHeight
        guard geometryChanged || resetInput else { return }
        // Release before local coordinates can be translated into a new display.
        client.setPointerInputEnabled(false)
        rdpClient?.setPointerInputEnabled(false)
        defer {
            client.setPointerInputEnabled(!isPanningViewport)
            rdpClient?.setPointerInputEnabled(!isPanningViewport)
        }
        trackpadEngine.releaseAllButtons()
        inputGeneration = UUID()
        guard geometryChanged else { return }
        activeCropRect = crop
        trackpadEngine.remoteWidth = width
        trackpadEngine.remoteHeight = height
        zoomScale = 1
        viewOffset = .zero
        isPanningViewport = false
        let isConnected = isRDP ? sessionState == .connected : client.state == .connected
        if isConnected { trackpadEngine.resetCursor() }
    }

    /// Keep the connection and viewport, but only the selected session may control input or clipboard.
    public func setForegroundSession(_ foreground: Bool) {
        guard foreground != isForegroundSession else { return }
        releaseToolbarHeldKeys()
        releaseAllModifiers()
        trackpadEngine.releaseAllButtons()
        foregroundGeneration.advance()
        inputGeneration = UUID()
        isForegroundSession = foreground
        qualityGeneration.advance()
        adaptiveDisplayQuality.reset()
        updateClipboardPollingActivity()
        if foreground {
            client.setCompressionQuality(jpegQuality: automaticDisplayQuality ? adaptiveDisplayQuality.level.rawValue : nil)
            syncLocalClipboardIfNeeded()
        }
        if !foreground {
            cancelAutomaticReconnect()
            stopFileTransfers()
            isKeyboardVisible = false
            isTextInputBarVisible = false
        }
        client.setInputEnabled(allowsRemoteInput)
        rdpClient?.setInputEnabled(allowsRemoteInput)
        if foreground { scheduleAutomaticReconnect() }
    }

    /// Called when the app lock engages or releases. Held keys are released and transfers stop so a
    /// locked window cannot keep acting on the remote computer.
    public func setSuspendedByAppLock(_ locked: Bool) {
        guard locked != isSuspendedByAppLock else { return }
        if locked {
            releaseToolbarHeldKeys()
            releaseAllModifiers()
            trackpadEngine.releaseAllButtons()
            inputGeneration = UUID()
            stopFileTransfers()
            isKeyboardVisible = false
            isTextInputBarVisible = false
            rdpAudioPlayer?.reset()
        }
        isSuspendedByAppLock = locked
        updateClipboardPollingActivity()
        client.setInputEnabled(allowsRemoteInput)
        rdpClient?.setInputEnabled(allowsRemoteInput)
        if !locked && isForegroundSession { syncLocalClipboardIfNeeded() }
    }

    /// Submit entered password to active RFB handshake
    public func submitPassword(_ pwd: String, rememberInKeychain: Bool, accountUsername: String? = nil) {
        passwordSaveNotice = nil
        let trimmedAccount = accountUsername?.trimmingCharacters(in: .whitespacesAndNewlines)
        if isRDP {
            if let trimmedAccount, !trimmedAccount.isEmpty {
                rdpClient?.username = trimmedAccount
            }
            rdpClient?.password = pwd
            if canRememberPassword {
                if let trimmedAccount, !trimmedAccount.isEmpty, trimmedAccount != device.username {
                    var updated = device
                    updated.username = trimmedAccount
                    updated.authMethod = .windowsCredentials
                    if !deviceStore.updateDevice(updated, password: rememberInKeychain ? pwd : nil) && rememberInKeychain {
                        passwordSaveNotice = "This connection can continue, but its password was not saved to Keychain. Re-enter it after restarting the app."
                    }
                } else if rememberInKeychain {
                    if !deviceStore.updatePassword(pwd, for: device) {
                        passwordSaveNotice = "This connection can continue, but its password was not saved to Keychain. Re-enter it after restarting the app."
                    }
                }
            }
            isPromptingPassword = false
            reconnectSession()
            return
        }
        if let accountContinuation = macAccountContinuation {
            guard let account = trimmedAccount, !account.isEmpty else { return }
            macAccountContinuation = nil
            if canRememberPassword {
                var updated = device
                updated.username = account
                updated.authMethod = .macAccount
                if !deviceStore.updateDevice(updated, password: rememberInKeychain ? pwd : nil) {
                    passwordSaveNotice = "This connection can continue, but its password was not saved to Keychain. Re-enter it after restarting the app."
                }
            }
            isPromptingPassword = false
            accountContinuation(account, pwd)
            return
        }
        if let account = trimmedAccount, !account.isEmpty,
           (client.username ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            client.username = account
            client.password = pwd
            if canRememberPassword {
                var updated = device
                updated.username = account
                updated.authMethod = .macAccount
                if !deviceStore.updateDevice(updated, password: rememberInKeychain ? pwd : nil) && rememberInKeychain {
                    passwordSaveNotice = "This connection can continue, but its password was not saved to Keychain. Re-enter it after restarting the app."
                }
            }
            isPromptingPassword = false
            passwordContinuation = nil
            client.disconnect()
            startSession(preservingReconnectBudget: true)
            return
        }
        client.password = pwd
        if rememberInKeychain && canRememberPassword {
            if !deviceStore.updatePassword(pwd, for: device) {
                passwordSaveNotice = "This connection can continue, but its password was not saved to Keychain. Re-enter it after restarting the app."
            }
        }
        isPromptingPassword = false
        let cont = passwordContinuation
        passwordContinuation = nil
        if case .failed = client.state {
            reconnectSession()
        } else if let cont {
            cont(pwd)
        } else if client.state == .disconnected {
            reconnectSession()
        }
    }

    /// True when an interactive auth continuation is suspended waiting for user input.
    public var hasPendingPasswordPrompt: Bool {
        passwordContinuation != nil || macAccountContinuation != nil
    }

    /// Cancel interactive password prompt
    public func cancelPasswordPrompt() {
        reconnectPolicy.stop()
        cancelAutomaticReconnect()
        clearPasswordPrompt()
        stopFileTransfers()
        client.disconnect()
        rdpClient?.disconnect()
    }

    private func clearPasswordPrompt() {
        isPromptingPassword = false
        let cont = passwordContinuation
        passwordContinuation = nil
        cont?(nil)
        let accountContinuation = macAccountContinuation
        macAccountContinuation = nil
        accountContinuation?(nil, nil)
    }

    /// Move the local viewport without emitting remote pointer events.
    public func panViewport(dx: CGFloat, dy: CGFloat, limitX: CGFloat, limitY: CGFloat) {
        let x = max(-limitX, min(limitX, viewOffset.width))
        let y = max(-limitY, min(limitY, viewOffset.height))
        let updated = CGSize(width: max(-limitX, min(limitX, x + dx)),
                             height: max(-limitY, min(limitY, y + dy)))
        // Repeated motion against a desktop boundary should not invalidate the UI.
        if updated != viewOffset { viewOffset = updated }
    }

    /// Connect to remote Mac
    public func startSession() {
        startSession(preservingReconnectBudget: false)
    }

    private func startSession(preservingReconnectBudget: Bool) {
        cancelAutomaticReconnect()
        qualityGeneration.advance()
        adaptiveDisplayQuality.reset()
        client.setCompressionQuality(jpegQuality: automaticDisplayQuality ? adaptiveDisplayQuality.level.rawValue : nil)
        sessionLifecycleActive = true
        if !preservingReconnectBudget { reconnectPolicy = SessionReconnectPolicy() }
        stopFileTransfers()
        if device.ssh != nil {
            cancelSSHSetup()
            if isRDP {
                rdpClient?.disconnect()
                _ = rdpClient?.configureLoopbackForwarding(port: nil)
            } else {
                client.disconnect()
                _ = client.configureLoopbackForwarding(port: nil)
            }
        }
        isDisconnectRequested = false
        thumbnailCadence = ThumbnailSnapshotCadence()
        startClipboardAutoSyncLoop()
        client.setInputEnabled(allowsRemoteInput)
        resetPendingModifierWheels()
        pointerButtonsForModifiers = []
        fallbackFramePipeline.begin(generation: callbackGeneration.advance(frameGate: frameUpdateGate))
        cursorUpdates.send(nil)
        metrics.reset()
        hasReceivedFirstFrame = false
        downloadProgress = nil
        if !preservingReconnectBudget {
            hasEstablishedDesktopInLifecycle = false
            remoteDesktopSize = .zero
        }
        multiDisplayManager.reset(width: framebuffer.width, height: framebuffer.height)
        if !isTemporary, activeHistoryEntryID == nil {
            activeHistoryEntryID = ConnectionHistoryStore.shared.recordSessionStart(
                deviceID: device.id,
                deviceName: device.name,
                host: device.host,
                port: device.port,
                remoteProtocol: device.remoteProtocol
            )
        }
        if device.wakeBeforeConnect == true, let mac = device.macAddress, !mac.isEmpty {
            WakeOnLANService.wakeDevice(macAddress: mac)
        }
        if isRDP {
            if rdpAudioPlayer == nil && isRemoteAudioEnabled {
                rdpAudioPlayer = RDPAudioPlayer()
            }
            rdpClient?.setInputEnabled(allowsRemoteInput)
            if let settings = device.ssh {
                startSSH(settings)
            } else {
                rdpClient?.connect()
            }
        } else if let settings = device.ssh {
            startSSH(settings)
        } else {
            client.connect()
        }
    }

    /// Reauthenticate without leaving the viewport; also clear held local input.
    public func reconnectSession() {
        releaseToolbarHeldKeys()
        releaseAllModifiers()
        trackpadEngine.releaseAllButtons()
        cancelPasswordPrompt()
        inputGeneration = UUID()
        if curtainManager.isCurtainActive { curtainManager.toggleCurtain() }
        stopFileTransfers()
        if isRDP { rdpClient?.disconnect() }
        else { client.disconnect() }
        startSession()
    }

    public func toggleRemoteAudioMute() {
        isRemoteAudioMuted.toggle()
    }

    public func setRemoteAudioMuted(_ muted: Bool) {
        isRemoteAudioMuted = muted
    }

    public func toggleAutoFitResolution() {
        autoFitResolution.toggle()
    }

    public func updateRemoteDesktopResolution(width: Int, height: Int) {
        guard isRDP else { return }
        rdpClient?.updateDesktopResolution(width: width, height: height)
    }

    public func selectDisplayColorDepth(_ depth: RFBColorDepth) {
        guard isForegroundSession, depth != displayColorDepth else { return }
        if curtainManager.isCurtainActive { curtainManager.toggleCurtain() }
        releaseToolbarHeldKeys()
        releaseAllModifiers()
        trackpadEngine.releaseAllButtons()
        cancelPasswordPrompt()
        inputGeneration = UUID()
        stopFileTransfers()
        client.disconnect()
        guard client.configureColorDepth(depth) else { return }
        displayColorDepth = depth
        if !isTemporary { displayQualityStore.save(depth, for: device.id) }
        startSession()
    }

    public func selectAutomaticDisplayQuality(_ enabled: Bool) {
        guard isForegroundSession, enabled != automaticDisplayQuality,
              !client.isNativeDisplaySession else { return }
        automaticDisplayQuality = enabled
        qualityGeneration.advance()
        adaptiveDisplayQuality.reset()
        if !isTemporary { displayQualityStore.saveAutomatic(enabled, for: device.id) }
        client.setCompressionQuality(jpegQuality: enabled ? adaptiveDisplayQuality.level.rawValue : nil)
    }

    /// Explicit user close; lifecycle cleanup alone must never trigger remote actions.
    private(set) var isDisconnectRequested = false
    private var activeHistoryEntryID: UUID?
    public func requestDisconnect() {
        guard !isDisconnectRequested else { return }
        isDisconnectRequested = true
        let action = !isTemporary && isForegroundSession && !isObserveOnly
            ? DisconnectActionStore.shared.load(for: device.id, type: device.deviceType) : .none
        if isRDP {
            let drainingTunnel = sshTunnel
            sshTunnel = nil
            if action != .none {
                triggerSystemAction(action)
            }
            endSession()
            stopFileTransfers()
            let rdp = rdpClient
            if action != .none {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    rdp?.disconnect()
                    if let drainingTunnel {
                        await drainingTunnel.finishForwardedConnections()
                    }
                }
            } else {
                rdp?.disconnect()
                if let drainingTunnel {
                    Task { await drainingTunnel.finishForwardedConnections() }
                }
            }
            return
        }
        // Detach before local teardown so disappearance cannot prematurely
        // close the transport carrying the final complete key sequence.
        let drainingTunnel = sshTunnel
        sshTunnel = nil
        endSession()
        stopFileTransfers()
        client.disconnect(performing: action, deviceType: device.deviceType)
        if let drainingTunnel {
            Task { await drainingTunnel.finishForwardedConnections() }
        }
    }

    /// Clean up local session state without triggering configured remote actions.
    public func endSession() {
        if let entryID = activeHistoryEntryID {
            activeHistoryEntryID = nil
            let outcome: ConnectionHistoryEntry.Outcome
            if case .failed = sessionState {
                outcome = .failed
            } else {
                outcome = .completed
            }
            ConnectionHistoryStore.shared.recordSessionEnd(id: entryID, outcome: outcome)
        }
        sessionLifecycleActive = false
        clipboardPollingTask?.cancel()
        clipboardPollingTask = nil
        pendingRemoteClipboardRefreshTask?.cancel()
        pendingRemoteClipboardRefreshTask = nil
        focusClipboardCancellables.removeAll()
        hardwareHeldModifiers.removeAll()
        reconnectPolicy.stop()
        cancelAutomaticReconnect()
        metalRenderer?.setUploadBufferCachingEnabled(false)
        cancelSSHSetup()
        resetPendingModifierWheels()
        let endGeneration = callbackGeneration.advance(frameGate: frameUpdateGate)
        fallbackFramePipeline.begin(generation: endGeneration)
        cursorUpdates.send(nil)
        metrics.reset()
        releaseToolbarHeldKeys()
        releaseAllModifiers()
        trackpadEngine.releaseAllButtons()
        rdpAudioPlayer?.reset()
        rdpAudioPlayer = nil
        let framebuffer = self.framebuffer
        let deviceId = device.id
        let generationGuard = self.callbackGeneration
        // A failed/unopened attempt may still have an allocated blank framebuffer.
        // Preserve the last successful preview until this attempt received a frame.
        if !isTemporary && hasReceivedFirstFrame {
            thumbnailSnapshots.schedule {
                if let image = framebuffer.makeCGImage() {
                    ThumbnailStore.shared.saveThumbnail(image, for: deviceId)
                }
                if generationGuard.matches(endGeneration) {
                    framebuffer.reclaimStorage()
                }
            }
        } else {
            framebuffer.reclaimStorage()
        }
        metalRenderer?.releaseSessionResources()
        currentImage = nil
        hasReceivedFirstFrame = false
        hasEstablishedDesktopInLifecycle = false
        downloadProgress = nil
        if isDisconnectRequested { clearPasswordPrompt() }
        else { cancelPasswordPrompt() }
    }

    private func cancelAutomaticReconnect() {
        automaticReconnectIdentity = UUID()
        automaticReconnectTask?.cancel()
        automaticReconnectTask = nil
        isAwaitingAutomaticReconnect = false
    }

    private func scheduleAutomaticReconnect() {
        guard sessionLifecycleActive, isForegroundSession, !isDisconnectRequested,
              !isPromptingPassword, sshPrompt == nil,
              automaticReconnectTask == nil else { return }
        switch sessionState {
        case .disconnected, .failed: break
        default: return
        }
        guard let delay = reconnectPolicy.nextDelay() else { return }
        let identity = automaticReconnectIdentity
        automaticReconnectTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            catch { return }
            guard let self, !Task.isCancelled, self.automaticReconnectIdentity == identity,
                  self.sessionLifecycleActive, self.isForegroundSession,
                  !self.isDisconnectRequested else { return }
            self.automaticReconnectTask = nil
            self.clearPasswordPrompt()
            self.client.disconnect()
            self.rdpClient?.disconnect()
            self.startSession(preservingReconnectBudget: true)
        }
        isAwaitingAutomaticReconnect = true
    }

    private func cancelSSHSetup() {
        sshGeneration = UUID()
        sshSetupTask?.cancel()
        sshSetupTask = nil
        let password = sshPasswordContinuation, host = sshHostContinuation
        sshPasswordContinuation = nil
        sshHostContinuation = nil
        sshPrompt = nil
        password?.resume(returning: nil)
        host?.resume(returning: false)
        if let tunnel = sshTunnel { Task { await tunnel.stop() } }
        sshTunnel = nil
    }

    private func startSSH(_ settings: SSHConnectionSettings) {
        let generation = sshGeneration
        let tunnel = SSHForwardingTunnel()
        sshTunnel = tunnel
        sessionState = .connecting
        sshSetupTask = Task { [weak self] in
            guard let self else { return }
            do {
                let password: String
                var privateKeyData: Data?
                if case .privateKey(let reference) = settings.authentication {
                    guard let data = try self.initialSSHPrivateKey ?? self.sshCredentials.load(kind: .privateKey, reference: reference) else {
                        throw SSHForwardingTunnel.Failure.unsupportedAuthentication
                    }
                    privateKeyData = data
                    password = ""
                } else if let initial = self.initialSSHPassword {
                    password = initial
                } else if let data = try self.deviceStore.getSSHPassword(for: self.device, credentials: self.sshCredentials) {
                    guard let decoded = String(data: data, encoding: .utf8) else {
                        throw SSHForwardingTunnel.Failure.invalidData
                    }
                    password = decoded
                } else {
                    guard let entered = await withCheckedContinuation({ continuation in
                        self.sshPasswordContinuation = continuation
                        self.sshPrompt = SessionSSHPrompt(settings: settings, kind: .password)
                    }) else { throw SSHForwardingTunnel.Failure.cancelled }
                    password = entered
                }
                try Task.checkCancellation()
                guard self.sshGeneration == generation else { return }
                let localPort = try await tunnel.start(settings: settings, password: password, privateKeyData: privateKeyData,
                    remotePort: self.device.port, trust: self.sshTrust) { [weak self] key, assessment in
                    guard let self else { return false }
                    return await self.confirmSSHHost(settings: settings, key: key,
                        assessment: assessment, generation: generation)
                }
                try Task.checkCancellation()
                guard self.sshGeneration == generation else { await tunnel.stop(); return }
                if self.isRDP {
                    guard let rdp = self.rdpClient, rdp.configureLoopbackForwarding(port: localPort) else {
                        throw SSHForwardingTunnel.Failure.invalidForward
                    }
                    self.sshSetupTask = nil
                    rdp.connect()
                } else {
                    guard self.client.configureLoopbackForwarding(port: localPort) else {
                        throw SSHForwardingTunnel.Failure.invalidForward
                    }
                    self.sshSetupTask = nil
                    self.client.connect()
                }
            } catch {
                await tunnel.stop()
                guard self.sshGeneration == generation else { return }
                self.sshSetupTask = nil
                self.sshTunnel = nil
                if error is CancellationError || (error as? SSHForwardingTunnel.Failure) == .cancelled {
                    self.sessionState = .disconnected
                    self.reconnectPolicy.stop()
                    self.cancelAutomaticReconnect()
                } else {
                    self.sessionState = .failed(AppLocalization.string(
                        (error as? SSHForwardingTunnel.Failure) == .unsupportedAuthentication
                        ? "The SSH private key is missing. Import it again."
                        : "SSH connection failed. Check the server, credentials and host identity."))
                    if SessionReconnectPolicy.retriesSSHError(error) {
                        self.scheduleAutomaticReconnect()
                    } else {
                        self.reconnectPolicy.stop()
                        self.cancelAutomaticReconnect()
                    }
                }
            }
        }
    }

    private func confirmSSHHost(settings: SSHConnectionSettings, key: SSHHostKey,
                                assessment: SSHHostTrustStore.Assessment, generation: UUID) async -> Bool {
        guard sshGeneration == generation, !Task.isCancelled else { return false }
        return await withCheckedContinuation { continuation in
            sshHostContinuation = continuation
            sshPrompt = SessionSSHPrompt(settings: settings, kind: .host(key, assessment))
        }
    }

    public func submitSSHPassword(_ password: String, remember: Bool, promptID: UUID) {
        guard sshPrompt?.id == promptID, let continuation = sshPasswordContinuation else { return }
        if remember && canRememberPassword {
            do {
                try sshCredentials.save(Data(password.utf8), kind: .password, reference: device.id)
                deviceStore.bindSavedSSHPassword(for: device)
            }
            catch {
                sshPrompt?.error = AppLocalization.string("Could not save the SSH password to Keychain.")
                return
            }
        }
        sshPasswordContinuation = nil
        sshPrompt = nil
        continuation.resume(returning: password)
    }

    public func approveSSHHost(promptID: UUID) {
        guard sshPrompt?.id == promptID, let continuation = sshHostContinuation else { return }
        sshHostContinuation = nil
        sshPrompt = nil
        continuation.resume(returning: true)
    }

    public func cancelSSHPrompt(promptID: UUID) {
        guard sshPrompt?.id == promptID else { return }
        reconnectPolicy.stop()
        cancelAutomaticReconnect()
        cancelSSHSetup()
        stopFileTransfers()
        if isRDP {
            rdpClient?.disconnect()
        } else {
            client.disconnect()
        }
        sessionState = .disconnected
    }

    // MARK: - Modifiers & Sticky Keys (Screens 3-State Logic)

    private static let pasteModifierKeySyms: Set<UInt32> = [
        MacKeyMap.commandLeft, MacKeyMap.commandRight,
        MacKeyMap.controlLeft, MacKeyMap.controlRight
    ]

    private func sendRawKeyEvent(down: Bool, keySym: UInt32) {
        if Self.pasteModifierKeySyms.contains(keySym) {
            if down { hardwareHeldModifiers.insert(keySym) }
            else { hardwareHeldModifiers.remove(keySym) }
        }
        let hasPasteModifier = isCmdActive || isCtrlActive || !hardwareHeldModifiers.isEmpty
        if down && (keySym == MacKeyMap.v || keySym == 118 || keySym == 86) && hasPasteModifier {
            if !isRDP && isAutoClipboardSyncEnabled && isForegroundSession && !isObserveOnly && !isSuspendedByAppLock {
                if tryAutoSyncLocalFilesToRemoteMac() {
                    // Kick off async file transfer, still forward the keystroke for normal paste.
                } else {
                    syncLocalClipboardIfNeeded(immediateForPaste: true)
                }
            } else {
                syncLocalClipboardIfNeeded(immediateForPaste: true)
            }
        }
        if isRDP {
            rdpClient?.sendKeyEvent(down: down, keySym: keySym)
        } else {
            client.sendKeyEvent(down: down, keySym: keySym)
            if down && hasPasteModifier && Self.copyCutKeySyms.contains(keySym) {
                scheduleRemoteClipboardRefresh()
            }
        }
    }

    private static let copyCutKeySyms: Set<UInt32> = [0x0063, 0x0043, 0x0078, 0x0058] // c, C, x, X

    public func scheduleRemoteClipboardRefresh(delayNanoseconds: UInt64 = 220_000_000) {
        guard !isRDP, isAutoClipboardSyncEnabled, isForegroundSession,
              !isObserveOnly, !isSuspendedByAppLock, client.state == .connected else { return }
        pendingRemoteClipboardRefreshTask?.cancel()
        pendingRemoteClipboardRefreshTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: delayNanoseconds) }
            catch { return }
            guard let self, !Task.isCancelled, !self.isRDP, self.isAutoClipboardSyncEnabled,
                  self.isForegroundSession, !self.isObserveOnly, !self.isSuspendedByAppLock,
                  self.client.state == .connected else { return }
            self.client.requestRemoteClipboardRefresh()
        }
    }

    public func cycleCmd() {
        guard !isObserveOnly else { return }
        switch cmdState {
        case .inactive:
            cmdState = .activeOnce
            sendRawKeyEvent(down: true, keySym: MacKeyMap.commandLeft)
        case .activeOnce:
            cmdState = .locked
            // Already down
        case .locked:
            cmdState = .inactive
            sendRawKeyEvent(down: false, keySym: MacKeyMap.commandLeft)
        }
    }

    public func cycleOption() {
        guard !isObserveOnly else { return }
        switch optState {
        case .inactive:
            optState = .activeOnce
            sendRawKeyEvent(down: true, keySym: MacKeyMap.optionLeft)
        case .activeOnce:
            optState = .locked
        case .locked:
            optState = .inactive
            sendRawKeyEvent(down: false, keySym: MacKeyMap.optionLeft)
        }
    }

    public func cycleControl() {
        guard !isObserveOnly else { return }
        switch ctrlState {
        case .inactive:
            ctrlState = .activeOnce
            sendRawKeyEvent(down: true, keySym: MacKeyMap.controlLeft)
        case .activeOnce:
            ctrlState = .locked
        case .locked:
            ctrlState = .inactive
            sendRawKeyEvent(down: false, keySym: MacKeyMap.controlLeft)
        }
    }

    public func cycleShift() {
        guard !isObserveOnly else { return }
        switch shiftState {
        case .inactive:
            shiftState = .activeOnce
            sendRawKeyEvent(down: true, keySym: MacKeyMap.shiftLeft)
        case .activeOnce:
            shiftState = .locked
        case .locked:
            shiftState = .inactive
            sendRawKeyEvent(down: false, keySym: MacKeyMap.shiftLeft)
        }
    }

    public func toggleCmd() { cycleCmd() }
    public func toggleOption() { cycleOption() }
    public func toggleControl() { cycleControl() }
    public func toggleShift() { cycleShift() }

    /// Release single-use modifiers after a keystroke or completed mouse action
    private func releaseActiveOnceModifiers(matching snapshot: OnceModifierSnapshot? = nil) {
        // A mouse-up or key-up must not overtake an already scheduled modified wheel.
        guard pendingModifierWheels == 0 else { return }
        if cmdState == .activeOnce && (snapshot == nil || snapshot?.cmd == cmdGeneration) {
            cmdState = .inactive
            sendRawKeyEvent(down: false, keySym: MacKeyMap.commandLeft)
        }
        if optState == .activeOnce && (snapshot == nil || snapshot?.opt == optGeneration) {
            optState = .inactive
            sendRawKeyEvent(down: false, keySym: MacKeyMap.optionLeft)
        }
        if ctrlState == .activeOnce && (snapshot == nil || snapshot?.ctrl == ctrlGeneration) {
            ctrlState = .inactive
            sendRawKeyEvent(down: false, keySym: MacKeyMap.controlLeft)
        }
        if shiftState == .activeOnce && (snapshot == nil || snapshot?.shift == shiftGeneration) {
            shiftState = .inactive
            sendRawKeyEvent(down: false, keySym: MacKeyMap.shiftLeft)
        }
    }

    /// Reset all sticky modifiers to released state
    public func releaseAllModifiers() {
        hardwareHeldModifiers.removeAll()
        if cmdState != .inactive {
            cmdState = .inactive
            sendRawKeyEvent(down: false, keySym: MacKeyMap.commandLeft)
        }
        if optState != .inactive {
            optState = .inactive
            sendRawKeyEvent(down: false, keySym: MacKeyMap.optionLeft)
        }
        if ctrlState != .inactive {
            ctrlState = .inactive
            sendRawKeyEvent(down: false, keySym: MacKeyMap.controlLeft)
        }
        if shiftState != .inactive {
            shiftState = .inactive
            sendRawKeyEvent(down: false, keySym: MacKeyMap.shiftLeft)
        }
    }

    public var canSendRemoteCommands: Bool {
        let isConnected = isRDP ? sessionState == .connected : (client.state == .connected || sessionState == .connected)
        return allowsRemoteInput && isConnected
    }

    /// Send a single key tap (down + up)
    public func sendKeyTap(_ keySym: UInt32) {
        guard canSendRemoteCommands else { return }
        sendRawKeyEvent(down: true, keySym: keySym)
        let generation = inputGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, self.inputGeneration == generation else { return }
            self.sendRawKeyEvent(down: false, keySym: keySym)
            self.releaseActiveOnceModifiers()
        }
    }

    /// Repeated downs belong to one held key; consume Once modifiers only on release.
    public func repeatToolbarKey(_ keySym: UInt32) {
        guard isForegroundSession, !isObserveOnly, isKeyboardVisible,
              sessionState == .connected || client.state == .connected else { return }
        toolbarHeldKeys.insert(keySym)
        sendRawKeyEvent(down: true, keySym: keySym)
    }

    public func releaseToolbarKey(_ keySym: UInt32) {
        guard toolbarHeldKeys.remove(keySym) != nil else { return }
        sendRawKeyEvent(down: false, keySym: keySym)
        if toolbarHeldKeys.isEmpty { releaseActiveOnceModifiers() }
    }

    private func releaseToolbarHeldKeys() {
        guard !toolbarHeldKeys.isEmpty else { return }
        for key in toolbarHeldKeys.sorted() { sendRawKeyEvent(down: false, keySym: key) }
        toolbarHeldKeys.removeAll()
        releaseActiveOnceModifiers()
    }

    /// Send a text character
    public func sendCharacter(_ char: Character) {
        if let sym = MacKeyMap.keySym(for: char) {
            sendKeyTap(sym)
        }
    }

    /// Send arbitrary text string cleanly to remote Mac
    public func sendTextString(_ text: String) {
        guard canSendRemoteCommands else { return }
        if isRDP {
            rdpClient?.sendText(text)
        } else {
            client.sendText(text)
        }
        releaseActiveOnceModifiers()
    }

    /// Editing commands use the remote clipboard and preserve an already locked Cmd.
    public func sendCommandShortcut(_ character: Character) {
        let isConnected = isRDP ? sessionState == .connected : client.state == .connected
        guard !isObserveOnly, isForegroundSession, isConnected,
              let key = MacKeyMap.keySym(for: character) else { return }
        if character == "v" || character == "V" {
            syncLocalClipboardIfNeeded(immediateForPaste: true)
        }
        let modifierKey = isRDP ? MacKeyMap.controlLeft : MacKeyMap.commandLeft
        let isModifierActive = isRDP ? isCtrlActive : isCmdActive
        let introducedModifier = !isModifierActive
        if introducedModifier { sendRawKeyEvent(down: true, keySym: modifierKey) }
        sendRawKeyEvent(down: true, keySym: key)
        sendRawKeyEvent(down: false, keySym: key)
        if introducedModifier { sendRawKeyEvent(down: false, keySym: modifierKey) }
        if !isRDP && (character == "c" || character == "C" || character == "x" || character == "X") {
            scheduleRemoteClipboardRefresh()
        }
        releaseActiveOnceModifiers()
    }

    /// Execute a predefined Mac shortcut
    public func executeShortcut(_ shortcut: MacKeyMap.MacShortcut) {
        guard canSendRemoteCommands else { return }
        let sequence = shortcut.keySequence
        for item in sequence {
            sendRawKeyEvent(down: item.down, keySym: item.key)
        }
        releaseActiveOnceModifiers()
    }

    /// Execute a predefined Windows / Linux shortcut
    public func executeWindowsShortcut(_ shortcut: MacKeyMap.WindowsShortcut) {
        guard canSendRemoteCommands else { return }
        let sequence = shortcut.keySequence
        for item in sequence {
            sendRawKeyEvent(down: item.down, keySym: item.key)
        }
        releaseActiveOnceModifiers()
    }

    /// Execute a predefined remote media or hardware system key (Volume, Play/Pause, Brightness).
    public func executeRemoteSystemKey(_ systemKey: MacKeyMap.RemoteSystemKey) {
        guard canSendRemoteCommands else { return }
        let sequence = systemKey.keySequence(forMac: device.deviceType == .mac)
        for item in sequence {
            sendRawKeyEvent(down: item.down, keySym: item.key)
        }
        releaseActiveOnceModifiers()
    }

    /// Type arbitrary text in paced chunks so long clipboard pastes or scripts do not overflow remote input queues.
    public func typeTextPaced(_ text: String, chunkSize: Int = 64, interChunkDelayNanoseconds: UInt64 = 12_000_000) {
        guard canSendRemoteCommands else { return }
        let chunks = KeystrokePacer.chunkAndNormalize(text, chunkSize: chunkSize)
        guard let first = chunks.first else { return }
        sendTextString(first)
        guard chunks.count > 1 else { return }
        let remaining = Array(chunks.dropFirst())
        let generation = inputGeneration
        Task { @MainActor [weak self] in
            for chunk in remaining {
                try? await Task.sleep(nanoseconds: interChunkDelayNanoseconds)
                guard let self, self.inputGeneration == generation, self.canSendRemoteCommands else { return }
                self.sendTextString(chunk)
            }
        }
    }

    /// Send a reusable quick snippet to the remote session, optionally appending Return.
    public func executeQuickSnippet(_ snippet: QuickSnippet) {
        guard canSendRemoteCommands, !snippet.content.isEmpty else { return }
        sendTextString(snippet.content)
        if snippet.appendReturn {
            sendRawKeyEvent(down: true, keySym: MacKeyMap.return)
            sendRawKeyEvent(down: false, keySym: MacKeyMap.return)
        }
    }

    /// Resolved password for the active session (in-memory or saved in Keychain).
    public var availableSessionPassword: String? {
        if isRDP, let pwd = rdpClient?.password, !pwd.isEmpty { return pwd }
        if !isRDP, let pwd = client.password, !pwd.isEmpty { return pwd }
        if let stored = deviceStore.getPassword(for: device), !stored.isEmpty { return stored }
        return nil
    }

    /// Whether the session can type the saved password into the remote login/lock screen.
    public var canTypeSavedPassword: Bool {
        canSendRemoteCommands && availableSessionPassword != nil
    }

    /// Type the saved password character-by-character as hardware keystrokes (useful at FileVault / login / lock screens).
    @discardableResult
    public func typeSavedPassword(appendReturn: Bool = true) -> Bool {
        guard canSendRemoteCommands, let pwd = availableSessionPassword, !pwd.isEmpty else { return false }
        releaseAllModifiers()
        if isRDP {
            rdpClient?.sendText(pwd)
            if appendReturn {
                sendRawKeyEvent(down: true, keySym: MacKeyMap.return)
                sendRawKeyEvent(down: false, keySym: MacKeyMap.return)
            }
        } else {
            let sequence = MacKeyMap.passwordKeystrokeSequence(for: pwd, appendReturn: appendReturn)
            for step in sequence {
                sendRawKeyEvent(down: step.down, keySym: step.key)
            }
        }
        showFileUploadNotice(AppLocalization.string("Password typed to remote computer."))
        return true
    }

    /// Capture a lossless CGImage of the current framebuffer (or active display crop).
    public func captureScreenshotImage() -> CGImage? {
        guard let fullImage = framebuffer.makeCGImage() else { return nil }
        if let crop = activeCropRect, crop.width > 0, crop.height > 0,
           let cropped = fullImage.cropping(to: crop) {
            return cropped
        }
        return fullImage
    }

    private static let screenshotDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()

    /// Save a lossless PNG screenshot of the remote session to disk.
    @discardableResult
    public func saveScreenshot(toDirectory directory: URL? = nil) -> URL? {
        guard let cgImage = captureScreenshotImage() else { return nil }
        let targetDir = directory
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let safeName = device.name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let timestamp = Self.screenshotDateFormatter.string(from: Date())
        let filename = "AetherScreens-\(safeName.isEmpty ? "Remote" : safeName)-\(timestamp).png"
        let fileURL = targetDir.appendingPathComponent(filename)

        guard Self.writePNG(cgImage, to: fileURL) else { return nil }

        let message = String(format: AppLocalization.string("Screenshot saved: %@"), filename)
        showFileUploadNotice(message)
        return fileURL
    }

    /// Capture screenshot on MainActor and encode/write PNG on a background utility task to avoid blocking UI frames on 4K/5K desktops.
    public func saveScreenshotInBackground(toDirectory directory: URL? = nil) {
        guard let cgImage = captureScreenshotImage() else { return }
        let targetDir = directory
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let safeName = device.name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let timestamp = Self.screenshotDateFormatter.string(from: Date())
        let filename = "AetherScreens-\(safeName.isEmpty ? "Remote" : safeName)-\(timestamp).png"
        let fileURL = targetDir.appendingPathComponent(filename)

        Task.detached(priority: .utility) { [weak self] in
            guard Self.writePNG(cgImage, to: fileURL) else { return }
            await MainActor.run {
                guard let self else { return }
                let message = String(format: AppLocalization.string("Screenshot saved: %@"), filename)
                self.showFileUploadNotice(message)
            }
        }
    }

    nonisolated private static func writePNG(_ cgImage: CGImage, to fileURL: URL) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(
            fileURL as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return false
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        return CGImageDestinationFinalize(destination)
    }

    /// Copy a lossless screenshot of the remote session to the local clipboard.
    @discardableResult
    public func copyScreenshotToClipboard() -> Bool {
        guard let cgImage = captureScreenshotImage() else { return false }
        #if canImport(AppKit)
        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        NSPasteboard.general.clearContents()
        let copied = NSPasteboard.general.writeObjects([nsImage])
        if copied {
            showFileUploadNotice(AppLocalization.string("Screenshot copied to clipboard."))
        }
        return copied
        #elseif canImport(UIKit)
        UIPasteboard.general.image = UIImage(cgImage: cgImage)
        showFileUploadNotice(AppLocalization.string("Screenshot copied to clipboard."))
        return true
        #else
        return false
        #endif
    }

    /// Trigger a remote hot corner immediately during the active session.
    public func triggerHotCorner(_ corner: DisconnectAction) {
        let isConnected = isRDP ? sessionState == .connected : client.state == .connected
        guard !isObserveOnly, isForegroundSession, isConnected else { return }
        let currentWidth = isRDP ? (rdpClient?.framebuffer.width ?? 0) : client.framebuffer.width
        let currentHeight = isRDP ? (rdpClient?.framebuffer.height ?? 0) : client.framebuffer.height
        guard currentWidth > 0, currentHeight > 0 else { return }
        let right = UInt16(clamping: currentWidth - 1)
        let bottom = UInt16(clamping: currentHeight - 1)
        let targetX: UInt16
        let targetY: UInt16
        switch corner {
        case .topLeft: targetX = 0; targetY = 0
        case .topRight: targetX = right; targetY = 0
        case .bottomLeft: targetX = 0; targetY = bottom
        case .bottomRight: targetX = right; targetY = bottom
        default: return
        }
        if isRDP {
            rdpClient?.sendPointerEvent(buttonMask: [], x: targetX, y: targetY)
        } else {
            client.sendPointerEvent(buttonMask: [], x: targetX, y: targetY)
        }
    }

    /// Execute a system action (lock, log out, hot corners, or Ctrl-Alt-Delete) during the active session.
    public func triggerSystemAction(_ action: DisconnectAction) {
        let isConnected = isRDP ? sessionState == .connected : client.state == .connected
        guard !isObserveOnly, isForegroundSession, isConnected else { return }
        switch action {
        case .none:
            break
        case .lockScreen:
            if isRDP || device.deviceType == .windows {
                executeWindowsShortcut(.lockWorkstation)
            } else {
                executeShortcut(.lockScreen)
            }
        case .logOut:
            let keys: [UInt32] = [MacKeyMap.optionLeft, MacKeyMap.shiftLeft, MacKeyMap.commandLeft, 113]
            for key in keys { sendRawKeyEvent(down: true, keySym: key) }
            for key in keys.reversed() { sendRawKeyEvent(down: false, keySym: key) }
            releaseActiveOnceModifiers()
        case .controlAltDelete:
            let keys: [UInt32] = [MacKeyMap.controlLeft, MacKeyMap.optionLeft, MacKeyMap.delete]
            for key in keys { sendRawKeyEvent(down: true, keySym: key) }
            for key in keys.reversed() { sendRawKeyEvent(down: false, keySym: key) }
            releaseActiveOnceModifiers()
        case .topLeft, .topRight, .bottomLeft, .bottomRight:
            triggerHotCorner(action)
        }
    }

    private var shouldReduceMotion: Bool {
        #if canImport(UIKit)
        UIAccessibility.isReduceMotionEnabled
        #elseif canImport(AppKit)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        false
        #endif
    }

    /// Local fullscreen controls remain available in Observe mode.
    public func toggleFullscreen() {
        trackpadEngine.releaseAllButtons()
        // Publish the layout before rebuilding native input. SwiftUI can rebuild
        // synchronously when its identity changes, so it must see the new value.
        withAnimation(shouldReduceMotion ? nil : .easeInOut(duration: 0.18)) {
            isFullscreen.toggle()
            inputGeneration = UUID()
        }
    }

    public func handleThreeFingerSwipe(_ direction: MacKeyMap.ThreeFingerSwipe) {
        guard canSendRemoteCommands else { return }
        trackpadEngine.releaseAllButtons()
        // Sticky modifiers must not turn a standard Control-arrow into another shortcut.
        releaseAllModifiers()
        executeShortcut(direction.shortcut)
    }

    /// Double-tap toggles fit and one remote pixel per local display pixel.
    public func handleDoubleTapZoom() {
        withAnimation(shouldReduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.8)) {
            if zoomScale > 1.1 {
                zoomScale = 1.0
                viewOffset = .zero
            } else {
                zoomScale = actualSizeZoomScale
            }
        }
        triggerHaptic()
    }

    /// Insert local clipboard text into the focused remote field. Apple Screen Sharing
    /// does not accept legacy ClientCutText in the tested account session.
    public func syncClipboardToMac() {
        guard !isObserveOnly else { return }
        if let string = clipboardReader() {
            typeTextPaced(string)
        }
    }

    /// Explicit clipboard transfer, distinct from inserting text as key events.
    public func sendLocalClipboardToRemote() {
        let isConnected = isRDP ? sessionState == .connected : client.state == .connected
        guard !isObserveOnly, isForegroundSession, isConnected else {
            clipboardTransferNotice = "Clipboard transfer requires an active control session."
            return
        }
        if isRDP, let urls = clipboardFilesReader(), !urls.isEmpty {
            lastSentClipboardFileURLs = urls
            lastSentClipboardText = nil
            let success = publishFilesToRDP(urls: urls, notify: true)
            clipboardTransferNotice = success
                ? AppLocalization.string("File clipboard transfer requested. Paste on the remote computer to check.")
                : AppLocalization.string("File clipboard transfer is unavailable.")
            return
        }
        if !isRDP, let urls = clipboardFilesReader(), !urls.isEmpty {
            let dest = defaultRemoteFileSyncDestination
            lastSentClipboardFileURLs = urls
            lastSentClipboardText = nil
            beginFileUploads(urls: urls, destination: dest) {}
            clipboardTransferNotice = AppLocalization.format("Syncing %d file(s) to %@…", urls.count, dest)
            return
        }
        guard let text = clipboardReader() else {
            clipboardTransferNotice = "The local clipboard contains no plain text."
            return
        }
        lastSentClipboardText = text
        lastSentClipboardFileURLs = nil
        if isRDP {
            guard let rdp = rdpClient else { return }
            clipboardTransferNotice = rdp.sendCutText(text) != nil
                ? "Clipboard transfer requested. Paste on the remote computer to check."
                : "Clipboard transfer is unavailable for this text. Use Paste Text instead."
            return
        }
        clipboardTransferNotice = client.sendCutText(text)
            ? "Clipboard transfer requested. Paste on the remote computer to check."
            : "Clipboard transfer is unavailable for this text. Use Paste Text instead."
    }

    /// Pasteboard round-trips can add a trailing slash or resolve /private, so compare file paths, not URL strings.
    nonisolated static func sameFileURLs(_ lhs: [URL], _ rhs: [URL]) -> Bool {
        let normalize: ([URL]) -> [String] = { urls in
            urls.map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
        }
        return normalize(lhs) == normalize(rhs)
    }

    /// Markers password managers put on secrets (nspasteboard.org). Automatic sync never sends these;
    /// an explicit "Send to Remote Clipboard" still does, because the user asked for it.
    nonisolated static let concealedPasteboardTypes: Set<String> = [
        "org.nspasteboard.ConcealedType",
        "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType"
    ]

    /// Synchronize local clipboard to remote host automatically if changed.
    public func syncLocalClipboardIfNeeded(immediateForPaste: Bool = false) {
        let isConnected = isRDP ? sessionState == .connected : client.state == .connected
        guard isAutoClipboardSyncEnabled, !isObserveOnly, isForegroundSession, !isSuspendedByAppLock, isConnected else { return }

        // Only read contents after the pasteboard changes; reading is costly for files and shows a
        // paste notice on iOS. Concealed items are skipped once and not revisited.
        if let changeCount = clipboardChangeCount() {
            guard changeCount != lastObservedClipboardChangeCount else { return }
            lastObservedClipboardChangeCount = changeCount
        }
        guard !clipboardIsConcealed() else { return }

        if isRDP, let urls = clipboardFilesReader(), !urls.isEmpty {
            if let lastReceived = lastReceivedClipboardFileURLs, Self.sameFileURLs(urls, lastReceived) {
                return
            }
            if let lastSent = lastSentClipboardFileURLs, Self.sameFileURLs(urls, lastSent) {
                return
            }
            lastSentClipboardFileURLs = urls
            lastSentClipboardText = nil
            let isSmallFlatFileSelection: Bool = urls.count <= 8 && urls.allSatisfy { url in
                guard url.isFileURL,
                      let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]),
                      values.isDirectory != true,
                      let size = values.fileSize else { return false }
                return size <= 4 * 1024 * 1024
            }
            if immediateForPaste || isSmallFlatFileSelection {
                _ = publishFilesToRDP(urls: urls, notify: false)
            } else {
                publishFilesToRDPInBackground(urls: urls)
            }
            return
        }

        guard let text = clipboardReader(), !text.isEmpty else { return }
        let normalizedText = text.replacingOccurrences(of: "\r\n", with: "\n")
        if let lastReceived = lastReceivedClipboardText?.replacingOccurrences(of: "\r\n", with: "\n"),
           normalizedText == lastReceived {
            return
        }
        if let lastSent = lastSentClipboardText?.replacingOccurrences(of: "\r\n", with: "\n"),
           normalizedText == lastSent {
            return
        }

        lastSentClipboardText = text
        lastSentClipboardFileURLs = nil
        if isRDP {
            _ = rdpClient?.sendCutText(text)
        } else if immediateForPaste {
            _ = client.sendCutTextImmediatelyBeforePaste(text)
        } else {
            _ = client.sendCutText(text)
        }
    }

    private func startClipboardAutoSyncLoop() {
        focusClipboardCancellables.removeAll()
        #if canImport(AppKit)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncLocalClipboardIfNeeded()
            }
            .store(in: &focusClipboardCancellables)
        NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, !self.isRDP, self.isAutoClipboardSyncEnabled,
                      self.isForegroundSession,
                      !self.isObserveOnly, !self.isSuspendedByAppLock,
                      self.client.state == .connected else { return }
                self.client.requestRemoteClipboardRefresh()
            }
            .store(in: &focusClipboardCancellables)
        #endif
        updateClipboardPollingActivity()
    }

    /// Runs the 500ms pasteboard polling loop strictly while this session is active, foreground, unlocked, and controlling.
    private func updateClipboardPollingActivity() {
        let shouldPoll = sessionLifecycleActive
            && isForegroundSession
            && !isSuspendedByAppLock
            && !isObserveOnly
            && isAutoClipboardSyncEnabled
        if !shouldPoll {
            clipboardPollingTask?.cancel()
            clipboardPollingTask = nil
            return
        }
        guard clipboardPollingTask == nil else { return }
        clipboardPollingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self, !Task.isCancelled else { break }
                guard self.sessionLifecycleActive, self.isForegroundSession,
                      !self.isSuspendedByAppLock, !self.isObserveOnly,
                      self.isAutoClipboardSyncEnabled else { break }
                self.syncLocalClipboardIfNeeded()
            }
        }
    }

    /// Trigger tactile haptic feedback on iOS devices
    public func triggerHaptic() {
        #if canImport(UIKit)
        let impact = UIImpactFeedbackGenerator(style: .light)
        impact.impactOccurred()
        #endif
    }

    private func resetPendingModifierWheels() {
        pendingModifierWheels = 0
        modifierWheelGeneration = UUID()
    }

    /// Direct pointer event for macOS native mouse tracking or iPad trackpad
    public func sendNativePointer(buttonMask: RFBConstants.ButtonMask, x: UInt16, y: UInt16) {
        let isConnected = isRDP ? sessionState == .connected : client.state == .connected
        guard !isObserveOnly, !isPanningViewport, isForegroundSession, isConnected else {
            pointerButtonsForModifiers = []
            return
        }
        let buttons = buttonMask.intersection([.left, .middle, .right])
        let completedClickOrDrag = !pointerButtonsForModifiers.isEmpty && buttons.isEmpty
        pointerButtonsForModifiers = buttons
        let (tx, ty) = multiDisplayManager.translateCoordinates(
            x: CGFloat(x),
            y: CGFloat(y),
            remoteTotalWidth: CGFloat(framebuffer.width),
            remoteTotalHeight: CGFloat(framebuffer.height)
        )
        pointerUpdates.send(CGPoint(x: Int(tx), y: Int(ty)))
        if isRDP {
            rdpClient?.sendPointerEvent(buttonMask: buttonMask, x: tx, y: ty)
            if completedClickOrDrag { releaseActiveOnceModifiers() }
            return
        }
        let snapshot = onceModifierSnapshot
        if buttonMask.rawValue & 0x78 != 0, !snapshot.isEmpty {
            let generation = inputGeneration
            let wheelGeneration = modifierWheelGeneration
            pendingModifierWheels += 1
            client.sendPointerEvent(buttonMask: buttonMask, x: tx, y: ty) { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.inputGeneration == generation,
                          self.modifierWheelGeneration == wheelGeneration else { return }
                    self.pendingModifierWheels = max(0, self.pendingModifierWheels - 1)
                    guard self.pointerButtonsForModifiers.isEmpty else { return }
                    self.releaseActiveOnceModifiers(matching: snapshot)
                }
            }
        } else {
            client.sendPointerEvent(buttonMask: buttonMask, x: tx, y: ty)
        }
        // Hover must retain a pending modifier; dragging retains it until all
        // buttons are up. Queue the key release after the final pointer release.
        if completedClickOrDrag { releaseActiveOnceModifiers() }
    }

    /// Direct key event for macOS native keyboard passthrough
    public func sendNativeKey(down: Bool, keySym: UInt32) {
        sendRawKeyEvent(down: down, keySym: keySym)
    }
}

private final class RDPProgressGate: @unchecked Sendable {
    private let lock = NSLock()
    private var lastPublishedUptime: [String: TimeInterval] = [:]
    private let minInterval: TimeInterval

    init(minInterval: TimeInterval = 0.05) {
        self.minInterval = minInterval
    }

    func shouldPublish(fileName: String, offset: UInt64, total: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if offset == 0 || offset >= total {
            if offset >= total {
                lastPublishedUptime.removeValue(forKey: fileName)
            } else {
                lastPublishedUptime[fileName] = ProcessInfo.processInfo.systemUptime
            }
            return true
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastPublishedUptime[fileName], now - last < minInterval {
            return false
        }
        lastPublishedUptime[fileName] = now
        return true
    }
}

final class SessionCallbackGeneration: @unchecked Sendable {
    private let lock = NSLock()
    private var value = UUID()
    func capture() -> UUID { lock.lock(); defer { lock.unlock() }; return value }
    func matches(_ generation: UUID) -> Bool { capture() == generation }
    func scheduleFrame(gate: FrameUpdateGate) -> UUID? {
        lock.lock(); defer { lock.unlock() }
        return gate.enqueue(generation: value) ? value : nil
    }
    @discardableResult
    func advance(frameGate: FrameUpdateGate? = nil) -> UUID {
        lock.lock(); defer { lock.unlock() }
        value = UUID()
        frameGate?.begin(generation: value)
        return value
    }
}
