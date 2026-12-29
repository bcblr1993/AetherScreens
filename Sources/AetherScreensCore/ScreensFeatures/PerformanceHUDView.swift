import SwiftUI

/// Compact performance diagnostic badge displaying real-time FPS, TCP RTT, and throughput with tabular digits.
public struct PerformanceHUDView: View {
    @Environment(\.aetherTheme) private var themeSnapshot
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var languageSettings = AppLanguageSettings.shared
    @ObservedObject public var metrics: PerformanceMetrics
    @State private var isExpanded: Bool = false
    @State private var samplingStart = Date()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public let isTailscale: Bool
    public let embeddedInDarkBar: Bool

    public init(metrics: PerformanceMetrics = .shared, isTailscale: Bool = false, embeddedInDarkBar: Bool = false) {
        self.metrics = metrics
        self.isTailscale = isTailscale
        self.embeddedInDarkBar = embeddedInDarkBar
    }

    private var hudTokens: AetherThemeTokens {
        themeSnapshot.study.resolveTokens(
            position: themeSnapshot.spectrumPosition,
            isDark: embeddedInDarkBar ? true : (colorScheme == .dark)
        )
    }

    private var primaryInk: Color {
        embeddedInDarkBar ? .white.opacity(0.92) : .primary
    }

    private var secondaryInk: Color {
        embeddedInDarkBar ? .white.opacity(0.58) : .secondary
    }

    private var dividerColor: Color {
        embeddedInDarkBar ? Color.white.opacity(0.16) : Color.primary.opacity(0.12)
    }

    public var body: some View {
        TimelineView(.periodic(from: samplingStart, by: 1)) { timeline in
            controls
                .onChange(of: timeline.date, initial: true) { _, _ in metrics.sampleRates() }
        }
    }

    private var controls: some View {
        Button {
            withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.9)) {
                isExpanded.toggle()
            }
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(metrics.hasLatencyMeasurements ? (metrics.isOptimal ? Color(red: 0.19, green: 0.82, blue: 0.35) : Color.orange) : secondaryInk.opacity(0.6))
                    .frame(width: 6.5, height: 6.5)

                HStack(spacing: 2.5) {
                    Text(metrics.hasPresentationMeasurements ? "\(Int(metrics.currentFPS))" : "—")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(primaryInk)
                    Text("FPS")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(secondaryInk)
                }

                Rectangle()
                    .fill(dividerColor)
                    .frame(width: 0.75, height: 11)

                HStack(spacing: 2.5) {
                    if isExpanded {
                        Text(AppLocalization.string("TCP RTT"))
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(secondaryInk)
                    }
                    Text(metrics.hasLatencyMeasurements ? "\(Int(metrics.latencyMs))" : "—")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(primaryInk)
                    Text("ms")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(secondaryInk)
                }

                if isExpanded {
                    Rectangle()
                        .fill(dividerColor)
                        .frame(width: 0.75, height: 11)

                    Text(bandwidthText)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(primaryInk)

                    Rectangle()
                        .fill(dividerColor)
                        .frame(width: 0.75, height: 11)

                    HStack(spacing: 3) {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                            .font(.system(size: 8.5))
                        Text(AppLocalization.string(isTailscale ? "Tailscale" : "LAN / Host"))
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .foregroundStyle(hudTokens.ctaColor)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background {
                if embeddedInDarkBar {
                    Capsule().fill(Color.white.opacity(0.08))
                } else {
                    Capsule().fill(.ultraThinMaterial)
                }
            }
            .overlay(
                Capsule()
                    .strokeBorder(embeddedInDarkBar ? Color.white.opacity(0.12) : Color.primary.opacity(0.08), lineWidth: 0.6)
            )
            .shadow(color: embeddedInDarkBar ? .clear : Color.black.opacity(0.12), radius: 6, x: 0, y: 2)
        }
        .buttonStyle(.plain)
        .help(AppLocalization.string("Network round-trip time; excludes remote processing and display delay."))
    }

    private var bandwidthText: String {
        if metrics.bandwidthKbps / 8 > 1024 {
            return String(format: "%.1f MB/s", metrics.bandwidthKbps / (8 * 1024.0))
        } else {
            return "\(Int(metrics.bandwidthKbps / 8)) KB/s"
        }
    }
}
