import XCTest
import RDPKit
@testable import AetherScreensCore

final class V392RemoteFileCopyNoAutoSyncTests: XCTestCase {

    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: SessionViewModel.autoRemoteFileSyncKey)
        UserDefaults.standard.removeObject(forKey: SessionViewModel.autoClipboardSyncKey)
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: SessionViewModel.autoRemoteFileSyncKey)
        UserDefaults.standard.removeObject(forKey: SessionViewModel.autoClipboardSyncKey)
        super.tearDown()
    }

    @MainActor
    func testAutoRemoteFileSyncDefaultsToOffWhileTextClipboardSyncStaysOn() {
        let device = RemoteDevice(name: "Remote Win", host: "192.0.2.55", port: 3389, deviceType: .windows, remoteProtocol: .rdp)
        let session = SessionViewModel(device: device, password: nil, isTemporary: true)
        defer { session.endSession() }

        XCTAssertTrue(session.isAutoClipboardSyncEnabled, "Text clipboard sync must remain enabled by default")
        XCTAssertFalse(session.isAutoRemoteFileSyncEnabled, "Remote-to-local file auto-download must default to OFF")
        XCTAssertEqual(session.rdpClient?.autoDownloadRemoteFiles, false)
    }

    @MainActor
    func testRemoteWindowsFileCopyDoesNotAutoDownloadToLocalMachineByDefault() async throws {
        var writtenLocalFiles: [URL] = []
        var advertisedDownloads = 0
        let device = RemoteDevice(name: "Remote Win", host: "192.0.2.60", port: 3389, deviceType: .windows, remoteProtocol: .rdp)
        let session = SessionViewModel(
            device: device,
            password: "123",
            isTemporary: true,
            clipboardFilesWriter: { writtenLocalFiles = $0 },
            clipboardFilesReader: { nil }
        )
        defer { session.endSession() }

        let rdp = try XCTUnwrap(session.rdpClient)
        let previousAdvertised = rdp.onRemoteFilesAdvertised
        rdp.onRemoteFilesAdvertised = { descriptors in
            advertisedDownloads += 1
            previousAdvertised?(descriptors)
        }

        rdp.simulateStateForTesting(.connected)
        try await Task.sleep(nanoseconds: 30_000_000)

        let descriptor = RDPClipboardFileDescriptorW(
            flags: RDPClipboardFileDescriptorFlags.attributes | RDPClipboardFileDescriptorFlags.fileSize | RDPClipboardFileDescriptorFlags.unicode,
            fileAttributes: RDPClipboardFileAttributes.archive,
            fileSize: 52_428_800,
            fileName: "remote_internal_copy.zip"
        )
        rdp.simulateRemoteFileGroupDescriptorForTesting([descriptor])
        try await Task.sleep(nanoseconds: 40_000_000)

        XCTAssertEqual(advertisedDownloads, 0, "Copying a file on remote Windows must NOT trigger an automatic file download")
        XCTAssertTrue(session.fileTransfers.jobs.isEmpty, "No download progress job should start on remote-only file copy")
        XCTAssertTrue(session.downloadedRemoteFiles.isEmpty)
        XCTAssertTrue(writtenLocalFiles.isEmpty, "Local Mac pasteboard must NOT be overwritten when copying a file remotely")
        XCTAssertEqual(session.pendingRemoteClipboardFileNames, ["remote_internal_copy.zip"])

        // Copying plain text remotely clears pending file metadata and syncs text normally
        rdp.onClipboardReceived?("Plain remote text")
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertTrue(session.pendingRemoteClipboardFileNames.isEmpty)
        XCTAssertEqual(session.lastReceivedClipboardText, "Plain remote text")
    }

    @MainActor
    func testRemoteMacFileCopyDoesNotAutoDownloadToLocalMachineByDefault() async throws {
        var writtenLocalFiles: [URL] = []
        let device = RemoteDevice(name: "Remote Mac", host: "192.0.2.70", port: 5900, deviceType: .mac, remoteProtocol: .rfb)
        let session = SessionViewModel(
            device: device,
            password: nil,
            isTemporary: true,
            clipboardFilesWriter: { writtenLocalFiles = $0 },
            clipboardFilesReader: { nil }
        )
        defer { session.endSession() }

        session.client.simulateStateForTesting(.connected)
        try await Task.sleep(nanoseconds: 30_000_000)

        session.client.onRemoteFileClipboardReceived?(["/Users/remote/Desktop/presentation.key"])
        try await Task.sleep(nanoseconds: 40_000_000)

        XCTAssertNil(session.lastSyncedRemoteFilePaths, "Copying a file on remote Mac must NOT auto-queue AppleFileCopy download")
        XCTAssertTrue(session.pendingRFBAutoDownloadQueue.isEmpty)
        XCTAssertTrue(session.downloadedRemoteFiles.isEmpty)
        XCTAssertTrue(writtenLocalFiles.isEmpty)
        XCTAssertEqual(session.pendingRemoteClipboardFileNames, ["presentation.key"])
    }

    func testNewRemoteFileClipboardLocalizationKeysExistInEnglishAndSimplifiedChinese() {
        let keys = [
            "Auto Text Clipboard Sync",
            "Auto-Download Copied Remote Files",
            "Download Copied Remote File (%@)",
            "Download Copied Remote Files (%d)",
            "Download to Mac"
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
