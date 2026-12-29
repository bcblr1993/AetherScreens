import Foundation
#if os(macOS)
import AppKit
#endif

/// App-wide notification names routing macOS menu bar commands to the library window.
public extension Notification.Name {
    static let aetherNewComputer = Notification.Name("com.aethernative.aetherscreens.command.newComputer")
    static let aetherQuickSwitcher = Notification.Name("com.aethernative.aetherscreens.command.quickSwitcher")
    static let aetherQuickConnect = Notification.Name("com.aethernative.aetherscreens.command.quickConnect")
    static let aetherOpenSettings = Notification.Name("com.aethernative.aetherscreens.command.openSettings")
    static let aetherSetGridView = Notification.Name("com.aethernative.aetherscreens.command.setGridView")
    static let aetherSetListView = Notification.Name("com.aethernative.aetherscreens.command.setListView")
    static let aetherCheckReachability = Notification.Name("com.aethernative.aetherscreens.command.checkReachability")
    static let aetherSyncTailscale = Notification.Name("com.aethernative.aetherscreens.command.syncTailscale")
}

/// Coordinates macOS library window lifecycle and pending menu commands so
/// commands invoked while the library window is closed execute once it reopens.
@MainActor
public final class LibraryCommandCenter {
    public static let shared = LibraryCommandCenter()
    public static let libraryWindowIdentifier = "com.aethernative.aetherscreens.libraryWindow"

    private var pendingCommand: Notification.Name?
    private var isLibraryViewMounted = false

    #if os(macOS)
    private weak var registeredLibraryWindow: NSWindow?
    #endif

    private init() {}

    public func setLibraryViewMounted(_ mounted: Bool) {
        isLibraryViewMounted = mounted
    }

    #if os(macOS)
    public func registerLibraryWindow(_ window: NSWindow) {
        window.identifier = NSUserInterfaceItemIdentifier(Self.libraryWindowIdentifier)
        registeredLibraryWindow = window
    }

    public func activeLibraryWindow(excluding excluded: (NSWindow) -> Bool) -> NSWindow? {
        if let registered = registeredLibraryWindow,
           registered.isVisible || registered.isMiniaturized,
           !excluded(registered) {
            return registered
        }
        return NSApplication.shared.windows.first(where: { window in
            (window.isVisible || window.isMiniaturized)
                && window.canBecomeMain
                && !excluded(window)
        })
    }
    #endif

    public func dispatch(_ command: Notification.Name) {
        if isLibraryViewMounted {
            NotificationCenter.default.post(name: command, object: nil)
        } else {
            pendingCommand = command
        }
    }

    public func consumePendingCommand() -> Notification.Name? {
        defer { pendingCommand = nil }
        return pendingCommand
    }
}
