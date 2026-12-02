import Foundation
@preconcurrency import NIOCore

enum RDPDeviceRedirectionComponent {
    static let core: UInt16 = 0x4472
    static let printer: UInt16 = 0x5052
}

enum RDPDeviceRedirectionPacketID {
    static let serverAnnounce: UInt16 = 0x496E
    static let clientIDConfirm: UInt16 = 0x4343
    static let clientName: UInt16 = 0x434E
    static let deviceListAnnounce: UInt16 = 0x4441
    static let deviceReply: UInt16 = 0x6472
    static let deviceIORequest: UInt16 = 0x4952
    static let deviceIOCompletion: UInt16 = 0x4943
    static let serverCapability: UInt16 = 0x5350
    static let clientCapability: UInt16 = 0x4350
    static let deviceListRemove: UInt16 = 0x444D
    static let printerCacheData: UInt16 = 0x5043
    static let userLoggedOn: UInt16 = 0x554C
    static let printerUsingXPS: UInt16 = 0x5543

    static func isValid(_ packetID: UInt16, for component: UInt16) -> Bool {
        switch (component, packetID) {
        case (RDPDeviceRedirectionComponent.core, serverAnnounce),
             (RDPDeviceRedirectionComponent.core, clientIDConfirm),
             (RDPDeviceRedirectionComponent.core, clientName),
             (RDPDeviceRedirectionComponent.core, deviceListAnnounce),
             (RDPDeviceRedirectionComponent.core, deviceReply),
             (RDPDeviceRedirectionComponent.core, deviceIORequest),
             (RDPDeviceRedirectionComponent.core, deviceIOCompletion),
             (RDPDeviceRedirectionComponent.core, serverCapability),
             (RDPDeviceRedirectionComponent.core, clientCapability),
             (RDPDeviceRedirectionComponent.core, deviceListRemove),
             (RDPDeviceRedirectionComponent.core, userLoggedOn),
             (RDPDeviceRedirectionComponent.printer, printerCacheData),
             (RDPDeviceRedirectionComponent.printer, printerUsingXPS):
            true
        default:
            false
        }
    }
}

enum RDPDeviceRedirectionVersion {
    static let major: UInt16 = 0x0001
    static let minorRDP5: UInt16 = 0x0002
    static let minorRDP51: UInt16 = 0x0005
    static let minorRDP52: UInt16 = 0x000A
    static let minorRDP6: UInt16 = 0x000C
    static let minorRDP61: UInt16 = 0x000D

    static func isValidMinor(_ minor: UInt16) -> Bool {
        minor >= minorRDP5
    }
}

private enum RDPDeviceRedirectionCapability {
    static let generalType: UInt16 = 0x0001
    static let printerType: UInt16 = 0x0002
    static let portType: UInt16 = 0x0003
    static let driveType: UInt16 = 0x0004
    static let smartCardType: UInt16 = 0x0005
    static let headerLength: UInt16 = 8
    static let generalVersion1: UInt32 = 0x0000_0001
    static let generalVersion2: UInt32 = 0x0000_0002
    static let generalVersion1Length: UInt16 = 40
    static let generalLength: UInt16 = 44
    static let deviceVersion1: UInt32 = 0x0000_0001
    static let driveVersion2: UInt32 = 0x0000_0002
}

private enum RDPDeviceRedirectionIOCode1 {
    static let supported: UInt32 = 0x0000_FFFF
    static let validMask: UInt32 = 0x0000_FFFF
}

private enum RDPDeviceRedirectionExtendedPDU {
    static let deviceRemove: UInt32 = 0x0000_0001
    static let clientDisplayName: UInt32 = 0x0000_0002
    static let userLoggedOn: UInt32 = 0x0000_0004
    static let validMask: UInt32 = deviceRemove | clientDisplayName | userLoggedOn
}

private enum RDPDeviceRedirectionExtraFlags1 {
    static let enableAsyncIO: UInt32 = 0x0000_0001
    static let validMask: UInt32 = enableAsyncIO
}

struct RDPDeviceRedirectionHeader: Equatable, Sendable {
    var component: UInt16
    var packetID: UInt16

    init(
        component: UInt16 = RDPDeviceRedirectionComponent.core,
        packetID: UInt16
    ) {
        self.component = component
        self.packetID = packetID
    }

    static func parse(from cursor: inout ByteCursor) throws -> RDPDeviceRedirectionHeader {
        try RDPDeviceRedirectionHeader(
            component: cursor.readLittleEndianUInt16(),
            packetID: cursor.readLittleEndianUInt16()
        )
    }

    func encoded() -> Data {
        var data = Data()
        data.appendLittleEndianUInt16(component)
        data.appendLittleEndianUInt16(packetID)
        return data
    }
}

struct RDPDeviceRedirectionPDU: Equatable, Sendable {
    var header: RDPDeviceRedirectionHeader
    var payload: Data

    var typeName: String {
        switch header.packetID {
        case RDPDeviceRedirectionPacketID.serverAnnounce:
            "rdpdr-server-announce"
        case RDPDeviceRedirectionPacketID.clientIDConfirm:
            "rdpdr-client-id-confirm"
        case RDPDeviceRedirectionPacketID.clientName:
            "rdpdr-client-name"
        case RDPDeviceRedirectionPacketID.deviceListAnnounce:
            "rdpdr-device-list-announce"
        case RDPDeviceRedirectionPacketID.deviceReply:
            "rdpdr-device-reply"
        case RDPDeviceRedirectionPacketID.deviceIORequest:
            "rdpdr-device-io-request"
        case RDPDeviceRedirectionPacketID.deviceIOCompletion:
            "rdpdr-device-io-completion"
        case RDPDeviceRedirectionPacketID.serverCapability:
            "rdpdr-server-capability"
        case RDPDeviceRedirectionPacketID.clientCapability:
            "rdpdr-client-capability"
        case RDPDeviceRedirectionPacketID.userLoggedOn:
            "rdpdr-user-logged-on"
        default:
            "rdpdr-0x\(String(format: "%04x", header.packetID))"
        }
    }

    static func parse(from data: Data) throws -> RDPDeviceRedirectionPDU {
        guard data.count >= 4 else {
            throw RDPDecodeError.invalidStaticVirtualChannelPDU
        }

        var cursor = ByteCursor(data)
        let header = try RDPDeviceRedirectionHeader.parse(from: &cursor)
        guard RDPDeviceRedirectionPacketID.isValid(header.packetID, for: header.component)
        else {
            throw RDPDecodeError.invalidStaticVirtualChannelPDU
        }
        return RDPDeviceRedirectionPDU(header: header, payload: cursor.readRemainingData())
    }

    func encoded() -> Data {
        var data = header.encoded()
        data.append(payload)
        return data
    }
}

struct RDPDeviceRedirectionVersionAndID: Equatable, Sendable {
    var major: UInt16
    var minor: UInt16
    var clientID: UInt32

    static func parse(from pdu: RDPDeviceRedirectionPDU) throws -> RDPDeviceRedirectionVersionAndID? {
        guard pdu.header.component == RDPDeviceRedirectionComponent.core,
              pdu.header.packetID == RDPDeviceRedirectionPacketID.serverAnnounce
                || pdu.header.packetID == RDPDeviceRedirectionPacketID.clientIDConfirm
        else {
            return nil
        }
        guard pdu.payload.count == 8 else {
            throw RDPDecodeError.invalidStaticVirtualChannelPDU
        }

        var cursor = ByteCursor(pdu.payload)
        let versionAndID = try RDPDeviceRedirectionVersionAndID(
            major: cursor.readLittleEndianUInt16(),
            minor: cursor.readLittleEndianUInt16(),
            clientID: cursor.readLittleEndianUInt32()
        )
        guard versionAndID.major == RDPDeviceRedirectionVersion.major,
              RDPDeviceRedirectionVersion.isValidMinor(versionAndID.minor)
        else {
            throw RDPDecodeError.invalidStaticVirtualChannelPDU
        }
        return versionAndID
    }

    func clientAnnounceReplyEncoded(
        clientIDGenerator: () -> UInt32 = { UInt32.random(in: UInt32.min ... UInt32.max) }
    ) -> Data {
        clientAnnounceReplyEncoded(clientID: clientIDForReply(clientIDGenerator: clientIDGenerator))
    }

    func clientAnnounceReplyEncoded(clientID: UInt32) -> Data {
        var payload = Data()
        payload.appendLittleEndianUInt16(RDPDeviceRedirectionVersion.major)
        payload.appendLittleEndianUInt16(RDPDeviceRedirectionVersion.minorRDP6)
        payload.appendLittleEndianUInt32(clientID)
        return RDPDeviceRedirectionPDU(
            header: RDPDeviceRedirectionHeader(packetID: RDPDeviceRedirectionPacketID.clientIDConfirm),
            payload: payload
        ).encoded()
    }

    func clientIDForReply(clientIDGenerator: () -> UInt32) -> UInt32 {
        guard minor >= RDPDeviceRedirectionVersion.minorRDP6 else {
            return clientIDGenerator()
        }
        return clientID
    }
}

struct RDPDeviceRedirectionClientNameRequest: Equatable, Sendable {
    var computerName: String

    func encoded() -> Data {
        let computerName = utf16LENullTerminated(self.computerName)
        var payload = Data()
        payload.appendLittleEndianUInt32(1)
        payload.appendLittleEndianUInt32(0)
        payload.appendLittleEndianUInt32(UInt32(computerName.count))
        payload.append(computerName)
        return RDPDeviceRedirectionPDU(
            header: RDPDeviceRedirectionHeader(packetID: RDPDeviceRedirectionPacketID.clientName),
            payload: payload
        ).encoded()
    }
}

struct RDPDeviceRedirectionClientCapabilities: Equatable, Sendable {
    var minorVersion: UInt16
    var includeDriveCapability: Bool = false

    func encoded() -> Data {
        let capabilityCount: UInt16 = includeDriveCapability ? 2 : 1
        var payload = Data()
        payload.appendLittleEndianUInt16(capabilityCount)
        payload.appendLittleEndianUInt16(0)
        payload.append(generalCapabilityEncoded())
        if includeDriveCapability {
            payload.append(driveCapabilityEncoded())
        }
        return RDPDeviceRedirectionPDU(
            header: RDPDeviceRedirectionHeader(packetID: RDPDeviceRedirectionPacketID.clientCapability),
            payload: payload
        ).encoded()
    }

    private func generalCapabilityEncoded() -> Data {
        var data = Data()
        data.appendLittleEndianUInt16(RDPDeviceRedirectionCapability.generalType)
        data.appendLittleEndianUInt16(RDPDeviceRedirectionCapability.generalLength)
        data.appendLittleEndianUInt32(RDPDeviceRedirectionCapability.generalVersion2)
        data.appendLittleEndianUInt32(0)
        data.appendLittleEndianUInt32(0)
        data.appendLittleEndianUInt16(RDPDeviceRedirectionVersion.major)
        data.appendLittleEndianUInt16(minorVersion)
        data.appendLittleEndianUInt32(RDPDeviceRedirectionIOCode1.supported)
        data.appendLittleEndianUInt32(0)
        data.appendLittleEndianUInt32(
            RDPDeviceRedirectionExtendedPDU.deviceRemove
                | RDPDeviceRedirectionExtendedPDU.clientDisplayName
                | RDPDeviceRedirectionExtendedPDU.userLoggedOn
        )
        data.appendLittleEndianUInt32(0)
        data.appendLittleEndianUInt32(0)
        data.appendLittleEndianUInt32(0)
        return data
    }

    private func driveCapabilityEncoded() -> Data {
        var data = Data()
        data.appendLittleEndianUInt16(RDPDeviceRedirectionCapability.driveType)
        data.appendLittleEndianUInt16(RDPDeviceRedirectionCapability.headerLength)
        data.appendLittleEndianUInt32(RDPDeviceRedirectionCapability.driveVersion2)
        return data
    }
}

struct RDPDeviceRedirectionServerCapabilities: Equatable, Sendable {
    struct Capability: Equatable, Sendable {
        var type: UInt16
        var version: UInt32
    }

    var capabilities: [Capability]

    static func parse(from pdu: RDPDeviceRedirectionPDU) throws -> RDPDeviceRedirectionServerCapabilities? {
        guard pdu.header.component == RDPDeviceRedirectionComponent.core,
              pdu.header.packetID == RDPDeviceRedirectionPacketID.serverCapability
        else {
            return nil
        }
        guard !pdu.payload.isEmpty else {
            return RDPDeviceRedirectionServerCapabilities(capabilities: [])
        }
        guard pdu.payload.count >= 4 else {
            throw RDPDecodeError.invalidStaticVirtualChannelPDU
        }

        var cursor = ByteCursor(pdu.payload)
        let count = try Int(cursor.readLittleEndianUInt16())
        _ = try cursor.readLittleEndianUInt16()

        var capabilities: [Capability] = []
        capabilities.reserveCapacity(count)
        for _ in 0 ..< count {
            guard cursor.remaining >= Int(RDPDeviceRedirectionCapability.headerLength) else {
                throw RDPDecodeError.invalidStaticVirtualChannelPDU
            }
            let type = try cursor.readLittleEndianUInt16()
            let length = try cursor.readLittleEndianUInt16()
            let version = try cursor.readLittleEndianUInt32()
            guard length >= RDPDeviceRedirectionCapability.headerLength,
                  Int(length) - Int(RDPDeviceRedirectionCapability.headerLength) <= cursor.remaining
            else {
                throw RDPDecodeError.invalidStaticVirtualChannelPDU
            }
            let body = try cursor.readData(count: Int(length) - Int(RDPDeviceRedirectionCapability.headerLength))
            try validateCapability(type: type, length: length, version: version, body: body)
            capabilities.append(Capability(type: type, version: version))
        }
        guard cursor.remaining == 0 else {
            throw RDPDecodeError.invalidStaticVirtualChannelPDU
        }

        return RDPDeviceRedirectionServerCapabilities(capabilities: capabilities)
    }

    private static func validateCapability(
        type: UInt16,
        length: UInt16,
        version: UInt32,
        body: Data
    ) throws {
        switch type {
        case RDPDeviceRedirectionCapability.generalType:
            try validateGeneralCapability(length: length, version: version, body: body)
        case RDPDeviceRedirectionCapability.printerType,
             RDPDeviceRedirectionCapability.portType,
             RDPDeviceRedirectionCapability.smartCardType,
             RDPDeviceRedirectionCapability.driveType:
            guard length >= RDPDeviceRedirectionCapability.headerLength else {
                throw RDPDecodeError.invalidStaticVirtualChannelPDU
            }
        default:
            guard length >= RDPDeviceRedirectionCapability.headerLength else {
                throw RDPDecodeError.invalidStaticVirtualChannelPDU
            }
        }
    }

    private static func validateGeneralCapability(
        length: UInt16,
        version: UInt32,
        body: Data
    ) throws {
        let minimumLength: UInt16
        switch version {
        case RDPDeviceRedirectionCapability.generalVersion1:
            minimumLength = RDPDeviceRedirectionCapability.generalVersion1Length
        case RDPDeviceRedirectionCapability.generalVersion2:
            minimumLength = RDPDeviceRedirectionCapability.generalLength
        default:
            throw RDPDecodeError.invalidStaticVirtualChannelPDU
        }
        guard length >= minimumLength,
              body.count == Int(length) - Int(RDPDeviceRedirectionCapability.headerLength)
        else {
            throw RDPDecodeError.invalidStaticVirtualChannelPDU
        }

        var cursor = ByteCursor(body)
        _ = try cursor.readLittleEndianUInt32()
        _ = try cursor.readLittleEndianUInt32()
        let protocolMajorVersion = try cursor.readLittleEndianUInt16()
        let protocolMinorVersion = try cursor.readLittleEndianUInt16()
        _ = try cursor.readLittleEndianUInt32()
        _ = try cursor.readLittleEndianUInt32()
        _ = try cursor.readLittleEndianUInt32()
        _ = try cursor.readLittleEndianUInt32()
        _ = try cursor.readLittleEndianUInt32()
        if version == RDPDeviceRedirectionCapability.generalVersion2 {
            _ = try cursor.readLittleEndianUInt32()
        }

        guard protocolMajorVersion == RDPDeviceRedirectionVersion.major,
              protocolMinorVersion >= RDPDeviceRedirectionVersion.minorRDP5
        else {
            throw RDPDecodeError.invalidStaticVirtualChannelPDU
        }
    }
}

public struct RDPDeviceRedirectionAnnouncedDrive: Equatable, Sendable {
    public static let filesystemDeviceType: UInt32 = 0x0000_0008
    public var deviceID: UInt32
    public var preferredDosName: String
    public var deviceData: Data

    public init(deviceID: UInt32 = 1, preferredDosName: String = "AETHER", deviceData: Data = Data()) {
        self.deviceID = deviceID
        self.preferredDosName = preferredDosName
        self.deviceData = deviceData
    }

    public func encoded() -> Data {
        var data = Data()
        data.appendLittleEndianUInt32(Self.filesystemDeviceType)
        data.appendLittleEndianUInt32(deviceID)
        var dosBytes = Array(preferredDosName.utf8.prefix(7))
        while dosBytes.count < 8 {
            dosBytes.append(0)
        }
        data.append(contentsOf: dosBytes)
        data.appendLittleEndianUInt32(UInt32(deviceData.count))
        data.append(deviceData)
        return data
    }
}

struct RDPDeviceRedirectionDeviceListAnnounce: Equatable, Sendable {
    var drives: [RDPDeviceRedirectionAnnouncedDrive] = []

    func encoded() -> Data {
        var payload = Data()
        payload.appendLittleEndianUInt32(UInt32(drives.count))
        for drive in drives {
            payload.append(drive.encoded())
        }
        return RDPDeviceRedirectionPDU(
            header: RDPDeviceRedirectionHeader(packetID: RDPDeviceRedirectionPacketID.deviceListAnnounce),
            payload: payload
        ).encoded()
    }
}

/// Sandboxed local directory provider for RDPDR filesystem redirection (supports read-only and read-write modes).
public final class RDPSharedDirectoryDrive: @unchecked Sendable {
    public enum CreateDisposition: UInt32, Sendable {
        case supersede = 0x0000_0000
        case open = 0x0000_0001
        case create = 0x0000_0002
        case openIf = 0x0000_0003
        case overwrite = 0x0000_0004
        case overwriteIf = 0x0000_0005
    }

    public struct CreateResponse: Equatable, Sendable {
        public let completionID: UInt32
        public let ioStatus: UInt32
        public let fileID: UInt32
        public let information: UInt8
    }

    public struct ReadResponse: Equatable, Sendable {
        public let completionID: UInt32
        public let ioStatus: UInt32
        public let data: Data
    }

    public struct WriteResponse: Equatable, Sendable {
        public let completionID: UInt32
        public let ioStatus: UInt32
        public let bytesWritten: UInt32
    }

    public struct CloseResponse: Equatable, Sendable {
        public let completionID: UInt32
        public let ioStatus: UInt32
    }

    public struct StatusResponse: Equatable, Sendable {
        public let completionID: UInt32
        public let ioStatus: UInt32
    }

    public struct QueryInformationResponse: Equatable, Sendable {
        public let completionID: UInt32
        public let ioStatus: UInt32
        public let isDirectory: Bool
        public let fileSize: UInt64
    }

    public struct DirectoryEntry: Equatable, Sendable {
        public let name: String
        public let isDirectory: Bool
        public let fileSize: UInt64
    }

    public struct QueryDirectoryResponse: Equatable, Sendable {
        public let completionID: UInt32
        public let ioStatus: UInt32
        public let entries: [DirectoryEntry]
    }

    public static let maximumOpenHandles = 4096

    public let deviceID: UInt32
    public let rootDirectory: URL
    public let isReadOnly: Bool
    private let lock = NSLock()
    private var nextFileID: UInt32 = 1
    private var openFiles: [UInt32: URL] = [:]
    private var deleteOnCloseFileIDs: Set<UInt32> = []
    private var directoryEnumerations: [UInt32: (entries: [DirectoryEntry], cursor: Int)] = [:]

    public init(deviceID: UInt32 = 1, rootDirectory: URL, isReadOnly: Bool = false) {
        self.deviceID = deviceID
        self.rootDirectory = rootDirectory.standardizedFileURL.resolvingSymlinksInPath()
        self.isReadOnly = isReadOnly
    }

    public var openHandleCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return openFiles.count
    }

    public func closeAllHandles() {
        lock.lock()
        openFiles.removeAll(keepingCapacity: false)
        deleteOnCloseFileIDs.removeAll(keepingCapacity: false)
        directoryEnumerations.removeAll(keepingCapacity: false)
        lock.unlock()
    }

    private func resolveSandboxedURL(for remotePath: String) -> URL? {
        guard !remotePath.contains("\0") else { return nil }
        let normalized = remotePath.replacingOccurrences(of: "\\", with: "/")
        let components = normalized.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        for comp in components {
            if comp == "." || comp == ".." { return nil }
        }
        var target = rootDirectory
        for comp in components {
            target.appendPathComponent(comp)
            var st = stat()
            if lstat(target.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
                return nil
            }
        }
        let resolved = target.standardizedFileURL.resolvingSymlinksInPath()
        let rootPath = rootDirectory.path.hasSuffix("/") ? rootDirectory.path : rootDirectory.path + "/"
        guard resolved.path == rootDirectory.path || resolved.path.hasPrefix(rootPath) else {
            return nil
        }
        return resolved
    }

    public func handleCreate(
        completionID: UInt32,
        path: String,
        createDisposition: CreateDisposition = .open,
        createDirectory: Bool = false
    ) -> CreateResponse {
        handleCreate(
            completionID: completionID,
            path: path,
            desiredAccess: 0,
            createDisposition: createDisposition,
            createOptions: createDirectory ? 0x0000_0001 : 0
        )
    }

    func handleCreate(
        completionID: UInt32,
        path: String,
        desiredAccess: UInt32,
        createDisposition: CreateDisposition,
        createOptions: UInt32
    ) -> CreateResponse {
        let createDirectory = (createOptions & 0x0000_0001) != 0 // FILE_DIRECTORY_FILE
        let nonDirectoryOnly = (createOptions & 0x0000_0040) != 0 // FILE_NON_DIRECTORY_FILE
        let deleteOnClose = (createOptions & 0x0000_1000) != 0 // FILE_DELETE_ON_CLOSE
        let writeAccessMask: UInt32 = 0x0000_0002 // FILE_WRITE_DATA
            | 0x0000_0004 // FILE_APPEND_DATA
            | 0x0000_0010 // FILE_WRITE_EA
            | 0x0000_0100 // FILE_WRITE_ATTRIBUTES
            | 0x0001_0000 // DELETE
            | 0x0004_0000 // WRITE_DAC
            | 0x0008_0000 // WRITE_OWNER
            | 0x1000_0000 // GENERIC_ALL
            | 0x4000_0000 // GENERIC_WRITE

        if isReadOnly && ((desiredAccess & writeAccessMask) != 0 || deleteOnClose) {
            return CreateResponse(completionID: completionID, ioStatus: 0xC000_0022, fileID: 0, information: 0)
        }

        guard let url = resolveSandboxedURL(for: path) else {
            return CreateResponse(completionID: completionID, ioStatus: 0xC000_0022, fileID: 0, information: 0)
        }
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        if exists {
            if isDir.boolValue && nonDirectoryOnly {
                return CreateResponse(completionID: completionID, ioStatus: 0xC000_00BA, fileID: 0, information: 0)
            }
            if !isDir.boolValue && createDirectory {
                return CreateResponse(completionID: completionID, ioStatus: 0xC000_0103, fileID: 0, information: 0)
            }
        }

        let infoByte: UInt8
        switch createDisposition {
        case .open:
            guard exists else {
                return CreateResponse(completionID: completionID, ioStatus: 0xC000_000F, fileID: 0, information: 0)
            }
            infoByte = 0x01 // FILE_OPENED
        case .create:
            guard !isReadOnly else {
                return CreateResponse(completionID: completionID, ioStatus: 0xC000_0022, fileID: 0, information: 0)
            }
            guard !exists else {
                return CreateResponse(completionID: completionID, ioStatus: 0xC000_0035, fileID: 0, information: 0)
            }
            do {
                if createDirectory {
                    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                } else {
                    try Data().write(to: url)
                }
            } catch {
                return CreateResponse(completionID: completionID, ioStatus: 0xC000_0001, fileID: 0, information: 0)
            }
            infoByte = 0x02 // FILE_CREATED
        case .openIf:
            if exists {
                infoByte = 0x01 // FILE_OPENED
            } else {
                guard !isReadOnly else {
                    return CreateResponse(completionID: completionID, ioStatus: 0xC000_0022, fileID: 0, information: 0)
                }
                do {
                    if createDirectory {
                        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                    } else {
                        try Data().write(to: url)
                    }
                } catch {
                    return CreateResponse(completionID: completionID, ioStatus: 0xC000_0001, fileID: 0, information: 0)
                }
                infoByte = 0x02 // FILE_CREATED
            }
        case .overwrite:
            guard !isReadOnly else {
                return CreateResponse(completionID: completionID, ioStatus: 0xC000_0022, fileID: 0, information: 0)
            }
            guard exists, !isDir.boolValue else {
                return CreateResponse(completionID: completionID, ioStatus: 0xC000_000F, fileID: 0, information: 0)
            }
            do {
                try Data().write(to: url)
            } catch {
                return CreateResponse(completionID: completionID, ioStatus: 0xC000_0001, fileID: 0, information: 0)
            }
            infoByte = 0x03 // FILE_OVERWRITTEN
        case .overwriteIf, .supersede:
            guard !isReadOnly else {
                return CreateResponse(completionID: completionID, ioStatus: 0xC000_0022, fileID: 0, information: 0)
            }
            guard !isDir.boolValue else {
                return CreateResponse(completionID: completionID, ioStatus: 0xC000_0022, fileID: 0, information: 0)
            }
            do {
                try Data().write(to: url)
            } catch {
                return CreateResponse(completionID: completionID, ioStatus: 0xC000_0001, fileID: 0, information: 0)
            }
            infoByte = exists ? (createDisposition == .supersede ? 0x00 : 0x03) : 0x02
        }

        lock.lock()
        guard openFiles.count < Self.maximumOpenHandles else {
            lock.unlock()
            return CreateResponse(completionID: completionID, ioStatus: 0xC000_009A, fileID: 0, information: 0)
        }
        var allocatedID = nextFileID
        while openFiles[allocatedID] != nil {
            allocatedID = allocatedID == UInt32.max ? 1 : allocatedID + 1
        }
        nextFileID = allocatedID == UInt32.max ? 1 : allocatedID + 1
        openFiles[allocatedID] = url
        if deleteOnClose && !isReadOnly && url.path != rootDirectory.path {
            deleteOnCloseFileIDs.insert(allocatedID)
        }
        lock.unlock()
        return CreateResponse(completionID: completionID, ioStatus: 0x0000_0000, fileID: allocatedID, information: infoByte)
    }

    public func handleRead(completionID: UInt32, fileID: UInt32, length: UInt32, offset: UInt64) -> ReadResponse {
        lock.lock()
        let fileURL = openFiles[fileID]
        lock.unlock()
        guard let fileURL else {
            return ReadResponse(completionID: completionID, ioStatus: 0xC000_0008, data: Data())
        }
        do {
            let handle = try FileHandle(forReadingFrom: fileURL)
            defer { try? handle.close() }
            try handle.seek(toOffset: offset)
            let chunk = try handle.read(upToCount: Int(min(length, 4 * 1024 * 1024))) ?? Data()
            return ReadResponse(completionID: completionID, ioStatus: 0x0000_0000, data: chunk)
        } catch {
            return ReadResponse(completionID: completionID, ioStatus: 0xC000_0001, data: Data())
        }
    }

    public func handleWrite(completionID: UInt32, fileID: UInt32, offset: UInt64, data: Data) -> WriteResponse {
        guard !isReadOnly else {
            return WriteResponse(completionID: completionID, ioStatus: 0xC000_0022, bytesWritten: 0)
        }
        lock.lock()
        let fileURL = openFiles[fileID]
        lock.unlock()
        guard let fileURL else {
            return WriteResponse(completionID: completionID, ioStatus: 0xC000_0008, bytesWritten: 0)
        }
        do {
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }
            try handle.seek(toOffset: offset)
            try handle.write(contentsOf: data)
            return WriteResponse(completionID: completionID, ioStatus: 0x0000_0000, bytesWritten: UInt32(data.count))
        } catch {
            return WriteResponse(completionID: completionID, ioStatus: 0xC000_0001, bytesWritten: 0)
        }
    }

    public func handleSetEndOfFile(completionID: UInt32, fileID: UInt32, size: UInt64) -> StatusResponse {
        guard !isReadOnly else {
            return StatusResponse(completionID: completionID, ioStatus: 0xC000_0022)
        }
        lock.lock()
        let fileURL = openFiles[fileID]
        lock.unlock()
        guard let fileURL else {
            return StatusResponse(completionID: completionID, ioStatus: 0xC000_0008)
        }
        do {
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }
            try handle.truncate(atOffset: size)
            return StatusResponse(completionID: completionID, ioStatus: 0x0000_0000)
        } catch {
            return StatusResponse(completionID: completionID, ioStatus: 0xC000_0001)
        }
    }

    public func handleRename(
        completionID: UInt32,
        fileID: UInt32,
        newPath: String,
        replaceIfExists: Bool = false
    ) -> StatusResponse {
        guard !isReadOnly else {
            return StatusResponse(completionID: completionID, ioStatus: 0xC000_0022)
        }
        guard let destinationURL = resolveSandboxedURL(for: newPath),
              destinationURL.path != rootDirectory.path else {
            return StatusResponse(completionID: completionID, ioStatus: 0xC000_0022)
        }
        lock.lock()
        let sourceURL = openFiles[fileID]
        lock.unlock()
        guard let sourceURL, sourceURL.path != rootDirectory.path else {
            return StatusResponse(completionID: completionID, ioStatus: 0xC000_0008)
        }
        do {
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                guard replaceIfExists else {
                    return StatusResponse(completionID: completionID, ioStatus: 0xC000_0035)
                }
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: sourceURL, to: destinationURL)
            lock.lock()
            openFiles[fileID] = destinationURL
            lock.unlock()
            return StatusResponse(completionID: completionID, ioStatus: 0x0000_0000)
        } catch {
            return StatusResponse(completionID: completionID, ioStatus: 0xC000_0001)
        }
    }

    public func handleDelete(completionID: UInt32, fileID: UInt32) -> StatusResponse {
        guard !isReadOnly else {
            return StatusResponse(completionID: completionID, ioStatus: 0xC000_0022)
        }
        lock.lock()
        let fileURL = openFiles[fileID]
        lock.unlock()
        guard let fileURL, fileURL.path != rootDirectory.path else {
            return StatusResponse(completionID: completionID, ioStatus: 0xC000_0022)
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDir) else {
            return StatusResponse(completionID: completionID, ioStatus: 0xC000_000F)
        }
        if isDir.boolValue {
            if rmdir(fileURL.path) == 0 {
                lock.lock()
                openFiles.removeValue(forKey: fileID)
                deleteOnCloseFileIDs.remove(fileID)
                directoryEnumerations.removeValue(forKey: fileID)
                lock.unlock()
                return StatusResponse(completionID: completionID, ioStatus: 0x0000_0000)
            }
            if errno == ENOTEMPTY || errno == EEXIST {
                return StatusResponse(completionID: completionID, ioStatus: 0xC000_0101)
            }
            return StatusResponse(completionID: completionID, ioStatus: 0xC000_0001)
        }
        do {
            try FileManager.default.removeItem(at: fileURL)
            lock.lock()
            openFiles.removeValue(forKey: fileID)
            deleteOnCloseFileIDs.remove(fileID)
            lock.unlock()
            return StatusResponse(completionID: completionID, ioStatus: 0x0000_0000)
        } catch {
            return StatusResponse(completionID: completionID, ioStatus: 0xC000_0001)
        }
    }

    func setDeleteOnClose(completionID: UInt32, fileID: UInt32, deleteFile: Bool) -> StatusResponse {
        guard !isReadOnly else {
            return StatusResponse(completionID: completionID, ioStatus: 0xC000_0022)
        }
        lock.lock()
        let fileURL = openFiles[fileID]
        lock.unlock()
        guard let fileURL else {
            return StatusResponse(completionID: completionID, ioStatus: 0xC000_0008)
        }
        guard fileURL.path != rootDirectory.path else {
            return StatusResponse(completionID: completionID, ioStatus: 0xC000_0022)
        }
        if deleteFile {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDir), isDir.boolValue {
                let contents = (try? FileManager.default.contentsOfDirectory(atPath: fileURL.path)) ?? []
                if !contents.isEmpty {
                    return StatusResponse(completionID: completionID, ioStatus: 0xC000_0101) // STATUS_DIRECTORY_NOT_EMPTY
                }
            }
            lock.lock()
            deleteOnCloseFileIDs.insert(fileID)
            lock.unlock()
        } else {
            lock.lock()
            deleteOnCloseFileIDs.remove(fileID)
            lock.unlock()
        }
        return StatusResponse(completionID: completionID, ioStatus: 0x0000_0000)
    }

    public func handleClose(completionID: UInt32, fileID: UInt32) -> CloseResponse {
        lock.lock()
        let removed = openFiles.removeValue(forKey: fileID)
        let shouldDelete = deleteOnCloseFileIDs.remove(fileID) != nil
        directoryEnumerations.removeValue(forKey: fileID)
        lock.unlock()
        guard let removed else {
            return CloseResponse(completionID: completionID, ioStatus: 0xC000_0008)
        }
        if shouldDelete && !isReadOnly && removed.path != rootDirectory.path {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: removed.path, isDirectory: &isDir) {
                if isDir.boolValue {
                    _ = rmdir(removed.path)
                } else {
                    try? FileManager.default.removeItem(at: removed)
                }
            }
        }
        return CloseResponse(completionID: completionID, ioStatus: 0x0000_0000)
    }

    public func handleQueryInformation(completionID: UInt32, fileID: UInt32) -> QueryInformationResponse {
        lock.lock()
        let url = openFiles[fileID]
        lock.unlock()
        guard let url else {
            return QueryInformationResponse(completionID: completionID, ioStatus: 0xC000_0008, isDirectory: false, fileSize: 0)
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return QueryInformationResponse(completionID: completionID, ioStatus: 0xC000_000F, isDirectory: false, fileSize: 0)
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
        return QueryInformationResponse(
            completionID: completionID,
            ioStatus: 0x0000_0000,
            isDirectory: isDir.boolValue,
            fileSize: isDir.boolValue ? 0 : size
        )
    }

    struct FileMetadata {
        let isDirectory: Bool
        let fileSize: UInt64
        let creationDate: Date?
        let accessDate: Date?
        let modificationDate: Date?
        let fileNumber: UInt64
        let deletePending: Bool
        let relativeWindowsPath: String
    }

    func queryFileMetadata(fileID: UInt32) -> (ioStatus: UInt32, metadata: FileMetadata?) {
        lock.lock()
        let url = openFiles[fileID]
        let deletePending = deleteOnCloseFileIDs.contains(fileID)
        lock.unlock()
        guard let url else {
            return (0xC000_0008, nil)
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return (0xC000_000F, nil)
        }
        let values = try? url.resourceValues(forKeys: [
            .fileSizeKey,
            .creationDateKey,
            .contentAccessDateKey,
            .contentModificationDateKey,
            .fileResourceIdentifierKey
        ])
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.uint64Value ?? UInt64(max(0, values?.fileSize ?? 0))
        let fileNumber = (attrs?[.systemFileNumber] as? NSNumber)?.uint64Value ?? UInt64(fileID)
        let rootPath = rootDirectory.path.hasSuffix("/") ? rootDirectory.path : rootDirectory.path + "/"
        let relative: String
        if url.path == rootDirectory.path {
            relative = "\\"
        } else if url.path.hasPrefix(rootPath) {
            relative = "\\" + String(url.path.dropFirst(rootPath.count)).replacingOccurrences(of: "/", with: "\\")
        } else {
            relative = "\\" + url.lastPathComponent
        }
        return (
            0x0000_0000,
            FileMetadata(
                isDirectory: isDir.boolValue,
                fileSize: isDir.boolValue ? 0 : size,
                creationDate: values?.creationDate ?? (attrs?[.creationDate] as? Date),
                accessDate: values?.contentAccessDate ?? (attrs?[.modificationDate] as? Date),
                modificationDate: values?.contentModificationDate ?? (attrs?[.modificationDate] as? Date),
                fileNumber: fileNumber,
                deletePending: deletePending,
                relativeWindowsPath: relative
            )
        )
    }

    func updateModificationDate(fileID: UInt32, date: Date) -> UInt32 {
        guard !isReadOnly else { return 0xC000_0022 }
        lock.lock()
        let url = openFiles[fileID]
        lock.unlock()
        guard let url else { return 0xC000_0008 }
        do {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
            return 0x0000_0000
        } catch {
            return 0xC000_0001
        }
    }

    struct DirectoryEntryMetadata {
        let entry: DirectoryEntry
        let creationDate: Date?
        let accessDate: Date?
        let modificationDate: Date?
        let fileNumber: UInt64
    }

    func nextDirectoryEntry(
        completionID: UInt32,
        fileID: UInt32,
        pattern: String,
        initialQuery: Bool
    ) -> (ioStatus: UInt32, entry: DirectoryEntryMetadata?) {
        if initialQuery {
            let listing = handleQueryDirectory(completionID: completionID, fileID: fileID, pattern: pattern)
            guard listing.ioStatus == 0 else {
                return (listing.ioStatus, nil)
            }
            guard let first = listing.entries.first else {
                lock.lock()
                directoryEnumerations.removeValue(forKey: fileID)
                lock.unlock()
                return (0xC000_000F, nil) // STATUS_NO_SUCH_FILE
            }
            lock.lock()
            directoryEnumerations[fileID] = (entries: listing.entries, cursor: 1)
            let dirURL = openFiles[fileID]
            lock.unlock()
            return (0x0000_0000, enrichDirectoryEntry(first, in: dirURL, fallbackID: 1))
        }

        lock.lock()
        guard let dirURL = openFiles[fileID] else {
            lock.unlock()
            return (0xC000_0008, nil)
        }
        guard var state = directoryEnumerations[fileID], state.cursor < state.entries.count else {
            directoryEnumerations.removeValue(forKey: fileID)
            lock.unlock()
            return (0x8000_0006, nil) // STATUS_NO_MORE_FILES
        }
        let next = state.entries[state.cursor]
        state.cursor += 1
        directoryEnumerations[fileID] = state
        let index = UInt64(state.cursor)
        lock.unlock()
        return (0x0000_0000, enrichDirectoryEntry(next, in: dirURL, fallbackID: index))
    }

    private func enrichDirectoryEntry(
        _ entry: DirectoryEntry,
        in dirURL: URL?,
        fallbackID: UInt64
    ) -> DirectoryEntryMetadata {
        guard let itemURL = dirURL?.appendingPathComponent(entry.name) else {
            return DirectoryEntryMetadata(
                entry: entry,
                creationDate: nil,
                accessDate: nil,
                modificationDate: nil,
                fileNumber: fallbackID
            )
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: itemURL.path)
        return DirectoryEntryMetadata(
            entry: entry,
            creationDate: attrs?[.creationDate] as? Date,
            accessDate: attrs?[.modificationDate] as? Date,
            modificationDate: attrs?[.modificationDate] as? Date,
            fileNumber: (attrs?[.systemFileNumber] as? NSNumber)?.uint64Value ?? fallbackID
        )
    }

    func volumeSizes() -> (totalBytes: Int64, availableBytes: Int64) {
        let attrs = try? FileManager.default.attributesOfFileSystem(forPath: rootDirectory.path)
        let total = (attrs?[.systemSize] as? NSNumber)?.int64Value ?? (10 * 1024 * 1024 * 1024)
        let free = (attrs?[.systemFreeSize] as? NSNumber)?.int64Value ?? (5 * 1024 * 1024 * 1024)
        return (totalBytes: max(4096, total), availableBytes: max(0, free))
    }

    public func handleQueryDirectory(completionID: UInt32, fileID: UInt32, pattern: String = "*") -> QueryDirectoryResponse {
        lock.lock()
        let dirURL = openFiles[fileID]
        lock.unlock()
        guard let dirURL else {
            return QueryDirectoryResponse(completionID: completionID, ioStatus: 0xC000_0008, entries: [])
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dirURL.path, isDirectory: &isDir), isDir.boolValue else {
            return QueryDirectoryResponse(completionID: completionID, ioStatus: 0xC000_0103, entries: [])
        }
        guard let itemURLs = try? FileManager.default.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return QueryDirectoryResponse(completionID: completionID, ioStatus: 0xC000_0001, entries: [])
        }

        let normalizedPattern = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        var results: [DirectoryEntry] = []
        for itemURL in itemURLs {
            let name = itemURL.lastPathComponent
            if !Self.matchesWildcard(name: name, pattern: normalizedPattern) {
                continue
            }
            let values = try? itemURL.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            let itemIsDir = values?.isDirectory ?? false
            let itemSize = UInt64(max(0, values?.fileSize ?? 0))
            results.append(DirectoryEntry(name: name, isDirectory: itemIsDir, fileSize: itemIsDir ? 0 : itemSize))
        }
        results.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return QueryDirectoryResponse(completionID: completionID, ioStatus: 0x0000_0000, entries: results)
    }

    private static func matchesWildcard(name: String, pattern: String) -> Bool {
        if pattern.isEmpty || pattern == "*" || pattern == "*.*" {
            return true
        }
        let nameChars = Array(name.lowercased())
        let patChars = Array(pattern.lowercased())
        var ni = 0
        var pi = 0
        var starIdx: Int?
        var matchIdx = 0
        while ni < nameChars.count {
            if pi < patChars.count && (patChars[pi] == "?" || patChars[pi] == nameChars[ni]) {
                ni += 1
                pi += 1
            } else if pi < patChars.count && patChars[pi] == "*" {
                starIdx = pi
                matchIdx = ni
                pi += 1
            } else if let s = starIdx {
                pi = s + 1
                matchIdx += 1
                ni = matchIdx
            } else {
                return false
            }
        }
        while pi < patChars.count && patChars[pi] == "*" {
            pi += 1
        }
        return pi == patChars.count
    }
}

private enum RDPDeviceRedirectionMajorFunction {
    static let create: UInt32 = 0x0000_0000
    static let close: UInt32 = 0x0000_0002
    static let read: UInt32 = 0x0000_0003
    static let write: UInt32 = 0x0000_0004
    static let queryInformation: UInt32 = 0x0000_0005
    static let setInformation: UInt32 = 0x0000_0006
    static let queryVolumeInformation: UInt32 = 0x0000_000A
    static let setVolumeInformation: UInt32 = 0x0000_000B
    static let directoryControl: UInt32 = 0x0000_000C
    static let deviceControl: UInt32 = 0x0000_000E
    static let lockControl: UInt32 = 0x0000_0011
}

private enum RDPDeviceRedirectionMinorFunction {
    static let queryDirectory: UInt32 = 0x0000_0001
    static let notifyChangeDirectory: UInt32 = 0x0000_0002
}

private enum RDPFileInformationClass {
    static let directoryInformation: UInt32 = 1
    static let fullDirectoryInformation: UInt32 = 2
    static let bothDirectoryInformation: UInt32 = 3
    static let basicInformation: UInt32 = 4
    static let standardInformation: UInt32 = 5
    static let internalInformation: UInt32 = 6
    static let eaInformation: UInt32 = 7
    static let nameInformation: UInt32 = 9
    static let renameInformation: UInt32 = 10
    static let namesInformation: UInt32 = 12
    static let dispositionInformation: UInt32 = 13
    static let allocationInformation: UInt32 = 19
    static let endOfFileInformation: UInt32 = 20
    static let networkOpenInformation: UInt32 = 34
    static let attributeTagInformation: UInt32 = 35
    static let idBothDirectoryInformation: UInt32 = 37
    static let idFullDirectoryInformation: UInt32 = 38
    static let dispositionInformationEx: UInt32 = 64
}

private enum RDPFsInformationClass {
    static let volumeInformation: UInt32 = 1
    static let sizeInformation: UInt32 = 3
    static let deviceInformation: UInt32 = 4
    static let attributeInformation: UInt32 = 5
    static let fullSizeInformation: UInt32 = 7
}

struct RDPDeviceRedirectionIORequest: Equatable, Sendable {
    var deviceID: UInt32
    var fileID: UInt32
    var completionID: UInt32
    var majorFunction: UInt32
    var minorFunction: UInt32
    var payload: Data

    static func parse(from pdu: RDPDeviceRedirectionPDU) throws -> RDPDeviceRedirectionIORequest? {
        guard pdu.header.component == RDPDeviceRedirectionComponent.core,
              pdu.header.packetID == RDPDeviceRedirectionPacketID.deviceIORequest
        else {
            return nil
        }
        guard pdu.payload.count >= 20 else {
            throw RDPDecodeError.invalidStaticVirtualChannelPDU
        }
        var cursor = ByteCursor(pdu.payload)
        let deviceID = try cursor.readLittleEndianUInt32()
        let fileID = try cursor.readLittleEndianUInt32()
        let completionID = try cursor.readLittleEndianUInt32()
        let majorFunction = try cursor.readLittleEndianUInt32()
        let minorFunction = try cursor.readLittleEndianUInt32()
        return RDPDeviceRedirectionIORequest(
            deviceID: deviceID,
            fileID: fileID,
            completionID: completionID,
            majorFunction: majorFunction,
            minorFunction: minorFunction,
            payload: cursor.readRemainingData()
        )
    }
}

struct RDPDeviceRedirectionIOCompletion: Equatable, Sendable {
    var deviceID: UInt32
    var completionID: UInt32
    var ioStatus: UInt32
    var outputBuffer: Data

    func encoded() -> Data {
        var payload = Data()
        payload.appendLittleEndianUInt32(deviceID)
        payload.appendLittleEndianUInt32(completionID)
        payload.appendLittleEndianUInt32(ioStatus)
        payload.append(outputBuffer)
        return RDPDeviceRedirectionPDU(
            header: RDPDeviceRedirectionHeader(packetID: RDPDeviceRedirectionPacketID.deviceIOCompletion),
            payload: payload
        ).encoded()
    }
}

final class RDPDeviceRedirectionSession: @unchecked Sendable {
    let staticChannelID: UInt16
    private let userChannelID: UInt16
    private let channel: Channel
    private let computerName: String
    private let sharedDrive: RDPSharedDirectoryDrive?
    private let driveName: String
    private let maximumChunkByteCount: Int
    private let onDiagnostic: (@Sendable (String) -> Void)?
    private let lock = NSLock()
    private var minorVersion = RDPDeviceRedirectionVersion.minorRDP6
    private var announcedClientID: UInt32?
    private var hasReceivedUserLoggedOn = false
    private var hasAnnouncedDevices = false
    private var reassembler = RDPStaticVirtualChannelReassembler()

    init(
        userChannelID: UInt16,
        staticChannelID: UInt16,
        channel: Channel,
        computerName: String,
        sharedDrive: RDPSharedDirectoryDrive? = nil,
        driveName: String = "AETHER",
        maximumChunkByteCount: Int = RDPStaticVirtualChannelPDU.maximumPayloadByteCount,
        onDiagnostic: (@Sendable (String) -> Void)? = nil
    ) {
        self.userChannelID = userChannelID
        self.staticChannelID = staticChannelID
        self.channel = channel
        self.computerName = computerName
        self.sharedDrive = sharedDrive
        self.driveName = driveName
        self.maximumChunkByteCount = maximumChunkByteCount
        self.onDiagnostic = onDiagnostic
    }

    func closeAllHandles() {
        sharedDrive?.closeAllHandles()
    }

    func receivePacket(
        _ packet: Data,
        maximumChunkByteCount: Int? = nil
    ) throws -> (isForChannel: Bool, pdu: RDPDeviceRedirectionPDU?) {
        let effectiveChunkLimit = maximumChunkByteCount ?? self.maximumChunkByteCount
        guard let staticPDU = try RDPStaticVirtualChannelPDU.parseIfPresent(
            fromTPKT: packet,
            channelID: staticChannelID,
            maximumChunkByteCount: effectiveChunkLimit
        ) else {
            return (false, nil)
        }
        lock.lock()
        let completePDU: RDPStaticVirtualChannelPDU?
        do {
            completePDU = try reassembler.append(
                staticPDU,
                maximumChunkByteCount: effectiveChunkLimit
            )
            lock.unlock()
        } catch {
            lock.unlock()
            throw error
        }
        guard let completePDU else {
            return (true, nil)
        }
        let pdu = try RDPDeviceRedirectionPDU.parse(from: completePDU.payload)
        return (true, pdu)
    }

    func receive(_ pdu: RDPDeviceRedirectionPDU) throws {
        guard pdu.header.component == RDPDeviceRedirectionComponent.core else {
            return
        }

        switch pdu.header.packetID {
        case RDPDeviceRedirectionPacketID.serverAnnounce:
            guard let announce = try RDPDeviceRedirectionVersionAndID.parse(from: pdu) else {
                return
            }
            let clientID = announce.clientIDForReply {
                UInt32.random(in: UInt32.min ... UInt32.max)
            }
            lock.lock()
            minorVersion = min(RDPDeviceRedirectionVersion.minorRDP6, announce.minor)
            announcedClientID = clientID
            lock.unlock()
            onDiagnostic?("RDPDR serverAnnounce major=\(announce.major) minor=0x\(String(format: "%04x", announce.minor)) clientID=0x\(String(format: "%08x", clientID))")
            send(announce.clientAnnounceReplyEncoded(clientID: clientID))
            send(RDPDeviceRedirectionClientNameRequest(computerName: computerName).encoded())

        case RDPDeviceRedirectionPacketID.serverCapability:
            let caps = try RDPDeviceRedirectionServerCapabilities.parse(from: pdu)
            onDiagnostic?("RDPDR serverCapability count=\(caps?.capabilities.count ?? 0) includeDrive=\(sharedDrive != nil)")
            send(
                RDPDeviceRedirectionClientCapabilities(
                    minorVersion: currentMinorVersion(),
                    includeDriveCapability: sharedDrive != nil
                ).encoded()
            )

        case RDPDeviceRedirectionPacketID.clientIDConfirm:
            if let confirm = try RDPDeviceRedirectionVersionAndID.parse(from: pdu) {
                lock.lock()
                let clientIDMatches = confirm.clientID == announcedClientID
                if clientIDMatches {
                    minorVersion = confirm.minor
                }
                let shouldAnnounce = clientIDMatches && !hasAnnouncedDevices
                    && (confirm.minor <= RDPDeviceRedirectionVersion.minorRDP51 || hasReceivedUserLoggedOn)
                if shouldAnnounce {
                    hasAnnouncedDevices = true
                }
                lock.unlock()
                onDiagnostic?("RDPDR clientIDConfirm minor=0x\(String(format: "%04x", confirm.minor)) match=\(clientIDMatches) shouldAnnounce=\(shouldAnnounce)")
                guard clientIDMatches else {
                    throw RDPDecodeError.invalidStaticVirtualChannelPDU
                }
                if shouldAnnounce {
                    send(deviceListAnnouncePayload())
                }
            }

        case RDPDeviceRedirectionPacketID.userLoggedOn:
            guard pdu.payload.isEmpty else {
                throw RDPDecodeError.invalidStaticVirtualChannelPDU
            }
            lock.lock()
            hasReceivedUserLoggedOn = true
            hasAnnouncedDevices = true
            lock.unlock()
            onDiagnostic?("RDPDR userLoggedOn -> sending deviceListAnnounce (drive=\(sharedDrive != nil ? driveName : "none"))")
            send(deviceListAnnouncePayload())

        case RDPDeviceRedirectionPacketID.deviceReply:
            if pdu.payload.count >= 8 {
                var cursor = ByteCursor(pdu.payload)
                let devID = try? cursor.readLittleEndianUInt32()
                let resultCode = try? cursor.readLittleEndianUInt32()
                onDiagnostic?("RDPDR deviceReply deviceID=\(devID ?? 0) resultCode=0x\(String(format: "%08x", resultCode ?? 0))")
            }
            return

        case RDPDeviceRedirectionPacketID.deviceIORequest:
            guard let request = try RDPDeviceRedirectionIORequest.parse(from: pdu) else {
                return
            }
            let completion = handleIORequest(request)
            send(completion.encoded())

        default:
            onDiagnostic?("RDPDR unhandled packetID=0x\(String(format: "%04x", pdu.header.packetID)) len=\(pdu.payload.count)")
            return
        }
    }

    private func deviceListAnnouncePayload() -> Data {
        let driveData = Data((driveName + "\0").utf8)
        let drives = sharedDrive.map {
            [RDPDeviceRedirectionAnnouncedDrive(deviceID: $0.deviceID, preferredDosName: driveName, deviceData: driveData)]
        } ?? []
        return RDPDeviceRedirectionDeviceListAnnounce(drives: drives).encoded()
    }

    func handleIORequest(_ request: RDPDeviceRedirectionIORequest) -> RDPDeviceRedirectionIOCompletion {
        guard let drive = sharedDrive, request.deviceID == drive.deviceID else {
            onDiagnostic?("RDPDR IO major=0x\(String(format: "%x", request.majorFunction)) minor=0x\(String(format: "%x", request.minorFunction)) dev=\(request.deviceID) -> STATUS_NO_SUCH_DEVICE")
            return RDPDeviceRedirectionIOCompletion(
                deviceID: request.deviceID,
                completionID: request.completionID,
                ioStatus: 0xC000_000E, // STATUS_NO_SUCH_DEVICE
                outputBuffer: Data(repeating: 0, count: 5)
            )
        }

        let completion: RDPDeviceRedirectionIOCompletion
        switch request.majorFunction {
        case RDPDeviceRedirectionMajorFunction.create:
            completion = handleCreateRequest(request, drive: drive)
        case RDPDeviceRedirectionMajorFunction.close:
            let resp = drive.handleClose(completionID: request.completionID, fileID: request.fileID)
            completion = RDPDeviceRedirectionIOCompletion(
                deviceID: request.deviceID,
                completionID: request.completionID,
                ioStatus: resp.ioStatus,
                outputBuffer: Data(repeating: 0, count: 5)
            )
        case RDPDeviceRedirectionMajorFunction.read:
            completion = handleReadRequest(request, drive: drive)
        case RDPDeviceRedirectionMajorFunction.write:
            completion = handleWriteRequest(request, drive: drive)
        case RDPDeviceRedirectionMajorFunction.queryInformation:
            completion = handleQueryInformationRequest(request, drive: drive)
        case RDPDeviceRedirectionMajorFunction.setInformation:
            completion = handleSetInformationRequest(request, drive: drive)
        case RDPDeviceRedirectionMajorFunction.queryVolumeInformation:
            completion = handleQueryVolumeInformationRequest(request, drive: drive)
        case RDPDeviceRedirectionMajorFunction.setVolumeInformation:
            completion = setInfoCompletion(
                deviceID: request.deviceID,
                completionID: request.completionID,
                ioStatus: drive.isReadOnly ? 0xC000_0022 : 0xC000_00BB,
                length: 0
            )
        case RDPDeviceRedirectionMajorFunction.directoryControl:
            completion = handleDirectoryControlRequest(request, drive: drive)
        case RDPDeviceRedirectionMajorFunction.deviceControl:
            completion = lengthPrefixedCompletion(
                deviceID: request.deviceID,
                completionID: request.completionID,
                ioStatus: 0xC000_0010, // STATUS_INVALID_DEVICE_REQUEST
                buffer: Data()
            )
        case RDPDeviceRedirectionMajorFunction.lockControl:
            completion = RDPDeviceRedirectionIOCompletion(
                deviceID: request.deviceID,
                completionID: request.completionID,
                ioStatus: 0x0000_0000,
                outputBuffer: Data(repeating: 0, count: 5)
            )
        default:
            completion = RDPDeviceRedirectionIOCompletion(
                deviceID: request.deviceID,
                completionID: request.completionID,
                ioStatus: 0xC000_00BB, // STATUS_NOT_SUPPORTED
                outputBuffer: Data(repeating: 0, count: 5)
            )
        }
        let infoClassTag: String
        if request.payload.count >= 4,
           request.majorFunction == RDPDeviceRedirectionMajorFunction.queryInformation
            || request.majorFunction == RDPDeviceRedirectionMajorFunction.setInformation
            || request.majorFunction == RDPDeviceRedirectionMajorFunction.queryVolumeInformation
            || request.majorFunction == RDPDeviceRedirectionMajorFunction.directoryControl {
            var infoCursor = ByteCursor(request.payload)
            let infoVal = (try? infoCursor.readLittleEndianUInt32()) ?? 0
            infoClassTag = " info=0x\(String(format: "%x", infoVal))"
        } else {
            infoClassTag = ""
        }
        onDiagnostic?("RDPDR IO major=0x\(String(format: "%x", request.majorFunction)) minor=0x\(String(format: "%x", request.minorFunction)) file=\(request.fileID)\(infoClassTag) -> status=0x\(String(format: "%08x", completion.ioStatus)) out=\(completion.outputBuffer.count)B")
        return completion
    }

    private func handleCreateRequest(
        _ request: RDPDeviceRedirectionIORequest,
        drive: RDPSharedDirectoryDrive
    ) -> RDPDeviceRedirectionIOCompletion {
        var cursor = ByteCursor(request.payload)
        guard cursor.remaining >= 32,
              let desiredAccess = try? cursor.readLittleEndianUInt32(),
              let _ = try? cursor.readLittleEndianUInt64(), // allocationSize
              let _ = try? cursor.readLittleEndianUInt32(), // fileAttributes
              let _ = try? cursor.readLittleEndianUInt32(), // sharedAccess
              let dispositionRaw = try? cursor.readLittleEndianUInt32(),
              let createOptions = try? cursor.readLittleEndianUInt32(),
              let pathLength = try? cursor.readLittleEndianUInt32(),
              cursor.remaining >= Int(pathLength),
              let pathData = try? cursor.readData(count: Int(pathLength))
        else {
            return RDPDeviceRedirectionIOCompletion(
                deviceID: request.deviceID,
                completionID: request.completionID,
                ioStatus: 0xC000_000D, // STATUS_INVALID_PARAMETER
                outputBuffer: Data(repeating: 0, count: 5)
            )
        }
        let disposition = RDPSharedDirectoryDrive.CreateDisposition(rawValue: dispositionRaw) ?? .open
        let path = decodeUTF16LE(pathData)
        let response = drive.handleCreate(
            completionID: request.completionID,
            path: path,
            desiredAccess: desiredAccess,
            createDisposition: disposition,
            createOptions: createOptions
        )
        var output = Data()
        output.appendLittleEndianUInt32(response.fileID)
        output.append(response.information)
        return RDPDeviceRedirectionIOCompletion(
            deviceID: request.deviceID,
            completionID: request.completionID,
            ioStatus: response.ioStatus,
            outputBuffer: output
        )
    }

    private func handleReadRequest(
        _ request: RDPDeviceRedirectionIORequest,
        drive: RDPSharedDirectoryDrive
    ) -> RDPDeviceRedirectionIOCompletion {
        var cursor = ByteCursor(request.payload)
        guard cursor.remaining >= 32,
              let length = try? cursor.readLittleEndianUInt32(),
              let offset = try? cursor.readLittleEndianUInt64()
        else {
            return lengthPrefixedCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: 0xC000_000D, buffer: Data())
        }
        let response = drive.handleRead(
            completionID: request.completionID,
            fileID: request.fileID,
            length: length,
            offset: offset
        )
        if response.ioStatus != 0 {
            return lengthPrefixedCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: response.ioStatus, buffer: Data())
        }
        if response.data.isEmpty && length > 0 {
            return lengthPrefixedCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: 0xC000_0011, buffer: Data())
        }
        return lengthPrefixedCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: 0x0000_0000, buffer: response.data)
    }

    private func handleWriteRequest(
        _ request: RDPDeviceRedirectionIORequest,
        drive: RDPSharedDirectoryDrive
    ) -> RDPDeviceRedirectionIOCompletion {
        var cursor = ByteCursor(request.payload)
        guard cursor.remaining >= 32,
              let length = try? cursor.readLittleEndianUInt32(),
              let offset = try? cursor.readLittleEndianUInt64(),
              let _ = try? cursor.readData(count: 20),
              cursor.remaining >= Int(length),
              let writeData = try? cursor.readData(count: Int(length))
        else {
            var out = Data()
            out.appendLittleEndianUInt32(0)
            out.append(0)
            return RDPDeviceRedirectionIOCompletion(
                deviceID: request.deviceID,
                completionID: request.completionID,
                ioStatus: 0xC000_000D,
                outputBuffer: out
            )
        }
        let response = drive.handleWrite(
            completionID: request.completionID,
            fileID: request.fileID,
            offset: offset,
            data: writeData
        )
        var out = Data()
        out.appendLittleEndianUInt32(response.bytesWritten)
        out.append(0)
        return RDPDeviceRedirectionIOCompletion(
            deviceID: request.deviceID,
            completionID: request.completionID,
            ioStatus: response.ioStatus,
            outputBuffer: out
        )
    }

    private func handleQueryInformationRequest(
        _ request: RDPDeviceRedirectionIORequest,
        drive: RDPSharedDirectoryDrive
    ) -> RDPDeviceRedirectionIOCompletion {
        var cursor = ByteCursor(request.payload)
        guard cursor.remaining >= 32,
              let infoClass = try? cursor.readLittleEndianUInt32(),
              let _ = try? cursor.readLittleEndianUInt32()
        else {
            return lengthPrefixedCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: 0xC000_000D, buffer: Data())
        }
        let query = drive.queryFileMetadata(fileID: request.fileID)
        guard query.ioStatus == 0, let meta = query.metadata else {
            return lengthPrefixedCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: query.ioStatus, buffer: Data())
        }
        let attributes = Self.fileAttributes(isDirectory: meta.isDirectory, isReadOnly: drive.isReadOnly)
        let allocationSize = meta.isDirectory ? 0 : ((meta.fileSize + 4095) / 4096) * 4096
        let cTime = windowsFileTime(from: meta.creationDate)
        let aTime = windowsFileTime(from: meta.accessDate)
        let mTime = windowsFileTime(from: meta.modificationDate)

        var buf = Data()
        switch infoClass {
        case RDPFileInformationClass.basicInformation:
            buf.appendLittleEndianUInt64(UInt64(bitPattern: cTime))
            buf.appendLittleEndianUInt64(UInt64(bitPattern: aTime))
            buf.appendLittleEndianUInt64(UInt64(bitPattern: mTime))
            buf.appendLittleEndianUInt64(UInt64(bitPattern: mTime))
            buf.appendLittleEndianUInt32(attributes)
        case RDPFileInformationClass.standardInformation:
            buf.appendLittleEndianUInt64(allocationSize)
            buf.appendLittleEndianUInt64(meta.fileSize)
            buf.appendLittleEndianUInt32(1)
            buf.append(meta.deletePending ? 1 : 0)
            buf.append(meta.isDirectory ? 1 : 0)
        case RDPFileInformationClass.internalInformation:
            buf.appendLittleEndianUInt64(meta.fileNumber)
        case RDPFileInformationClass.eaInformation:
            buf.appendLittleEndianUInt32(0)
        case RDPFileInformationClass.nameInformation:
            let pathBytes = utf16LE(meta.relativeWindowsPath)
            buf.appendLittleEndianUInt32(UInt32(pathBytes.count))
            buf.append(pathBytes)
        case RDPFileInformationClass.networkOpenInformation:
            buf.appendLittleEndianUInt64(UInt64(bitPattern: cTime))
            buf.appendLittleEndianUInt64(UInt64(bitPattern: aTime))
            buf.appendLittleEndianUInt64(UInt64(bitPattern: mTime))
            buf.appendLittleEndianUInt64(UInt64(bitPattern: mTime))
            buf.appendLittleEndianUInt64(allocationSize)
            buf.appendLittleEndianUInt64(meta.fileSize)
            buf.appendLittleEndianUInt32(attributes)
            buf.appendLittleEndianUInt32(0)
        case RDPFileInformationClass.attributeTagInformation:
            buf.appendLittleEndianUInt32(attributes)
            buf.appendLittleEndianUInt32(0)
        default:
            return lengthPrefixedCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: 0xC000_00BB, buffer: Data())
        }
        return lengthPrefixedCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: 0x0000_0000, buffer: buf)
    }

    private func handleSetInformationRequest(
        _ request: RDPDeviceRedirectionIORequest,
        drive: RDPSharedDirectoryDrive
    ) -> RDPDeviceRedirectionIOCompletion {
        var cursor = ByteCursor(request.payload)
        guard cursor.remaining >= 32,
              let infoClass = try? cursor.readLittleEndianUInt32(),
              let length = try? cursor.readLittleEndianUInt32(),
              let _ = try? cursor.readData(count: 24),
              cursor.remaining >= Int(length),
              let setBuffer = try? cursor.readData(count: Int(length))
        else {
            return setInfoCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: 0xC000_000D, length: 0)
        }
        guard !drive.isReadOnly else {
            return setInfoCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: 0xC000_0022, length: 0)
        }

        var bufCursor = ByteCursor(setBuffer)
        switch infoClass {
        case RDPFileInformationClass.basicInformation:
            guard bufCursor.remaining >= 36,
                  let _ = try? bufCursor.readLittleEndianUInt64(),
                  let _ = try? bufCursor.readLittleEndianUInt64(),
                  let lastWriteRaw = try? bufCursor.readLittleEndianUInt64()
            else {
                return setInfoCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: 0xC000_000D, length: 0)
            }
            let signedTime = Int64(bitPattern: lastWriteRaw)
            if signedTime > 0, let date = dateFromWindowsFileTime(signedTime) {
                let status = drive.updateModificationDate(fileID: request.fileID, date: date)
                return setInfoCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: status, length: status == 0 ? length : 0)
            }
            return setInfoCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: 0x0000_0000, length: length)

        case RDPFileInformationClass.renameInformation:
            guard bufCursor.remaining >= 6,
                  let replaceByte = try? bufCursor.readUInt8(),
                  let _ = try? bufCursor.readUInt8(),
                  let fileNameLength = try? bufCursor.readLittleEndianUInt32(),
                  bufCursor.remaining >= Int(fileNameLength),
                  let fileNameData = try? bufCursor.readData(count: Int(fileNameLength))
            else {
                return setInfoCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: 0xC000_000D, length: 0)
            }
            let newPath = decodeUTF16LE(fileNameData)
            let status = drive.handleRename(
                completionID: request.completionID,
                fileID: request.fileID,
                newPath: newPath,
                replaceIfExists: replaceByte != 0
            ).ioStatus
            return setInfoCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: status, length: status == 0 ? length : 0)

        case RDPFileInformationClass.dispositionInformation:
            let deleteByte = setBuffer.first ?? 1
            let status = drive.setDeleteOnClose(
                completionID: request.completionID,
                fileID: request.fileID,
                deleteFile: deleteByte != 0
            ).ioStatus
            return setInfoCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: status, length: status == 0 ? length : 0)

        case RDPFileInformationClass.dispositionInformationEx:
            guard bufCursor.remaining >= 4,
                  let flags = try? bufCursor.readLittleEndianUInt32()
            else {
                return setInfoCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: 0xC000_000D, length: 0)
            }
            let status = drive.setDeleteOnClose(
                completionID: request.completionID,
                fileID: request.fileID,
                deleteFile: (flags & 0x0000_0001) != 0
            ).ioStatus
            return setInfoCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: status, length: status == 0 ? length : 0)

        case RDPFileInformationClass.allocationInformation:
            return setInfoCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: 0x0000_0000, length: length)

        case RDPFileInformationClass.endOfFileInformation:
            guard bufCursor.remaining >= 8,
                  let newSize = try? bufCursor.readLittleEndianUInt64()
            else {
                return setInfoCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: 0xC000_000D, length: 0)
            }
            let status = drive.handleSetEndOfFile(
                completionID: request.completionID,
                fileID: request.fileID,
                size: newSize
            ).ioStatus
            return setInfoCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: status, length: status == 0 ? length : 0)

        default:
            return setInfoCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: 0xC000_00BB, length: 0)
        }
    }

    private func handleQueryVolumeInformationRequest(
        _ request: RDPDeviceRedirectionIORequest,
        drive: RDPSharedDirectoryDrive
    ) -> RDPDeviceRedirectionIOCompletion {
        var cursor = ByteCursor(request.payload)
        guard cursor.remaining >= 32,
              let fsInfoClass = try? cursor.readLittleEndianUInt32(),
              let _ = try? cursor.readLittleEndianUInt32()
        else {
            return lengthPrefixedCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: 0xC000_000D, buffer: Data())
        }

        let sizes = drive.volumeSizes()
        let sectorSize: Int64 = 512
        let sectorsPerCluster: Int64 = 8
        let clusterSize = sectorSize * sectorsPerCluster
        let totalUnits = UInt64(max(1, sizes.totalBytes / clusterSize))
        let availUnits = UInt64(max(0, sizes.availableBytes / clusterSize))

        var buf = Data()
        switch fsInfoClass {
        case RDPFsInformationClass.volumeInformation:
            let labelBytes = utf16LE(driveName)
            buf.appendLittleEndianUInt64(0) // VolumeCreationTime
            buf.appendLittleEndianUInt32(0x4145_5448) // VolumeSerialNumber ("AETH")
            buf.appendLittleEndianUInt32(UInt32(labelBytes.count))
            buf.append(0) // SupportsObjects
            buf.append(0) // Reserved
            buf.append(labelBytes)

        case RDPFsInformationClass.sizeInformation:
            buf.appendLittleEndianUInt64(totalUnits)
            buf.appendLittleEndianUInt64(availUnits)
            buf.appendLittleEndianUInt32(UInt32(sectorsPerCluster))
            buf.appendLittleEndianUInt32(UInt32(sectorSize))

        case RDPFsInformationClass.deviceInformation:
            let deviceType: UInt32 = 0x0000_0007 // FILE_DEVICE_DISK
            let characteristics: UInt32 = 0x0000_0010 | (drive.isReadOnly ? 0x0000_0002 : 0) // FILE_REMOTE_DEVICE | FILE_READ_ONLY_DEVICE
            buf.appendLittleEndianUInt32(deviceType)
            buf.appendLittleEndianUInt32(characteristics)

        case RDPFsInformationClass.attributeInformation:
            // FILE_CASE_SENSITIVE_SEARCH (0x1) | FILE_CASE_PRESERVED_NAMES (0x2) | FILE_UNICODE_ON_DISK (0x4)
            let attrs: UInt32 = 0x0000_0007 | (drive.isReadOnly ? 0x0008_0000 : 0) // FILE_READ_ONLY_VOLUME
            let fsNameBytes = utf16LE("NTFS")
            buf.appendLittleEndianUInt32(attrs)
            buf.appendLittleEndianUInt32(255) // MaximumComponentNameLength
            buf.appendLittleEndianUInt32(UInt32(fsNameBytes.count))
            buf.append(fsNameBytes)

        case RDPFsInformationClass.fullSizeInformation:
            buf.appendLittleEndianUInt64(totalUnits)
            buf.appendLittleEndianUInt64(availUnits)
            buf.appendLittleEndianUInt64(availUnits)
            buf.appendLittleEndianUInt32(UInt32(sectorsPerCluster))
            buf.appendLittleEndianUInt32(UInt32(sectorSize))

        default:
            return lengthPrefixedCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: 0xC000_00BB, buffer: Data())
        }
        return lengthPrefixedCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: 0x0000_0000, buffer: buf)
    }

    private func handleDirectoryControlRequest(
        _ request: RDPDeviceRedirectionIORequest,
        drive: RDPSharedDirectoryDrive
    ) -> RDPDeviceRedirectionIOCompletion {
        switch request.minorFunction {
        case RDPDeviceRedirectionMinorFunction.queryDirectory:
            var cursor = ByteCursor(request.payload)
            guard cursor.remaining >= 32,
                  let infoClass = try? cursor.readLittleEndianUInt32(),
                  let initialQueryByte = try? cursor.readUInt8(),
                  let pathLength = try? cursor.readLittleEndianUInt32(),
                  let _ = try? cursor.readData(count: 23),
                  cursor.remaining >= Int(pathLength),
                  let pathData = try? cursor.readData(count: Int(pathLength))
            else {
                return lengthPrefixedCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: 0xC000_000D, buffer: Data())
            }
            let rawPath = decodeUTF16LE(pathData)
            let pattern = Self.extractSearchPattern(from: rawPath)
            let result = drive.nextDirectoryEntry(
                completionID: request.completionID,
                fileID: request.fileID,
                pattern: pattern,
                initialQuery: initialQueryByte != 0
            )
            guard result.ioStatus == 0, let entryMeta = result.entry else {
                return lengthPrefixedCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: result.ioStatus, buffer: Data())
            }
            guard let buf = encodeDirectoryEntry(entryMeta, infoClass: infoClass, isReadOnly: drive.isReadOnly) else {
                return lengthPrefixedCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: 0xC000_00BB, buffer: Data())
            }
            return lengthPrefixedCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: 0x0000_0000, buffer: buf)

        case RDPDeviceRedirectionMinorFunction.notifyChangeDirectory:
            return RDPDeviceRedirectionIOCompletion(
                deviceID: request.deviceID,
                completionID: request.completionID,
                ioStatus: 0xC000_00BB, // STATUS_NOT_SUPPORTED (async IO disabled)
                outputBuffer: Data(repeating: 0, count: 4)
            )

        default:
            return lengthPrefixedCompletion(deviceID: request.deviceID, completionID: request.completionID, ioStatus: 0xC000_00BB, buffer: Data())
        }
    }

    private func encodeDirectoryEntry(
        _ meta: RDPSharedDirectoryDrive.DirectoryEntryMetadata,
        infoClass: UInt32,
        isReadOnly: Bool
    ) -> Data? {
        let entry = meta.entry
        let fileNameBytes = utf16LE(entry.name)
        let attributes = Self.fileAttributes(isDirectory: entry.isDirectory, isReadOnly: isReadOnly)
        let allocationSize = entry.isDirectory ? 0 : ((entry.fileSize + 4095) / 4096) * 4096
        let cTime = windowsFileTime(from: meta.creationDate)
        let aTime = windowsFileTime(from: meta.accessDate)
        let mTime = windowsFileTime(from: meta.modificationDate)

        var buf = Data()
        func appendCommon64Bytes() {
            buf.appendLittleEndianUInt32(0) // NextEntryOffset
            buf.appendLittleEndianUInt32(0) // FileIndex
            buf.appendLittleEndianUInt64(UInt64(bitPattern: cTime))
            buf.appendLittleEndianUInt64(UInt64(bitPattern: aTime))
            buf.appendLittleEndianUInt64(UInt64(bitPattern: mTime))
            buf.appendLittleEndianUInt64(UInt64(bitPattern: mTime))
            buf.appendLittleEndianUInt64(entry.fileSize)
            buf.appendLittleEndianUInt64(allocationSize)
            buf.appendLittleEndianUInt32(attributes)
            buf.appendLittleEndianUInt32(UInt32(fileNameBytes.count))
        }

        switch infoClass {
        case RDPFileInformationClass.directoryInformation:
            appendCommon64Bytes()
            buf.append(fileNameBytes)
        case RDPFileInformationClass.fullDirectoryInformation:
            appendCommon64Bytes()
            buf.appendLittleEndianUInt32(0) // EaSize
            buf.append(fileNameBytes)
        case RDPFileInformationClass.bothDirectoryInformation:
            appendCommon64Bytes()
            buf.appendLittleEndianUInt32(0) // EaSize
            buf.append(0) // ShortNameLength
            // MS-RDPEFS 2.2.3.4.10: Reserved field from MS-FSCC 2.4.8 MUST NOT be present.
            buf.append(Data(repeating: 0, count: 24)) // ShortName (12 WCHARs)
            buf.append(fileNameBytes)
        case RDPFileInformationClass.namesInformation:
            buf.appendLittleEndianUInt32(0) // NextEntryOffset
            buf.appendLittleEndianUInt32(0) // FileIndex
            buf.appendLittleEndianUInt32(UInt32(fileNameBytes.count))
            buf.append(fileNameBytes)
        case RDPFileInformationClass.idFullDirectoryInformation:
            appendCommon64Bytes()
            buf.appendLittleEndianUInt32(0) // EaSize
            buf.appendLittleEndianUInt32(0) // Reserved
            buf.appendLittleEndianUInt64(meta.fileNumber)
            buf.append(fileNameBytes)
        case RDPFileInformationClass.idBothDirectoryInformation:
            appendCommon64Bytes()
            buf.appendLittleEndianUInt32(0) // EaSize
            buf.append(0) // ShortNameLength
            buf.append(0) // Reserved
            buf.append(Data(repeating: 0, count: 24)) // ShortName
            buf.appendLittleEndianUInt16(0) // Reserved2
            buf.appendLittleEndianUInt64(meta.fileNumber)
            buf.append(fileNameBytes)
        default:
            return nil
        }
        return buf
    }

    private func lengthPrefixedCompletion(
        deviceID: UInt32,
        completionID: UInt32,
        ioStatus: UInt32,
        buffer: Data
    ) -> RDPDeviceRedirectionIOCompletion {
        var out = Data()
        out.appendLittleEndianUInt32(UInt32(buffer.count))
        if buffer.isEmpty {
            // MS-RDPEFS 2.2.3.4.* requires a 1-byte Padding field whenever Length == 0.
            out.append(0)
        } else {
            out.append(buffer)
        }
        return RDPDeviceRedirectionIOCompletion(
            deviceID: deviceID,
            completionID: completionID,
            ioStatus: ioStatus,
            outputBuffer: out
        )
    }

    private func setInfoCompletion(
        deviceID: UInt32,
        completionID: UInt32,
        ioStatus: UInt32,
        length: UInt32
    ) -> RDPDeviceRedirectionIOCompletion {
        var out = Data()
        out.appendLittleEndianUInt32(length)
        out.append(0)
        return RDPDeviceRedirectionIOCompletion(
            deviceID: deviceID,
            completionID: completionID,
            ioStatus: ioStatus,
            outputBuffer: out
        )
    }

    private static func fileAttributes(isDirectory: Bool, isReadOnly: Bool) -> UInt32 {
        var attrs: UInt32 = isDirectory ? 0x0000_0010 : 0x0000_0020 // DIRECTORY : ARCHIVE
        if isReadOnly {
            attrs |= 0x0000_0001 // FILE_ATTRIBUTE_READONLY
        }
        return attrs
    }

    private static func extractSearchPattern(from path: String) -> String {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        if normalized.isEmpty || normalized.hasSuffix("/") {
            return "*"
        }
        let last = normalized.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? "*"
        return last.isEmpty ? "*" : last
    }

    private func currentMinorVersion() -> UInt16 {
        lock.lock()
        defer { lock.unlock() }
        return minorVersion
    }

    private func send(_ payload: Data) {
        let pdus = RDPStaticVirtualChannelPDU.chunkPayload(
            payload,
            maximumChunkByteCount: maximumChunkByteCount,
            includeShowProtocol: false
        )
        let packets = pdus.map { $0.encodedTPKT(initiator: userChannelID, channelID: staticChannelID) }
        channel.eventLoop.execute {
            guard self.channel.isActive else {
                return
            }
            for packet in packets {
                var buffer = self.channel.allocator.buffer(capacity: packet.count)
                buffer.writeBytes(packet)
                self.channel.write(buffer, promise: nil)
            }
            self.channel.flush()
        }
    }
}

private func windowsFileTime(from date: Date?) -> Int64 {
    guard let date else { return 0 }
    let secondsSince1601 = date.timeIntervalSince1970 + 11_644_473_600.0
    guard secondsSince1601 > 0 else { return 0 }
    return Int64(secondsSince1601 * 10_000_000.0)
}

private func dateFromWindowsFileTime(_ fileTime: Int64) -> Date? {
    guard fileTime > 0 else { return nil }
    let secondsSince1970 = (Double(fileTime) / 10_000_000.0) - 11_644_473_600.0
    return Date(timeIntervalSince1970: secondsSince1970)
}

private func utf16LE(_ value: String) -> Data {
    var data = Data()
    for codeUnit in value.utf16 {
        data.appendLittleEndianUInt16(codeUnit)
    }
    return data
}

private func decodeUTF16LE(_ data: Data) -> String {
    var codeUnits: [UInt16] = []
    codeUnits.reserveCapacity(data.count / 2)
    var index = data.startIndex
    while data.distance(from: index, to: data.endIndex) >= 2 {
        let low = UInt16(data[index])
        let high = UInt16(data[data.index(after: index)])
        let unit = low | (high << 8)
        index = data.index(index, offsetBy: 2)
        if unit == 0 { break }
        codeUnits.append(unit)
    }
    return String(decoding: codeUnits, as: UTF16.self)
}

private func utf16LENullTerminated(_ value: String) -> Data {
    var data = utf16LE(value)
    data.appendLittleEndianUInt16(0)
    return data
}
