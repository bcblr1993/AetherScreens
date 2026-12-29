import SwiftUI

struct DisplayQualitySettingsView: View {
    @Environment(\.aetherTheme) private var themeSnapshot
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var viewModel: SessionViewModel
    @Environment(\.dismiss) private var dismiss

    private var tokens: AetherThemeTokens {
        themeSnapshot.tokens(for: colorScheme)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerView

                    if viewModel.isRDP {
                        rdpDisplaySettingsSection
                    } else {
                        vncDisplaySettingsSection
                    }
                }
                .padding(22)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(tokens.stageColor)

            HStack {
                Spacer()
                Button(AppLocalization.string("Done")) {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: tokens))
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .background(tokens.panelColor)
            .overlay(alignment: .top) {
                Rectangle().fill(tokens.panelBorderColor).frame(height: 0.75)
            }
        }
        .background(tokens.stageColor)
        #if os(macOS)
        .frame(width: 468, height: viewModel.isRDP ? 404 : 332)
        #else
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
    }

    private var headerView: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(tokens.ctaColor.opacity(0.14))
                    .frame(width: 40, height: 40)
                Image(systemName: viewModel.isRDP ? "display.2" : "photo.stack")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(tokens.ctaColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(AppLocalization.string("Display Quality & Resolution"))
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(tokens.inkPrimaryColor)
                Text(viewModel.isRDP
                     ? AppLocalization.string("Windows Remote Desktop (RDP · 32-bit True Color)")
                     : AppLocalization.string("Apple Screen Sharing / VNC Session"))
                    .font(.system(size: 12))
                    .foregroundStyle(tokens.inkMutedColor)
            }
            Spacer()
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tokens.inkMutedColor)
                    .frame(width: 26, height: 26)
                    .background(tokens.panelColor, in: Circle())
                    .overlay(Circle().strokeBorder(tokens.panelBorderColor, lineWidth: 0.8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(AppLocalization.string("Close"))
        }
        .padding(.vertical, 2)
    }

    private var rdpDisplaySettingsSection: some View {
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(AppLocalization.string("Current Resolution"), systemImage: "aspectratio")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tokens.inkPrimaryColor)
                    Spacer()
                    let width = Int(viewModel.remoteDesktopSize.width > 0 ? viewModel.remoteDesktopSize.width : CGFloat(viewModel.rdpClient?.framebuffer.width ?? 0))
                    let height = Int(viewModel.remoteDesktopSize.height > 0 ? viewModel.remoteDesktopSize.height : CGFloat(viewModel.rdpClient?.framebuffer.height ?? 0))
                    Text("\(width) × \(height)")
                        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(tokens.inkMutedColor)
                }

                Rectangle().fill(tokens.panelBorderColor).frame(height: 0.75)

                HStack {
                    Label(AppLocalization.string("Color Depth"), systemImage: "paintpalette")
                        .font(.system(size: 13))
                        .foregroundStyle(tokens.inkPrimaryColor)
                    Spacer()
                    Text(AppLocalization.string("32-bit True Color (Hardware Accelerated)"))
                        .font(.system(size: 12))
                        .foregroundStyle(tokens.inkMutedColor)
                }
            }
            .padding(14)
            .background(tokens.panelColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(tokens.panelBorderColor, lineWidth: 0.85)
            )

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(AppLocalization.string("Scaling & Zoom"), systemImage: "arrow.up.left.and.down.right.magnifyingglass")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tokens.inkPrimaryColor)
                    Spacer()
                    Text("\(Int(round(viewModel.zoomScale * 100)))%")
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(tokens.ctaColor)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(tokens.ctaColor.opacity(0.14), in: Capsule())
                }

                HStack(spacing: 10) {
                    let isFit = abs(viewModel.zoomScale - 1.0) < 0.01
                    Button {
                        viewModel.markUserAdjustedZoom()
                        viewModel.zoomScale = 1.0
                        viewModel.viewOffset = .zero
                        viewModel.isPanningViewport = false
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.down.right.and.arrow.up.left")
                            Text(AppLocalization.string("Fit to Window"))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(isFit ? AnyButtonStyle(AetherPrimaryCapsuleButtonStyle(tokens: tokens)) : AnyButtonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens)))

                    let isActual = abs(viewModel.zoomScale - viewModel.actualSizeZoomScale) < 0.01
                    Button {
                        viewModel.markUserAdjustedZoom()
                        viewModel.zoomScale = viewModel.actualSizeZoomScale
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "1.magnifyingglass")
                            Text(AppLocalization.string("Actual Size (1:1)"))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(isActual ? AnyButtonStyle(AetherPrimaryCapsuleButtonStyle(tokens: tokens)) : AnyButtonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens)))
                }

                Text(AppLocalization.string("Fit to Window scales the remote desktop to fill your screen. Actual Size renders 1:1 pixel for pixel."))
                    .font(.system(size: 11))
                    .foregroundStyle(tokens.inkMutedColor)
            }
            .padding(14)
            .background(tokens.panelColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(tokens.panelBorderColor, lineWidth: 0.85)
            )
        }
    }

    private var vncDisplaySettingsSection: some View {
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: Binding(
                    get: { viewModel.automaticDisplayQuality && !viewModel.client.isNativeDisplaySession },
                    set: { viewModel.selectAutomaticDisplayQuality($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(AppLocalization.string("Automatic Compression"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(tokens.inkPrimaryColor)
                        Text(AppLocalization.string("Adjusts compression automatically based on network speed."))
                            .font(.system(size: 11))
                            .foregroundStyle(tokens.inkMutedColor)
                    }
                }
                .accessibilityIdentifier("automatic-display-quality")
                .disabled(!viewModel.isForegroundSession || viewModel.client.isNativeDisplaySession)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tokens.panelColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(tokens.panelBorderColor, lineWidth: 0.85)
            )

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(AppLocalization.string("Colors"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tokens.inkPrimaryColor)
                    Spacer()
                    Picker(AppLocalization.string("Colors"), selection: Binding(
                        get: { viewModel.displayColorDepth },
                        set: { viewModel.selectDisplayColorDepth($0) }
                    )) {
                        Text(AppLocalization.string("Full Color (32-bit)")).tag(RFBColorDepth.fullColor)
                        Text(AppLocalization.string("Reduced Colors (16-bit)")).tag(RFBColorDepth.rgb565)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: 210)
                    .accessibilityIdentifier("display-color-depth")
                    .disabled(!viewModel.isForegroundSession)
                }

                Text(AppLocalization.string("Reduced colors use less network data but may show subtle color banding. Changing this setting will reconnect."))
                    .font(.system(size: 11))
                    .foregroundStyle(tokens.inkMutedColor)
            }
            .padding(14)
            .background(tokens.panelColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(tokens.panelBorderColor, lineWidth: 0.85)
            )
        }
    }
}

private struct AnyButtonStyle: ButtonStyle {
    private let _makeBody: (Configuration) -> AnyView
    init<S: ButtonStyle>(_ style: S) {
        _makeBody = { AnyView(style.makeBody(configuration: $0)) }
    }
    func makeBody(configuration: Configuration) -> some View {
        _makeBody(configuration)
    }
}
