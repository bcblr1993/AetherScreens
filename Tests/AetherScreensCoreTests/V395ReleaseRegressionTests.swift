import XCTest
import Foundation
import RDPKit
@testable import AetherScreensCore

/// Consolidated release-gate regression test suite covering recent production fixes
/// (v3.9.1 – v3.9.5) so every `swift test` and `scripts/package_release.sh` build
/// automatically verifies these regressions never return.
final class V395ReleaseRegressionTests: XCTestCase {

    // MARK: - 1. v3.9.5 P0: macOS CloudKit Missing Entitlement Crash & Launch-Loop Self-Heal

    @MainActor
    func testCloudKitEntitlementCheckReturnsFalseSafelyInUnentitledRunner() {
        #if os(macOS)
        // Must never SIGTRAP or throw even when running outside a signed CloudKit bundle.
        XCTAssertFalse(ComputerSyncService.hasCloudKitEntitlement())
        #else
        XCTAssertTrue(ComputerSyncService.hasCloudKitEntitlement())
        #endif
    }

    @MainActor
    func testUnentitledEnableICloudSyncRefusesWithoutPersistingOrCrashing() async throws {
        let suite = "test.aetherscreens.v395.unentitled.enable.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let keychain = makeIsolatedKeychain(suite: suite)
        let store = DeviceStore(userDefaults: defaults, keychain: keychain)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let service = ComputerSyncService(
            store: store,
            userDefaults: defaults,
            rootDirectory: root,
            transportFactory: nil,
            cloudKitAvailable: false
        )

        XCTAssertFalse(service.isAvailable)
        XCTAssertFalse(service.isEnabled)
        XCTAssertEqual(service.status, .disabled)

        await service.setEnabled(true)

        XCTAssertFalse(service.isEnabled, "Must never enable iCloud Sync when CloudKit entitlements are absent")
        XCTAssertFalse(
            defaults.bool(forKey: ComputerSyncService.enabledKey),
            "Must never persist enabledKey=true when CloudKit entitlements are absent"
        )
        XCTAssertEqual(service.status, .unavailable)
    }

    @MainActor
    func testLaunchSelfHealsPersistedICloudSyncFlagFromV394CrashLoop() async throws {
        let suite = "test.aetherscreens.v395.selfheal.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Reproduce the exact persisted state left behind by v3.9.4 after toggling iCloud Sync
        // on an unentitled macOS build (which persisted across uninstall/reinstall).
        defaults.set(true, forKey: ComputerSyncService.enabledKey)

        let keychain = makeIsolatedKeychain(suite: suite)
        let store = DeviceStore(userDefaults: defaults, keychain: keychain)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let service = ComputerSyncService(
            store: store,
            userDefaults: defaults,
            rootDirectory: root,
            transportFactory: nil,
            cloudKitAvailable: false
        )

        // Init must immediately self-heal the corrupted flag.
        XCTAssertFalse(service.isEnabled)
        XCTAssertFalse(defaults.bool(forKey: ComputerSyncService.enabledKey))
        XCTAssertEqual(service.status, .unavailable)

        // Simulating DeviceListView.onAppear and post-Tailscale-sync hooks must never touch CKContainer.
        await service.synchronize()
        await service.notifyLibraryChanged()
        XCTAssertFalse(service.isEnabled)
        XCTAssertEqual(service.status, .unavailable)
    }

    @MainActor
    func testDeviceListViewModelLaunchSelfHealsCorruptedICloudSyncFlagOnMacOS() async throws {
        #if os(macOS)
        let suite = "test.aetherscreens.v395.vm.selfheal.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(true, forKey: ComputerSyncService.enabledKey)

        let keychain = makeIsolatedKeychain(suite: suite)
        let store = DeviceStore(userDefaults: defaults, keychain: keychain)
        let viewModel = DeviceListViewModel(store: store, userDefaults: defaults)

        XCTAssertFalse(viewModel.syncService.isAvailable)
        XCTAssertFalse(viewModel.syncService.isEnabled)
        XCTAssertFalse(defaults.bool(forKey: ComputerSyncService.enabledKey))
        XCTAssertEqual(viewModel.syncService.status, .unavailable)

        await viewModel.syncService.synchronize()
        XCTAssertFalse(viewModel.syncService.isEnabled)
        #endif
    }

    // MARK: - 2. v3.9.5 P1: Tailscale Credential Persistence, Input Sanitization & Sync Relaunch

    @MainActor
    func testTailscaleCredentialsPersistInKeychainAndUserDefaultsAcrossRelaunch() throws {
        let suite = "test.aetherscreens.v395.tailscale.persist.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let backing = InMemoryKeychainBacking()
        let keychain1 = backing.makeStore(serviceName: suite)
        let store1 = DeviceStore(userDefaults: defaults, keychain: keychain1)
        let vm1 = DeviceListViewModel(store: store1, userDefaults: defaults)

        XCTAssertEqual(vm1.tailscaleApiKey, "")
        XCTAssertEqual(vm1.tailnetName, "")

        // Simulate user pasting credentials with accidental surrounding whitespace/newlines.
        vm1.tailscaleApiKey = "  tskey-api-k1234567890-abcdef \n"
        vm1.tailnetName = "  example.com  \r\n"

        // Confirm API key is NOT stored in UserDefaults (Keychain only).
        XCTAssertNil(defaults.string(forKey: DeviceListViewModel.tailscaleApiKeyAccount))
        XCTAssertEqual(defaults.string(forKey: DeviceListViewModel.tailnetNameKey), "example.com")
        XCTAssertEqual(
            backing.readString(service: suite, key: DeviceListViewModel.tailscaleApiKeyAccount),
            "tskey-api-k1234567890-abcdef"
        )

        // Simulate fresh app launch with new DeviceStore + DeviceListViewModel instances.
        let keychain2 = backing.makeStore(serviceName: suite)
        let store2 = DeviceStore(userDefaults: defaults, keychain: keychain2)
        let vm2 = DeviceListViewModel(store: store2, userDefaults: defaults)

        XCTAssertEqual(vm2.tailscaleApiKey, "tskey-api-k1234567890-abcdef")
        XCTAssertEqual(vm2.tailnetName, "example.com")

        // Clearing removes both Keychain secret and UserDefaults tailnet.
        vm2.clearTailscaleCredentials()
        XCTAssertEqual(vm2.tailscaleApiKey, "")
        XCTAssertEqual(vm2.tailnetName, "")
        XCTAssertNil(backing.readString(service: suite, key: DeviceListViewModel.tailscaleApiKeyAccount))
        XCTAssertNil(defaults.string(forKey: DeviceListViewModel.tailnetNameKey))
    }

    func testTailscaleClientTrimsWhitespaceAndRejectsControlCharacters() async {
        let cleanClient = TailscaleClient(apiKey: "  tskey-api-valid-token \r\n", tailnet: "  my-org.github  \n")
        XCTAssertEqual(
            cleanClient.devicesEndpointURL()?.absoluteString,
            "https://api.tailscale.com/api/v2/tailnet/my-org.github/devices"
        )
        XCTAssertEqual(cleanClient.authorizationHeaderValue(), "Bearer tskey-api-valid-token")

        let defaultTailnetClient = TailscaleClient(apiKey: "tskey-api-valid", tailnet: "   ")
        XCTAssertEqual(
            defaultTailnetClient.devicesEndpointURL()?.absoluteString,
            "https://api.tailscale.com/api/v2/tailnet/-/devices"
        )

        let injectedClient = TailscaleClient(apiKey: "tskey-api-abc\r\nX-Injected: 1", tailnet: "-")
        XCTAssertNil(injectedClient.authorizationHeaderValue())
        do {
            _ = try await injectedClient.fetchDevices()
            XCTFail("Expected TailscaleError.unauthorized for control-character API key")
        } catch let error as TailscaleClient.TailscaleError {
            if case .unauthorized = error {
                // Expected fail-closed behavior
            } else {
                XCTFail("Expected .unauthorized, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    @MainActor
    func testTailscaleSyncWithStubbedAPIPersistsDevicesAndRelaunchesCleanly() async throws {
        let suite = "test.aetherscreens.v395.tailscale.sync.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let backing = InMemoryKeychainBacking()
        let store = DeviceStore(userDefaults: defaults, keychain: backing.makeStore(serviceName: suite))

        let payload = """
        {
          "devices": [
            {
              "id": "ts-mac",
              "name": "studio.tail.ts.net",
              "hostname": "Mac-Studio",
              "addresses": ["100.80.10.2", "fd7a:115c:a1e0::2"],
              "os": "macOS",
              "connectedToControl": true
            },
            {
              "id": "ts-win",
              "name": "win.tail.ts.net",
              "hostname": "Win-Workstation",
              "addresses": ["100.80.10.3"],
              "os": "windows",
              "connectedToControl": true
            },
            {
              "id": "ts-ipv6-only",
              "name": "v6.tail.ts.net",
              "hostname": "IPv6-Only",
              "addresses": ["fd7a:115c:a1e0::9"],
              "os": "linux",
              "connectedToControl": true
            }
          ]
        }
        """

        let session = makeStubURLSession { request in
            XCTAssertEqual(
                request.url?.absoluteString,
                "https://api.tailscale.com/api/v2/tailnet/acme.com/devices"
            )
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tskey-api-stub-123")
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data(payload.utf8))
        }

        let vm = DeviceListViewModel(store: store, userDefaults: defaults, tailscaleSession: session)
        vm.tailscaleApiKey = "  tskey-api-stub-123 \n"
        vm.tailnetName = " acme.com "

        await vm.syncTailscale()

        XCTAssertNil(vm.errorMessage)
        XCTAssertEqual(vm.statusNotice, "Synced 3 nodes from Tailscale")
        XCTAssertEqual(vm.devices.count, 2, "IPv6-only node without 100.x IPv4 should be skipped cleanly")

        let mac = try XCTUnwrap(vm.devices.first(where: { $0.host == "100.80.10.2" }))
        XCTAssertEqual(mac.remoteProtocol, .rfb)
        XCTAssertEqual(mac.port, 5900)
        XCTAssertTrue(mac.isTailscaleNode)

        let win = try XCTUnwrap(vm.devices.first(where: { $0.host == "100.80.10.3" }))
        XCTAssertEqual(win.remoteProtocol, .rdp)
        XCTAssertEqual(win.port, 3389)
        XCTAssertTrue(win.isTailscaleNode)

        // Simulate relaunch: devices and Tailscale credentials reload without crashing.
        let relaunchedStore = DeviceStore(userDefaults: defaults, keychain: backing.makeStore(serviceName: suite))
        let relaunchedVM = DeviceListViewModel(store: relaunchedStore, userDefaults: defaults, tailscaleSession: session)
        XCTAssertEqual(relaunchedVM.devices.count, 2)
        XCTAssertEqual(relaunchedVM.tailscaleApiKey, "tskey-api-stub-123")
        XCTAssertEqual(relaunchedVM.tailnetName, "acme.com")
    }

    // MARK: - 3. v3.9.4: Windows RDP Self-Signed Certificate TLS Fallback Regression Gate

    func testWindowsRDPSelfSignedCertTLSFallbackMatrix() {
        let keyUsageErr = RDPPreflightError.tls(
            "handshakeFailed(NIOSSL.BoringSSLError.sslError([Error: 268435758 error:1000012e:SSL routines:OPENSSL_internal:KEY_USAGE_BIT_INCORRECT]))"
        )
        let handshakeErr = RDPPreflightError.tls("SSL routines:OPENSSL_internal:HANDSHAKE_FAILURE")
        let mitmErr = RDPPreflightError.tls("Server certificate fingerprint changed. Connection blocked.")
        let connectErr = RDPPreflightError.connect("connection timed out")
        let cancelledErr = RDPPreflightError.cancelled

        XCTAssertTrue(RDPTLSCipherProfile.shouldFallbackToWindowsRSACompatible(for: keyUsageErr))
        XCTAssertTrue(RDPTLSCipherProfile.shouldFallbackToWindowsRSACompatible(for: handshakeErr))
        XCTAssertFalse(RDPTLSCipherProfile.shouldFallbackToWindowsRSACompatible(for: mitmErr))
        XCTAssertFalse(RDPTLSCipherProfile.shouldFallbackToWindowsRSACompatible(for: connectErr))
        XCTAssertFalse(RDPTLSCipherProfile.shouldFallbackToWindowsRSACompatible(for: cancelledErr))

        XCTAssertTrue(RDPTLSCipherProfile.modernPFS.cipherSuites.contains("ECDHE"))
        XCTAssertFalse(RDPTLSCipherProfile.windowsRSACompatible.cipherSuites.contains("ECDHE"))
        XCTAssertTrue(RDPTLSCipherProfile.windowsRSACompatible.cipherSuites.contains("AES256-GCM-SHA384"))
    }

    // MARK: - 4. v3.9.1 – v3.9.3: Safe Defaults & Main Window Reopen Release Gate

    @MainActor
    func testMacOSWindowReopenPendingCommandAndSafeReleaseDefaults() throws {
        let suite = "test.aetherscreens.v395.defaults.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // v3.9.2: Remote file copy must stay opt-in (no automatic local download by default).
        XCTAssertNil(defaults.object(forKey: SessionViewModel.autoRemoteFileSyncKey))

        // v3.9.1: Manual device library has Bonjour discovery disabled by default.
        let store = DeviceStore(userDefaults: defaults, keychain: makeIsolatedKeychain(suite: suite))
        let vm = DeviceListViewModel(store: store, userDefaults: defaults)
        XCTAssertFalse(vm.isSearchingBonjour)

        // v3.9.3: Commands dispatched while main library window is closed queue and replay on reopen.
        let center = LibraryCommandCenter.shared
        center.setLibraryViewMounted(false)
        _ = center.consumePendingCommand()
        center.dispatch(.aetherSyncTailscale)
        XCTAssertEqual(center.consumePendingCommand(), .aetherSyncTailscale)
        XCTAssertNil(center.consumePendingCommand())
    }

    // MARK: - Helpers

    private func makeIsolatedKeychain(suite: String) -> KeychainStore {
        InMemoryKeychainBacking().makeStore(serviceName: suite)
    }

    private func makeStubURLSession(
        handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    ) -> URLSession {
        TailscaleStubURLProtocol.setHandler(handler)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TailscaleStubURLProtocol.self]
        return URLSession(configuration: config)
    }
}

private final class InMemoryKeychainBacking: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    func readString(service: String, key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = storage["\(service)::\(key)"] else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func makeStore(serviceName: String) -> KeychainStore {
        KeychainStore(
            serviceName: serviceName,
            legacyServiceName: nil,
            readOverride: { service, key in
                self.lock.lock()
                defer { self.lock.unlock() }
                return self.storage["\(service)::\(key)"]
            },
            deleteOverride: { service, key in
                self.lock.lock()
                defer { self.lock.unlock() }
                let existed = self.storage.removeValue(forKey: "\(service)::\(key)") != nil
                return existed ? errSecSuccess : errSecItemNotFound
            },
            writeOverride: { data, service, key in
                self.lock.lock()
                defer { self.lock.unlock() }
                self.storage["\(service)::\(key)"] = data
                return true
            }
        )
    }
}

private final class TailscaleStubURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var requestHandler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    static func setHandler(_ handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)) {
        lock.lock()
        requestHandler = handler
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let handler = Self.requestHandler
        Self.lock.unlock()

        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
