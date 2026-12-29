import SwiftUI
import AetherScreensCore
import AppIntents
#if os(macOS)
import AppKit
#endif

struct AetherScreensMacIntents: AppIntentsPackage {
    static var includedPackages: [any AppIntentsPackage.Type] { [AetherScreensCoreIntents.self] }
}

struct AetherScreensMacShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ConnectSavedComputerIntent(),
                    phrases: ["Connect to \(\.$computer) with \(.applicationName)",
                              "Connect to a computer with \(.applicationName)"],
                    shortTitle: "Connect to Computer", systemImageName: "desktopcomputer")
    }
}

#if os(macOS)
@MainActor
final class AetherScreensAppDelegate: NSObject, NSApplicationDelegate {
    var onReopenLibrary: (() -> Void)?

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            onReopenLibrary?()
            return false
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

private struct LibraryWindowRegistrar: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                LibraryCommandCenter.shared.registerLibraryWindow(window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window {
            LibraryCommandCenter.shared.registerLibraryWindow(window)
        }
    }
}
#endif

@main
@MainActor
struct AetherScreensMainApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(AetherScreensAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @StateObject private var appUpdater = AppUpdater()
    @ObservedObject private var languageSettings = AppLanguageSettings.shared
    @ObservedObject private var sessionRegistry = SessionRegistry.shared
    @ObservedObject private var sessionPrefs = AppSessionPreferences.shared
    @ObservedObject private var appLockService = AppLockService.shared
    #endif
    var body: some Scene {
        #if os(macOS)
        Window("AetherScreens", id: "library") {
            DeviceListView()
                .aetherThemeRoot()
                .frame(minWidth: 800, minHeight: 520)
                .background(LibraryWindowRegistrar())
                // Deliver connection links and Shortcuts to the open library instead of a new window.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                .onAppear {
                    appDelegate.onReopenLibrary = { focusOrOpenLibraryWindow() }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            SidebarCommands()
            CommandGroup(after: .appInfo) {
                Button(AppLocalization.string("Check for Updates…")) { appUpdater.checkForUpdates() }
                    .disabled(!appUpdater.canCheckForUpdates)
            }
            CommandGroup(replacing: .appSettings) {
                Button(AppLocalization.string("Settings…")) {
                    focusOrOpenLibraryWindow()
                    LibraryCommandCenter.shared.dispatch(.aetherOpenSettings)
                }
                .keyboardShortcut(",", modifiers: [.command])
                .disabled(appLockService.blocksAccess)
            }
            CommandGroup(replacing: .newItem) {
                Button(AppLocalization.string("New Computer…")) {
                    focusOrOpenLibraryWindow()
                    LibraryCommandCenter.shared.dispatch(.aetherNewComputer)
                }
                .keyboardShortcut("n", modifiers: [.command])
                .disabled(appLockService.blocksAccess)

                Button(AppLocalization.string("Quick Switcher…")) {
                    focusOrOpenLibraryWindow()
                    LibraryCommandCenter.shared.dispatch(.aetherQuickSwitcher)
                }
                .keyboardShortcut("k", modifiers: [.command])
                .disabled(appLockService.blocksAccess)

                Button(AppLocalization.string("Quick Connect…")) {
                    focusOrOpenLibraryWindow()
                    LibraryCommandCenter.shared.dispatch(.aetherQuickConnect)
                }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(appLockService.blocksAccess)
            }
            CommandGroup(after: .sidebar) {
                Divider()
                Button(AppLocalization.string("Grid View")) {
                    focusOrOpenLibraryWindow()
                    LibraryCommandCenter.shared.dispatch(.aetherSetGridView)
                }
                .keyboardShortcut("1", modifiers: [.command, .option])
                .disabled(appLockService.blocksAccess)

                Button(AppLocalization.string("List View")) {
                    focusOrOpenLibraryWindow()
                    LibraryCommandCenter.shared.dispatch(.aetherSetListView)
                }
                .keyboardShortcut("2", modifiers: [.command, .option])
                .disabled(appLockService.blocksAccess)

                Divider()
                Button(AppLocalization.string("Check Reachability")) {
                    focusOrOpenLibraryWindow()
                    LibraryCommandCenter.shared.dispatch(.aetherCheckReachability)
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(appLockService.blocksAccess)

                Button(AppLocalization.string("Sync Tailscale Devices")) {
                    focusOrOpenLibraryWindow()
                    LibraryCommandCenter.shared.dispatch(.aetherSyncTailscale)
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(appLockService.blocksAccess)
            }
            CommandGroup(after: .windowArrangement) {
                Divider()
                Button(AppLocalization.string("Show AetherScreens Library")) {
                    focusOrOpenLibraryWindow()
                }
                .keyboardShortcut("0", modifiers: [.command])
            }
            CommandMenu(AppLocalization.string("Session")) {
                let locked = appLockService.blocksAccess
                let activeSession = locked ? nil : SessionWindowManager.shared.focusedSession
                Button(AppLocalization.string(activeSession?.isObserveOnly == true ? "Switch to Control Mode" : "Observe Only")) {
                    guard !appLockService.blocksAccess else { return }
                    activeSession?.isObserveOnly.toggle()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(activeSession == nil)

                Divider()

                Button(AppLocalization.string("Fit to Window")) {
                    guard !appLockService.blocksAccess, let s = activeSession else { return }
                    s.markUserAdjustedZoom()
                    s.zoomScale = 1
                    s.viewOffset = .zero
                    s.isPanningViewport = false
                }
                .keyboardShortcut("0", modifiers: [.command, .shift])
                .disabled(activeSession == nil)

                Button(AppLocalization.string("Actual Size")) {
                    guard !appLockService.blocksAccess, let s = activeSession else { return }
                    s.markUserAdjustedZoom()
                    s.zoomScale = s.actualSizeZoomScale
                }
                .keyboardShortcut("a", modifiers: [.command, .option])
                .disabled(activeSession == nil)

                Button(AppLocalization.string("Zoom In")) {
                    guard !appLockService.blocksAccess, let s = activeSession else { return }
                    s.markUserAdjustedZoom()
                    s.zoomScale = min(max(4, s.actualSizeZoomScale), s.zoomScale * 1.25)
                }
                .keyboardShortcut("=", modifiers: [.command])
                .disabled(activeSession == nil)

                Button(AppLocalization.string("Zoom Out")) {
                    guard !appLockService.blocksAccess, let s = activeSession else { return }
                    s.markUserAdjustedZoom()
                    s.zoomScale = max(1, s.zoomScale / 1.25)
                    if s.zoomScale == 1 {
                        s.viewOffset = .zero
                        s.isPanningViewport = false
                    }
                }
                .keyboardShortcut("-", modifiers: [.command])
                .disabled(activeSession == nil)

                Divider()

                let toolbarVisible = activeSession.map { SessionWindowManager.shared.isToolbarVisible(for: $0) } ?? sessionPrefs.showSessionToolbar
                Button(AppLocalization.string(toolbarVisible ? "Hide Session Toolbar" : "Show Session Toolbar")) {
                    guard !appLockService.blocksAccess else { return }
                    if let s = activeSession {
                        SessionWindowManager.shared.toggleToolbar(for: s)
                    } else {
                        sessionPrefs.showSessionToolbar.toggle()
                        SessionWindowManager.shared.setAllToolbarsVisible(sessionPrefs.showSessionToolbar)
                    }
                }
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(locked)

                Button(AppLocalization.string("Show Performance HUD")) {
                    guard !appLockService.blocksAccess else { return }
                    sessionPrefs.showPerformanceHUD.toggle()
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                .disabled(locked)

                Button(AppLocalization.string("Save Screenshot")) {
                    guard !appLockService.blocksAccess else { return }
                    activeSession?.saveScreenshotInBackground()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(activeSession == nil || activeSession?.hasReceivedFirstFrame != true)

                Button(AppLocalization.string("Type Clipboard as Keystrokes")) {
                    guard !appLockService.blocksAccess else { return }
                    activeSession?.syncClipboardToMac()
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(activeSession == nil || activeSession?.isObserveOnly == true)

                Button(AppLocalization.string(activeSession?.isRemoteAudioMuted == true ? "Unmute Remote Audio" : "Mute Remote Audio")) {
                    guard !appLockService.blocksAccess else { return }
                    activeSession?.toggleRemoteAudioMute()
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(activeSession == nil || activeSession?.isRDP != true || activeSession?.isRemoteAudioEnabled != true)

                Divider()

                Button(AppLocalization.string("Reconnect")) {
                    guard !appLockService.blocksAccess else { return }
                    activeSession?.reconnectSession()
                }
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(activeSession == nil)

                Button(AppLocalization.string("Disconnect")) {
                    guard !appLockService.blocksAccess,
                          let id = sessionRegistry.activeSessionID else { return }
                    SessionWindowManager.shared.close(id)
                }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(activeSession == nil)
            }
        }

        MenuBarExtra("AetherScreens", systemImage: "display.2") {
            MenuBarQuickConnectView(onShowLibrary: { focusOrOpenLibraryWindow() })
                .onAppear {
                    appDelegate.onReopenLibrary = { focusOrOpenLibraryWindow() }
                }
        }
        #else
        WindowGroup("AetherScreens", id: "library") {
            DeviceListView()
                .aetherThemeRoot()
        }
        #endif
    }

    #if os(macOS)
    private func focusOrOpenLibraryWindow() {
        NSApplication.shared.activate(ignoringOtherApps: true)
        if let window = LibraryCommandCenter.shared.activeLibraryWindow(excluding: {
            SessionWindowManager.shared.isManagedWindow($0)
        }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "library")
        }
    }
    #endif
}

#if os(macOS)
@MainActor
private struct MenuBarQuickConnectView: View {
    let onShowLibrary: () -> Void
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var sessionRegistry = SessionRegistry.shared
    @ObservedObject private var appLockService = AppLockService.shared
    @State private var storeRevision = 0

    private var savedDevices: [RemoteDevice] {
        _ = storeRevision
        return DeviceStore.shared.devices.sorted { lhs, rhs in
            if lhs.isFavorite != rhs.isFavorite { return lhs.isFavorite && !rhs.isFavorite }
            return (lhs.lastConnected ?? .distantPast) > (rhs.lastConnected ?? .distantPast)
        }
    }

    var body: some View {
        if appLockService.blocksAccess {
            Text(AppLocalization.string("AetherScreens is Locked"))
        } else {
            if !sessionRegistry.sessions.isEmpty {
                Section(AppLocalization.string("Open Sessions")) {
                    ForEach(sessionRegistry.sessions) { entry in
                        MenuBarOpenSessionRow(entry: entry, session: entry.viewModel)
                    }
                }
                Divider()
            }

            let computers = Array(savedDevices.prefix(10))
            if computers.isEmpty {
                Text(AppLocalization.string("No saved computers yet"))
            } else {
                Section(AppLocalization.string("Quick Connect")) {
                    ForEach(computers) { device in
                        Button {
                            NSApplication.shared.activate(ignoringOtherApps: true)
                            DeviceStore.shared.recordConnection(for: device)
                            let password = DeviceStore.shared.getPassword(for: device)
                            let session = SessionViewModel(device: device, password: password)
                            SessionWindowManager.shared.open(session)
                        } label: {
                            Label(
                                "\(device.name) (\(device.remoteProtocol.rawValue))",
                                systemImage: device.deviceType.systemIcon
                            )
                        }
                    }
                }
            }
        }
        Divider()
        Button(AppLocalization.string("Show AetherScreens Library")) {
            onShowLibrary()
        }
        .keyboardShortcut("0", modifiers: [.command])
        .onReceive(NotificationCenter.default.publisher(for: DeviceStore.didChangeNotification, object: DeviceStore.shared)) { _ in
            storeRevision &+= 1
        }
    }
}

@MainActor
private struct MenuBarOpenSessionRow: View {
    let entry: SessionRegistry.Entry
    @ObservedObject var session: SessionViewModel

    var body: some View {
        Button {
            NSApplication.shared.activate(ignoringOtherApps: true)
            SessionWindowManager.shared.focus(entry.id)
        } label: {
            Label(
                session.isObserveOnly ? "\(entry.title) · \(AppLocalization.string("Observe"))" : entry.title,
                systemImage: session.isObserveOnly ? "eye" : "display"
            )
        }
    }
}
#endif
