import Foundation

/// Client for interacting with the official Tailscale REST API v2.
public final class TailscaleClient: Sendable {

    public enum TailscaleError: LocalizedError, Sendable {
        case invalidURL
        case unauthorized
        case httpError(statusCode: Int, message: String)
        case decodingError(String)
        case localCLINotAvailable

        public var errorDescription: String? {
            switch self {
            case .invalidURL: return "Invalid Tailscale API endpoint URL."
            case .unauthorized: return "Tailscale authentication failed. Check your API access token."
            case .httpError(let code, let msg): return "Tailscale HTTP \(code): \(msg)"
            case .decodingError(let msg): return "Failed to parse Tailscale response: \(msg)"
            case .localCLINotAvailable: return "Local Tailscale CLI is not running. Please enter your Tailscale API Key in Settings or start the Tailscale app."
            }
        }
    }

    private struct LocalStatusEnvelope: Decodable {
        struct PeerNode: Decodable {
            let ID: String?
            let HostName: String?
            let DNSName: String?
            let OS: String?
            let TailscaleIPs: [String]?
            let Online: Bool?
            let LastSeen: String?
        }
        let Peer: [String: PeerNode]?
    }

    /// Parses the JSON output of `tailscale status --json` into `TailscaleDevice` records.
    public static func parseLocalStatusJSON(_ data: Data) throws -> [TailscaleDevice] {
        do {
            let envelope = try JSONDecoder().decode(LocalStatusEnvelope.self, from: data)
            guard let peers = envelope.Peer else { return [] }
            return peers.values.compactMap { peer -> TailscaleDevice? in
                let ips = peer.TailscaleIPs ?? []
                guard !ips.isEmpty else { return nil }
                let osName = peer.OS ?? "other"
                let dns = (peer.DNSName ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "."))
                let hostname = peer.HostName ?? ""
                let dev = TailscaleDevice(
                    id: peer.ID ?? (dns.isEmpty ? hostname : dns),
                    name: dns.isEmpty ? hostname : dns,
                    hostname: hostname,
                    addresses: ips,
                    os: osName,
                    authorized: true,
                    connectedToControl: peer.Online ?? false,
                    lastSeen: peer.LastSeen
                )
                return dev.isMobileClientOnly ? nil : dev
            }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        } catch {
            throw TailscaleError.decodingError(error.localizedDescription)
        }
    }

    /// Zero-config local Tailscale discovery on macOS using the installed Tailscale CLI (`tailscale status --json`).
    public static func fetchLocalStatusDevices() async throws -> [TailscaleDevice] {
        #if os(macOS)
        let candidatePaths = [
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
            "/opt/homebrew/bin/tailscale",
            "/usr/local/bin/tailscale"
        ]
        guard let executablePath = candidatePaths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw TailscaleError.localCLINotAvailable
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let queue = DispatchQueue(label: "com.aethernative.aetherscreens.tailscale-cli", qos: .utility)
                queue.async {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: executablePath)
                    process.arguments = ["status", "--json"]
                    let outPipe = Pipe()
                    process.standardOutput = outPipe
                    process.standardError = FileHandle.nullDevice
                    let timeoutItem = DispatchWorkItem {
                        if process.isRunning { process.terminate() }
                    }
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10, execute: timeoutItem)
                    do {
                        try process.run()
                        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                        process.waitUntilExit()
                        timeoutItem.cancel()
                        guard process.terminationStatus == 0, !data.isEmpty else {
                            continuation.resume(throwing: TailscaleError.localCLINotAvailable)
                            return
                        }
                        let devices = try parseLocalStatusJSON(data)
                        continuation.resume(returning: devices)
                    } catch {
                        timeoutItem.cancel()
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {}
        #else
        throw TailscaleError.localCLINotAvailable
        #endif
    }

    private let apiKey: String
    private let tailnet: String
    private let session: URLSession

    private static let ephemeralSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    public init(apiKey: String, tailnet: String = "-", session: URLSession? = nil) {
        let cleanedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedTailnet = tailnet.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiKey = cleanedKey
        self.tailnet = cleanedTailnet.isEmpty ? "-" : cleanedTailnet
        self.session = session ?? Self.ephemeralSession
    }

    private static let tailnetAllowedCharacters: CharacterSet = {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#[]@")
        return allowed
    }()

    /// Constructs the percent-encoded Tailscale REST API devices endpoint URL.
    public func devicesEndpointURL() -> URL? {
        guard let encodedTailnet = tailnet.addingPercentEncoding(withAllowedCharacters: Self.tailnetAllowedCharacters),
              !encodedTailnet.isEmpty else {
            return nil
        }
        return URL(string: "https://api.tailscale.com/api/v2/tailnet/\(encodedTailnet)/devices")
    }

    /// Validated `Authorization` header value, or `nil` if the token is empty or contains HTTP control characters.
    func authorizationHeaderValue() -> String? {
        guard !apiKey.isEmpty,
              !apiKey.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            return nil
        }
        return "Bearer \(apiKey)"
    }

    /// Fetches all devices registered under the current Tailnet.
    public func fetchDevices() async throws -> [TailscaleDevice] {
        guard let url = devicesEndpointURL() else {
            throw TailscaleError.invalidURL
        }
        guard let authHeader = authorizationHeaderValue() else {
            throw TailscaleError.unauthorized
        }

        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpMethod = "GET"
        request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw TailscaleError.httpError(statusCode: 0, message: "Unknown response type")
        }

        if httpResponse.statusCode == 401 || httpResponse.statusCode == 403 {
            throw TailscaleError.unauthorized
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "HTTP \(httpResponse.statusCode)"
            throw TailscaleError.httpError(statusCode: httpResponse.statusCode, message: msg)
        }

        do {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let result = try decoder.decode(TailscaleDevicesResponse.self, from: data)
            return result.devices
        } catch {
            throw TailscaleError.decodingError(error.localizedDescription)
        }
    }
}
