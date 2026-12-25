import XCTest
import CryptoKit
import Network
#if os(macOS)
import AppKit
#endif
@testable import AetherScreensCore

final class AppUIAndNonRDPQATests: XCTestCase {

    @MainActor
    func testResetFiltersAndHasActiveFilters() throws {
        let suite = "NonRDPQA.Filters.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = DeviceStore(userDefaults: defaults)
        store.addDevice(RemoteDevice(name: "Mac One", host: "10.0.0.1", tags: ["Lab"]))
        let vm = DeviceListViewModel(store: store, userDefaults: defaults)

        XCTAssertFalse(vm.hasActiveFilters)
        vm.searchText = "  Mac  "
        XCTAssertEqual(vm.normalizedSearchQuery, "Mac")
        XCTAssertTrue(vm.hasActiveFilters)

        vm.selectedTag = "Lab"
        vm.smartFilter = .onlineOnly
        vm.resetFilters()

        XCTAssertEqual(vm.searchText, "")
        XCTAssertNil(vm.selectedTag)
        XCTAssertEqual(vm.smartFilter, .all)
        XCTAssertFalse(vm.hasActiveFilters)
    }

    @MainActor
    func testPrepareQuickSessionTemporaryVsSaved() throws {
        let suite = "NonRDPQA.QuickConnect.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let keychainService = "NonRDPQA.Keychain.\(UUID().uuidString)"
        let keychain = KeychainStore(serviceName: keychainService, legacyServiceName: nil)
        let sshCreds = SSHCredentialStore(service: "NonRDPQA.SSH.\(UUID().uuidString)")
        let store = DeviceStore(userDefaults: defaults, keychain: keychain, sshCredentials: sshCreds)
        defer {
            for dev in store.devices { store.deleteDevice(dev) }
            defaults.removePersistentDomain(forName: suite)
        }

        let vm = DeviceListViewModel(store: store, userDefaults: defaults)
        let tempReq = try XCTUnwrap(ConnectionRequest(
            host: "192.0.2.10",
            port: "3389",
            name: "Temp Win",
            username: "winuser",
            password: "temp-password",
            type: .windows,
            remoteProtocol: .rdp
        ))
        let tempSession = try vm.prepareQuickSession(tempReq, saveComputer: false)
        defer { tempSession.endSession() }
        XCTAssertTrue(tempSession.isTemporary)
        XCTAssertTrue(vm.devices.isEmpty)
        XCTAssertNil(store.getPassword(for: tempReq.device))

        let savedReq = try XCTUnwrap(ConnectionRequest(
            host: "192.0.2.20",
            port: "3389",
            name: "Saved Win",
            username: "winuser",
            password: "saved-password",
            type: .windows,
            remoteProtocol: .rdp
        ))
        let savedSession = try vm.prepareQuickSession(savedReq, saveComputer: true)
        defer { savedSession.endSession() }
        XCTAssertFalse(savedSession.isTemporary)
        XCTAssertEqual(vm.devices.count, 1)
        XCTAssertEqual(store.getPassword(for: savedReq.device), "saved-password")
    }

    @MainActor
    func testSSHConfigImportParsesValidEntriesAndSkipsWildcardsAndDuplicates() throws {
        let suite = "NonRDPQA.SSHConfig.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let keychain = KeychainStore(serviceName: "NonRDPQA.Keychain.\(UUID().uuidString)",
                                     legacyServiceName: nil,
                                     readOverride: { _, _ in nil },
                                     deleteOverride: { _, _ in errSecSuccess },
                                     writeOverride: { _, _, _ in true })
        let store = DeviceStore(userDefaults: defaults, keychain: keychain)
        store.addDevice(RemoteDevice(name: "existing-host", host: "10.0.0.99"))
        let vm = DeviceListViewModel(store: store, userDefaults: defaults)

        let config = """
        # Comment line
        Host *
          User ignored

        Host prod-bastion
          HostName 203.0.113.10
          User ops
          Port 2222
          IdentityFile ~/.ssh/id_ed25519

        Host existing-host
          HostName 10.0.0.99
          User admin
        """
        let imported = vm.importFromSSHConfig(contents: config)
        XCTAssertEqual(imported, 1)
        let added = try XCTUnwrap(vm.devices.first { $0.name == "prod-bastion" })
        XCTAssertEqual(added.host, "203.0.113.10")
        XCTAssertEqual(added.ssh?.server.host, "203.0.113.10")
        XCTAssertEqual(added.ssh?.server.port, 2222)
        XCTAssertEqual(added.ssh?.username, "ops")
        XCTAssertTrue(added.tags.contains("SSH"))
    }

    @MainActor
    func testSSHConfigImportLoadsIdentityFileIntoKeychainAndReusesMatchingFingerprint() throws {
        let suite = "NonRDPQA.SSHConfigIdentity.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let sshCreds = SSHCredentialStore(service: "NonRDPQA.SSHIdentity.\(UUID().uuidString)")
        let store = DeviceStore(userDefaults: defaults, sshCredentials: sshCreds)
        let vm = DeviceListViewModel(store: store, userDefaults: defaults)

        let tempKeyURL = FileManager.default.temporaryDirectory.appendingPathComponent("aether-ssh-qa-\(UUID().uuidString).pem")
        let key = P256.Signing.PrivateKey()
        try Data(key.pemRepresentation.utf8).write(to: tempKeyURL)
        defer {
            try? FileManager.default.removeItem(at: tempKeyURL)
            for dev in store.devices { _ = store.deleteDevice(dev) }
            for k in (try? vm.managedSSHKeys()) ?? [] {
                try? vm.removeManagedSSHKey(k.id)
            }
            defaults.removePersistentDomain(forName: suite)
        }

        let config = """
        Host key-host-1
          HostName 203.0.113.11
          User alice
          IdentityFile \(tempKeyURL.path)

        Host key-host-2
          HostName 203.0.113.12
          User bob
          IdentityFile \(tempKeyURL.path)
        """
        let count = vm.importFromSSHConfig(contents: config)
        XCTAssertEqual(count, 2)

        let dev1 = try XCTUnwrap(vm.devices.first { $0.name == "key-host-1" })
        let dev2 = try XCTUnwrap(vm.devices.first { $0.name == "key-host-2" })
        guard case .privateKey(let id1) = dev1.ssh?.authentication,
              case .privateKey(let id2) = dev2.ssh?.authentication else {
            return XCTFail("Expected privateKey authentication for imported hosts with IdentityFile")
        }
        XCTAssertEqual(id1, id2)
        XCTAssertEqual(try vm.managedSSHKeys().count, 1)
    }

    func testHostPortReachabilityProberAgainstLoopbackListenerAndClosedPort() async throws {
        let queue = DispatchQueue(label: "NonRDPQA.ReachabilityListener")
        let listener = try NWListener(using: .tcp, on: .any)
        let readyExp = expectation(description: "Listener ready")
        listener.stateUpdateHandler = { state in
            if case .ready = state { readyExp.fulfill() }
        }
        listener.newConnectionHandler = { conn in
            conn.start(queue: queue)
        }
        listener.start(queue: queue)
        await fulfillment(of: [readyExp], timeout: 3.0)
        defer { listener.cancel() }

        let openPort = try XCTUnwrap(listener.port?.rawValue)
        // Allocate and close a second listener to get a guaranteed closed ephemeral port
        let closedListener = try NWListener(using: .tcp, on: .any)
        let closedReady = expectation(description: "Closed listener ready")
        let closedCancelled = expectation(description: "Closed listener cancelled")
        closedListener.stateUpdateHandler = { state in
            switch state {
            case .ready: closedReady.fulfill()
            case .cancelled: closedCancelled.fulfill()
            default: break
            }
        }
        closedListener.newConnectionHandler = { $0.cancel() }
        closedListener.start(queue: queue)
        await fulfillment(of: [closedReady], timeout: 3.0)
        let closedPort = try XCTUnwrap(closedListener.port?.rawValue)
        closedListener.cancel()
        await fulfillment(of: [closedCancelled], timeout: 3.0)

        let openDevice = RemoteDevice(name: "Open", host: "127.0.0.1", port: openPort)
        let closedDevice = RemoteDevice(name: "Closed", host: "127.0.0.1", port: closedPort)
        let prober = HostPortReachabilityProber(timeoutSeconds: 1.0)
        let results = await prober.probeAll([openDevice, closedDevice])

        XCTAssertEqual(results[openDevice.id]?.isReachable, true)
        XCTAssertNotNil(results[openDevice.id]?.latencyMs)
        XCTAssertEqual(results[closedDevice.id]?.isReachable, false)
        XCTAssertNil(results[closedDevice.id]?.latencyMs)
    }

    func testTailscaleParseLocalStatusJSONMapsWindowsAndFiltersMobile() throws {
        let json = """
        {
          "Peer": {
            "nodekey:1": {
              "ID": "n1",
              "HostName": "windows-lab-01",
              "DNSName": "windows-lab-01.tail.example.ts.net.",
              "OS": "windows",
              "TailscaleIPs": ["100.64.0.10", "fd7a:115c:a1e0::10"],
              "Online": true
            },
            "nodekey:2": {
              "ID": "n2",
              "HostName": "iphone",
              "DNSName": "iphone.tail.example.ts.net.",
              "OS": "iOS",
              "TailscaleIPs": ["100.64.0.11"],
              "Online": true
            }
          }
        }
        """
        let devices = try TailscaleClient.parseLocalStatusJSON(Data(json.utf8))
        XCTAssertEqual(devices.count, 1)
        let tsWin = try XCTUnwrap(devices.first)
        XCTAssertEqual(tsWin.tailscaleIPv4, "100.64.0.10")
        XCTAssertTrue(tsWin.isWindows)
        XCTAssertTrue(tsWin.isOnline)

        let remote = try XCTUnwrap(RemoteDevice.fromTailscaleDevice(tsWin))
        XCTAssertEqual(remote.deviceType, .windows)
        XCTAssertEqual(remote.remoteProtocol, .rdp)
        XCTAssertEqual(remote.port, 3389)
        XCTAssertEqual(remote.authMethod, .windowsCredentials)
        XCTAssertTrue(remote.isTailscaleNode)
    }

    func testLiveHostPortReachabilityProberAndTailscaleCLIIfAvailable() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let liveHost = env["AETHERSCREENS_RDP_LIVE_HOST"], !liveHost.isEmpty else {
            throw XCTSkip("Set AETHERSCREENS_RDP_LIVE_HOST to run live reachability probe check")
        }
        let closedHost: String
        let closedPort: UInt16
        if let envClosedHost = env["AETHERSCREENS_CLOSED_HOST"], !envClosedHost.isEmpty {
            closedHost = envClosedHost
            closedPort = 3389
        } else {
            let queue = DispatchQueue(label: "NonRDPQA.LiveClosedPort")
            let closedListener = try NWListener(using: .tcp, on: .any)
            let closedReady = expectation(description: "Closed listener ready")
            let closedCancelled = expectation(description: "Closed listener cancelled")
            closedListener.stateUpdateHandler = { state in
                switch state {
                case .ready: closedReady.fulfill()
                case .cancelled: closedCancelled.fulfill()
                default: break
                }
            }
            closedListener.newConnectionHandler = { $0.cancel() }
            closedListener.start(queue: queue)
            await fulfillment(of: [closedReady], timeout: 3.0)
            closedPort = try XCTUnwrap(closedListener.port?.rawValue)
            closedListener.cancel()
            await fulfillment(of: [closedCancelled], timeout: 3.0)
            closedHost = "127.0.0.1"
        }
        let reachableDevice = RemoteDevice(name: "Live Win", host: liveHost, port: 3389, deviceType: .windows, remoteProtocol: .rdp)
        let closedDevice = RemoteDevice(name: "Closed Host", host: closedHost, port: closedPort, deviceType: .windows, remoteProtocol: .rdp)
        let prober = HostPortReachabilityProber(timeoutSeconds: 2.0)
        let results = await prober.probeAll([reachableDevice, closedDevice])
        XCTAssertEqual(results[reachableDevice.id]?.isReachable, true)
        XCTAssertNotNil(results[reachableDevice.id]?.latencyMs)
        XCTAssertEqual(results[closedDevice.id]?.isReachable, false)
        XCTAssertNil(results[closedDevice.id]?.latencyMs)

        #if os(macOS)
        do {
            let tailscaleDevices = try await TailscaleClient.fetchLocalStatusDevices()
            if let expectedTailscaleHost = env["AETHERSCREENS_RDP_LIVE_TAILSCALE_HOST"], !expectedTailscaleHost.isEmpty {
                XCTAssertTrue(tailscaleDevices.contains { $0.tailscaleIPv4 == expectedTailscaleHost })
            } else {
                XCTAssertFalse(tailscaleDevices.isEmpty)
            }
        } catch TailscaleClient.TailscaleError.localCLINotAvailable {
            throw XCTSkip("Local Tailscale CLI not running")
        }
        #endif
    }

    #if os(macOS)
    @MainActor
    func testSessionWindowManagerTracksManagedWindowsAndAspectRatioClamp() {
        let unrelatedWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        XCTAssertFalse(SessionWindowManager.shared.isManagedWindow(unrelatedWindow))

        let frame = SessionWindowManager.calculateAspectRatioFrame(
            currentFrame: CGRect(x: 200, y: 200, width: 1080, height: 720),
            remoteSize: CGSize(width: 1920, height: 1080),
            visibleScreenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)
        )
        XCTAssertGreaterThanOrEqual(frame.width, 800)
        XCTAssertGreaterThanOrEqual(frame.height, 560)
        XCTAssertLessThanOrEqual(frame.maxX, 1440)
        XCTAssertLessThanOrEqual(frame.maxY, 900)
    }
    #endif
}
