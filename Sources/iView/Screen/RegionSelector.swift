import AppKit

/// Stealth, non-activating drag-to-select overlay for partial screenshots.
/// Every selection panel uses `applyStealth` (`sharingType = .none`) so the selection UI
/// never appears in screen shares and never steals focus from Chrome or the coding editor.
@MainActor
final class RegionSelector {
    private static var active: RegionSelector?

    private var panels: [NSPanel] = []
    private var localKeyMonitor: Any?
    private var cancelEscape: (() -> Void)?
    private var continuation: CheckedContinuation<ScreenRegion?, Never>?
    private var finished = false

    static func select() async -> ScreenRegion? {
        active?.finish(nil)
        guard !NSScreen.screens.isEmpty else { return nil }
        let selector = RegionSelector()
        active = selector
        return await withCheckedContinuation { continuation in
            selector.start(continuation: continuation)
        }
    }

    private func start(continuation: CheckedContinuation<ScreenRegion?, Never>) {
        self.continuation = continuation
        let pointer = NSEvent.mouseLocation

        for screen in NSScreen.screens {
            let panel = RegionOverlayPanel(contentRect: screen.frame)
            let showHint = screen.frame.contains(pointer) || (NSScreen.main == screen && !NSScreen.screens.contains { $0.frame.contains(pointer) })
            let view = RegionSelectionView(
                screen: screen,
                showHint: showHint,
                onDragBegin: { [weak self] activeView in
                    self?.clearOtherViews(except: activeView)
                },
                onComplete: { [weak self] region in
                    self?.finish(region)
                },
                onCancel: { [weak self] in
                    self?.finish(nil)
                }
            )
            view.frame = NSRect(origin: .zero, size: screen.frame.size)
            panel.contentView = view
            panel.orderFrontRegardless()
            panels.append(panel)
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let code = UInt32(event.keyCode)
            let cancelled = MainActor.assumeIsolated {
                guard code == KeyCombo.escapeKeyCode else { return false }
                self?.finish(nil)
                return true
            }
            return cancelled ? nil : event
        }
        cancelEscape = HotkeyManager.shared.registerTemporaryEscape { [weak self] in
            self?.finish(nil)
        }
        NSCursor.crosshair.push()
    }

    private func clearOtherViews(except activeView: RegionSelectionView) {
        for panel in panels {
            if let view = panel.contentView as? RegionSelectionView, view !== activeView {
                view.clearDrag()
            }
        }
    }

    private func finish(_ result: ScreenRegion?) {
        guard !finished else { return }
        finished = true
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        localKeyMonitor = nil
        cancelEscape?()
        cancelEscape = nil
        NSCursor.pop()
        for panel in panels {
            panel.orderOut(nil)
            panel.close()
        }
        panels.removeAll()
        if RegionSelector.active === self { RegionSelector.active = nil }
        continuation?.resume(returning: result)
        continuation = nil
    }
}

private final class RegionOverlayPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        hidesOnDeactivate = false
        applyStealth(self)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class RegionSelectionView: NSView {
    private let screenFrame: NSRect
    private let displayID: CGDirectDisplayID
    private let showHint: Bool
    private let onDragBegin: (RegionSelectionView) -> Void
    private let onComplete: (ScreenRegion?) -> Void
    private let onCancel: () -> Void

    private var dragStart: NSPoint?
    private var dragCurrent: NSPoint?

    init(
        screen: NSScreen,
        showHint: Bool,
        onDragBegin: @escaping (RegionSelectionView) -> Void,
        onComplete: @escaping (ScreenRegion?) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.screenFrame = screen.frame
        self.displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        self.showHint = showHint
        self.onDragBegin = onDragBegin
        self.onComplete = onComplete
        self.onCancel = onCancel
        super.init(frame: NSRect(origin: .zero, size: screen.frame.size))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    func clearDrag() {
        guard dragStart != nil || dragCurrent != nil else { return }
        dragStart = nil
        dragCurrent = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        onDragBegin(self)
        let local = convert(event.locationInWindow, from: nil)
        dragStart = local
        dragCurrent = local
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragStart != nil else { return }
        dragCurrent = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = dragStart else {
            onCancel()
            return
        }
        let end = convert(event.locationInWindow, from: nil)
        dragStart = nil
        dragCurrent = nil
        needsDisplay = true

        let localRect = rectBetween(start, end)
        let globalRect = NSRect(
            x: screenFrame.minX + localRect.minX,
            y: screenFrame.minY + localRect.minY,
            width: localRect.width,
            height: localRect.height
        )
        guard let displayRect = ScreenCapture.displayLocalRect(for: globalRect, on: screenFrame) else {
            onCancel()
            return
        }
        onComplete(ScreenRegion(displayID: displayID, rect: displayRect))
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel()
    }

    override func draw(_ dirtyRect: NSRect) {
        let scrim = NSBezierPath(rect: bounds)
        let selection = activeSelectionRect

        if let selection, selection.width >= 2, selection.height >= 2 {
            scrim.appendRect(selection)
            scrim.windingRule = .evenOdd
        }

        NSColor.black.withAlphaComponent(0.24).setFill()
        scrim.fill()

        if let selection, selection.width >= 2, selection.height >= 2 {
            let strokePath = NSBezierPath(rect: selection.insetBy(dx: 0.75, dy: 0.75))
            strokePath.lineWidth = 1.5
            NSColor(red: 0.45, green: 0.72, blue: 1.0, alpha: 0.95).setStroke()
            strokePath.stroke()

            drawSizePill(for: selection)
        } else if showHint {
            drawHintPill()
        }
    }

    private var activeSelectionRect: NSRect? {
        guard let start = dragStart, let current = dragCurrent else { return nil }
        return rectBetween(start, current).intersection(bounds)
    }

    private func rectBetween(_ a: NSPoint, _ b: NSPoint) -> NSRect {
        NSRect(
            x: min(a.x, b.x),
            y: min(a.y, b.y),
            width: abs(a.x - b.x),
            height: abs(a.y - b.y)
        )
    }

    private func drawSizePill(for rect: NSRect) {
        let label = "\(Int(rect.width.rounded())) × \(Int(rect.height.rounded()))"
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        let size = pillSize(for: label, font: font, horizontalPadding: 7, verticalPadding: 3)
        var origin = NSPoint(x: rect.maxX - size.width, y: rect.minY - size.height - 6)
        if origin.y < 8 { origin.y = rect.maxY + 6 }
        if origin.x < 8 { origin.x = 8 }
        if origin.x + size.width > bounds.maxX - 8 { origin.x = bounds.maxX - size.width - 8 }
        drawPill(label, font: font, horizontalPadding: 7, verticalPadding: 3, cornerRadius: 6, borderAlpha: 0, origin: origin)
    }

    private func drawHintPill() {
        let label = "Drag to select area · Esc or Right-click to cancel"
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let size = pillSize(for: label, font: font, horizontalPadding: 12, verticalPadding: 6)
        let origin = NSPoint(x: (bounds.width - size.width) / 2, y: bounds.height - size.height - 44)
        drawPill(label, font: font, horizontalPadding: 12, verticalPadding: 6, cornerRadius: size.height / 2, borderAlpha: 0.18, origin: origin)
    }

    private func pillSize(for label: String, font: NSFont, horizontalPadding: CGFloat, verticalPadding: CGFloat) -> NSSize {
        let textSize = (label as NSString).size(withAttributes: [.font: font])
        return NSSize(width: textSize.width + horizontalPadding * 2, height: textSize.height + verticalPadding * 2)
    }

    private func drawPill(
        _ label: String,
        font: NSFont,
        horizontalPadding: CGFloat,
        verticalPadding: CGFloat,
        cornerRadius: CGFloat,
        borderAlpha: CGFloat,
        origin: NSPoint
    ) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let size = pillSize(for: label, font: font, horizontalPadding: horizontalPadding, verticalPadding: verticalPadding)
        let pillRect = NSRect(origin: origin, size: size)
        NSColor(white: 0.08, alpha: 0.88).setFill()
        let path = NSBezierPath(roundedRect: pillRect, xRadius: cornerRadius, yRadius: cornerRadius)
        path.fill()
        if borderAlpha > 0 {
            NSColor.white.withAlphaComponent(borderAlpha).setStroke()
            path.lineWidth = 1
            path.stroke()
        }
        (label as NSString).draw(at: NSPoint(x: pillRect.minX + horizontalPadding, y: pillRect.minY + verticalPadding), withAttributes: attrs)
    }
}
