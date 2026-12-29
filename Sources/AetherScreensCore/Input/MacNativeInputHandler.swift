import Foundation
import CoreGraphics

#if canImport(AppKit)
import AppKit
import Combine

/// macOS Native Input View capturing mouse tracking, hover, scroll wheel with momentum, and keyboard events.
public final class MacNativeInputView: NSView, NSTextInputClient {
    public var onPointerEvent: ((RFBConstants.ButtonMask, UInt16, UInt16) -> Void)?
    public var onKeyEvent: ((Bool, UInt32) -> Void)?
    public var onTextEvent: ((String) -> Void)?
    public var isPanning = false {
        didSet {
            guard oldValue != isPanning else { return }
            if isPanning {
                cancelPendingHover()
                lastSentPointer = nil
                lastHoverSentUptime = 0
                if !remoteButtons.isEmpty, let position = remotePointerPosition {
                    remotePointerPosition = nil
                    remoteButtons = []
                    onPointerEvent?([], position.x, position.y)
                }
            }
            lastPanPosition = nil
            lastPointerWindowLocation = nil
            window?.invalidateCursorRects(for: self)
        }
    }
    var cursorSubscription: AnyCancellable?
    private var windowFocusSubscription: AnyCancellable?
    private var currentCursorShape: RFBRemoteCursor?
    private var lastBuiltCursorScale: CGFloat = 1.0
    private(set) var remoteCursor: NSCursor = .arrow

    static func cursorPointScale(
        cursorSize: CGSize,
        canvasBounds: CGSize,
        remoteSize: CGSize,
        backingScaleFactor: CGFloat
    ) -> CGFloat {
        guard cursorSize.width > 0, cursorSize.height > 0 else { return 1.0 }
        // Standard 1x cursors (<= 36px) are already at logical point resolution;
        // HiDPI 1.5x/2x remote cursor bitmaps (> 36px) scale down proportionally on downscaled canvases.
        guard max(cursorSize.width, cursorSize.height) > 36 else {
            return 1.0
        }
        let safeBacking = max(1.0, backingScaleFactor)
        let hasCanvasMapping = canvasBounds.width > 0 && canvasBounds.height > 0
            && remoteSize.width > 0 && remoteSize.height > 0
        let canvasScale = hasCanvasMapping
            ? min(canvasBounds.width / remoteSize.width, canvasBounds.height / remoteSize.height)
            : (1.0 / safeBacking)
        let minScale = 1.0 / safeBacking
        return min(1.0, max(minScale, canvasScale))
    }

    func setRemoteCursor(_ shape: RFBRemoteCursor?) {
        currentCursorShape = shape
        rebuildRemoteCursor(force: true)
    }

    private func rebuildRemoteCursor(force: Bool) {
        if let shape = currentCursorShape {
            if let image = shape.makeCGImage() {
                let backing = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
                let scale = Self.cursorPointScale(
                    cursorSize: CGSize(width: shape.width, height: shape.height),
                    canvasBounds: bounds.size,
                    remoteSize: remoteSize,
                    backingScaleFactor: backing
                )
                if !force, abs(scale - lastBuiltCursorScale) <= 0.001 {
                    return
                }
                lastBuiltCursorScale = scale
                let pointSize = NSSize(
                    width: max(1, CGFloat(shape.width) * scale),
                    height: max(1, CGFloat(shape.height) * scale)
                )
                let scaledHotSpot = NSPoint(
                    x: min(max(0, CGFloat(shape.hotspotX) * scale), max(0, pointSize.width - 0.01)),
                    y: min(max(0, CGFloat(shape.hotspotY) * scale), max(0, pointSize.height - 0.01))
                )
                remoteCursor = NSCursor(
                    image: NSImage(cgImage: image, size: pointSize),
                    hotSpot: scaledHotSpot
                )
            } else if shape.isHidden {
                guard force else { return }
                lastBuiltCursorScale = 1.0
                remoteCursor = NSCursor(image: NSImage(size: NSSize(width: 1, height: 1)), hotSpot: .zero)
            } else {
                guard force else { return }
                lastBuiltCursorScale = 1.0
                remoteCursor = .arrow
            }
        } else {
            guard force else { return }
            lastBuiltCursorScale = 1.0
            remoteCursor = .arrow
        }
        window?.invalidateCursorRects(for: self)
    }

    public override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(visibleRect, cursor: isPanning ? .openHand : remoteCursor)
    }
    public var onPan: ((CGFloat, CGFloat) -> Void)?
    public var onMagnification: ((CGFloat, CGPoint) -> Void)?
    public var isRDP: Bool = false
    public var mapCtrlCopyPasteOnMac: Bool = true
    public var hoverCoalesceInterval: TimeInterval = 0.008
    public var onDragOutsideDetected: (() -> Void)?
    private var didDragOutsideCanvas: Bool = false
    private var lastSentPointer: (buttons: RFBConstants.ButtonMask, x: UInt16, y: UInt16)?
    private var lastHoverSentUptime: TimeInterval = 0
    private var pendingHoverPosition: (x: UInt16, y: UInt16)?
    private var pendingHoverWorkItem: DispatchWorkItem?
    private var lastPanPosition: NSPoint?
    private var lastPointerWindowLocation: NSPoint?
    var viewport: CGRect? {
        didSet {
            // An unrelated SwiftUI update can resend the old geometry before
            // the requested pan reaches layout. Keep its pointer correction.
            if viewport != oldValue { pendingViewportPan = .zero }
        }
    }
    private var pendingViewportPan: CGSize = .zero
    private var remotePointerPosition: (x: UInt16, y: UInt16)?
    private var remoteButtons: RFBConstants.ButtonMask = []
    public var remoteSize: CGSize = CGSize(width: 1920, height: 1080) {
        didSet {
            if oldValue != remoteSize, currentCursorShape != nil {
                rebuildRemoteCursor(force: false)
            }
        }
    }

    public override func setFrameSize(_ newSize: NSSize) {
        let oldSize = frame.size
        super.setFrameSize(newSize)
        if oldSize != newSize, currentCursorShape != nil {
            rebuildRemoteCursor(force: false)
        }
    }

    func isOccludedByOverlay(at windowPoint: NSPoint) -> Bool {
        guard let contentView = window?.contentView else { return false }
        let contentPoint = contentView.convert(windowPoint, from: nil)
        guard let hit = contentView.hitTest(contentPoint) else { return false }
        return hit !== self && !hit.isDescendant(of: self)
    }

    private var trackingArea: NSTrackingArea?
    private var scrollAccumulator = ScrollWheelAccumulator()
    private var markedText = NSAttributedString(string: "")
    private var pressedKeySyms: [UInt16: UInt32] = [:]

    public override var acceptsFirstResponder: Bool { true }

    func releaseRemoteInput() {
        var keys = Set(pressedKeySyms.values)
        for (flag, key) in [(NSEvent.ModifierFlags.command, MacKeyMap.commandLeft),
                            (.option, MacKeyMap.optionLeft), (.control, MacKeyMap.controlLeft),
                            (.shift, MacKeyMap.shiftLeft)] where lastModifierFlags.contains(flag) {
            keys.insert(key)
        }
        let drag = remoteButtons.isEmpty ? nil : remotePointerPosition
        // Clear first: outgoing callbacks may synchronously change focus again.
        pressedKeySyms.removeAll()
        lastModifierFlags = []
        remotePointerPosition = nil
        remoteButtons = []
        cancelPendingHover()
        lastSentPointer = nil
        lastHoverSentUptime = 0
        lastPanPosition = nil
        lastPointerWindowLocation = nil
        scrollAccumulator = ScrollWheelAccumulator()
        markedText = NSAttributedString(string: "")
        for key in keys.sorted() { onKeyEvent?(false, key) }
        if let drag { onPointerEvent?([], drag.x, drag.y) }
    }

    public override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { releaseRemoteInput() }
        return resigned
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        releaseRemoteInput()
        windowFocusSubscription = nil
        if let window {
            let resignKey = NotificationCenter.default.publisher(
                for: NSWindow.didResignKeyNotification, object: window)
            let resignActive = NotificationCenter.default.publisher(
                for: NSApplication.didResignActiveNotification)
            windowFocusSubscription = resignKey.merge(with: resignActive)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.releaseRemoteInput() }
        }
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let options: NSTrackingArea.Options = [
            .mouseEnteredAndExited,
            .mouseMoved,
            .activeInKeyWindow,
            .inVisibleRect
        ]
        let area = NSTrackingArea(rect: bounds, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        self.trackingArea = area
    }

    func translatePoint(_ viewPoint: NSPoint) -> (UInt16, UInt16) {
        guard bounds.width > 0, bounds.height > 0 else { return (0, 0) }
        // macOS AppKit has origin at bottom-left, flip to top-left for RFB
        let flippedY = bounds.height - viewPoint.y
        let scaleX = remoteSize.width / bounds.width
        let scaleY = remoteSize.height / bounds.height

        let rawX = viewPoint.x * scaleX
        let rawY = flippedY * scaleY
        guard rawX.isFinite, rawY.isFinite else { return (0, 0) }
        let maxX = min(CGFloat(UInt16.max), max(0, remoteSize.width - 1))
        let maxY = min(CGFloat(UInt16.max), max(0, remoteSize.height - 1))
        let x = UInt16(min(max(0, rawX), maxX).rounded(.towardZero))
        let y = UInt16(min(max(0, rawY), maxY).rounded(.towardZero))
        return (x, y)
    }

    // MARK: - Mouse Events

    public override func magnify(with event: NSEvent) {
        guard !event.phase.contains(.cancelled) else { return }
        magnify(delta: event.magnification, at: convert(event.locationInWindow, from: nil))
    }

    func magnify(delta: CGFloat, at point: NSPoint) {
        guard delta.isFinite, delta > -1, delta != 0, remoteButtons.isEmpty else { return }
        let visible = viewport ?? bounds
        let anchor = CGPoint(x: point.x - visible.minX,
                             y: bounds.height - point.y - visible.minY)
        onMagnification?(1 + delta, anchor)
    }

    func followPointer(_ point: NSPoint, movement: CGSize) -> NSPoint {
        guard let viewport, !isPanning else { return point }
        // Account for pan requests not yet reflected in the SwiftUI layout.
        let projectedPoint = NSPoint(x: point.x - pendingViewportPan.width,
                                     y: point.y + pendingViewportPan.height)
        let projectedViewport = viewport.offsetBy(dx: -pendingViewportPan.width,
                                                   dy: -pendingViewportPan.height)
        let delta = ViewportTracking.panDelta(canvas: bounds, viewport: projectedViewport,
            pointer: CGPoint(x: projectedPoint.x, y: bounds.height - projectedPoint.y), movement: movement)
        pendingViewportPan.width += delta.width
        pendingViewportPan.height += delta.height
        if delta != .zero { onPan?(delta.width, delta.height) }
        return NSPoint(x: projectedPoint.x - delta.width, y: projectedPoint.y + delta.height)
    }

    private func cancelPendingHover() {
        pendingHoverWorkItem?.cancel()
        pendingHoverWorkItem = nil
        pendingHoverPosition = nil
    }

    private func sendPointer(with event: NSEvent) {
        let windowPoint = event.locationInWindow
        let movement = lastPointerWindowLocation.map {
            CGSize(width: windowPoint.x - $0.x, height: $0.y - windowPoint.y)
        } ?? .zero
        lastPointerWindowLocation = windowPoint
        let follows = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged].contains(event.type)
        let point = convert(windowPoint, from: nil)
        let mapped = followPointer(point, movement: follows ? movement : .zero)
        let (x, y) = translatePoint(mapped)
        remotePointerPosition = (x, y)

        let isButtonEdge = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp].contains(event.type)
        if !isButtonEdge, let last = lastSentPointer, last.buttons == remoteButtons, last.x == x, last.y == y {
            return
        }

        if isButtonEdge || !remoteButtons.isEmpty {
            cancelPendingHover()
            lastSentPointer = (remoteButtons, x, y)
            onPointerEvent?(remoteButtons, x, y)
            return
        }

        // Coalesce pure hover traffic to 120Hz with a trailing flush so resting positions always arrive.
        let now = ProcessInfo.processInfo.systemUptime
        if hoverCoalesceInterval <= 0 || lastHoverSentUptime == 0 || (now - lastHoverSentUptime) >= hoverCoalesceInterval {
            cancelPendingHover()
            lastHoverSentUptime = now
            lastSentPointer = (remoteButtons, x, y)
            onPointerEvent?(remoteButtons, x, y)
            return
        }

        pendingHoverPosition = (x, y)
        if pendingHoverWorkItem == nil {
            let delay = max(0.001, hoverCoalesceInterval - (now - lastHoverSentUptime))
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pendingHoverWorkItem = nil
                guard let pending = self.pendingHoverPosition, self.remoteButtons.isEmpty, !self.isPanning else {
                    self.pendingHoverPosition = nil
                    return
                }
                self.pendingHoverPosition = nil
                self.lastHoverSentUptime = ProcessInfo.processInfo.systemUptime
                self.lastSentPointer = (self.remoteButtons, pending.x, pending.y)
                self.onPointerEvent?(self.remoteButtons, pending.x, pending.y)
            }
            pendingHoverWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    public override func mouseMoved(with event: NSEvent) {
        guard !isPanning, !isOccludedByOverlay(at: event.locationInWindow) else { return }
        sendPointer(with: event)
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if isPanning {
            lastPanPosition = convert(event.locationInWindow, from: nil)
            return
        }
        remoteButtons.insert(.left)
        sendPointer(with: event)
    }

    public override func mouseUp(with event: NSEvent) {
        if isPanning { lastPanPosition = nil; return }
        if didDragOutsideCanvas {
            didDragOutsideCanvas = false
            onDragOutsideDetected?()
        }
        remoteButtons.remove(.left)
        sendPointer(with: event)
    }

    public override func mouseDragged(with event: NSEvent) {
        if isPanning {
            let point = convert(event.locationInWindow, from: nil)
            if let old = lastPanPosition { onPan?(point.x - old.x, old.y - point.y) }
            lastPanPosition = point
            return
        }
        if remoteButtons.contains(.left) {
            let point = convert(event.locationInWindow, from: nil)
            if !bounds.contains(point) {
                didDragOutsideCanvas = true
            }
        }
        sendPointer(with: event)
    }

    public override func rightMouseDown(with event: NSEvent) {
        guard !isPanning else { return }
        window?.makeFirstResponder(self)
        remoteButtons.insert(.right)
        sendPointer(with: event)
    }

    public override func rightMouseUp(with event: NSEvent) {
        guard !isPanning else { return }
        remoteButtons.remove(.right)
        sendPointer(with: event)
    }

    public override func rightMouseDragged(with event: NSEvent) {
        guard !isPanning else { return }
        sendPointer(with: event)
    }

    public override func otherMouseDown(with event: NSEvent) {
        guard !isPanning, event.buttonNumber == 2 else { return }
        window?.makeFirstResponder(self)
        remoteButtons.insert(.middle)
        sendPointer(with: event)
    }

    public override func otherMouseUp(with event: NSEvent) {
        guard !isPanning, event.buttonNumber == 2 else { return }
        remoteButtons.remove(.middle)
        sendPointer(with: event)
    }

    public override func otherMouseDragged(with event: NSEvent) {
        guard !isPanning, event.buttonNumber == 2 else { return }
        sendPointer(with: event)
    }

    public override func scrollWheel(with event: NSEvent) {
        guard !isPanning, !isOccludedByOverlay(at: event.locationInWindow) else { return }
        if event.phase.contains(.began) || event.phase.contains(.cancelled) {
            scrollAccumulator = ScrollWheelAccumulator()
        }
        guard !event.phase.contains(.cancelled) else { return }
        cancelPendingHover()
        lastSentPointer = nil
        lastHoverSentUptime = 0
        let point = followPointer(convert(event.locationInWindow, from: nil), movement: .zero)
        let (x, y) = translatePoint(point)
        remotePointerPosition = (x, y)
        for mask in scrollAccumulator.consume(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas) {
            onPointerEvent?(remoteButtons.union(mask), x, y)
            onPointerEvent?(remoteButtons, x, y)
        }
    }

    // MARK: - Modifier Flags Tracking (Command, Option, Control, Shift)

    private var lastModifierFlags: NSEvent.ModifierFlags = []

    public override func flagsChanged(with event: NSEvent) {
        let current = event.modifierFlags
        // Command
        if current.contains(.command) != lastModifierFlags.contains(.command) {
            onKeyEvent?(current.contains(.command), MacKeyMap.commandLeft)
        }
        // Option
        if current.contains(.option) != lastModifierFlags.contains(.option) {
            onKeyEvent?(current.contains(.option), MacKeyMap.optionLeft)
        }
        // Control
        if current.contains(.control) != lastModifierFlags.contains(.control) {
            onKeyEvent?(current.contains(.control), MacKeyMap.controlLeft)
        }
        // Shift
        if current.contains(.shift) != lastModifierFlags.contains(.shift) {
            onKeyEvent?(current.contains(.shift), MacKeyMap.shiftLeft)
        }
        lastModifierFlags = current
    }

    // MARK: - Keyboard Events

    private func handleCtrlCopyPasteOnMac(with event: NSEvent) -> Bool {
        guard !isRDP, mapCtrlCopyPasteOnMac else { return false }
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard mods == .control else { return false }
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        guard chars == "c" || chars == "v",
              let key = mapMacKeyCode(event.keyCode, characters: event.charactersIgnoringModifiers) else {
            return false
        }
        if lastModifierFlags.contains(.control) {
            onKeyEvent?(false, MacKeyMap.controlLeft)
            lastModifierFlags.remove(.control)
        }
        onKeyEvent?(true, MacKeyMap.commandLeft)
        onKeyEvent?(true, key)
        onKeyEvent?(false, key)
        onKeyEvent?(false, MacKeyMap.commandLeft)
        return true
    }

    private func isLocalAppMenuShortcut(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch (mods, chars) {
        case ([.command], "q"), ([.command], "h"), ([.command], "m"), ([.command], ","), ([.command], "0"):
            return true
        case ([.command, .shift], "o"), ([.command, .shift], "0"), ([.command, .shift], "h"),
             ([.command, .shift], "s"), ([.command, .shift], "v"), ([.command, .shift], "m"),
             ([.command, .shift], "w"), ([.command, .shift], "k"):
            return true
        case ([.command, .option], "a"), ([.command, .option], "t"):
            return true
        default:
            return false
        }
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        if handleCtrlCopyPasteOnMac(with: event) {
            return true
        }
        guard event.modifierFlags.contains(.command) else {
            return super.performKeyEquivalent(with: event)
        }
        if isLocalAppMenuShortcut(event) {
            return super.performKeyEquivalent(with: event)
        }
        if isRDP {
            let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
            let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
            if mods == [.command, .shift], chars == "z", let redoKey = MacKeyMap.keySym(for: "y") {
                if lastModifierFlags.contains(.command) {
                    onKeyEvent?(false, MacKeyMap.commandLeft)
                    lastModifierFlags.remove(.command)
                }
                if lastModifierFlags.contains(.shift) {
                    onKeyEvent?(false, MacKeyMap.shiftLeft)
                    lastModifierFlags.remove(.shift)
                }
                onKeyEvent?(true, MacKeyMap.controlLeft)
                onKeyEvent?(true, redoKey)
                onKeyEvent?(false, redoKey)
                onKeyEvent?(false, MacKeyMap.controlLeft)
                return true
            }
            if mods == .command,
               let first = chars.first,
               ["c", "v", "x", "a", "z", "y", "s", "f", "r"].contains(first),
               let key = mapMacKeyCode(event.keyCode, characters: event.charactersIgnoringModifiers) {
                if lastModifierFlags.contains(.command) {
                    onKeyEvent?(false, MacKeyMap.commandLeft)
                    lastModifierFlags.remove(.command)
                }
                onKeyEvent?(true, MacKeyMap.controlLeft)
                onKeyEvent?(true, key)
                onKeyEvent?(false, key)
                onKeyEvent?(false, MacKeyMap.controlLeft)
                return true
            }
        }
        guard let key = mapMacKeyCode(event.keyCode, characters: event.charactersIgnoringModifiers) else {
            return super.performKeyEquivalent(with: event)
        }
        flagsChanged(with: event)
        onKeyEvent?(true, key)
        onKeyEvent?(false, key)
        return true
    }

    public override func keyDown(with event: NSEvent) {
        if handleCtrlCopyPasteOnMac(with: event) {
            return
        }
        let printable = event.characters?.unicodeScalars.allSatisfy {
            $0.value >= 0x20 && $0.value != 0x7F && $0.value < 0xF700
        } ?? false
        if event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           hasMarkedText() || printable {
            interpretKeyEvents([event])
        } else if let key = mapMacKeyCode(event.keyCode, characters: !event.modifierFlags.intersection([.command, .control, .option]).isEmpty ? event.charactersIgnoringModifiers : event.characters) {
            pressedKeySyms[event.keyCode] = key
            onKeyEvent?(true, key)
        }
    }

    public override func keyUp(with event: NSEvent) {
        if let key = pressedKeySyms.removeValue(forKey: event.keyCode) {
            onKeyEvent?(false, key)
        }
    }

    public func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String ?? "")
        markedText = NSAttributedString(string: "")
        if text.unicodeScalars.contains(where: { $0.value > 127 }) {
            AppLogger.shared.debug("Native composed text committed", category: "Input")
        }
        if let onTextEvent = onTextEvent {
            onTextEvent(text)
            return
        }
        for character in text {
            if let key = MacKeyMap.keySym(for: character) {
                onKeyEvent?(true, key)
                onKeyEvent?(false, key)
            }
        }
    }

    public func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        markedText = (string as? NSAttributedString) ?? NSAttributedString(string: string as? String ?? "")
    }
    public func unmarkText() { markedText = NSAttributedString(string: "") }
    public func hasMarkedText() -> Bool { markedText.length > 0 }
    public func markedRange() -> NSRange { hasMarkedText() ? NSRange(location: 0, length: markedText.length) : NSRange(location: NSNotFound, length: 0) }
    public func selectedRange() -> NSRange { NSRange(location: markedText.length, length: 0) }
    public func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    public func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard range.location != NSNotFound, NSMaxRange(range) <= markedText.length else { return nil }
        actualRange?.pointee = range
        return markedText.attributedSubstring(from: range)
    }
    public func characterIndex(for point: NSPoint) -> Int { 0 }

    /// Computes the local view-coordinate anchor rect for the macOS IME candidate window,
    /// tracking the active pointer location when inside view bounds and falling back to the view midpoint.
    public func candidateRectInViewBounds(preferredViewPoint: NSPoint? = nil) -> NSRect {
        let rawPoint: NSPoint
        if let preferredViewPoint {
            rawPoint = preferredViewPoint
        } else if let windowPoint = lastPointerWindowLocation {
            rawPoint = convert(windowPoint, from: nil)
        } else {
            rawPoint = NSPoint(x: bounds.midX, y: bounds.midY)
        }
        guard bounds.width > 0, bounds.height > 0 else {
            return NSRect(x: rawPoint.x, y: rawPoint.y, width: 1, height: 20)
        }
        let clampedX = min(max(bounds.minX, rawPoint.x), max(bounds.minX, bounds.maxX - 1))
        let clampedY = min(max(bounds.minY, rawPoint.y), max(bounds.minY, bounds.maxY - 20))
        return NSRect(x: clampedX, y: clampedY, width: 1, height: 20)
    }

    public func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        actualRange?.pointee = range
        let viewRect = candidateRectInViewBounds()
        return window?.convertToScreen(convert(viewRect, to: nil)) ?? viewRect
    }

    private func mapMacKeyCode(_ keyCode: UInt16, characters: String?) -> UInt32? {
        switch keyCode {
        case 53: return MacKeyMap.escape
        case 48: return MacKeyMap.tab
        case 36, 76: return MacKeyMap.return
        case 49: return MacKeyMap.space
        case 51: return MacKeyMap.backspace
        case 115: return MacKeyMap.home
        case 116: return MacKeyMap.pageUp
        case 117: return MacKeyMap.delete
        case 119: return MacKeyMap.end
        case 121: return MacKeyMap.pageDown
        case 123: return MacKeyMap.arrowLeft
        case 124: return MacKeyMap.arrowRight
        case 125: return MacKeyMap.arrowDown
        case 126: return MacKeyMap.arrowUp
        case 54, 55, 56, 57, 58, 59, 60, 61, 62: return nil // Modifiers handled in flagsChanged
        // Function keys
        case 122: return MacKeyMap.f1
        case 120: return MacKeyMap.f2
        case 99:  return MacKeyMap.f3
        case 118: return MacKeyMap.f4
        case 96:  return MacKeyMap.f5
        case 97:  return MacKeyMap.f6
        case 98:  return MacKeyMap.f7
        case 100: return MacKeyMap.f8
        case 101: return MacKeyMap.f9
        case 109: return MacKeyMap.f10
        case 103: return MacKeyMap.f11
        case 111: return MacKeyMap.f12
        default:
            if let char = characters?.first, let sym = MacKeyMap.keySym(for: char) {
                return sym
            }
            return nil
        }
    }
}

import SwiftUI

/// SwiftUI representable wrapper for native mouse and keyboard input on macOS
public struct MacNativeInputRepresentable: NSViewRepresentable {
    public let cursorUpdates: CurrentValueSubject<RFBRemoteCursor?, Never>?
    public let onPointerEvent: (RFBConstants.ButtonMask, UInt16, UInt16) -> Void
    public let onKeyEvent: (Bool, UInt32) -> Void
    public let remoteWidth: CGFloat
    public let remoteHeight: CGFloat
    public let viewport: CGRect?
    public let isPanning: Bool
    public let isRDP: Bool
    public let mapCtrlCopyPasteOnMac: Bool
    public let onPan: (CGFloat, CGFloat) -> Void
    public let onMagnification: ((CGFloat, CGPoint) -> Void)?
    public let onTextEvent: ((String) -> Void)?
    public let onDragOutsideDetected: (() -> Void)?

    public init(
        cursorUpdates: CurrentValueSubject<RFBRemoteCursor?, Never>? = nil,
        remoteWidth: CGFloat,
        remoteHeight: CGFloat,
        viewport: CGRect? = nil,
        isPanning: Bool = false,
        isRDP: Bool = false,
        mapCtrlCopyPasteOnMac: Bool = true,
        onPan: @escaping (CGFloat, CGFloat) -> Void = { _, _ in },
        onMagnification: ((CGFloat, CGPoint) -> Void)? = nil,
        onTextEvent: ((String) -> Void)? = nil,
        onDragOutsideDetected: (() -> Void)? = nil,
        onPointerEvent: @escaping (RFBConstants.ButtonMask, UInt16, UInt16) -> Void,
        onKeyEvent: @escaping (Bool, UInt32) -> Void
    ) {
        self.cursorUpdates = cursorUpdates
        self.remoteWidth = remoteWidth
        self.remoteHeight = remoteHeight
        self.viewport = viewport
        self.isPanning = isPanning
        self.isRDP = isRDP
        self.mapCtrlCopyPasteOnMac = mapCtrlCopyPasteOnMac
        self.onPan = onPan
        self.onMagnification = onMagnification
        self.onTextEvent = onTextEvent
        self.onDragOutsideDetected = onDragOutsideDetected
        self.onPointerEvent = onPointerEvent
        self.onKeyEvent = onKeyEvent
    }

    public func makeNSView(context: Context) -> MacNativeInputView {
        let view = MacNativeInputView()
        view.cursorSubscription = cursorUpdates?.sink { [weak view] shape in
            view?.setRemoteCursor(shape)
        }
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.group)
        view.setAccessibilityLabel("Remote desktop input")
        view.isPanning = isPanning
        view.isRDP = isRDP
        view.mapCtrlCopyPasteOnMac = mapCtrlCopyPasteOnMac
        view.viewport = viewport
        view.onPan = onPan
        view.onMagnification = onMagnification
        view.onTextEvent = onTextEvent
        view.onDragOutsideDetected = onDragOutsideDetected
        view.remoteSize = CGSize(width: remoteWidth, height: remoteHeight)
        view.onPointerEvent = onPointerEvent
        view.onKeyEvent = onKeyEvent

        DispatchQueue.main.async {
            view.window?.makeFirstResponder(view)
        }
        return view
    }

    public static func dismantleNSView(_ nsView: MacNativeInputView, coordinator: ()) {
        nsView.releaseRemoteInput()
        nsView.cursorSubscription = nil
    }

    public func updateNSView(_ nsView: MacNativeInputView, context: Context) {
        nsView.isPanning = isPanning
        nsView.isRDP = isRDP
        nsView.mapCtrlCopyPasteOnMac = mapCtrlCopyPasteOnMac
        nsView.viewport = viewport
        nsView.onPan = onPan
        nsView.onMagnification = onMagnification
        nsView.onTextEvent = onTextEvent
        nsView.onDragOutsideDetected = onDragOutsideDetected
        nsView.remoteSize = CGSize(width: remoteWidth, height: remoteHeight)
        nsView.onPointerEvent = onPointerEvent
        nsView.onKeyEvent = onKeyEvent
    }
}
#endif
