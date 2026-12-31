import SwiftUI
import UniformTypeIdentifiers

/// Pure 2D grid and list keyboard selection engine for `DeviceListView`.
public enum LibraryKeyboardNavigator {
    public enum Direction: Sendable {
        case left, right, up, down
    }

    public static func estimatedGridColumnCount(containerWidth: CGFloat, horizontalPadding: CGFloat = 40, minItemWidth: CGFloat = 185, spacing: CGFloat = 16) -> Int {
        let usable = max(minItemWidth, containerWidth - horizontalPadding)
        return max(1, Int((usable + spacing) / (minItemWidth + spacing)))
    }

    public static func moveSelection(
        currentID: UUID?,
        devices: [RemoteDevice],
        direction: Direction,
        columnsCount: Int
    ) -> UUID? {
        guard !devices.isEmpty else { return nil }
        let cols = max(1, columnsCount)
        guard let currentID, let idx = devices.firstIndex(where: { $0.id == currentID }) else {
            return devices.first?.id
        }
        let targetIndex: Int
        switch direction {
        case .left:
            targetIndex = max(0, idx - 1)
        case .right:
            targetIndex = min(devices.count - 1, idx + 1)
        case .up:
            targetIndex = idx >= cols ? (idx - cols) : idx
        case .down:
            let next = idx + cols
            if next < devices.count {
                targetIndex = next
            } else {
                let currentRow = idx / cols
                let lastRow = (devices.count - 1) / cols
                targetIndex = currentRow < lastRow ? (devices.count - 1) : idx
            }
        }
        return devices[targetIndex].id
    }
}

/// Sidebar navigation category for macOS and iPadOS.
/// Retains all cases for full backward compatibility while `sidebarPrimaryCategories` drives the streamlined Jump Desktop sidebar.
public enum DeviceCategory: String, CaseIterable, Identifiable, Sendable {
    case all = "All Computers"
    case recent = "Recent"
    case favorites = "Favorites"
    case nearby = "Nearby (Bonjour)"
    case tailscale = "Tailscale Nodes"
    case mac = "Macs"
    case windows = "Windows PCs"
    case linux = "Linux"

    public var id: String { rawValue }

    /// Streamlined 2-item manual-only primary navigation (All Computers + Recent Connections; no auto-discovered Bonjour section).
    public static var sidebarPrimaryCategories: [DeviceCategory] {
        [.all, .recent]
    }

    public var icon: String {
        switch self {
        case .all: return "display.2"
        case .recent: return "clock"
        case .favorites: return "star.fill"
        case .nearby: return "dot.radiowaves.left.and.right"
        case .tailscale: return "point.3.connected.trianglepath.dotted"
        case .mac: return "apple.logo"
        case .windows: return "pc"
        case .linux: return "terminal.fill"
        }
    }

    public var sidebarTitleKey: String {
        switch self {
        case .all: return "All Computers"
        case .recent: return "Recent Connections"
        case .nearby: return "Bonjour"
        default: return rawValue
        }
    }

    /// Whether a saved computer belongs to this category. Nearby Macs are discovered via Bonjour, never auto-saved.
    public func matches(_ device: RemoteDevice) -> Bool {
        switch self {
        case .all: return true
        case .recent: return device.lastConnected != nil
        case .favorites: return device.isFavorite
        case .nearby: return false
        case .tailscale: return device.isTailscaleNode
        case .mac: return device.deviceType == .mac
        case .windows: return device.deviceType == .windows
        case .linux: return device.deviceType == .linux
        }
    }
}

/// Main dashboard displaying saved remote machines in a distraction-free Jump Desktop layout,
/// backed by the 11-theme "Living Light in a Line" dynamic optical engine.
public struct DeviceListView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var systemColorScheme
    @ObservedObject private var themeController: AetherThemeController
    @ObservedObject private var languageSettings = AppLanguageSettings.shared
    @ObservedObject private var appLockService = AppLockService.shared
    @ObservedObject private var sessionPrefs = AppSessionPreferences.shared
    @StateObject private var viewModel: DeviceListViewModel

    @State private var selectedCategory: DeviceCategory = .all
    @State private var selectedDeviceID: UUID?
    @State private var dismissedDuplicateBanner = false
    @State private var measuredGridWidth: CGFloat = 760
    @State private var sidebarTagFilter: String = ""
    @State private var showingAddSheet = false
    @State private var showingQuickConnectSheet = false
    @State private var showingQuickSwitcher = false
    @State private var pendingQuickConnectFromSwitcher = false
    @State private var quickConnectDraftHost = ""
    @State private var quickConnectDraftPort = ""
    @State private var quickConnectDraftProtocol: RemoteDevice.RemoteProtocol? = nil
    @State private var hasAutoProbed = false
    @State private var pendingQuickSession: SessionViewModel?
    @State private var showingSettingsSheet = false
    @State private var initialSettingsTab: SettingsTab = .appearance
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
    @Namespace private var sidebarSelectionNamespace
    @Namespace private var layoutToggleNamespace

    private var isListLayout: Bool { layoutModeRaw == "list" }

    private var tokens: AetherThemeTokens {
        themeController.snapshot.tokens(for: systemColorScheme)
    }

    private let columns = [
        GridItem(.adaptive(minimum: 185, maximum: 240), spacing: 16)
    ]

    #if os(macOS)
    static let showsHorizontalScroller = true
    #else
    static let showsHorizontalScroller = false
    #endif

    public init() {
        self.themeController = .shared
        _viewModel = StateObject(wrappedValue: DeviceListViewModel())
    }

    @MainActor
    public init(viewModel: DeviceListViewModel, themeController: AetherThemeController? = nil) {
        self.themeController = themeController ?? .shared
        _viewModel = StateObject(wrappedValue: viewModel)
    }

    public var body: some View {
        Group {
            #if os(macOS)
            NavigationSplitView {
                sidebarContent
                    .navigationSplitViewColumnWidth(min: 196, ideal: 216, max: 260)
            } detail: {
                mainGridView
                    .navigationTitle(currentContextTitle)
            }
            .onChange(of: sessionRegistry.sessions.count) { _, _ in viewModel.reload() }
            .sheet(item: $editingDevice, onDismiss: openPendingConnectionLink) { dev in
                EditDeviceSheet(device: dev, viewModel: viewModel)
                    .aetherThemeRoot(controller: themeController)
            }
            .sheet(isPresented: $showingLogs, onDismiss: openPendingConnectionLink) {
                DiagnosticLogView()
                    .aetherThemeRoot(controller: themeController)
            }
            .sheet(isPresented: $showingAddSheet, onDismiss: openPendingConnectionLink) {
                AddDeviceSheet(viewModel: viewModel)
                    .aetherThemeRoot(controller: themeController)
            }
            .sheet(isPresented: $showingQuickConnectSheet, onDismiss: openPendingQuickSession) {
                quickConnectSheet
                    .aetherThemeRoot(controller: themeController)
            }
            .sheet(isPresented: $showingSettingsSheet, onDismiss: openPendingConnectionLink) {
                TailscaleSettingsSheet(viewModel: viewModel, initialTab: initialSettingsTab)
                    .aetherThemeRoot(controller: themeController)
            }
            .sheet(isPresented: $showingConnectionHistory, onDismiss: { historyFilterDevice = nil }) {
                ConnectionHistorySheet(filterDevice: historyFilterDevice)
                    .aetherThemeRoot(controller: themeController)
            }
            .sheet(isPresented: $showingBulkTagSheet) {
                BulkTagSheet(viewModel: viewModel)
                    .aetherThemeRoot(controller: themeController)
            }
            .sheet(isPresented: $showingQuickSwitcher, onDismiss: {
                if pendingQuickConnectFromSwitcher {
                    pendingQuickConnectFromSwitcher = false
                    showingQuickConnectSheet = true
                } else {
                    openPendingConnectionLink()
                }
            }) {
                QuickSwitcherView(
                    viewModel: viewModel,
                    onFocusSession: { id in SessionWindowManager.shared.focus(id) },
                    onConnectDevice: { device, observeOnly in openSession(for: device, observeOnly: observeOnly) },
                    onConnectNearby: { mac in viewModel.addDiscoveredMac(mac) },
                    onQuickAddressConnect: { host, port, proto in
                        quickConnectDraftHost = host
                        quickConnectDraftPort = port
                        quickConnectDraftProtocol = proto
                        pendingQuickConnectFromSwitcher = true
                    }
                )
                .aetherThemeRoot(controller: themeController)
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
                        .aetherThemeRoot(controller: themeController)
                    }
                    .sheet(item: $editingDevice, onDismiss: openPendingConnectionLink) { dev in
                        EditDeviceSheet(device: dev, viewModel: viewModel)
                            .aetherThemeRoot(controller: themeController)
                    }
                    .sheet(isPresented: $showingLogs, onDismiss: openPendingConnectionLink) {
                        DiagnosticLogView()
                            .aetherThemeRoot(controller: themeController)
                    }
                    .sheet(isPresented: $showingAddSheet, onDismiss: openPendingConnectionLink) {
                        AddDeviceSheet(viewModel: viewModel)
                            .aetherThemeRoot(controller: themeController)
                    }
                    .sheet(isPresented: $showingQuickConnectSheet, onDismiss: openPendingQuickSession) {
                        quickConnectSheet
                            .aetherThemeRoot(controller: themeController)
                    }
                    .sheet(isPresented: $showingSettingsSheet, onDismiss: openPendingConnectionLink) {
                        TailscaleSettingsSheet(viewModel: viewModel, initialTab: initialSettingsTab)
                            .aetherThemeRoot(controller: themeController)
                    }
                    .sheet(isPresented: $showingConnectionHistory, onDismiss: { historyFilterDevice = nil }) {
                        ConnectionHistorySheet(filterDevice: historyFilterDevice)
                            .aetherThemeRoot(controller: themeController)
                    }
                    .sheet(isPresented: $showingBulkTagSheet) {
                        BulkTagSheet(viewModel: viewModel)
                            .aetherThemeRoot(controller: themeController)
                    }
                    .sheet(isPresented: $showingQuickSwitcher, onDismiss: {
                        if pendingQuickConnectFromSwitcher {
                            pendingQuickConnectFromSwitcher = false
                            showingQuickConnectSheet = true
                        } else {
                            openPendingConnectionLink()
                        }
                    }) {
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
                                pendingQuickConnectFromSwitcher = true
                            }
                        )
                        .aetherThemeRoot(controller: themeController)
                    }
            }
            #endif
        }
        .aetherThemeRoot(controller: themeController)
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
            handleLibraryCommand(.aetherNewComputer)
        }
        .onReceive(NotificationCenter.default.publisher(for: .aetherQuickSwitcher)) { _ in
            guard !appLockService.blocksAccess else { return }
            handleLibraryCommand(.aetherQuickSwitcher)
        }
        .onReceive(NotificationCenter.default.publisher(for: .aetherQuickConnect)) { _ in
            guard !appLockService.blocksAccess else { return }
            handleLibraryCommand(.aetherQuickConnect)
        }
        .onReceive(NotificationCenter.default.publisher(for: .aetherOpenSettings)) { _ in
            guard !appLockService.blocksAccess else { return }
            handleLibraryCommand(.aetherOpenSettings)
        }
        .onReceive(NotificationCenter.default.publisher(for: .aetherSetGridView)) { _ in
            guard !appLockService.blocksAccess else { return }
            layoutModeRaw = "grid"
        }
        .onReceive(NotificationCenter.default.publisher(for: .aetherSetListView)) { _ in
            guard !appLockService.blocksAccess else { return }
            layoutModeRaw = "list"
        }
        .onReceive(NotificationCenter.default.publisher(for: .aetherCheckReachability)) { _ in
            guard !appLockService.blocksAccess else { return }
            Task { await viewModel.probeSavedDevicesReachability() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .aetherSyncTailscale)) { _ in
            guard !appLockService.blocksAccess else { return }
            Task { await viewModel.syncTailscale() }
        }
        .onAppear {
            LibraryCommandCenter.shared.setLibraryViewMounted(true)
            if let pending = LibraryCommandCenter.shared.consumePendingCommand(),
               !appLockService.blocksAccess {
                handleLibraryCommand(pending)
            }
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
        .onDisappear {
            LibraryCommandCenter.shared.setLibraryViewMounted(false)
        }
        .onChange(of: appLockService.blocksAccess) { _, locked in
            if locked {
                dismissAllLibrarySheets()
            } else {
                openPendingConnectionLink()
            }
        }
        .overlay {
            if appLockService.isLockEnabled && appLockService.isLocked {
                AppLockOverlayView(service: appLockService)
                    .transition(.opacity)
                    .zIndex(999)
            }
        }
    }

    private var currentContextTitle: String {
        if let tag = viewModel.selectedTag {
            return tag
        }
        return AppLocalization.string(selectedCategory.sidebarTitleKey)
    }

    // MARK: - Streamlined Jump Desktop Sidebar (VIEW + TAGS + Bottom Footer)

    #if os(macOS)
    private var filteredSidebarTags: [String] {
        let q = sidebarTagFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return viewModel.allTags }
        return viewModel.allTags.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    private var sidebarContent: some View {
        VStack(spacing: 0) {
            // Anchor below the hidden-titlebar traffic lights so NSScrollView starts below the safe-area edge
            // and AppKit's NSSplitViewController never injects a mismatched 38pt contentInset.
            Color.clear.frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Active Sessions quick focus (only when at least 1 session is running)
                    if !sessionRegistry.sessions.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(AppLocalization.string("Open Sessions").uppercased())
                                .font(.system(size: 10.5, weight: .semibold))
                                .tracking(0.8)
                                .foregroundStyle(tokens.inkMutedColor)
                                .padding(.horizontal, 10)

                            ForEach(sessionRegistry.sessions) { entry in
                                SidebarOpenSessionRow(entry: entry, session: entry.viewModel, tokens: tokens)
                            }
                        }
                    }

                    // 1. VIEW Section (All Computers / Recent Connections)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(AppLocalization.string("View").uppercased())
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(0.8)
                            .foregroundStyle(tokens.inkMutedColor)
                            .padding(.horizontal, 10)

                        ForEach(DeviceCategory.sidebarPrimaryCategories) { category in
                            let isSelected = (viewModel.selectedTag == nil && selectedCategory == category)
                            Button {
                                withAnimation(libraryTransitionAnimation) {
                                    viewModel.selectedTag = nil
                                    selectedCategory = category
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Text(AppLocalization.string(category.sidebarTitleKey))
                                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                                        .foregroundStyle(isSelected ? tokens.inkPrimaryColor : tokens.inkMutedColor)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    let count = sidebarCount(for: category)
                                    if count > 0 || category == .all {
                                        Text("\(count)")
                                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                            .monospacedDigit()
                                            .foregroundStyle(isSelected ? tokens.inkPrimaryColor : tokens.inkMutedColor)
                                            .padding(.horizontal, 6.5)
                                            .padding(.vertical, 1.5)
                                            .background(
                                                isSelected ? tokens.stageColor.opacity(0.75) : tokens.panelColor.opacity(0.55),
                                                in: Capsule()
                                            )
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6.5)
                                .background {
                                    if isSelected {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(tokens.chipColor)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .strokeBorder(tokens.chipBorderColor, lineWidth: 0.8)
                                            )
                                            .matchedGeometryEffect(id: "sidebarActivePill", in: sidebarSelectionNamespace)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("sidebar-\(category.rawValue)")
                        }
                    }

                    // 2. TAGS Section (Folder-style grouping like Jump Desktop)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(AppLocalization.string("Tags").uppercased())
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(0.8)
                            .foregroundStyle(tokens.inkMutedColor)
                            .padding(.horizontal, 10)

                        if filteredSidebarTags.isEmpty {
                            Text(AppLocalization.string(viewModel.allTags.isEmpty ? "No tags yet" : "No matching tags"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(tokens.inkMutedColor.opacity(0.75))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                        } else {
                            ForEach(filteredSidebarTags, id: \.self) { tag in
                                let isSelected = (viewModel.selectedTag?.caseInsensitiveCompare(tag) == .orderedSame)
                                Button {
                                    withAnimation(libraryTransitionAnimation) {
                                        if isSelected {
                                            viewModel.selectedTag = nil
                                        } else {
                                            if selectedCategory == .nearby { selectedCategory = .all }
                                            viewModel.selectedTag = tag
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "folder.fill")
                                            .font(.system(size: 12))
                                            .foregroundStyle(isSelected ? tokens.ctaColor : tokens.inkMutedColor)
                                        Text(tag)
                                            .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                                            .foregroundStyle(isSelected ? tokens.inkPrimaryColor : tokens.inkMutedColor)
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        Text("\(viewModel.tagCounts[tag] ?? 0)")
                                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                            .monospacedDigit()
                                            .foregroundStyle(isSelected ? tokens.inkPrimaryColor : tokens.inkMutedColor)
                                            .padding(.horizontal, 6.5)
                                            .padding(.vertical, 1.5)
                                            .background(
                                                isSelected ? tokens.stageColor.opacity(0.75) : tokens.panelColor.opacity(0.45),
                                                in: Capsule()
                                            )
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6.5)
                                    .background {
                                        if isSelected {
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .fill(tokens.chipColor)
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                        .strokeBorder(tokens.chipBorderColor, lineWidth: 0.8)
                                                )
                                                .matchedGeometryEffect(id: "sidebarActivePill", in: sidebarSelectionNamespace)
                                        }
                                    }
                                    .contentShape(Rectangle())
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
                                    Button {
                                        showingBulkTagSheet = true
                                    } label: {
                                        Label(AppLocalization.string("Bulk Tag Computers…"), systemImage: "tag")
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 10)
                .background(SidebarScrollViewInsetNormalizer().frame(width: 0, height: 0))
            }

            // 3. Bottom Tag Filter & Quick Appearance Entry (Jump Desktop Style Footer)
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Button {
                        if viewModel.devices.isEmpty {
                            showingAddSheet = true
                        } else {
                            showingBulkTagSheet = true
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(tokens.inkPrimaryColor)
                            .frame(width: 24, height: 24)
                            .background(tokens.stageColor, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(tokens.panelBorderColor, lineWidth: 0.75)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(AppLocalization.string("Bulk Tag Computers…"))

                    HStack(spacing: 5) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 10.5))
                            .foregroundStyle(tokens.inkMutedColor)
                        TextField(AppLocalization.string("Filter Tags"), text: $sidebarTagFilter)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11.5))
                            .foregroundStyle(tokens.inkPrimaryColor)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(tokens.stageColor, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(tokens.panelBorderColor, lineWidth: 0.75)
                    )
                }

                Button {
                    initialSettingsTab = .appearance
                    showingSettingsSheet = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11))
                            .foregroundStyle(tokens.ctaColor)
                        Text(AppLocalization.string(themeController.selectedStudy.localizationKey))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(tokens.inkMutedColor)
                            .lineLimit(1)
                        Spacer()
                        Text(themeController.selectedStudy.isClassic ? AppLocalization.string("Default") : "\(tokens.percentageInt)%")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(tokens.inkMutedColor)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("sidebar-appearance-button")
            }
            .padding(10)
            .overlay(alignment: .top) {
                Rectangle().fill(tokens.panelBorderColor).frame(height: 0.75)
            }
        }
        .background(tokens.sidebarColor)
    }
    #endif

    // MARK: - Distraction-Free Main Canvas

    private var mainGridView: some View {
        ZStack {
            // Dynamic Color Study stage + 7 fluted S-curve refractive glass backdrop
            tokens.stageColor.ignoresSafeArea()
            AetherLivingOpticsView(
                tokens: tokens,
                isHeroCard: false,
                motionEnabled: themeController.livingMotionEnabled
            )
            .ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    #if !os(macOS)
                    mobileCategoryBar
                    #endif

                    // Transient Error / Status Notices (only when present)
                    if let err = viewModel.errorMessage {
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(AppLocalization.message(err))
                                .font(.system(size: 12.5))
                                .foregroundStyle(tokens.inkPrimaryColor)
                            Spacer()
                            Button {
                                viewModel.errorMessage = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(tokens.inkMutedColor)
                                    .frame(width: 26, height: 26)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(AppLocalization.string("Dismiss"))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(tokens.panelColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.orange.opacity(0.45), lineWidth: 0.9))
                        .padding(.horizontal, 20)
                    }

                    if let notice = viewModel.statusNotice {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color(red: 0.19, green: 0.82, blue: 0.35))
                            Text(AppLocalization.message(notice))
                                .font(.system(size: 12.5))
                                .foregroundStyle(tokens.inkPrimaryColor)
                            Spacer()
                            Button {
                                viewModel.statusNotice = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(tokens.inkMutedColor)
                                    .frame(width: 26, height: 26)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(AppLocalization.string("Dismiss"))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(tokens.panelColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tokens.chipBorderColor, lineWidth: 0.9))
                        .padding(.horizontal, 20)
                    }

                    // One-click non-destructive Duplicate Merge Banner (visible only when duplicates exist)
                    if selectedCategory == .all && viewModel.selectedTag == nil && !viewModel.hasActiveFilters
                        && viewModel.duplicateDeviceCount > 0 && !dismissedDuplicateBanner {
                        HStack(spacing: 10) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(tokens.ctaColor)
                            Text(AppLocalization.format("%d duplicate computers found in your library", viewModel.duplicateDeviceCount))
                                .font(.system(size: 12.5, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(tokens.inkPrimaryColor)
                            Spacer()
                            Button {
                                _ = viewModel.removeDuplicateDevices()
                            } label: {
                                Text(AppLocalization.string("Merge Duplicates"))
                            }
                            .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: tokens))
                            .accessibilityIdentifier("merge-duplicate-computers-button")

                            Button {
                                dismissedDuplicateBanner = true
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(tokens.inkMutedColor)
                                    .frame(width: 26, height: 26)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(AppLocalization.string("Dismiss"))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(tokens.panelColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tokens.panelBorderColor, lineWidth: 0.85))
                        .padding(.horizontal, 20)
                    }

                    let devices = displayedDevices
                    if devices.isEmpty {
                        emptyStateView
                    } else {
                        Group {
                            if isListLayout {
                                VStack(spacing: 0) {
                                    ForEach(Array(devices.enumerated()), id: \.element.id) { idx, device in
                                        DeviceListRowView(
                                            device: device,
                                            tokens: tokens,
                                            latencyMs: viewModel.lastProbeLatencyMs[device.id],
                                            isActiveSession: isDeviceLive(device),
                                            isSelected: selectedDeviceID == device.id,
                                            showTopDivider: idx > 0,
                                            onSelect: { selectedDeviceID = device.id },
                                            onConnect: {
                                                selectedDeviceID = device.id
                                                openSession(for: device)
                                            },
                                            onObserve: { openSession(for: device, observeOnly: true) },
                                            onWake: (device.macAddress?.isEmpty == false) ? { viewModel.wakeDevice(device) } : nil,
                                            onEdit: { editingDevice = device }
                                        )
                                        .contextMenu { deviceContextMenu(for: device) }
                                    }
                                }
                                .background(tokens.panelColor.opacity(0.88), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(tokens.panelBorderColor, lineWidth: 0.9)
                                )
                                .padding(.horizontal, 20)
                            } else {
                                LazyVGrid(columns: columns, spacing: 16) {
                                    ForEach(devices) { device in
                                        DeviceCardView(
                                            device: device,
                                            latencyMs: viewModel.lastProbeLatencyMs[device.id],
                                            isActiveSession: isDeviceLive(device),
                                            isSelected: selectedDeviceID == device.id,
                                            onConnect: {
                                                selectedDeviceID = device.id
                                                openSession(for: device)
                                            },
                                            onSelect: { selectedDeviceID = device.id },
                                            onObserve: { openSession(for: device, observeOnly: true) },
                                            onEdit: { editingDevice = device },
                                            onWake: { viewModel.wakeDevice(device) },
                                            onDelete: { pendingDeletion = device }
                                        )
                                        .transition(.opacity.combined(with: .scale(scale: 0.98)))
                                        .contextMenu { deviceContextMenu(for: device) }
                                    }
                                }
                                .padding(.horizontal, 20)
                            }
                        }
                        .animation(libraryTransitionAnimation, value: selectedCategory)
                        .animation(libraryTransitionAnimation, value: viewModel.selectedTag)
                        .animation(libraryTransitionAnimation, value: viewModel.devices.map(\.id))
                        #if os(macOS)
                        .focusable()
                        .focusEffectDisabled()
                        .onKeyPress(.leftArrow) {
                            moveKeyboardSelection(.left, in: devices)
                            return .handled
                        }
                        .onKeyPress(.rightArrow) {
                            moveKeyboardSelection(.right, in: devices)
                            return .handled
                        }
                        .onKeyPress(.upArrow) {
                            moveKeyboardSelection(.up, in: devices)
                            return .handled
                        }
                        .onKeyPress(.downArrow) {
                            moveKeyboardSelection(.down, in: devices)
                            return .handled
                        }
                        .onKeyPress(.return) {
                            guard let id = selectedDeviceID,
                                  let target = devices.first(where: { $0.id == id }) else {
                                return .ignored
                            }
                            openSession(for: target)
                            return .handled
                        }
                        .onKeyPress(.escape) {
                            guard selectedDeviceID != nil else { return .ignored }
                            selectedDeviceID = nil
                            return .handled
                        }
                        .onKeyPress(keys: [.delete, .deleteForward]) { _ in
                            guard let id = selectedDeviceID,
                                  let target = devices.first(where: { $0.id == id }) else {
                                return .ignored
                            }
                            pendingDeletion = target
                            return .handled
                        }
                        #endif
                    }
                }
                .padding(.vertical, 18)
                .background(
                    GeometryReader { proxy in
                        Color.clear.onChange(of: proxy.size.width, initial: true) { _, width in
                            if width > 0 { measuredGridWidth = width }
                        }
                    }
                )
            }
        }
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
        .searchable(text: $viewModel.searchText, prompt: AppLocalization.string("Search computers or IP"))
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
                // 1. Primary Action: Manual Add Machine
                Button {
                    showingAddSheet = true
                } label: {
                    Label(AppLocalization.string("Add Computer"), systemImage: "plus")
                }
                .help(AppLocalization.string("Add Computer Manually"))
                .accessibilityLabel(AppLocalization.string("Add Computer"))
                .accessibilityIdentifier("toolbar-add-computer")

                // 2. Quick Connect (keeps direct 1-click access & macOS UI Test compatibility)
                Button {
                    quickConnectDraftHost = ""
                    quickConnectDraftPort = ""
                    quickConnectDraftProtocol = nil
                    showingQuickConnectSheet = true
                } label: {
                    Image(systemName: "bolt.horizontal")
                }
                .help(AppLocalization.string("Quick Connect"))
                .accessibilityLabel(AppLocalization.string("Quick Connect"))

                // 3. Clean Grid / List Toggle
                Picker(AppLocalization.string("View"), selection: $layoutModeRaw) {
                    Image(systemName: "square.grid.2x2").tag("grid")
                    Image(systemName: "list.bullet").tag("list")
                }
                .pickerStyle(.segmented)
                .frame(width: 68)
                .help(AppLocalization.string(isListLayout ? "Switch to Grid View" : "Switch to List View"))

                // 4. Subtle '...' Overflow Menu (houses all low-frequency tools, filters, sorts, settings)
                Menu {
                    Button {
                        showingQuickSwitcher = true
                    } label: {
                        Label(AppLocalization.string("Quick Switcher…"), systemImage: "command")
                    }

                    Divider()

                    Picker(AppLocalization.string("Sort Order"), selection: $viewModel.sortOrder) {
                        ForEach(DeviceListViewModel.SortOrder.allCases) { order in
                            Text(AppLocalization.string(order.rawValue)).tag(order)
                        }
                    }
                    .pickerStyle(.menu)

                    Picker(AppLocalization.string("Smart Filter"), selection: $viewModel.smartFilter) {
                        ForEach(DeviceListViewModel.SmartFilter.allCases) { filter in
                            Text(AppLocalization.string(filter.rawValue)).tag(filter)
                        }
                    }
                    .pickerStyle(.menu)

                    Divider()
                    libraryUtilityActions
                    Divider()

                    Button {
                        initialSettingsTab = .appearance
                        showingSettingsSheet = true
                    } label: {
                        Label(AppLocalization.string("Appearance & Themes…"), systemImage: "sparkles")
                    }

                    Button {
                        initialSettingsTab = .general
                        showingSettingsSheet = true
                    } label: {
                        Label(AppLocalization.string("Settings…"), systemImage: "gearshape")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .help(AppLocalization.string("More Actions"))
                .accessibilityLabel(AppLocalization.string("More Actions"))
                #else
                Button {
                    quickConnectDraftHost = ""
                    quickConnectDraftPort = ""
                    quickConnectDraftProtocol = nil
                    showingQuickConnectSheet = true
                } label: {
                    Image(systemName: "bolt.horizontal.circle")
                }
                .accessibilityLabel(AppLocalization.string("Quick Connect"))

                Button {
                    showingAddSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel(AppLocalization.string("Add Computer"))
                #endif
            }

            #if canImport(UIKit)
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Button {
                        initialSettingsTab = .appearance
                        showingSettingsSheet = true
                    } label: {
                        Label(AppLocalization.string("Appearance & Themes…"), systemImage: "sparkles")
                    }
                    Button {
                        initialSettingsTab = .general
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

    #if !os(macOS)
    private var mobileCategoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(DeviceCategory.sidebarPrimaryCategories) { cat in
                    let sel = (viewModel.selectedTag == nil && selectedCategory == cat)
                    Button {
                        withAnimation(libraryTransitionAnimation) {
                            viewModel.selectedTag = nil
                            selectedCategory = cat
                        }
                    } label: {
                        Text(AppLocalization.string(cat.sidebarTitleKey))
                            .font(.system(size: 12.5, weight: sel ? .semibold : .medium))
                            .foregroundStyle(sel ? tokens.inkPrimaryColor : tokens.inkMutedColor)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(sel ? tokens.chipColor : tokens.panelColor, in: Capsule())
                            .overlay(Capsule().strokeBorder(sel ? tokens.chipBorderColor : tokens.panelBorderColor, lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                }
                ForEach(viewModel.allTags, id: \.self) { tag in
                    let sel = (viewModel.selectedTag?.caseInsensitiveCompare(tag) == .orderedSame)
                    Button {
                        withAnimation(libraryTransitionAnimation) {
                            selectedCategory = .all
                            viewModel.selectedTag = sel ? nil : tag
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "folder.fill").font(.system(size: 10.5))
                            Text(tag).font(.system(size: 12.5, weight: sel ? .semibold : .medium))
                        }
                        .foregroundStyle(sel ? tokens.inkPrimaryColor : tokens.inkMutedColor)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(sel ? tokens.chipColor : tokens.panelColor, in: Capsule())
                        .overlay(Capsule().strokeBorder(sel ? tokens.chipBorderColor : tokens.panelBorderColor, lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
        }
    }
    #endif

    private var libraryTransitionAnimation: Animation? {
        guard !reduceMotion, viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return .spring(response: 0.25, dampingFraction: 0.86)
    }

    @ViewBuilder
    private var libraryUtilityActions: some View {
        Button {
            Task { await viewModel.syncTailscale() }
        } label: {
            Label(AppLocalization.string(viewModel.isSyncingTailscale ? "Syncing…" : "Sync Tailscale Devices"), systemImage: "arrow.triangle.2.circlepath")
        }
        .disabled(viewModel.isSyncingTailscale)

        Button {
            Task { await viewModel.probeSavedDevicesReachability() }
        } label: {
            Label(AppLocalization.string("Check Reachability"), systemImage: "wave.3.right")
        }
        .disabled(viewModel.isProbingReachability || viewModel.devices.isEmpty)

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

        Button {
            showingLogs = true
        } label: {
            Label(AppLocalization.string("Diagnostic Logs"), systemImage: "list.bullet.rectangle")
        }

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
    }

    @ViewBuilder
    private func deviceContextMenu(for device: RemoteDevice) -> some View {
        Button {
            openSession(for: device)
        } label: {
            Label(AppLocalization.string("Connect"), systemImage: "play.fill")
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
            viewModel.toggleFavorite(for: device)
        } label: {
            Label(
                AppLocalization.string(device.isFavorite ? "Remove from Favorites" : "Add to Favorites"),
                systemImage: device.isFavorite ? "star.slash" : "star"
            )
        }

        Button {
            historyFilterDevice = device
            showingConnectionHistory = true
        } label: {
            Label(AppLocalization.string("Connection History"), systemImage: "clock.arrow.circlepath")
        }

        Button {
            let address = device.displayAddress
            #if canImport(UIKit)
            UIPasteboard.general.string = address
            #elseif canImport(AppKit)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(address, forType: .string)
            #endif
            viewModel.statusNotice = "Address copied"
        } label: {
            Label(AppLocalization.string("Copy Address"), systemImage: "doc.on.doc")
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

    private var displayedDevices: [RemoteDevice] {
        if viewModel.selectedTag != nil {
            return viewModel.filteredDevices
        }
        if selectedCategory == .recent {
            return viewModel.filteredDevices
                .filter { $0.lastConnected != nil }
                .sorted { ($0.lastConnected ?? .distantPast) > ($1.lastConnected ?? .distantPast) }
        }
        return viewModel.filteredDevices.filter(selectedCategory.matches)
    }

    private func sidebarCount(for category: DeviceCategory) -> Int {
        switch category {
        case .all: return viewModel.devices.count
        case .recent: return viewModel.devices.filter { $0.lastConnected != nil }.count
        case .nearby: return viewModel.filteredNearbyMacs.count
        default: return viewModel.devices.filter(category.matches).count
        }
    }

    private func isDeviceLive(_ device: RemoteDevice) -> Bool {
        sessionRegistry.sessions.contains { $0.viewModel.device.id == device.id }
    }

    private func moveKeyboardSelection(_ direction: LibraryKeyboardNavigator.Direction, in devices: [RemoteDevice]) {
        let cols = isListLayout
            ? 1
            : LibraryKeyboardNavigator.estimatedGridColumnCount(containerWidth: measuredGridWidth)
        selectedDeviceID = LibraryKeyboardNavigator.moveSelection(
            currentID: selectedDeviceID,
            devices: devices,
            direction: direction,
            columnsCount: cols
        )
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

    private func dismissAllLibrarySheets() {
        editingDevice = nil
        showingLogs = false
        showingAddSheet = false
        showingQuickConnectSheet = false
        showingSettingsSheet = false
        showingConnectionHistory = false
        showingBulkTagSheet = false
        showingQuickSwitcher = false
        pendingQuickConnectFromSwitcher = false
    }

    private func handleLibraryCommand(_ command: Notification.Name) {
        switch command {
        case .aetherNewComputer:
            dismissAllLibrarySheets()
            showingAddSheet = true
        case .aetherQuickSwitcher:
            dismissAllLibrarySheets()
            showingQuickSwitcher = true
        case .aetherQuickConnect:
            dismissAllLibrarySheets()
            quickConnectDraftHost = ""
            quickConnectDraftPort = ""
            quickConnectDraftProtocol = nil
            showingQuickConnectSheet = true
        case .aetherOpenSettings:
            dismissAllLibrarySheets()
            initialSettingsTab = .appearance
            showingSettingsSheet = true
        case .aetherSetGridView:
            layoutModeRaw = "grid"
        case .aetherSetListView:
            layoutModeRaw = "list"
        case .aetherCheckReachability:
            Task { await viewModel.probeSavedDevicesReachability() }
        case .aetherSyncTailscale:
            Task { await viewModel.syncTailscale() }
        default:
            break
        }
    }

    private func openPendingConnectionLink() {
        guard !appLockService.blocksAccess else { return }
        guard !showingAddSheet, !showingQuickConnectSheet, !showingSettingsSheet,
              !showingLogs, !showingConnectionHistory, !showingBulkTagSheet,
              !showingQuickSwitcher, editingDevice == nil, pendingQuickSession == nil,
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

    private var emptyStateView: some View {
        let isFiltered = viewModel.hasActiveFilters || selectedCategory == .recent
        return VStack(spacing: 16) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(tokens.inkMutedColor)
                .frame(width: 68, height: 68)
                .background(tokens.panelColor, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(tokens.panelBorderColor, lineWidth: 0.9)
                )

            Text(AppLocalization.string(isFiltered ? "No matching computers" : "No computers here yet"))
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tokens.inkPrimaryColor)

            Text(AppLocalization.string(isFiltered ? "Try a different name or address." : "Enter an IP or hostname to add a remote machine in seconds."))
                .font(.system(size: 13))
                .foregroundStyle(tokens.inkMutedColor)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)

            if viewModel.hasActiveFilters {
                Button {
                    withAnimation(libraryTransitionAnimation) {
                        viewModel.resetFilters()
                    }
                } label: {
                    Label(AppLocalization.string("Reset Filters"), systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens))
            } else {
                Button {
                    showingAddSheet = true
                } label: {
                    Label(AppLocalization.string("Add Computer"), systemImage: "plus")
                }
                .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: tokens))
                .accessibilityIdentifier("empty-add-computer")
            }
        }
        .frame(maxWidth: 400)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 72)
    }
}

// MARK: - High-Density Jump List Row

private struct DeviceListRowView: View {
    let device: RemoteDevice
    let tokens: AetherThemeTokens
    var latencyMs: Int? = nil
    var isActiveSession: Bool = false
    var isSelected: Bool = false
    var showTopDivider: Bool = false
    let onSelect: () -> Void
    let onConnect: () -> Void
    var onObserve: (() -> Void)? = nil
    let onWake: (() -> Void)?
    let onEdit: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 12) {
            AetherOSEmblemView(deviceType: device.deviceType, tokens: tokens, size: 18)
                .frame(width: 28, height: 28)

            HStack(spacing: 8) {
                Text(device.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tokens.inkPrimaryColor)
                    .lineLimit(1)

                if isActiveSession {
                    HStack(spacing: 4) {
                        Circle().fill(Color(red: 0.19, green: 0.82, blue: 0.35)).frame(width: 6, height: 6)
                        Text(AppLocalization.string("Live"))
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(Color(red: 0.19, green: 0.82, blue: 0.35))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color(red: 0.19, green: 0.82, blue: 0.35).opacity(0.15), in: Capsule())
                }
            }

            Spacer(minLength: 8)

            Text(device.displayAddress)
                .font(.system(size: 12, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(tokens.inkMutedColor)
                .lineLimit(1)

            if let latencyMs {
                Text("\(latencyMs) ms")
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(Color(red: 0.19, green: 0.82, blue: 0.35))
                    .frame(width: 56, alignment: .trailing)
            }

            Text(device.remoteProtocol == .rdp ? "RDP" : "VNC")
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .foregroundStyle(tokens.inkMutedColor)
                .frame(width: 36, alignment: .trailing)

            Button(action: onEdit) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(tokens.inkMutedColor)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(AppLocalization.string("Edit Computer..."))

            Button(action: onConnect) {
                Text(AppLocalization.string(isActiveSession ? "Focus" : "Connect"))
            }
            .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: tokens))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(isSelected ? tokens.chipColor : (isHovered ? tokens.tileHoverColor : Color.clear))
        .overlay(alignment: .top) {
            if showTopDivider {
                Rectangle().fill(tokens.panelBorderColor).frame(height: 0.75)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { onSelect() }
        .onHover { isHovered = $0 }
    }
}

// MARK: - Unified Settings & Living Spectrum Appearance Window

public enum SettingsTab: String, CaseIterable, Identifiable, Sendable {
    case appearance
    case general
    case syncAndNetwork
    case security

    public var id: String { rawValue }

    public var titleKey: String {
        switch self {
        case .appearance: return "Appearance & Themes"
        case .general: return "Session & Language"
        case .syncAndNetwork: return "iCloud & Tailscale"
        case .security: return "SSH Keys & Security"
        }
    }

    public var icon: String {
        switch self {
        case .appearance: return "sparkles"
        case .general: return "display"
        case .syncAndNetwork: return "icloud"
        case .security: return "key.fill"
        }
    }
}

public typealias SettingsSheet = TailscaleSettingsSheet

private struct ComputerSyncSettingsSection: View {
    @ObservedObject var service: ComputerSyncService

    var body: some View {
        Section(
            header: Text(AppLocalization.string("iCloud Sync")),
            footer: Text(AppLocalization.string(
                service.isAvailable
                    ? "Sync your saved computers across Mac, iPhone and iPad using iCloud. Passwords and credentials remain encrypted in local Keychain."
                    : "iCloud Sync is unavailable in this direct-download macOS build. Use Backup & Restore to transfer your computer list."
            )).formFooterStyle()
        ) {
            Toggle(AppLocalization.string("iCloud Sync"), isOn: Binding(
                get: { service.isEnabled },
                set: { enabled in
                    Task { await service.setEnabled(enabled) }
                }
            ))
            .disabled(!service.isAvailable)
            .accessibilityIdentifier("icloud-sync-toggle")

            if !service.isAvailable {
                Text(AppLocalization.string("iCloud Sync is unavailable in this build"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("icloud-sync-status")
            } else if service.isEnabled {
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

/// Settings window uniting the 11-theme Color Study Studio Deck with Session, Tailscale, iCloud, and Security settings.
public struct TailscaleSettingsSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var themeController: AetherThemeController
    @ObservedObject private var languageSettings = AppLanguageSettings.shared
    @ObservedObject private var appLockService = AppLockService.shared
    @ObservedObject private var sessionPrefs = AppSessionPreferences.shared
    @AppStorage(SessionViewModel.autoClipboardSyncKey) private var autoClipboardSync = true
    @AppStorage(SessionViewModel.autoRemoteFileSyncKey) private var autoRemoteFileSync = false
    @ObservedObject public var viewModel: DeviceListViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab: SettingsTab

    public init(
        viewModel: DeviceListViewModel,
        initialTab: SettingsTab = .appearance,
        themeController: AetherThemeController? = nil
    ) {
        self.viewModel = viewModel
        self.themeController = themeController ?? .shared
        _selectedTab = State(initialValue: initialTab)
    }

    private var tokens: AetherThemeTokens {
        themeController.snapshot.tokens(for: colorScheme)
    }

    public var body: some View {
        #if os(macOS)
        HStack(spacing: 0) {
            // Left Settings Sidebar
            VStack(alignment: .leading, spacing: 6) {
                ForEach(SettingsTab.allCases) { tab in
                    let isSelected = (selectedTab == tab)
                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                            selectedTab = tab
                        }
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(isSelected ? tokens.ctaColor : tokens.inkMutedColor)
                                .frame(width: 18)
                            Text(AppLocalization.string(tab.titleKey))
                                .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? tokens.inkPrimaryColor : tokens.inkMutedColor)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            isSelected ? tokens.chipColor : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(isSelected ? tokens.chipBorderColor : Color.clear, lineWidth: 0.8)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings-tab-\(tab.rawValue)")
                }

                Spacer()

                Button {
                    dismiss()
                } label: {
                    Text(AppLocalization.string("Done"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: tokens))
            }
            .padding(14)
            .frame(width: 210)
            .background(tokens.sidebarColor)
            .overlay(alignment: .trailing) {
                Rectangle().fill(tokens.panelBorderColor).frame(width: 0.8)
            }

            // Right Settings Detail Stage
            ZStack {
                tokens.stageColor
                AetherLivingOpticsView(
                    tokens: tokens,
                    isHeroCard: false,
                    motionEnabled: themeController.livingMotionEnabled
                )

                Group {
                    switch selectedTab {
                    case .appearance:
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                HStack {
                                    Text(AppLocalization.string("Appearance & Themes"))
                                        .font(.system(size: 18, weight: .bold))
                                        .foregroundStyle(tokens.inkPrimaryColor)
                                    Spacer()
                                    Button {
                                        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                                            themeController.resetToDefault()
                                        }
                                    } label: {
                                        Text(AppLocalization.string("Restore Pure Default"))
                                    }
                                    .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens))
                                }

                                AetherAppearanceDeckView(controller: themeController)
                                    .padding(16)
                                    .background(tokens.panelColor.opacity(0.90), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                                            .strokeBorder(tokens.panelBorderColor, lineWidth: 0.9)
                                    )
                            }
                            .padding(20)
                        }
                    case .general:
                        Form {
                            languageAndSessionSections
                        }
                        .formStyle(.grouped)
                        .scrollContentBackground(.hidden)
                    case .syncAndNetwork:
                        Form {
                            ComputerSyncSettingsSection(service: viewModel.syncService)
                            tailscaleSection
                        }
                        .formStyle(.grouped)
                        .scrollContentBackground(.hidden)
                    case .security:
                        NavigationStack {
                            Form {
                                securityAndClipboardSections
                            }
                            .formStyle(.grouped)
                            .scrollContentBackground(.hidden)
                        }
                    }
                }
            }
        }
        .frame(width: 780, height: 645)
        #else
        NavigationStack {
            Form {
                Section(header: Text(AppLocalization.string("Appearance & Themes"))) {
                    AetherAppearanceDeckView(controller: themeController)
                }
                languageAndSessionSections
                ComputerSyncSettingsSection(service: viewModel.syncService)
                securityAndClipboardSections
                tailscaleSection
            }
            .formStyle(.grouped)
            .navigationTitle(AppLocalization.string("Settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppLocalization.string("Done")) { dismiss() }
                }
            }
        }
        #endif
    }

    @ViewBuilder
    private var languageAndSessionSections: some View {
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
            #if os(macOS)
            Toggle(AppLocalization.string("Show Performance HUD"), isOn: $sessionPrefs.showPerformanceHUD)
                .accessibilityIdentifier("prefs-show-hud")
            Toggle(
                AppLocalization.string("Show Session Toolbar"),
                isOn: Binding(
                    get: { sessionPrefs.showSessionToolbar },
                    set: { visible in
                        sessionPrefs.showSessionToolbar = visible
                        SessionWindowManager.shared.setAllToolbarsVisible(visible)
                    }
                )
            )
            .accessibilityIdentifier("prefs-show-session-toolbar")
            Toggle(AppLocalization.string("Confirm Before Closing Active Session"), isOn: $sessionPrefs.confirmBeforeClosingActiveSession)
                .accessibilityIdentifier("prefs-confirm-close")
            Toggle(AppLocalization.string("Prefer Tabbed Session Windows"), isOn: $sessionPrefs.preferTabbedSessionWindows)
                .accessibilityIdentifier("prefs-tabbed-windows")
            #endif
            Toggle(AppLocalization.string("Check Reachability on Launch"), isOn: $sessionPrefs.autoProbeReachabilityOnLaunch)
                .accessibilityIdentifier("prefs-auto-probe")
        }
    }

    @ViewBuilder
    private var tailscaleSection: some View {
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

            HStack(spacing: 12) {
                Button {
                    Task { await viewModel.syncTailscale() }
                } label: {
                    HStack(spacing: 6) {
                        if viewModel.isSyncingTailscale {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(AppLocalization.string(viewModel.isSyncingTailscale ? "Syncing…" : "Sync Tailscale Devices"))
                    }
                }
                .disabled(viewModel.isSyncingTailscale)
                .accessibilityIdentifier("tailscale-sync-now")

                Spacer()

                if !viewModel.tailscaleApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !viewModel.tailnetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button(AppLocalization.string("Clear Credentials"), role: .destructive) {
                        viewModel.clearTailscaleCredentials()
                    }
                    .font(.caption)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("tailscale-clear-credentials")
                }
            }

            if let notice = viewModel.statusNotice, !notice.isEmpty {
                Text(AppLocalization.message(notice))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("tailscale-sync-notice")
            } else if let error = viewModel.errorMessage, !error.isEmpty {
                Text(AppLocalization.message(error))
                    .font(.caption)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("tailscale-sync-error")
            }
        }
    }

    @ViewBuilder
    private var securityAndClipboardSections: some View {
        Section(
            header: Text(AppLocalization.string("Security & Privacy")),
            footer: Text(AppLocalization.string("Require biometric authentication or passcode to unlock AetherScreens and protect saved computer credentials.")).formFooterStyle()
        ) {
            Toggle(AppLocalization.string("App Lock"), isOn: $appLockService.isLockEnabled)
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
            footer: Text(AppLocalization.string("Text clipboard sync runs automatically; remote file copies stay on the remote computer by default unless pulled manually or automatic file download is enabled.")).formFooterStyle()
        ) {
            Toggle(
                AppLocalization.string("Auto Text Clipboard Sync"),
                isOn: Binding(
                    get: { autoClipboardSync },
                    set: { newValue in
                        autoClipboardSync = newValue
                        for entry in SessionRegistry.shared.sessions {
                            entry.viewModel.isAutoClipboardSyncEnabled = newValue
                        }
                    }
                )
            )
            .accessibilityIdentifier("auto-clipboard-sync-toggle")

            Toggle(
                AppLocalization.string("Auto-Download Copied Remote Files"),
                isOn: Binding(
                    get: { autoRemoteFileSync },
                    set: { newValue in
                        autoRemoteFileSync = newValue
                        for entry in SessionRegistry.shared.sessions {
                            entry.viewModel.isAutoRemoteFileSyncEnabled = newValue
                        }
                    }
                )
            )
            .accessibilityIdentifier("auto-remote-file-sync-toggle")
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
    }
}

/// User-triggered vault reads keep private data out of SwiftUI body evaluation.
private struct SSHKeyLibraryView: View {
    @ObservedObject var viewModel: DeviceListViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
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
            let refreshed = try viewModel.managedSSHKeys()
            publishChange { keys = refreshed; errorMessage = nil }
            loaded = true
        } catch {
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

#if os(macOS)
private struct SidebarOpenSessionRow: View {
    let entry: SessionRegistry.Entry
    @ObservedObject var session: SessionViewModel
    let tokens: AetherThemeTokens

    var body: some View {
        Button {
            SessionWindowManager.shared.focus(entry.id)
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(session.sessionState == .connected ? Color(red: 0.19, green: 0.82, blue: 0.35) : Color.orange)
                    .frame(width: 7, height: 7)
                Text(entry.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(tokens.inkPrimaryColor)
                    .lineLimit(1)
                Spacer()
                if session.isObserveOnly {
                    Image(systemName: "eye")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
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
#endif
