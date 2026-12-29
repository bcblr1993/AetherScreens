import Foundation
import Network

/// Lightweight TCP reachability prober for saved computers (VNC, RDP, or SSH jump host).
public struct HostPortReachabilityProber: Sendable {
    public struct ProbeResult: Equatable, Sendable {
        public let isReachable: Bool
        public let latencyMs: Int?

        public init(isReachable: Bool, latencyMs: Int?) {
            self.isReachable = isReachable
            self.latencyMs = latencyMs
        }
    }

    private let probeClosure: @Sendable (String, UInt16) async -> ProbeResult
    private let maxConcurrentProbes: Int
    private static let probeQueue = DispatchQueue(
        label: "com.aetherscreens.reachability.probe",
        qos: .userInitiated,
        attributes: .concurrent
    )

    public init(
        timeoutSeconds: TimeInterval = 1.5,
        maxConcurrentProbes: Int = 12,
        probeClosure: (@Sendable (String, UInt16) async -> ProbeResult)? = nil
    ) {
        self.maxConcurrentProbes = max(1, maxConcurrentProbes)
        if let probeClosure {
            self.probeClosure = probeClosure
        } else {
            self.probeClosure = { host, port in
                await Self.tcpProbe(host: host, port: port, timeoutSeconds: timeoutSeconds)
            }
        }
    }

    /// Returns the actual network endpoint to probe for a device (the SSH jump host if an SSH tunnel is configured, otherwise the direct VNC/RDP endpoint).
    public static func probeEndpoint(for device: RemoteDevice) -> (host: String, port: UInt16) {
        if let ssh = device.ssh, !ssh.server.host.isEmpty {
            return (ssh.server.host, ssh.server.port)
        }
        return (device.host, device.port)
    }

    /// Canonical key used to coalesce identical TCP endpoints during a batch library probe.
    public static func normalizedEndpointKey(host: String, port: UInt16) -> String {
        var normalized = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while normalized.hasSuffix(".") {
            normalized.removeLast()
        }
        return "\(normalized):\(port)"
    }

    public func probe(device: RemoteDevice) async -> ProbeResult {
        let endpoint = Self.probeEndpoint(for: device)
        return await probeClosure(endpoint.host, endpoint.port)
    }

    public func probeAll(_ devices: [RemoteDevice]) async -> [UUID: ProbeResult] {
        guard !devices.isEmpty else { return [:] }

        struct CoalescedTarget: Sendable {
            let key: String
            let host: String
            let port: UInt16
            var deviceIDs: [UUID]
        }

        var targetsByKey: [String: Int] = [:]
        var uniqueTargets: [CoalescedTarget] = []
        uniqueTargets.reserveCapacity(devices.count)

        for device in devices {
            let endpoint = Self.probeEndpoint(for: device)
            let key = Self.normalizedEndpointKey(host: endpoint.host, port: endpoint.port)
            if let existingIndex = targetsByKey[key] {
                uniqueTargets[existingIndex].deviceIDs.append(device.id)
            } else {
                targetsByKey[key] = uniqueTargets.count
                uniqueTargets.append(CoalescedTarget(
                    key: key,
                    host: endpoint.host,
                    port: endpoint.port,
                    deviceIDs: [device.id]
                ))
            }
        }

        let closure = self.probeClosure
        let concurrencyLimit = min(self.maxConcurrentProbes, uniqueTargets.count)

        return await withTaskGroup(of: (Int, ProbeResult).self) { group in
            var nextIndex = 0
            while nextIndex < concurrencyLimit {
                let idx = nextIndex
                let target = uniqueTargets[idx]
                group.addTask {
                    let res = await closure(target.host, target.port)
                    return (idx, res)
                }
                nextIndex += 1
            }

            var results: [UUID: ProbeResult] = [:]
            results.reserveCapacity(devices.count)

            for await (completedIndex, res) in group {
                for id in uniqueTargets[completedIndex].deviceIDs {
                    results[id] = res
                }
                if nextIndex < uniqueTargets.count {
                    let idx = nextIndex
                    let target = uniqueTargets[idx]
                    group.addTask {
                        let nextRes = await closure(target.host, target.port)
                        return (idx, nextRes)
                    }
                    nextIndex += 1
                }
            }
            return results
        }
    }

    private static func tcpProbe(host: String, port: UInt16, timeoutSeconds: TimeInterval) async -> ProbeResult {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            return ProbeResult(isReachable: false, latencyMs: nil)
        }
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedHost: String
        if trimmed.hasPrefix("["), trimmed.hasSuffix("]"), trimmed.count >= 2 {
            normalizedHost = String(trimmed.dropFirst().dropLast())
        } else {
            normalizedHost = trimmed
        }
        let start = ContinuousClock.now
        let boxHolder = ProbeBoxHolder()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let queue = Self.probeQueue
                let connection = NWConnection(host: NWEndpoint.Host(normalizedHost), port: nwPort, using: .tcp)
                let stateBox = ProbeOnceBox(connection: connection, continuation: continuation, start: start)
                boxHolder.set(stateBox)
                if Task.isCancelled {
                    stateBox.finish(isReachable: false)
                    return
                }

                let timeoutItem = DispatchWorkItem {
                    stateBox.finish(isReachable: false)
                }
                stateBox.setTimeout(timeoutItem)

                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        stateBox.finish(isReachable: true)
                    case .waiting(let error):
                        if case .posix(let code) = error,
                           code == .ECONNREFUSED || code == .EHOSTUNREACH || code == .ENETUNREACH {
                            stateBox.finish(isReachable: false)
                        }
                    case .failed, .cancelled:
                        stateBox.finish(isReachable: false)
                    default:
                        break
                    }
                }
                connection.start(queue: queue)
                queue.asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutItem)
            }
        } onCancel: {
            boxHolder.cancel()
        }
    }
}

private final class ProbeBoxHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var box: ProbeOnceBox?
    private var cancelled = false

    func set(_ box: ProbeOnceBox) {
        lock.lock()
        let alreadyCancelled = cancelled
        self.box = box
        lock.unlock()
        if alreadyCancelled {
            box.finish(isReachable: false)
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let current = box
        lock.unlock()
        current?.finish(isReachable: false)
    }
}

private final class ProbeOnceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false
    private var timeoutItem: DispatchWorkItem?
    private let connection: NWConnection
    private let continuation: CheckedContinuation<HostPortReachabilityProber.ProbeResult, Never>
    private let start: ContinuousClock.Instant

    init(
        connection: NWConnection,
        continuation: CheckedContinuation<HostPortReachabilityProber.ProbeResult, Never>,
        start: ContinuousClock.Instant
    ) {
        self.connection = connection
        self.continuation = continuation
        self.start = start
    }

    func setTimeout(_ item: DispatchWorkItem) {
        lock.lock()
        defer { lock.unlock() }
        if completed {
            item.cancel()
        } else {
            timeoutItem = item
        }
    }

    func finish(isReachable: Bool) {
        lock.lock()
        guard !completed else {
            lock.unlock()
            return
        }
        completed = true
        let timeout = timeoutItem
        timeoutItem = nil
        lock.unlock()

        timeout?.cancel()
        let elapsed = ContinuousClock.now - start
        let ms = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
        connection.stateUpdateHandler = nil
        connection.cancel()
        continuation.resume(
            returning: HostPortReachabilityProber.ProbeResult(
                isReachable: isReachable,
                latencyMs: isReachable ? max(1, ms) : nil
            )
        )
    }
}
