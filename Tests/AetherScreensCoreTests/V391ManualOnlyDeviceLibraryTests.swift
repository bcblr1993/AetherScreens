import XCTest
import SwiftUI
@testable import AetherScreensCore

final class V391ManualOnlyDeviceLibraryTests: XCTestCase {

    func testSidebarPrimaryCategoriesExcludeAutoDiscoveredBonjourSection() {
        XCTAssertEqual(DeviceCategory.sidebarPrimaryCategories, [.all, .recent])
        XCTAssertFalse(
            DeviceCategory.sidebarPrimaryCategories.contains(.nearby),
            "Primary sidebar navigation must only show manually added computers and recent connections"
        )
    }

    @MainActor
    func testDeviceListViewModelDoesNotAutoStartBonjourDiscoveryOnLaunch() {
        let suite = "test.aetherscreens.v391.manualonly.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let keychain = KeychainStore(
            serviceName: "test.kc.\(suite)",
            legacyServiceName: nil,
            readOverride: { _, _ in nil },
            deleteOverride: { _, _ in errSecSuccess },
            writeOverride: { _, _, _ in true }
        )
        let store = DeviceStore(userDefaults: defaults, keychain: keychain)
        let bonjour = BonjourDiscoveryService()
        defer { bonjour.stopDiscovery() }

        let vm = DeviceListViewModel(store: store, bonjourService: bonjour, userDefaults: defaults)
        XCTAssertFalse(bonjour.isSearching, "Bonjour LAN scanner must not auto-start when initializing DeviceListViewModel")
        XCTAssertFalse(vm.isSearchingBonjour)
        XCTAssertTrue(vm.discoveredNearbyMacs.isEmpty)
    }

    @MainActor
    func testManualOnlyLibraryRetainsOnlyExplicitlyAddedComputers() {
        let suite = "test.aetherscreens.v391.saved.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let keychain = KeychainStore(
            serviceName: "test.kc.\(suite)",
            legacyServiceName: nil,
            readOverride: { _, _ in nil },
            deleteOverride: { _, _ in errSecSuccess },
            writeOverride: { _, _, _ in true }
        )
        let store = DeviceStore(userDefaults: defaults, keychain: keychain)
        let added = RemoteDevice(name: "My Workstation", host: "192.0.2.88", port: 3389, deviceType: .windows, remoteProtocol: .rdp)
        store.addDevice(added)

        let bonjour = BonjourDiscoveryService()
        let vm = DeviceListViewModel(store: store, bonjourService: bonjour, userDefaults: defaults)
        XCTAssertEqual(vm.devices.map(\.id), [added.id])
        XCTAssertEqual(vm.filteredDevices.map(\.id), [added.id])
    }
}
