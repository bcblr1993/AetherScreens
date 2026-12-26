import XCTest
import SwiftUI
#if os(macOS)
import AppKit
#endif
@testable import AetherScreensCore

final class V360LibraryDedupAndKeyboardNavTests: XCTestCase {

    // MARK: - 1. Non-Destructive Duplicate Computer Smart Merge & Add-In-Place Dedup

    @MainActor
    func testRemoveDuplicateDevicesMergesFavoritesTagsNotesRecencyAndMigratesKeychainPassword() throws {
        let suiteName = "com.aetherqa.v360.dedup.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var keychainMemory: [String: Data] = [:]
        let isolatedKeychain = KeychainStore(
            serviceName: "com.aetherqa.v360.kc.\(UUID().uuidString)",
            legacyServiceName: nil,
            readOverride: { service, key in keychainMemory["\(service)|\(key)"] },
            deleteOverride: { service, key in
                keychainMemory.removeValue(forKey: "\(service)|\(key)")
                return errSecSuccess
            },
            writeOverride: { data, service, key in
                keychainMemory["\(service)|\(key)"] = data
                return true
            }
        )
        let store = DeviceStore(userDefaults: defaults, keychain: isolatedKeychain)

        let olderDate = Date(timeIntervalSince1970: 1_700_000_000)
        let newerDate = Date(timeIntervalSince1970: 1_705_000_000)

        // Card A: Favorite (score 100), has tag "Studio", older connection, NO saved password
        let cardA = RemoteDevice(
            name: "Studio Mac mini",
            host: "studio-mini.local.",
            port: 5900,
            deviceType: .mac,
            remoteProtocol: .rfb,
            authMethod: .macAccount,
            username: "ops",
            isOnline: false,
            lastConnected: olderDate,
            isFavorite: true,
            tags: ["Studio"]
        )

        // Card B: Not favorite, has saved Keychain password (score 50), tags ["studio", "4K"], WOL MAC, notes, newer connection
        let cardB = RemoteDevice(
            name: "Studio Mac mini Copy",
            host: "STUDIO-MINI.local",
            port: 5900,
            deviceType: .mac,
            remoteProtocol: .rfb,
            authMethod: .macAccount,
            username: "ops",
            isOnline: true,
            lastConnected: newerDate,
            isTailscaleNode: true,
            macAddress: "AA:BB:CC:DD:EE:FF",
            isFavorite: false,
            tags: ["studio", "4K"],
            notes: "Render Node"
        )

        store.addDevice(cardA, password: nil)
        store.addDevice(cardB, password: "MigratedSecretPassword")

        let vm = DeviceListViewModel(store: store, userDefaults: defaults)
        XCTAssertEqual(vm.devices.count, 2)
        XCTAssertEqual(vm.duplicateDeviceCount, 1)

        let removed = vm.removeDuplicateDevices()
        XCTAssertEqual(removed, 1)
        XCTAssertEqual(vm.devices.count, 1)
        XCTAssertEqual(vm.duplicateDeviceCount, 0)

        let survivor = try XCTUnwrap(vm.devices.first)
        XCTAssertEqual(survivor.id, cardA.id)
        XCTAssertTrue(survivor.isFavorite)
        XCTAssertTrue(survivor.isOnline)
        XCTAssertTrue(survivor.isTailscaleNode)
        XCTAssertEqual(survivor.lastConnected, newerDate)
        XCTAssertEqual(survivor.tags, ["Studio", "4K"], "Expected case-insensitive deduplicated union of tags")
        XCTAssertEqual(survivor.macAddress, "AA:BB:CC:DD:EE:FF")
        XCTAssertEqual(survivor.notes, "Render Node")
        XCTAssertEqual(store.getPassword(for: survivor), "MigratedSecretPassword", "Expected sibling Keychain password migrated to survivor before deletion")

        // Manual addDevice with identical normalized host/port/user updates in-place instead of adding a duplicate
        vm.addDevice(
            name: "Studio Mac mini Updated",
            host: "studio-mini.local",
            port: 5900,
            type: .mac,
            password: "UpdatedPassword",
            macAddress: nil,
            username: "ops"
        )
        XCTAssertEqual(vm.devices.count, 1, "Manual addDevice on identical endpoint+account must update in-place")
        XCTAssertEqual(vm.devices.first?.name, "Studio Mac mini Updated")
        XCTAssertTrue(vm.devices.first?.isFavorite == true, "In-place update must preserve favorite metadata")
        XCTAssertEqual(store.getPassword(for: try XCTUnwrap(vm.devices.first)), "UpdatedPassword")
    }

    // MARK: - 2. Clean Bonjour `.local` Display Host & Quick Switcher Deduplication

    func testCleanDisplayHostAndQuickSwitcherBonjourDeduplication() {
        let bonjourDevice = RemoteDevice(name: "Office Mini", host: "office-mini.local.", port: 5900)
        XCTAssertEqual(bonjourDevice.host, "office-mini.local.")
        XCTAssertEqual(bonjourDevice.displayHost, "office-mini.local")
        XCTAssertEqual(bonjourDevice.displayAddress, "office-mini.local:5900")

        let discoveredSame = DiscoveredMac(name: "Office Mini", host: "OFFICE-MINI.local.", port: 5900)
        let discoveredUnsaved = DiscoveredMac(name: "Lab iMac", host: "lab-imac.local.", port: 5900)
        XCTAssertEqual(discoveredUnsaved.displayHost, "lab-imac.local")
        XCTAssertEqual(discoveredUnsaved.displayAddress, "lab-imac.local:5900")

        let filtered = QuickSwitcherEngine.filter(
            query: "",
            sessions: [],
            devices: [bonjourDevice],
            nearbyMacs: [discoveredSame, discoveredUnsaved]
        )
        XCTAssertEqual(filtered.savedDevices.count, 1)
        XCTAssertEqual(filtered.nearbyMacs.map(\.name), ["Lab iMac"], "Already-saved Bonjour Macs must not duplicate in Quick Switcher")
    }

    // MARK: - 3. 2D Grid & List Keyboard Navigation Engine

    func testLibraryKeyboardNavigator2DGridAndListMovement() {
        let devices = (0..<7).map { idx in
            RemoteDevice(name: "Host \(idx)", host: "192.0.2.\(10 + idx)", port: 5900)
        }

        // Initial nil selection -> first item
        let first = LibraryKeyboardNavigator.moveSelection(currentID: nil, devices: devices, direction: .down, columnsCount: 3)
        XCTAssertEqual(first, devices[0].id)

        // 3-column grid:
        // [0, 1, 2]
        // [3, 4, 5]
        // [6]
        let r1 = LibraryKeyboardNavigator.moveSelection(currentID: devices[0].id, devices: devices, direction: .right, columnsCount: 3)
        XCTAssertEqual(r1, devices[1].id)

        let d1 = LibraryKeyboardNavigator.moveSelection(currentID: devices[1].id, devices: devices, direction: .down, columnsCount: 3)
        XCTAssertEqual(d1, devices[4].id)

        // Moving down from index 5 into ragged last row [6] clamps cleanly to index 6
        let raggedDown = LibraryKeyboardNavigator.moveSelection(currentID: devices[5].id, devices: devices, direction: .down, columnsCount: 3)
        XCTAssertEqual(raggedDown, devices[6].id)

        // Moving up from index 6 returns to index 3
        let upFromLast = LibraryKeyboardNavigator.moveSelection(currentID: devices[6].id, devices: devices, direction: .up, columnsCount: 3)
        XCTAssertEqual(upFromLast, devices[3].id)

        // List layout (columnsCount = 1)
        let listDown = LibraryKeyboardNavigator.moveSelection(currentID: devices[0].id, devices: devices, direction: .down, columnsCount: 1)
        XCTAssertEqual(listDown, devices[1].id)
    }

    // MARK: - 4. Offscreen Visual Self-Audit Snapshots (Library Duplicate Merge Banner & Clean Bonjour Subtitles)

    #if os(macOS)
    @MainActor
    func testV360LibraryDedupBannerAndCleanBonjourRenderSnapshots() throws {
        let exportDir = ProcessInfo.processInfo.environment["AETHERSCREENS_SNAPSHOT_DIR"]
        let suiteName = "com.aetherqa.v360.snap.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let isolatedKeychain = KeychainStore(
            serviceName: "com.aetherqa.v360.snapkc.\(UUID().uuidString)",
            legacyServiceName: nil,
            readOverride: { _, _ in nil },
            deleteOverride: { _, _ in errSecSuccess },
            writeOverride: { _, _, _ in true }
        )
        let store = DeviceStore(userDefaults: defaults, keychain: isolatedKeychain)
        store.addDevice(RemoteDevice(name: "Studio Mac mini", host: "studio-mini.local.", port: 5900, deviceType: .mac, tags: ["Work"]))
        store.addDevice(RemoteDevice(name: "Studio Mac mini", host: "studio-mini.local.", port: 5900, deviceType: .mac))
        store.addDevice(RemoteDevice(name: "Windows Workstation", host: "192.0.2.44", port: 3389, deviceType: .windows, remoteProtocol: .rdp, username: "dev"))

        let controller = AetherThemeController(defaults: defaults)
        controller.selectedStudy = .pureMonochrome
        controller.spectrumPosition = 0.25

        let bonjour = BonjourDiscoveryService()
        let vm = DeviceListViewModel(store: store, bonjourService: bonjour, userDefaults: defaults)
        vm.discoveredNearbyMacs = [
            DiscoveredMac(name: "Studio Mac mini", host: "studio-mini.local.", port: 5900),
            DiscoveredMac(name: "Design MacBook Pro", host: "design-mbp.local.", port: 5900)
        ]

        let libraryView = DeviceListView(viewModel: vm, themeController: controller)
            .environment(\.colorScheme, .dark)
        let switcherView = QuickSwitcherView(
            viewModel: vm,
            onFocusSession: { _ in },
            onConnectDevice: { _, _ in },
            onConnectNearby: { _ in },
            onQuickAddressConnect: { _, _, _ in }
        )
        .environment(\.aetherTheme, controller.snapshot)
        .environment(\.colorScheme, .dark)

        let views: [(String, AnyView, CGSize)] = [
            ("v360_library_dedup_banner_and_grid.png", AnyView(libraryView), CGSize(width: 980, height: 600)),
            ("v360_quick_switcher_dedup_bonjour.png", AnyView(switcherView), CGSize(width: 580, height: 420))
        ]

        for (filename, content, size) in views {
            let hosting = NSHostingView(rootView: content.frame(width: size.width, height: size.height))
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.appearance = NSAppearance(named: .darkAqua)
            hosting.layoutSubtreeIfNeeded()
            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                XCTFail("Failed to allocate bitmap for \(filename)")
                continue
            }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(png.count, 500)
            if let exportDir {
                let url = URL(fileURLWithPath: exportDir).appendingPathComponent(filename)
                try png.write(to: url)
            }
        }
    }
    #endif

    // MARK: - 5. Opt-In Multi-Machine Live Discovery, Probing & Connection QA (Bonjour + LAN Mac + Tailscale Mac + Tailscale Windows RDP)

    @MainActor
    func testOptInMultiMachineLiveBonjourCorrelationProbingAndConnections() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["AETHERSCREENS_V360_MULTI_MACHINE_LIVE"] == "1" else {
            throw XCTSkip("Set AETHERSCREENS_V360_MULTI_MACHINE_LIVE=1 to run v3.6.0 multi-machine live verification")
        }

        let lanMacHost = try XCTUnwrap(env["AETHERSCREENS_LIVE_HOST"])
        let lanMacUser = try XCTUnwrap(env["AETHERSCREENS_LIVE_USERNAME"])
        let lanMacPass = try XCTUnwrap(env["AETHERSCREENS_LIVE_PASSWORD"])
        let tailscaleMacHost = try XCTUnwrap(env["AETHERSCREENS_LIVE_TAILSCALE_MAC_HOST"])
        let bonjourMacHost = try XCTUnwrap(env["AETHERSCREENS_LIVE_BONJOUR_MAC_HOST"])
        let windowsRDPHost = try XCTUnwrap(env["AETHERSCREENS_RDP_LIVE_HOST"])

        // 1) Live Bonjour mDNS (_rfb._tcp) LAN discovery + clean displayAddress verification
        let liveBonjour = BonjourDiscoveryService()
        liveBonjour.startDiscovery()
        defer { liveBonjour.stopDiscovery() }
        let bonjourDeadline = Date().addingTimeInterval(6)
        while Date() < bonjourDeadline && liveBonjour.discoveredMacs.isEmpty {
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        print("[v3.6.0 Live Bonjour] Discovered \(liveBonjour.discoveredMacs.count) local Mac(s)")
        for mac in liveBonjour.discoveredMacs {
            XCTAssertFalse(mac.displayHost.hasSuffix("."), "displayHost must strip trailing mDNS dot")
            XCTAssertFalse(mac.displayAddress.contains(".:"), "displayAddress must never contain '.:port'")
        }

        // 2) Live concurrent reachability probing across all 4 heterogeneous machines (including duplicate trailing-dot Bonjour host)
        let suiteName = "com.aetherqa.v360.live.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let isolatedKeychain = KeychainStore(
            serviceName: "com.aetherqa.v360.livekc.\(UUID().uuidString)",
            legacyServiceName: nil,
            readOverride: { _, _ in nil },
            deleteOverride: { _, _ in errSecSuccess },
            writeOverride: { _, _, _ in true }
        )
        let store = DeviceStore(userDefaults: defaults, keychain: isolatedKeychain)

        let devLAN = RemoteDevice(name: "Machine 1 LAN 4K Mac", host: lanMacHost, port: 5900, username: lanMacUser)
        let devTS = RemoteDevice(name: "Machine 2 Tailscale Mac", host: tailscaleMacHost, port: 5900, username: lanMacUser, isTailscaleNode: true)
        let devBonjour1 = RemoteDevice(name: "Machine 2 Bonjour A", host: bonjourMacHost + ".", port: 5900, username: lanMacUser, isFavorite: true, tags: ["LAN"])
        let devBonjour2 = RemoteDevice(name: "Machine 2 Bonjour Dup", host: bonjourMacHost, port: 5900, username: lanMacUser, tags: ["Mini"], notes: "Merged Note")
        let devWinRDP = RemoteDevice(name: "Machine 3 Tailscale Win RDP", host: windowsRDPHost, port: 3389, deviceType: .windows, remoteProtocol: .rdp, username: "rdp")
        let devLocal = RemoteDevice(name: "Machine 4 Localhost Mac", host: "127.0.0.1", port: 5900)

        for d in [devLAN, devTS, devBonjour1, devBonjour2, devWinRDP, devLocal] {
            store.addDevice(d, password: d.id == devBonjour2.id ? lanMacPass : nil)
        }

        let vm = DeviceListViewModel(store: store, bonjourService: BonjourDiscoveryService(), userDefaults: defaults)
        XCTAssertEqual(vm.duplicateDeviceCount, 1)
        let mergedCount = vm.removeDuplicateDevices()
        XCTAssertEqual(mergedCount, 1)
        XCTAssertEqual(vm.duplicateDeviceCount, 0)

        await vm.probeSavedDevicesReachability(using: HostPortReachabilityProber(timeoutSeconds: 3.0))
        for dev in vm.devices {
            let latency = vm.lastProbeLatencyMs[dev.id]
            print("[v3.6.0 Multi-OS Fleet Probe] \(dev.name) (\(dev.remoteProtocol.rawValue)): online=\(dev.isOnline), latency=\(latency ?? -1)ms")
            XCTAssertTrue(dev.isOnline, "Expected \(dev.name) to probe online")
            XCTAssertNotNil(latency)
        }

        // 3) Connect live to the merged Bonjour survivor using its migrated Keychain password!
        let mergedBonjour = try XCTUnwrap(vm.devices.first(where: { $0.id == devBonjour1.id }))
        XCTAssertEqual(mergedBonjour.tags, ["LAN", "Mini"])
        XCTAssertEqual(mergedBonjour.notes, "Merged Note")
        let migratedPwd = try XCTUnwrap(store.getPassword(for: mergedBonjour))

        let bonjourSession = SessionViewModel(device: mergedBonjour, password: migratedPwd, isTemporary: true)
        bonjourSession.startSession()
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if bonjourSession.sessionState == RFBClient.State.connected && bonjourSession.hasReceivedFirstFrame {
                break
            }
            if case .failed(let msg) = bonjourSession.sessionState {
                XCTFail("Merged Bonjour Mac live connection failed: \(msg)")
                break
            }
            try await Task.sleep(nanoseconds: 60_000_000)
        }
        XCTAssertEqual(bonjourSession.sessionState, RFBClient.State.connected)
        XCTAssertTrue(bonjourSession.hasReceivedFirstFrame)
        print("[v3.6.0 Live Merged Bonjour Mac] Connected \(bonjourSession.framebuffer.width)x\(bonjourSession.framebuffer.height) using migrated Keychain credential")
        bonjourSession.requestDisconnect()
        try await Task.sleep(nanoseconds: 400_000_000)
    }
}
