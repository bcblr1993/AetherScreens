import XCTest
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif
@testable import AetherScreensCore

final class AetherColorStudyThemeAndUIRedesignTests: XCTestCase {

    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suite = "AetherThemeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (defaults, suite)
    }

    func testAllElevenColorStudiesExactFourTierHexPalettes() {
        XCTAssertEqual(AetherColorStudy.allCases.count, 11)
        XCTAssertEqual(AetherColorStudy.livingStudies.count, 10)

        let expected: [AetherColorStudy: (badge: String, tiers: [String])] = [
            .pureMonochrome: ("00", ["#FFFFFF", "#EFEFF4", "#2C2C32", "#141417"]),
            .cashmereSand:   ("01", ["#F6F1E9", "#DFD1BF", "#9D8C7A", "#2F2721"]),
            .velvetBordeaux: ("02", ["#F6ECEE", "#D5A7B1", "#7E3546", "#2A0E16"]),
            .nordicFjord:    ("03", ["#EDF3F7", "#A3BED0", "#3A617E", "#0F1F2E"]),
            .smokedIris:     ("04", ["#F2EEF6", "#C8BCD6", "#6D5B7E", "#22192B"]),
            .amberDusk:      ("05", ["#FAF2E2", "#E4BE82", "#A66332", "#2C170C"]),
            .champagneSlate: ("06", ["#F9F5EB", "#E2D4B7", "#8B8780", "#242321"]),
            .venetianClay:   ("07", ["#F8ECE4", "#DFB39E", "#A85848", "#3B1E1B"]),
            .silverNoir:     ("08", ["#F5F5F3", "#C4C5C1", "#5A5C60", "#131416"]),
            .obsidianPine:   ("09", ["#E8EFEA", "#8FA89B", "#1E4D45", "#0B1F1C"]),
            .kyotoMatcha:    ("10", ["#F5F3E8", "#C9CFAF", "#68734A", "#252A18"])
        ]

        for (study, spec) in expected {
            XCTAssertEqual(study.numberBadge, spec.badge, "Badge mismatch for \(study)")
            XCTAssertEqual(study.tierHexes, spec.tiers, "Tier HEX mismatch for \(study)")
            let (t1, t2, t3, t4) = study.tiers
            XCTAssertEqual([t1.hexString, t2.hexString, t3.hexString, t4.hexString], spec.tiers)
        }
    }

    func testPiecewiseSplineContinuousEvolutionAndWavefront() {
        for study in AetherColorStudy.livingStudies {
            let low = study.resolveTokens(position: 0.15, isDark: true)
            let mid = study.resolveTokens(position: 0.50, isDark: true)
            let high = study.resolveTokens(position: 0.85, isDark: true)

            XCTAssertEqual(low.phaseLocalizationKey, "Obsidian Phase")
            XCTAssertEqual(mid.phaseLocalizationKey, "Chromatic Phase")
            XCTAssertEqual(high.phaseLocalizationKey, "Silk Light Phase")

            XCTAssertLessThan(low.waveRatio, mid.waveRatio)
            XCTAssertLessThan(mid.waveRatio, high.waveRatio)
            XCTAssertEqual(mid.waveRatio, 0.50, accuracy: 0.0001)

            // Chip luminance must evolve upward from Obsidian -> Chromatic -> Silk Light in dark mode
            XCTAssertLessThan(low.chipBg.relativeLuminance, mid.chipBg.relativeLuminance, "Dark chip did not brighten from 15% to 50% for \(study)")
            XCTAssertLessThan(mid.chipBg.relativeLuminance, high.chipBg.relativeLuminance, "Dark chip did not brighten from 50% to 85% for \(study)")
            XCTAssertNotEqual(low.panelBg.hexString, high.panelBg.hexString)
        }
    }

    func testAllStudiesAndPositionsSatisfyWCAGContrastStandards() {
        let positions: [Double] = [0.0, 0.15, 0.35, 0.50, 0.75, 0.85, 1.0]
        let white = AetherRGB(255, 255, 255)

        for study in AetherColorStudy.allCases {
            for isDark in [true, false] {
                for p in positions {
                    let tok = study.resolveTokens(position: p, isDark: isDark)
                    let primaryOnPanel = tok.inkPrimary.contrastRatio(with: tok.panelBg)
                    let primaryOnStage = tok.inkPrimary.contrastRatio(with: tok.stageBg)
                    let mutedOnStage = tok.inkMuted.contrastRatio(with: tok.stageBg)
                    let whiteOnCTA = white.contrastRatio(with: tok.ctaRgb)

                    XCTAssertGreaterThanOrEqual(
                        primaryOnPanel, 7.0,
                        "Primary ink on panel failed AAA (\(primaryOnPanel)) for \(study) dark=\(isDark) p=\(p)"
                    )
                    XCTAssertGreaterThanOrEqual(
                        primaryOnStage, 7.0,
                        "Primary ink on stage failed AAA (\(primaryOnStage)) for \(study) dark=\(isDark) p=\(p)"
                    )
                    XCTAssertGreaterThanOrEqual(
                        mutedOnStage, 4.2,
                        "Muted ink on stage too low (\(mutedOnStage)) for \(study) dark=\(isDark) p=\(p)"
                    )
                    XCTAssertGreaterThanOrEqual(
                        whiteOnCTA, 4.75,
                        "White label on 32pt CTA failed contrast (\(whiteOnCTA)) for \(study) dark=\(isDark) p=\(p)"
                    )
                }
            }
        }
    }

    @MainActor
    func testThemeControllerPersistenceClampingAndReset() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let controller = AetherThemeController(defaults: defaults)
        XCTAssertEqual(controller.selectedStudy, .nordicFjord)
        XCTAssertEqual(controller.spectrumPosition, 0.78, accuracy: 0.001)
        XCTAssertEqual(controller.appearanceMode, .system)
        XCTAssertTrue(controller.livingMotionEnabled)

        controller.selectedStudy = .champagneSlate
        controller.spectrumPosition = 1.45 // clamps to 1.0
        XCTAssertEqual(controller.spectrumPosition, 1.0, accuracy: 0.0001)
        controller.spectrumPosition = -0.3 // clamps to 0.0
        XCTAssertEqual(controller.spectrumPosition, 0.0, accuracy: 0.0001)

        controller.spectrumPosition = 0.82
        controller.appearanceMode = .dark
        controller.livingMotionEnabled = false

        let reloaded = AetherThemeController(defaults: defaults)
        XCTAssertEqual(reloaded.selectedStudy, .champagneSlate)
        XCTAssertEqual(reloaded.spectrumPosition, 0.82, accuracy: 0.001)
        XCTAssertEqual(reloaded.appearanceMode, .dark)
        XCTAssertFalse(reloaded.livingMotionEnabled)

        reloaded.resetToDefault()
        XCTAssertEqual(reloaded.selectedStudy, .pureMonochrome)

        // Picking a percentage preset from Pure Monochrome activates a living spectrum study
        reloaded.selectPresetPercentage(50)
        XCTAssertFalse(reloaded.selectedStudy.isClassic)
        XCTAssertEqual(reloaded.spectrumPosition, 0.50, accuracy: 0.001)
    }

    func testHostPortAutoSplitAndBlankNameFallback() throws {
        let rdpSplit = try XCTUnwrap(AetherHostPortParser.splitIfExplicitPort("10.8.5.251:3389"))
        XCTAssertEqual(rdpSplit.host, "10.8.5.251")
        XCTAssertEqual(rdpSplit.port, "3389")
        XCTAssertEqual(rdpSplit.suggestedProtocol, .rdp)

        let vncSplit = try XCTUnwrap(AetherHostPortParser.splitIfExplicitPort("studio-mac.local:5900"))
        XCTAssertEqual(vncSplit.host, "studio-mac.local")
        XCTAssertEqual(vncSplit.port, "5900")
        XCTAssertEqual(vncSplit.suggestedProtocol, .rfb)

        let ipv6Bracketed = try XCTUnwrap(AetherHostPortParser.splitIfExplicitPort("[2001:db8::42]:3389"))
        XCTAssertEqual(ipv6Bracketed.host, "2001:db8::42")
        XCTAssertEqual(ipv6Bracketed.port, "3389")
        XCTAssertEqual(ipv6Bracketed.suggestedProtocol, .rdp)

        // Bare IPv6 address must NOT be split as host:port
        XCTAssertNil(AetherHostPortParser.splitIfExplicitPort("2001:db8::42"))
        // Out-of-range port must not split
        XCTAssertNil(AetherHostPortParser.splitIfExplicitPort("10.8.5.251:70000"))

        // Blank display name automatically falls back to host IP (Jump Desktop style)
        let req = try XCTUnwrap(ConnectionRequest(host: "10.8.5.252", port: "3389", name: "   ", remoteProtocol: .rdp))
        XCTAssertEqual(req.device.name, "10.8.5.252")
        XCTAssertEqual(req.device.port, 3389)
        XCTAssertEqual(req.device.remoteProtocol, .rdp)
    }

    func testJumpSidebarPrimaryCategoriesAndBilingualLocalization() {
        XCTAssertEqual(DeviceCategory.sidebarPrimaryCategories, [.all, .recent, .nearby])

        let recentDev = RemoteDevice(name: "Recent Win", host: "10.8.5.1", port: 3389, deviceType: .windows, remoteProtocol: .rdp, lastConnected: Date())
        let neverDev = RemoteDevice(name: "Fresh Win", host: "10.8.5.2", port: 3389, deviceType: .windows, remoteProtocol: .rdp, lastConnected: nil)
        XCTAssertTrue(DeviceCategory.recent.matches(recentDev))
        XCTAssertFalse(DeviceCategory.recent.matches(neverDev))

        // Verify bilingual localizations for all 11 themes and redesigned UI keys
        for study in AetherColorStudy.allCases {
            let zh = AppLocalization.string(study.localizationKey, language: .simplifiedChinese)
            let en = AppLocalization.string(study.localizationKey, language: .english)
            XCTAssertFalse(zh.isEmpty)
            XCTAssertNotEqual(zh, en, "Expected localized Chinese translation for \(study.localizationKey)")
        }
        XCTAssertEqual(AppLocalization.string("Appearance & Themes", language: .simplifiedChinese), "外观与动态主题")
        XCTAssertEqual(AppLocalization.string("Filter Tags", language: .simplifiedChinese), "筛选标签")
        XCTAssertEqual(AppLocalization.string(DeviceCategory.recent.sidebarTitleKey, language: .simplifiedChinese), "最近连接")
    }

    #if os(macOS)
    @MainActor
    func testOffscreenNSHostingViewRenderingAcrossThemesAndModals() throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DeviceStore(userDefaults: defaults, keychain: KeychainStore(serviceName: "test.\(suite)"))
        store.addDevice(RemoteDevice(name: "10.8.5.251", host: "10.8.5.251", port: 3389, deviceType: .windows, remoteProtocol: .rdp, tags: ["公司机器"]))
        store.addDevice(RemoteDevice(name: "Mac Studio", host: "100.64.0.3", port: 5900, deviceType: .mac, remoteProtocol: .rfb, tags: ["公司机器"]))
        let vm = DeviceListViewModel(store: store, userDefaults: defaults)

        func renderAverageColor<V: View>(_ view: V, size: CGSize) throws -> AetherRGB {
            let hosting = NSHostingView(rootView: view)
            hosting.frame = CGRect(origin: .zero, size: size)
            hosting.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            var rSum = 0.0, gSum = 0.0, bSum = 0.0, samples = 0.0
            for y in stride(from: 20, to: Int(size.height) - 20, by: 25) {
                for x in stride(from: 20, to: Int(size.width) - 20, by: 25) {
                    if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) {
                        rSum += Double(c.redComponent * 255.0)
                        gSum += Double(c.greenComponent * 255.0)
                        bSum += Double(c.blueComponent * 255.0)
                        samples += 1
                    }
                }
            }
            XCTAssertGreaterThan(samples, 10)
            return AetherRGB(rSum / samples, gSum / samples, bSum / samples)
        }

        let themeCtrl = AetherThemeController(defaults: defaults)
        themeCtrl.selectedStudy = .nordicFjord
        themeCtrl.spectrumPosition = 0.80
        themeCtrl.appearanceMode = .dark
        let nordicAvg = try renderAverageColor(
            TailscaleSettingsSheet(viewModel: vm, initialTab: .appearance, themeController: themeCtrl)
                .aetherThemeRoot(controller: themeCtrl),
            size: CGSize(width: 760, height: 590)
        )

        themeCtrl.selectedStudy = .amberDusk
        themeCtrl.spectrumPosition = 0.80
        let amberAvg = try renderAverageColor(
            TailscaleSettingsSheet(viewModel: vm, initialTab: .appearance, themeController: themeCtrl)
                .aetherThemeRoot(controller: themeCtrl),
            size: CGSize(width: 760, height: 590)
        )

        // Nordic Fjord (cool blue) vs Amber Dusk (warm amber) must produce visibly distinct rendered pixels
        XCTAssertGreaterThan(abs(nordicAvg.r - amberAvg.r) + abs(nordicAvg.b - amberAvg.b), 6.0)

        // Render streamlined AddDeviceSheet and QuickSwitcherView without layout errors
        _ = try renderAverageColor(
            AddDeviceSheet(viewModel: vm).aetherThemeRoot(controller: themeCtrl),
            size: CGSize(width: 480, height: 420)
        )
        _ = try renderAverageColor(
            QuickSwitcherView(
                viewModel: vm,
                onFocusSession: { _ in },
                onConnectDevice: { _, _ in },
                onConnectNearby: { _ in },
                onQuickAddressConnect: { _, _, _ in }
            ).aetherThemeRoot(controller: themeCtrl),
            size: CGSize(width: 540, height: 420)
        )

        if let exportDir = ProcessInfo.processInfo.environment["AETHERSCREENS_EXPORT_SNAPSHOT_DIR"], !exportDir.isEmpty {
            try exportVerificationSnapshots(to: URL(fileURLWithPath: exportDir, isDirectory: true), defaults: defaults, suite: suite)
        }
    }

    @MainActor
    private func exportVerificationSnapshots(to dir: URL, defaults: UserDefaults, suite: String) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let prevLang = AppLanguageSettings.shared.language
        AppLanguageSettings.shared.language = .simplifiedChinese
        defer { AppLanguageSettings.shared.language = prevLang }

        let store = DeviceStore(userDefaults: defaults, keychain: KeychainStore(serviceName: "snap.\(suite)"))
        store.batchUpdateDevices([
            RemoteDevice(name: "10.8.5.251", host: "10.8.5.251", port: 3389, deviceType: .windows, remoteProtocol: .rdp, lastConnected: Date(), tags: ["公司机器", "陈艳男"]),
            RemoteDevice(name: "10.8.5.252", host: "10.8.5.252", port: 3389, deviceType: .windows, remoteProtocol: .rdp, lastConnected: Date(), tags: ["公司机器"]),
            RemoteDevice(name: "Mac Studio 主力机", host: "100.64.0.3", port: 5900, deviceType: .mac, remoteProtocol: .rfb, lastConnected: Date(), tags: ["公司机器"]),
            RemoteDevice(name: "10.8.8.70", host: "10.8.8.70", port: 3389, deviceType: .windows, remoteProtocol: .rdp, tags: ["陈艳男"]),
            RemoteDevice(name: "Ubuntu GPU 节点", host: "10.8.12.40", port: 5900, deviceType: .linux, remoteProtocol: .rfb, tags: ["开发测试"]),
            RemoteDevice(name: "MacBook Pro 16", host: "192.168.50.18", port: 5900, deviceType: .mac, remoteProtocol: .rfb, tags: ["笔记本"])
        ])
        let vm = DeviceListViewModel(store: store, userDefaults: defaults)
        let ctrl = AetherThemeController(defaults: defaults)

        func saveSnapshot<V: View>(_ view: V, size: CGSize, isDark: Bool, filename: String) throws {
            let hosting = NSHostingView(rootView: view.environment(\.colorScheme, isDark ? .dark : .light))
            hosting.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: dir.appendingPathComponent(filename))
        }

        ctrl.selectedStudy = .nordicFjord
        ctrl.spectrumPosition = 0.78
        ctrl.appearanceMode = .dark
        try saveSnapshot(
            DeviceListView(viewModel: vm, themeController: ctrl),
            size: CGSize(width: 980, height: 600),
            isDark: true,
            filename: "verified_library_nordic_fjord_dark.png"
        )

        try saveSnapshot(
            AddDeviceSheet(viewModel: vm).aetherThemeRoot(controller: ctrl),
            size: CGSize(width: 488, height: 472),
            isDark: true,
            filename: "verified_add_machine_sheet.png"
        )

        try saveSnapshot(
            QuickSwitcherView(
                viewModel: vm,
                onFocusSession: { _ in },
                onConnectDevice: { _, _ in },
                onConnectNearby: { _ in },
                onQuickAddressConnect: { _, _, _ in }
            ).aetherThemeRoot(controller: ctrl),
            size: CGSize(width: 540, height: 420),
            isDark: true,
            filename: "verified_quick_switcher_palette.png"
        )

        ctrl.selectedStudy = .pureMonochrome
        ctrl.appearanceMode = .dark
        try saveSnapshot(
            DeviceListView(viewModel: vm, themeController: ctrl),
            size: CGSize(width: 980, height: 600),
            isDark: true,
            filename: "verified_library_pure_monochrome_dark.png"
        )

        ctrl.selectedStudy = .kyotoMatcha
        ctrl.spectrumPosition = 0.74
        ctrl.appearanceMode = .light
        try saveSnapshot(
            DeviceListView(viewModel: vm, themeController: ctrl),
            size: CGSize(width: 980, height: 600),
            isDark: false,
            filename: "verified_library_kyoto_matcha_light.png"
        )

        ctrl.selectedStudy = .champagneSlate
        ctrl.spectrumPosition = 0.82
        ctrl.appearanceMode = .dark
        try saveSnapshot(
            TailscaleSettingsSheet(viewModel: vm, initialTab: .appearance, themeController: ctrl)
                .aetherThemeRoot(controller: ctrl),
            size: CGSize(width: 780, height: 645),
            isDark: true,
            filename: "verified_appearance_champagne_slate.png"
        )
    }
    #endif
}
