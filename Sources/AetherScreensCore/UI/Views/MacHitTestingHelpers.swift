import SwiftUI
#if canImport(AppKit)
import AppKit

/// Prevents AppKit's `NSSplitViewController` sidebar adaptor from injecting an unacknowledged
/// 38pt `contentInsets.top` onto SwiftUI's `ScrollView` under `.windowStyle(.hiddenTitleBar)`,
/// which otherwise shifts visual rendering down by 38pt relative to SwiftUI hit-testing & AX frames.
struct SidebarScrollViewInsetNormalizer: NSViewRepresentable {
    func makeNSView(context: Context) -> SidebarScrollInsetNormalizerView {
        SidebarScrollInsetNormalizerView(frame: .zero)
    }

    func updateNSView(_ nsView: SidebarScrollInsetNormalizerView, context: Context) {
        nsView.normalizeNow()
    }
}

final class SidebarScrollInsetNormalizerView: NSView {
    private weak var observedScrollView: NSScrollView?
    private var frameObserver: NSObjectProtocol?
    private var clipBoundsObserver: NSObjectProtocol?
    private var isNormalizing = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        attachAndNormalize()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attachAndNormalize()
        DispatchQueue.main.async { [weak self] in
            self?.normalizeNow()
        }
    }

    override func layout() {
        super.layout()
        normalizeNow()
    }

    deinit {
        if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) }
        if let clipBoundsObserver { NotificationCenter.default.removeObserver(clipBoundsObserver) }
    }

    private func attachAndNormalize() {
        guard let scrollView = Self.findEnclosingScrollView(from: self) else { return }
        if observedScrollView !== scrollView {
            if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) }
            if let clipBoundsObserver { NotificationCenter.default.removeObserver(clipBoundsObserver) }
            observedScrollView = scrollView
            scrollView.postsFrameChangedNotifications = true
            scrollView.contentView.postsBoundsChangedNotifications = true
            frameObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                self?.normalizeNow()
            }
            clipBoundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                self?.normalizeNow()
            }
        }
        normalizeNow()
    }

    func normalizeNow() {
        guard !isNormalizing else { return }
        isNormalizing = true
        defer { isNormalizing = false }
        _ = Self.normalizeEnclosingScrollView(from: self)
    }

    static func findEnclosingScrollView(from view: NSView) -> NSScrollView? {
        var cursor: NSView? = view.superview
        while let current = cursor {
            if let scroll = current as? NSScrollView {
                return scroll
            }
            cursor = current.superview
        }
        return nil
    }

    @discardableResult
    static func normalizeEnclosingScrollView(from view: NSView) -> Bool {
        guard let scrollView = findEnclosingScrollView(from: view) else { return false }
        return normalize(scrollView: scrollView)
    }

    @discardableResult
    static func normalize(scrollView: NSScrollView) -> Bool {
        var changed = false
        let previousTopInset = scrollView.contentInsets.top
        if scrollView.automaticallyAdjustsContentInsets {
            scrollView.automaticallyAdjustsContentInsets = false
            changed = true
        }
        if scrollView.contentInsets.top != 0 || scrollView.contentInsets.bottom != 0
            || scrollView.contentInsets.left != 0 || scrollView.contentInsets.right != 0 {
            scrollView.contentInsets = NSEdgeInsetsZero
            changed = true
        }
        if scrollView.scrollerInsets.top != 0 || scrollView.scrollerInsets.bottom != 0 {
            scrollView.scrollerInsets = NSEdgeInsetsZero
            changed = true
        }
        let clipView = scrollView.contentView
        if clipView.automaticallyAdjustsContentInsets {
            clipView.automaticallyAdjustsContentInsets = false
            changed = true
        }
        if clipView.contentInsets.top != 0 || clipView.contentInsets.bottom != 0
            || clipView.contentInsets.left != 0 || clipView.contentInsets.right != 0 {
            clipView.contentInsets = NSEdgeInsetsZero
            changed = true
        }
        // If AppKit had resting negative scroll origin from the removed top contentInset, reset to 0.
        if clipView.bounds.origin.y < 0 && (previousTopInset > 0 || abs(clipView.bounds.origin.y) <= 64) {
            var origin = clipView.bounds.origin
            origin.y = 0
            clipView.scroll(to: origin)
            scrollView.reflectScrolledClipView(clipView)
            changed = true
        }
        return changed
    }
}

/// AppKit hit-shield backing floating HUD bars over `MacNativeInputView` so stray clicks, drags,
/// right-clicks, and scroll wheels inside HUD islands never pass through to the remote desktop,
/// and the local macOS arrow cursor always remains visible over HUD controls.
struct AetherHUDHitShieldRepresentable: NSViewRepresentable {
    func makeNSView(context: Context) -> AetherHUDHitShieldView {
        AetherHUDHitShieldView(frame: .zero)
    }

    func updateNSView(_ nsView: AetherHUDHitShieldView, context: Context) {
        nsView.window?.invalidateCursorRects(for: nsView)
    }
}

final class AetherHUDHitShieldView: NSView {
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .arrow)
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func rightMouseUp(with event: NSEvent) {}
    override func rightMouseDragged(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func otherMouseUp(with event: NSEvent) {}
    override func otherMouseDragged(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
}

/// Renders centered template SF Symbol images of exact logical box dimensions so macOS
/// borderless `Menu` (`NSPopUpButton`) controls expose full 34×34 / 28×24 clickable hit areas
/// rather than shrinking to the inner 19×14 symbol glyph.
enum AetherMacMenuIcon {
    @MainActor
    private static var cache: [String: NSImage] = [:]

    @MainActor
    static func image(symbol: String, width: CGFloat = 34, height: CGFloat = 34, pointSize: CGFloat = 13, weight: NSFont.Weight = .semibold) -> NSImage {
        let key = "\(symbol)_\(width)x\(height)_\(pointSize)_\(weight.rawValue)"
        if let cached = cache[key] {
            return cached
        }
        let img = NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
            if let sym = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                let s = sym.size
                let drawRect = NSRect(
                    x: (rect.width - s.width) / 2.0,
                    y: (rect.height - s.height) / 2.0,
                    width: s.width,
                    height: s.height
                )
                sym.draw(in: drawRect)
            }
            return true
        }
        img.isTemplate = true
        cache[key] = img
        return img
    }
}
#endif

extension View {
    /// Shields an overlay HUD surface from leaking pointer clicks, drags, scroll wheels, or remote cursor shapes through to the underlying remote desktop canvas.
    @ViewBuilder
    func aetherHUDHitShield() -> some View {
        #if canImport(AppKit)
        self.background(AetherHUDHitShieldRepresentable())
        #else
        self
        #endif
    }
}
