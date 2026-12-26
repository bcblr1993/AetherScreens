import SwiftUI

/// Unified 32pt capsule button styles matching the Aether v4.0 / Studio Workbench visual specification.
public struct AetherPrimaryCapsuleButtonStyle: ButtonStyle {
    public let tokens: AetherThemeTokens
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(tokens: AetherThemeTokens) {
        self.tokens = tokens
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(.white.opacity(isEnabled ? 1.0 : 0.55))
            .padding(.horizontal, 14)
            .frame(height: 32)
            .background(
                tokens.ctaColor.opacity(isEnabled ? (configuration.isPressed ? 0.86 : 1.0) : 0.40),
                in: Capsule(style: .continuous)
            )
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1.0)
            .animation(reduceMotion ? nil : .spring(response: 0.20, dampingFraction: 0.82), value: configuration.isPressed)
    }
}

public struct AetherSecondaryCapsuleButtonStyle: ButtonStyle {
    public let tokens: AetherThemeTokens
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(tokens: AetherThemeTokens) {
        self.tokens = tokens
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(tokens.inkPrimaryColor.opacity(isEnabled ? 1.0 : 0.45))
            .padding(.horizontal, 13)
            .frame(height: 32)
            .background(
                (configuration.isPressed ? tokens.chipColor : tokens.panelColor),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(tokens.panelBorderColor, lineWidth: 0.85)
            )
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1.0)
            .animation(reduceMotion ? nil : .spring(response: 0.20, dampingFraction: 0.82), value: configuration.isPressed)
    }
}

/// Sliding frosted-chip segmented picker with `matchedGeometryEffect` spring motion.
public struct AetherSlidingSegmentedPicker<Option: Hashable>: View {
    public let options: [Option]
    @Binding public var selection: Option
    public let tokens: AetherThemeTokens
    public let title: (Option) -> String

    @Namespace private var slideNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        options: [Option],
        selection: Binding<Option>,
        tokens: AetherThemeTokens,
        title: @escaping (Option) -> String
    ) {
        self.options = options
        self._selection = selection
        self.tokens = tokens
        self.title = title
    }

    public var body: some View {
        HStack(spacing: 3) {
            ForEach(options, id: \.self) { option in
                let isSelected = (selection == option)
                Button {
                    if reduceMotion {
                        selection = option
                    } else {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                            selection = option
                        }
                    }
                } label: {
                    Text(title(option))
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? tokens.inkPrimaryColor : tokens.inkMutedColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .padding(.horizontal, 8)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(tokens.chipColor)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .strokeBorder(tokens.chipBorderColor, lineWidth: 0.8)
                                    )
                                    .matchedGeometryEffect(id: "slidingChip", in: slideNamespace)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(tokens.stageColor, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(tokens.panelBorderColor, lineWidth: 0.85)
        )
    }
}

/// Crisp themed field box for streamlined modal dialogs.
public struct AetherFieldContainer<Content: View>: View {
    public let label: String
    public let tokens: AetherThemeTokens
    public var isEmphasized: Bool = false
    @ViewBuilder public let content: () -> Content

    public init(
        label: String,
        tokens: AetherThemeTokens,
        isEmphasized: Bool = false,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.label = label
        self.tokens = tokens
        self.isEmphasized = isEmphasized
        self.content = content
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(tokens.inkMutedColor)
            content()
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(tokens.inkPrimaryColor)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(tokens.panelColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(isEmphasized ? tokens.chipBorderColor : tokens.panelBorderColor, lineWidth: 0.9)
                )
        }
    }
}

/// Crisp geometric OS emblem matching the Jump Desktop minimalist tile style.
public struct AetherOSEmblemView: View {
    public let deviceType: RemoteDevice.DeviceType
    public let tokens: AetherThemeTokens
    public var size: CGFloat = 54

    public init(deviceType: RemoteDevice.DeviceType, tokens: AetherThemeTokens, size: CGFloat = 54) {
        self.deviceType = deviceType
        self.tokens = tokens
        self.size = size
    }

    private var windowsTileColor: Color {
        if tokens.study.isClassic {
            return AetherRGB(201, 59, 43).color()
        }
        return AetherRGB(201, 59, 43).mix(with: tokens.ctaRgb, factor: 0.35).color()
    }

    public var body: some View {
        switch deviceType {
        case .windows:
            Canvas { ctx, canvasSize in
                let w = canvasSize.width
                let h = canvasSize.height
                var p1 = Path()
                p1.move(to: CGPoint(x: w * 0.05, y: h * 0.18))
                p1.addLine(to: CGPoint(x: w * 0.44, y: h * 0.12))
                p1.addLine(to: CGPoint(x: w * 0.44, y: h * 0.475))
                p1.addLine(to: CGPoint(x: w * 0.05, y: h * 0.475))
                p1.closeSubpath()

                var p2 = Path()
                p2.move(to: CGPoint(x: w * 0.485, y: h * 0.112))
                p2.addLine(to: CGPoint(x: w * 0.95, y: h * 0.045))
                p2.addLine(to: CGPoint(x: w * 0.95, y: h * 0.475))
                p2.addLine(to: CGPoint(x: w * 0.485, y: h * 0.475))
                p2.closeSubpath()

                var p3 = Path()
                p3.move(to: CGPoint(x: w * 0.05, y: h * 0.525))
                p3.addLine(to: CGPoint(x: w * 0.44, y: h * 0.525))
                p3.addLine(to: CGPoint(x: w * 0.44, y: h * 0.88))
                p3.addLine(to: CGPoint(x: w * 0.05, y: h * 0.82))
                p3.closeSubpath()

                var p4 = Path()
                p4.move(to: CGPoint(x: w * 0.485, y: h * 0.525))
                p4.addLine(to: CGPoint(x: w * 0.95, y: h * 0.525))
                p4.addLine(to: CGPoint(x: w * 0.95, y: h * 0.955))
                p4.addLine(to: CGPoint(x: w * 0.485, y: h * 0.888))
                p4.closeSubpath()

                let shade = GraphicsContext.Shading.color(windowsTileColor)
                ctx.fill(p1, with: shade)
                ctx.fill(p2, with: shade)
                ctx.fill(p3, with: shade)
                ctx.fill(p4, with: shade)
            }
            .frame(width: size, height: size)
        case .mac:
            Image(systemName: "apple.logo")
                .font(.system(size: size * 0.82, weight: .regular))
                .foregroundStyle(tokens.inkPrimary.mix(with: tokens.inkMuted, factor: 0.16).color())
                .frame(width: size, height: size)
        case .linux:
            Image(systemName: "terminal")
                .font(.system(size: size * 0.72, weight: .regular))
                .foregroundStyle(tokens.inkPrimary.mix(with: tokens.ctaRgb, factor: 0.25).color())
                .frame(width: size, height: size)
        case .other:
            Image(systemName: "display")
                .font(.system(size: size * 0.72, weight: .light))
                .foregroundStyle(tokens.inkPrimaryColor)
                .frame(width: size, height: size)
        }
    }
}
