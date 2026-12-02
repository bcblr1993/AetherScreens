import SwiftUI

/// Pure filtering & address-parsing engine for the Screens 5 Quick Switcher (`⌘K`).
public enum QuickSwitcherEngine {
    public struct FilteredResults {
        public let openSessions: [SessionRegistry.Entry]
        public let savedDevices: [RemoteDevice]
        public let nearbyMacs: [DiscoveredMac]
        public let quickConnectTarget: (host: String, port: String, proto: RemoteDevice.RemoteProtocol)?
    }

    public static func filter(
        query: String,
        sessions: [SessionRegistry.Entry],
        devices: [RemoteDevice],
        nearbyMacs: [DiscoveredMac]
    ) -> FilteredResults {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()

        let matchedSessions = trimmed.isEmpty ? sessions : sessions.filter {
            $0.title.localizedCaseInsensitiveContains(lowered)
                || $0.viewModel.device.host.localizedCaseInsensitiveContains(lowered)
        }

        let matchedDevices = trimmed.isEmpty ? devices : devices.filter { dev in
            dev.name.localizedCaseInsensitiveContains(lowered)
                || dev.host.localizedCaseInsensitiveContains(lowered)
                || (dev.username?.localizedCaseInsensitiveContains(lowered) ?? false)
                || (dev.notes?.localizedCaseInsensitiveContains(lowered) ?? false)
                || dev.tags.contains(where: { $0.localizedCaseInsensitiveContains(lowered) })
        }

        let matchedNearby = trimmed.isEmpty ? nearbyMacs : nearbyMacs.filter { mac in
            mac.name.localizedCaseInsensitiveContains(lowered)
                || mac.host.localizedCaseInsensitiveContains(lowered)
        }

        let quickTarget = parseQuickTarget(trimmed)
        return FilteredResults(
            openSessions: matchedSessions,
            savedDevices: matchedDevices,
            nearbyMacs: matchedNearby,
            quickConnectTarget: quickTarget
        )
    }

    public static func parseQuickTarget(_ raw: String) -> (host: String, port: String, proto: RemoteDevice.RemoteProtocol)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        if let colon = trimmed.lastIndex(of: ":"), !trimmed.hasPrefix("[") || trimmed.contains("]:") {
            let hostPart = String(trimmed[..<colon])
            let portPart = String(trimmed[trimmed.index(after: colon)...])
            if let port = UInt16(portPart), port > 0,
               ConnectionRequest(host: hostPart, port: portPart) != nil {
                return (hostPart, portPart, port == 3389 ? .rdp : .rfb)
            }
        }
        guard (trimmed.contains(".") || trimmed.caseInsensitiveCompare("localhost") == .orderedSame),
              ConnectionRequest(host: trimmed, port: "5900") != nil else {
            return nil
        }
        return (trimmed, "5900", .rfb)
    }
}

/// Spotlight-style Quick Switcher (`⌘K`) for jumping between open sessions, saved computers, and nearby Macs.
public struct QuickSwitcherView: View {
    @ObservedObject private var languageSettings = AppLanguageSettings.shared
    @ObservedObject private var sessionRegistry = SessionRegistry.shared
    @ObservedObject public var viewModel: DeviceListViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @FocusState private var isSearchFocused: Bool

    public let onFocusSession: (UUID) -> Void
    public let onConnectDevice: (RemoteDevice, Bool) -> Void
    public let onConnectNearby: (DiscoveredMac) -> Void
    public let onQuickAddressConnect: (String, String, RemoteDevice.RemoteProtocol) -> Void

    public init(
        viewModel: DeviceListViewModel,
        onFocusSession: @escaping (UUID) -> Void,
        onConnectDevice: @escaping (RemoteDevice, Bool) -> Void,
        onConnectNearby: @escaping (DiscoveredMac) -> Void,
        onQuickAddressConnect: @escaping (String, String, RemoteDevice.RemoteProtocol) -> Void
    ) {
        self.viewModel = viewModel
        self.onFocusSession = onFocusSession
        self.onConnectDevice = onConnectDevice
        self.onConnectNearby = onConnectNearby
        self.onQuickAddressConnect = onQuickAddressConnect
    }

    private var results: QuickSwitcherEngine.FilteredResults {
        QuickSwitcherEngine.filter(
            query: query,
            sessions: sessionRegistry.sessions,
            devices: viewModel.devices,
            nearbyMacs: viewModel.discoveredNearbyMacs
        )
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField(AppLocalization.string("Search computers, tags, or enter host[:port]…"), text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15))
                        .focused($isSearchFocused)
                        .onSubmit { activatePrimaryMatch() }
                        .accessibilityIdentifier("quick-switcher-search")
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.bar)

                Divider()

                List {
                    if !results.openSessions.isEmpty {
                        Section(AppLocalization.string("Open Sessions")) {
                            ForEach(results.openSessions) { entry in
                                Button {
                                    dismiss()
                                    onFocusSession(entry.id)
                                } label: {
                                    HStack(spacing: 10) {
                                        Circle()
                                            .fill(entry.viewModel.sessionState == .connected ? Color.green : Color.orange)
                                            .frame(width: 8, height: 8)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(entry.title)
                                                .font(.system(size: 13.5, weight: .semibold))
                                            Text("\(entry.viewModel.device.host):\(entry.viewModel.device.port)")
                                                .font(.system(size: 11, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text(AppLocalization.string("Focus"))
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if !results.savedDevices.isEmpty {
                        Section(AppLocalization.string("Saved Computers")) {
                            ForEach(results.savedDevices) { device in
                                HStack(spacing: 10) {
                                    Button {
                                        dismiss()
                                        onConnectDevice(device, false)
                                    } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: device.deviceType.systemIcon)
                                                .font(.system(size: 15))
                                                .foregroundStyle(.secondary)
                                                .frame(width: 22)
                                            VStack(alignment: .leading, spacing: 2) {
                                                HStack(spacing: 6) {
                                                    Text(device.name)
                                                        .font(.system(size: 13.5, weight: .semibold))
                                                    if device.isFavorite {
                                                        Image(systemName: "star.fill")
                                                            .font(.system(size: 10))
                                                            .foregroundStyle(.yellow)
                                                    }
                                                }
                                                Text("\(device.host):\(device.port) · \(device.remoteProtocol.rawValue)")
                                                    .font(.system(size: 11, design: .monospaced))
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        dismiss()
                                        onConnectDevice(device, true)
                                    } label: {
                                        Image(systemName: "eye")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                            .padding(6)
                                            .background(Color.secondary.opacity(0.12), in: Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .help(AppLocalization.string("Connect in Observe Mode"))
                                    .accessibilityLabel(AppLocalization.string("Connect in Observe Mode"))
                                }
                            }
                        }
                    }

                    if !results.nearbyMacs.isEmpty {
                        Section(AppLocalization.string("Nearby (Bonjour)")) {
                            ForEach(results.nearbyMacs) { mac in
                                Button {
                                    dismiss()
                                    onConnectNearby(mac)
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "dot.radiowaves.left.and.right")
                                            .foregroundStyle(Color.accentColor)
                                            .frame(width: 22)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(mac.name)
                                                .font(.system(size: 13.5, weight: .semibold))
                                            Text("\(mac.host):\(mac.port)")
                                                .font(.system(size: 11, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text(AppLocalization.string("Connect"))
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if let target = results.quickConnectTarget {
                        Section(AppLocalization.string("Quick Connect")) {
                            Button {
                                dismiss()
                                onQuickAddressConnect(target.host, target.port, target.proto)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "bolt.horizontal.circle.fill")
                                        .foregroundStyle(Color.accentColor)
                                        .frame(width: 22)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(AppLocalization.format("Connect to %@", "\(target.host):\(target.port)"))
                                            .font(.system(size: 13.5, weight: .semibold))
                                        Text(target.proto == .rdp ? AppLocalization.string("Windows Remote Desktop (RDP)") : AppLocalization.string("macOS / VNC (RFB)"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .listStyle(.inset)
            }
            .navigationTitle(AppLocalization.string("Quick Switcher"))
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLocalization.string("Close")) { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 540, minHeight: 380, idealHeight: 420)
        #endif
        .onAppear { isSearchFocused = true }
    }

    private func activatePrimaryMatch() {
        let current = results
        if let session = current.openSessions.first {
            dismiss()
            onFocusSession(session.id)
        } else if let device = current.savedDevices.first {
            dismiss()
            onConnectDevice(device, false)
        } else if let mac = current.nearbyMacs.first {
            dismiss()
            onConnectNearby(mac)
        } else if let target = current.quickConnectTarget {
            dismiss()
            onQuickAddressConnect(target.host, target.port, target.proto)
        }
    }
}
