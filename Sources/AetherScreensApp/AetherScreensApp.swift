import SwiftUI
import AetherScreensCore
import AppIntents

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

@main
@MainActor
struct AetherScreensMainApp: App {
    #if os(macOS)
    @StateObject private var appUpdater = AppUpdater()
    @ObservedObject private var languageSettings = AppLanguageSettings.shared
    @ObservedObject private var sessionRegistry = SessionRegistry.shared
    @ObservedObject private var sessionPrefs = AppSessionPreferences.shared
    #endif
    var body: some Scene {
        WindowGroup("AetherScreens", id: "library") {
            DeviceListView()
                .aetherThemeRoot()
                #if os(macOS)
                .frame(minWidth: 800, minHeight: 520)
                // Deliver connection links and Shortcuts to the open library instead of a new window.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                #endif
        }
        #if os(macOS)
        .windowStyle(.hiddenTitleBar)
        .commands {
            SidebarCommands()
            CommandGroup(after: .appInfo) {
                Button(AppLocalization.string("Check for Updates…")) { appUpdater.checkForUpdates() }
                    .disabled(!appUpdater.canCheckForUpdates)
            }
            CommandGroup(replacing: .appSettings) {
                Button(AppLocalization.string("Settings…")) {
                    focusLibraryWindow()
                    NotificationCenter.default.post(name: .aetherOpenSettings, object: nil)
                }
                .keyboardShortcut(",", modifiers: [.command])
            }
            CommandGroup(replacing: .newItem) {
                Button(AppLocalization.string("New Computer…")) {
                    focusLibraryWindow()
                    NotificationCenter.default.post(name: .aetherNewComputer, object: nil)
                }
                .keyboardShortcut("n", modifiers: [.command])

                Button(AppLocalization.string("Quick Switcher…")) {
                    focusLibraryWindow()
                    NotificationCenter.default.post(name: .aetherQuickSwitcher, object: nil)
                }
                .keyboardShortcut("k", modifiers: [.command])

                Button(AppLocalization.string("Quick Connect…")) {
                    focusLibraryWindow()
                    NotificationCenter.default.post(name: .aetherQuickConnect, object: nil)
                }
                .keyboardShortcut("k", modifiers: [.command, .shift])
            }
            CommandGroup(after: .sidebar) {
                Divider()
                Button(AppLocalization.string("Grid View")) {
                    NotificationCenter.default.post(name: .aetherSetGridView, object: nil)
                }
                .keyboardShortcut("1", modifiers: [.command, .option])

                Button(AppLocalization.string("List View")) {
                    NotificationCenter.default.post(name: .aetherSetListView, object: nil)
                }
                .keyboardShortcut("2", modifiers: [.command, .option])

                Divider()
                Button(AppLocalization.string("Check Reachability")) {
                    NotificationCenter.default.post(name: .aetherCheckReachability, object: nil)
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Button(AppLocalization.string("Sync Tailscale Devices")) {
                    NotificationCenter.default.post(name: .aetherSyncTailscale, object: nil)
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
            }
            CommandMenu(AppLocalization.string("Session")) {
                let activeSession = SessionWindowManager.shared.focusedSession
                Button(AppLocalization.string(activeSession?.isObserveOnly == true ? "Switch to Control Mode" : "Observe Only")) {
                    activeSession?.isObserveOnly.toggle()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(activeSession == nil)

                Divider()

                Button(AppLocalization.string("Fit to Window")) {
                    guard let s = activeSession else { return }
                    s.markUserAdjustedZoom()
                    s.zoomScale = 1
                    s.viewOffset = .zero
                    s.isPanningViewport = false
                }
                .keyboardShortcut("0", modifiers: [.command, .shift])
                .disabled(activeSession == nil)

                Button(AppLocalization.string("Actual Size")) {
                    guard let s = activeSession else { return }
                    s.markUserAdjustedZoom()
                    s.zoomScale = s.actualSizeZoomScale
                }
                .keyboardShortcut("a", modifiers: [.command, .option])
                .disabled(activeSession == nil)

                Button(AppLocalization.string("Zoom In")) {
                    guard let s = activeSession else { return }
                    s.markUserAdjustedZoom()
                    s.zoomScale = min(max(4, s.actualSizeZoomScale), s.zoomScale * 1.25)
                }
                .keyboardShortcut("=", modifiers: [.command])
                .disabled(activeSession == nil)

                Button(AppLocalization.string("Zoom Out")) {
                    guard let s = activeSession else { return }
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
                    if let s = activeSession {
                        SessionWindowManager.shared.toggleToolbar(for: s)
                    } else {
                        sessionPrefs.showSessionToolbar.toggle()
                        SessionWindowManager.shared.setAllToolbarsVisible(sessionPrefs.showSessionToolbar)
                    }
                }
                .keyboardShortcut("t", modifiers: [.command, .option])

                Button(AppLocalization.string("Show Performance HUD")) {
                    sessionPrefs.showPerformanceHUD.toggle()
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])

                Button(AppLocalization.string("Save Screenshot")) {
                    activeSession?.saveScreenshotInBackground()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(activeSession == nil || activeSession?.hasReceivedFirstFrame != true)

                Button(AppLocalization.string("Type Clipboard as Keystrokes")) {
                    activeSession?.syncClipboardToMac()
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(activeSession == nil || activeSession?.isObserveOnly == true)

                Button(AppLocalization.string(activeSession?.isRemoteAudioMuted == true ? "Unmute Remote Audio" : "Mute Remote Audio")) {
                    activeSession?.toggleRemoteAudioMute()
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(activeSession == nil || activeSession?.isRDP != true || activeSession?.isRemoteAudioEnabled != true)

                Divider()

                Button(AppLocalization.string("Reconnect")) {
                    activeSession?.reconnectSession()
                }
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(activeSession == nil)

                Button(AppLocalization.string("Disconnect")) {
                    guard let id = sessionRegistry.activeSessionID else { return }
                    SessionWindowManager.shared.close(id)
                }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(activeSession == nil)
            }
        }
        #endif

        #if os(macOS)
        MenuBarExtra("AetherScreens", systemImage: "display.2") {
            MenuBarQuickConnectView()
        }
        #endif
    }
    private func focusLibraryWindow() {
        NSApplication.shared.activate(ignoringOtherApps: true)
        if let window = NSApplication.shared.windows.first(where: {
            $0.canBecomeMain && !SessionWindowManager.shared.isManagedWindow($0)
        }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
    }
}

#if os(macOS)
@MainActor
private struct MenuBarQuickConnectView: View {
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
            NSApplication.shared.activate(ignoringOtherApps: true)
            if let window = NSApplication.shared.windows.first(where: {
                $0.canBecomeMain && !SessionWindowManager.shared.isManagedWindow($0)
            }) {
                if window.isMiniaturized { window.deminiaturize(nil) }
                window.makeKeyAndOrderFront(nil)
            } else {
                openWindow(id: "library")
            }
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
