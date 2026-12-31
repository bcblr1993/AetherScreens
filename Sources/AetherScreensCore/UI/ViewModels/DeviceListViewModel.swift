import Foundation
import SwiftUI
import Combine

/// ViewModel managing the device library, Bonjour nearby discovery, Tailnet discovery, and active sessions.
@MainActor
public final class DeviceListViewModel: ObservableObject {
    public enum SortOrder: String, CaseIterable, Identifiable, Sendable {
        case custom = "Default Order"
        case name = "Sort by Name"
        case lastConnected = "Sort by Recently Connected"
        case favoritesFirst = "Sort by Favorites First"
        case protocolType = "Sort by Protocol"

        public var id: String { rawValue }
    }

    public enum SmartFilter: String, CaseIterable, Identifiable, Sendable {
        case all = "All Computers"
        case onlineOnly = "Online Only"
        case sshTunneled = "SSH Tunneled"
        case tailscale = "Tailscale Nodes"
        case recentlyConnected = "Connected in Last 7 Days"

        public var id: String { rawValue }
    }

    public static let sortOrderKey = "com.aethernative.aetherscreens.library.sortOrder"
    public static let tailscaleApiKeyAccount = "com.aethernative.aetherscreens.tailscale.apiKey"
    public static let tailnetNameKey = "com.aethernative.aetherscreens.tailscale.tailnetName"

    @Published public var devices: [RemoteDevice] = [] {
        didSet {
            rebuildTagCache()
            cachedFilteredDevices = nil
        }
    }
    @Published public var discoveredNearbyMacs: [DiscoveredMac] = []
    @Published public var isSearchingBonjour: Bool = false
    @Published public var searchText: String = "" {
        didSet { cachedFilteredDevices = nil }
    }
    @Published public var selectedTag: String? = nil {
        didSet { cachedFilteredDevices = nil }
    }
    @Published public var smartFilter: SmartFilter = .all {
        didSet { cachedFilteredDevices = nil }
    }
    @Published public var sortOrder: SortOrder = .custom {
        didSet {
            userDefaults.set(sortOrder.rawValue, forKey: Self.sortOrderKey)
            cachedFilteredDevices = nil
        }
    }
    @Published public var isSyncingTailscale: Bool = false
    @Published public var tailscaleApiKey: String = "" {
        didSet {
            guard !isInitializing, oldValue != tailscaleApiKey else { return }
            persistTailscaleApiKey(tailscaleApiKey)
        }
    }
    @Published public var tailnetName: String = "" {
        didSet {
            guard !isInitializing, oldValue != tailnetName else { return }
            persistTailnetName(tailnetName)
        }
    }
    @Published public var activeSessionDevice: RemoteDevice?
    @Published public var errorMessage: String?
    @Published public var statusNotice: String?
    @Published public var syncService: ComputerSyncService
    @Published public private(set) var lastProbeLatencyMs: [UUID: Int] = [:]
    @Published public private(set) var isProbingReachability: Bool = false

    private let store: DeviceStore
    private let userDefaults: UserDefaults
    private let sshCredentials: SSHCredentialStore
    private let sshTrust: SSHHostTrustStore
    private let bonjourService: BonjourDiscoveryService
    private let tailscaleSession: URLSession?
    private var isInitializing = true
    private var cancellables = Set<AnyCancellable>()
    private var cachedAllTags: [String] = []
    private var cachedTagCounts: [String: Int] = [:]
    private var cachedFilteredDevices: [RemoteDevice]?

    public init(store: DeviceStore = .shared, bonjourService: BonjourDiscoveryService = .shared,
                sshTrust: SSHHostTrustStore = .shared, syncService: ComputerSyncService? = nil,
                userDefaults: UserDefaults = .standard, enableBonjourDiscovery: Bool = false,
                tailscaleSession: URLSession? = nil) {
        self.store = store
        self.userDefaults = userDefaults
        self.sshCredentials = store.sshCredentials
        self.sshTrust = sshTrust
        self.bonjourService = bonjourService
        self.tailscaleSession = tailscaleSession
        self.syncService = syncService ?? ComputerSyncService(store: store, userDefaults: userDefaults)
        self.devices = store.devices
        self.rebuildTagCache()
        if let raw = userDefaults.string(forKey: Self.sortOrderKey),
           let savedOrder = SortOrder(rawValue: raw) {
            self.sortOrder = savedOrder
        }
        self.tailscaleApiKey = store.keychain.loadPassword(forKey: Self.tailscaleApiKeyAccount) ?? ""
        self.tailnetName = userDefaults.string(forKey: Self.tailnetNameKey) ?? ""
        self.isInitializing = false

        setupBonjourBindings(autoStart: enableBonjourDiscovery)
        setupSyncBindings()
    }

    private func persistTailscaleApiKey(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            store.keychain.deletePassword(forKey: Self.tailscaleApiKeyAccount)
        } else {
            store.keychain.savePassword(trimmed, forKey: Self.tailscaleApiKeyAccount)
        }
    }

    private func persistTailnetName(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            userDefaults.removeObject(forKey: Self.tailnetNameKey)
        } else {
            userDefaults.set(trimmed, forKey: Self.tailnetNameKey)
        }
    }

    public func clearTailscaleCredentials() {
        tailscaleApiKey = ""
        tailnetName = ""
    }

    private func setupSyncBindings() {
        syncService.$status
            .sink { [weak self] status in
                if case .synced = status {
                    self?.reload()
                }
            }
            .store(in: &cancellables)
    }

    private func setupBonjourBindings(autoStart: Bool) {
        bonjourService.$discoveredMacs
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] discovered in
                guard let self else { return }
                if self.discoveredNearbyMacs != discovered { self.discoveredNearbyMacs = discovered }
                if self.store.repairLegacyBonjourHosts(using: discovered) { self.reload() }
            }
            .store(in: &cancellables)

        bonjourService.$isSearching
            .receive(on: DispatchQueue.main)
            .sink { [weak self] searching in
                guard let self, self.isSearchingBonjour != searching else { return }
                self.isSearchingBonjour = searching
            }
            .store(in: &cancellables)

        if autoStart {
            bonjourService.startDiscovery()
        }
    }

    public var normalizedSearchQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var hasActiveFilters: Bool {
        !normalizedSearchQuery.isEmpty || selectedTag != nil || smartFilter != .all
    }

    public func resetFilters() {
        searchText = ""
        selectedTag = nil
        smartFilter = .all
    }

    public var filteredNearbyMacs: [DiscoveredMac] {
        let query = normalizedSearchQuery
        guard !query.isEmpty else { return discoveredNearbyMacs }
        return discoveredNearbyMacs.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.host.localizedCaseInsensitiveContains(query)
        }
    }

    private func rebuildTagCache() {
        var unique = Set<String>()
        var counts: [String: Int] = [:]
        for dev in devices {
            var seenOnDevice = Set<String>()
            for tag in dev.tags {
                let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    unique.insert(trimmed)
                    if seenOnDevice.insert(trimmed).inserted {
                        counts[trimmed, default: 0] += 1
                    }
                }
            }
        }
        cachedAllTags = unique.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        cachedTagCounts = counts
    }

    public var allTags: [String] {
        cachedAllTags
    }

    public var tagCounts: [String: Int] {
        cachedTagCounts
    }

    public var filteredDevices: [RemoteDevice] {
        if smartFilter != .recentlyConnected, let cached = cachedFilteredDevices {
            return cached
        }
        let query = normalizedSearchQuery
        let activeTag = selectedTag?.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date()
        let matching = devices.filter { dev in
            switch smartFilter {
            case .all:
                break
            case .onlineOnly:
                if !dev.isOnline { return false }
            case .sshTunneled:
                if dev.ssh == nil { return false }
            case .tailscale:
                if !dev.isTailscaleNode { return false }
            case .recentlyConnected:
                guard let last = dev.lastConnected, now.timeIntervalSince(last) <= 7 * 86_400 else { return false }
            }
            if let activeTag, !activeTag.isEmpty {
                let matchesTag = dev.tags.contains { $0.caseInsensitiveCompare(activeTag) == .orderedSame }
                if !matchesTag { return false }
            }
            if query.isEmpty { return true }
            return dev.name.localizedCaseInsensitiveContains(query)
                || dev.host.localizedCaseInsensitiveContains(query)
                || (dev.username?.localizedCaseInsensitiveContains(query) ?? false)
                || (dev.notes?.localizedCaseInsensitiveContains(query) ?? false)
                || dev.tags.contains(where: { $0.localizedCaseInsensitiveContains(query) })
        }
        let sorted = sortDevices(matching)
        if smartFilter != .recentlyConnected {
            cachedFilteredDevices = sorted
        }
        return sorted
    }

    private func sortDevices(_ list: [RemoteDevice]) -> [RemoteDevice] {
        switch sortOrder {
        case .custom:
            return list
        case .name:
            return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .lastConnected:
            return list.sorted { lhs, rhs in
                switch (lhs.lastConnected, rhs.lastConnected) {
                case let (l?, r?):
                    if l != r { return l > r }
                    return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                }
            }
        case .favoritesFirst:
            return list.sorted { lhs, rhs in
                if lhs.isFavorite != rhs.isFavorite { return lhs.isFavorite && !rhs.isFavorite }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        case .protocolType:
            return list.sorted { lhs, rhs in
                if lhs.remoteProtocol != rhs.remoteProtocol {
                    return lhs.remoteProtocol.rawValue < rhs.remoteProtocol.rawValue
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        }
    }

    public func exportLibraryArchive() throws -> Data {
        try store.exportArchive()
    }

    @discardableResult
    public func importLibraryArchive(_ data: Data) throws -> Int {
        let count = try store.importArchive(data)
        reload()
        Task { [weak self] in await self?.syncService.notifyLibraryChanged() }
        statusNotice = AppLocalization.format("Imported %d computer(s)", count)
        return count
    }

    @discardableResult
    public func importFromSSHConfig(contents: String) -> Int {
        let entries = SSHConfigParser.parse(contents)
        var newDevices: [RemoteDevice] = []
        var existingManagedKeys = (try? managedSSHKeys()) ?? []
        for entry in entries {
            let existing = (devices + newDevices).contains {
                $0.name.caseInsensitiveCompare(entry.alias) == .orderedSame
                    || $0.host.caseInsensitiveCompare(entry.hostName) == .orderedSame
            }
            guard !existing else { continue }
            var auth: SSHConnectionSettings.Authentication = .password
            if let rawIdentityPath = entry.identityFile?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawIdentityPath.isEmpty {
                let expandedPath = (rawIdentityPath as NSString).expandingTildeInPath
                let resolvedURL: URL
                if expandedPath.hasPrefix("/") {
                    resolvedURL = URL(fileURLWithPath: expandedPath)
                } else {
                    resolvedURL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                        .appendingPathComponent(".ssh", isDirectory: true)
                        .appendingPathComponent(expandedPath)
                }
                if FileManager.default.isReadableFile(atPath: resolvedURL.path),
                   let handle = try? FileHandle(forReadingFrom: resolvedURL) {
                    let data = (try? handle.read(upToCount: SSHPrivateKey.maximumSize + 1)) ?? Data()
                    try? handle.close()
                    if let decoded = try? SSHPrivateKey.decode(data),
                       let fingerprint = try? SSHPrivateKey.fingerprint(decoded) {
                        if let matched = existingManagedKeys.first(where: { $0.fingerprint == fingerprint }) {
                            auth = .privateKey(matched.id)
                        } else if let importedKey = try? importManagedSSHKey(data) {
                            existingManagedKeys.append(importedKey)
                            auth = .privateKey(importedKey.id)
                        }
                    }
                }
            }
            guard let sshSettings = entry.toSSHConnectionSettings(authentication: auth) else { continue }
            let dev = RemoteDevice(
                name: entry.alias,
                host: entry.hostName,
                port: RFBConstants.defaultPort,
                deviceType: .mac,
                remoteProtocol: .rfb,
                authMethod: .vncPassword,
                username: entry.user,
                ssh: sshSettings,
                tags: ["SSH"]
            )
            newDevices.append(dev)
        }
        if !newDevices.isEmpty {
            store.batchUpdateDevices(newDevices)
            reload()
            Task { [weak self] in await self?.syncService.notifyLibraryChanged() }
            statusNotice = AppLocalization.format("Imported %d computer(s)", newDevices.count)
        } else {
            statusNotice = AppLocalization.string("No new SSH hosts found in ~/.ssh/config")
        }
        return newDevices.count
    }

    /// Reload devices from store
    public func reload() {
        store.loadDevices()
        if devices != store.devices { devices = store.devices }
    }

    /// Publish one coherent list update after the configuration snapshot is persisted.
    /// Connection state and the active session are independent of remote library edits.
    @discardableResult
    public func applySyncJournal(_ journal: ComputerSyncJournal) throws -> Bool {
        guard try store.applySyncJournal(journal) else { return false }
        devices = store.devices
        return true
    }

    @discardableResult
    public func mergeSyncSnapshot(_ data: Data) throws -> ComputerSyncJournal.MergeResult {
        let result = try store.mergeSyncSnapshot(data)
        if devices != store.devices { devices = store.devices }
        return result
    }

    /// Add a new device manually, updating in-place if an identical endpoint + account already exists.
    public func addDevice(
        name: String,
        host: String,
        port: UInt16,
        type: RemoteDevice.DeviceType,
        password: String?,
        macAddress: String? = nil,
        username: String? = nil
    ) {
        let candidate = RemoteDevice(
            name: name,
            host: host,
            port: port,
            deviceType: type,
            authMethod: username == nil ? (password == nil ? .none : .vncPassword) : .macAccount,
            username: username,
            isOnline: true,
            macAddress: macAddress
        )
        let key = deduplicationKey(for: candidate)
        let deviceToSave: RemoteDevice
        if let existing = devices.first(where: { deduplicationKey(for: $0) == key }) {
            var updated = existing
            if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                updated.name = name
            }
            if let macAddress, !macAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                updated.macAddress = macAddress
            }
            deviceToSave = updated
        } else {
            deviceToSave = candidate
        }
        if !store.addDevice(deviceToSave, password: password) {
            errorMessage = "Computer saved, but its password could not be saved to Keychain. Re-enter it after restarting the app."
        }
        reload()
        Task { [weak self] in await self?.syncService.notifyLibraryChanged() }
    }

    nonisolated public static func normalizedHostKey(_ host: String) -> String {
        var trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while trimmed.hasSuffix(".") {
            trimmed.removeLast()
        }
        return trimmed
    }

    private func matchingSavedDevice(for mac: DiscoveredMac) -> RemoteDevice? {
        let targetHost = Self.normalizedHostKey(mac.host)
        return devices.first {
            $0.remoteProtocol == .rfb
                && $0.port == mac.port
                && Self.normalizedHostKey($0.host) == targetHost
        }
    }

    public func isDiscoveredMacSaved(_ mac: DiscoveredMac) -> Bool {
        matchingSavedDevice(for: mac) != nil
    }

    @discardableResult
    public func saveDiscoveredMac(_ mac: DiscoveredMac, password: String? = nil) -> RemoteDevice {
        if let existing = matchingSavedDevice(for: mac) {
            if let password {
                if !store.updateDevice(existing, password: password) {
                    errorMessage = "Computer saved, but its password could not be saved to Keychain. Re-enter it after restarting the app."
                }
                reload()
            }
            return existing
        }
        let dev = mac.toRemoteDevice()
        if !store.addDevice(dev, password: password) {
            errorMessage = "Computer saved, but its password could not be saved to Keychain. Re-enter it after restarting the app."
        }
        reload()
        Task { [weak self] in await self?.syncService.notifyLibraryChanged() }
        statusNotice = AppLocalization.format("Added '%@'", dev.name)
        return dev
    }

    /// Connect directly to a discovered Bonjour Mac, reusing an existing saved entry if present.
    public func addDiscoveredMac(_ mac: DiscoveredMac, password: String? = nil) {
        let dev = saveDiscoveredMac(mac, password: password)
        connect(to: dev)
    }

    private func deduplicationKey(for device: RemoteDevice) -> String {
        let host = Self.normalizedHostKey(device.host)
        let user = device.username?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return "\(host)|\(device.port)|\(device.remoteProtocol.rawValue)|\(user)"
    }

    public var duplicateDeviceCount: Int {
        var seen = Set<String>()
        var duplicates = 0
        for device in devices {
            if !seen.insert(deduplicationKey(for: device)).inserted {
                duplicates += 1
            }
        }
        return duplicates
    }

    /// Non-destructively merges and removes redundant saved computers sharing the same host, port,
    /// protocol, and username — preserving favorites, unioned tags, notes, SSH/WOL config, newest
    /// connection timestamp, thumbnails, and any saved Keychain password before deleting duplicates.
    @discardableResult
    public func removeDuplicateDevices() -> Int {
        var grouped: [String: [RemoteDevice]] = [:]
        for device in devices {
            grouped[deduplicationKey(for: device), default: []].append(device)
        }
        var removed = 0
        for (_, group) in grouped where group.count > 1 {
            let ranked = group.sorted { lhs, rhs in
                let lhsScore = retentionScore(for: lhs)
                let rhsScore = retentionScore(for: rhs)
                if lhsScore != rhsScore { return lhsScore > rhsScore }
                return (lhs.lastConnected ?? .distantPast) > (rhs.lastConnected ?? .distantPast)
            }
            var survivor = ranked[0]
            let siblings = Array(ranked.dropFirst())

            survivor.isFavorite = ranked.contains(where: \.isFavorite)
            survivor.isTailscaleNode = ranked.contains(where: \.isTailscaleNode)
            survivor.isOnline = ranked.contains(where: \.isOnline)
            if let latest = ranked.compactMap(\.lastConnected).max() {
                survivor.lastConnected = latest
            }

            var mergedTags: [String] = []
            for entry in ranked {
                for rawTag in entry.tags {
                    let trimmed = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    if !mergedTags.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                        mergedTags.append(trimmed)
                    }
                }
            }
            survivor.tags = mergedTags

            if survivor.macAddress?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                survivor.macAddress = siblings.compactMap(\.macAddress).first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            }
            if survivor.notes?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                survivor.notes = siblings.compactMap(\.notes).first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            }
            if survivor.ssh == nil {
                survivor.ssh = siblings.compactMap(\.ssh).first
            }
            if survivor.desktopWidth == nil {
                survivor.desktopWidth = siblings.compactMap(\.desktopWidth).first
            }
            if survivor.desktopHeight == nil {
                survivor.desktopHeight = siblings.compactMap(\.desktopHeight).first
            }
            if survivor.remoteAudioEnabled == nil {
                survivor.remoteAudioEnabled = siblings.compactMap(\.remoteAudioEnabled).first
            }
            if survivor.autoFitResolution == nil {
                survivor.autoFitResolution = siblings.compactMap(\.autoFitResolution).first
            }
            if survivor.wakeBeforeConnect == nil {
                survivor.wakeBeforeConnect = siblings.compactMap(\.wakeBeforeConnect).first
            }
            if survivor.sharedDirectoryPath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                survivor.sharedDirectoryPath = siblings.compactMap(\.sharedDirectoryPath).first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            }
            if survivor.sharedDirectoryReadOnly == nil {
                survivor.sharedDirectoryReadOnly = siblings.compactMap(\.sharedDirectoryReadOnly).first
            }
            if survivor.curtainOnConnect == nil {
                survivor.curtainOnConnect = siblings.compactMap(\.curtainOnConnect).first
            }
            if survivor.curtainMessage?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                survivor.curtainMessage = siblings.compactMap(\.curtainMessage).first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            }
            if survivor.defaultObserveOnly == nil {
                survivor.defaultObserveOnly = siblings.compactMap(\.defaultObserveOnly).first
            }
            if survivor.defaultScalingMode == nil {
                survivor.defaultScalingMode = siblings.compactMap(\.defaultScalingMode).first
            }

            var migratedPassword: String? = nil
            if store.getPassword(for: survivor) == nil {
                for sibling in siblings {
                    if let pwd = store.getPassword(for: sibling), !pwd.isEmpty {
                        migratedPassword = pwd
                        break
                    }
                }
            }

            if ThumbnailStore.shared.getThumbnail(for: survivor.id) == nil {
                for sibling in siblings {
                    if let thumb = ThumbnailStore.shared.getThumbnail(for: sibling.id) {
                        ThumbnailStore.shared.saveThumbnail(thumb, for: survivor.id)
                        break
                    }
                }
            }

            if survivor != ranked[0] || migratedPassword != nil {
                _ = store.updateDevice(survivor, password: migratedPassword)
            }

            for duplicate in siblings {
                if store.deleteDevice(duplicate) {
                    removed += 1
                }
            }
        }
        if removed > 0 {
            reload()
            Task { [weak self] in await self?.syncService.notifyLibraryChanged() }
            statusNotice = AppLocalization.format("Removed %d duplicate computer(s)", removed)
        }
        return removed
    }

    private func retentionScore(for device: RemoteDevice) -> Int {
        var score = 0
        if device.isFavorite { score += 100 }
        if store.getPassword(for: device) != nil { score += 50 }
        if ThumbnailStore.shared.cachedThumbnail(for: device.id) != nil { score += 20 }
        if !device.tags.isEmpty { score += 10 }
        if let notes = device.notes, !notes.isEmpty { score += 10 }
        if device.ssh != nil { score += 10 }
        if device.lastConnected != nil { score += 5 }
        return score
    }

    /// Delete a device
    public func deleteDevice(_ device: RemoteDevice) {
        guard store.deleteDevice(device) else {
            errorMessage = "Could not remove the SSH password from Keychain. The computer was kept."
            return
        }
        reload()
        Task { [weak self] in await self?.syncService.notifyLibraryChanged() }
    }

    /// Duplicate an existing device configuration
    @discardableResult
    public func duplicateDevice(_ device: RemoteDevice) -> RemoteDevice {
        let copy = store.duplicateDevice(device)
        reload()
        Task { [weak self] in await self?.syncService.notifyLibraryChanged() }
        statusNotice = AppLocalization.format("Duplicated '%@'", device.name)
        return copy
    }

    /// Probe saved computers via TCP handshake and update their online status and latency
    public func probeSavedDevicesReachability(using prober: HostPortReachabilityProber = HostPortReachabilityProber()) async {
        guard !isProbingReachability else { return }
        isProbingReachability = true
        defer { isProbingReachability = false }

        let snapshot = devices
        guard !snapshot.isEmpty else { return }
        let results = await prober.probeAll(snapshot)
        var changedDevices: [RemoteDevice] = []
        for var dev in snapshot {
            guard let res = results[dev.id] else { continue }
            if let ms = res.latencyMs {
                lastProbeLatencyMs[dev.id] = ms
            } else {
                lastProbeLatencyMs.removeValue(forKey: dev.id)
            }
            if dev.isOnline != res.isReachable {
                dev.isOnline = res.isReachable
                changedDevices.append(dev)
            }
        }
        if !changedDevices.isEmpty {
            store.batchUpdateDevices(changedDevices)
            reload()
        }
    }

    /// Toggle favorite status of a device and persist
    public func toggleFavorite(for device: RemoteDevice) {
        var updated = device
        updated.isFavorite.toggle()
        _ = store.updateDevice(updated)
        reload()
        Task { [weak self] in await self?.syncService.notifyLibraryChanged() }
    }

    /// Update tags for a device and persist
    public func updateTags(for device: RemoteDevice, tags: [String]) {
        var updated = device
        updated.tags = tags
        _ = store.updateDevice(updated)
        reload()
        Task { [weak self] in await self?.syncService.notifyLibraryChanged() }
    }

    /// Read only public identity for the editor. Saved key bytes never become
    /// editable form state or an implicitly imported replacement.
    public func sshKeyFingerprint(for settings: SSHConnectionSettings?) throws -> String? {
        guard case .privateKey(let reference) = settings?.authentication else { return nil }
        guard let data = try sshCredentials.load(kind: .privateKey, reference: reference) else {
            throw SSHPrivateKey.Failure.missing
        }
        return try SSHPrivateKey.fingerprint(SSHPrivateKey.decode(data))
    }

    @Published private var libraryKeyChoices: [SavedSSHKey] = []

    public struct SavedSSHKey: Identifiable {
        public let id: UUID
        public let name: String
    }

    /// Shared references appear once; listing computers never reads private data.
    public var savedSSHKeys: [SavedSSHKey] {
        var seen = Set<UUID>()
        let computerKeys: [SavedSSHKey] = devices.compactMap { device in
            guard let settings = device.ssh, case .privateKey(let reference) = settings.authentication,
                  seen.insert(reference).inserted else { return nil }
            return SavedSSHKey(id: reference, name: store.sshKeyName(for: reference) ?? device.name)
        }
        return computerKeys + libraryKeyChoices.filter { seen.insert($0.id).inserted }
    }

    public func selectSavedSSHKey(_ key: SavedSSHKey, draft: inout SSHConnectionDraft) throws {
        guard let data = try sshCredentials.load(kind: .privateKey, reference: key.id) else {
            throw SSHPrivateKey.Failure.missing
        }
        let fingerprint = try SSHPrivateKey.fingerprint(SSHPrivateKey.decode(data))
        draft.useSavedPrivateKey(reference: key.id, fingerprint: fingerprint)
    }

    public struct ManagedSSHKey: Identifiable {
        public let id: UUID
        public let name: String?
        public let fingerprint: String?
        public let problem: String?
        public let computers: [String]
    }
    public enum KeyManagementFailure: Error, LocalizedError {
        case inUse, changed
        public var errorDescription: String? {
            switch self {
            case .inUse: return AppLocalization.string("This private key is used by a saved computer or an open session.")
            case .changed: return AppLocalization.string("This private key changed. Reload the key library and try again.")
            }
        }
    }

    public func managedSSHKeys() throws -> [ManagedSSHKey] {
        let keys = try sshCredentials.references(kind: .privateKey).map { reference in
            let data = try sshCredentials.load(kind: .privateKey, reference: reference)
            var fingerprint: String?
            var problem: String?
            do {
                guard let data else { throw SSHPrivateKey.Failure.missing }
                fingerprint = try SSHPrivateKey.fingerprint(SSHPrivateKey.decode(data))
            } catch {
                problem = (error as? SSHPrivateKey.Failure)?.errorDescription
                    ?? AppLocalization.string("Could not read the SSH key file.")
            }
            return ManagedSSHKey(id: reference, name: store.sshKeyName(for: reference), fingerprint: fingerprint, problem: problem,
                computers: store.devices.filter { $0.ssh?.authentication == .privateKey(reference) }.map(\.name).sorted())
        }
        libraryKeyChoices = keys.compactMap { key in
            guard let fingerprint = key.fingerprint else { return nil }
            return SavedSSHKey(id: key.id, name: key.name ?? fingerprint)
        }
        return keys
    }

    @discardableResult
    public func importManagedSSHKey(_ data: Data) throws -> ManagedSSHKey {
        let fingerprint = try SSHPrivateKey.fingerprint(SSHPrivateKey.decode(data))
        let reference = UUID()
        guard try sshCredentials.load(kind: .privateKey, reference: reference) == nil else {
            throw SSHPrivateKey.Failure.invalid
        }
        try sshCredentials.save(data, kind: .privateKey, reference: reference)
        libraryKeyChoices.append(SavedSSHKey(id: reference, name: fingerprint))
        return ManagedSSHKey(id: reference, name: store.sshKeyName(for: reference), fingerprint: fingerprint, problem: nil, computers: [])
    }

    /// Read only after export confirmation, rechecking the identity shown to the user.
    public func exportManagedSSHKey(_ reference: UUID, expectedFingerprint: String) throws -> Data {
        guard let data = try sshCredentials.load(kind: .privateKey, reference: reference) else {
            throw SSHPrivateKey.Failure.missing
        }
        let fingerprint = try SSHPrivateKey.fingerprint(SSHPrivateKey.decode(data))
        guard fingerprint == expectedFingerprint else { throw KeyManagementFailure.changed }
        return data
    }

    public func renameManagedSSHKey(_ reference: UUID, name: String) throws {
        // Check the vault before recording metadata for a deleted or denied key.
        guard try sshCredentials.load(kind: .privateKey, reference: reference) != nil else {
            throw SSHPrivateKey.Failure.missing
        }
        // Finish every fallible vault read before changing persisted labels.
        let entries = try managedSSHKeys()
        store.setSSHKeyName(String(name.prefix(120)), for: reference)
        libraryKeyChoices = entries.compactMap { key in
            guard let fingerprint = key.fingerprint else { return nil }
            return SavedSSHKey(id: key.id, name: store.sshKeyName(for: key.id) ?? fingerprint)
        }
    }

    public func removeManagedSSHKey(_ reference: UUID, sessions: SessionRegistry? = nil) throws {
        let registry = sessions ?? SessionRegistry.shared
        let used = store.devices.contains { $0.ssh?.authentication == .privateKey(reference) }
            || registry.sessions.contains { $0.viewModel.device.ssh?.authentication == .privateKey(reference) }
        guard !used else { throw KeyManagementFailure.inUse }
        try sshCredentials.remove(kind: .privateKey, reference: reference)
        store.setSSHKeyName(nil, for: reference)
        libraryKeyChoices.removeAll { $0.id == reference }
    }

    /// Persist secrets before changing the saved computer. A vault failure must
    /// leave its prior configuration intact and keep the editing sheet open.
    public func saveConfiguredDevice(_ device: RemoteDevice, password: String?, sshPassword: String?, sshPrivateKey: Data? = nil) throws {
        let previous = store.devices.first { $0.id == device.id }
        var newlySavedKey: UUID?
        if let sshPrivateKey, case .privateKey(let reference) = device.ssh?.authentication {
            _ = try SSHPrivateKey.decode(sshPrivateKey)
            // Imported keys use a new reference; never overwrite a shared key.
            guard try sshCredentials.load(kind: .privateKey, reference: reference) == nil else {
                throw SSHPrivateKey.Failure.invalid
            }
            try sshCredentials.save(sshPrivateKey, kind: .privateKey, reference: reference)
            newlySavedKey = reference
        } else if case .privateKey = device.ssh?.authentication,
                  device.ssh?.authentication != previous?.ssh?.authentication {
            // Recheck reused identities at commit time: a key can disappear
            // after selection. Do not save a new dangling key reference.
            _ = try sshKeyFingerprint(for: device.ssh)
        }
        do {
            if let sshPassword, device.ssh != nil {
                try sshCredentials.save(Data(sshPassword.utf8), kind: .password, reference: device.id)
                store.bindSavedSSHPassword(for: device)
            } else if let previousSSH = previous?.ssh,
                      device.ssh?.server.identity != previousSSH.server.identity || device.ssh?.username != previousSSH.username || device.ssh?.authentication != previousSSH.authentication {
                try sshCredentials.remove(kind: .password, reference: device.id)
            }
        } catch {
            if let newlySavedKey { try? sshCredentials.remove(kind: .privateKey, reference: newlySavedKey) }
            throw error
        }
        if !store.addDevice(device, password: password) {
            errorMessage = "Computer saved, but its password could not be saved to Keychain. Re-enter it after restarting the app."
        }
        reload()
        Task { [weak self] in await self?.syncService.notifyLibraryChanged() }
    }

    /// Wake a sleeping Mac via Wake-on-LAN Magic Packet
    public func wakeDevice(_ device: RemoteDevice) {
        guard let mac = device.macAddress, !mac.isEmpty else {
            errorMessage = "No MAC address configured for this Mac."
            return
        }

        WakeOnLANService.wakeDevice(macAddress: mac) { [weak self] success in
            Task { @MainActor in
                if success {
                    self?.statusNotice = AppLocalization.format("Wake-on-LAN Magic Packet sent to %@", device.name)
                } else {
                    self?.errorMessage = AppLocalization.string("Failed to send Wake-on-LAN packet. Check MAC format.")
                }
            }
        }
    }

    /// Assign a tag to multiple saved devices at once.
    @discardableResult
    public func assignTag(_ tag: String, toDeviceIDs ids: Set<UUID>) -> Int {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !ids.isEmpty else { return 0 }
        var modifiedDevices: [RemoteDevice] = []
        for dev in devices where ids.contains(dev.id) {
            let alreadyHas = dev.tags.contains { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
            guard !alreadyHas else { continue }
            var modified = dev
            modified.tags.append(trimmed)
            modifiedDevices.append(modified)
        }
        if !modifiedDevices.isEmpty {
            store.batchUpdateDevices(modifiedDevices)
            reload()
            Task { [weak self] in await self?.syncService.notifyLibraryChanged() }
        }
        return modifiedDevices.count
    }

    /// Remove a tag from multiple saved devices at once.
    @discardableResult
    public func removeTag(_ tag: String, fromDeviceIDs ids: Set<UUID>) -> Int {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !ids.isEmpty else { return 0 }
        var modifiedDevices: [RemoteDevice] = []
        for dev in devices where ids.contains(dev.id) {
            let filteredTags = dev.tags.filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
            guard filteredTags.count != dev.tags.count else { continue }
            var modified = dev
            modified.tags = filteredTags
            modifiedDevices.append(modified)
        }
        if !modifiedDevices.isEmpty {
            store.batchUpdateDevices(modifiedDevices)
            reload()
            Task { [weak self] in await self?.syncService.notifyLibraryChanged() }
        }
        return modifiedDevices.count
    }

    /// Returns all saved devices (optionally filtered by tag) that have a configured Wake-on-LAN MAC address.
    public func wakeableDevices(matchingTag tag: String? = nil) -> [RemoteDevice] {
        let trimmedTag = tag?.trimmingCharacters(in: .whitespacesAndNewlines)
        return devices.filter { dev in
            guard let mac = dev.macAddress?.trimmingCharacters(in: .whitespacesAndNewlines), !mac.isEmpty else { return false }
            if let trimmedTag, !trimmedTag.isEmpty {
                return dev.tags.contains { $0.caseInsensitiveCompare(trimmedTag) == .orderedSame }
            }
            return true
        }
    }

    /// Sends Wake-on-LAN magic packets to all wakeable devices (optionally restricted to a specific tag).
    @discardableResult
    public func wakeAllDevices(matchingTag tag: String? = nil) -> Int {
        let targets = wakeableDevices(matchingTag: tag)
        guard !targets.isEmpty else { return 0 }
        for dev in targets {
            if let mac = dev.macAddress {
                WakeOnLANService.wakeDevice(macAddress: mac)
            }
        }
        statusNotice = AppLocalization.format("Sent Wake-on-LAN to %d computer(s)", targets.count)
        return targets.count
    }

    /// Sync online devices from Tailscale API (or zero-config local Tailscale CLI on macOS)
    public func syncTailscale() async {
        guard !isSyncingTailscale, !Task.isCancelled else { return }

        isSyncingTailscale = true
        defer { isSyncingTailscale = false }
        errorMessage = nil

        if tailscaleApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            do {
                let nodes = try await TailscaleClient.fetchLocalStatusDevices()
                try Task.checkCancellation()
                store.mergeTailscaleDevices(nodes)
                reload()
                Task { [weak self] in await self?.syncService.notifyLibraryChanged() }
                statusNotice = "Synced \(nodes.count) nodes from Tailscale"
                return
            } catch {
                if !Task.isCancelled {
                    errorMessage = "Please enter your Tailscale API Key in Settings"
                }
                return
            }
        }

        let client = TailscaleClient(apiKey: tailscaleApiKey, tailnet: tailnetName, session: tailscaleSession)
        do {
            let nodes = try await client.fetchDevices()
            try Task.checkCancellation()
            store.mergeTailscaleDevices(nodes)
            reload()
            Task { [weak self] in await self?.syncService.notifyLibraryChanged() }
            statusNotice = "Synced \(nodes.count) nodes from Tailscale"
        } catch {
            if !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }

    /// Prepare a temporary session, persisting only when explicitly requested.
    public func prepareQuickSession(_ request: ConnectionRequest, saveComputer: Bool) throws -> SessionViewModel {
        if saveComputer {
            try saveConfiguredDevice(request.device, password: request.password, sshPassword: request.sshPassword, sshPrivateKey: request.sshPrivateKey)
        }
        return SessionViewModel(device: request.device, password: request.password,
                                isTemporary: !saveComputer, deviceStore: store,
                                sshCredentials: sshCredentials, sshTrust: sshTrust,
                                initialSSHPassword: request.sshPassword, initialSSHPrivateKey: request.sshPrivateKey)
    }

    /// Start a remote desktop session with the given device
    public func connect(to device: RemoteDevice) {
        activeSessionDevice = device
    }
}
