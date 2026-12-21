import Foundation
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// Snapshot of user theme preferences injected via SwiftUI Environment.
public struct AetherThemeSnapshot: Equatable, Sendable {
    public let study: AetherColorStudy
    public let spectrumPosition: Double
    public let appearanceMode: AetherAppearanceMode
    public let livingMotionEnabled: Bool

    public init(
        study: AetherColorStudy = .nordicFjord,
        spectrumPosition: Double = 0.78,
        appearanceMode: AetherAppearanceMode = .system,
        livingMotionEnabled: Bool = true
    ) {
        self.study = study
        self.spectrumPosition = max(0, min(1, spectrumPosition))
        self.appearanceMode = appearanceMode
        self.livingMotionEnabled = livingMotionEnabled
    }

    public func tokens(for colorScheme: ColorScheme) -> AetherThemeTokens {
        let effectiveDark: Bool
        switch appearanceMode {
        case .dark: effectiveDark = true
        case .light: effectiveDark = false
        case .system: effectiveDark = (colorScheme == .dark)
        }
        return study.resolveTokens(position: spectrumPosition, isDark: effectiveDark)
    }
}

private struct AetherThemeSnapshotKey: EnvironmentKey {
    static let defaultValue = AetherThemeSnapshot()
}

public extension EnvironmentValues {
    var aetherTheme: AetherThemeSnapshot {
        get { self[AetherThemeSnapshotKey.self] }
        set { self[AetherThemeSnapshotKey.self] = newValue }
    }
}

/// Persistent controller managing the 11 Color Study dynamic themes, spectrum scrubbing position, and motion toggle.
@MainActor
public final class AetherThemeController: ObservableObject {
    public static let shared = AetherThemeController()

    public static let studyKey = "com.aethernative.aetherscreens.theme.study"
    public static let positionKey = "com.aethernative.aetherscreens.theme.spectrumPosition"
    public static let appearanceKey = "com.aethernative.aetherscreens.theme.appearanceMode"
    public static let motionKey = "com.aethernative.aetherscreens.theme.livingMotion"

    private let defaults: UserDefaults

    @Published public var selectedStudy: AetherColorStudy {
        didSet { defaults.set(selectedStudy.rawValue, forKey: Self.studyKey) }
    }

    @Published public var spectrumPosition: Double {
        didSet {
            let clamped = max(0, min(1, spectrumPosition))
            if clamped != spectrumPosition {
                spectrumPosition = clamped
                return
            }
            defaults.set(clamped, forKey: Self.positionKey)
        }
    }

    @Published public var appearanceMode: AetherAppearanceMode {
        didSet {
            defaults.set(appearanceMode.rawValue, forKey: Self.appearanceKey)
            applyAppKitAppearanceIfNeeded()
        }
    }

    @Published public var livingMotionEnabled: Bool {
        didSet { defaults.set(livingMotionEnabled, forKey: Self.motionKey) }
    }

    public var snapshot: AetherThemeSnapshot {
        AetherThemeSnapshot(
            study: selectedStudy,
            spectrumPosition: spectrumPosition,
            appearanceMode: appearanceMode,
            livingMotionEnabled: livingMotionEnabled
        )
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let rawStudy = defaults.string(forKey: Self.studyKey),
           let parsedStudy = AetherColorStudy(rawValue: rawStudy) {
            self.selectedStudy = parsedStudy
        } else {
            self.selectedStudy = .nordicFjord
        }

        if defaults.object(forKey: Self.positionKey) != nil {
            self.spectrumPosition = max(0, min(1, defaults.double(forKey: Self.positionKey)))
        } else {
            self.spectrumPosition = 0.78
        }

        if let rawMode = defaults.string(forKey: Self.appearanceKey),
           let parsedMode = AetherAppearanceMode(rawValue: rawMode) {
            self.appearanceMode = parsedMode
        } else {
            self.appearanceMode = .system
        }

        if defaults.object(forKey: Self.motionKey) != nil {
            self.livingMotionEnabled = defaults.bool(forKey: Self.motionKey)
        } else {
            self.livingMotionEnabled = true
        }
    }

    public func resetToDefault() {
        selectedStudy = .pureMonochrome
        spectrumPosition = 0.78
    }

    public func selectPresetPercentage(_ percent: Int) {
        if selectedStudy.isClassic {
            selectedStudy = .nordicFjord
        }
        spectrumPosition = Double(max(0, min(100, percent))) / 100.0
    }

    public func applyAppKitAppearanceIfNeeded() {
        #if canImport(AppKit)
        // Avoid mutating NSApp during XCTest unit tests when NSApp is not initialized.
        guard let app = NSApp else { return }
        switch appearanceMode {
        case .system:
            app.appearance = nil
        case .light:
            app.appearance = NSAppearance(named: .aqua)
        case .dark:
            app.appearance = NSAppearance(named: .darkAqua)
        }
        #endif
    }
}

/// Applies the active dynamic theme, tint, and color scheme at root windows and sheets.
private struct AetherThemeRootModifier: ViewModifier {
    @ObservedObject var controller: AetherThemeController
    @Environment(\.colorScheme) private var systemColorScheme

    func body(content: Content) -> some View {
        let snap = controller.snapshot
        let tokens = snap.tokens(for: systemColorScheme)
        content
            .environment(\.aetherTheme, snap)
            .tint(tokens.ctaColor)
            .preferredColorScheme(controller.appearanceMode.preferredColorScheme)
            .onAppear {
                controller.applyAppKitAppearanceIfNeeded()
            }
    }
}

public extension View {
    @MainActor
    func aetherThemeRoot(controller: AetherThemeController? = nil) -> some View {
        modifier(AetherThemeRootModifier(controller: controller ?? .shared))
    }
}
