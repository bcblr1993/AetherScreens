import Foundation
import Combine
import CloudKit
#if os(macOS)
import Security
#endif

@MainActor
public final class ComputerSyncService: ObservableObject {
    public enum SyncStatus: Equatable, Sendable {
        case disabled
        case unavailable
        case idle
        case syncing
        case synced(Date)
        case error(String)

        private static let statusDateFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateStyle = .short
            formatter.timeStyle = .short
            return formatter
        }()

        public var localizedDescription: String {
            switch self {
            case .disabled:
                return AppLocalization.string("iCloud Sync is turned off")
            case .unavailable:
                return AppLocalization.string("iCloud Sync is unavailable in this build")
            case .idle:
                return AppLocalization.string("iCloud Sync is ready")
            case .syncing:
                return AppLocalization.string("Syncing with iCloud…")
            case .synced(let date):
                return String(format: AppLocalization.string("Last synced: %@"), Self.statusDateFormatter.string(from: date))
            case .error(let message):
                return String(format: AppLocalization.string("Sync failed: %@"), message)
            }
        }
    }

    public enum AvailabilityError: LocalizedError, Sendable {
        case missingEntitlement

        public var errorDescription: String? {
            switch self {
            case .missingEntitlement:
                return AppLocalization.string("iCloud Sync is unavailable in this build")
            }
        }
    }

    public static let cloudKitContainerIdentifier = "iCloud.com.aethernative.aetherscreens"
    public static let enabledKey = "com.aethernative.aetherscreens.icloud-sync.enabled"
    private static let lastSyncDateKey = "com.aethernative.aetherscreens.icloud-sync.last-date"

    /// Verifies that the running macOS binary carries CloudKit entitlements before creating
    /// a `CKContainer(identifier:)`, which otherwise terminates unentitled processes with `SIGTRAP`.
    public static func hasCloudKitEntitlement(
        for containerIdentifier: String = cloudKitContainerIdentifier
    ) -> Bool {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        guard let services = SecTaskCopyValueForEntitlement(
            task,
            "com.apple.developer.icloud-services" as CFString,
            nil
        ) as? [String],
        services.contains("CloudKit") else {
            return false
        }
        guard let containers = SecTaskCopyValueForEntitlement(
            task,
            "com.apple.developer.icloud-container-identifiers" as CFString,
            nil
        ) as? [String],
        containers.contains(containerIdentifier) else {
            return false
        }
        return true
        #else
        return true
        #endif
    }

    @Published public private(set) var isEnabled: Bool
    @Published public private(set) var status: SyncStatus = .disabled
    @Published public private(set) var lastSyncDate: Date?
    public let isAvailable: Bool

    private let store: DeviceStore
    private let model: ComputerSyncLibraryModel
    private let userDefaults: UserDefaults
    private let rootDirectory: URL
    private let transportFactory: (@Sendable () async throws -> (any ComputerSyncTransport, String))?
    private var coordinator: ComputerSyncCoordinator?
    private var isSyncInProgress = false

    public convenience init(
        store: DeviceStore = .shared,
        userDefaults: UserDefaults = .standard,
        rootDirectory: URL? = nil
    ) {
        self.init(
            store: store,
            userDefaults: userDefaults,
            rootDirectory: rootDirectory,
            transportFactory: nil,
            cloudKitAvailable: nil
        )
    }

    init(
        store: DeviceStore = .shared,
        userDefaults: UserDefaults = .standard,
        rootDirectory: URL? = nil,
        transportFactory: (@Sendable () async throws -> (any ComputerSyncTransport, String))? = nil,
        cloudKitAvailable: Bool? = nil
    ) {
        self.store = store
        self.model = ComputerSyncLibraryModel()
        self.userDefaults = userDefaults
        self.transportFactory = transportFactory

        let available = cloudKitAvailable ?? (transportFactory != nil ? true : Self.hasCloudKitEntitlement())
        self.isAvailable = available

        let root = rootDirectory ?? (
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appendingPathComponent("com.aethernative.aetherscreens/ComputerSync", isDirectory: true)
                ?? FileManager.default.temporaryDirectory.appendingPathComponent("ComputerSync", isDirectory: true)
        )
        self.rootDirectory = root

        let savedEnabled = userDefaults.bool(forKey: Self.enabledKey)
        if savedEnabled && !available {
            // Self-heal persisted state from earlier unentitled macOS builds so launch never crashes.
            userDefaults.set(false, forKey: Self.enabledKey)
            self.isEnabled = false
            self.status = .unavailable
            AppLogger.shared.warning(
                "Reset persisted iCloud Sync flag because this build does not include CloudKit entitlements.",
                category: "Storage"
            )
        } else {
            self.isEnabled = savedEnabled
            if let timestamp = userDefaults.object(forKey: Self.lastSyncDateKey) as? Date {
                self.lastSyncDate = timestamp
                self.status = savedEnabled ? .synced(timestamp) : .disabled
            } else {
                self.status = savedEnabled ? .idle : .disabled
            }
        }
    }

    public func setEnabled(_ enabled: Bool) async {
        if enabled && !isAvailable {
            isEnabled = false
            userDefaults.set(false, forKey: Self.enabledKey)
            status = .unavailable
            AppLogger.shared.warning(
                "Refused to enable iCloud Sync because this build does not include CloudKit entitlements.",
                category: "Storage"
            )
            return
        }

        guard isEnabled != enabled else { return }
        isEnabled = enabled
        userDefaults.set(enabled, forKey: Self.enabledKey)

        if enabled {
            status = .syncing
            await activateAndSynchronize()
        } else {
            model.deselect()
            coordinator = nil
            activeAccountID = nil
            status = .disabled
        }
    }

    public func synchronize() async {
        guard isEnabled, !isSyncInProgress else { return }
        guard isAvailable else {
            isEnabled = false
            userDefaults.set(false, forKey: Self.enabledKey)
            status = .unavailable
            return
        }
        await activateAndSynchronize()
    }

    public func notifyLibraryChanged() async {
        guard isEnabled, isAvailable, let coord = coordinator else { return }
        do {
            let snapshot = try await coord.librarySnapshot()
            _ = await model.save(store.devices, basedOn: snapshot.revision)
            await synchronize()
        } catch {
            AppLogger.shared.error("Failed to commit library change for iCloud sync: \(error)", category: "Storage")
        }
    }

    private var activeAccountID: String?

    private func activateAndSynchronize() async {
        guard isEnabled, !isSyncInProgress else { return }
        guard isAvailable else {
            isEnabled = false
            userDefaults.set(false, forKey: Self.enabledKey)
            status = .unavailable
            return
        }
        isSyncInProgress = true
        defer { isSyncInProgress = false }

        status = .syncing
        do {
            let (transport, accountID) = try await resolveTransportAndAccount()
            guard isEnabled else {
                status = .disabled
                return
            }
            let coord: ComputerSyncCoordinator
            if let existing = coordinator, activeAccountID == accountID {
                coord = existing
            } else {
                model.deselect()
                coord = try ComputerSyncCoordinator(store: store, accountIdentifier: accountID, rootDirectory: rootDirectory)
                coordinator = coord
                activeAccountID = accountID
                await model.select(coord)
            }

            guard isEnabled else {
                model.deselect()
                coordinator = nil
                activeAccountID = nil
                status = .disabled
                return
            }
            let success = await model.synchronize(using: transport)
            guard isEnabled else {
                model.deselect()
                coordinator = nil
                activeAccountID = nil
                status = .disabled
                return
            }
            if success {
                let now = Date()
                lastSyncDate = now
                userDefaults.set(now, forKey: Self.lastSyncDateKey)
                status = .synced(now)
                store.loadDevices()
            } else {
                let msg = AppLocalization.string("Sync failed to complete.")
                status = .error(msg)
            }
        } catch {
            guard isEnabled else {
                status = .disabled
                return
            }
            let errorMsg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            status = .error(errorMsg)
        }
    }

    private func resolveTransportAndAccount() async throws -> (any ComputerSyncTransport, String) {
        if let factory = transportFactory {
            return try await factory()
        }

        let containerID = Self.cloudKitContainerIdentifier
        guard Self.hasCloudKitEntitlement(for: containerID) else {
            throw AvailabilityError.missingEntitlement
        }

        let reader = CloudKitComputerSyncReader(containerIdentifier: containerID)
        let container = CKContainer(identifier: containerID)
        let recordID: CKRecord.ID = try await CloudKitAccountRequestRunner.run { completion in
            container.fetchUserRecordID { record, error in
                if let error { completion(.failure(error)) }
                else if let record { completion(.success(record)) }
                else { completion(.failure(CloudKitComputerSyncReader.Failure.accountUnavailable)) }
            }
        }
        return (reader, recordID.recordName)
    }
}
