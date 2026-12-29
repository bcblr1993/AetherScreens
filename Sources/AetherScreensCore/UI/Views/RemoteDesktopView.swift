import SwiftUI
import CoreGraphics
#if canImport(UIKit)
import UIKit
#endif

/// Metal-backed remote desktop with native input, viewport controls and session diagnostics.
public struct RemoteDesktopView: View {
    @ObservedObject private var languageSettings = AppLanguageSettings.shared
    @Environment(\.aetherTheme) private var themeSnapshot
    @ObservedObject public var viewModel: SessionViewModel
    @ObservedObject private var displayManager: MultiDisplayManager
    @ObservedObject private var lockNotice: CurtainModeManager
    @ObservedObject private var appLockService = AppLockService.shared
    @ObservedObject private var sessionPrefs = AppSessionPreferences.shared
    @ObservedObject private var snippetStore = QuickSnippetStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    #if canImport(UIKit)
    @Environment(\.scenePhase) private var scenePhase
    #endif

    @State private var isUploadDropTargeted = false
    @State private var isWindowFloating = false
    @State private var isMobileTopBarCollapsed = false
    #if !os(macOS)
    @State private var showingDownloadedFileShare = false
    #endif
    @State private var topBarAutoHide = SessionTopBarAutoHide()
    private let managesSessionLifecycle: Bool
    private let onDisconnect: (() -> Void)?
    private let onReturnToLibrary: (() -> Void)?

    private func sheetBinding(_ target: SessionViewModel.ActiveModalSheet) -> Binding<Bool> {
        Binding(
            get: { viewModel.activeModalSheet == target },
            set: { isPresented in
                if isPresented {
                    viewModel.activeModalSheet = target
                } else if viewModel.activeModalSheet == target {
                    viewModel.activeModalSheet = nil
                }
            }
        )
    }

    public init(viewModel: SessionViewModel, managesSessionLifecycle: Bool = true, onDisconnect: (() -> Void)? = nil,
                onReturnToLibrary: (() -> Void)? = nil) {
        self.viewModel = viewModel
        self.displayManager = viewModel.multiDisplayManager
        self.lockNotice = viewModel.curtainManager
        self.managesSessionLifecycle = managesSessionLifecycle
        self.onDisconnect = onDisconnect
        self.onReturnToLibrary = onReturnToLibrary
    }

    // Connection failures must reveal controls even when the session prefers fullscreen.
    private var usesFullscreenLayout: Bool { viewModel.isFullscreen && viewModel.sessionState == .connected }

    private var canAcceptFileDrop: Bool {
        let transportReady = viewModel.isRDP
            ? (viewModel.rdpClient != nil && viewModel.sessionState == .connected)
            : (viewModel.client.fileCopyTransportGeneration != nil && !viewModel.isPreparingFileUpload && !viewModel.fileUploadCoordinator.isBusy)
        return !viewModel.isObserveOnly && !appLockService.blocksAccess && transportReady
            && viewModel.activeModalSheet == nil
    }

    /// The top bar stays visible whenever the session needs attention or a control it owns is in use.
    private var keepsTopBarVisible: Bool {
        #if os(macOS)
        return false
        #else
        return true
        #endif
    }

    private var isWaitingForFirstFrame: Bool {
        (viewModel.sessionState == .connected || viewModel.sessionState == .initializing)
            && !viewModel.hasReceivedFirstFrame
            && !hasRetainedDesktopCanvas
    }

    private var hasRetainedDesktopCanvas: Bool {
        viewModel.hasEstablishedDesktopInLifecycle
            && (viewModel.metalRenderer?.hasUploadedTexture == true || viewModel.currentImage != nil)
    }

    private var isTransientReconnectInProgress: Bool {
        guard hasRetainedDesktopCanvas else { return false }
        if viewModel.isAwaitingAutomaticReconnect { return true }
        switch viewModel.sessionState {
        case .connecting, .negotiatingVersion, .authenticating, .initializing:
            return true
        case .connected, .disconnected, .failed:
            return false
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            if !usesFullscreenLayout && viewModel.isKeyboardVisible && viewModel.keyboardConfiguration.position == .top {
                MacKeyboardToolbar(
                    viewModel: viewModel,
                    showingCustomization: sheetBinding(.keyboardCustomization),
                    usesSideDock: false
                )
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
            #endif

            GeometryReader { geometry in
                #if os(iOS)
                let sideDock = UIDevice.current.userInterfaceIdiom == .phone && geometry.size.width > geometry.size.height
                let carouselDock = viewModel.keyboardConfiguration.position == .carousel
                let floatingDock = UIDevice.current.userInterfaceIdiom == .pad && viewModel.keyboardConfiguration.position == .floating
                #else
                let sideDock = false
                let floatingDock = false
                let carouselDock = false
                #endif
                ZStack {
                    Color(red: 0.055, green: 0.07, blue: 0.09).ignoresSafeArea()

                    // Remote Screen View (Metal accelerated if available)
                    if viewModel.sessionState == .connected || viewModel.currentImage != nil || hasRetainedDesktopCanvas {
                        remoteCanvas(geometry: geometry)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier(viewModel.hasReceivedFirstFrame ? "remote-desktop-frame" : "remote-desktop-loading")
                            .overlay {
                                if isTransientReconnectInProgress {
                                    ZStack(alignment: .top) {
                                        Color.black.opacity(0.20).allowsHitTesting(false)
                                        SeamlessReconnectPillView(
                                            statusKey: statusDescription,
                                            onReconnect: { viewModel.reconnectSession() }
                                        )
                                        #if os(macOS)
                                        .padding(.top, 14)
                                        #else
                                        .padding(.top, usesFullscreenLayout || isMobileTopBarCollapsed ? 16 : 68)
                                        #endif
                                    }
                                    .transition(.opacity)
                                } else if viewModel.sessionState != .connected && viewModel.sessionState != .initializing {
                                    ZStack {
                                        Color.black.opacity(0.65)
                                        connectingStateView
                                    }
                                }
                            }
                    } else {
                        connectingStateView
                    }

                    // Initial Frame Loading HUD
                    ZStack {
                        if isWaitingForFirstFrame {
                            firstFrameLoadingHUD
                                .frame(maxWidth: min(360, max(0, geometry.size.width - 32)))
                        }
                    }
                    // Animate HUD insertion/removal independently of framebuffer and input updates.
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isWaitingForFirstFrame)

                    #if !os(macOS)
                    // iOS / iPadOS Collapsible Top Controls Bar & Keyboard Dock
                    if !usesFullscreenLayout {
                        let toolbarAtTop = sideDock || viewModel.keyboardConfiguration.position == .top
                        ZStack(alignment: toolbarAtTop ? .topLeading : .bottomLeading) {
                            VStack {
                                if isMobileTopBarCollapsed {
                                    HStack {
                                        Spacer()
                                        Button {
                                            withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.88)) {
                                                isMobileTopBarCollapsed = false
                                            }
                                        } label: {
                                            Image(systemName: "chevron.down")
                                                .font(.system(size: 13, weight: .bold))
                                                .foregroundStyle(.white)
                                                .frame(width: 40, height: 32)
                                                .background(floatingTopBarBackground)
                                                .overlay(Capsule().strokeBorder(hudTokens.chipBorderColor.opacity(0.75), lineWidth: 0.85))
                                        }
                                        .buttonStyle(ControlPressStyle())
                                        .padding(.trailing, 14)
                                        .padding(.top, 10)
                                        .accessibilityLabel(AppLocalization.string("Show Session Toolbar"))
                                    }
                                } else if topBarAutoHide.isRevealed {
                                    floatingTopBar(availableWidth: geometry.size.width).padding(.top, 12)
                                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                                }
                                Spacer()
                            }
                            .frame(maxWidth: .infinity)
                            .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86), value: topBarAutoHide.isRevealed)
                            if viewModel.isKeyboardVisible && !floatingDock && !carouselDock {
                                MacKeyboardToolbar(
                                    viewModel: viewModel,
                                    showingCustomization: sheetBinding(.keyboardCustomization),
                                    usesSideDock: sideDock
                                )
                                .padding(.top, (toolbarAtTop && !isMobileTopBarCollapsed) ? 76 : 0)
                                .transition(reduceMotion ? .opacity : .move(edge: sideDock ? .leading : (toolbarAtTop ? .top : .bottom)).combined(with: .opacity))
                            }
                        }
                        .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.9),
                                   value: viewModel.isKeyboardVisible)
                    }
                    ZStack {
                        if !usesFullscreenLayout && viewModel.isKeyboardVisible && floatingDock {
                            FloatingKeyboardToolbar(viewModel: viewModel, showingCustomization: sheetBinding(.keyboardCustomization))
                                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                        }
                        #if os(iOS)
                        if !usesFullscreenLayout && viewModel.isKeyboardVisible && carouselDock {
                            CarouselKeyboardToolbar(viewModel: viewModel) {
                                if let onDisconnect { onDisconnect() }
                                else { viewModel.requestDisconnect(); dismiss() }
                            }
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                        }
                        #endif
                    }
                    .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.9),
                               value: viewModel.isKeyboardVisible)
                    #endif
                }
                .task(id: "\(geometry.size.width)x\(geometry.size.height)_\(viewModel.autoFitResolution)_\(viewModel.sessionState == .connected)") {
                    guard viewModel.isRDP, viewModel.autoFitResolution, viewModel.sessionState == .connected else { return }
                    do {
                        try await Task.sleep(nanoseconds: 350_000_000)
                        let targetWidth = Int(geometry.size.width)
                        let targetHeight = Int(geometry.size.height)
                        guard targetWidth >= 640, targetHeight >= 480 else { return }
                        let currentW = Int(viewModel.remoteDesktopSize.width)
                        let currentH = Int(viewModel.remoteDesktopSize.height)
                        if abs(currentW - targetWidth) >= 4 || abs(currentH - targetHeight) >= 4 {
                            viewModel.updateRemoteDesktopResolution(width: targetWidth, height: targetHeight)
                        }
                    } catch {}
                }
            }

            #if os(macOS)
            if !usesFullscreenLayout && viewModel.isKeyboardVisible && viewModel.keyboardConfiguration.position != .top {
                MacKeyboardToolbar(
                    viewModel: viewModel,
                    showingCustomization: sheetBinding(.keyboardCustomization),
                    usesSideDock: false
                )
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
            #endif
        }
        .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.9), value: viewModel.isKeyboardVisible)
        .overlay(alignment: .topTrailing) {
            FileTransferProgressView(store: viewModel.fileTransfers)
                .padding(12)
                #if canImport(UIKit)
                .padding(.top, (usesFullscreenLayout || isMobileTopBarCollapsed) ? 0 : 76)
                #endif
        }
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                if let notice = viewModel.passwordSaveNotice {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(AppLocalization.string(notice)).font(.caption)
                        Spacer(minLength: 0)
                        Button { viewModel.passwordSaveNotice = nil } label: {
                            Image(systemName: "xmark")
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(AppLocalization.string("Dismiss"))
                        .accessibilityHint(AppLocalization.string("Close this notice and continue the connection."))
                    }
                    .padding(12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .aetherHUDHitShield()
                    .accessibilityIdentifier("password-save-notice")
                }

                if let notice = viewModel.fileUploadNotice {
                    fileUploadNoticeView(notice)
                        .frame(maxWidth: 420)
                        .transition(.asymmetric(
                            insertion: .move(edge: .top).combined(with: .opacity),
                            removal: .opacity
                        ))
                }

                if !viewModel.downloadedRemoteFiles.isEmpty {
                    downloadedRemoteFilesPillView
                        .frame(maxWidth: 560)
                        .transition(.asymmetric(
                            insertion: .move(edge: .top).combined(with: .opacity),
                            removal: .opacity
                        ))
                }
            }
            .padding(.horizontal, 12)
            #if os(macOS)
            .padding(.top, 12)
            #else
            .padding(.top, (usesFullscreenLayout || isMobileTopBarCollapsed) ? 12 : 68)
            #endif
        }
        #if canImport(UIKit)
        .ignoresSafeArea(usesFullscreenLayout ? .all : [])
        .statusBarHidden(usesFullscreenLayout)
        #endif
        .onAppear {
            if managesSessionLifecycle { viewModel.startSession() }
        }
        .onDisappear {
            if managesSessionLifecycle { viewModel.endSession() }
        }
        // Session windows live outside the library, so each one hides its desktop while the app is locked.
        // The content underneath also stops taking clicks and leaves the accessibility tree.
        .allowsHitTesting(!appLockService.blocksAccess)
        .accessibilityHidden(appLockService.blocksAccess)
        .overlay {
            if appLockService.blocksAccess {
                AppLockOverlayView(service: appLockService)
            }
        }
        .onChange(of: appLockService.blocksAccess, initial: true) { _, locked in
            viewModel.setSuspendedByAppLock(locked)
            if locked {
                viewModel.activeModalSheet = nil
                #if !os(macOS)
                showingDownloadedFileShare = false
                #endif
            }
        }
        #if canImport(UIKit)
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: viewModel.setForegroundSession(false)
            case .active: viewModel.setForegroundSession(true)
            // System authentication and transient overlays may be inactive.
            case .inactive: break
            @unknown default: break
            }
        }
        #endif
        .alert(AppLocalization.string("Clipboard"), isPresented: Binding(
            get: { viewModel.clipboardTransferNotice != nil },
            set: { if !$0 { viewModel.clipboardTransferNotice = nil } }
        )) {
            Button(AppLocalization.string("OK"), role: .cancel) { viewModel.clipboardTransferNotice = nil }
        } message: {
            Text(AppLocalization.string(viewModel.clipboardTransferNotice ?? ""))
        }
        .sheet(item: Binding(
            get: { viewModel.sshPrompt },
            // The sheet cancels using its captured prompt identity on disappear;
            // a delayed dismissal must not cancel a newer confirmation phase.
            set: { _ in }
        )) { prompt in
            SessionSSHSheet(viewModel: viewModel, prompt: prompt)
                .aetherThemeRoot()
        }
        .sheet(isPresented: $viewModel.isPromptingPassword, onDismiss: {
            if viewModel.hasPendingPasswordPrompt {
                viewModel.cancelPasswordPrompt()
            }
        }) {
            PasswordPromptSheet(
                deviceName: viewModel.device.name,
                host: viewModel.device.host,
                username: viewModel.remoteUsername,
                errorMessage: viewModel.passwordPromptError,
                canRememberPassword: viewModel.canRememberPassword,
                requiresMacAccount: viewModel.requiresMacAccountPrompt,
                allowsOptionalMacAccount: viewModel.allowsOptionalMacAccountPrompt,
                isWindowsRDP: viewModel.isRDP,
                onSubmit: { pwd, account, saveToKeychain in
                    viewModel.submitPassword(pwd, rememberInKeychain: saveToKeychain, accountUsername: account)
                },
                onCancel: {
                    viewModel.cancelPasswordPrompt()
                }
            )
            .aetherThemeRoot()
            #if canImport(UIKit)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            #endif
        }
        .sheet(item: $viewModel.activeModalSheet, onDismiss: {
            viewModel.droppedUploadURLs = []
        }) { sheet in
            switch sheet {
            case .logs:
                DiagnosticLogView()
                    .aetherThemeRoot()
            case .keyboardCustomization:
                KeyboardToolbarSettingsView(configuration: $viewModel.keyboardConfiguration)
                    .aetherThemeRoot()
            case .displayQuality:
                DisplayQualitySettingsView(viewModel: viewModel)
                    .aetherThemeRoot()
            case .fileUpload:
                FileUploadSheet(viewModel: viewModel, initialURLs: viewModel.droppedUploadURLs)
                    .aetherThemeRoot()
            case .fileDownload:
                FileDownloadSheet(viewModel: viewModel)
                    .aetherThemeRoot()
            case .quickSnippets:
                QuickSnippetsSheet { snippet in
                    viewModel.executeQuickSnippet(snippet)
                }
                .aetherThemeRoot()
            }
        }
    }

    // MARK: - Canvas Rendering Layer

    @ViewBuilder
    private func remoteCanvas(geometry: GeometryProxy) -> some View {
        let currentDesktopSize = viewModel.remoteDesktopSize != .zero
            ? viewModel.remoteDesktopSize
            : CGSize(width: viewModel.framebuffer.width, height: viewModel.framebuffer.height)
        let imageWidth = viewModel.activeCropRect?.width ?? currentDesktopSize.width
        let imageHeight = viewModel.activeCropRect?.height ?? currentDesktopSize.height
        let safeWidth = max(imageWidth, 1)
        let safeHeight = max(imageHeight, 1)
        let fitScale = min(geometry.size.width / safeWidth, geometry.size.height / safeHeight)
        let canvasWidth = safeWidth * fitScale * viewModel.zoomScale
        let canvasHeight = safeHeight * fitScale * viewModel.zoomScale
        let limitX = max(0, (canvasWidth - geometry.size.width) / 2)
        let limitY = max(0, (canvasHeight - geometry.size.height) / 2)
        let offsetX = max(-limitX, min(limitX, viewModel.viewOffset.width))
        let offsetY = max(-limitY, min(limitY, viewModel.viewOffset.height))
        let originX = (geometry.size.width - canvasWidth) / 2 + offsetX
        let originY = (geometry.size.height - canvasHeight) / 2 + offsetY

        ZStack(alignment: .topLeading) {
            // High Performance Metal View
            if let renderer = viewModel.metalRenderer {
                MetalScreenView(renderer: renderer, sourceRect: viewModel.activeCropRect)
                    .frame(width: canvasWidth, height: canvasHeight)
                    .position(x: originX + canvasWidth / 2, y: originY + canvasHeight / 2)
            } else if let cgImage = viewModel.currentImage {
                Image(decorative: viewModel.activeCropRect.flatMap { cgImage.cropping(to: $0) } ?? cgImage, scale: 1.0)
                    .resizable()
                    .frame(width: canvasWidth, height: canvasHeight)
                    .position(x: originX + canvasWidth / 2, y: originY + canvasHeight / 2)
            }

            #if canImport(AppKit)
            // macOS Native Pointer and Keyboard Capture (M-chip Mac)
            if !viewModel.isObserveOnly || viewModel.isPanningViewport {
            MacNativeInputRepresentable(
                cursorUpdates: viewModel.cursorUpdates,
                remoteWidth: imageWidth > 0 ? imageWidth : 1920,
                remoteHeight: imageHeight > 0 ? imageHeight : 1080,
                viewport: CGRect(x: -originX, y: -originY,
                    width: geometry.size.width, height: geometry.size.height),
                isPanning: viewModel.isPanningViewport,
                isRDP: viewModel.isRDP,
                mapCtrlCopyPasteOnMac: sessionPrefs.mapCtrlCopyPasteOnMac,
                onPan: { dx, dy in
                    viewModel.panViewport(dx: dx, dy: dy, limitX: limitX, limitY: limitY)
                },
                onMagnification: { factor, anchor in
                    viewModel.markUserAdjustedZoom()
                    let scale = max(1, min(max(4, viewModel.actualSizeZoomScale), viewModel.zoomScale * factor))
                    let offset = ViewportZoom.offset(current: viewModel.viewOffset,
                        oldScale: viewModel.zoomScale, newScale: scale,
                        baseCanvas: CGSize(width: safeWidth * fitScale, height: safeHeight * fitScale),
                        viewport: geometry.size, anchor: anchor)
                    if offset != viewModel.viewOffset { viewModel.viewOffset = offset }
                    if scale != viewModel.zoomScale { viewModel.zoomScale = scale }
                },
                onTextEvent: { text in viewModel.sendTextString(text) },
                onDragOutsideDetected: {
                    if viewModel.isRDP && viewModel.downloadedRemoteFiles.isEmpty {
                        viewModel.showFileUploadNotice(
                            AppLocalization.string("Tip: Copy a file in Windows (Ctrl+C), then choose File Transfer > Receive File or Folder to download it to your Mac."),
                            durationNanoseconds: 3_500_000_000
                        )
                    }
                },
                onPointerEvent: { mask, x, y in
                    viewModel.sendNativePointer(buttonMask: mask, x: x, y: y)
                },
                onKeyEvent: { down, keySym in
                    viewModel.sendNativeKey(down: down, keySym: keySym)
                }
            )
            .id(viewModel.inputGeneration)
            .frame(width: canvasWidth, height: canvasHeight)
            .position(x: originX + canvasWidth / 2, y: originY + canvasHeight / 2)
            }
            #endif

            #if canImport(UIKit)
            IOSRemoteInputView(
                cursorUpdates: viewModel.cursorUpdates,
                engine: viewModel.trackpadEngine,
                canvas: CGRect(x: originX, y: originY, width: canvasWidth, height: canvasHeight),
                zoom: viewModel.zoomScale,
                maximumZoom: max(4, viewModel.actualSizeZoomScale),
                isPanning: viewModel.isPanningViewport,
                isObserveOnly: viewModel.isObserveOnly,
                isFullscreen: usesFullscreenLayout,
                onToggleFullscreen: { viewModel.toggleFullscreen() },
                onThreeFingerSwipe: { viewModel.handleThreeFingerSwipe($0) },
                onPan: { dx, dy in
                    viewModel.panViewport(dx: dx, dy: dy, limitX: limitX, limitY: limitY)
                },
                onZoom: { scale, anchor in
                    let offset = ViewportZoom.offset(current: viewModel.viewOffset,
                        oldScale: viewModel.zoomScale, newScale: scale,
                        baseCanvas: CGSize(width: safeWidth * fitScale, height: safeHeight * fitScale),
                        viewport: geometry.size, anchor: anchor)
                    if offset != viewModel.viewOffset { viewModel.viewOffset = offset }
                    if scale != viewModel.zoomScale { viewModel.zoomScale = scale }
                },
                onKeyEvent: { viewModel.remoteInteraction.send(); viewModel.sendNativeKey(down: $0, keySym: $1) },
                onRemoteInteraction: { viewModel.remoteInteraction.send() },
                onPencilToolbarToggle: { location in
                    guard !usesFullscreenLayout, viewModel.keyboardConfiguration.position == .carousel,
                          viewModel.isKeyboardVisible else { return }
                    viewModel.pencilToolbarToggle.send(location)
                }
            )
            .id(viewModel.inputGeneration)
            .frame(width: geometry.size.width, height: geometry.size.height)
            #endif

            // Observe the notice directly so it updates without another frame.
            if lockNotice.isCurtainActive {
                let darkTokens = themeSnapshot.tokens(for: .dark)
                VStack {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            lockNoticeMessage(tokens: darkTokens)
                            lockNoticeActions(tokens: darkTokens)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 8) {
                            lockNoticeMessage(tokens: darkTokens)
                            lockNoticeActions(tokens: darkTokens)
                        }
                    }
                    .foregroundStyle(darkTokens.inkPrimaryColor)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(darkTokens.panelColor.opacity(0.95), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(darkTokens.chipBorderColor, lineWidth: 0.85)
                    )
                    .aetherHUDHitShield()
                    .shadow(color: .black.opacity(0.32), radius: 10, y: 4)
                    .padding(.horizontal, 12)
                    #if os(macOS)
                    .padding(.top, 14)
                    #else
                    .padding(.top, 60)
                    #endif
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .overlay {
            ZStack {
                if isUploadDropTargeted && canAcceptFileDrop {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16)
                            .strokeBorder(Color.accentColor, lineWidth: 3)
                            .padding(8)
                        Label(AppLocalization.string("Drop a file or folder to choose where to send it"), systemImage: "doc.badge.arrow.up")
                            .font(.callout.weight(.semibold))
                            .multilineTextAlignment(.center)
                            .padding(16)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                            .padding(24)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isUploadDropTargeted)
        }
        .dropDestination(for: URL.self, action: { urls, location in
            guard canAcceptFileDrop, !urls.isEmpty else { return false }
            isUploadDropTargeted = false
            let validURLs = urls.filter { $0.isFileURL }
            guard !validURLs.isEmpty else { return false }
            #if os(macOS)
            SessionWindowManager.shared.activateSession(for: viewModel)
            #endif

            if viewModel.isRDP {
                viewModel.transferDroppedFilesToRDP(urls: validURLs, at: location, in: geometry.size)
            } else {
                viewModel.droppedUploadURLs = validURLs
                viewModel.fileUploadNotice = nil
                viewModel.activeModalSheet = .fileUpload
            }
            return true
        }, isTargeted: { isUploadDropTargeted = $0 })
        .onChange(of: fitScale, initial: true) { _, scale in
            viewModel.updateMeasuredActualSizeZoomScale(1 / max(0.001, scale * displayScale))
        }
        .onChange(of: CGSize(width: limitX, height: limitY), initial: true) { _, limits in
            // Persist the visible clamp after zoom, rotation or display changes;
            // otherwise zooming back in restores an obsolete off-screen offset.
            viewModel.panViewport(dx: 0, dy: 0, limitX: limits.width, limitY: limits.height)
        }
    }

    private func lockNoticeMessage(tokens: AetherThemeTokens) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "eye.slash.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tokens.ctaColor)
                .accessibilityHidden(true)
            Text(lockNotice.effectiveNoticeTitle)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(tokens.inkPrimaryColor)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func lockNoticeActions(tokens: AetherThemeTokens) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                lockNoticeDismissAction(tokens: tokens)
                lockNoticeReconnectAction(tokens: tokens)
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 8) {
                lockNoticeDismissAction(tokens: tokens)
                lockNoticeReconnectAction(tokens: tokens)
            }
        }
    }

    private func lockNoticeDismissAction(tokens: AetherThemeTokens) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                lockNotice.toggleCurtain()
            }
        } label: {
            Text(AppLocalization.string("Dismiss"))
        }
        .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens))
    }

    private func lockNoticeReconnectAction(tokens: AetherThemeTokens) -> some View {
        Button {
            viewModel.reconnectSession()
        } label: {
            Text(AppLocalization.string("Reconnect"))
        }
        .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: tokens))
        .help(AppLocalization.string("Restore the session if input stops responding after unlocking"))
    }

    private func fileUploadNoticeView(_ notice: String) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "doc.badge.arrow.up.fill")
                .foregroundStyle(Color.accentColor)
            Text(notice)
                .font(.caption.weight(.medium))
            Spacer(minLength: 0)
            Button { viewModel.fileUploadNotice = nil } label: {
                Image(systemName: "xmark")
                    .frame(minWidth: 28, minHeight: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(AppLocalization.string("Dismiss"))
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .aetherHUDHitShield()
        .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
        .accessibilityIdentifier("file-upload-notice")
    }

    private var downloadedRemoteFilesPillView: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.doc.fill")
                .font(.system(size: 18))
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 2) {
                Text(viewModel.downloadedRemoteFiles.count == 1
                     ? AppLocalization.format("File \"%@\" ready from %@", viewModel.downloadedRemoteFiles[0].lastPathComponent, viewModel.device.name)
                     : AppLocalization.format("%d files ready from %@", viewModel.downloadedRemoteFiles.count, viewModel.device.name))
                    .font(.caption.weight(.semibold))

                #if canImport(AppKit)
                Text(AppLocalization.string("Drag badge to Mac Finder/Desktop, or press ⌘V"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                #else
                Text(AppLocalization.string("Tap Share to save or open received files."))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                #endif
            }

            Spacer(minLength: 6)

            HStack(spacing: 6) {
                ForEach(viewModel.downloadedRemoteFiles.prefix(2), id: \.self) { url in
                    HStack(spacing: 4) {
                        Image(systemName: "doc.fill")
                            .font(.caption2)
                        Text(url.lastPathComponent)
                            .font(.caption2.weight(.medium))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.18), in: Capsule())
                    .draggable(url)
                    .help(AppLocalization.string("Drag to Mac Finder or Desktop"))
                }
            }

            #if canImport(AppKit)
            Button {
                viewModel.revealDownloadedFiles()
            } label: {
                Label(AppLocalization.string("Show in Finder"), systemImage: "folder")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            #else
            Button {
                showingDownloadedFileShare = true
            } label: {
                Label(AppLocalization.string("Share"), systemImage: "square.and.arrow.up")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .sheet(isPresented: $showingDownloadedFileShare) {
                DownloadedFileShareSheet(urls: viewModel.downloadedRemoteFiles)
            }
            #endif

            Button {
                viewModel.downloadedRemoteFiles = []
            } label: {
                #if canImport(AppKit)
                Image(systemName: "xmark")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
                #else
                Image(systemName: "xmark")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                #endif
            }
            .buttonStyle(.plain)
            .accessibilityLabel(AppLocalization.string("Dismiss"))
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1)
        )
        .aetherHUDHitShield()
        .shadow(color: .black.opacity(0.12), radius: 6, x: 0, y: 2)
        .accessibilityIdentifier("downloaded-remote-files-pill")
    }

    // MARK: - Connecting State

    private var hasConnectionFailure: Bool {
        if case .failed = viewModel.sessionState { return true }
        return false
    }

    private var connectingStateView: some View {
        ScrollView {
            connectionStatusContent
                .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center)
        #if os(macOS)
        .padding(.vertical, 24)
        #else
        .padding(.top, 76)
        .padding(.bottom, 24)
        #endif
        .accessibilityIdentifier("connection-recovery")
    }

    private var connectionRetryAction: some View {
        Button { viewModel.reconnectSession() } label: {
            Text(AppLocalization.string("Retry Connection"))
                #if canImport(UIKit)
                .frame(minHeight: 44)
                #endif
        }
        .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: hudTokens))
    }

    private var connectionPasswordAction: some View {
        Button { viewModel.isPromptingPassword = true } label: {
            Label(AppLocalization.string("Enter Password"), systemImage: "key.fill")
                #if canImport(UIKit)
                .frame(minHeight: 44)
                #endif
        }
        .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: hudTokens))
    }

    private var connectionStatusContent: some View {
        VStack(spacing: 16) {
            Image(systemName: "display")
                .font(.system(size: 32, weight: .ultraLight))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 76, height: 76)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 22))
            if viewModel.isAwaitingAutomaticReconnect || (viewModel.sessionState != .disconnected && !hasConnectionFailure) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
            }

            Text(AppLocalization.string(statusDescription))
                .font(.subheadline.weight(.medium))
                .foregroundColor(.white.opacity(0.85))

            Text(viewModel.device.name)
                .font(.headline)
                .foregroundStyle(.white)

            if viewModel.device.name.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(viewModel.device.displayHost) != .orderedSame {
                Text(viewModel.device.displayHost)
                    .font(.caption.monospaced())
                    .foregroundColor(.white.opacity(0.5))
            }

            if case .failed(let err) = viewModel.sessionState {
                Text(AppLocalization.message(err))
                    .font(.caption)
                    .foregroundColor(.red.opacity(0.8))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
            if viewModel.sessionState == .disconnected || hasConnectionFailure {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        connectionRetryAction
                        connectionPasswordAction
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    VStack(spacing: 12) {
                        connectionRetryAction
                        connectionPasswordAction
                    }
                }
                .padding(.top, 4)

                Button {
                    viewModel.activeModalSheet = .logs
                } label: {
                    Label(AppLocalization.string("View Diagnostic Logs"), systemImage: "text.book.closed")
                        .font(.caption)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundColor(.white.opacity(0.7))
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: 420)
        .padding(24)
    }

    private var firstFrameLoadingHUD: some View {
        VStack(spacing: 16) {
            ProgressView()
                .progressViewStyle(.circular)
                .tint(.white)
                .scaleEffect(1.2)

            Text(AppLocalization.string("Loading remote desktop…"))
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .foregroundColor(.white)

            if let progress = viewModel.downloadProgress {
                VStack(spacing: 8) {
                    ProgressView(value: progress.current, total: progress.total)
                        .progressViewStyle(.linear)
                        .tint(hudTokens.ctaColor)
                        .frame(maxWidth: .infinity)

                    Text(AppLocalization.format("Received %.1f MB / %.1f MB (%.0f%%)", progress.current, progress.total, (progress.current / progress.total) * 100))
                        .font(.caption.monospacedDigit())
                        .multilineTextAlignment(.center)
                        .foregroundColor(.white.opacity(0.75))
                }
            } else {
                Text(AppLocalization.string("Connected. Waiting for remote frames…"))
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.65))
                    .multilineTextAlignment(.center)
            }
        }
        .padding(24)
        .background(hudTokens.panelColor.opacity(0.90), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(hudTokens.chipBorderColor.opacity(0.7), lineWidth: 0.85)
        )
        .shadow(color: .black.opacity(0.42), radius: 22, y: 8)
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.95)))
    }

    private var statusDescription: String {
        if viewModel.isAwaitingAutomaticReconnect { return "Connection lost. Retrying automatically…" }
        switch viewModel.sessionState {
        case .disconnected: return "Disconnected"
        case .connecting: return "Connecting to remote computer..."
        case .negotiatingVersion: return "Negotiating RFB 3.8 protocol..."
        case .authenticating: return viewModel.isRDP ? "Authenticating with Windows..." : "Authenticating with Mac..."
        case .initializing: return viewModel.isRDP ? "Initializing RDP session..." : "Initializing screen sharing session..."
        case .connected: return "Connected"
        case .failed: return "Connection failed"
        }
    }

    // MARK: - Floating Top Controls Bar

    private func floatingTopBar(availableWidth: CGFloat) -> some View {
        HStack(spacing: 8) {
            // Close / Disconnect
            Button {
                if let onDisconnect {
                    onDisconnect()
                } else {
                    viewModel.requestDisconnect()
                    dismiss()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.10), in: Circle())
                    #if canImport(UIKit)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    #else
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
                    #endif
            }
            .accessibilityLabel(AppLocalization.string("Disconnect"))

            // Machine Name & State Dot (borderless inline inside the single-layer control island)
            HStack(spacing: 6) {
                Circle()
                    .fill(viewModel.sessionState == .connected ? Color(red: 0.19, green: 0.82, blue: 0.35) : Color.orange)
                    .frame(width: 7, height: 7)
                Text(sessionTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.94))
                    .lineLimit(1)
                    .frame(maxWidth: sessionNameWidth(availableWidth: availableWidth), alignment: .leading)
                    .accessibilityLabel(sessionTitle)
            }
            .padding(.horizontal, 4)

            #if os(macOS)
            if sessionPrefs.showPerformanceHUD {
                Rectangle()
                    .fill(Color.white.opacity(0.14))
                    .frame(width: 0.75, height: 14)
                    .padding(.horizontal, 2)
                PerformanceHUDView(
                    metrics: viewModel.metrics,
                    isTailscale: viewModel.device.isTailscaleNode,
                    embeddedInDarkBar: true
                )
            }
            #endif

            Spacer()

            #if os(macOS)
            macObserveToggleButton

            Menu {
                Button {
                    viewModel.droppedUploadURLs = []
                    viewModel.fileUploadNotice = nil
                    viewModel.activeModalSheet = .fileUpload
                } label: {
                    Label(AppLocalization.string("Send File or Folder"), systemImage: "doc.badge.arrow.up")
                }
                .disabled(!viewModel.canStartFileUpload)

                Button {
                    viewModel.fileDownloadNotice = nil
                    viewModel.activeModalSheet = .fileDownload
                } label: {
                    Label(AppLocalization.string("Receive File or Folder"), systemImage: "arrow.down.doc")
                }
                .disabled(!viewModel.canStartFileDownload)

                if !viewModel.downloadedRemoteFiles.isEmpty {
                    Button {
                        viewModel.revealDownloadedFiles()
                    } label: {
                        Label(AppLocalization.string("Show Received Files in Finder"), systemImage: "folder")
                    }
                }

                Divider()

                if !viewModel.isRDP {
                    Button {
                        viewModel.client.requestRemoteClipboardRefresh()
                    } label: {
                        Label(AppLocalization.string("Pull Remote Clipboard"), systemImage: "arrow.down.doc.on.clipboard")
                    }
                    .disabled(viewModel.sessionState != .connected)
                }

                Toggle(AppLocalization.string("Auto Text Clipboard Sync"), isOn: $viewModel.isAutoClipboardSyncEnabled)
                Toggle(AppLocalization.string("Auto-Download Copied Remote Files"), isOn: $viewModel.isAutoRemoteFileSyncEnabled)
                if !viewModel.isRDP {
                    Toggle(AppLocalization.string("Use Ctrl+C / Ctrl+V on Mac"), isOn: $sessionPrefs.mapCtrlCopyPasteOnMac)
                }
            } label: {
                macMenuControlIcon("arrow.up.arrow.down")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .tint(.white)
            .fixedSize()
            .frame(width: 34, height: 34)
            .contentShape(Rectangle())
            .help(AppLocalization.string("File Transfer & Clipboard Sync"))
            .accessibilityLabel(AppLocalization.string("File Transfer & Clipboard Sync"))

            Menu {
                quickActionsMenuContent
            } label: {
                macMenuControlIcon("bolt.fill")
            }
            .disabled(viewModel.isObserveOnly)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .tint(.white)
            .fixedSize()
            .frame(width: 34, height: 34)
            .contentShape(Rectangle())
            .help(AppLocalization.string("Quick Actions"))
            .accessibilityLabel(AppLocalization.string("Quick Actions"))

            Menu {
                ForEach(displayManager.availableDisplays) { display in
                    Button {
                        displayManager.selectDisplay(id: display.id)
                    } label: {
                        HStack {
                            Text("\(AppLocalization.message(display.name)) (\(display.resolutionDescription))")
                            if displayManager.selectedDisplayId == display.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
                if !viewModel.isRDP {
                    Divider()
                    Menu(AppLocalization.string("Virtual Multi-Monitor Split")) {
                        ForEach(MultiDisplayManager.VirtualSplitMode.allCases) { mode in
                            Button {
                                displayManager.setVirtualSplitMode(mode)
                            } label: {
                                HStack {
                                    Text(AppLocalization.string(mode.rawValue))
                                    if displayManager.virtualSplitMode == mode {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                }
                if displayManager.availableDisplays.count > 1 {
                    Divider()
                    Button {
                        displayManager.cycleNextDisplay()
                    } label: {
                        Label(AppLocalization.string("Switch to Next Display"), systemImage: "arrow.left.arrow.right.square")
                    }
                    if displayManager.selectedDisplayId != 0, let current = displayManager.currentDisplay {
                        Button {
                            SessionWindowManager.shared.openAuxiliaryDisplayWindow(for: viewModel, display: current)
                        } label: {
                            Label(AppLocalization.string("Open Display in New Window"), systemImage: "macwindow.badge.plus")
                        }
                    }
                }
                Divider()
                Button {
                    let targetSize = viewModel.activeCropRect?.size ?? viewModel.remoteDesktopSize
                    SessionWindowManager.shared.fitWindowToRemoteAspectRatio(for: viewModel, remoteSize: targetSize)
                } label: {
                    Label(AppLocalization.string("Fit Window to Aspect Ratio"), systemImage: "aspectratio")
                }
            } label: {
                macMenuControlIcon(displayManager.selectedDisplayId == 0 ? "display.2" : "display")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .tint(.white)
            .fixedSize()
            .frame(width: 34, height: 34)
            .contentShape(Rectangle())
            .help(AppLocalization.string("Switch Remote Display"))
            .accessibilityLabel(AppLocalization.string("Switch Remote Display"))

            Button {
                isWindowFloating = SessionWindowManager.shared.toggleFloating(for: viewModel)
            } label: {
                controlIcon(isWindowFloating ? "pin.fill" : "pin")
            }
            .help(AppLocalization.string(isWindowFloating ? "Unpin Floating Window" : "Float Window on Top"))
            .accessibilityLabel(AppLocalization.string(isWindowFloating ? "Unpin Floating Window" : "Float Window on Top"))

            Button {
                viewModel.saveScreenshotInBackground()
            } label: {
                controlIcon("camera.fill")
            }
            .disabled(viewModel.sessionState != .connected || !viewModel.hasReceivedFirstFrame)
            .help(AppLocalization.string("Save Screenshot"))
            .accessibilityLabel(AppLocalization.string("Save Screenshot"))

            Button { viewModel.activeModalSheet = .logs } label: {
                controlIcon("list.bullet.rectangle")
            }
            .help(AppLocalization.string("View Diagnostic Logs"))
            .accessibilityLabel(AppLocalization.string("View Diagnostic Logs"))
            #endif

            if viewModel.isRDP && viewModel.isRemoteAudioEnabled {
                Button {
                    viewModel.toggleRemoteAudioMute()
                } label: {
                    controlIcon(viewModel.isRemoteAudioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                }
                .help(AppLocalization.string(viewModel.isRemoteAudioMuted ? "Unmute Remote Audio" : "Mute Remote Audio"))
                .accessibilityLabel(AppLocalization.string(viewModel.isRemoteAudioMuted ? "Unmute Remote Audio" : "Mute Remote Audio"))
            }

            // Keep secondary controls inside a menu on narrow screens.
            Menu {
                if let onReturnToLibrary {
                    Button(action: onReturnToLibrary) {
                        Label(AppLocalization.string("Return to Computers"), systemImage: "rectangle.grid.2x2")
                    }
                    .accessibilityIdentifier("session-return-to-library")
                    Divider()
                }
                if viewModel.isRDP {
                    Toggle(AppLocalization.string("Auto-Fit Resolution"), isOn: $viewModel.autoFitResolution)
                    if viewModel.isRemoteAudioEnabled {
                        Toggle(AppLocalization.string("Mute Remote Audio"), isOn: $viewModel.isRemoteAudioMuted)
                    }
                    Divider()
                }
                Button { viewModel.droppedUploadURLs = []; viewModel.fileUploadNotice = nil; viewModel.activeModalSheet = .fileUpload } label: {
                    Label(AppLocalization.string("Send File or Folder"), systemImage: "doc.badge.arrow.up")
                }
                .disabled(!viewModel.canStartFileUpload)
                .accessibilityIdentifier("session-send-file")
                Button { viewModel.fileDownloadNotice = nil; viewModel.activeModalSheet = .fileDownload } label: {
                    Label(AppLocalization.string("Receive File or Folder"), systemImage: "arrow.down.doc")
                }
                .disabled(!viewModel.canStartFileDownload)
                .accessibilityIdentifier("session-receive-file")
                Toggle(AppLocalization.string("Observe Only"), isOn: $viewModel.isObserveOnly)
                Menu {
                    Toggle(AppLocalization.string("Auto Text Clipboard Sync"), isOn: $viewModel.isAutoClipboardSyncEnabled)
                    Toggle(AppLocalization.string("Auto-Download Copied Remote Files"), isOn: $viewModel.isAutoRemoteFileSyncEnabled)
                    Divider()
                    Button {
                        viewModel.sendLocalClipboardToRemote()
                    } label: {
                        Label(AppLocalization.string("Send to Remote Clipboard"), systemImage: "arrow.up.doc.on.clipboard")
                    }
                    .disabled(viewModel.isObserveOnly || viewModel.sessionState != .connected)
                    Button {
                        viewModel.syncClipboardToMac()
                    } label: {
                        Label(AppLocalization.string("Type Clipboard as Keystrokes"), systemImage: "keyboard.badge.ellipsis")
                    }
                    .disabled(viewModel.isObserveOnly || viewModel.sessionState != .connected)
                    if !viewModel.pendingRemoteClipboardFileNames.isEmpty {
                        Divider()
                        Button {
                            _ = viewModel.pullRemoteClipboardFilesToLocal()
                        } label: {
                            let label = viewModel.pendingRemoteClipboardFileNames.count == 1
                                ? AppLocalization.format("Download Copied Remote File (%@)", viewModel.pendingRemoteClipboardFileNames[0])
                                : AppLocalization.format("Download Copied Remote Files (%d)", viewModel.pendingRemoteClipboardFileNames.count)
                            Label(label, systemImage: "icloud.and.arrow.down")
                        }
                        .disabled(!viewModel.canPullRemoteClipboardFiles)
                    }
                    if !viewModel.downloadedRemoteFiles.isEmpty {
                        Divider()
                        #if canImport(AppKit)
                        Button {
                            viewModel.revealDownloadedFiles()
                        } label: {
                            Label(AppLocalization.string("Show Received Files in Finder"), systemImage: "folder")
                        }
                        #else
                        Button {
                            showingDownloadedFileShare = true
                        } label: {
                            Label(AppLocalization.string("Share Received Files"), systemImage: "square.and.arrow.up")
                        }
                        #endif
                    }
                } label: {
                    Label(AppLocalization.string("Clipboard"), systemImage: "doc.on.clipboard")
                }
                quickActionsMenu
                Menu {
                    Button {
                        viewModel.saveScreenshotInBackground()
                    } label: {
                        Label(AppLocalization.string("Save Screenshot"), systemImage: "camera.fill")
                    }
                    .disabled(viewModel.sessionState != .connected || !viewModel.hasReceivedFirstFrame)
                    Button {
                        viewModel.copyScreenshotToClipboard()
                    } label: {
                        Label(AppLocalization.string("Copy Screenshot to Clipboard"), systemImage: "doc.on.clipboard")
                    }
                    .disabled(viewModel.sessionState != .connected || !viewModel.hasReceivedFirstFrame)
                } label: {
                    Label(AppLocalization.string("Screenshot"), systemImage: "camera")
                }
                Button { viewModel.activeModalSheet = .keyboardCustomization } label: {
                    Label(AppLocalization.string("Customize Keyboard Toolbar"), systemImage: "slider.horizontal.3")
                }
                .accessibilityIdentifier("session-customize-keyboard")
                Button { viewModel.activeModalSheet = .displayQuality } label: {
                    Label(AppLocalization.string("Display Quality"), systemImage: "photo")
                }
                .accessibilityIdentifier("session-display-quality")
                Divider()
                #if canImport(UIKit)
                Button { viewModel.activeModalSheet = .logs } label: {
                    Label(AppLocalization.string("Diagnostic Logs"), systemImage: "list.bullet.rectangle")
                }
                #endif
                Button(AppLocalization.string("Fit to Window")) {
                    viewModel.markUserAdjustedZoom()
                    viewModel.zoomScale = 1
                    viewModel.viewOffset = .zero
                    viewModel.isPanningViewport = false
                }
                Button(AppLocalization.string("Actual Size")) {
                    viewModel.markUserAdjustedZoom()
                    viewModel.zoomScale = viewModel.actualSizeZoomScale
                }
                Button(AppLocalization.string("Zoom In")) {
                    viewModel.markUserAdjustedZoom()
                    viewModel.zoomScale = min(max(4, viewModel.actualSizeZoomScale), viewModel.zoomScale * 1.25)
                }
                Button(AppLocalization.string("Zoom Out")) {
                    viewModel.markUserAdjustedZoom()
                    viewModel.zoomScale = max(1, viewModel.zoomScale / 1.25)
                    if viewModel.zoomScale == 1 {
                        viewModel.viewOffset = .zero
                        viewModel.isPanningViewport = false
                    }
                }
                Toggle(AppLocalization.string("Pan View"), isOn: $viewModel.isPanningViewport)
                    #if canImport(UIKit)
                    .disabled(viewModel.zoomScale <= 1 || viewModel.isObserveOnly)
                    #else
                    .disabled(viewModel.zoomScale <= 1)
                    #endif
                Divider()
                ForEach(displayManager.availableDisplays) { display in
                    Button {
                        displayManager.selectDisplay(id: display.id)
                    } label: {
                        HStack {
                            Text(AppLocalization.message(display.name))
                            if displayManager.selectedDisplayId == display.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
                if !viewModel.isRDP {
                    Button {
                        viewModel.triggerHaptic()
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                            lockNotice.toggleCurtain()
                        }
                    } label: {
                        Label(AppLocalization.string(lockNotice.isCurtainActive ? "Dismiss Lock Notice" : "Lock Remote Mac"), systemImage: "lock")
                    }
                    .disabled(viewModel.isObserveOnly && !lockNotice.isCurtainActive)
                }
                Button { viewModel.reconnectSession() } label: {
                    Label(AppLocalization.string("Reconnect"), systemImage: "arrow.clockwise")
                }
            } label: {
                #if os(macOS)
                macMenuControlIcon("ellipsis")
                #else
                controlIcon("ellipsis")
                #endif
            }
            #if os(macOS)
            .menuStyle(.borderlessButton)
            // Match the neighbouring white icon buttons instead of the accent tint and disclosure arrow.
            .menuIndicator(.hidden)
            .tint(.white)
            .fixedSize()
            .frame(width: 34, height: 34)
            .contentShape(Rectangle())
            #endif
            .accessibilityLabel(AppLocalization.string("Session Options"))

            // Touch vs Trackpad Mode Toggle
            #if canImport(UIKit)
            Menu {
                Picker(AppLocalization.string("Input Mode"), selection: $viewModel.inputMode) {
                    Label(AppLocalization.string("Trackpad"), systemImage: "hand.point.up.left.fill").tag(TrackpadEngine.Mode.trackpad)
                    Label(AppLocalization.string("Touch"), systemImage: "hand.tap.fill").tag(TrackpadEngine.Mode.touch)
                }
            } label: {
                controlIcon(viewModel.inputMode == .trackpad ? "hand.point.up.left.fill" : "hand.tap.fill")
            }
            .accessibilityLabel(AppLocalization.string("Input Mode"))
            #endif

            // Keyboard Toolbar Toggle
            Button {
                viewModel.isKeyboardVisible.toggle()
            } label: {
                controlIcon("keyboard")
            }
            .accessibilityLabel(AppLocalization.string(viewModel.isKeyboardVisible ? "Hide Keyboard" : "Show Keyboard"))
            .disabled(viewModel.isObserveOnly)

            #if !os(macOS)
            Button {
                withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.88)) {
                    isMobileTopBarCollapsed = true
                }
            } label: {
                controlIcon("chevron.up")
            }
            .accessibilityLabel(AppLocalization.string("Hide Session Toolbar"))
            #endif
        }
        .buttonStyle(ControlPressStyle())
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(floatingTopBarBackground)
        .overlay {
            Capsule().strokeBorder(hudTokens.chipBorderColor.opacity(0.75), lineWidth: 0.85)
        }
        .contentShape(Capsule())
        .aetherHUDHitShield()
        .shadow(color: .black.opacity(0.36), radius: 16, y: 5)
        .frame(maxWidth: 920)
        .padding(.horizontal, 12)
    }

    private var hudTokens: AetherThemeTokens {
        themeSnapshot.study.resolveTokens(position: themeSnapshot.spectrumPosition, isDark: true)
    }

    private var floatingTopBarBackground: some View {
        ZStack {
            Capsule().fill(.ultraThinMaterial)
            Capsule().fill(hudTokens.panelColor.opacity(0.86))
        }
    }

    #if os(macOS)
    private var macObserveToggleButton: some View {
        let observing = viewModel.isObserveOnly
        let fg: Color = .white
        let bg: Color = observing ? hudTokens.ctaColor : .clear
        return Button {
            viewModel.isObserveOnly.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: observing ? "eye.fill" : "eye")
                    .font(.system(size: 12, weight: .semibold))
                if observing {
                    Text(AppLocalization.string("Observe"))
                        .font(.system(size: 11, weight: .semibold))
                }
            }
            .foregroundStyle(fg)
            .padding(.horizontal, observing ? 10 : 0)
            .frame(minWidth: 34, minHeight: 34)
            .background(bg, in: Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(AppLocalization.string(observing ? "Switch to Control Mode" : "Switch to Observe Only Mode"))
        .accessibilityLabel(AppLocalization.string("Observe Only"))
    }

    private func macMenuControlIcon(_ symbol: String) -> some View {
        Image(nsImage: AetherMacMenuIcon.image(symbol: symbol, width: 34, height: 34, pointSize: 13, weight: .semibold))
            .frame(width: 34, height: 34)
            .contentShape(Rectangle())
    }
    #endif

    private func controlIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            #if canImport(UIKit)
            .frame(width: 44, height: 44)
            #else
            .frame(width: 34, height: 34)
            #endif
            .contentShape(Rectangle())
    }

    private var sessionTitle: String {
        if viewModel.isObserveOnly { return AppLocalization.format("Observe · %@", viewModel.device.name) }
        if viewModel.isPanningViewport { return AppLocalization.format("Pan · %@", viewModel.device.name) }
        return viewModel.device.name
    }

    private func sessionNameWidth(availableWidth: CGFloat) -> CGFloat {
        #if os(macOS)
        return min(170, max(30, availableWidth - 500))
        #else
        return min(260, max(30, availableWidth - 296))
        #endif
    }

    @ViewBuilder
    private var quickActionsMenu: some View {
        Menu {
            quickActionsMenuContent
        } label: {
            Label(AppLocalization.string("Quick Actions"), systemImage: "bolt.fill")
        }
        .disabled(viewModel.isObserveOnly)
    }

    @ViewBuilder
    private var quickActionsMenuContent: some View {
        Button {
            viewModel.typeSavedPassword(appendReturn: true)
        } label: {
            Label(AppLocalization.string("Type Saved Password & Return"), systemImage: "key.fill")
        }
        .disabled(!viewModel.canTypeSavedPassword)

            Button {
                viewModel.typeSavedPassword(appendReturn: false)
            } label: {
                Label(AppLocalization.string("Type Saved Password Only"), systemImage: "ellipsis.rectangle")
            }
            .disabled(!viewModel.canTypeSavedPassword)

            Divider()

            if viewModel.device.deviceType == .mac {
                Button {
                    viewModel.executeShortcut(.missionControl)
                } label: {
                    Label(AppLocalization.string("Mission Control"), systemImage: "macwindow.on.rectangle")
                }
                Button {
                    viewModel.executeShortcut(.showDesktop)
                } label: {
                    Label(AppLocalization.string("Show Desktop"), systemImage: "menubar.rectangle")
                }
                Button {
                    viewModel.executeShortcut(.appSwitcher)
                } label: {
                    Label(AppLocalization.string("App Switcher"), systemImage: "app.badge")
                }
                Button {
                    viewModel.executeShortcut(.appExpose)
                } label: {
                    Label(AppLocalization.string("App Exposé"), systemImage: "rectangle.3.group")
                }
                Button {
                    viewModel.executeShortcut(.spotlight)
                } label: {
                    Label(AppLocalization.string("Spotlight"), systemImage: "magnifyingglass")
                }
                Button {
                    viewModel.executeShortcut(.forceQuit)
                } label: {
                    Label(AppLocalization.string("Force Quit"), systemImage: "xmark.app")
                }
                Divider()
                Menu(AppLocalization.string("Hot Corners")) {
                    Button(AppLocalization.string("Top Left Hot Corner")) {
                        viewModel.triggerHotCorner(.topLeft)
                    }
                    Button(AppLocalization.string("Top Right Hot Corner")) {
                        viewModel.triggerHotCorner(.topRight)
                    }
                    Button(AppLocalization.string("Bottom Left Hot Corner")) {
                        viewModel.triggerHotCorner(.bottomLeft)
                    }
                    Button(AppLocalization.string("Bottom Right Hot Corner")) {
                        viewModel.triggerHotCorner(.bottomRight)
                    }
                }
                Divider()
                Button {
                    viewModel.triggerSystemAction(.logOut)
                } label: {
                    Label(AppLocalization.string("Log Out Remote User"), systemImage: "rectangle.portrait.and.arrow.right")
                }
            } else {
                Button {
                    viewModel.triggerSystemAction(.controlAltDelete)
                } label: {
                    Label(AppLocalization.string("Send Ctrl-Alt-Delete"), systemImage: "keyboard")
                }
                Divider()
                ForEach(MacKeyMap.WindowsShortcut.allCases) { shortcut in
                    Button {
                        viewModel.executeWindowsShortcut(shortcut)
                    } label: {
                        Label(AppLocalization.string(shortcut.rawValue), systemImage: shortcut.iconName)
                    }
                }
            }
            Divider()
            Menu(AppLocalization.string("Media & Hardware Keys")) {
                ForEach(MacKeyMap.RemoteSystemKey.allCases) { systemKey in
                    Button {
                        viewModel.executeRemoteSystemKey(systemKey)
                    } label: {
                        Label(AppLocalization.string(systemKey.rawValue), systemImage: systemKey.iconName)
                    }
                }
            }
            Divider()
            Menu(AppLocalization.string("Quick Snippets")) {
                ForEach(QuickSnippetStore.shared.snippets) { snippet in
                    Button {
                        viewModel.executeQuickSnippet(snippet)
                    } label: {
                        Label(snippet.title, systemImage: snippet.appendReturn ? "terminal.fill" : "text.insert")
                    }
                }
                if !snippetStore.snippets.isEmpty {
                    Divider()
                }
                Button {
                    viewModel.activeModalSheet = .quickSnippets
                } label: {
                    Label(AppLocalization.string("Manage Quick Snippets…"), systemImage: "slider.horizontal.3")
                }
            }
    }
}

struct SeamlessReconnectPillView: View {
    @Environment(\.aetherTheme) private var themeSnapshot
    let statusKey: String
    let onReconnect: () -> Void

    private var darkTokens: AetherThemeTokens {
        themeSnapshot.tokens(for: .dark)
    }

    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
                .tint(darkTokens.ctaColor)
            Text(AppLocalization.string(statusKey))
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(darkTokens.inkPrimaryColor)
                .lineLimit(1)
            Button(action: onReconnect) {
                Text(AppLocalization.string("Reconnect"))
            }
            .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: darkTokens))
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .background(
            darkTokens.panelColor.opacity(0.95),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(darkTokens.chipBorderColor, lineWidth: 0.85)
        )
        .aetherHUDHitShield()
        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
        .accessibilityIdentifier("seamless-reconnect-pill")
    }
}
