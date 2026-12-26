import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Optional per-computer scaling override (nil falls back to `AppSessionPreferences`).
enum ComputerScalingOverride: String, CaseIterable, Identifiable {
    case appDefault = "App Default"
    case fit = "Fit to Window"
    case actualSize = "Actual Size"

    var id: String { rawValue }

    init(mode: RemoteDevice.DisplayScalingMode?) {
        switch mode {
        case .none: self = .appDefault
        case .some(.fit): self = .fit
        case .some(.actualSize): self = .actualSize
        }
    }

    var scalingMode: RemoteDevice.DisplayScalingMode? {
        switch self {
        case .appDefault: return nil
        case .fit: return .fit
        case .actualSize: return .actualSize
        }
    }
}

/// Visual summary banner at the top of the Computer Inspector sheet.
struct DeviceInspectorPreviewHeader: View {
    let deviceID: UUID?
    let name: String
    let host: String
    let port: String
    let deviceType: RemoteDevice.DeviceType
    let remoteProtocol: RemoteDevice.RemoteProtocol
    let hasSSH: Bool

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(gradient(for: deviceType))
                    .frame(width: 82, height: 54)
                if let deviceID, let thumb = ThumbnailStore.shared.cachedThumbnail(for: deviceID) {
                    Image(decorative: thumb, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 82, height: 54)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else {
                    Image(systemName: deviceType.systemIcon)
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(.white.opacity(0.9))
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (host.isEmpty ? AppLocalization.string("New Computer") : host) : name)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1)

                Text(verbatim: host.isEmpty ? "—" : "\(host):\(port)")
                    .font(.system(size: 12, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(remoteProtocol.rawValue)
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(remoteProtocol == .rdp ? .blue : .teal)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background((remoteProtocol == .rdp ? Color.blue : Color.teal).opacity(0.14), in: Capsule())

                    if hasSSH {
                        Label(AppLocalization.string("SSH"), systemImage: "lock.shield.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }

    private func gradient(for type: RemoteDevice.DeviceType) -> LinearGradient {
        let colors: [Color]
        switch type {
        case .mac: colors = [Color(red: 0.14, green: 0.17, blue: 0.30), Color(red: 0.23, green: 0.19, blue: 0.36)]
        case .windows: colors = [Color(red: 0.08, green: 0.18, blue: 0.33), Color(red: 0.11, green: 0.30, blue: 0.48)]
        case .linux: colors = [Color(red: 0.09, green: 0.20, blue: 0.18), Color(red: 0.14, green: 0.29, blue: 0.24)]
        case .other: colors = [Color(red: 0.15, green: 0.18, blue: 0.22), Color(red: 0.21, green: 0.24, blue: 0.29)]
        }
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// Shared RDP Resolution picker supporting presets plus custom width × height dimensions.
struct RDPResolutionPickerSection: View {
    static let presets = ["1920x1080", "2560x1440", "1680x1050", "1280x720", "3840x2160"]
    static let customTag = "custom"

    @Binding var selection: String
    @Binding var customWidth: String
    @Binding var customHeight: String

    var body: some View {
        Picker(AppLocalization.string("Resolution"), selection: $selection) {
            Text(AppLocalization.string("1920 × 1080 (1080p Full HD)")).tag("1920x1080")
            Text(AppLocalization.string("2560 × 1440 (2K QHD)")).tag("2560x1440")
            Text(AppLocalization.string("1680 × 1050 (16:10)")).tag("1680x1050")
            Text(AppLocalization.string("1280 × 720 (720p HD)")).tag("1280x720")
            Text(AppLocalization.string("3840 × 2160 (4K UHD)")).tag("3840x2160")
            Text(AppLocalization.string("Custom")).tag(Self.customTag)
        }

        if selection == Self.customTag {
            HStack(spacing: 8) {
                Text(AppLocalization.string("Width × Height"))
                    .foregroundStyle(.secondary)
                Spacer()
                TextField("1920", text: $customWidth)
                    .frame(width: 68)
                    .multilineTextAlignment(.trailing)
                    #if canImport(UIKit)
                    .keyboardType(.numberPad)
                    #endif
                Text("×")
                    .foregroundStyle(.secondary)
                TextField("1080", text: $customHeight)
                    .frame(width: 68)
                    .multilineTextAlignment(.trailing)
                    #if canImport(UIKit)
                    .keyboardType(.numberPad)
                    #endif
            }
        }
    }

    static func resolvedDimensions(selection: String, customWidth: String, customHeight: String) -> (width: Int, height: Int) {
        if selection == customTag {
            let w = min(8192, max(640, Int(customWidth.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1920))
            let h = min(8192, max(480, Int(customHeight.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1080))
            return (w, h)
        }
        let dims = selection.split(separator: "x").compactMap { Int($0) }
        return dims.count == 2 ? (dims[0], dims[1]) : (1920, 1080)
    }
}

/// Shared RDP folder path field with native macOS directory picker (`NSOpenPanel`).
struct RDPSharedFolderFields: View {
    @Binding var sharedDirectoryPath: String
    @Binding var sharedDirectoryReadOnly: Bool

    var body: some View {
        HStack(spacing: 8) {
            TextField(AppLocalization.string("Shared Folder Path (Optional)"), text: $sharedDirectoryPath)
                .autocorrectionDisabled()
            #if os(macOS)
            Button(AppLocalization.string("Browse…")) {
                let panel = NSOpenPanel()
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.allowsMultipleSelection = false
                if !sharedDirectoryPath.isEmpty {
                    panel.directoryURL = URL(fileURLWithPath: sharedDirectoryPath)
                }
                if panel.runModal() == .OK, let url = panel.url {
                    sharedDirectoryPath = url.path
                }
            }
            if !sharedDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button {
                    sharedDirectoryPath = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(AppLocalization.string("Clear"))
            }
            #endif
        }
        if !sharedDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Toggle(AppLocalization.string("Share as Read-Only"), isOn: $sharedDirectoryReadOnly)
        }
    }
}

/// Inline TCP connection test row for verifying reachability before saving.
struct ConnectionProbeButtonRow: View {
    enum ProbeState: Equatable {
        case idle
        case probing
        case reachable(Int?)
        case unreachable
    }

    let host: String
    let portString: String
    let deviceType: RemoteDevice.DeviceType
    let remoteProtocol: RemoteDevice.RemoteProtocol
    let ssh: SSHConnectionSettings?

    @State private var probeState: ProbeState = .idle

    private var canProbe: Bool {
        !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (UInt16(portString.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0) > 0
    }

    var body: some View {
        HStack {
            Button {
                runProbe()
            } label: {
                Label(AppLocalization.string("Test Connection"), systemImage: "wave.3.right")
            }
            .disabled(!canProbe || probeState == .probing)

            Spacer()

            switch probeState {
            case .idle:
                EmptyView()
            case .probing:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(AppLocalization.string("Testing…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .reachable(let ms):
                HStack(spacing: 5) {
                    Circle().fill(Color.green).frame(width: 7, height: 7)
                    Text(ms.map { AppLocalization.format("Reachable (%d ms)", $0) } ?? AppLocalization.string("Reachable"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                }
            case .unreachable:
                HStack(spacing: 5) {
                    Circle().fill(Color.red).frame(width: 7, height: 7)
                    Text(AppLocalization.string("Unreachable"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.red)
                }
            }
        }
    }

    private func runProbe() {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = UInt16(portString.trimmingCharacters(in: .whitespacesAndNewlines)), port > 0 else { return }
        probeState = .probing
        let dev = RemoteDevice(
            name: trimmedHost,
            host: trimmedHost,
            port: port,
            deviceType: deviceType,
            remoteProtocol: remoteProtocol,
            ssh: ssh
        )
        Task {
            let result = await HostPortReachabilityProber().probe(device: dev)
            await MainActor.run {
                probeState = result.isReachable ? .reachable(result.latencyMs) : .unreachable
            }
        }
    }
}
