import Foundation

extension SessionViewModel {
    var canStartFileDownload: Bool {
        if isRDP {
            return isForegroundSession && !isObserveOnly && sessionState == .connected
        }
        return isForegroundSession && !isObserveOnly && client.fileCopyTransportGeneration != nil
            && !fileDownloadCoordinator.isBusy
    }

    func beginFileDownload(remotePath: String, destination: URL, onStarted: () -> Void) {
        let path = Data(remotePath.utf8)
        guard !path.isEmpty, path.count < 200, !path.contains(0),
              remotePath.hasPrefix("/") || remotePath.hasPrefix("~/") else {
            fileDownloadNotice = AppLocalization.string("Enter an absolute remote path or a path starting with ~/.")
            return
        }
        FileTransferHistoryStore.shared.recordDownloadPath(remotePath)
        guard canStartFileDownload else { return }
        let access = FileTransferScopedAccess(destination)
        var handedOff = false
        defer { if !handedOff { access.close() } }
        do {
            let request = try AppleFileCopyStart(direction: .serverSends, flags: 1,
                reserved: Data(repeating: 0, count: 4), path: path,
                trailingBytes: Data()).message(sessionID: UInt32.random(in: 1...UInt32.max))
            handedOff = try fileDownloadCoordinator.start(filename: (remotePath as NSString).lastPathComponent,
                request: request, destination: destination, onReleased: { [weak self] in self?.objectWillChange.send() },
                onStopped: { access.close() })
            if handedOff { fileDownloadNotice = nil; onStarted() }
            else { fileDownloadNotice = AppLocalization.string("Cannot start file transfer on this connection.") }
        } catch {
            fileDownloadNotice = AppLocalization.string("Could not start download. Check the remote path and destination access.")
        }
    }

    public var canPullRemoteClipboardFiles: Bool {
        guard isForegroundSession, !isObserveOnly, !pendingRemoteClipboardFileNames.isEmpty else { return false }
        if isRDP {
            return sessionState == .connected
        }
        return client.fileCopyTransportGeneration != nil && !fileDownloadCoordinator.isBusy
    }

    /// Explicitly pulls files currently copied on the remote computer (`Ctrl+C` / `⌘C`) onto the local Mac.
    @discardableResult
    public func pullRemoteClipboardFilesToLocal() -> Bool {
        guard canPullRemoteClipboardFiles else { return false }
        if isRDP {
            guard let rdp = rdpClient, rdp.downloadAdvertisedRemoteFiles() else { return false }
            pendingRemoteClipboardFileNames = []
            return true
        }
        let paths = pendingRemoteMacClipboardPaths
        guard !paths.isEmpty else { return false }
        lastSyncedRemoteFilePaths = nil
        pendingRemoteClipboardFileNames = []
        handleRemoteMacClipboardFiles(paths)
        return true
    }

    func handleRemoteMacClipboardFiles(_ paths: [String]) {
        guard !isRDP, !paths.isEmpty, paths != lastSyncedRemoteFilePaths else { return }
        let validPaths = paths.filter { $0.hasPrefix("/") && !$0.utf8.contains(0) && Data($0.utf8).count < 200 }
        guard !validPaths.isEmpty else { return }
        lastSyncedRemoteFilePaths = validPaths

        let receiveRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("AetherScreensReceived", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: receiveRoot, withIntermediateDirectories: true)
        } catch {
            return
        }

        pendingRFBAutoDownloadQueue.append(contentsOf: validPaths.map { ($0, receiveRoot) })
        advancePendingRFBAutoDownloadQueue()
    }

    private func advancePendingRFBAutoDownloadQueue() {
        guard !pendingRFBAutoDownloadQueue.isEmpty, canStartFileDownload else { return }
        let next = pendingRFBAutoDownloadQueue.removeFirst()
        let filename = (next.remotePath as NSString).lastPathComponent
        let destination = next.destination
        guard let request = try? AppleFileCopyStart(
            direction: .serverSends,
            flags: 1,
            reserved: Data(repeating: 0, count: 4),
            path: Data(next.remotePath.utf8),
            trailingBytes: Data()
        ).message(sessionID: UInt32.random(in: 1...UInt32.max)) else {
            advancePendingRFBAutoDownloadQueue()
            return
        }
        let maxAutoSyncBytes: UInt64 = 100 * 1024 * 1024
        let started = (try? fileDownloadCoordinator.start(
            filename: filename,
            request: request,
            destination: destination,
            maximumBytes: maxAutoSyncBytes,
            onReleased: { [weak self] in
                guard let self else { return }
                let savedURL = destination.appendingPathComponent(filename)
                if FileManager.default.fileExists(atPath: savedURL.path) {
                    if !self.downloadedRemoteFiles.contains(savedURL) {
                        self.downloadedRemoteFiles.append(savedURL)
                    }
                    self.lastReceivedClipboardFileURLs = self.downloadedRemoteFiles
                    self.clipboardFilesWriter(self.downloadedRemoteFiles)
                    self.lastObservedClipboardChangeCount = self.clipboardChangeCount()
                }
                self.objectWillChange.send()
                self.advancePendingRFBAutoDownloadQueue()
            }
        )) ?? false
        if !started {
            advancePendingRFBAutoDownloadQueue()
        }
    }
}
