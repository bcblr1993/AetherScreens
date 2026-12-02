import Foundation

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
