import Foundation
import Combine

/// Global session and library behavior preferences aligned with Screens 5 defaults.
@MainActor
public final class AppSessionPreferences: ObservableObject {
    public static let shared = AppSessionPreferences()

    private enum Keys {
        static let autoHideTopBar = "aetherscreens.prefs.autoHideSessionTopBar"
        static let showSessionToolbar = "aetherscreens.prefs.showSessionToolbar"
        static let showPerformanceHUD = "aetherscreens.prefs.showPerformanceHUD"
        static let confirmCloseActive = "aetherscreens.prefs.confirmBeforeClosingActiveSession"
        static let autoProbeOnLaunch = "aetherscreens.prefs.autoProbeReachabilityOnLaunch"
        static let defaultScaling = "aetherscreens.prefs.defaultScalingMode"
        static let defaultObserveOnly = "aetherscreens.prefs.defaultObserveOnly"
        static let preferTabbedWindows = "aetherscreens.prefs.preferTabbedSessionWindows"
        static let mapCtrlCopyPasteOnMac = "aetherscreens.prefs.mapCtrlCopyPasteOnMac"
    }

    private let defaults: UserDefaults

    @Published public var autoHideSessionTopBar: Bool {
        didSet { defaults.set(autoHideSessionTopBar, forKey: Keys.autoHideTopBar) }
    }

    @Published public var showSessionToolbar: Bool {
        didSet { defaults.set(showSessionToolbar, forKey: Keys.showSessionToolbar) }
    }

    @Published public var showPerformanceHUD: Bool {
        didSet { defaults.set(showPerformanceHUD, forKey: Keys.showPerformanceHUD) }
    }

    @Published public var confirmBeforeClosingActiveSession: Bool {
        didSet { defaults.set(confirmBeforeClosingActiveSession, forKey: Keys.confirmCloseActive) }
    }

    @Published public var autoProbeReachabilityOnLaunch: Bool {
        didSet { defaults.set(autoProbeReachabilityOnLaunch, forKey: Keys.autoProbeOnLaunch) }
    }

    @Published public var defaultScalingMode: RemoteDevice.DisplayScalingMode {
        didSet { defaults.set(defaultScalingMode.rawValue, forKey: Keys.defaultScaling) }
    }

    @Published public var defaultObserveOnly: Bool {
        didSet { defaults.set(defaultObserveOnly, forKey: Keys.defaultObserveOnly) }
    }

    @Published public var preferTabbedSessionWindows: Bool {
        didSet { defaults.set(preferTabbedSessionWindows, forKey: Keys.preferTabbedWindows) }
    }

    @Published public var mapCtrlCopyPasteOnMac: Bool {
        didSet { defaults.set(mapCtrlCopyPasteOnMac, forKey: Keys.mapCtrlCopyPasteOnMac) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.autoHideSessionTopBar = defaults.object(forKey: Keys.autoHideTopBar) as? Bool ?? true
        self.showSessionToolbar = defaults.object(forKey: Keys.showSessionToolbar) as? Bool ?? true
        self.showPerformanceHUD = defaults.object(forKey: Keys.showPerformanceHUD) as? Bool ?? true
        self.confirmBeforeClosingActiveSession = defaults.object(forKey: Keys.confirmCloseActive) as? Bool ?? true
        self.autoProbeReachabilityOnLaunch = defaults.object(forKey: Keys.autoProbeOnLaunch) as? Bool ?? true
        if let raw = defaults.string(forKey: Keys.defaultScaling),
           let mode = RemoteDevice.DisplayScalingMode(rawValue: raw) {
            self.defaultScalingMode = mode
        } else {
            self.defaultScalingMode = .fit
        }
        self.defaultObserveOnly = defaults.object(forKey: Keys.defaultObserveOnly) as? Bool ?? false
        self.preferTabbedSessionWindows = defaults.object(forKey: Keys.preferTabbedWindows) as? Bool ?? true
        self.mapCtrlCopyPasteOnMac = defaults.object(forKey: Keys.mapCtrlCopyPasteOnMac) as? Bool ?? true
    }
}
