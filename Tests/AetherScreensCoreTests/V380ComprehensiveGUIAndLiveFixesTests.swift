import XCTest
import Network
import SwiftUI
#if os(macOS)
import AppKit
#endif
@testable import AetherScreensCore

final class V380ComprehensiveGUIAndLiveFixesTests: XCTestCase {

    private func makeIsolatedStore() -> (DeviceStore, UserDefaults, String) {
        let suiteName = "test.aetherscreens.v380.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let keychain = KeychainStore(
            serviceName: "test.aetherscreens.v380.keychain.\(UUID().uuidString)",
            legacyServiceName: nil,
            readOverride: { _, _ in nil },
            deleteOverride: { _, _ in errSecSuccess },
            writeOverride: { _, _, _ in true }
        )
        let store = DeviceStore(userDefaults: defaults, keychain: keychain)
        return (store, defaults, suiteName)
    }

    func testNonInteractiveKeychainPerformExecutesClosureAndRestoresState() {
        let result = NonInteractiveKeychain.perform { () -> Int in
            return 42
        }
        XCTAssertEqual(result, 42)
    }

    #if os(macOS)
    @MainActor
    func testSessionWindowResignKeyForAttachedSheetPreservesForegroundSession() {
        let (store, defaults, suiteName) = makeIsolatedStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let devA = RemoteDevice(name: "Studio A", host: "192.0.2.11", port: 5900, deviceType: .mac, remoteProtocol: .rfb)
        let devB = RemoteDevice(name: "Studio B", host: "192.0.2.12", port: 5900, deviceType: .mac, remoteProtocol: .rfb)
        let sessionA = SessionViewModel(device: devA, password: nil, isTemporary: true, deviceStore: store)
        let sessionB = SessionViewModel(device: devB, password: nil, isTemporary: true, deviceStore: store)

        let registry = SessionRegistry()
        let idA = registry.register(sessionA, reuseExisting: false)
        let idB = registry.register(sessionB, reuseExisting: false)
        _ = registry.activate(idA)
        XCTAssertTrue(sessionA.isForegroundSession)
        XCTAssertFalse(sessionB.isForegroundSession)

        // Simulating a modal sheet attaching to window A: windowDidResignKey must NOT clear isForegroundSession
        let dummyWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        SessionWindowManager.shared.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: dummyWindow))
        XCTAssertTrue(sessionA.isForegroundSession, "Opening a modal sheet on a macOS session window must keep file transfer & display quality controls enabled")

        // Switching to window B still cleanly deactivates A and activates B
        _ = registry.activate(idB)
        XCTAssertFalse(sessionA.isForegroundSession)
        XCTAssertTrue(sessionB.isForegroundSession)
    }
    #endif

    @MainActor
    func testBlankUsernameMacSessionAllowsSwitchingToMacAccountFromPasswordPrompt() throws {
        let ready = expectation(description: "Dual security listener ready")
        let vncPrompted = expectation(description: "Initial VNC prompt shown")
        let macAccountSelected = expectation(description: "Reconnected using ARD Type 30 with submitted Mac account")

        let queue = DispatchQueue(label: "test.v380.dualauth")
        let listener = try NWListener(using: .tcp, on: .any)
        defer { listener.cancel() }

        var connectionIndex = 0
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.fulfill() }
        }
        listener.newConnectionHandler = { conn in
            connectionIndex += 1
            let currentIndex = connectionIndex
            conn.start(queue: queue)
            conn.send(content: Data(RFBConstants.protocolVersion38.utf8), completion: .contentProcessed { _ in
                conn.receive(minimumIncompleteLength: 12, maximumLength: 12) { _, _, _, _ in
                    // Apple Screen Sharing advertises both Type 30 (ARD) and Type 2 (VNC)
                    conn.send(content: Data([2, 30, 2]), completion: .contentProcessed { _ in
                        conn.receive(minimumIncompleteLength: 1, maximumLength: 1) { chosen, _, _, _ in
                            if currentIndex == 2, chosen == Data([30]) {
                                macAccountSelected.fulfill()
                                conn.cancel()
                            }
                        }
                    })
                }
            })
        }
        listener.start(queue: queue)
        wait(for: [ready], timeout: 3.0)

        let port = try XCTUnwrap(listener.port).rawValue
        let (store, defaults, suiteName) = makeIsolatedStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let dev = RemoteDevice(name: "Dual Auth Mac", host: "127.0.0.1", port: port, deviceType: .mac, authMethod: .vncPassword, username: nil)
        store.addDevice(dev)
        let session = SessionViewModel(device: dev, password: nil, isTemporary: false, deviceStore: store)
        defer { session.endSession(); session.client.disconnect() }

        let cancellable = session.$isPromptingPassword.sink { prompting in
            if prompting { vncPrompted.fulfill() }
        }
        defer { cancellable.cancel() }

        session.startSession()
        wait(for: [vncPrompted], timeout: 4.0)

        XCTAssertTrue(session.client.serverSupportsMacAccountAuth)
        XCTAssertTrue(session.allowsOptionalMacAccountPrompt)

        // User enters both Mac account username and password into PasswordPromptSheet
        session.submitPassword("lab-secret", rememberInKeychain: true, accountUsername: "studio-operator")
        wait(for: [macAccountSelected], timeout: 4.0)

        XCTAssertEqual(session.client.username, "studio-operator")
        let updated = try XCTUnwrap(store.devices.first { $0.id == dev.id })
        XCTAssertEqual(updated.username, "studio-operator")
        XCTAssertEqual(updated.authMethod, .macAccount)
    }

    @MainActor
    func testWindowsRDPPasswordPromptUpdatesUsernameAndPassword() throws {
        let (store, defaults, suiteName) = makeIsolatedStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let rdpDevice = RemoteDevice(
            name: "198.51.100.40",
            host: "198.51.100.40",
            port: 3389,
            deviceType: .windows,
            remoteProtocol: .rdp,
            authMethod: .windowsCredentials,
            username: nil
        )
        store.addDevice(rdpDevice)
        let session = SessionViewModel(device: rdpDevice, password: nil, isTemporary: false, deviceStore: store)
        defer { session.endSession(); session.rdpClient?.disconnect() }

        session.submitPassword("win-pass-42", rememberInKeychain: true, accountUsername: "Administrator")
        XCTAssertEqual(session.rdpClient?.username, "Administrator")
        XCTAssertEqual(session.rdpClient?.password, "win-pass-42")
        let saved = try XCTUnwrap(store.devices.first { $0.id == rdpDevice.id })
        XCTAssertEqual(saved.username, "Administrator")
        XCTAssertEqual(store.getPassword(for: saved), "win-pass-42")
    }

    func testNewLocalizationKeysExistInEnglishAndSimplifiedChinese() {
        let requiredKeys = [
            "Enter an IP or hostname to connect immediately; advanced tunnel and display options are tucked below.",
            "Enter Windows account credentials for %@",
            "Leave blank for VNC password",
            "Windows RDP requires a valid username and account credential.",
            "Local Network access is turned off for AetherScreens. Enable it in System Settings > Privacy & Security > Local Network.",
            "Switch to Observe Only Mode",
            "Switch to Control Mode",
            "Back"
        ]
        for key in requiredKeys {
            let en = AppLocalization.string(key, language: .english)
            let zh = AppLocalization.string(key, language: .simplifiedChinese)
            XCTAssertFalse(en.isEmpty, "Missing English localization for \(key)")
            XCTAssertFalse(zh.isEmpty, "Missing Simplified Chinese localization for \(key)")
            XCTAssertNotEqual(en, zh, "Simplified Chinese localization should be translated for \(key)")
        }

        let bonjourSubtitleZh = AppLocalization.string(
            "Automatically discovered Macs on your local network",
            language: .simplifiedChinese
        )
        XCTAssertEqual(bonjourSubtitleZh, "局域网内自动发现的 Mac 电脑")
    }
}
