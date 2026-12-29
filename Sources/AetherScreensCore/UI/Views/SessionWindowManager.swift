#if os(macOS)
import AppKit
import SwiftUI

/// A native window owns each Mac connection independently of library sheets and
/// SwiftUI visibility changes (including minimizing or covering the window).
@MainActor
public final class SessionWindowManager: NSObject, NSWindowDelegate {
    public static let shared = SessionWindowManager()
    private let registry = SessionRegistry.shared
    private var controllers: [UUID: NSWindowController] = [:]
    private var toolbarControllers: [UUID: SessionWindowToolbarController] = [:]
    private var auxiliaryControllers: [String: NSWindowController] = [:]
    private var programmaticClosingIDs: Set<UUID> = []

    public var focusedSession: SessionViewModel? {
        registry.activeSessionID.flatMap { registry.session(for: $0) }
    }

    /// Only the minimum size constrains the window. The default options also apply the content's
    /// intrinsic size, so a wide child (such as the keyboard toolbar) would resize and move the window.
    static func makeHostingView<Content: View>(_ content: Content) -> NSHostingView<Content> {
        let view = NSHostingView(rootView: content)
        view.sizingOptions = [.minSize]
        return view
    }

    @discardableResult
    public func open(_ session: SessionViewModel, reuseExisting: Bool = true) -> UUID {
        let id = registry.register(session, reuseExisting: reuseExisting)
        if controllers[id] != nil {
            focus(id)
            return id
        }
        guard let registered = registry.session(for: id) else { return id }
        let content = SessionWindowContent(session: registered) { [weak self] in self?.close(id) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = registry.sessions.first(where: { $0.id == id })?.title ?? registered.device.name
        window.subtitle = Self.windowSubtitle(for: registered)
        window.tabbingIdentifier = "com.aethernative.aetherscreens.session"
        window.tabbingMode = AppSessionPreferences.shared.preferTabbedSessionWindows ? .preferred : .disallowed
        window.minSize = NSSize(width: 800, height: 560)
        window.isReleasedWhenClosed = false
        window.contentView = Self.makeHostingView(content)
        let toolbarController = SessionWindowToolbarController(
            window: window,
            session: registered,
            onDisconnect: { [weak self] in
                registered.requestDisconnect()
                self?.close(id)
            }
        )
        toolbarControllers[id] = toolbarController
        window.delegate = self
        window.center()
        if let previous = controllers.values.first?.window {
            if AppSessionPreferences.shared.preferTabbedSessionWindows {
                previous.addTabbedWindow(window, ordered: .above)
            } else {
                _ = window.cascadeTopLeft(from: NSPoint(x: previous.frame.minX + 24, y: previous.frame.maxY - 24))
            }
        }
        let controller = NSWindowController(window: window)
        controllers[id] = controller
        controller.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        registry.activate(id)
        registered.startSession()
        return id
    }

    static func windowSubtitle(for session: SessionViewModel) -> String {
        let proto = session.device.remoteProtocol.rawValue
        let res = session.remoteDesktopSize != .zero
            ? "\(Int(session.remoteDesktopSize.width))×\(Int(session.remoteDesktopSize.height))"
            : nil
        var parts = [proto]
        if session.device.isTailscaleNode { parts.append("Tailscale") }
        if session.isObserveOnly { parts.append(AppLocalization.string("Observe Only")) }
        if let res { parts.append(res) }
        return parts.joined(separator: " · ")
    }

    public func focus(_ id: UUID) {
        guard let window = controllers[id]?.window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        registry.activate(id)
    }

    public func activateSession(for session: SessionViewModel) {
        guard let id = controllers.first(where: { registry.session(for: $0.key) === session })?.key else { return }
        registry.activate(id)
    }

    /// Returns whether `window` is a session or auxiliary display window managed by `SessionWindowManager`.
    public func isManagedWindow(_ window: NSWindow) -> Bool {
        controllers.values.contains { $0.window === window }
            || auxiliaryControllers.values.contains { $0.window === window }
    }

    public func close(_ id: UUID) {
        if let window = controllers[id]?.window {
            programmaticClosingIDs.insert(id)
            window.close()
        }
    }

    public func refreshWindowMetadata(for session: SessionViewModel) {
        guard let window = window(for: session) else { return }
        window.subtitle = Self.windowSubtitle(for: session)
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let id = controllers.first(where: { $0.value.window === sender })?.key else {
            return true
        }
        if programmaticClosingIDs.remove(id) != nil {
            return true
        }
        guard AppSessionPreferences.shared.confirmBeforeClosingActiveSession,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              let session = registry.session(for: id),
              session.sessionState == .connected else {
            return true
        }
        let alert = NSAlert()
        alert.messageText = AppLocalization.format("Disconnect from \"%@\"?", session.device.name)
        alert.informativeText = AppLocalization.string("Closing this window will end the active remote session.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: AppLocalization.string("Disconnect"))
        alert.addButton(withTitle: AppLocalization.string("Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    public func auxiliaryWindowCount(for deviceID: UUID) -> Int {
        let prefix = "\(deviceID.uuidString)_display_"
        return auxiliaryControllers.keys.filter { $0.hasPrefix(prefix) }.count
    }

    public func closeAuxiliaryDisplayWindows(for deviceID: UUID) {
        let prefix = "\(deviceID.uuidString)_display_"
        let matchingKeys = auxiliaryControllers.keys.filter { $0.hasPrefix(prefix) }
        for key in matchingKeys {
            let controller = auxiliaryControllers.removeValue(forKey: key)
            controller?.window?.delegate = nil
            controller?.window?.close()
        }
    }

    public func openAuxiliaryDisplayWindow(for session: SessionViewModel, display: DisplayInfo) {
        let key = "\(session.device.id.uuidString)_display_\(display.id)"
        if let existing = auxiliaryControllers[key]?.window {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let view = AuxiliaryDisplayWindowView(session: session, display: display)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "\(session.device.name) — \(AppLocalization.message(display.name)) (\(display.resolutionDescription))"
        window.minSize = NSSize(width: 640, height: 420)
        window.isReleasedWhenClosed = false
        window.contentView = Self.makeHostingView(view)
        window.delegate = self
        window.center()
        if let primary = self.window(for: session) {
            _ = window.cascadeTopLeft(from: NSPoint(x: primary.frame.minX + 36, y: primary.frame.maxY - 36))
        }
        let controller = NSWindowController(window: window)
        auxiliaryControllers[key] = controller
        controller.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
    }

    private func window(for session: SessionViewModel) -> NSWindow? {
        for (id, controller) in controllers {
            if registry.session(for: id) === session {
                return controller.window
            }
        }
        return nil
    }

    public func isToolbarVisible(for session: SessionViewModel) -> Bool {
        for (id, controller) in toolbarControllers where registry.session(for: id) === session {
            return controller.isToolbarVisible
        }
        return AppSessionPreferences.shared.showSessionToolbar
    }

    public func toggleToolbar(for session: SessionViewModel) {
        for (id, controller) in toolbarControllers where registry.session(for: id) === session {
            controller.toggleToolbar()
            return
        }
        AppSessionPreferences.shared.showSessionToolbar.toggle()
    }

    public func setAllToolbarsVisible(_ visible: Bool) {
        for controller in toolbarControllers.values {
            controller.setToolbarVisible(visible)
        }
    }

    public func isFloating(for session: SessionViewModel) -> Bool {
        guard let window = window(for: session) else { return false }
        return window.level == .floating
    }

    @discardableResult
    public func toggleFloating(for session: SessionViewModel) -> Bool {
        guard let window = window(for: session) else { return false }
        let nextFloating = window.level != .floating
        window.level = nextFloating ? .floating : .normal
        return nextFloating
    }

    public func fitWindowToRemoteAspectRatio(for session: SessionViewModel, remoteSize: CGSize) {
        guard let window = window(for: session),
              remoteSize.width > 0, remoteSize.height > 0 else { return }
        let screenFrame = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let targetFrame = Self.calculateAspectRatioFrame(
            currentFrame: window.frame,
            remoteSize: remoteSize,
            visibleScreenFrame: screenFrame,
            minSize: window.minSize
        )
        window.setFrame(targetFrame, display: true, animate: true)
    }

    /// Computes a new window frame matching the remote desktop's aspect ratio, centered on `currentFrame` and clamped to `visibleScreenFrame`.
    public static func calculateAspectRatioFrame(
        currentFrame: CGRect,
        remoteSize: CGSize,
        visibleScreenFrame: CGRect,
        minSize: CGSize = CGSize(width: 800, height: 560)
    ) -> CGRect {
        guard remoteSize.width > 0, remoteSize.height > 0 else { return currentFrame }
        let aspect = remoteSize.width / remoteSize.height
        let maxW = max(minSize.width, visibleScreenFrame.width)
        let maxH = max(minSize.height, visibleScreenFrame.height)

        var newW = min(max(currentFrame.width, minSize.width), maxW)
        var newH = newW / aspect

        if newH < minSize.height {
            newH = minSize.height
            newW = min(newH * aspect, maxW)
        }
        if newH > maxH {
            newH = maxH
            newW = max(minSize.width, newH * aspect)
        }

        var originX = currentFrame.midX - newW / 2.0
        var originY = currentFrame.midY - newH / 2.0

        originX = min(max(originX, visibleScreenFrame.minX), visibleScreenFrame.maxX - newW)
        originY = min(max(originY, visibleScreenFrame.minY), visibleScreenFrame.maxY - newH)

        return CGRect(x: originX.rounded(), y: originY.rounded(), width: newW.rounded(), height: newH.rounded())
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let id = controllers.first(where: { $0.value.window === window })?.key else { return }
        registry.activate(id)
    }

    public func windowDidBecomeMain(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let id = controllers.first(where: { $0.value.window === window })?.key else { return }
        registry.activate(id)
    }

    public func windowDidResignKey(_ notification: Notification) {
        // Attached modal sheets (file transfer, display quality, keyboard customization)
        // resign key status from the parent session NSWindow while keeping the session main.
        // Switching to another session window deactivates this session via registry.activate(_:).
    }

    public func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if let auxKey = auxiliaryControllers.first(where: { $0.value.window === window })?.key {
            auxiliaryControllers.removeValue(forKey: auxKey)
            return
        }
        guard let id = controllers.first(where: { $0.value.window === window })?.key else { return }
        programmaticClosingIDs.remove(id)
        if let session = registry.remove(id) {
            closeAuxiliaryDisplayWindows(for: session.device.id)
            if !session.isDisconnectRequested {
                // Only force-disconnect when the window was closed directly without
                // going through `requestDisconnect()`, so graceful disconnect actions
                // (Lock Screen / Log Out / Hot Corner) can finish flushing first.
                session.endSession()
                session.client.disconnect()
                session.rdpClient?.disconnect()
            }
        }
        controllers.removeValue(forKey: id)
        toolbarControllers.removeValue(forKey: id)
    }
}

@MainActor
private final class AuxiliaryDisplayMetalHost: ObservableObject {
    let renderer: MetalScreenRenderer?

    init(framebuffer: Framebuffer) {
        let r = MetalScreenRenderer(metrics: PerformanceMetrics())
        r?.framebuffer = framebuffer
        self.renderer = r
    }

    func release() {
        renderer?.releaseSessionResources()
    }
}

private struct AuxiliaryDisplayWindowView: View {
    @ObservedObject var session: SessionViewModel
    let display: DisplayInfo
    @StateObject private var metalHost: AuxiliaryDisplayMetalHost
    @State private var fallbackTick: UInt64 = 0

    init(session: SessionViewModel, display: DisplayInfo) {
        self.session = session
        self.display = display
        _metalHost = StateObject(wrappedValue: AuxiliaryDisplayMetalHost(framebuffer: session.framebuffer))
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.ignoresSafeArea()
                if let renderer = metalHost.renderer {
                    MetalScreenView(renderer: renderer, sourceRect: display.id == 0 ? nil : display.bounds)
                        .onReceive(session.frameUpdates) { _ in
                            renderer.notifyFrameUpdated()
                        }
                        .onDisappear {
                            metalHost.release()
                        }
                } else if let cgImage = croppedFallbackImage {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .id(fallbackTick)
                        .onReceive(session.frameUpdates) { _ in
                            fallbackTick &+= 1
                        }
                } else {
                    ProgressView()
                        .tint(.white)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                SpatialTapGesture()
                    .onEnded { event in
                        guard !session.isObserveOnly,
                              let remotePoint = AuxiliaryDisplayCoordinateMapper.mapToRemoteDesktop(
                                  pointInView: event.location,
                                  viewSize: geometry.size,
                                  displayBounds: display.bounds
                              ) else { return }
                        let rx = UInt16(min(CGFloat(UInt16.max), max(0, remotePoint.x)))
                        let ry = UInt16(min(CGFloat(UInt16.max), max(0, remotePoint.y)))
                        if session.isRDP {
                            session.rdpClient?.sendPointerEvent(buttonMask: .left, x: rx, y: ry)
                            session.rdpClient?.sendPointerEvent(buttonMask: [], x: rx, y: ry)
                        } else {
                            session.client.sendPointerEvent(buttonMask: .left, x: rx, y: ry)
                            session.client.sendPointerEvent(buttonMask: [], x: rx, y: ry)
                        }
                    }
            )
        }
    }

    private var croppedFallbackImage: CGImage? {
        guard let full = session.currentImage ?? session.framebuffer.makeCGImage() else { return nil }
        guard display.id != 0 else { return full }
        let fullRect = CGRect(x: 0, y: 0, width: full.width, height: full.height)
        let clamped = display.bounds.integral.intersection(fullRect)
        guard clamped.width > 0, clamped.height > 0 else { return full }
        return full.cropping(to: clamped) ?? full
    }
}

private struct SessionWindowContent: View {
    @ObservedObject private var languageSettings = AppLanguageSettings.shared
    @ObservedObject var session: SessionViewModel
    let close: () -> Void

    var body: some View {
        RemoteDesktopView(viewModel: session, managesSessionLifecycle: false, onDisconnect: {
            session.requestDisconnect()
            close()
        })
            .environment(\.locale, languageSettings.locale)
            .aetherThemeRoot()
            .onChange(of: session.isObserveOnly) { _, _ in
                SessionWindowManager.shared.refreshWindowMetadata(for: session)
            }
            .onChange(of: session.remoteDesktopSize) { _, _ in
                SessionWindowManager.shared.refreshWindowMetadata(for: session)
            }
    }
}
#endif
