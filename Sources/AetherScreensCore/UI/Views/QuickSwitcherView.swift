import SwiftUI

/// Pure filtering & address-parsing engine for the Quick Switcher (`⌘K`).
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

        let savedRFBHostPorts = Set(
            devices
                .filter { $0.remoteProtocol == .rfb }
                .map { "\(DeviceListViewModel.normalizedHostKey($0.host)):\($0.port)" }
        )
        let unsavedNearby = nearbyMacs.filter { mac in
            !savedRFBHostPorts.contains("\(DeviceListViewModel.normalizedHostKey(mac.host)):\(mac.port)")
        }

        let matchedNearby = trimmed.isEmpty ? unsavedNearby : unsavedNearby.filter { mac in
            mac.name.localizedCaseInsensitiveContains(lowered)
                || mac.host.localizedCaseInsensitiveContains(lowered)
                || mac.displayHost.localizedCaseInsensitiveContains(lowered)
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

/// Theme-unified Command Palette (`⌘K`) with dynamic Color Study focus ring, keyboard navigation, and instant `IP:port` connect.
public struct QuickSwitcherView: View {
    @Environment(\.aetherTheme) private var themeSnapshot
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var languageSettings = AppLanguageSettings.shared
    @ObservedObject private var sessionRegistry = SessionRegistry.shared
    @ObservedObject public var viewModel: DeviceListViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var selectedRowID: String?
    @FocusState private var isSearchFocused: Bool

    public let onFocusSession: (UUID) -> Void
    public let onConnectDevice: (RemoteDevice, Bool) -> Void
    public let onConnectNearby: (DiscoveredMac) -> Void
    public let onQuickAddressConnect: (String, String, RemoteDevice.RemoteProtocol) -> Void

    private struct PaletteRow: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let badge: String
        let icon: String
        let deviceType: RemoteDevice.DeviceType?
        let isLive: Bool
        let observeAction: (() -> Void)?
        let primaryAction: () -> Void
    }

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

    private var tokens: AetherThemeTokens {
        themeSnapshot.tokens(for: colorScheme)
    }

    private var results: QuickSwitcherEngine.FilteredResults {
        QuickSwitcherEngine.filter(
            query: query,
            sessions: sessionRegistry.sessions,
            devices: viewModel.devices,
            nearbyMacs: viewModel.discoveredNearbyMacs
        )
    }

    private var flattenedRows: [PaletteRow] {
        var rows: [PaletteRow] = []
        let current = results

        if let target = current.quickConnectTarget,
           !current.savedDevices.contains(where: { $0.host.caseInsensitiveCompare(target.host) == .orderedSame && "\( $0.port )" == target.port }) {
            rows.append(PaletteRow(
                id: "quick-\(target.host)-\(target.port)",
                title: AppLocalization.format("Connect to %@", "\(target.host):\(target.port)"),
                subtitle: target.proto == .rdp
                    ? AppLocalization.string("Windows Remote Desktop (RDP)")
                    : AppLocalization.string("macOS / VNC (RFB)"),
                badge: AppLocalization.string("Quick Connect"),
                icon: "bolt.horizontal.fill",
                deviceType: nil,
                isLive: false,
                observeAction: nil,
                primaryAction: {
                    dismiss()
                    onQuickAddressConnect(target.host, target.port, target.proto)
                }
            ))
        }

        for entry in current.openSessions {
            rows.append(PaletteRow(
                id: "session-\(entry.id.uuidString)",
                title: entry.title,
                subtitle: entry.viewModel.device.displayAddress,
                badge: AppLocalization.string("Focus"),
                icon: "macwindow",
                deviceType: nil,
                isLive: true,
                observeAction: nil,
                primaryAction: {
                    dismiss()
                    onFocusSession(entry.id)
                }
            ))
        }

        for device in current.savedDevices {
            rows.append(PaletteRow(
                id: "device-\(device.id.uuidString)",
                title: device.name,
                subtitle: "\(device.displayAddress) · \(device.remoteProtocol == .rdp ? "RDP" : "VNC")",
                badge: device.tags.first ?? (device.remoteProtocol == .rdp ? "RDP" : "VNC"),
                icon: device.deviceType.systemIcon,
                deviceType: device.deviceType,
                isLive: false,
                observeAction: {
                    dismiss()
                    onConnectDevice(device, true)
                },
                primaryAction: {
                    dismiss()
                    onConnectDevice(device, false)
                }
            ))
        }

        for mac in current.nearbyMacs {
            rows.append(PaletteRow(
                id: "nearby-\(mac.id)",
                title: mac.name,
                subtitle: mac.displayAddress,
                badge: "Bonjour",
                icon: "dot.radiowaves.left.and.right",
                deviceType: .mac,
                isLive: false,
                observeAction: nil,
                primaryAction: {
                    dismiss()
                    onConnectNearby(mac)
                }
            ))
        }

        return rows
    }

    public var body: some View {
        let rows = flattenedRows
        let activeID = selectedRowID ?? rows.first?.id

        VStack(spacing: 12) {
            // Capsule Search Bar with Dynamic Theme Focus Ring
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(tokens.inkMutedColor)

                TextField(
                    AppLocalization.string("Search computers, tags, or enter host[:port]…"),
                    text: $query
                )
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(tokens.inkPrimaryColor)
                .focused($isSearchFocused)
                .onSubmit {
                    if let match = rows.first(where: { $0.id == activeID }) ?? rows.first {
                        match.primaryAction()
                    }
                }
                .accessibilityIdentifier("quick-switcher-search")

                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(tokens.inkMutedColor)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    dismiss()
                } label: {
                    Text("ESC")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(tokens.inkMutedColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(tokens.panelColor, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .frame(height: 42)
            .background(tokens.stageColor, in: Capsule())
            .overlay(
                Capsule().strokeBorder(tokens.ctaColor, lineWidth: 1.6)
            )

            // Filtered Results List
            if rows.isEmpty {
                VStack(spacing: 8) {
                    Text(AppLocalization.string("No matching computers"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(tokens.inkPrimaryColor)
                    Text(AppLocalization.string("Type an IP like 10.8.5.251:3389 to connect directly."))
                        .font(.system(size: 12))
                        .foregroundStyle(tokens.inkMutedColor)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(rows) { row in
                            let isSelected = (row.id == activeID)
                            HStack(spacing: 10) {
                                Button(action: row.primaryAction) {
                                    HStack(spacing: 11) {
                                        if row.isLive {
                                            Circle()
                                                .fill(Color(red: 0.19, green: 0.82, blue: 0.35))
                                                .frame(width: 8, height: 8)
                                                .frame(width: 20)
                                        } else if let devType = row.deviceType {
                                            AetherOSEmblemView(
                                                deviceType: devType,
                                                tokens: isSelected
                                                    ? AetherThemeTokens(
                                                        study: .pureMonochrome, position: 0.5, isDark: true,
                                                        t1: tokens.t1, t2: tokens.t2, t3: tokens.t3, t4: tokens.t4,
                                                        stageBg: tokens.stageBg, sidebarBg: tokens.sidebarBg, toolbarBg: tokens.toolbarBg,
                                                        panelBg: tokens.panelBg, tileSelectedBg: tokens.tileSelectedBg, tileHoverBg: tokens.tileHoverBg,
                                                        pillBg: tokens.pillBg, panelBorder: tokens.panelBorder, chipBg: tokens.chipBg,
                                                        chipBorder: tokens.chipBorder, ctaRgb: tokens.ctaRgb,
                                                        inkPrimary: AetherRGB(255, 255, 255), inkMuted: AetherRGB(240, 240, 245)
                                                    )
                                                    : tokens,
                                                size: 16
                                            )
                                            .frame(width: 20)
                                        } else {
                                            Image(systemName: row.icon)
                                                .font(.system(size: 13.5, weight: .medium))
                                                .foregroundStyle(isSelected ? .white : tokens.inkMutedColor)
                                                .frame(width: 20)
                                        }

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(row.title)
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundStyle(isSelected ? .white : tokens.inkPrimaryColor)
                                                .lineLimit(1)
                                            Text(row.subtitle)
                                                .font(.system(size: 11, design: .monospaced))
                                                .monospacedDigit()
                                                .foregroundStyle(isSelected ? Color.white.opacity(0.84) : tokens.inkMutedColor)
                                                .lineLimit(1)
                                        }

                                        Spacer(minLength: 8)

                                        Text(row.badge)
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(isSelected ? .white : tokens.inkMutedColor)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 2.5)
                                            .background(
                                                isSelected ? Color.white.opacity(0.20) : tokens.stageColor.opacity(0.75),
                                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            )
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if let observeAction = row.observeAction {
                                    Button(action: observeAction) {
                                        Image(systemName: "eye")
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .foregroundStyle(isSelected ? .white : tokens.inkMutedColor)
                                            .frame(width: 26, height: 26)
                                            .background(
                                                isSelected ? Color.white.opacity(0.18) : tokens.stageColor.opacity(0.65),
                                                in: Circle()
                                            )
                                    }
                                    .buttonStyle(.plain)
                                    .help(AppLocalization.string("Connect in Observe Mode"))
                                    .accessibilityLabel(AppLocalization.string("Connect in Observe Mode"))
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                isSelected ? tokens.ctaColor : Color.clear,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                            .onHover { hovering in
                                if hovering { selectedRowID = row.id }
                            }
                        }
                    }
                }
            }

            // Bottom Keyboard Hint Bar
            HStack {
                Text("↑↓ \(AppLocalization.string("Select"))   ↵ \(AppLocalization.string("Connect"))")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(tokens.inkMutedColor)
                Spacer()
                Button(AppLocalization.string("Close")) {
                    dismiss()
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(tokens.inkMutedColor)
                .buttonStyle(.plain)
            }
            .padding(.top, 4)
            .overlay(alignment: .top) {
                Rectangle().fill(tokens.panelBorderColor).frame(height: 0.75)
            }
        }
        .padding(16)
        .background(tokens.panelColor)
        #if os(macOS)
        .frame(width: 540, height: 420)
        .onKeyPress(.downArrow) {
            moveSelection(delta: 1, in: rows)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveSelection(delta: -1, in: rows)
            return .handled
        }
        #endif
        .onChange(of: query) { _, _ in
            selectedRowID = flattenedRows.first?.id
        }
        .onAppear {
            selectedRowID = flattenedRows.first?.id
            isSearchFocused = true
        }
    }

    private func moveSelection(delta: Int, in rows: [PaletteRow]) {
        guard !rows.isEmpty else { return }
        let currentIdx = rows.firstIndex(where: { $0.id == selectedRowID }) ?? 0
        let nextIdx = max(0, min(rows.count - 1, currentIdx + delta))
        selectedRowID = rows[nextIdx].id
    }
}
