import SwiftUI

/// Sheet displaying recent connection sessions, durations, protocols, and outcomes.
public struct ConnectionHistorySheet: View {
    @Environment(\.aetherTheme) private var themeSnapshot
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var languageSettings = AppLanguageSettings.shared
    @ObservedObject private var store: ConnectionHistoryStore
    @Environment(\.dismiss) private var dismiss
    public let filterDevice: RemoteDevice?

    private var tokens: AetherThemeTokens {
        themeSnapshot.tokens(for: colorScheme)
    }

    @MainActor
    public init(store: ConnectionHistoryStore? = nil, filterDevice: RemoteDevice? = nil) {
        self.store = store ?? .shared
        self.filterDevice = filterDevice
    }

    private var displayedEntries: [ConnectionHistoryEntry] {
        if let filterDevice {
            return store.entries(for: filterDevice.id)
        }
        return store.entries
    }

    private var headerTitle: String {
        filterDevice.map { "\(AppLocalization.string("Connection History")) — \($0.name)" }
            ?? AppLocalization.string("Connection History")
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Modal Header
            HStack(spacing: 12) {
                Text(headerTitle)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tokens.inkPrimaryColor)
                    .lineLimit(1)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tokens.inkMutedColor)
                        .frame(width: 26, height: 26)
                        .background(tokens.stageColor, in: Circle())
                        .overlay(Circle().strokeBorder(tokens.panelBorderColor, lineWidth: 0.8))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(AppLocalization.string("Close"))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(tokens.panelColor)
            .overlay(alignment: .bottom) {
                Rectangle().fill(tokens.panelBorderColor).frame(height: 0.8)
            }

            if displayedEntries.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 36, weight: .light))
                        .foregroundStyle(tokens.inkMutedColor)
                    Text(AppLocalization.string("No connection history yet."))
                        .font(.subheadline)
                        .foregroundStyle(tokens.inkMutedColor)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(displayedEntries.enumerated()), id: \.element.id) { index, entry in
                            HStack(spacing: 12) {
                                Circle()
                                    .fill(color(for: entry.outcome))
                                    .frame(width: 8, height: 8)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(entry.deviceName)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(tokens.inkPrimaryColor)
                                        Text(entry.remoteProtocol.rawValue)
                                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                            .foregroundStyle(tokens.ctaColor)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(tokens.ctaColor.opacity(0.12), in: Capsule())
                                    }
                                    Text(verbatim: "\(entry.host):\(entry.port)")
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .monospacedDigit()
                                        .foregroundStyle(tokens.inkMutedColor)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 3) {
                                    Text(entry.startedAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.system(size: 11))
                                        .monospacedDigit()
                                        .foregroundStyle(tokens.inkMutedColor)
                                    if let secs = entry.durationSeconds {
                                        Text(Self.formatDuration(secs))
                                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                                            .monospacedDigit()
                                            .foregroundStyle(tokens.inkPrimaryColor)
                                    } else {
                                        Text(AppLocalization.string(entry.outcome.rawValue))
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(tokens.inkMutedColor)
                                    }
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            if index < displayedEntries.count - 1 {
                                Rectangle()
                                    .fill(tokens.panelBorderColor)
                                    .frame(height: 0.75)
                                    .padding(.leading, 34)
                            }
                        }
                    }
                    .background(tokens.panelColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(tokens.panelBorderColor, lineWidth: 0.85)
                    )
                    .padding(18)
                }
            }

            // Unified Footer
            HStack(spacing: 10) {
                if !store.entries.isEmpty {
                    Button(AppLocalization.string("Clear History"), role: .destructive) {
                        store.clearAll()
                    }
                    .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens))
                }
                Spacer()
                Button(AppLocalization.string("Done")) {
                    dismiss()
                }
                .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: tokens))
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 13)
            .background(tokens.panelColor)
            .overlay(alignment: .top) {
                Rectangle().fill(tokens.panelBorderColor).frame(height: 0.8)
            }
        }
        .background(tokens.stageColor)
        .environment(\.locale, languageSettings.locale)
        #if os(macOS)
        .frame(width: 540, height: 460)
        #endif
    }

    private func color(for outcome: ConnectionHistoryEntry.Outcome) -> Color {
        switch outcome {
        case .active: return .blue
        case .completed: return .green
        case .failed: return .orange
        }
    }

    private static func formatDuration(_ seconds: Int) -> String {
        let h = seconds / 3600
        let m = (seconds % 3600) / 60
        let s = seconds % 60
        if h > 0 {
            return String(format: "%dh %02dm %02ds", h, m, s)
        } else if m > 0 {
            return String(format: "%dm %02ds", m, s)
        } else {
            return "\(s)s"
        }
    }
}
