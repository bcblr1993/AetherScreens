import XCTest
import SwiftUI
#if os(macOS)
import AppKit
#endif
@testable import AetherScreensCore

final class LiveGUIAcceptanceTests: XCTestCase {

    #if os(macOS)
    @MainActor
    func testLiveMacOSGUIViewsAndLiveRDPSessionScreenshots() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let screenshotDir = env["AETHERSCREENS_GUI_SCREENSHOT_DIR"], !screenshotDir.isEmpty,
              let host = env["AETHERSCREENS_RDP_LIVE_HOST"], !host.isEmpty,
              let username = env["AETHERSCREENS_RDP_LIVE_USERNAME"], !username.isEmpty,
              let password = env["AETHERSCREENS_RDP_LIVE_PASSWORD"], !password.isEmpty else {
            throw XCTSkip("Set AETHERSCREENS_GUI_SCREENSHOT_DIR and AETHERSCREENS_RDP_LIVE_* to run live GUI acceptance screenshots")
        }
        let port = env["AETHERSCREENS_RDP_LIVE_PORT"].flatMap(UInt16.init) ?? 3389
        let outputDir = URL(fileURLWithPath: screenshotDir, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let previousLanguage = AppLanguageSettings.shared.language
        defer { AppLanguageSettings.shared.language = previousLanguage }

        _ = NSApplication.shared

        func snapshotWindow<V: View>(
            _ rootView: V,
            title: String,
            size: NSSize,
            filename: String,
            settleNanoseconds: UInt64 = 350_000_000
        ) async throws {
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = title
            window.isOpaque = true
            window.backgroundColor = .windowBackgroundColor
            window.isReleasedWhenClosed = false
            let hosting = NSHostingView(rootView: rootView)
            hosting.frame = NSRect(origin: .zero, size: size)
            window.contentView = hosting
            window.center()
            window.makeKeyAndOrderFront(nil)
            window.displayIfNeeded()
            try await Task.sleep(nanoseconds: settleNanoseconds)
            hosting.layoutSubtreeIfNeeded()
            window.displayIfNeeded()

            guard let contentView = window.contentView,
                  let rep = contentView.bitmapImageRepForCachingDisplay(in: contentView.bounds) else {
                window.close()
                XCTFail("Failed to allocate bitmapImageRep for \(filename)")
                return
            }
            contentView.cacheDisplay(in: contentView.bounds, to: rep)
            let composite = NSImage(size: contentView.bounds.size)
            composite.lockFocus()
            NSColor.windowBackgroundColor.setFill()
            contentView.bounds.fill()
            rep.draw(in: contentView.bounds)
            composite.unlockFocus()
            let tiff = try XCTUnwrap(composite.tiffRepresentation)
            let finalRep = try XCTUnwrap(NSBitmapImageRep(data: tiff))
            let pngData = try XCTUnwrap(finalRep.representation(using: .png, properties: [:]))
            try pngData.write(to: outputDir.appendingPathComponent(filename))
            window.close()
        }

        // 1. Library view in English and Simplified Chinese
        AppLanguageSettings.shared.language = .english
        try await snapshotWindow(
            DeviceListView().tint(.blue),
            title: "AetherScreens — Library (EN)",
            size: NSSize(width: 1080, height: 700),
            filename: "gui_library_en.png"
        )

        AppLanguageSettings.shared.language = .simplifiedChinese
        try await snapshotWindow(
            DeviceListView().tint(.blue),
            title: "AetherScreens — 电脑列表 (zh-Hans)",
            size: NSSize(width: 1080, height: 700),
            filename: "gui_library_zh.png"
        )

        // 2. Bulk Tag sheet, Settings sheet (zh-Hans), Diagnostic Logs
        let suite = "LiveGUIQA.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DeviceStore(userDefaults: defaults)
        store.addDevice(RemoteDevice(name: "Windows 10 LTSC", host: host, port: port, deviceType: .windows, remoteProtocol: .rdp, username: username, isFavorite: true, tags: ["Lab", "Windows"], notes: "Live QA target"))
        store.addDevice(RemoteDevice(name: "Studio Mac", host: "192.168.1.10", port: 5900, deviceType: .mac, tags: ["Mac"]))
        let listVM = DeviceListViewModel(store: store, userDefaults: defaults)

        AppLanguageSettings.shared.language = .english
        try await snapshotWindow(
            BulkTagSheet(viewModel: listVM).tint(.blue),
            title: "Bulk Tag Computers",
            size: NSSize(width: 480, height: 460),
            filename: "gui_bulk_tag_en.png"
        )

        try await snapshotWindow(
            QuickSwitcherView(
                viewModel: listVM,
                onFocusSession: { _ in },
                onConnectDevice: { _, _ in },
                onConnectNearby: { _ in },
                onQuickAddressConnect: { _, _, _ in }
            ).tint(.blue),
            title: "Quick Switcher",
            size: NSSize(width: 540, height: 400),
            filename: "gui_quick_switcher_en.png"
        )

        if let firstDevice = listVM.devices.first {
            try await snapshotWindow(
                EditDeviceSheet(device: firstDevice, viewModel: listVM).tint(.blue),
                title: "Edit Computer",
                size: NSSize(width: 540, height: 660),
                filename: "gui_edit_inspector_en.png"
            )
        }

        AppLanguageSettings.shared.language = .simplifiedChinese
        try await snapshotWindow(
            TailscaleSettingsSheet(viewModel: listVM).tint(.blue),
            title: "设置",
            size: NSSize(width: 580, height: 620),
            filename: "gui_settings_zh.png"
        )

        AppLanguageSettings.shared.language = .english
        AppLogger.shared.info("GUI Live QA diagnostic verification active", category: "General")
        try await snapshotWindow(
            DiagnosticLogView().tint(.blue),
            title: "Diagnostic Logs",
            size: NSSize(width: 680, height: 480),
            filename: "gui_diagnostics_en.png"
        )

        // 3. Live RDP Session window (Metal + HUD + Floating Top Bar + Keyboard Toolbar)
        let rdpDevice = RemoteDevice(
            name: "Win10 Live QA",
            host: host,
            port: port,
            deviceType: .windows,
            remoteProtocol: .rdp,
            authMethod: .windowsCredentials,
            username: username,
            desktopWidth: 1280,
            desktopHeight: 720,
            remoteAudioEnabled: true,
            autoFitResolution: false
        )
        let session = SessionViewModel(device: rdpDevice, password: password, isTemporary: true)
        session.isKeyboardVisible = true

        let sessionWindow = NSWindow(
            contentRect: NSRect(origin: .zero, size: NSSize(width: 1080, height: 720)),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        sessionWindow.title = "Win10 Live QA"
        sessionWindow.isReleasedWhenClosed = false
        let sessionHosting = NSHostingView(
            rootView: RemoteDesktopView(viewModel: session, managesSessionLifecycle: false, onDisconnect: {
                session.requestDisconnect()
            })
            .environment(\.locale, AppLanguageSettings.shared.locale)
            .tint(.blue)
        )
        sessionHosting.frame = NSRect(origin: .zero, size: NSSize(width: 1080, height: 720))
        sessionWindow.contentView = sessionHosting
        sessionWindow.center()
        sessionWindow.orderFrontRegardless()

        session.startSession()
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if session.hasReceivedFirstFrame && session.sessionState == .connected && session.metrics.hasLatencyMeasurements {
                break
            }
            if case .failed(let err) = session.sessionState {
                sessionWindow.close()
                XCTFail("Live GUI RDP session failed: \(err)")
                return
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual(session.sessionState, .connected)
        XCTAssertTrue(session.hasReceivedFirstFrame)
        try await Task.sleep(nanoseconds: 1_500_000_000)
        sessionHosting.layoutSubtreeIfNeeded()
        sessionWindow.displayIfNeeded()

        // Capture live window overlays + composite Metal framebuffer underneath (since MTKView CAMetalLayer is GPU-backed)
        if let contentView = sessionWindow.contentView,
           let rep = contentView.bitmapImageRepForCachingDisplay(in: contentView.bounds),
           let fbImage = session.captureScreenshotImage() {
            contentView.cacheDisplay(in: contentView.bounds, to: rep)
            let fbRep = NSBitmapImageRep(cgImage: fbImage)
            if let fbPng = fbRep.representation(using: .png, properties: [:]) {
                try fbPng.write(to: outputDir.appendingPathComponent("gui_rdp_live_framebuffer.png"))
            }
            // Render the SwiftUI view without MTKView clear-layer opacity over the live desktop image:
            let viewBounds = contentView.bounds
            let fitScale = min(viewBounds.width / CGFloat(fbImage.width), viewBounds.height / CGFloat(fbImage.height))
            let drawW = CGFloat(fbImage.width) * fitScale
            let drawH = CGFloat(fbImage.height) * fitScale
            let drawRect = NSRect(
                x: (viewBounds.width - drawW) / 2,
                y: (viewBounds.height - drawH) / 2,
                width: drawW,
                height: drawH
            )
            // Capture the HUD + Keyboard Toolbar directly via SwiftUI overlay snapshot
            let uiImage = NSImage(size: viewBounds.size)
            uiImage.lockFocus()
            NSColor(red: 0.055, green: 0.07, blue: 0.09, alpha: 1.0).setFill()
            viewBounds.fill()
            NSImage(cgImage: fbImage, size: NSSize(width: fbImage.width, height: fbImage.height))
                .draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            // Overlay top bar & bottom keyboard toolbar strips from rep
            let topStrip = NSRect(x: 0, y: viewBounds.height - 76, width: viewBounds.width, height: 76)
            rep.draw(in: topStrip, from: topStrip, operation: .sourceOver, fraction: 1.0, respectFlipped: false, hints: nil)
            let bottomStrip = NSRect(x: 0, y: 0, width: viewBounds.width, height: 64)
            rep.draw(in: bottomStrip, from: bottomStrip, operation: .sourceOver, fraction: 1.0, respectFlipped: false, hints: nil)
            uiImage.unlockFocus()
            if let tiff = uiImage.tiffRepresentation,
               let outRep = NSBitmapImageRep(data: tiff),
               let png = outRep.representation(using: .png, properties: [:]) {
                try png.write(to: outputDir.appendingPathComponent("gui_rdp_live_session.png"))
            }
        }

        // Verify Display Quality sheet in live session
        try await snapshotWindow(
            DisplayQualitySettingsView(viewModel: session).tint(.blue),
            title: "Display Quality",
            size: NSSize(width: 480, height: 420),
            filename: "gui_display_quality_en.png"
        )

        // Clean disconnect
        session.requestDisconnect()
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(session.sessionState, .disconnected)
        sessionWindow.close()
    }
    #endif
}
