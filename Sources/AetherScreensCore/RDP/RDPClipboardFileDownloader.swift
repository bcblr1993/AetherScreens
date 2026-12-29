import Foundation
import RDPKit

public protocol RDPClipboardFileRangeRequester: AnyObject, Sendable {
    func requestRemoteFileRange(
        streamID: UInt32,
        fileIndex: Int32,
        position: UInt64,
        requestedByteCount: UInt32
    ) throws
}

extension RDPClipboardSession: RDPClipboardFileRangeRequester {
    public func requestRemoteFileRange(
        streamID: UInt32,
        fileIndex: Int32,
        position: UInt64,
        requestedByteCount: UInt32
    ) throws {
        try self.requestRemoteFileRange(
            streamID: streamID,
            fileIndex: fileIndex,
            position: position,
            requestedByteCount: requestedByteCount,
            clipDataID: nil
        )
    }
}

/// Downloads files advertised by a remote Windows host via MS-RDPECLIP into local temporary storage.
public final class RDPClipboardFileDownloader: @unchecked Sendable {
    struct TimeoutError: Error {}
    struct DownloadFailedError: Error {}
    struct CancelledError: Error {}

    static let temporaryDirectoryPrefix = "AetherScreens_Clipboard_"
    static let maximumFileCount = 1_024
    static let maximumTotalBytes: UInt64 = 1_073_741_824

    private let lock = NSLock()
    private var streamContinuations: [UInt32: CheckedContinuation<Data, Error>] = [:]
    private var streamTimeouts: [UInt32: DispatchWorkItem] = [:]
    private var currentStreamID: UInt32 = 1000
    private var downloadGeneration: UInt64 = 0
    private var currentDownloadTask: Task<Void, Never>?
    private let chunkTimeout: TimeInterval
    private let temporaryRoot: URL
    private let staleDirectoryAge: TimeInterval

    public init(
        chunkTimeout: TimeInterval = 8,
        temporaryRoot: URL = FileManager.default.temporaryDirectory,
        staleDirectoryAge: TimeInterval = 24 * 60 * 60
    ) {
        self.chunkTimeout = chunkTimeout
        self.temporaryRoot = temporaryRoot
        self.staleDirectoryAge = staleDirectoryAge
    }

    deinit {
        cancel()
    }

    public func handleFileContentsResponse(_ response: RDPClipboardFileContentsResponse) {
        guard let continuation = takeContinuation(for: response.streamID) else { return }
        if response.ok {
            continuation.resume(returning: response.data)
        } else {
            continuation.resume(throwing: DownloadFailedError())
        }
    }

    public func cancel() {
        lock.lock()
        downloadGeneration &+= 1
        currentDownloadTask?.cancel()
        currentDownloadTask = nil
        let pending = Array(streamContinuations.values)
        let timeouts = Array(streamTimeouts.values)
        streamContinuations.removeAll()
        streamTimeouts.removeAll()
        lock.unlock()

        for workItem in timeouts {
            workItem.cancel()
        }
        for continuation in pending {
            continuation.resume(throwing: CancelledError())
        }
    }

    public func downloadFiles(
        descriptors: [RDPClipboardFileDescriptorW],
        session: any RDPClipboardFileRangeRequester,
        onProgress: (@Sendable (String, UInt64, UInt64) -> Void)? = nil,
        onCompleted: @escaping @Sendable ([URL]) -> Void,
        onFailed: (@Sendable () -> Void)? = nil
    ) {
        cancel()
        lock.lock()
        let generation = downloadGeneration
        let task = Task.detached { [weak self] in
            guard let self else { return }
            self.removeStaleTemporaryDirectories()
            let urls = await self.download(
                descriptors: descriptors,
                session: session,
                generation: generation,
                onProgress: onProgress
            )
            let isCurrent = self.isCurrentGeneration(generation)
            if Task.isCancelled || !isCurrent {
                if isCurrent { onFailed?() }
                return
            }
            if urls.isEmpty {
                onFailed?()
                return
            }
            onCompleted(urls)
        }
        currentDownloadTask = task
        lock.unlock()
    }

    private func isCurrentGeneration(_ generation: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return downloadGeneration == generation
    }

    /// Converts a remote Windows relative path into safe local path components.
    /// Returns nil when the path is empty or tries to escape the destination directory.
    static func sanitizedRelativeComponents(_ remotePath: String) -> [String]? {
        let rawComponents = remotePath
            .split(whereSeparator: { $0 == "\\" || $0 == "/" })
            .map(String.init)
        var components: [String] = []
        for raw in rawComponents {
            let cleaned = String(raw.unicodeScalars.filter {
                !CharacterSet.controlCharacters.contains($0) && $0 != ":"
            }).trimmingCharacters(in: .whitespaces)
            if cleaned.isEmpty || cleaned == "." { continue }
            if cleaned == ".." { return nil }
            components.append(cleaned)
        }
        return components.isEmpty ? nil : components
    }

    private func download(
        descriptors: [RDPClipboardFileDescriptorW],
        session: any RDPClipboardFileRangeRequester,
        generation: UInt64,
        onProgress: (@Sendable (String, UInt64, UInt64) -> Void)? = nil
    ) async -> [URL] {
        guard descriptors.count <= Self.maximumFileCount else {
            AppLogger.shared.error("Rejected clipboard file download exceeding \(Self.maximumFileCount) files", category: "RDP")
            return []
        }
        var totalAdvertisedBytes: UInt64 = 0
        for descriptor in descriptors where !descriptor.isDirectory {
            let (nextTotal, overflow) = totalAdvertisedBytes.addingReportingOverflow(descriptor.fileSize)
            if overflow || nextTotal > Self.maximumTotalBytes {
                AppLogger.shared.error("Rejected clipboard file download exceeding \(Self.maximumTotalBytes) bytes", category: "RDP")
                return []
            }
            totalAdvertisedBytes = nextTotal
        }

        let fileManager = FileManager.default
        let tempDir = temporaryRoot
            .appendingPathComponent(Self.temporaryDirectoryPrefix + UUID().uuidString, isDirectory: true)
        do {
            try fileManager.createDirectory(
                at: tempDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            AppLogger.shared.error("Failed to create clipboard download directory: \(error)", category: "RDP")
            return []
        }

        var topLevelNames: [String] = []
        var anyFileFailed = false
        for (index, descriptor) in descriptors.enumerated() {
            guard !Task.isCancelled, isCurrentGeneration(generation) else { break }
            guard let components = Self.sanitizedRelativeComponents(descriptor.fileName) else {
                AppLogger.shared.error("Rejected unsafe clipboard file path \(descriptor.fileName)", category: "RDP")
                continue
            }
            let targetURL = components.reduce(tempDir) { $0.appendingPathComponent($1) }
            if !topLevelNames.contains(components[0]) {
                topLevelNames.append(components[0])
            }

            if descriptor.isDirectory {
                try? fileManager.createDirectory(
                    at: targetURL,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                continue
            }
            var isExistingDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: targetURL.path, isDirectory: &isExistingDirectory), isExistingDirectory.boolValue {
                AppLogger.shared.error("Rejected clipboard file colliding with directory \(descriptor.fileName)", category: "RDP")
                continue
            }
            try? fileManager.createDirectory(
                at: targetURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )

            let completed = await downloadFile(
                descriptor: descriptor,
                fileIndex: Int32(index),
                to: targetURL,
                session: session,
                generation: generation,
                onProgress: onProgress
            )
            if !completed {
                anyFileFailed = true
                try? fileManager.removeItem(at: targetURL)
                break
            }
        }

        guard !Task.isCancelled && !anyFileFailed else {
            try? fileManager.removeItem(at: tempDir)
            return []
        }
        let urls = topLevelNames
            .map { tempDir.appendingPathComponent($0) }
            .filter { fileManager.fileExists(atPath: $0.path) }
        if urls.isEmpty {
            try? fileManager.removeItem(at: tempDir)
        }
        return urls
    }

    /// Streams one remote file to disk in 64 KB chunks so large files never sit fully in memory.
    private func downloadFile(
        descriptor: RDPClipboardFileDescriptorW,
        fileIndex: Int32,
        to targetURL: URL,
        session: any RDPClipboardFileRangeRequester,
        generation: UInt64,
        onProgress: (@Sendable (String, UInt64, UInt64) -> Void)? = nil
    ) async -> Bool {
        var fileAttrs: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        #if os(iOS)
        fileAttrs[.protectionKey] = FileProtectionType.complete
        #endif
        guard FileManager.default.createFile(atPath: targetURL.path, contents: nil, attributes: fileAttrs),
              let handle = try? FileHandle(forWritingTo: targetURL)
        else {
            AppLogger.shared.error("Failed to create clipboard file \(descriptor.fileName)", category: "RDP")
            return false
        }
        defer { try? handle.close() }

        let fileSize = descriptor.fileSize
        let chunkSize: UInt64 = 64 * 1024
        var offset: UInt64 = 0
        while offset < fileSize {
            guard !Task.isCancelled, isCurrentGeneration(generation) else { return false }
            let bytesToRead = UInt32(min(chunkSize, fileSize - offset))
            do {
                let chunk = try await requestChunk(
                    session: session,
                    fileIndex: fileIndex,
                    position: offset,
                    byteCount: bytesToRead,
                    generation: generation
                )
                guard !chunk.isEmpty, UInt64(chunk.count) <= fileSize - offset else {
                    AppLogger.shared.error("Unexpected chunk size for \(descriptor.fileName) at offset \(offset)", category: "RDP")
                    return false
                }
                try handle.write(contentsOf: chunk)
                offset += UInt64(chunk.count)
                onProgress?(descriptor.fileName, offset, fileSize)
            } catch {
                AppLogger.shared.error("Failed to receive chunk for \(descriptor.fileName) at offset \(offset): \(error)", category: "RDP")
                return false
            }
        }
        return !Task.isCancelled && isCurrentGeneration(generation)
    }

    private func requestChunk(
        session: any RDPClipboardFileRangeRequester,
        fileIndex: Int32,
        position: UInt64,
        byteCount: UInt32,
        generation: UInt64
    ) async throws -> Data {
        let streamID = nextStreamID()
        let timeout = chunkTimeout
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            let timeoutItem = DispatchWorkItem { [weak self] in
                self?.takeContinuation(for: streamID)?.resume(throwing: TimeoutError())
            }
            lock.lock()
            if Task.isCancelled || downloadGeneration != generation {
                lock.unlock()
                continuation.resume(throwing: CancelledError())
                return
            }
            streamContinuations[streamID] = continuation
            streamTimeouts[streamID] = timeoutItem
            lock.unlock()

            // Whichever of response, timeout or cancel takes the continuation first resumes it exactly once.
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timeoutItem)

            do {
                try session.requestRemoteFileRange(
                    streamID: streamID,
                    fileIndex: fileIndex,
                    position: position,
                    requestedByteCount: byteCount
                )
            } catch {
                takeContinuation(for: streamID)?.resume(throwing: error)
            }
        }
    }

    private func takeContinuation(for streamID: UInt32) -> CheckedContinuation<Data, Error>? {
        lock.lock()
        let timeoutItem = streamTimeouts.removeValue(forKey: streamID)
        let continuation = streamContinuations.removeValue(forKey: streamID)
        lock.unlock()
        timeoutItem?.cancel()
        return continuation
    }

    private func nextStreamID() -> UInt32 {
        lock.lock()
        defer { lock.unlock() }
        currentStreamID = currentStreamID &+ 1
        if currentStreamID < 1000 { currentStreamID = 1000 }
        return currentStreamID
    }

    /// Previous downloads stay on disk so Finder can paste them later; drop ones older than a day.
    private func removeStaleTemporaryDirectories() {
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(
            at: temporaryRoot,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-staleDirectoryAge)
        for entry in entries where entry.lastPathComponent.hasPrefix(Self.temporaryDirectoryPrefix) {
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, modified < cutoff {
                try? fileManager.removeItem(at: entry)
            }
        }
    }
}
