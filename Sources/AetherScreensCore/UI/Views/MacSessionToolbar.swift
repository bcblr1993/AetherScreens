#if os(macOS)
import AppKit
import SwiftUI

/// Manages the native unified-compact `NSToolbar` and collapsible restore titlebar accessory for a macOS session window,
/// keeping 100% of session controls outside the remote desktop canvas with one-click hide/restore.
@MainActor
final class SessionWindowToolbarController: NSObject, NSToolbarDelegate {
    static let toolbarIdentifier = NSToolbar.Identifier("com.aethernative.aetherscreens.sessionToolbar")
    static let controlsItemIdentifier = NSToolbarItem.Identifier("com.aethernative.aetherscreens.sessionControls")

    private weak var window: NSWindow?
    private let session: SessionViewModel
    private let onDisconnect: () -> Void
    private let toolbar: NSToolbar
    private let restoreAccessory: NSTitlebarAccessoryViewController
    private var visibilityObservation: NSKeyValueObservation?
    private var isUpdatingVisibility = false

    var isToolbarVisible: Bool {
        toolbar.isVisible
    }

    init(window: NSWindow, session: SessionViewModel, onDisconnect: @escaping () -> Void) {
        self.window = window
        self.session = session
        self.onDisconnect = onDisconnect
        self.toolbar = NSToolbar(identifier: "\(Self.toolbarIdentifier).\(UUID().uuidString)")
        self.restoreAccessory = NSTitlebarAccessoryViewController()
        super.init()

        let initialVisible = AppSessionPreferences.shared.showSessionToolbar

        let restoreRoot = MacSessionToolbarRestoreButton { [weak self] in
            self?.setToolbarVisible(true)
        }
        .environment(\.locale, AppLanguageSettings.shared.locale)
        .aetherThemeRoot()

        let restoreHosting = NSHostingView(rootView: restoreRoot)
        restoreHosting.sizingOptions = [.intrinsicContentSize]
        let fitSize = restoreHosting.fittingSize
        restoreHosting.frame = NSRect(x: 0, y: 0, width: max(84, ceil(fitSize.width)), height: max(22, ceil(fitSize.height)))
        restoreAccessory.view = restoreHosting
        restoreAccessory.layoutAttribute = .right

        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        window.toolbarStyle = .unifiedCompact
        window.toolbar = toolbar
        toolbar.isVisible = initialVisible
        syncRestoreAccessoryAttachment(toolbarVisible: initialVisible)

        visibilityObservation = toolbar.observe(\.isVisible, options: [.new]) { [weak self] observed, _ in
            let visible = observed.isVisible
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncRestoreAccessoryAttachment(toolbarVisible: visible)
                if !self.isUpdatingVisibility, AppSessionPreferences.shared.showSessionToolbar != visible {
                    AppSessionPreferences.shared.showSessionToolbar = visible
                }
            }
        }
    }

    private func syncRestoreAccessoryAttachment(toolbarVisible: Bool) {
        guard let window else { return }
        if toolbarVisible {
            if let index = window.titlebarAccessoryViewControllers.firstIndex(of: restoreAccessory) {
                window.removeTitlebarAccessoryViewController(at: index)
            }
        } else if !window.titlebarAccessoryViewControllers.contains(restoreAccessory) {
            window.addTitlebarAccessoryViewController(restoreAccessory)
        }
    }

    func setToolbarVisible(_ visible: Bool) {
        isUpdatingVisibility = true
        defer { isUpdatingVisibility = false }
        if toolbar.isVisible != visible {
            toolbar.isVisible = visible
        }
        syncRestoreAccessoryAttachment(toolbarVisible: visible)
        if AppSessionPreferences.shared.showSessionToolbar != visible {
            AppSessionPreferences.shared.showSessionToolbar = visible
        }
    }

    func toggleToolbar() {
        setToolbarVisible(!toolbar.isVisible)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.controlsItemIdentifier]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.controlsItemIdentifier]
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard itemIdentifier == Self.controlsItemIdentifier else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = AppLocalization.string("Session Controls")
        let rootView = MacSessionToolbarControlsView(
            viewModel: session,
            onHideToolbar: { [weak self] in self?.setToolbarVisible(false) },
            onDisconnect: onDisconnect
        )
        .aetherThemeRoot()
        let hosting = NSHostingView(rootView: rootView)
        hosting.sizingOptions = [.intrinsicContentSize]
        item.view = hosting
        return item
    }
}

/// Subtle titlebar-right restore button shown ONLY when the session toolbar is collapsed/hidden,
/// occupying 0 pixels of the remote desktop canvas while enabling instant 1-click restore.
private struct MacSessionToolbarRestoreButton: View {
    @ObservedObject private var languageSettings = AppLanguageSettings.shared
    let onRestore: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onRestore) {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .bold))
                    Text(AppLocalization.string("Controls"))
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .frame(height: 19)
                .background(Color.primary.opacity(0.07), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(AppLocalization.string("Show Session Toolbar (⌥⌘T)"))
            .accessibilityLabel(AppLocalization.string("Show Session Toolbar"))
            .accessibilityIdentifier("session-toolbar-restore")
        }
        .padding(.trailing, 8)
        .environment(\.locale, languageSettings.locale)
    }
}

/// Unified compact titlebar control strip for macOS remote desktop windows.
struct MacSessionToolbarControlsView: View {
    @ObservedObject private var languageSettings = AppLanguageSettings.shared
    @Environment(\.aetherTheme) private var themeSnapshot
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var viewModel: SessionViewModel
    @ObservedObject private var displayManager: MultiDisplayManager
    @ObservedObject private var lockNotice: CurtainModeManager
    @ObservedObject private var sessionPrefs = AppSessionPreferences.shared
    @ObservedObject private var snippetStore = QuickSnippetStore.shared
    @State private var isWindowFloating: Bool

    let onHideToolbar: () -> Void
    let onDisconnect: () -> Void

    init(
        viewModel: SessionViewModel,
        onHideToolbar: @escaping () -> Void,
        onDisconnect: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.displayManager = viewModel.multiDisplayManager
        self._isWindowFloating = State(initialValue: SessionWindowManager.shared.isFloating(for: viewModel))
        self.lockNotice = viewModel.curtainManager
        self.onHideToolbar = onHideToolbar
        self.onDisconnect = onDisconnect
    }

    private var tokens: AetherThemeTokens {
        themeSnapshot.tokens(for: colorScheme)
    }

    var body: some View {
        HStack(spacing: 4) {
            if sessionPrefs.showPerformanceHUD {
                PerformanceHUDView(
                    metrics: viewModel.metrics,
                    isTailscale: viewModel.device.isTailscaleNode,
                    embeddedInDarkBar: false
                )
                .padding(.trailing, 4)
            }

            // 1. Observe / Control Toggle
            observeToggleButton

            // 2. File Transfer & Clipboard Sync Menu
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

                if !viewModel.pendingRemoteClipboardFileNames.isEmpty {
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

                Divider()

                Toggle(AppLocalization.string("Auto Text Clipboard Sync"), isOn: $viewModel.isAutoClipboardSyncEnabled)
                Toggle(AppLocalization.string("Auto-Download Copied Remote Files"), isOn: $viewModel.isAutoRemoteFileSyncEnabled)
                if !viewModel.isRDP {
                    Toggle(AppLocalization.string("Use Ctrl+C / Ctrl+V on Mac"), isOn: $sessionPrefs.mapCtrlCopyPasteOnMac)
                }
            } label: {
                toolbarMenuIcon("arrow.up.arrow.down")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .tint(.primary)
            .fixedSize()
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
            .help(AppLocalization.string("File Transfer & Clipboard Sync"))
            .accessibilityLabel(AppLocalization.string("File Transfer & Clipboard Sync"))

            // 3. Quick Actions Menu
            Menu {
                quickActionsMenuContent
            } label: {
                toolbarMenuIcon("bolt.fill")
            }
            .disabled(viewModel.isObserveOnly)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .tint(.primary)
            .fixedSize()
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
            .help(AppLocalization.string("Quick Actions"))
            .accessibilityLabel(AppLocalization.string("Quick Actions"))

            // 4. Display, Scaling & Quality Menu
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
                if viewModel.isRDP {
                    Toggle(AppLocalization.string("Auto-Fit Resolution"), isOn: $viewModel.autoFitResolution)
                }
                Button {
                    let targetSize = viewModel.activeCropRect?.size ?? viewModel.remoteDesktopSize
                    SessionWindowManager.shared.fitWindowToRemoteAspectRatio(for: viewModel, remoteSize: targetSize)
                } label: {
                    Label(AppLocalization.string("Fit Window to Aspect Ratio"), systemImage: "aspectratio")
                }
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
                    .disabled(viewModel.zoomScale <= 1)
                Divider()
                Button {
                    viewModel.activeModalSheet = .displayQuality
                } label: {
                    Label(AppLocalization.string("Display Quality"), systemImage: "photo")
                }
            } label: {
                toolbarMenuIcon(displayManager.selectedDisplayId == 0 ? "display.2" : "display")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .tint(.primary)
            .fixedSize()
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
            .help(AppLocalization.string("Switch Remote Display"))
            .accessibilityLabel(AppLocalization.string("Switch Remote Display"))

            // 5. Audio Mute (RDP only)
            if viewModel.isRDP && viewModel.isRemoteAudioEnabled {
                toolbarIconButton(
                    symbol: viewModel.isRemoteAudioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    isActive: viewModel.isRemoteAudioMuted,
                    help: AppLocalization.string(viewModel.isRemoteAudioMuted ? "Unmute Remote Audio" : "Mute Remote Audio")
                ) {
                    viewModel.toggleRemoteAudioMute()
                }
            }

            // 6. Virtual Keyboard Toolbar Toggle
            toolbarIconButton(
                symbol: "keyboard",
                isActive: viewModel.isKeyboardVisible,
                help: AppLocalization.string(viewModel.isKeyboardVisible ? "Hide Keyboard" : "Show Keyboard"),
                disabled: viewModel.isObserveOnly
            ) {
                viewModel.isKeyboardVisible.toggle()
            }

            // 7. More Options Menu (Screenshot, Pin, Logs, Lock, Reconnect, Disconnect)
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

                Divider()

                Button {
                    isWindowFloating = SessionWindowManager.shared.toggleFloating(for: viewModel)
                } label: {
                    Label(
                        AppLocalization.string(isWindowFloating ? "Unpin Floating Window" : "Float Window on Top"),
                        systemImage: isWindowFloating ? "pin.slash" : "pin"
                    )
                }

                Button {
                    viewModel.activeModalSheet = .keyboardCustomization
                } label: {
                    Label(AppLocalization.string("Customize Keyboard Toolbar"), systemImage: "slider.horizontal.3")
                }

                Button {
                    viewModel.activeModalSheet = .logs
                } label: {
                    Label(AppLocalization.string("View Diagnostic Logs"), systemImage: "list.bullet.rectangle")
                }

                if !viewModel.isRDP {
                    Divider()
                    Button {
                        lockNotice.toggleCurtain()
                    } label: {
                        Label(
                            AppLocalization.string(lockNotice.isCurtainActive ? "Dismiss Lock Notice" : "Lock Remote Mac"),
                            systemImage: "lock"
                        )
                    }
                    .disabled(viewModel.isObserveOnly && !lockNotice.isCurtainActive)
                }

                Divider()

                Button(action: onHideToolbar) {
                    Label(AppLocalization.string("Hide Session Toolbar"), systemImage: "chevron.up")
                }

                Button {
                    viewModel.reconnectSession()
                } label: {
                    Label(AppLocalization.string("Reconnect"), systemImage: "arrow.clockwise")
                }

                Button(role: .destructive, action: onDisconnect) {
                    Label(AppLocalization.string("Disconnect"), systemImage: "xmark.circle")
                }
            } label: {
                toolbarMenuIcon("ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .tint(.primary)
            .fixedSize()
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
            .help(AppLocalization.string("Session Options"))
            .accessibilityLabel(AppLocalization.string("Session Options"))

            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(width: 0.75, height: 14)
                .padding(.horizontal, 2)

            // 8. Explicit One-Click Hide / Collapse Toolbar Button
            Button(action: onHideToolbar) {
                Image(systemName: "chevron.up")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(AppLocalization.string("Hide Session Toolbar (⌥⌘T)"))
            .accessibilityLabel(AppLocalization.string("Hide Session Toolbar"))
            .accessibilityIdentifier("session-toolbar-hide")
        }
        .padding(.horizontal, 4)
        .environment(\.locale, languageSettings.locale)
    }

    private var observeToggleButton: some View {
        let observing = viewModel.isObserveOnly
        return Button {
            viewModel.isObserveOnly.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: observing ? "eye.fill" : "eye")
                    .font(.system(size: 12.5, weight: .semibold))
                if observing {
                    Text(AppLocalization.string("Observe"))
                        .font(.system(size: 11, weight: .semibold))
                }
            }
            .foregroundStyle(observing ? .white : .primary)
            .padding(.horizontal, observing ? 8 : 0)
            .frame(minWidth: 28, minHeight: 28)
            .background(observing ? tokens.ctaColor : Color.clear, in: Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(AppLocalization.string(observing ? "Switch to Control Mode" : "Switch to Observe Only Mode"))
        .accessibilityLabel(AppLocalization.string("Observe Only"))
    }

    private func toolbarIconButton(
        symbol: String,
        isActive: Bool = false,
        help: String,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(isActive ? tokens.ctaColor : .primary)
                .frame(width: 28, height: 28)
                .background(
                    isActive ? tokens.ctaColor.opacity(0.14) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.42 : 1.0)
        .help(help)
        .accessibilityLabel(help)
    }

    private func toolbarMenuIcon(_ symbol: String) -> some View {
        Image(nsImage: AetherMacMenuIcon.image(symbol: symbol, width: 28, height: 28, pointSize: 12.5, weight: .semibold))
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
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
            Button { viewModel.executeShortcut(.missionControl) } label: {
                Label(AppLocalization.string("Mission Control"), systemImage: "macwindow.on.rectangle")
            }
            Button { viewModel.executeShortcut(.showDesktop) } label: {
                Label(AppLocalization.string("Show Desktop"), systemImage: "menubar.rectangle")
            }
            Button { viewModel.executeShortcut(.appSwitcher) } label: {
                Label(AppLocalization.string("App Switcher"), systemImage: "app.badge")
            }
            Button { viewModel.executeShortcut(.appExpose) } label: {
                Label(AppLocalization.string("App Exposé"), systemImage: "rectangle.3.group")
            }
            Button { viewModel.executeShortcut(.spotlight) } label: {
                Label(AppLocalization.string("Spotlight"), systemImage: "magnifyingglass")
            }
            Button { viewModel.executeShortcut(.forceQuit) } label: {
                Label(AppLocalization.string("Force Quit"), systemImage: "xmark.app")
            }
            Divider()
            Menu(AppLocalization.string("Hot Corners")) {
                Button(AppLocalization.string("Top Left Hot Corner")) { viewModel.triggerHotCorner(.topLeft) }
                Button(AppLocalization.string("Top Right Hot Corner")) { viewModel.triggerHotCorner(.topRight) }
                Button(AppLocalization.string("Bottom Left Hot Corner")) { viewModel.triggerHotCorner(.bottomLeft) }
                Button(AppLocalization.string("Bottom Right Hot Corner")) { viewModel.triggerHotCorner(.bottomRight) }
            }
            Divider()
            Button { viewModel.triggerSystemAction(.logOut) } label: {
                Label(AppLocalization.string("Log Out Remote User"), systemImage: "rectangle.portrait.and.arrow.right")
            }
        } else {
            Button { viewModel.triggerSystemAction(.controlAltDelete) } label: {
                Label(AppLocalization.string("Send Ctrl-Alt-Delete"), systemImage: "keyboard")
            }
            Divider()
            ForEach(MacKeyMap.WindowsShortcut.allCases) { shortcut in
                Button { viewModel.executeWindowsShortcut(shortcut) } label: {
                    Label(AppLocalization.string(shortcut.rawValue), systemImage: shortcut.iconName)
                }
            }
        }

        Divider()

        Menu(AppLocalization.string("Media & Hardware Keys")) {
            ForEach(MacKeyMap.RemoteSystemKey.allCases) { systemKey in
                Button { viewModel.executeRemoteSystemKey(systemKey) } label: {
                    Label(AppLocalization.string(systemKey.rawValue), systemImage: systemKey.iconName)
                }
            }
        }

        Divider()

        Menu(AppLocalization.string("Quick Snippets")) {
            ForEach(QuickSnippetStore.shared.snippets) { snippet in
                Button { viewModel.executeQuickSnippet(snippet) } label: {
                    Label(snippet.title, systemImage: snippet.appendReturn ? "terminal.fill" : "text.insert")
                }
            }
            if !QuickSnippetStore.shared.snippets.isEmpty {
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
#endif
