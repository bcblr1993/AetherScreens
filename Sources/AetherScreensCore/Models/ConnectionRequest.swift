import Foundation
import Network

/// A validated connection request. Passwords live only in memory until saving is explicitly selected.
public struct ConnectionRequest {
    public let device: RemoteDevice
    public let password: String?
    public let sshPassword: String?
    public let sshPrivateKey: Data?

    public init?(host: String, port: String = "5900", name: String = "",
                 username: String = "", password: String = "",
                 type: RemoteDevice.DeviceType = .mac,
                 remoteProtocol: RemoteDevice.RemoteProtocol? = nil,
                 macAddress: String = "",
                  ssh: SSHConnectionSettings? = nil, sshPassword: String = "", sshPrivateKey: Data? = nil,
                  isFavorite: Bool = false, tags: [String] = [],
                  desktopWidth: Int? = nil, desktopHeight: Int? = nil,
                  remoteAudioEnabled: Bool? = nil, autoFitResolution: Bool? = nil,
                  wakeBeforeConnect: Bool? = nil, sharedDirectoryPath: String? = nil,
                  sharedDirectoryReadOnly: Bool? = nil,
                  notes: String? = nil,
                  curtainOnConnect: Bool? = nil,
                  curtainMessage: String? = nil,
                  defaultObserveOnly: Bool? = nil,
                  defaultScalingMode: RemoteDevice.DisplayScalingMode? = nil) {
        var address = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if address.hasPrefix("[") && address.hasSuffix("]") {
            address = String(address.dropFirst().dropLast())
        }
        guard !address.isEmpty, !address.contains(where: { $0.isWhitespace }),
              !address.contains("/"), !address.contains("@"), !address.contains("["), !address.contains("]"),
              !address.contains(":") || IPv6Address(address) != nil,
              let portNumber = UInt16(port.trimmingCharacters(in: .whitespacesAndNewlines)), portNumber > 0 else { return nil }
        let account = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let mac = macAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let sharedDir = sharedDirectoryPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCurtainMsg = curtainMessage?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.password = password.isEmpty ? nil : password
        self.sshPassword = ssh == nil || sshPassword.isEmpty ? nil : sshPassword
        if case .privateKey = ssh?.authentication { self.sshPrivateKey = sshPrivateKey }
        else { self.sshPrivateKey = nil }
        let proto = remoteProtocol ?? (portNumber == 3389 ? .rdp : .rfb)
        let auth: RemoteDevice.AuthMethod
        if proto == .rdp {
            auth = .windowsCredentials
        } else {
            auth = account.isEmpty ? (password.isEmpty ? .none : .vncPassword) : .macAccount
        }
        device = RemoteDevice(name: label.isEmpty ? address : label, host: address, port: portNumber,
                              deviceType: type,
                              remoteProtocol: proto,
                              authMethod: auth,
                              username: account.isEmpty ? nil : account,
                              macAddress: mac.isEmpty ? nil : mac, ssh: ssh,
                              isFavorite: isFavorite, tags: tags,
                              desktopWidth: desktopWidth, desktopHeight: desktopHeight,
                              remoteAudioEnabled: remoteAudioEnabled, autoFitResolution: autoFitResolution,
                              wakeBeforeConnect: mac.isEmpty ? nil : wakeBeforeConnect,
                              sharedDirectoryPath: (sharedDir?.isEmpty == false) ? sharedDir : nil,
                              sharedDirectoryReadOnly: (sharedDir?.isEmpty == false) ? sharedDirectoryReadOnly : nil,
                              notes: (trimmedNotes?.isEmpty == false) ? trimmedNotes : nil,
                              curtainOnConnect: curtainOnConnect == true ? true : nil,
                              curtainMessage: (trimmedCurtainMsg?.isEmpty == false) ? trimmedCurtainMsg : nil,
                              defaultObserveOnly: defaultObserveOnly == true ? true : nil,
                              defaultScalingMode: defaultScalingMode)
    }
}
