import XCTest
#if os(macOS)
import AppKit
#endif
@testable import AetherScreensCore

final class V390CollapsibleNativeSessionToolbarTests: XCTestCase {

    func testShowSessionToolbarPreferenceDefaultsToTrueAndPersists() {
        let suite = "test.aetherscreens.v390.prefs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        MainActor.assumeIsolated {
            let prefs = AppSessionPreferences(defaults: defaults)
            XCTAssertTrue(prefs.showSessionToolbar)
            prefs.showSessionToolbar = false

            let reloaded = AppSessionPreferences(defaults: defaults)
            XCTAssertFalse(reloaded.showSessionToolbar)
        }
    }

    @MainActor
    func testSessionViewModelActiveModalSheetTransitionsCleanly() {
        let device = RemoteDevice(name: "Studio Host", host: "192.0.2.25", port: 5900, deviceType: .mac, remoteProtocol: .rfb)
        let session = SessionViewModel(device: device, password: nil, isTemporary: true)
        defer { session.endSession() }

        XCTAssertNil(session.activeModalSheet)
        session.activeModalSheet = .fileUpload
        XCTAssertEqual(session.activeModalSheet, .fileUpload)
        session.activeModalSheet = .displayQuality
        XCTAssertEqual(session.activeModalSheet, .displayQuality)
        session.activeModalSheet = nil
        XCTAssertNil(session.activeModalSheet)
    }

    #if os(macOS)
    @MainActor
    func testSessionWindowToolbarControllerTogglesToolbarAndRestoreAccessoryInSync() {
        let savedPref = AppSessionPreferences.shared.showSessionToolbar
        defer { AppSessionPreferences.shared.showSessionToolbar = savedPref }
        AppSessionPreferences.shared.showSessionToolbar = true

        let device = RemoteDevice(name: "Toolbar Host", host: "192.0.2.40", port: 3389, deviceType: .windows, remoteProtocol: .rdp)
        let session = SessionViewModel(device: device, password: nil, isTemporary: true)
        defer { session.endSession() }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1080, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: true
        )
        var didDisconnect = false
        let controller = SessionWindowToolbarController(
            window: window,
            session: session,
            onDisconnect: { didDisconnect = true }
        )

        XCTAssertNotNil(window.toolbar)
        XCTAssertEqual(window.toolbarStyle, .unifiedCompact)
        XCTAssertTrue(controller.isToolbarVisible)
        XCTAssertEqual(window.titlebarAccessoryViewControllers.count, 0, "Restore pill must detach while unified toolbar is visible")

        // Collapse / close toolbar
        controller.setToolbarVisible(false)
        XCTAssertFalse(controller.isToolbarVisible)
        XCTAssertFalse(AppSessionPreferences.shared.showSessionToolbar)
        XCTAssertEqual(window.titlebarAccessoryViewControllers.count, 1, "Restore pill must attach in titlebar when toolbar is closed")

        // Restore toolbar
        controller.toggleToolbar()
        XCTAssertTrue(controller.isToolbarVisible)
        XCTAssertTrue(AppSessionPreferences.shared.showSessionToolbar)
        XCTAssertEqual(window.titlebarAccessoryViewControllers.count, 0, "Restore pill must detach again upon restore")
        XCTAssertFalse(didDisconnect)
    }
    #endif

    func testNewToolbarLocalizationKeysExistInEnglishAndSimplifiedChinese() {
        let keys = [
            "Session Controls",
            "Controls",
            "Show Session Toolbar",
            "Hide Session Toolbar",
            "Show Session Toolbar (⌥⌘T)",
            "Hide Session Toolbar (⌥⌘T)"
        ]
        for key in keys {
            let en = AppLocalization.string(key, language: .english)
            let zh = AppLocalization.string(key, language: .simplifiedChinese)
            XCTAssertFalse(en.isEmpty, "Missing English translation for \(key)")
            XCTAssertFalse(zh.isEmpty, "Missing Chinese translation for \(key)")
            XCTAssertNotEqual(en, zh, "Expected distinct zh-Hans translation for \(key)")
        }
    }
}
