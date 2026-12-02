import SwiftUI
import UniformTypeIdentifiers

/// Sidebar navigation category for macOS and iPadOS
public enum DeviceCategory: String, CaseIterable, Identifiable, Sendable {
    case all = "All Computers"
    case favorites = "Favorites"
    case nearby = "Nearby (Bonjour)"
    case tailscale = "Tailscale Nodes"
    case mac = "Macs"
    case windows = "Windows PCs"
    case linux = "Linux"

    public var id: String { rawValue }

    public var icon: String {
        switch self {
        case .all: return "display.2"
        case .favorites: return "star.fill"
        case .nearby: return "dot.radiowaves.left.and.right"
        case .tailscale: return "point.3.connected.trianglepath.dotted"
        case .mac: return "apple.logo"
        case .windows: return "pc"
        case .linux: return "terminal.fill"
        }
    }

    /// Whether a saved computer belongs to this category. Nearby Macs are discovered, never saved.
    public func matches(_ device: RemoteDevice) -> Bool {
        switch self {
        case .all: return true
        case .favorites: return device.isFavorite
        case .nearby: return false
        case .tailscale: return device.isTailscaleNode
        case .mac: return device.deviceType == .mac
        case .windows: return device.deviceType == .windows
        case .linux: return device.deviceType == .linux
        }
    }
}

/// Main dashboard displaying remote machines, Bonjour nearby discovery, Tailscale sync, and quick connect.
/// Fully optimized for both iOS (iPhone & iPad) and macOS (Apple Silicon Mac).
public struct DeviceListView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var languageSettings = AppLanguageSettings.shared
    @ObservedObject private var appLockService = AppLockService.shared
    @ObservedObject private var sessionPrefs = AppSessionPreferences.shared
    @StateObject private var viewModel = DeviceListViewModel()
    @State private var selectedCategory: DeviceCategory = .all
    @State private var showingAddSheet = false
    @State private var showingQuickConnectSheet = false
    @State private var showingQuickSwitcher = false
    @State private var quickConnectDraftHost = ""
    @State private var quickConnectDraftPort = ""
    @State private var quickConnectDraftProtocol: RemoteDevice.RemoteProtocol? = nil
    @State private var hasAutoProbed = false
    @State private var pendingQuickSession: SessionViewModel?
    @State private var showingSettingsSheet = false
    @State private var activeSessionVM: SessionViewModel?
    @State private var editingDevice: RemoteDevice?
    @State private var pendingDeletion: RemoteDevice?
    @State private var showingLogs = false
    @State private var showingConnectionHistory = false
    @State private var showingBulkTagSheet = false
    @State private var historyFilterDevice: RemoteDevice?
    @State private var pendingConnectionLinks: [ConnectionLink.Resolved] = []
    @State private var exportingLibrary = false
    @State private var importingLibrary = false
    @State private var libraryArchiveDocument: DeviceLibraryDocument?
    @AppStorage("aetherscreens.library.layoutMode") private var layoutModeRaw: String = "grid"
    @ObservedObject private var sessionRegistry = SessionRegistry.shared

    private var isListLayout: Bool { layoutModeRaw == "list" }

    private let columns = [
        GridItem(.adaptive(minimum: 230, maximum: 320), spacing: 16)
    ]

    public init() {}

    public var body: some View {
        Group {
        #if os(macOS)
        NavigationSplitView {
            sidebarContent
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 280)
        } detail: {
            mainGridView
                .navigationTitle(AppLocalization.string(selectedCategory.rawValue))
        }
        .onChange(of: sessionRegistry.sessions.count) { _, _ in viewModel.reload() }
        .sheet(item: $editingDevice, onDismiss: openPendingConnectionLink) { dev in
            EditDeviceSheet(device: dev, viewModel: viewModel)
        }
        .sheet(isPresented: $showingLogs, onDismiss: openPendingConnectionLink) {
            DiagnosticLogView()
        }
        .sheet(isPresented: $showingAddSheet, onDismiss: openPendingConnectionLink) {
            AddDeviceSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $showingQuickConnectSheet, onDismiss: openPendingQuickSession) {
            quickConnectSheet
        }
        .sheet(isPresented: $showingSettingsSheet, onDismiss: openPendingConnectionLink) {
            TailscaleSettingsSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $showingConnectionHistory, onDismiss: { historyFilterDevice = nil }) {
            ConnectionHistorySheet(filterDevice: historyFilterDevice)
        }
        .sheet(isPresented: $showingBulkTagSheet) {
            BulkTagSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $showingQuickSwitcher) {
            QuickSwitcherView(
                viewModel: viewModel,
                onFocusSession: { id in SessionWindowManager.shared.focus(id) },
                onConnectDevice: { device, observeOnly in openSession(for: device, observeOnly: observeOnly) },
                onConnectNearby: { mac in viewModel.addDiscoveredMac(mac) },
                onQuickAddressConnect: { host, port, proto in
                    quickConnectDraftHost = host
                    quickConnectDraftPort = port
                    quickConnectDraftProtocol = proto
                    showingQuickConnectSheet = true
                }
            )
        }
        #else
        NavigationStack {
            mainGridView
                .navigationTitle(AppLocalization.string("AetherScreens"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        Text("AetherScreens")
                            .font(.headline)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .accessibilityIdentifier("library-title")
                    }
                }
                .fullScreenCover(item: $activeSessionVM, onDismiss: { viewModel.reload(); openPendingConnectionLink() }) { sessionVM in
                    RemoteDesktopView(viewModel: sessionVM, managesSessionLifecycle: false,
                                      onDisconnect: { closeMobileSession(sessionVM) },
                                      onReturnToLibrary: {
                                          sessionRegistry.returnToLibrary()
                                          activeSessionVM = nil
                                      })
                }
                .sheet(item: $editingDevice, onDismiss: openPendingConnectionLink) { dev in
                    EditDeviceSheet(device: dev, viewModel: viewModel)
                }
                .sheet(isPresented: $showingLogs, onDismiss: openPendingConnectionLink) {
                    DiagnosticLogView()
                }
                .sheet(isPresented: $showingAddSheet, onDismiss: openPendingConnectionLink) {
                    AddDeviceSheet(viewModel: viewModel)
                }
                .sheet(isPresented: $showingQuickConnectSheet, onDismiss: openPendingQuickSession) {
                    quickConnectSheet
                }
                .sheet(isPresented: $showingSettingsSheet, onDismiss: openPendingConnectionLink) {
                    TailscaleSettingsSheet(viewModel: viewModel)
                }
                .sheet(isPresented: $showingConnectionHistory, onDismiss: { historyFilterDevice = nil }) {
                    ConnectionHistorySheet(filterDevice: historyFilterDevice)
                }
                .sheet(isPresented: $showingBulkTagSheet) {
                    BulkTagSheet(viewModel: viewModel)
                }
                .sheet(isPresented: $showingQuickSwitcher) {
                    QuickSwitcherView(
                        viewModel: viewModel,
                        onFocusSession: { id in
                            activeSessionVM = sessionRegistry.activate(id)
                        },
                        onConnectDevice: { device, observeOnly in openSession(for: device, observeOnly: observeOnly) },
                        onConnectNearby: { mac in viewModel.addDiscoveredMac(mac) },
                        onQuickAddressConnect: { host, port, proto in
                            quickConnectDraftHost = host
                            quickConnectDraftPort = port
                            quickConnectDraftProtocol = proto
                            showingQuickConnectSheet = true
                        }
                    )
                }
        }
        #endif
        }
        .allowsHitTesting(!appLockService.blocksAccess)
        .accessibilityHidden(appLockService.blocksAccess)
        .environment(\.locale, languageSettings.locale)
        .onOpenURL(perform: receiveConnectionLink)
        .onReceive(SavedComputerIntentInbox.shared.$revision) { _ in
            Task { @MainActor in
                for id in SavedComputerIntentInbox.shared.drain() {
                    receiveConnectionLink(ConnectionLink.savedURL(for: id))
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .aetherNewComputer)) { _ in
            guard !appLockService.blocksAccess else { return }
            showingAddSheet = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .aetherQuickSwitcher)) { _ in
            guard !appLockService.blocksAccess else { return }
            showingQuickSwitcher = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .aetherQuickConnect)) { _ in
            guard !appLockService.blocksAccess else { return }
            quickConnectDraftHost = ""
            quickConnectDraftPort = ""
            quickConnectDraftProtocol = nil
            showingQuickConnectSheet = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .aetherOpenSettings)) { _ in
            guard !appLockService.blocksAccess else { return }
            showingSettingsSheet = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .aetherSetGridView)) { _ in
            layoutModeRaw = "grid"
        }
        .onReceive(NotificationCenter.default.publisher(for: .aetherSetListView)) { _ in
            layoutModeRaw = "list"
        }
        .onReceive(NotificationCenter.default.publisher(for: .aetherCheckReachability)) { _ in
            Task { await viewModel.probeSavedDevicesReachability() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .aetherSyncTailscale)) { _ in
            Task { await viewModel.syncTailscale() }
        }
        .onAppear {
            if viewModel.syncService.isEnabled {
                Task { await viewModel.syncService.synchronize() }
            }
            if sessionPrefs.autoProbeReachabilityOnLaunch,
               !hasAutoProbed,
               !viewModel.devices.isEmpty,
               ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                hasAutoProbed = true
                Task { await viewModel.probeSavedDevicesReachability() }
            }
        }
        .onChange(of: appLockService.blocksAccess) { _, locked in
            // Links and Shortcuts received while locked wait here until the user unlocks.
            if !locked { openPendingConnectionLink() }
        }
        .overlay {
            if appLockService.isLockEnabled && appLockService.isLocked {
                AppLockOverlayView(service: appLockService)
                    .transition(.opacity)
                    .zIndex(999)
            }
        }
    }

    // MARK: - Sidebar (macOS)

    #if os(macOS)
    private var sidebarContent: some View {
        List(selection: $selectedCategory) {
            if !sessionRegistry.sessions.isEmpty {
                Section(AppLocalization.string("Open Sessions")) {
                    ForEach(sessionRegistry.sessions) { entry in
                        Button {
                            SessionWindowManager.shared.focus(entry.id)
                        } label: {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(entry.viewModel.sessionState == .connected ? Color.green : Color.orange)
                                    .frame(width: 7, height: 7)
                                Text(entry.title)
                                    .lineLimit(1)
                                Spacer()
                                if entry.viewModel.isObserveOnly {
                                    Image(systemName: "eye")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(AppLocalization.string("Focus")) {
                                SessionWindowManager.shared.focus(entry.id)
                            }
                            Button(AppLocalization.string("Disconnect"), role: .destructive) {
                                SessionWindowManager.shared.close(entry.id)
                            }
                        }
                    }
                }
            }
            Section(AppLocalization.string("Library")) {
                ForEach(DeviceCategory.allCases) { category in
                    // Native sidebar badges keep every count in one style.
                    Label(AppLocalization.string(category.rawValue), systemImage: category.icon)
                        .badge(sidebarCount(for: category))
                        .tag(category)
                }
            }
            if !viewModel.allTags.isEmpty {
                Section(AppLocalization.string("Tags")) {
                    ForEach(viewModel.allTags, id: \.self) { tag in
                        let isSelected = viewModel.selectedTag?.caseInsensitiveCompare(tag) == .orderedSame
                        Button {
                            withAnimation(libraryTransitionAnimation) {
                                viewModel.selectedTag = isSelected ? nil : tag
                            }
                        } label: {
                            HStack {
                                Label(tag, systemImage: isSelected ? "tag.fill" : "tag")
                                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                                Spacer()
                                Text("\(viewModel.tagCounts[tag] ?? 0)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button {
                    showingSettingsSheet = true
                } label: {
                    Image(systemName: "gear")
                }
            }
        }
    }
    #endif

    // MARK: - Main Grid View

    private var mainGridView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                dashboardHeader
                if !viewModel.allTags.isEmpty {
                    tagFilterBar
                }
                // Error Notification Banner
                if let err = viewModel.errorMessage {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                        Text(AppLocalization.message(err))
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                        Spacer()
                        Button {
                            viewModel.errorMessage = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(ControlPressStyle())
                        .accessibilityLabel(AppLocalization.string("Dismiss"))
                    }
                    .padding(12)
                    .background(Color.orange.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal)
                }

                // Success / Status Notice Banner
                if let notice = viewModel.statusNotice {
                    HStack {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        Text(AppLocalization.message(notice))
                            .font(.system(size: 13))
                            .foregroundColor(.primary)
                        Spacer()
                        Button {
                            viewModel.statusNotice = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(ControlPressStyle())
                        .accessibilityLabel(AppLocalization.string("Dismiss"))
                    }
                    .padding(12)
                    .background(Color.green.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal)
                }

                // Active Sessions Strip
                if !sessionRegistry.sessions.isEmpty {
                    activeSessionsStrip
                }

                // Discovered Nearby Macs (Bonjour) Section
                if !viewModel.filteredNearbyMacs.isEmpty && (selectedCategory == .all || selectedCategory == .nearby) {
                    nearbyBonjourSection
                }

                // Configured Saved Computers Grid
                let devices = displayedDevices
                if devices.isEmpty && !showsNearbyDevices {
                    emptyStateView
                } else if devices.isEmpty && selectedCategory == .all && viewModel.normalizedSearchQuery.isEmpty {
                    // Nearby Macs replace the full empty state, so keep a pointer to adding a computer.
                    savedComputersHint
                } else if !devices.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        if !viewModel.filteredNearbyMacs.isEmpty {
                            Text(AppLocalization.string("Your computers"))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 20)
                        }

                        Group {
                            if isListLayout {
                                LazyVStack(spacing: 10) {
                                    ForEach(devices) { device in
                                        DeviceListRowView(
                                            device: device,
                                            latencyMs: viewModel.lastProbeLatencyMs[device.id],
                                            isActiveSession: isDeviceLive(device),
                                            onConnect: { openSession(for: device) },
                                            onObserve: { openSession(for: device, observeOnly: true) },
                                            onWake: (device.macAddress?.isEmpty == false) ? { viewModel.wakeDevice(device) } : nil,
                                            onEdit: { editingDevice = device }
                                        )
                                        .transition(.opacity)
                                        .contextMenu { deviceContextMenu(for: device) }
                                    }
                                }
                            } else {
                                LazyVGrid(columns: columns, spacing: 16) {
                                    ForEach(devices) { device in
                                        DeviceCardView(
                                            device: device,
                                            latencyMs: viewModel.lastProbeLatencyMs[device.id],
                                            isActiveSession: isDeviceLive(device),
                                            onConnect: { openSession(for: device) },
                                            onObserve: { openSession(for: device, observeOnly: true) },
                                            onEdit: { editingDevice = device },
                                            onWake: { viewModel.wakeDevice(device) }
                                        )
                                        .transition(.opacity)
                                        .contextMenu { deviceContextMenu(for: device) }
                                    }
                                }
                            }
                        }
                        .animation(libraryTransitionAnimation, value: selectedCategory)
                        .animation(libraryTransitionAnimation, value: viewModel.devices.map(\.id))
                        // Deleting also removes Keychain credentials and syncs through iCloud, so confirm first.
                        .confirmationDialog(
                            String(format: AppLocalization.string("Delete \"%@\"?"), pendingDeletion?.name ?? ""),
                            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
                            titleVisibility: .visible
                        ) {
                            Button(AppLocalization.string("Delete"), role: .destructive) {
                                guard let device = pendingDeletion else { return }
                                pendingDeletion = nil
                                viewModel.deleteDevice(device)
                            }
                            Button(AppLocalization.string("Cancel"), role: .cancel) { pendingDeletion = nil }
                        } message: {
                            Text(AppLocalization.string("The saved password and SSH credentials for this computer are removed too. With iCloud Sync on, it is also removed from your other devices."))
                        }
                        .padding(.horizontal, 20)
                    }
                }
            }
            .padding(.vertical, 24)
        }
        .background(dashboardBackground)
        .searchable(text: $viewModel.searchText, prompt: AppLocalization.string("Search computers or Tailscale IP"))
        .refreshable {
            await viewModel.syncTailscale()
        }
        .fileExporter(
            isPresented: $exportingLibrary,
            document: libraryArchiveDocument,
            contentTypes: [.json],
            defaultFilename: "AetherScreens-Computers",
            onCompletion: { result in
                libraryArchiveDocument = nil
                if case .success = result {
                    viewModel.statusNotice = "Exported computers backup"
                } else if case .failure(let error) = result {
                    if let cocoa = error as? CocoaError, cocoa.code == .userCancelled { return }
                    viewModel.errorMessage = error.localizedDescription
                }
            },
            onCancellation: { libraryArchiveDocument = nil }
        )
        .fileImporter(
            isPresented: $importingLibrary,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            do {
                guard let url = try result.get().first else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: url)
                _ = try viewModel.importLibraryArchive(data)
            } catch {
                if let cocoa = error as? CocoaError, cocoa.code == .userCancelled { return }
                viewModel.errorMessage = error.localizedDescription
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                #if os(macOS)
                Button {
                    showingQuickSwitcher = true
                } label: {
                    Image(systemName: "bolt.horizontal.circle")
                }
                .help(AppLocalization.string("Quick Switcher"))
                .accessibilityLabel(AppLocalization.string("Quick Switcher"))

                if !sessionRegistry.sessions.isEmpty {
                    Menu {
                        ForEach(sessionRegistry.sessions) { entry in
                            Button(entry.title) {
                                SessionWindowManager.shared.focus(entry.id)
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 7, height: 7)
                            Text("\(sessionRegistry.sessions.count)")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                    }
                    .accessibilityLabel(AppLocalization.string("Open Sessions"))
                    .help(AppLocalization.string("Open Sessions"))
                }

                // Add Computer Button
                Button {
                    showingAddSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .help(AppLocalization.string("Add Computer Manually"))
                .accessibilityLabel(AppLocalization.string("Add Computer"))

                Menu {
                    Button {
                        quickConnectDraftHost = ""
                        quickConnectDraftPort = ""
                        quickConnectDraftProtocol = nil
                        showingQuickConnectSheet = true
                    } label: {
                        Label(AppLocalization.string("Quick Connect…"), systemImage: "bolt.horizontal")
                    }
                    Divider()
                    libraryUtilityActions
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .help(AppLocalization.string("More Actions"))
                .accessibilityLabel(AppLocalization.string("More Actions"))
                #else
                Menu {
                    ForEach(sessionRegistry.sessions) { entry in
                        Button(entry.title) { activeSessionVM = sessionRegistry.activate(entry.id) }
                            .accessibilityIdentifier("open-session-\(entry.number)")
                    }
                } label: {
                    Label(AppLocalization.string("Open Sessions"), systemImage: "display.2")
                }
                .accessibilityLabel(AppLocalization.string("Open Sessions"))
                .accessibilityIdentifier("open-sessions")
                .disabled(sessionRegistry.sessions.isEmpty)

                // Temporary or optionally saved connection
                Button {
                    quickConnectDraftHost = ""
                    quickConnectDraftPort = ""
                    quickConnectDraftProtocol = nil
                    showingQuickConnectSheet = true
                } label: {
                    Image(systemName: "bolt.horizontal.circle")
                }
                .help(AppLocalization.string("Quick Connect"))
                .accessibilityLabel(AppLocalization.string("Quick Connect"))

                // Add Computer Button
                Button {
                    showingAddSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .help(AppLocalization.string("Add Computer Manually"))
                .accessibilityLabel(AppLocalization.string("Add Computer"))
                #endif
            }

            #if canImport(UIKit)
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Button {
                        showingSettingsSheet = true
                    } label: {
                        Label(AppLocalization.string("Settings"), systemImage: "gear")
                    }
                    Divider()
                    libraryUtilityActions
                } label: {
                    Image(systemName: "gear")
                }
                .accessibilityLabel(AppLocalization.string("More Actions"))
            }
            #endif
        }
    }

    private var libraryTransitionAnimation: Animation? {
        guard !reduceMotion, viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return .smooth(duration: 0.22)
    }

    @ViewBuilder
    private var libraryUtilityActions: some View {
        Button {
            Task { await viewModel.syncTailscale() }
        } label: {
            Label(AppLocalization.string(viewModel.isSyncingTailscale ? "Syncing…" : "Sync Tailscale Devices"), systemImage: "arrow.triangle.2.circlepath")
        }
        .disabled(viewModel.isSyncingTailscale)
        .help(AppLocalization.string("Sync Tailscale Online Nodes"))
        .accessibilityLabel(AppLocalization.string("Sync Tailscale Devices"))

        Button {
            Task { await viewModel.probeSavedDevicesReachability() }
        } label: {
            Label(AppLocalization.string("Check Reachability"), systemImage: "wave.3.right")
        }
        .disabled(viewModel.isProbingReachability || viewModel.devices.isEmpty)
        .help(AppLocalization.string("Check Reachability"))
        .accessibilityLabel(AppLocalization.string("Check Reachability"))

        if !viewModel.devices.isEmpty {
            Button {
                showingBulkTagSheet = true
            } label: {
                Label(AppLocalization.string("Bulk Tag Computers…"), systemImage: "tag")
            }
        }

        if !viewModel.wakeableDevices().isEmpty {
            Button {
                _ = viewModel.wakeAllDevices()
            } label: {
                Label(AppLocalization.string("Wake All Wakeable Computers"), systemImage: "power")
            }
        }

        if viewModel.duplicateDeviceCount > 0 {
            Button {
                _ = viewModel.removeDuplicateDevices()
            } label: {
                Label(
                    AppLocalization.format("Remove Duplicate Computers (%d)", viewModel.duplicateDeviceCount),
                    systemImage: "sparkles"
                )
            }
        }

        Divider()

        Button {
            historyFilterDevice = nil
            showingConnectionHistory = true
        } label: {
            Label(AppLocalization.string("Connection History"), systemImage: "clock.arrow.circlepath")
        }
        .help(AppLocalization.string("Connection History"))
        .accessibilityLabel(AppLocalization.string("Connection History"))

        Button {
            showingLogs = true
        } label: {
            Label(AppLocalization.string("Diagnostic Logs"), systemImage: "list.bullet.rectangle")
        }
        .help(AppLocalization.string("View Diagnostic Logs"))
        .accessibilityLabel(AppLocalization.string("Diagnostic Logs"))

        Divider()

        Menu {
            Button {
                do {
                    let data = try viewModel.exportLibraryArchive()
                    libraryArchiveDocument = DeviceLibraryDocument(data: data)
                    exportingLibrary = true
                } catch {
                    viewModel.errorMessage = error.localizedDescription
                }
            } label: {
                Label(AppLocalization.string("Export Computers…"), systemImage: "square.and.arrow.up")
            }
            .disabled(viewModel.devices.isEmpty)

            Button {
                importingLibrary = true
            } label: {
                Label(AppLocalization.string("Import Computers…"), systemImage: "square.and.arrow.down")
            }

            #if os(macOS)
            Divider()
            Button {
                let sshConfigURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config")
                if let contents = try? String(contentsOf: sshConfigURL, encoding: .utf8) {
                    _ = viewModel.importFromSSHConfig(contents: contents)
                } else {
                    viewModel.errorMessage = "Could not read ~/.ssh/config"
                }
            } label: {
                Label(AppLocalization.string("Import from ~/.ssh/config"), systemImage: "terminal")
            }
            #endif
        } label: {
            Label(AppLocalization.string("Backup & Restore"), systemImage: "externaldrive.badge.icloud")
        }
        .help(AppLocalization.string("Backup & Restore"))
        .accessibilityLabel(AppLocalization.string("Backup & Restore"))
    }

    // MARK: - Active Sessions Strip & Dashboard Header

    private var activeSessionsStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 8, height: 8)
                Text(AppLocalization.string("Open Sessions"))
                    .font(.system(size: 14, weight: .bold))
                Spacer()
                Text("\(sessionRegistry.sessions.count)")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(sessionRegistry.sessions) { entry in
                        HStack(spacing: 10) {
                            Button {
                                #if os(macOS)
                                SessionWindowManager.shared.focus(entry.id)
                                #else
                                activeSessionVM = sessionRegistry.activate(entry.id)
                                #endif
                            } label: {
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(entry.viewModel.sessionState == .connected ? Color.green : Color.orange)
                                        .frame(width: 8, height: 8)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.title)
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text("\(entry.viewModel.device.remoteProtocol.rawValue) · \(entry.viewModel.isObserveOnly ? AppLocalization.string("Observe Only") : AppLocalization.string("Control"))")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .buttonStyle(.plain)

                            #if os(macOS)
                            Button {
                                SessionWindowManager.shared.close(entry.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 14))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help(AppLocalization.string("Disconnect"))
                            .accessibilityLabel(AppLocalization.string("Disconnect"))
                            #endif
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.green.opacity(0.32), lineWidth: 1)
                        }
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private var headerTitle: String {
        if let tag = viewModel.selectedTag {
            return "#\(tag)"
        }
        return AppLocalization.string(selectedCategory.rawValue)
    }

    private var headerSubtitle: String {
        let countText = AppLocalization.format(displayedDevices.count == 1 ? "%d computer" : "%d computers", displayedDevices.count)
        let onlineCount = displayedDevices.filter { viewModel.lastProbeLatencyMs[$0.id] != nil || ($0.isTailscaleNode && $0.isOnline) }.count
        if onlineCount > 0 {
            return "\(countText) · \(AppLocalization.format("%d online", onlineCount))"
        }
        return countText
    }

    private var dashboardHeader: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(headerTitle)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .tracking(-0.5)
                Text(headerSubtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if viewModel.isProbingReachability {
                    ProgressView()
                        .controlSize(.small)
                        .padding(.trailing, 4)
                }

                Menu {
                    Picker(AppLocalization.string("Smart Filter"), selection: $viewModel.smartFilter) {
                        ForEach(DeviceListViewModel.SmartFilter.allCases) { filter in
                            Text(AppLocalization.string(filter.rawValue)).tag(filter)
                        }
                    }
                    if !viewModel.devices.isEmpty {
                        Divider()
                        Button {
                            showingBulkTagSheet = true
                        } label: {
                            Label(AppLocalization.string("Bulk Tag Computers…"), systemImage: "tag")
                        }
                    }
                    if !viewModel.wakeableDevices().isEmpty {
                        Divider()
                        Button {
                            _ = viewModel.wakeAllDevices()
                        } label: {
                            Label(AppLocalization.string("Wake All Wakeable Computers"), systemImage: "power")
                        }
                    }
                } label: {
                    Image(systemName: viewModel.smartFilter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(viewModel.smartFilter == .all ? Color.secondary : Color.accentColor)
                        .frame(width: 30, height: 30)
                        .background(.regularMaterial, in: Circle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(AppLocalization.string("Smart Filter"))
                .accessibilityLabel(AppLocalization.string("Smart Filter"))

                Menu {
                    Picker(AppLocalization.string("Sort Order"), selection: $viewModel.sortOrder) {
                        ForEach(DeviceListViewModel.SortOrder.allCases) { order in
                            Text(AppLocalization.string(order.rawValue)).tag(order)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .background(.regularMaterial, in: Circle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(AppLocalization.string("Sort Order"))
                .accessibilityLabel(AppLocalization.string("Sort Order"))

                Button {
                    withAnimation(libraryTransitionAnimation) {
                        layoutModeRaw = isListLayout ? "grid" : "list"
                    }
                } label: {
                    Image(systemName: isListLayout ? "square.grid.2x2" : "list.bullet")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .background(.regularMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .help(AppLocalization.string(isListLayout ? "Switch to Grid View" : "Switch to List View"))
                .accessibilityLabel(AppLocalization.string(isListLayout ? "Switch to Grid View" : "Switch to List View"))
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
    }

    private var tagFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(libraryTransitionAnimation) {
                        viewModel.selectedTag = nil
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "tag")
                            .font(.system(size: 11, weight: .semibold))
                        Text(AppLocalization.string("All Tags"))
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .foregroundStyle(viewModel.selectedTag == nil ? Color.white : Color.primary)
                    .background(
                        viewModel.selectedTag == nil ? Color.accentColor : Color.secondary.opacity(0.12),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)

                ForEach(viewModel.allTags, id: \.self) { tag in
                    let isSelected = viewModel.selectedTag?.caseInsensitiveCompare(tag) == .orderedSame
                    Button {
                        withAnimation(libraryTransitionAnimation) {
                            viewModel.selectedTag = isSelected ? nil : tag
                        }
                    } label: {
                        Text(tag)
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                            .background(
                                isSelected ? Color.accentColor : Color.secondary.opacity(0.12),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if !viewModel.wakeableDevices(matchingTag: tag).isEmpty {
                            Button {
                                _ = viewModel.wakeAllDevices(matchingTag: tag)
                            } label: {
                                Label(AppLocalization.string("Wake All Wakeable Computers"), systemImage: "power")
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
        }
    }

    @ViewBuilder
    private func deviceContextMenu(for device: RemoteDevice) -> some View {
        Button {
            openSession(for: device)
        } label: {
            Label(AppLocalization.string("Connect"), systemImage: "arrow.up.right.video")
        }

        Button {
            openSession(for: device, observeOnly: true)
        } label: {
            Label(AppLocalization.string("Connect in Observe Mode"), systemImage: "eye")
        }

        #if os(macOS)
        Button {
            let session = SessionViewModel(device: device, password: DeviceStore.shared.getPassword(for: device))
            SessionWindowManager.shared.open(session, reuseExisting: false)
        } label: {
            Label(AppLocalization.string("Open in New Window"), systemImage: "macwindow.badge.plus")
        }
        #endif

        Button {
            viewModel.toggleFavorite(for: device)
        } label: {
            Label(
                AppLocalization.string(device.isFavorite ? "Remove from Favorites" : "Add to Favorites"),
                systemImage: device.isFavorite ? "star.slash" : "star"
            )
        }

        Button {
            editingDevice = device
        } label: {
            Label(AppLocalization.string("Edit Computer..."), systemImage: "pencil")
        }

        Button {
            _ = viewModel.duplicateDevice(device)
        } label: {
            Label(AppLocalization.string("Duplicate Computer"), systemImage: "plus.square.on.square")
        }

        Button {
            historyFilterDevice = device
            showingConnectionHistory = true
        } label: {
            Label(AppLocalization.string("Connection History"), systemImage: "clock.arrow.circlepath")
        }

        Button {
            let link = ConnectionLink.savedURL(for: device.id).absoluteString
            #if canImport(UIKit)
            UIPasteboard.general.string = link
            #elseif canImport(AppKit)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(link, forType: .string)
            #endif
            viewModel.statusNotice = "Connection link copied"
        } label: {
            Label(AppLocalization.string("Copy Connection Link"), systemImage: "link")
        }

        Button {
            let shareable = ConnectionLink.connectURL(for: device).absoluteString
            #if canImport(UIKit)
            UIPasteboard.general.string = shareable
            #elseif canImport(AppKit)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(shareable, forType: .string)
            #endif
            viewModel.statusNotice = "Shareable link copied"
        } label: {
            Label(AppLocalization.string("Copy Shareable Connect Link"), systemImage: "square.and.arrow.up")
        }

        if let mac = device.macAddress, !mac.isEmpty {
            Button {
                viewModel.wakeDevice(device)
            } label: {
                Label(AppLocalization.string("Wake Mac (WOL)"), systemImage: "bolt.fill")
            }
        }

        Divider()

        Button(role: .destructive) {
            pendingDeletion = device
        } label: {
            Label(AppLocalization.string("Delete"), systemImage: "trash")
        }
    }

    private var nearbyBonjourSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .foregroundColor(.accentColor)
                Text(AppLocalization.string("Nearby Macs (Local Wi-Fi)"))
                    .font(.system(size: 15, weight: .bold))
                Spacer()
                Text(AppLocalization.format("%d discovered", viewModel.filteredNearbyMacs.count))
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 20)

            // Mouse users need the scroller to discover cards beyond the window edge.
            ScrollView(.horizontal, showsIndicators: Self.showsHorizontalScroller) {
                HStack(spacing: 12) {
                    ForEach(viewModel.filteredNearbyMacs) { discovered in
                        let isSaved = viewModel.isDiscoveredMacSaved(discovered)
                        HStack(spacing: 8) {
                            Button {
                                viewModel.addDiscoveredMac(discovered)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "apple.logo")
                                        .font(.system(size: 18))
                                        .foregroundColor(.primary)
                                        .frame(width: 28, height: 28)
                                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(discovered.name)
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundColor(.primary)
                                            .lineLimit(1)
                                        Text(discovered.host)
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    .frame(width: 152, alignment: .leading)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(AppLocalization.format("Connect to %@", discovered.name))

                            Button {
                                _ = viewModel.saveDiscoveredMac(discovered)
                            } label: {
                                Image(systemName: isSaved ? "checkmark.circle.fill" : "plus.circle.fill")
                                    .font(.system(size: 16))
                                    .foregroundColor(isSaved ? .green : .accentColor)
                            }
                            .buttonStyle(.plain)
                            .disabled(isSaved)
                            .help(AppLocalization.string(isSaved ? "Saved" : "Save Computer"))
                            .accessibilityLabel(AppLocalization.format("Add %@", discovered.name))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(width: 248)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                        )
                    }
                }
                .padding(.horizontal, 20)
                // Keep a visible scroller clear of the card edges.
                .padding(.bottom, Self.showsHorizontalScroller ? 8 : 0)
            }
        }
    }

    #if os(macOS)
    static let showsHorizontalScroller = true
    #else
    static let showsHorizontalScroller = false
    #endif

    private var displayedDevices: [RemoteDevice] {
        viewModel.filteredDevices.filter(selectedCategory.matches)
    }

    private func sidebarCount(for category: DeviceCategory) -> Int {
        switch category {
        case .all: return viewModel.devices.count
        case .nearby: return viewModel.filteredNearbyMacs.count
        default: return viewModel.devices.filter(category.matches).count
        }
    }

    private func isDeviceLive(_ device: RemoteDevice) -> Bool {
        sessionRegistry.sessions.contains { $0.viewModel.device.id == device.id }
    }

    private var showsNearbyDevices: Bool {
        !viewModel.filteredNearbyMacs.isEmpty && (selectedCategory == .all || selectedCategory == .nearby)
    }

    private var dashboardBackground: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .systemGroupedBackground)
        #endif
    }

    private func openSession(for device: RemoteDevice, observeOnly: Bool? = nil) {
        let password = DeviceStore.shared.getPassword(for: device)
        let session = SessionViewModel(device: device, password: password)
        if let observeOnly {
            session.isObserveOnly = observeOnly
        }
        presentSession(session)
    }

    private var quickConnectSheet: some View {
        AddDeviceSheet(
            viewModel: viewModel,
            initialHost: quickConnectDraftHost,
            initialPort: quickConnectDraftPort,
            initialProtocol: quickConnectDraftProtocol
        ) { request, saveComputer in
            pendingQuickSession = try viewModel.prepareQuickSession(request, saveComputer: saveComputer)
        }
    }

    private func openPendingQuickSession() {
        if let session = pendingQuickSession {
            pendingQuickSession = nil
            presentSession(session)
        }
        openPendingConnectionLink()
    }

    private func receiveConnectionLink(_ url: URL) {
        do {
            let link = try ConnectionLink(url: url)
            viewModel.reload()
            let resolved = try link.resolve(devices: viewModel.devices) { DeviceStore.shared.getPassword(for: $0) }
            #if !os(macOS)
            if !resolved.requiresIndependentSession,
               let existing = sessionRegistry.reusableEntry(for: resolved.device.id),
               activeSessionVM === existing.viewModel {
                // The requested saved connection is already presented; do not queue a reopening.
                return
            }
            #endif
            pendingConnectionLinks.append(resolved)
            openPendingConnectionLink()
        } catch let error as ConnectionLink.Failure {
            viewModel.errorMessage = error.messageKey
        } catch {
            viewModel.errorMessage = ConnectionLink.Failure.invalid.messageKey
        }
    }

    private func openPendingConnectionLink() {
        // A locked app must not use saved Keychain passwords to open sessions from links or Shortcuts.
        guard !appLockService.blocksAccess else { return }
        guard !showingAddSheet, !showingQuickConnectSheet, !showingSettingsSheet,
              !showingLogs, editingDevice == nil, pendingQuickSession == nil,
              !pendingConnectionLinks.isEmpty else { return }
        #if !os(macOS)
        guard activeSessionVM == nil else { return }
        #endif
        let resolved = pendingConnectionLinks.removeFirst()
        let session = SessionViewModel(device: resolved.device, password: resolved.password, isTemporary: resolved.isTemporary)
        if let observe = resolved.observeOnly { session.isObserveOnly = observe }
        #if os(macOS)
        SessionWindowManager.shared.open(session, reuseExisting: !resolved.requiresIndependentSession)
        openPendingConnectionLink()
        #else
        presentSession(session, reuseExisting: !resolved.requiresIndependentSession)
        #endif
    }

    private func presentSession(_ session: SessionViewModel, reuseExisting: Bool = true) {
        #if os(macOS)
        SessionWindowManager.shared.open(session, reuseExisting: reuseExisting)
        #else
        let id = sessionRegistry.register(session, reuseExisting: reuseExisting)
        activeSessionVM = sessionRegistry.activate(id)
        if activeSessionVM === session { session.startSession() }
        #endif
    }

    #if !os(macOS)
    private func closeMobileSession(_ session: SessionViewModel) {
        if let entry = sessionRegistry.sessions.first(where: { $0.viewModel === session }) {
            sessionRegistry.close(entry.id)
        }
        activeSessionVM = nil
    }
    #endif

    private var savedComputersHint: some View {
        HStack(spacing: 12) {
            Image(systemName: "display.2")
                .foregroundStyle(.secondary)
            Text(AppLocalization.string("No saved computers yet. Select + on a nearby Mac or add one by address."))
                .font(.system(size: 13))
                .foregroundColor(.secondary)
            Spacer(minLength: 8)
            Button {
                showingAddSheet = true
            } label: {
                Label(AppLocalization.string("Add computer"), systemImage: "plus")
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 20)
        .accessibilityIdentifier("saved-computers-hint")
    }

    private var emptyStateView: some View {
        let isFiltered = viewModel.hasActiveFilters
        return VStack(spacing: 20) {
            Image(systemName: "display.2")
                .font(.system(size: 38, weight: .ultraLight))
                .foregroundStyle(.secondary)
                .frame(width: 88, height: 88)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 24))

            Text(AppLocalization.string(isFiltered ? "No matching computers" : "No computers here yet"))
                .font(.system(size: 20, weight: .semibold))

            Text(AppLocalization.string(isFiltered ? "Try a different name or address." : "Add a computer to start a remote session. You can also sync devices from your tailnet."))
                .font(.system(size: 14))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            if isFiltered {
                Button {
                    withAnimation(libraryTransitionAnimation) {
                        viewModel.resetFilters()
                    }
                } label: {
                    Label(AppLocalization.string("Reset Filters"), systemImage: "arrow.counterclockwise")
                        .font(.system(size: 14, weight: .semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .padding(.top, 6)
            } else if selectedCategory == .all {
                Button {
                    showingAddSheet = true
                } label: {
                    Label(AppLocalization.string("Add computer"), systemImage: "plus")
                        .font(.system(size: 15, weight: .semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .padding(.top, 10)
            }
        }
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }
}

private struct DeviceListRowView: View {
    @ObservedObject private var languageSettings = AppLanguageSettings.shared
    let device: RemoteDevice
    var latencyMs: Int? = nil
    var isActiveSession: Bool = false
    let onConnect: () -> Void
    var onObserve: (() -> Void)? = nil
    let onWake: (() -> Void)?
    let onEdit: () -> Void

    var body: some View {
        Button(action: onConnect) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(red: 0.14, green: 0.18, blue: 0.23))
                        .frame(width: 56, height: 40)
                    if let thumb = ThumbnailStore.shared.cachedThumbnail(for: device.id) {
                        Image(decorative: thumb, scale: 1.0)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 56, height: 40)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } else {
                        Image(systemName: device.deviceType.systemIcon)
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(device.name)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if device.isFavorite {
                            Image(systemName: "star.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(.yellow)
                        }
                        if isActiveSession {
                            HStack(spacing: 4) {
                                Circle().fill(Color.green).frame(width: 6, height: 6)
                                Text(AppLocalization.string("Live"))
                                    .font(.system(size: 9.5, weight: .bold))
                            }
                            .foregroundStyle(.green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.14), in: Capsule())
                        }
                        Text(device.remoteProtocol.rawValue)
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .foregroundStyle(device.remoteProtocol == .rdp ? .blue : .teal)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background((device.remoteProtocol == .rdp ? Color.blue : Color.teal).opacity(0.12), in: Capsule())
                        if let latencyMs {
                            Text("\(latencyMs) ms")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.12), in: Capsule())
                        }
                    }

                    HStack(spacing: 8) {
                        Text("\(device.host):\(device.port)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if let lastConnected = device.lastConnected {
                            Text("· \(DeviceCardView.relativeDateString(lastConnected, locale: languageSettings.locale))")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary.opacity(0.8))
                                .lineLimit(1)
                        } else if let notes = device.notes, !notes.isEmpty {
                            Text("· \(notes)")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary.opacity(0.85))
                                .lineLimit(1)
                        }
                        if !device.tags.isEmpty {
                            HStack(spacing: 4) {
                                ForEach(device.tags.prefix(3), id: \.self) { tag in
                                    Text(tag)
                                        .font(.system(size: 9, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                                }
                            }
                        }
                    }
                }

                Spacer(minLength: 8)

                if let onObserve {
                    Button(action: onObserve) {
                        Image(systemName: "eye")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                            .background(Color.secondary.opacity(0.1), in: Circle())
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(AppLocalization.string("Connect in Observe Mode"))
                    .accessibilityLabel(AppLocalization.string("Connect in Observe Mode"))
                }

                if let onWake {
                    Button(action: onWake) {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.orange)
                            .frame(width: 28, height: 28)
                            .background(Color.orange.opacity(0.14), in: Circle())
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(AppLocalization.string("Wake Mac (WOL)"))
                    .accessibilityLabel(AppLocalization.string("Wake Mac (WOL)"))
                }

                Button(action: onEdit) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(Color.secondary.opacity(0.1), in: Circle())
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(AppLocalization.string("Edit Computer..."))
                .accessibilityLabel(AppLocalization.string("Edit Computer..."))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(isActiveSession ? Color.green.opacity(0.35) : Color.primary.opacity(0.08), lineWidth: 1)
            }
        }
        .buttonStyle(ControlPressStyle(pressedScale: 0.992))
    }
}

public typealias SettingsSheet = TailscaleSettingsSheet

private struct ComputerSyncSettingsSection: View {
    @ObservedObject var service: ComputerSyncService

    var body: some View {
        Section(
            header: Text(AppLocalization.string("iCloud Sync")),
            footer: Text(AppLocalization.string("Sync your saved computers across Mac, iPhone and iPad using iCloud. Passwords and credentials remain encrypted in local Keychain.")).formFooterStyle()
        ) {
            Toggle(AppLocalization.string("iCloud Sync"), isOn: Binding(
                get: { service.isEnabled },
                set: { enabled in
                    Task { await service.setEnabled(enabled) }
                }
            ))
            .accessibilityIdentifier("icloud-sync-toggle")

            if service.isEnabled {
                HStack {
                    Text(service.status.localizedDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("icloud-sync-status")

                    Spacer()

                    if service.status == .syncing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button(AppLocalization.string("Sync Now")) {
                            Task { await service.synchronize() }
                        }
                        .font(.caption)
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("icloud-sync-now")
                    }
                }
            }
        }
    }
}

/// Settings sheet for configuring Tailscale API credentials, iCloud Sync, and Security Lock
public struct TailscaleSettingsSheet: View {
    @ObservedObject private var languageSettings = AppLanguageSettings.shared
    @ObservedObject private var appLockService = AppLockService.shared
    @ObservedObject private var sessionPrefs = AppSessionPreferences.shared
    @ObservedObject public var viewModel: DeviceListViewModel
    @Environment(\.dismiss) private var dismiss

    public init(viewModel: DeviceListViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section(header: Text(AppLocalization.string("Language"))) {
                    Picker(AppLocalization.string("App Language"), selection: $languageSettings.language) {
                        ForEach(AppLanguage.allCases) { language in
                            Text(language.displayName).tag(language)
                        }
                    }
                    .accessibilityIdentifier("app-language")
                }

                Section(
                    header: Text(AppLocalization.string("Session Defaults")),
                    footer: Text(AppLocalization.string("Configure default control mode, display scaling, and window behavior for new remote sessions.")).formFooterStyle()
                ) {
                    Toggle(AppLocalization.string("Start in Observe Only Mode"), isOn: $sessionPrefs.defaultObserveOnly)
                        .accessibilityIdentifier("prefs-default-observe")
                    Picker(AppLocalization.string("Default Scaling"), selection: $sessionPrefs.defaultScalingMode) {
                        ForEach(RemoteDevice.DisplayScalingMode.allCases, id: \.self) { mode in
                            Text(AppLocalization.string(mode.rawValue)).tag(mode)
                        }
                    }
                    .accessibilityIdentifier("prefs-default-scaling")
                    Toggle(AppLocalization.string("Show Performance HUD"), isOn: $sessionPrefs.showPerformanceHUD)
                        .accessibilityIdentifier("prefs-show-hud")
                    #if os(macOS)
                    Toggle(AppLocalization.string("Auto-Hide Session Top Bar"), isOn: $sessionPrefs.autoHideSessionTopBar)
                        .accessibilityIdentifier("prefs-autohide-topbar")
                    Toggle(AppLocalization.string("Confirm Before Closing Active Session"), isOn: $sessionPrefs.confirmBeforeClosingActiveSession)
                        .accessibilityIdentifier("prefs-confirm-close")
                    Toggle(AppLocalization.string("Prefer Tabbed Session Windows"), isOn: $sessionPrefs.preferTabbedSessionWindows)
                        .accessibilityIdentifier("prefs-tabbed-windows")
                    #endif
                    Toggle(AppLocalization.string("Check Reachability on Launch"), isOn: $sessionPrefs.autoProbeReachabilityOnLaunch)
                        .accessibilityIdentifier("prefs-auto-probe")
                }

                ComputerSyncSettingsSection(service: viewModel.syncService)

                Section(
                    header: Text(AppLocalization.string("Security & Privacy")),
                    footer: Text(AppLocalization.string("Require biometric authentication or passcode to unlock AetherScreens and protect saved computer credentials.")).formFooterStyle()
                ) {
                    Toggle(
                        AppLocalization.string("App Lock"),
                        isOn: $appLockService.isLockEnabled
                    )
                    .accessibilityIdentifier("app-lock-toggle")

                    if appLockService.isLockEnabled {
                        Picker(AppLocalization.string("Require Lock"), selection: $appLockService.autoLockInterval) {
                            ForEach(AutoLockInterval.allCases) { interval in
                                Text(AppLocalization.string(interval.titleKey)).tag(interval)
                            }
                        }
                        .accessibilityIdentifier("app-lock-interval-picker")
                    }
                }

                Section(
                    header: Text(AppLocalization.string("Clipboard")),
                    footer: Text(AppLocalization.string("Automatically synchronize the clipboard between your local device and the remote computer during active sessions.")).formFooterStyle()
                ) {
                    Toggle(
                        AppLocalization.string("Automatic Clipboard Sync"),
                        isOn: Binding(
                            get: { UserDefaults.standard.object(forKey: SessionViewModel.autoClipboardSyncKey) as? Bool ?? true },
                            set: { UserDefaults.standard.set($0, forKey: SessionViewModel.autoClipboardSyncKey) }
                        )
                    )
                    .accessibilityIdentifier("auto-clipboard-sync-toggle")
                }

                Section(
                    header: Text(AppLocalization.string("Tailscale API Credentials")),
                    footer: Text(AppLocalization.string("Generate an API Access Token or OAuth Client in your Tailscale Admin Console (Settings > Keys). This allows AetherScreens to automatically discover your online devices.")).formFooterStyle()
                ) {
                    SecureField(AppLocalization.string("API Access Token (tskey-api-...)"), text: $viewModel.tailscaleApiKey)
                        .autocorrectionDisabled()
                        #if canImport(UIKit)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.asciiCapable)
                        #endif
                    TextField(AppLocalization.string("Tailnet Name (Optional, e.g. example.com)"), text: $viewModel.tailnetName)
                        .autocorrectionDisabled()
                        #if canImport(UIKit)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                }

                Section(header: Text(AppLocalization.string("Secure Connection"))) {
                    NavigationLink {
                        SSHKeyLibraryView(viewModel: viewModel)
                    } label: {
                        Label(AppLocalization.string("SSH Keys"), systemImage: "key")
                    }
                    .accessibilityIdentifier("ssh-key-library")
                }

                Section(header: Text(AppLocalization.string("About AetherScreens"))) {
                    Link(destination: URL(string: "https://aethernative.com/apps/aetherscreens/privacy/")!) {
                        Label(AppLocalization.string("Privacy Policy"), systemImage: "hand.raised")
                    }
                    .accessibilityIdentifier("app-privacy-policy")
                    Link(destination: URL(string: "https://aethernative.com/apps/aetherscreens/support/")!) {
                        Label(AppLocalization.string("Support"), systemImage: "questionmark.circle")
                    }
                    .accessibilityIdentifier("app-support")
                }

                Section(header: Text(AppLocalization.string("About macOS Screen Sharing"))) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(AppLocalization.string("1. Open System Settings on Mac > General > Sharing."))
                            .font(.system(size: 13))
                        Text(AppLocalization.string("2. Turn on Screen Sharing."))
                            .font(.system(size: 13))
                        Text(AppLocalization.string("3. Use your Mac account, or enable password access for VNC viewers in Computer Settings."))
                            .font(.system(size: 13))
                        Text(AppLocalization.string("4. For connections across networks, run Tailscale on both devices."))
                            .font(.system(size: 13))
                    }
                    .foregroundColor(.secondary)
                    .padding(.vertical, 4)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(AppLocalization.string("Settings"))
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppLocalization.string("Done")) {
                        dismiss()
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 540, idealWidth: 560, minHeight: 520, idealHeight: 580)
        #endif
    }
}

/// User-triggered vault reads keep private data out of SwiftUI body evaluation.
private struct SSHKeyLibraryView: View {
    @ObservedObject var viewModel: DeviceListViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var keys: [DeviceListViewModel.ManagedSSHKey] = []
    @State private var errorMessage: String?
    @State private var importing = false
    @State private var encryptedImport: EncryptedSSHKeyImport?
    @State private var exporting = false
    @State private var exportDocument: SSHPrivateKeyDocument?
    @State private var pendingExport: DeviceListViewModel.ManagedSSHKey?
    @State private var pendingRemoval: DeviceListViewModel.ManagedSSHKey?
    @State private var pendingRename: DeviceListViewModel.ManagedSSHKey?
    @State private var keyName = ""
    @State private var loaded = false

    var body: some View {
        Form {
            Section {
                Button(AppLocalization.string("Import Private Key")) { importing = true }
                    .accessibilityIdentifier("ssh-library-import")
                    .sheet(item: $encryptedImport) { request in
                        SSHKeyUnlockSheet(request: request) { normalized in
                            try viewModel.importManagedSSHKey(normalized)
                            reload()
                        }
                    }
                HStack {
                    Text(AppLocalization.string("Paste Private Key"))
                    Spacer()
                    PasteButton(payloadType: String.self) { values in
                        do {
                            guard let value = values.first else { throw SSHPrivateKey.Failure.invalid }
                            guard value.utf8.count <= SSHPrivateKey.maximumSize else { throw SSHPrivateKey.Failure.tooLarge }
                            try importKey(Data(value.utf8))
                            reload()
                        } catch { show(error) }
                    }
                    .fixedSize()
                    .accessibilityIdentifier("ssh-library-paste")
                    .accessibilityLabel(AppLocalization.string("Paste Private Key"))
                }
                .accessibilityElement(children: .contain)
            } footer: {
                Text(AppLocalization.string("Import an Ed25519 or ECDSA key, including encrypted ECDSA PKCS#8. Private keys stay in Keychain.")).formFooterStyle()
            }
            if let errorMessage {
                Section {
                    Text(errorMessage).foregroundStyle(.red)
                    Button(AppLocalization.string("Retry")) { reload() }
                }
            }
            Section(header: Text(AppLocalization.string("Saved Private Keys"))) {
                if keys.isEmpty && errorMessage == nil {
                    Text(AppLocalization.string("No saved private keys"))
                        .foregroundStyle(.secondary)
                }
                ForEach(keys) { key in
                    VStack(alignment: .leading, spacing: 8) {
                        if let name = key.name { Text(name).font(.headline) }
                        if let fingerprint = key.fingerprint {
                            Text(fingerprint).font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .accessibilityIdentifier("ssh-library-fingerprint-" + key.id.uuidString)
                        }
                        if let problem = key.problem { Text(problem).foregroundStyle(.red) }
                        Text(key.computers.isEmpty
                             ? AppLocalization.string("Not used by a saved computer")
                             : key.computers.joined(separator: ", "))
                            .font(.caption).foregroundStyle(.secondary)
                        Button(AppLocalization.string("Rename")) {
                            keyName = key.name ?? ""
                            pendingRename = key
                        }
                        .accessibilityIdentifier("ssh-library-rename-" + key.id.uuidString)
                        Button(AppLocalization.string("Export Private Key")) { pendingExport = key }
                            .disabled(key.fingerprint == nil)
                            .accessibilityIdentifier("ssh-library-export-" + key.id.uuidString)
                        Button(AppLocalization.string("Delete"), role: .destructive) { pendingRemoval = key }
                            .disabled(!key.computers.isEmpty)
                            .accessibilityIdentifier("ssh-library-delete-" + key.id.uuidString)
                    }
                    .buttonStyle(.borderless)
                    .padding(.vertical, 4)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(AppLocalization.string("SSH Keys"))
        .onAppear { reload() }
        .alert(AppLocalization.string("Key Name"), isPresented: Binding(
            get: { pendingRename != nil }, set: { if !$0 { pendingRename = nil } })) {
                TextField(AppLocalization.string("Key Name"), text: $keyName)
                    .accessibilityIdentifier("ssh-library-key-name")
                Button(AppLocalization.string("Save")) {
                    guard let key = pendingRename else { return }
                    pendingRename = nil
                    do { try viewModel.renameManagedSSHKey(key.id, name: keyName); reload() }
                    catch { show(error) }
                }
                Button(AppLocalization.string("Cancel"), role: .cancel) { pendingRename = nil }
            }
        .confirmationDialog(AppLocalization.string("Delete Private Key?"),
            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
            titleVisibility: .visible) {
                Button(AppLocalization.string("Delete"), role: .destructive) {
                    guard let key = pendingRemoval else { return }
                    pendingRemoval = nil
                    do { try viewModel.removeManagedSSHKey(key.id); reload() }
                    catch { show(error) }
                }
                Button(AppLocalization.string("Cancel"), role: .cancel) { pendingRemoval = nil }
            }
        .confirmationDialog(AppLocalization.string("Export Private Key?"),
            isPresented: Binding(get: { pendingExport != nil }, set: { if !$0 { pendingExport = nil } }),
            titleVisibility: .visible) {
                Button(AppLocalization.string("Export")) {
                    guard let key = pendingExport, let fingerprint = key.fingerprint else { return }
                    pendingExport = nil
                    do {
                        let data = try viewModel.exportManagedSSHKey(key.id, expectedFingerprint: fingerprint)
                        exportDocument = try SSHPrivateKeyDocument(data: data)
                        exporting = true
                    } catch { exportDocument = nil; show(error) }
                }
                Button(AppLocalization.string("Cancel"), role: .cancel) { pendingExport = nil }
            } message: {
                Text(AppLocalization.string("The exported file contains your unencrypted private key. Choose a trusted destination."))
            }
        .fileExporter(isPresented: $exporting, document: exportDocument, contentTypes: [.plainText],
                      defaultFilename: "ssh-private-key", onCompletion: { result in
            exportDocument = nil
            if case .failure(let error) = result {
                if let cocoa = error as? CocoaError, cocoa.code == .userCancelled { return }
                publishChange { errorMessage = AppLocalization.string("Could not export the private key. Try another destination.") }
            }
        }, onCancellation: { exportDocument = nil })
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data], allowsMultipleSelection: false) { result in
            do {
                guard let url = try result.get().first else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let data = try file.read(upToCount: SSHPrivateKey.maximumSize + 1) ?? Data()
                try importKey(data)
                reload()
            } catch {
                if let cocoa = error as? CocoaError, cocoa.code == .userCancelled { return }
                show(error)
            }
        }
    }

    private func importKey(_ data: Data) throws {
        if let request = try EncryptedSSHKeyImport.request(for: data) {
            encryptedImport = request
        } else {
            try viewModel.importManagedSSHKey(data)
        }
    }

    private func reload() {
        do {
            // Finish vault work before animating the published list changes.
            let refreshed = try viewModel.managedSSHKeys()
            publishChange { keys = refreshed; errorMessage = nil }
            loaded = true
        } catch {
            // Keep the last readable list visible while Retry is offered.
            show(error)
        }
    }

    private func show(_ error: Error) {
        let message = (error as? SSHPrivateKey.Failure)?.errorDescription
            ?? (error as? DeviceListViewModel.KeyManagementFailure)?.errorDescription
            ?? AppLocalization.string("Could not read the saved SSH key from Keychain.")
        publishChange { errorMessage = message }
    }

    private func publishChange(_ update: () -> Void) {
        if loaded && !reduceMotion {
            withAnimation(.easeOut(duration: 0.18), update)
        } else {
            update()
        }
    }
}
