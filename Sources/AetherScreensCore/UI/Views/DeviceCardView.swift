import SwiftUI

/// Screens 5-inspired computer preview card with OS-specific ambient artwork,
/// live session indicator, and hover quick actions (Connect / Observe / Edit).
public struct DeviceCardView: View {
    @ObservedObject private var languageSettings = AppLanguageSettings.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var thumbnail: CGImage?
    @State private var thumbnailRevision: UInt64 = 0
    @State private var isVisible = false
    @State private var isHovered = false

    private struct ThumbnailRequest: Hashable {
        let deviceID: UUID
        let revision: UInt64
        let lastConnected: Date?
    }

    public let device: RemoteDevice
    public var latencyMs: Int? = nil
    public var isActiveSession: Bool = false
    public let onConnect: () -> Void
    public var onObserve: (() -> Void)? = nil
    public var onEdit: (() -> Void)? = nil
    public var onWake: (() -> Void)? = nil

    public init(
        device: RemoteDevice,
        latencyMs: Int? = nil,
        isActiveSession: Bool = false,
        onConnect: @escaping () -> Void,
        onObserve: (() -> Void)? = nil,
        onEdit: (() -> Void)? = nil,
        onWake: (() -> Void)? = nil
    ) {
        self.device = device
        self.latencyMs = latencyMs
        self.isActiveSession = isActiveSession
        self.onConnect = onConnect
        self.onObserve = onObserve
        self.onEdit = onEdit
        self.onWake = onWake
        _thumbnail = State(initialValue: ThumbnailStore.shared.cachedThumbnail(for: device.id))
    }

    public var body: some View {
        Button(action: onConnect) {
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    previewSurface

                    VStack {
                        cardHeaderBadges
                        Spacer()
                        previewFooterBadges
                    }
                    .padding(10)

                    #if os(macOS)
                    if isHovered {
                        hoverActionsOverlay
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }
                    #endif
                }
                .frame(height: 154)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.white.opacity(isHovered ? 0.16 : 0.08), lineWidth: 0.75)
                }

                HStack(alignment: .center, spacing: 8) {
                    cardDetails
                    Spacer(minLength: 4)
                    if let mac = device.macAddress, !mac.isEmpty, let onWake {
                        Button(action: onWake) {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.orange)
                                .frame(width: 28, height: 28)
                                .background(Color.orange.opacity(0.14), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help(AppLocalization.string("Wake Mac (WOL)"))
                        .accessibilityLabel(AppLocalization.string("Wake Mac (WOL)"))
                    }
                }
                .padding(.horizontal, 4)
                .padding(.top, 12)
                .padding(.bottom, 4)
            }
            .padding(10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(
                        isActiveSession
                            ? Color.green.opacity(0.45)
                            : (isHovered ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08)),
                        lineWidth: isHovered || isActiveSession ? 1.25 : 1
                    )
            }
            .shadow(color: .black.opacity(isHovered ? 0.16 : 0.06), radius: isHovered ? 18 : 12, y: isHovered ? 8 : 4)
        }
        .buttonStyle(ControlPressStyle(pressedScale: 0.985))
        .onHover { hovering in
            if reduceMotion {
                isHovered = hovering
            } else {
                withAnimation(.easeOut(duration: 0.16)) {
                    isHovered = hovering
                }
            }
        }
        .accessibilityLabel(AppLocalization.format("Connect to %@", device.name))
        .accessibilityValue(AppLocalization.string(thumbnail == nil ? "No desktop preview" : "Desktop preview available"))
        .onAppear {
            isVisible = true
            if let cached = ThumbnailStore.shared.cachedThumbnail(for: device.id) { thumbnail = cached }
            thumbnailRevision &+= 1
        }
        .onDisappear {
            isVisible = false
            thumbnail = nil
            isHovered = false
        }
        .task(id: ThumbnailRequest(deviceID: device.id, revision: thumbnailRevision, lastConnected: device.lastConnected)) {
            let loaded = await ThumbnailStore.shared.loadThumbnail(for: device.id)
            guard !Task.isCancelled, isVisible else { return }
            let current = ThumbnailStore.shared.cachedThumbnail(for: device.id) ?? loaded
            updateThumbnail(current)
        }
        .onReceive(ThumbnailStore.shared.updates.receive(on: DispatchQueue.main)) { id in
            guard isVisible, id == device.id else { return }
            if let cached = ThumbnailStore.shared.cachedThumbnail(for: id) {
                updateThumbnail(cached)
            } else {
                thumbnailRevision &+= 1
            }
        }
    }

    @ViewBuilder
    private var previewSurface: some View {
        ZStack {
            ambientWallpaper(for: device.deviceType)

            if let thumbnail {
                Image(decorative: thumbnail, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(height: 154)
                    .clipped()
                    .overlay {
                        LinearGradient(
                            colors: [
                                Color.black.opacity(0.22),
                                Color.clear,
                                Color.black.opacity(0.28)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    .transition(.opacity)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: device.deviceType.systemIcon)
                        .font(.system(size: 36, weight: .ultraLight))
                        .foregroundStyle(.white.opacity(0.88))
                    Text(AppLocalization.string(device.deviceType.rawValue).uppercased())
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .tracking(2.2)
                        .foregroundStyle(.white.opacity(0.55))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func ambientWallpaper(for type: RemoteDevice.DeviceType) -> some View {
        let colors: [Color]
        let glow: Color
        switch type {
        case .mac:
            colors = [Color(red: 0.14, green: 0.17, blue: 0.30), Color(red: 0.23, green: 0.19, blue: 0.36)]
            glow = Color(red: 0.42, green: 0.48, blue: 0.95).opacity(0.26)
        case .windows:
            colors = [Color(red: 0.08, green: 0.18, blue: 0.33), Color(red: 0.11, green: 0.30, blue: 0.48)]
            glow = Color(red: 0.25, green: 0.68, blue: 0.96).opacity(0.26)
        case .linux:
            colors = [Color(red: 0.09, green: 0.20, blue: 0.18), Color(red: 0.14, green: 0.29, blue: 0.24)]
            glow = Color(red: 0.26, green: 0.78, blue: 0.56).opacity(0.22)
        case .other:
            colors = [Color(red: 0.15, green: 0.18, blue: 0.22), Color(red: 0.21, green: 0.24, blue: 0.29)]
            glow = Color.white.opacity(0.10)
        }
        return ZStack {
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [glow, .clear], center: .topTrailing, startRadius: 10, endRadius: 150)
        }
    }

    #if os(macOS)
    private var hoverActionsOverlay: some View {
        HStack(spacing: 8) {
            Button(action: onConnect) {
                Label(
                    AppLocalization.string(isActiveSession ? "Focus" : "Connect"),
                    systemImage: isActiveSession ? "macwindow" : "play.fill"
                )
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.accentColor, in: Capsule())
            }
            .buttonStyle(.plain)

            if let onObserve {
                Button(action: onObserve) {
                    Image(systemName: "eye")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(.black.opacity(0.65), in: Circle())
                }
                .buttonStyle(.plain)
                .help(AppLocalization.string("Connect in Observe Mode"))
                .accessibilityLabel(AppLocalization.string("Connect in Observe Mode"))
            }

            if let onEdit {
                Button(action: onEdit) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(.black.opacity(0.65), in: Circle())
                }
                .buttonStyle(.plain)
                .help(AppLocalization.string("Edit Computer..."))
                .accessibilityLabel(AppLocalization.string("Edit Computer..."))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay {
            Capsule().strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
    }
    #endif

    private func updateThumbnail(_ current: CGImage?) {
        guard thumbnail !== current else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            thumbnail = current
        }
    }

    private var cardHeaderBadges: some View {
        HStack(spacing: 6) {
            if device.isFavorite {
                Image(systemName: "star.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.yellow)
                    .padding(6)
                    .background(.black.opacity(0.58), in: Circle())
            }
            if isActiveSession {
                HStack(spacing: 4) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 6, height: 6)
                    Text(AppLocalization.string("Live"))
                        .font(.system(size: 10, weight: .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.black.opacity(0.65), in: Capsule())
            }
            Spacer()
            HStack(spacing: 5) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 6, height: 6)
                if let latencyMs {
                    Text("\(latencyMs) ms")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                } else {
                    Text(AppLocalization.string(statusTextKey))
                        .font(.system(size: 10.5, weight: .semibold))
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(.black.opacity(0.58), in: Capsule())
        }
    }

    private var statusDotColor: Color {
        if latencyMs != nil { return Color(red: 0.30, green: 0.77, blue: 0.53) }
        if device.isTailscaleNode && device.isOnline { return Color(red: 0.30, green: 0.77, blue: 0.53) }
        return .gray
    }

    private var statusTextKey: String {
        if device.isTailscaleNode {
            return device.isOnline ? "Tailnet Online" : "Tailnet Offline"
        }
        return device.isOnline ? "Saved" : "Offline"
    }

    private var previewFooterBadges: some View {
        HStack(spacing: 5) {
            Text(device.remoteProtocol.rawValue)
                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(.black.opacity(0.5), in: Capsule())

            if device.ssh != nil {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(4.5)
                    .background(.black.opacity(0.5), in: Circle())
            }

            if let dir = device.sharedDirectoryPath, !dir.isEmpty {
                Image(systemName: "folder.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(4.5)
                    .background(.black.opacity(0.5), in: Circle())
            }

            if device.defaultObserveOnly == true {
                Image(systemName: "eye.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.orange)
                    .padding(4.5)
                    .background(.black.opacity(0.5), in: Circle())
            }

            Spacer()
        }
    }

    private var cardDetails: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(device.name)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            // Separate texts let a long host truncate while the port stays visible.
            HStack(spacing: 0) {
                Text(device.host.contains(":") ? "[\(device.host)]" : device.host)
                    .truncationMode(.middle)
                Text(":" + String(device.port))
                    .layoutPriority(1)
            }
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.secondary)
            .lineLimit(1)

            if let lastConnected = device.lastConnected {
                Text(Self.relativeDateString(lastConnected, locale: languageSettings.locale))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary.opacity(0.8))
                    .lineLimit(1)
            } else if let notes = device.notes, !notes.isEmpty {
                Text(notes)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary.opacity(0.85))
                    .lineLimit(1)
            }

            if !device.tags.isEmpty {
                HStack(spacing: 4) {
                    ForEach(device.tags.prefix(3), id: \.self) { tag in
                        Text(tag)
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                    }
                }
            }
        }
    }

    public static func relativeDateString(_ date: Date, now: Date = Date(), locale: Locale) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.locale = locale
        return formatter.localizedString(for: date, relativeTo: now)
    }
}
