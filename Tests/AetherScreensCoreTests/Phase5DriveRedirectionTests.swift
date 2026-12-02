import XCTest
import NIOCore
import NIOPosix
@testable import RDPKit

final class Phase5DriveRedirectionTests: XCTestCase {

    func testDeviceListAnnounceWithFilesystemDriveEncodesValidHeader() throws {
        let drive = RDPDeviceRedirectionAnnouncedDrive(deviceID: 1, preferredDosName: "AETHER")
        let announce = RDPDeviceRedirectionDeviceListAnnounce(drives: [drive])
        let encoded = announce.encoded()

        let pdu = try RDPDeviceRedirectionPDU.parse(from: encoded)
        XCTAssertEqual(pdu.header.component, RDPDeviceRedirectionComponent.core)
        XCTAssertEqual(pdu.header.packetID, RDPDeviceRedirectionPacketID.deviceListAnnounce)

        // Payload: 4-byte deviceCount (1) + 20-byte DEVICE_ANNOUNCE header (deviceType=8, deviceID=1, preferredDosName="AETHER\0\0", deviceDataLength=0)
        XCTAssertEqual(pdu.payload.count, 24)
    }

    func testSharedDirectoryDriveHandlesCreateReadCloseAndBlocksTraversal() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RDPSharedDriveTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let helloFile = tempDir.appendingPathComponent("hello.txt")
        try Data("Hello from Mac!".utf8).write(to: helloFile)

        let drive = RDPSharedDirectoryDrive(deviceID: 1, rootDirectory: tempDir)

        // 1. Path traversal attempt ("..\\secret.txt") must fail with STATUS_ACCESS_DENIED (0xC0000022)
        let traversalCreate = drive.handleCreate(completionID: 10, path: "\\..\\secret.txt")
        XCTAssertEqual(traversalCreate.ioStatus, 0xC000_0022)

        // 2. Open valid file "\hello.txt"
        let openResp = drive.handleCreate(completionID: 11, path: "\\hello.txt")
        XCTAssertEqual(openResp.ioStatus, 0x0000_0000)
        XCTAssertGreaterThan(openResp.fileID, 0)

        // 3. Read 5 bytes at offset 6 ("from ")
        let readResp = drive.handleRead(completionID: 12, fileID: openResp.fileID, length: 5, offset: 6)
        XCTAssertEqual(readResp.ioStatus, 0x0000_0000)
        XCTAssertEqual(String(data: readResp.data, encoding: .utf8), "from ")

        // 4. Close fileID and verify subsequent read fails with STATUS_INVALID_HANDLE (0xC0000008)
        let closeResp = drive.handleClose(completionID: 13, fileID: openResp.fileID)
        XCTAssertEqual(closeResp.ioStatus, 0x0000_0000)

        let readAfterClose = drive.handleRead(completionID: 14, fileID: openResp.fileID, length: 5, offset: 0)
        XCTAssertEqual(readAfterClose.ioStatus, 0xC000_0008)
    }

    func testClientCapabilitiesIncludeDriveCapabilityWhenEnabled() throws {
        let capsWithoutDrive = RDPDeviceRedirectionClientCapabilities(minorVersion: RDPDeviceRedirectionVersion.minorRDP6, includeDriveCapability: false).encoded()
        let pduWithoutDrive = try RDPDeviceRedirectionPDU.parse(from: capsWithoutDrive)
        XCTAssertEqual(pduWithoutDrive.payload.prefix(2), Data([1, 0]))

        let capsWithDrive = RDPDeviceRedirectionClientCapabilities(minorVersion: RDPDeviceRedirectionVersion.minorRDP6, includeDriveCapability: true).encoded()
        let pduWithDrive = try RDPDeviceRedirectionPDU.parse(from: capsWithDrive)
        XCTAssertEqual(pduWithDrive.payload.prefix(2), Data([2, 0]))
        // 4-byte cap header (count=2, pad=0) + 44-byte general cap + 8-byte drive cap = 56 bytes
        XCTAssertEqual(pduWithDrive.payload.count, 56)
    }

    func testDeviceRedirectionSessionWireIORequestReadWriteAndReadOnly() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RDPWireIOTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try Data("MacSource".utf8).write(to: tempDir.appendingPathComponent("source.txt"))

        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        defer { try? group.syncShutdownGracefully() }

        let receivedLock = NSLock()
        var receivedChunks: [Data] = []
        final class CollectorHandler: ChannelInboundHandler, @unchecked Sendable {
            typealias InboundIn = ByteBuffer
            let onData: (Data) -> Void
            init(onData: @escaping (Data) -> Void) { self.onData = onData }
            func channelRead(context: ChannelHandlerContext, data: NIOAny) {
                var buf = unwrapInboundIn(data)
                if let bytes = buf.readBytes(length: buf.readableBytes) {
                    onData(Data(bytes))
                }
            }
        }

        let server = try ServerBootstrap(group: group)
            .childChannelInitializer { ch in
                ch.pipeline.addHandler(CollectorHandler { data in
                    receivedLock.lock()
                    receivedChunks.append(data)
                    receivedLock.unlock()
                })
            }
            .bind(host: "127.0.0.1", port: 0)
            .wait()
        defer { try? server.close().wait() }

        let port = server.localAddress!.port!
        let clientChannel = try ClientBootstrap(group: group).connect(host: "127.0.0.1", port: port).wait()
        defer { try? clientChannel.close().wait() }

        // 1) Read-Write Session
        let rwDrive = RDPSharedDirectoryDrive(deviceID: 1, rootDirectory: tempDir, isReadOnly: false)
        let rwSession = RDPDeviceRedirectionSession(
            userChannelID: 1004,
            staticChannelID: 1005,
            channel: clientChannel,
            computerName: "MACBOOK",
            sharedDrive: rwDrive
        )

        // Create/open existing file via wire DR_DEVICE_IOREQUEST
        let openCompletion = rwSession.handleIORequest(makeCreateIORequest(
            deviceID: 1,
            completionID: 1,
            desiredAccess: 0x8000_0000, // GENERIC_READ
            disposition: 1, // FILE_OPEN
            createOptions: 0,
            path: "\\source.txt"
        ))
        XCTAssertEqual(openCompletion.ioStatus, 0x0000_0000)
        XCTAssertEqual(openCompletion.outputBuffer.count, 5)
        let fileID = UInt32(openCompletion.outputBuffer[0])
            | (UInt32(openCompletion.outputBuffer[1]) << 8)
            | (UInt32(openCompletion.outputBuffer[2]) << 16)
            | (UInt32(openCompletion.outputBuffer[3]) << 24)
        XCTAssertGreaterThan(fileID, 0)

        // Read via wire
        let readCompletion = rwSession.handleIORequest(makeReadIORequest(
            deviceID: 1,
            fileID: fileID,
            completionID: 2,
            length: 64,
            offset: 0
        ))
        XCTAssertEqual(readCompletion.ioStatus, 0x0000_0000)
        XCTAssertEqual(String(data: readCompletion.outputBuffer.dropFirst(4), encoding: .utf8), "MacSource")

        // Reading at EOF returns STATUS_END_OF_FILE with 5-byte (Length=0 + Padding)
        let eofCompletion = rwSession.handleIORequest(makeReadIORequest(
            deviceID: 1,
            fileID: fileID,
            completionID: 3,
            length: 64,
            offset: 9
        ))
        XCTAssertEqual(eofCompletion.ioStatus, 0xC000_0011)
        XCTAssertEqual(eofCompletion.outputBuffer, Data([0, 0, 0, 0, 0]))
        _ = rwSession.handleIORequest(RDPDeviceRedirectionIORequest(
            deviceID: 1, fileID: fileID, completionID: 4, majorFunction: 2, minorFunction: 0, payload: Data(repeating: 0, count: 32)
        ))

        // Create and write new file via wire
        let createCompletion = rwSession.handleIORequest(makeCreateIORequest(
            deviceID: 1,
            completionID: 5,
            desiredAccess: 0x4000_0000, // GENERIC_WRITE
            disposition: 2, // FILE_CREATE
            createOptions: 0,
            path: "\\win_written.txt"
        ))
        XCTAssertEqual(createCompletion.ioStatus, 0x0000_0000)
        let writeFileID = UInt32(createCompletion.outputBuffer[0])
            | (UInt32(createCompletion.outputBuffer[1]) << 8)
            | (UInt32(createCompletion.outputBuffer[2]) << 16)
            | (UInt32(createCompletion.outputBuffer[3]) << 24)

        let writeCompletion = rwSession.handleIORequest(makeWriteIORequest(
            deviceID: 1,
            fileID: writeFileID,
            completionID: 6,
            offset: 0,
            data: Data("WireWriteOK".utf8)
        ))
        XCTAssertEqual(writeCompletion.ioStatus, 0x0000_0000)
        _ = rwSession.handleIORequest(RDPDeviceRedirectionIORequest(
            deviceID: 1, fileID: writeFileID, completionID: 7, majorFunction: 2, minorFunction: 0, payload: Data(repeating: 0, count: 32)
        ))
        XCTAssertEqual(try String(contentsOf: tempDir.appendingPathComponent("win_written.txt"), encoding: .utf8), "WireWriteOK")

        // Directory enumeration via wire (InitialQuery = 1 then InitialQuery = 0)
        let dirOpen = rwSession.handleIORequest(makeCreateIORequest(
            deviceID: 1,
            completionID: 8,
            desiredAccess: 0x0000_0001,
            disposition: 1,
            createOptions: 0x0000_0001, // FILE_DIRECTORY_FILE
            path: "\\"
        ))
        XCTAssertEqual(dirOpen.ioStatus, 0x0000_0000)
        let dirID = UInt32(dirOpen.outputBuffer[0])
            | (UInt32(dirOpen.outputBuffer[1]) << 8)
            | (UInt32(dirOpen.outputBuffer[2]) << 16)
            | (UInt32(dirOpen.outputBuffer[3]) << 24)
        let q1 = rwSession.handleIORequest(makeQueryDirectoryIORequest(
            deviceID: 1, fileID: dirID, completionID: 9, infoClass: 3, initialQuery: true, path: "\\*"
        ))
        XCTAssertEqual(q1.ioStatus, 0x0000_0000)
        // MS-RDPEFS 2.2.3.4.10 FileBothDirectoryInformation: 4-byte Length + 93-byte header (no Reserved byte) + "source.txt" UTF-16LE (20 bytes)
        XCTAssertEqual(q1.outputBuffer.count, 4 + 93 + 20)
        let q2 = rwSession.handleIORequest(makeQueryDirectoryIORequest(
            deviceID: 1, fileID: dirID, completionID: 10, infoClass: 3, initialQuery: false, path: ""
        ))
        XCTAssertEqual(q2.ioStatus, 0x0000_0000)
        let q3 = rwSession.handleIORequest(makeQueryDirectoryIORequest(
            deviceID: 1, fileID: dirID, completionID: 11, infoClass: 3, initialQuery: false, path: ""
        ))
        XCTAssertEqual(q3.ioStatus, 0x8000_0006) // STATUS_NO_MORE_FILES
        XCTAssertEqual(q3.outputBuffer, Data([0, 0, 0, 0, 0])) // Length=0 + 1-byte Padding per MS-RDPEFS 2.2.3.4.10

        let qMissing = rwSession.handleIORequest(makeQueryDirectoryIORequest(
            deviceID: 1, fileID: dirID, completionID: 12, infoClass: 3, initialQuery: true, path: "\\does_not_exist*"
        ))
        XCTAssertEqual(qMissing.ioStatus, 0xC000_000F) // STATUS_NO_SUCH_FILE
        XCTAssertEqual(qMissing.outputBuffer, Data([0, 0, 0, 0, 0]))

        // 2) Read-Only Session enforcement via wire
        let roDrive = RDPSharedDirectoryDrive(deviceID: 1, rootDirectory: tempDir, isReadOnly: true)
        let roSession = RDPDeviceRedirectionSession(
            userChannelID: 1004,
            staticChannelID: 1005,
            channel: clientChannel,
            computerName: "MACBOOK",
            sharedDrive: roDrive
        )
        let roBlockedCreate = roSession.handleIORequest(makeCreateIORequest(
            deviceID: 1,
            completionID: 20,
            desiredAccess: 0x4000_0000, // GENERIC_WRITE
            disposition: 5, // FILE_OVERWRITE_IF
            createOptions: 0,
            path: "\\blocked.txt"
        ))
        XCTAssertEqual(roBlockedCreate.ioStatus, 0xC000_0022)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("blocked.txt").path))

        let roBlockedOpenExistingForWrite = roSession.handleIORequest(makeCreateIORequest(
            deviceID: 1,
            completionID: 21,
            desiredAccess: 0x0000_0002, // FILE_WRITE_DATA
            disposition: 1, // FILE_OPEN
            createOptions: 0,
            path: "\\source.txt"
        ))
        XCTAssertEqual(roBlockedOpenExistingForWrite.ioStatus, 0xC000_0022)

        // Volume attribute info advertises FILE_READ_ONLY_VOLUME (0x00080000)
        let volAttr = roSession.handleIORequest(makeQueryVolumeIORequest(deviceID: 1, fileID: 0, completionID: 22, infoClass: 5))
        XCTAssertEqual(volAttr.ioStatus, 0x0000_0000)
        XCTAssertGreaterThanOrEqual(volAttr.outputBuffer.count, 8)
        let fsAttrs = UInt32(volAttr.outputBuffer[4])
            | (UInt32(volAttr.outputBuffer[5]) << 8)
            | (UInt32(volAttr.outputBuffer[6]) << 16)
            | (UInt32(volAttr.outputBuffer[7]) << 24)
        XCTAssertNotEqual(fsAttrs & 0x0008_0000, 0)

        // QueryInformation BasicInformation (36 bytes) & StandardInformation (22 bytes) per MS-RDPEFS 2.2.3.4.7
        let qBasic = rwSession.handleIORequest(makeQueryInfoIORequest(deviceID: 1, fileID: dirID, completionID: 23, infoClass: 4))
        XCTAssertEqual(qBasic.ioStatus, 0x0000_0000)
        XCTAssertEqual(qBasic.outputBuffer.count, 4 + 36)

        let qStandard = rwSession.handleIORequest(makeQueryInfoIORequest(deviceID: 1, fileID: dirID, completionID: 24, infoClass: 5))
        XCTAssertEqual(qStandard.ioStatus, 0x0000_0000)
        XCTAssertEqual(qStandard.outputBuffer.count, 4 + 22)
    }

    private func utf16Null(_ value: String) -> Data {
        var data = Data()
        for cu in value.utf16 {
            data.appendLittleEndianUInt16(cu)
        }
        data.appendLittleEndianUInt16(0)
        return data
    }

    private func makeCreateIORequest(
        deviceID: UInt32,
        completionID: UInt32,
        desiredAccess: UInt32,
        disposition: UInt32,
        createOptions: UInt32,
        path: String
    ) -> RDPDeviceRedirectionIORequest {
        let pathBytes = utf16Null(path)
        var payload = Data()
        payload.appendLittleEndianUInt32(desiredAccess)
        payload.appendLittleEndianUInt64(0)
        payload.appendLittleEndianUInt32(0)
        payload.appendLittleEndianUInt32(7) // FILE_SHARE_READ|WRITE|DELETE
        payload.appendLittleEndianUInt32(disposition)
        payload.appendLittleEndianUInt32(createOptions)
        payload.appendLittleEndianUInt32(UInt32(pathBytes.count))
        payload.append(pathBytes)
        return RDPDeviceRedirectionIORequest(
            deviceID: deviceID, fileID: 0, completionID: completionID, majorFunction: 0, minorFunction: 0, payload: payload
        )
    }

    private func makeReadIORequest(deviceID: UInt32, fileID: UInt32, completionID: UInt32, length: UInt32, offset: UInt64) -> RDPDeviceRedirectionIORequest {
        var payload = Data()
        payload.appendLittleEndianUInt32(length)
        payload.appendLittleEndianUInt64(offset)
        payload.append(Data(repeating: 0, count: 20))
        return RDPDeviceRedirectionIORequest(
            deviceID: deviceID, fileID: fileID, completionID: completionID, majorFunction: 3, minorFunction: 0, payload: payload
        )
    }

    private func makeWriteIORequest(deviceID: UInt32, fileID: UInt32, completionID: UInt32, offset: UInt64, data: Data) -> RDPDeviceRedirectionIORequest {
        var payload = Data()
        payload.appendLittleEndianUInt32(UInt32(data.count))
        payload.appendLittleEndianUInt64(offset)
        payload.append(Data(repeating: 0, count: 20))
        payload.append(data)
        return RDPDeviceRedirectionIORequest(
            deviceID: deviceID, fileID: fileID, completionID: completionID, majorFunction: 4, minorFunction: 0, payload: payload
        )
    }

    private func makeQueryDirectoryIORequest(
        deviceID: UInt32, fileID: UInt32, completionID: UInt32, infoClass: UInt32, initialQuery: Bool, path: String
    ) -> RDPDeviceRedirectionIORequest {
        let pathBytes = path.isEmpty ? Data() : utf16Null(path)
        var payload = Data()
        payload.appendLittleEndianUInt32(infoClass)
        payload.append(initialQuery ? 1 : 0)
        payload.appendLittleEndianUInt32(UInt32(pathBytes.count))
        payload.append(Data(repeating: 0, count: 23))
        payload.append(pathBytes)
        return RDPDeviceRedirectionIORequest(
            deviceID: deviceID, fileID: fileID, completionID: completionID, majorFunction: 0x0C, minorFunction: 1, payload: payload
        )
    }

    private func makeQueryVolumeIORequest(deviceID: UInt32, fileID: UInt32, completionID: UInt32, infoClass: UInt32) -> RDPDeviceRedirectionIORequest {
        var payload = Data()
        payload.appendLittleEndianUInt32(infoClass)
        payload.appendLittleEndianUInt32(1024)
        payload.append(Data(repeating: 0, count: 24))
        return RDPDeviceRedirectionIORequest(
            deviceID: deviceID, fileID: fileID, completionID: completionID, majorFunction: 0x0A, minorFunction: 0, payload: payload
        )
    }

    private func makeQueryInfoIORequest(deviceID: UInt32, fileID: UInt32, completionID: UInt32, infoClass: UInt32) -> RDPDeviceRedirectionIORequest {
        var payload = Data()
        payload.appendLittleEndianUInt32(infoClass)
        payload.appendLittleEndianUInt32(1024)
        payload.append(Data(repeating: 0, count: 24))
        return RDPDeviceRedirectionIORequest(
            deviceID: deviceID, fileID: fileID, completionID: completionID, majorFunction: 0x05, minorFunction: 0, payload: payload
        )
    }
}
