import XCTest
@testable import AetherScreensCore

final class Phase26Screens5AlignmentTests: XCTestCase {

    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suite = "Phase26Tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (defaults, suite)
    }

    func testRemoteDeviceCodableRoundTripAndLegacyDecode() throws {
        let device = RemoteDevice(
            name: "Workstation",
            host: "192.0.2.10",
            port: 3389,
            deviceType: .windows,
            remoteProtocol: .rdp,
            authMethod: .windowsCredentials,
            username: "winuser",
            defaultObserveOnly: true,
            defaultScalingMode: .actualSize
        )
        let encoded = try JSONEncoder().encode(device)
        let decoded = try JSONDecoder().decode(RemoteDevice.self, from: encoded)
        XCTAssertEqual(decoded.defaultObserveOnly, true)
        XCTAssertEqual(decoded.defaultScalingMode, .actualSize)

        // Legacy v2.8 JSON without defaultObserveOnly or defaultScalingMode
        let legacyJSON = """
        {
            "id": "\(UUID().uuidString)",
            "name": "Legacy Mac",
            "host": "192.0.2.20",
            "port": 5900,
            "deviceType": "macOS",
            "remoteProtocol": "RFB",
            "authMethod": "VNC Password",
            "isOnline": true,
            "isTailscaleNode": false,
            "isFavorite": false,
            "tags": []
        }
        """.data(using: .utf8)!
        let legacyDecoded = try JSONDecoder().decode(RemoteDevice.self, from: legacyJSON)
        XCTAssertNil(legacyDecoded.defaultObserveOnly)
        XCTAssertNil(legacyDecoded.defaultScalingMode)
    }

    func testConnectionRequestDuplicateArchiveAndSyncPreserveSessionPreferences() throws {
        let req = try XCTUnwrap(ConnectionRequest(
            host: "192.0.2.30",
            port: "3389",
            name: "Win Lab",
            username: "winuser",
            password: "secret",
            type: .windows,
            remoteProtocol: .rdp,
            defaultObserveOnly: true,
            defaultScalingMode: .actualSize
        ))
        XCTAssertEqual(req.device.defaultObserveOnly, true)
        XCTAssertEqual(req.device.defaultScalingMode, .actualSize)

        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DeviceStore(userDefaults: defaults, keychain: KeychainStore(serviceName: "test.\(suite)"))
        store.addDevice(req.device)
        let duplicated = store.duplicateDevice(req.device)
        XCTAssertEqual(duplicated.defaultObserveOnly, true)
        XCTAssertEqual(duplicated.defaultScalingMode, .actualSize)

        let archive = try store.exportArchive()
        let (defaults2, suite2) = makeIsolatedDefaults()
        defer { defaults2.removePersistentDomain(forName: suite2) }
        let store2 = DeviceStore(userDefaults: defaults2, keychain: KeychainStore(serviceName: "test.\(suite2)"))
        let importedCount = try store2.importArchive(archive)
        XCTAssertEqual(importedCount, 2)
        XCTAssertEqual(store2.devices.first?.defaultObserveOnly, true)
        XCTAssertEqual(store2.devices.first?.defaultScalingMode, .actualSize)

        var journal = ComputerSyncJournal()
        try journal.upsert(ComputerSyncMetadata(device: req.device))
        let (defaults3, suite3) = makeIsolatedDefaults()
        defer { defaults3.removePersistentDomain(forName: suite3) }
        let store3 = DeviceStore(userDefaults: defaults3, keychain: KeychainStore(serviceName: "test.\(suite3)"))
        XCTAssertTrue(try store3.applySyncJournal(journal))
        XCTAssertEqual(store3.devices.first?.defaultObserveOnly, true)
        XCTAssertEqual(store3.devices.first?.defaultScalingMode, .actualSize)
    }

    @MainActor
    func testAppSessionPreferencesAndSessionViewModelDefaults() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = AppSessionPreferences(defaults: defaults)
        XCTAssertTrue(prefs.autoHideSessionTopBar)
        XCTAssertTrue(prefs.showPerformanceHUD)
        XCTAssertTrue(prefs.confirmBeforeClosingActiveSession)
        XCTAssertTrue(prefs.autoProbeReachabilityOnLaunch)
        XCTAssertEqual(prefs.defaultScalingMode, .fit)
        XCTAssertFalse(prefs.defaultObserveOnly)
        XCTAssertTrue(prefs.preferTabbedSessionWindows)

        prefs.defaultObserveOnly = true
        prefs.defaultScalingMode = .actualSize
        prefs.autoHideSessionTopBar = false
        prefs.showPerformanceHUD = false

        let reloaded = AppSessionPreferences(defaults: defaults)
        XCTAssertTrue(reloaded.defaultObserveOnly)
        XCTAssertEqual(reloaded.defaultScalingMode, .actualSize)
        XCTAssertFalse(reloaded.autoHideSessionTopBar)
        XCTAssertFalse(reloaded.showPerformanceHUD)

        let deviceDefaulting = RemoteDevice(name: "App Defaults Host", host: "192.0.2.40", port: 3389, deviceType: .windows, remoteProtocol: .rdp, username: "winuser")
        let session = SessionViewModel(device: deviceDefaulting, password: "p", isTemporary: true, sessionPreferences: reloaded)
        XCTAssertTrue(session.isObserveOnly)
        XCTAssertEqual(session.preferredScalingMode, .actualSize)

        session.hasReceivedFirstFrame = true
        session.updateMeasuredActualSizeZoomScale(1.75)
        XCTAssertEqual(session.zoomScale, 1.75, accuracy: 0.001)

        // Manual zoom must not be overwritten on subsequent layout ticks
        session.markUserAdjustedZoom()
        session.zoomScale = 1.25
        session.updateMeasuredActualSizeZoomScale(2.5)
        XCTAssertEqual(session.zoomScale, 1.25, accuracy: 0.001)
    }

    @MainActor
    func testBonjourDeduplicationAndRemoveDuplicateDevices() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let keychain = KeychainStore(serviceName: "test.\(suite)")
        let store = DeviceStore(userDefaults: defaults, keychain: keychain)

        let favored = RemoteDevice(
            name: "Studio Mac",
            host: "studio-mac.local",
            port: 5900,
            deviceType: .mac,
            remoteProtocol: .rfb,
            isFavorite: true,
            tags: ["Work"]
        )
        let duplicate = RemoteDevice(
            name: "Studio Mac Copy",
            host: "STUDIO-MAC.local.",
            port: 5900,
            deviceType: .mac,
            remoteProtocol: .rfb
        )
        store.addDevice(duplicate)
        store.addDevice(favored)

        let vm = DeviceListViewModel(store: store, userDefaults: defaults)
        XCTAssertEqual(vm.duplicateDeviceCount, 1)

        let bonjour = DiscoveredMac(name: "Studio Mac", host: "studio-mac.local.", port: 5900)
        XCTAssertTrue(vm.isDiscoveredMacSaved(bonjour))

        // Saving or connecting a discovered Mac reuses the existing entry instead of appending a duplicate
        let resolved = vm.saveDiscoveredMac(bonjour)
        XCTAssertEqual(vm.devices.count, 2)
        XCTAssertTrue([duplicate.id, favored.id].contains(resolved.id))

        let removed = vm.removeDuplicateDevices()
        XCTAssertEqual(removed, 1)
        XCTAssertEqual(vm.devices.count, 1)
        XCTAssertEqual(vm.devices.first?.id, favored.id)
        XCTAssertEqual(vm.duplicateDeviceCount, 0)
    }

    @MainActor
    func testDeviceCategoryLinuxAndQuickSwitcherFiltering() {
        let linuxDev = RemoteDevice(name: "Ubuntu Build Box", host: "192.0.2.55", port: 5900, deviceType: .linux, remoteProtocol: .rfb, tags: ["CI"])
        let winDev = RemoteDevice(name: "Win10 QA", host: "192.0.2.60", port: 3389, deviceType: .windows, remoteProtocol: .rdp, username: "winuser")
        XCTAssertTrue(DeviceCategory.linux.matches(linuxDev))
        XCTAssertFalse(DeviceCategory.linux.matches(winDev))

        let session = SessionViewModel(device: winDev, password: "p", isTemporary: true)
        let registry = SessionRegistry()
        registry.register(session)
        let mac = DiscoveredMac(name: "Mini", host: "mini.local.", port: 5900)

        let tagMatch = QuickSwitcherEngine.filter(query: "CI", sessions: registry.sessions, devices: [linuxDev, winDev], nearbyMacs: [mac])
        XCTAssertEqual(tagMatch.savedDevices.map(\.id), [linuxDev.id])
        XCTAssertTrue(tagMatch.openSessions.isEmpty)

        let rdpAddress = QuickSwitcherEngine.parseQuickTarget("192.0.2.77:3389")
        XCTAssertEqual(rdpAddress?.host, "192.0.2.77")
        XCTAssertEqual(rdpAddress?.port, "3389")
        XCTAssertEqual(rdpAddress?.proto, .rdp)

        let vncAddress = QuickSwitcherEngine.parseQuickTarget("mac-mini.local")
        XCTAssertEqual(vncAddress?.host, "mac-mini.local")
        XCTAssertEqual(vncAddress?.port, "5900")
        XCTAssertEqual(vncAddress?.proto, .rfb)
    }

    #if os(macOS)
    @MainActor
    func testSessionWindowSubtitleFormatting() {
        let dev = RemoteDevice(name: "Win", host: "192.0.2.80", port: 3389, deviceType: .windows, remoteProtocol: .rdp, username: "winuser", desktopWidth: 1920, desktopHeight: 1080)
        let session = SessionViewModel(device: dev, password: "p", isTemporary: true)
        let subtitle = SessionWindowManager.windowSubtitle(for: session)
        XCTAssertTrue(subtitle.contains("RDP"))
        XCTAssertTrue(subtitle.contains("1920×1080"))

        session.isObserveOnly = true
        let obsSubtitle = SessionWindowManager.windowSubtitle(for: session)
        XCTAssertTrue(obsSubtitle.contains(AppLocalization.string("Observe Only")))
    }
    #endif
}
