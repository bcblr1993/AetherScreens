import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// GPU-accelerated "Living Light in a Line" diagonal architectural beam + 7 fluted S-curve refractive glass contours.
/// Automatically freezes to 0.0% CPU when in Pure Monochrome mode, when motion is paused, when Reduce Motion / Reduce Transparency
/// is enabled, or when the macOS application is inactive in the background.
public struct AetherLivingOpticsView: View {
    public let tokens: AetherThemeTokens
    public var isHeroCard: Bool = false
    public var motionEnabled: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.scenePhase) private var scenePhase
    @State private var isAppActive: Bool = true

    public init(tokens: AetherThemeTokens, isHeroCard: Bool = false, motionEnabled: Bool = true) {
        self.tokens = tokens
        self.isHeroCard = isHeroCard
        self.motionEnabled = motionEnabled
    }

    private var animatesContinuously: Bool {
        guard !tokens.study.isClassic else { return false }
        guard motionEnabled && !reduceMotion && !reduceTransparency else { return false }
        guard isAppActive && scenePhase == .active else { return false }
        return true
    }

    public var body: some View {
        Group {
            if tokens.study.isClassic && !isHeroCard {
                Color.clear
            } else if reduceTransparency && !isHeroCard {
                Color.clear
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !animatesContinuously)) { timeline in
                    let tSec = animatesContinuously ? timeline.date.timeIntervalSinceReferenceDate : 0
                    Canvas(rendersAsynchronously: true) { context, size in
                        drawOptics(in: &context, size: size, tSec: tSec)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        #if canImport(AppKit)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isAppActive = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            isAppActive = false
        }
        #endif
    }

    private func drawOptics(in context: inout GraphicsContext, size: CGSize, tSec: Double) {
        let w = max(1, size.width)
        let h = max(1, size.height)
        let rect = CGRect(origin: .zero, size: size)

        if tokens.study.isClassic {
            if isHeroCard {
                let gradient = Gradient(stops: [
                    .init(color: AetherRGB(hex: "#F6F6F8").color(), location: 0.0),
                    .init(color: AetherRGB(hex: "#E7E7EC").color(), location: 0.50),
                    .init(color: AetherRGB(hex: "#202127").color(), location: 0.505),
                    .init(color: AetherRGB(hex: "#131316").color(), location: 1.0)
                ])
                context.fill(
                    Path(rect),
                    with: .linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: w, y: h * 0.45))
                )
            }
            return
        }

        let p = tokens.position
        let t1 = tokens.t1
        let t2 = tokens.t2
        let t3 = tokens.t3
        let t4 = tokens.t4
        let scale = isHeroCard ? 1.0 : (0.36 * (0.34 + 0.66 * p))
        let motion = animatesContinuously

        let breath = motion ? sin(tSec * 0.90) * 0.048 : 0.0
        let waveRatio = max(0.08, min(0.92, 0.14 + 0.72 * p + breath))
        let waveX = w * waveRatio

        if isHeroCard {
            let obsRamp = min(1.0, max(0.0, p / 0.34))
            let topLeft = t3.mix(with: t4, factor: 0.38).mix(with: t1, factor: obsRamp)
            let midLeft = t3.mix(with: t4, factor: 0.52).mix(with: t2.mix(with: t1, factor: 0.35 * p), factor: obsRamp)
            let s1 = max(0.06, min(0.84, waveRatio - 0.16))
            let s2 = max(s1 + 0.06, min(0.95, waveRatio + 0.12))
            let bgGrad = Gradient(stops: [
                .init(color: topLeft.color(), location: 0.0),
                .init(color: midLeft.color(), location: s1),
                .init(color: t3.mix(with: t2, factor: 0.25 * p).color(), location: s2),
                .init(color: AetherRGB(12, 12, 15).mix(with: t4, factor: 0.84).color(), location: 1.0)
            ])
            context.fill(
                Path(rect),
                with: .linearGradient(bgGrad, startPoint: .zero, endPoint: CGPoint(x: w, y: h * 0.28))
            )
        } else {
            guard p > 0.005 else { return }
            let silkSweep = motion ? cos(tSec * 0.55) * 65.0 : 0.0
            let midSilk = tokens.isDark ? t3.mix(with: t2, factor: 0.45) : t2.mix(with: t1, factor: 0.35)
            let silkGrad = Gradient(stops: [
                .init(color: t2.color(opacity: 0), location: 0.0),
                .init(color: midSilk.color(opacity: 0.14 * scale), location: 0.5),
                .init(color: t3.color(opacity: 0), location: 1.0)
            ])
            context.fill(
                Path(rect),
                with: .linearGradient(
                    silkGrad,
                    startPoint: CGPoint(x: w - waveX - 180 + silkSweep, y: 0),
                    endPoint: CGPoint(x: w - waveX + 180 + silkSweep, y: h * 0.75)
                )
            )
        }

        // 28-degree architectural beam
        let beamSweep = motion ? sin(tSec * 0.70) * (isHeroCard ? 28.0 : 48.0) : 0.0
        let beamPeak = (0.21 + 0.12 * sin(p * .pi) + (motion ? 0.05 * cos(tSec * 1.1) : 0.0)) * scale
        var beamPath = Path()
        beamPath.move(to: CGPoint(x: waveX - 95 + beamSweep, y: 0))
        beamPath.addLine(to: CGPoint(x: waveX + 145 + beamSweep, y: 0))
        beamPath.addLine(to: CGPoint(x: waveX + 25 + beamSweep, y: h))
        beamPath.addLine(to: CGPoint(x: waveX - 210 + beamSweep, y: h))
        beamPath.closeSubpath()

        let beamGrad = Gradient(stops: [
            .init(color: t1.color(opacity: 0), location: 0.0),
            .init(color: t1.color(opacity: max(0, beamPeak)), location: 0.46),
            .init(color: t2.color(opacity: 0.12 * scale), location: 0.70),
            .init(color: t4.color(opacity: 0), location: 1.0)
        ])
        context.fill(
            beamPath,
            with: .linearGradient(
                beamGrad,
                startPoint: CGPoint(x: waveX - 150 + beamSweep, y: 0),
                endPoint: CGPoint(x: waveX + 135 + beamSweep, y: h * 0.9)
            )
        )

        // 7 fluted S-curve refractive glass ribs
        let spacing = (22.0 + 13.0 * p) * (isHeroCard ? 1.0 : 1.45)
        for i in 0..<7 {
            let idx = Double(i)
            let drift = motion ? sin(tSec * (0.82 + idx * 0.09) + idx * 0.85) * (isHeroCard ? 11.0 : 18.0) : 0.0
            let shimmer = motion ? (0.80 + 0.20 * sin(tSec * 1.25 + idx * 0.9)) : 1.0
            let offset = (idx - 2.6) * spacing + drift
            let xTop = waveX + offset + 36.0
            let xBot = waveX + offset - 30.0
            let bend = 24.0 * sin(p * .pi + idx * 0.36 + (motion ? tSec * 0.42 : 0.0))

            var rib = Path()
            rib.move(to: CGPoint(x: xTop, y: -10))
            rib.addCurve(
                to: CGPoint(x: xBot, y: h + 10),
                control1: CGPoint(x: xTop - bend, y: h * 0.36),
                control2: CGPoint(x: xBot + bend, y: h * 0.66)
            )

            context.stroke(rib, with: .color(t4.color(opacity: 0.12 * scale)), lineWidth: 13)

            let alpha = max(0.12, 0.56 - abs(idx - 3.0) * 0.10) * scale * shimmer
            let ribInk = (tokens.isDark || isHeroCard) ? t1 : t3
            context.stroke(rib, with: .color(ribInk.color(opacity: alpha)), lineWidth: i == 3 ? 1.35 : 0.85)
        }
    }
}

/// Interactive draggable glass hero card & 5x2 swatch gallery for Settings > Appearance.
@MainActor
public struct AetherAppearanceDeckView: View {
    @ObservedObject public var controller: AetherThemeController
    @Environment(\.colorScheme) private var colorScheme

    public init(controller: AetherThemeController? = nil) {
        self.controller = controller ?? .shared
    }

    private var tokens: AetherThemeTokens {
        controller.snapshot.tokens(for: colorScheme)
    }

    private var leftHeroInk: Color {
        if controller.selectedStudy.isClassic {
            return AetherRGB(21, 22, 25).color()
        }
        return controller.spectrumPosition >= 0.25
            ? AetherRGB(15, 16, 19).mix(with: tokens.t4, factor: 0.72).color()
            : tokens.t1.color()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 1. Window Appearance & Living Motion Bar
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(AppLocalization.string("Window Appearance"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(tokens.inkPrimaryColor)
                    Text(AppLocalization.string("Syncs across all windows, sheets, and floating controls."))
                        .font(.system(size: 12))
                        .foregroundStyle(tokens.inkMutedColor)
                }
                Spacer(minLength: 8)
                AetherSlidingSegmentedPicker(
                    options: AetherAppearanceMode.allCases,
                    selection: $controller.appearanceMode,
                    tokens: tokens
                ) { mode in
                    AppLocalization.string(mode.titleKey)
                }
                .frame(maxWidth: 240)
            }

            Divider().overlay(tokens.panelBorderColor)

            // 2. Header Row above Interactive Glass Card
            HStack(spacing: 8) {
                Text(AppLocalization.string("Color Study Spectrum"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(tokens.inkPrimaryColor)

                Spacer()

                Button {
                    controller.livingMotionEnabled.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: controller.livingMotionEnabled ? "sparkles" : "pause.circle")
                            .font(.system(size: 11, weight: .semibold))
                        Text(AppLocalization.string(controller.livingMotionEnabled ? "Living Motion: On" : "Living Motion: Static"))
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .foregroundStyle(tokens.inkPrimaryColor)
                    .background(tokens.chipColor, in: Capsule())
                    .overlay(Capsule().strokeBorder(tokens.chipBorderColor, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("theme-motion-toggle")

                ForEach([15, 50, 82], id: \.self) { preset in
                    Button {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                            controller.selectPresetPercentage(preset)
                        }
                    } label: {
                        Text("\(preset)%")
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .foregroundStyle(tokens.inkPrimaryColor)
                            .background(tokens.stageColor, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(tokens.panelBorderColor, lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            // 3. Scrubbable Refractive Glass Hero Card
            GeometryReader { geo in
                ZStack {
                    AetherLivingOpticsView(
                        tokens: tokens,
                        isHeroCard: true,
                        motionEnabled: controller.livingMotionEnabled
                    )

                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(leftHeroInk)
                                    .frame(width: 6, height: 6)
                                Text(controller.selectedStudy.isClassic
                                     ? "DEFAULT THEME · 00"
                                     : "COLOR STUDY · \(controller.selectedStudy.numberBadge)")
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                    .tracking(1.4)
                                    .foregroundStyle(leftHeroInk)
                            }

                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                Text(controller.selectedStudy.englishPrimary)
                                    .font(.system(size: 30, weight: .regular, design: .serif))
                                Text(controller.selectedStudy.englishAccent)
                                    .font(.system(size: 30, weight: .regular, design: .serif).italic())
                            }
                            .foregroundStyle(leftHeroInk)

                            HStack(spacing: 8) {
                                Text(AppLocalization.string(controller.selectedStudy.localizationKey))
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(leftHeroInk)
                                HStack(spacing: 4) {
                                    ForEach(controller.selectedStudy.tierHexes, id: \.self) { hex in
                                        Circle()
                                            .fill(AetherRGB(hex: hex).color())
                                            .frame(width: 10, height: 10)
                                            .overlay(Circle().strokeBorder(Color.black.opacity(0.22), lineWidth: 0.5))
                                    }
                                }
                            }
                        }

                        Spacer()

                        VStack(alignment: .trailing, spacing: 6) {
                            if controller.selectedStudy.isClassic {
                                Text(AppLocalization.string("Pure Monochrome"))
                                    .font(.system(size: 22, weight: .medium, design: .serif))
                                    .foregroundStyle(.white)
                                Text(AppLocalization.string("Zero tint · Native clarity"))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Color.white.opacity(0.78))
                            } else {
                                HStack(alignment: .top, spacing: 2) {
                                    Text("\(tokens.percentageInt)")
                                        .font(.system(size: 42, weight: .regular, design: .serif))
                                        .monospacedDigit()
                                    Text("%")
                                        .font(.system(size: 18, weight: .regular, design: .serif))
                                        .padding(.top, 6)
                                }
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.35), radius: 8, y: 2)

                                Text(AppLocalization.string(tokens.phaseLocalizationKey))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3)
                                    .background(Color.black.opacity(0.38), in: Capsule())
                            }
                        }
                    }
                    .padding(.horizontal, 24)
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
                )
                .contentShape(Rectangle())
                #if os(macOS)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if controller.selectedStudy.isClassic {
                                controller.selectedStudy = .nordicFjord
                            }
                            let width = max(1, geo.size.width)
                            controller.spectrumPosition = max(0, min(1, value.location.x / width))
                        }
                )
                #endif
                .accessibilityIdentifier("theme-hero-scrub-card")
            }
            .frame(height: 168)

            // 4. Precision Spectrum Slider
            HStack(spacing: 10) {
                Image(systemName: "circle.lefthalf.filled")
                    .font(.system(size: 12))
                    .foregroundStyle(tokens.inkMutedColor)
                Slider(
                    value: Binding(
                        get: { controller.spectrumPosition },
                        set: { newVal in
                            if controller.selectedStudy.isClassic {
                                controller.selectedStudy = .nordicFjord
                            }
                            controller.spectrumPosition = newVal
                        }
                    ),
                    in: 0...1
                )
                .accessibilityIdentifier("theme-spectrum-slider")
                Image(systemName: "sun.max")
                    .font(.system(size: 12))
                    .foregroundStyle(tokens.inkMutedColor)
            }
            .opacity(controller.selectedStudy.isClassic ? 0.55 : 1.0)

            // 5. Dedicated 00 Pure Monochrome Default Banner
            Button {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                    controller.selectedStudy = .pureMonochrome
                }
            } label: {
                HStack(spacing: 12) {
                    HStack(spacing: 0) {
                        ForEach(AetherColorStudy.pureMonochrome.tierHexes, id: \.self) { hex in
                            Rectangle().fill(AetherRGB(hex: hex).color())
                        }
                    }
                    .frame(width: 46, height: 20)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.black.opacity(0.18), lineWidth: 0.5))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(AppLocalization.string("Pure Monochrome"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(tokens.inkPrimaryColor)
                        Text(AppLocalization.string("Classic gallery white & obsidian dark with zero background tint"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(tokens.inkMutedColor)
                            .lineLimit(1)
                    }
                    Spacer()
                    if controller.selectedStudy == .pureMonochrome {
                        Circle()
                            .fill(tokens.inkPrimaryColor)
                            .frame(width: 7, height: 7)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(controller.selectedStudy == .pureMonochrome ? tokens.chipColor : tokens.stageColor,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            controller.selectedStudy == .pureMonochrome ? tokens.inkPrimaryColor : tokens.panelBorderColor,
                            lineWidth: controller.selectedStudy == .pureMonochrome ? 1.4 : 0.8
                        )
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("theme-study-pureMonochrome")

            // 6. Symmetrical Living Spectrum Swatch Grid (5-col on macOS, adaptive on iOS)
            #if os(macOS)
            let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 5)
            #else
            let gridColumns = [GridItem(.adaptive(minimum: 112), spacing: 8)]
            #endif
            LazyVGrid(columns: gridColumns, spacing: 8) {
                ForEach(AetherColorStudy.livingStudies) { study in
                    let isSelected = controller.selectedStudy == study
                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                            controller.selectedStudy = study
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(spacing: 0) {
                                ForEach(study.tierHexes, id: \.self) { hex in
                                    Rectangle().fill(AetherRGB(hex: hex).color())
                                }
                            }
                            .frame(height: 16)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

                            HStack {
                                Text(study.numberBadge)
                                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(tokens.inkMutedColor)
                                Spacer()
                                if isSelected {
                                    Circle()
                                        .fill(tokens.inkPrimaryColor)
                                        .frame(width: 6, height: 6)
                                }
                            }

                            Text(AppLocalization.string(study.localizationKey))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(tokens.inkPrimaryColor)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .padding(9)
                        .background(isSelected ? tokens.chipColor : tokens.stageColor,
                                    in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(
                                    isSelected ? tokens.inkPrimaryColor : tokens.panelBorderColor,
                                    lineWidth: isSelected ? 1.4 : 0.8
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("theme-study-\(study.rawValue)")
                }
            }
        }
    }
}
