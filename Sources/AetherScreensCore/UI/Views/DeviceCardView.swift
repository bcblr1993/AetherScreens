import SwiftUI

/// Jump Desktop-inspired frameless computer tile with dynamic theme synchronization,
/// tactile hover lift, center frosted Play pill, pulse-ring launch feedback, and top-right '...' quick menu.
public struct DeviceCardView: View {
    @Environment(\.aetherTheme) private var themeSnapshot
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var thumbnail: CGImage?
    @State private var thumbnailRevision: UInt64 = 0
    @State private var isVisible = false
    @State private var isHovered = false
    @State private var isPulsingLaunch = false
    @State private var liveDotBreathing = false

    private struct ThumbnailRequest: Hashable {
        let deviceID: UUID
        let revision: UInt64
        let lastConnected: Date?
    }

    public let device: RemoteDevice
    public var latencyMs: Int? = nil
    public var isActiveSession: Bool = false
    public var isSelected: Bool = false
    public let onConnect: () -> Void
    public var onSelect: (() -> Void)? = nil
    public var onObserve: (() -> Void)? = nil
    public var onEdit: (() -> Void)? = nil
    public var onWake: (() -> Void)? = nil
    public var onDelete: (() -> Void)? = nil

    public init(
        device: RemoteDevice,
        latencyMs: Int? = nil,
        isActiveSession: Bool = false,
        isSelected: Bool = false,
        onConnect: @escaping () -> Void,
        onSelect: (() -> Void)? = nil,
        onObserve: (() -> Void)? = nil,
        onEdit: (() -> Void)? = nil,
        onWake: (() -> Void)? = nil,
        onDelete: (() -> Void)? = nil
    ) {
        self.device = device
        self.latencyMs = latencyMs
        self.isActiveSession = isActiveSession
        self.isSelected = isSelected
        self.onConnect = onConnect
        self.onSelect = onSelect
        self.onObserve = onObserve
        self.onEdit = onEdit
        self.onWake = onWake
        self.onDelete = onDelete
        _thumbnail = State(initialValue: ThumbnailStore.shared.cachedThumbnail(for: device.id))
    }

    private var tokens: AetherThemeTokens {
        themeSnapshot.tokens(for: colorScheme)
    }

    private var showsSecondaryHostLine: Bool {
        let trimmedName = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHost = device.displayHost
        guard !trimmedName.isEmpty, !trimmedHost.isEmpty else { return false }
        return trimmedName.caseInsensitiveCompare(trimmedHost) != .orderedSame
            && !trimmedName.localizedCaseInsensitiveContains(trimmedHost)
    }

    private var tileBackgroundColor: Color {
        if isSelected {
            return tokens.tileSelectedColor
        }
        if isHovered {
            return tokens.tileHoverColor
        }
        return Color.clear
    }

    public var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: triggerConnectWithPulse) {
                VStack(spacing: 10) {
                    // 1. Clean Visual Center: Pure 16:10 Live Snapshot OR Pure OS Geometric Emblem
                    ZStack {
                        if let thumbnail {
                            Image(decorative: thumbnail, scale: 1.0)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 150, height: 94)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(
                                            isActiveSession
                                                ? Color(red: 0.19, green: 0.82, blue: 0.35).opacity(0.65)
                                                : tokens.chipBorderColor.opacity(isHovered || isSelected ? 0.85 : 0.45),
                                            lineWidth: isActiveSession ? 1.2 : 0.8
                                        )
                                }
                                .shadow(color: .black.opacity(tokens.isDark ? 0.28 : 0.12), radius: 8, y: 3)
                                .scaleEffect(isHovered && !reduceMotion ? 1.02 : 1.0)
                        } else {
                            AetherOSEmblemView(deviceType: device.deviceType, tokens: tokens, size: 56)
                                .scaleEffect(isHovered && !reduceMotion ? 1.05 : 1.0)
                        }

                        // Signature Jump Desktop Center Play Pill on Hover
                        #if os(macOS)
                        if isHovered {
                            HStack(spacing: 4) {
                                Image(systemName: isActiveSession ? "macwindow" : "play.fill")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                            .frame(width: 44, height: 32)
                            .background(tokens.ctaColor.opacity(0.94), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.75)
                            )
                            .shadow(color: .black.opacity(0.32), radius: 8, y: 3)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.90)))
                        }
                        #endif
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 98)

                    // 2. Crisp Bottom Name / IP Capsule (Zero badge clutter)
                    VStack(spacing: 3) {
                        HStack(spacing: 5) {
                            if isActiveSession {
                                Circle()
                                    .fill(Color(red: 0.19, green: 0.82, blue: 0.35))
                                    .frame(width: 6.5, height: 6.5)
                                    .scaleEffect(liveDotBreathing && !reduceMotion ? 0.86 : 1.0)
                                    .opacity(liveDotBreathing && !reduceMotion ? 0.55 : 1.0)
                            } else if let latencyMs {
                                Circle()
                                    .fill(Color(red: 0.19, green: 0.82, blue: 0.35))
                                    .frame(width: 5.5, height: 5.5)
                                    .help("\(latencyMs) ms")
                            }

                            Text(device.name)
                                .font(.system(size: 12.5, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(tokens.inkPrimaryColor)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3.5)
                        .background(
                            (isSelected ? tokens.chipColor : tokens.pillColor),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(isSelected ? tokens.chipBorderColor : Color.clear, lineWidth: 0.75)
                        )

                        if showsSecondaryHostLine {
                            Text(device.displayHost)
                                .font(.system(size: 11, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(tokens.inkMutedColor)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity)
                .background(
                    tileBackgroundColor,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            isSelected
                                ? tokens.chipBorderColor
                                : (isHovered ? tokens.panelBorderColor : Color.clear),
                            lineWidth: isSelected ? 1.0 : 0.75
                        )
                }
                .overlay {
                    if isPulsingLaunch && !reduceMotion {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(tokens.ctaColor, lineWidth: 2)
                            .scaleEffect(isPulsingLaunch ? 1.08 : 0.94)
                            .opacity(isPulsingLaunch ? 0.0 : 0.9)
                    }
                }
                .offset(y: isHovered && !reduceMotion ? -2 : 0)
            }
            .buttonStyle(ControlPressStyle(pressedScale: 0.975))
            .accessibilityLabel(AppLocalization.format("Connect to %@", device.name))
            .accessibilityValue(AppLocalization.string(thumbnail == nil ? "No desktop preview" : "Desktop preview available"))

            // 3. Subtle Top-Right '...' Action Menu on Hover
            #if os(macOS)
            if isHovered || isSelected {
                Menu {
                    Button(action: triggerConnectWithPulse) {
                        Label(
                            AppLocalization.string(isActiveSession ? "Focus" : "Connect"),
                            systemImage: isActiveSession ? "macwindow" : "play.fill"
                        )
                    }
                    if let onObserve {
                        Button(action: onObserve) {
                            Label(AppLocalization.string("Connect in Observe Mode"), systemImage: "eye")
                        }
                    }
                    if let onEdit {
                        Button(action: onEdit) {
                            Label(AppLocalization.string("Edit Computer..."), systemImage: "slider.horizontal.3")
                        }
                    }
                    if let mac = device.macAddress, !mac.isEmpty, let onWake {
                        Button(action: onWake) {
                            Label(AppLocalization.string("Wake Mac (WOL)"), systemImage: "bolt.fill")
                        }
                    }
                    if let onDelete {
                        Divider()
                        Button(role: .destructive, action: onDelete) {
                            Label(AppLocalization.string("Delete"), systemImage: "trash")
                        }
                    }
                } label: {
                    Image(nsImage: AetherMacMenuIcon.image(symbol: "ellipsis", width: 26, height: 22, pointSize: 11, weight: .semibold))
                        .foregroundStyle(tokens.inkPrimaryColor)
                        .frame(width: 26, height: 22)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .tint(tokens.inkPrimaryColor)
                .fixedSize()
                .background(tokens.panelColor.opacity(0.92), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(tokens.chipBorderColor, lineWidth: 0.75)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .padding(8)
                .accessibilityLabel(AppLocalization.string("More Actions"))
            }
            #endif
        }
        .onHover { hovering in
            if reduceMotion {
                isHovered = hovering
            } else {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.84)) {
                    isHovered = hovering
                }
            }
        }
        .onAppear {
            isVisible = true
            if let cached = ThumbnailStore.shared.cachedThumbnail(for: device.id) { thumbnail = cached }
            thumbnailRevision &+= 1
            if isActiveSession && !reduceMotion {
                withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                    liveDotBreathing = true
                }
            }
        }
        .onChange(of: isActiveSession) { _, active in
            guard !reduceMotion else { return }
            if active {
                withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                    liveDotBreathing = true
                }
            } else {
                liveDotBreathing = false
            }
        }
        .onDisappear {
            isVisible = false
            thumbnail = nil
            isHovered = false
            liveDotBreathing = false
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

    private func triggerConnectWithPulse() {
        onSelect?()
        if !reduceMotion {
            isPulsingLaunch = false
            withAnimation(.easeOut(duration: 0.45)) {
                isPulsingLaunch = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.48) {
                isPulsingLaunch = false
            }
        }
        onConnect()
    }

    private func updateThumbnail(_ current: CGImage?) {
        guard thumbnail !== current else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            thumbnail = current
        }
    }

    public static func relativeDateString(_ date: Date, now: Date = Date(), locale: Locale) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.locale = locale
        return formatter.localizedString(for: date, relativeTo: now)
    }
}
