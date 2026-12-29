import Foundation

public struct RDPServerCertificateTrustKey: Equatable, Hashable, Sendable {
    public var host: String
    public var port: UInt16
    public var sha256: String

    public init?(host: String, port: UInt16, sha256: String?) {
        let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalizedHost.isEmpty == false else {
            return nil
        }

        guard let sha256 else {
            return nil
        }
        let normalizedSHA256 = sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalizedSHA256.isEmpty == false else {
            return nil
        }

        self.host = normalizedHost
        self.port = port
        self.sha256 = normalizedSHA256
    }

    public var storageIdentifier: String {
        [
            host,
            String(port),
            sha256,
        ].joined(separator: "\u{1f}")
    }
}

/// Trust-on-first-use (TOFU) certificate fingerprint store for self-signed RDP servers.
/// Damaged persistence fails closed so a corrupted store cannot silently accept MITM certificates.
public final class RDPServerCertificateTrustStore: @unchecked Sendable {
    public static let shared = RDPServerCertificateTrustStore()
    public static let storageKey = "aetherscreens.rdp.known-certificates.v1"

    public enum Assessment: Equatable, Sendable {
        case trusted
        case unknown
        case changed(previousSHA256: String)
    }

    public enum Failure: Error, Equatable, LocalizedError {
        case invalidFingerprint
        case damagedStorage

        public var errorDescription: String? {
            switch self {
            case .invalidFingerprint:
                return "Server did not provide a valid TLS certificate fingerprint."
            case .damagedStorage:
                return "Saved RDP certificate trust storage is damaged."
            }
        }
    }

    private let defaults: UserDefaults
    private static let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func assess(host: String, port: UInt16, sha256: String?) throws -> Assessment {
        guard let key = RDPServerCertificateTrustKey(host: host, port: port, sha256: sha256) else {
            throw Failure.invalidFingerprint
        }
        let endpoint = endpointIdentifier(host: key.host, port: key.port)
        Self.lock.lock()
        defer { Self.lock.unlock() }
        guard let previous = try read()[endpoint] else {
            return .unknown
        }
        return previous == key.sha256 ? .trusted : .changed(previousSHA256: previous)
    }

    public func trust(host: String, port: UInt16, sha256: String?) throws {
        guard let key = RDPServerCertificateTrustKey(host: host, port: port, sha256: sha256) else {
            throw Failure.invalidFingerprint
        }
        let endpoint = endpointIdentifier(host: key.host, port: key.port)
        Self.lock.lock()
        defer { Self.lock.unlock() }
        var map = try read()
        map[endpoint] = key.sha256
        defaults.set(try JSONEncoder().encode(map), forKey: Self.storageKey)
    }

    public func forget(host: String, port: UInt16) throws {
        let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedHost.isEmpty else { return }
        let endpoint = endpointIdentifier(host: normalizedHost, port: port)
        Self.lock.lock()
        defer { Self.lock.unlock() }
        var map = try read()
        map.removeValue(forKey: endpoint)
        defaults.set(try JSONEncoder().encode(map), forKey: Self.storageKey)
    }

    private func endpointIdentifier(host: String, port: UInt16) -> String {
        "\(host)\u{1f}\(port)"
    }

    private func read() throws -> [String: String] {
        guard defaults.object(forKey: Self.storageKey) != nil else { return [:] }
        guard let data = defaults.data(forKey: Self.storageKey),
              let map = try? JSONDecoder().decode([String: String].self, from: data) else {
            throw Failure.damagedStorage
        }
        return map
    }
}
