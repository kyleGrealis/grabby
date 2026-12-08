import AppKit

enum CaptureOverlayMode {
    case region
    case window
    case record
}

enum CaptureOverlayResult {
    case image(CGImage)
    case recordRegion(display: FrozenDisplay, viewRect: CGRect)
    case cancelled
}

/// Fullscreen frozen-screen capture overlay with:
/// - Centered 2.5x circular magnifier loupe (~104px) riding on full-screen dotted crosshairs
/// - Muted Catppuccin purple accent (#B496E6) with subtle dark backing for contrast on light & dark UIs
/// - Active crosshairs + loupe stay live on the drag corner until mouse-up
/// - Space toggles single-window snap mode; R toggles area recording mode; Esc or right-click cancels
final class CaptureOverlayController {
    private let displays: [FrozenDisplay]
    private let windows: [CaptureWindowTarget]
    private let onComplete: (CaptureOverlayResult) -> Void

    private var panels: [CaptureOverlayPanel] = []
    private var views: [CaptureOverlayView] = []
    private var mode: CaptureOverlayMode
    private var isFinished = false
    private var cursorHidden = false
    private var keyMonitor: Any?

    init(
        displays: [FrozenDisplay],
        windows: [CaptureWindowTarget],
        initialMode: CaptureOverlayMode,
        onComplete: @escaping (CaptureOverlayResult) -> Void
    ) {
        self.displays = displays
        self.windows = windows
        self.mode = initialMode
        self.onComplete = onComplete
    }

    func present() {
        let mouseLocation = NSEvent.mouseLocation

        for display in displays {
            let panel = CaptureOverlayPanel(
                contentRect: display.screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.isOpaque = true
            panel.hasShadow = false
            panel.backgroundColor = .black
            panel.ignoresMouseEvents = false
            panel.acceptsMouseMovedEvents = true
            panel.hidesOnDeactivate = false

            let view = CaptureOverlayView(
                frame: NSRect(origin: .zero, size: display.screen.frame.size),
                display: display,
                windows: windows,
                mode: mode
            )
            view.onCursorEntered = { [weak self, weak view] in
                guard let self, let activeView = view else { return }
                for other in self.views where other !== activeView {
                    other.setCursorActive(false)
                }
            }
            view.onToggleWindowMode = { [weak self] in
                self?.toggleWindowMode()
            }
            view.onToggleRecordMode = { [weak self] in
                self?.toggleRecordMode()
            }
            view.onCancel = { [weak self] in
                self?.finish(with: .cancelled)
            }
            view.onCaptureImage = { [weak self] cgImage in
                self?.finish(with: .image(cgImage))
            }
            view.onSelectRecordRegion = { [weak self] targetDisplay, rect in
                self?.finish(with: .recordRegion(display: targetDisplay, viewRect: rect))
            }

            if display.screen.frame.contains(mouseLocation) {
                let localPt = NSPoint(
                    x: mouseLocation.x - display.screen.frame.origin.x,
                    y: mouseLocation.y - display.screen.frame.origin.y
                )
                view.setInitialCursor(localPt)
            }

            panel.contentView = view
            panel.setFrame(display.screen.frame, display: true)
            panel.orderFrontRegardless()

            panels.append(panel)
            views.append(view)
        }

        // Make the panel under the mouse key so keyboard events work immediately
        if let activePanel = panels.first(where: { $0.frame.contains(mouseLocation) }) ?? panels.first {
            activePanel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }

        updateCursorVisibility()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 { // Escape
                self.finish(with: .cancelled)
                return nil
            }
            if event.keyCode == 49 { // Space
                self.toggleWindowMode()
                return nil
            }
            if event.keyCode == 15 { // R
                self.toggleRecordMode()
                return nil
            }
            return event
        }
    }

    private func toggleWindowMode() {
        mode = (mode == .window) ? .region : .window
        for view in views {
            view.setMode(mode)
        }
        updateCursorVisibility()
    }

    private func toggleRecordMode() {
        mode = (mode == .record) ? .region : .record
        for view in views {
            view.setMode(mode)
        }
        updateCursorVisibility()
    }

    private func updateCursorVisibility() {
        let shouldHide = (mode != .window)
        if shouldHide && !cursorHidden {
            NSCursor.hide()
            cursorHidden = true
        } else if !shouldHide && cursorHidden {
            NSCursor.unhide()
            cursorHidden = false
        }
    }

    private func finish(with result: CaptureOverlayResult) {
        guard !isFinished else { return }
        isFinished = true

        if cursorHidden {
            NSCursor.unhide()
            cursorHidden = false
        }
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        for panel in panels {
            panel.orderOut(nil)
            panel.close()
        }
        panels.removeAll()
        views.removeAll()

        onComplete(result)
    }
}

private final class CaptureOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class CaptureOverlayView: NSView {
    private let display: FrozenDisplay
    private let windows: [CaptureWindowTarget]
    private var mode: CaptureOverlayMode

    private var cursorPoint: NSPoint?
    private var dragStart: NSPoint?
    private var dragCurrent: NSPoint?
    private var isDragging = false
    private var hoveredWindow: CaptureWindowTarget?
    private var trackingArea: NSTrackingArea?

    var onCursorEntered: (() -> Void)?
    var onToggleWindowMode: (() -> Void)?
    var onToggleRecordMode: (() -> Void)?
    var onCancel: (() -> Void)?
    var onCaptureImage: ((CGImage) -> Void)?
    var onSelectRecordRegion: ((FrozenDisplay, CGRect) -> Void)?

    // Visual constants (muted Catppuccin purple + 2.5x centered loupe)
    private let loupeDiameter: CGFloat = 104
    private let loupeZoom: CGFloat = 2.5
    private let accentPurple = NSColor(srgbRed: 0.706, green: 0.588, blue: 0.902, alpha: 0.95) // #B496E6
    private let accentRecordRed = NSColor(srgbRed: 0.953, green: 0.545, blue: 0.659, alpha: 0.96) // Catppuccin Red #F38BA8
    private let accentPurpleSoft = NSColor(srgbRed: 0.706, green: 0.588, blue: 0.902, alpha: 0.14)
    private let darkBacking = NSColor(srgbRed: 0.07, green: 0.07, blue: 0.11, alpha: 0.55)
    private let dimOverlayColor = NSColor(srgbRed: 0.067, green: 0.067, blue: 0.106, alpha: 0.44) // Catppuccin Crust
    private let pillBg = NSColor(srgbRed: 0.118, green: 0.118, blue: 0.180, alpha: 0.90) // Catppuccin Base
    private let pillText = NSColor(srgbRed: 0.804, green: 0.839, blue: 0.957, alpha: 1.0) // Catppuccin Text

    private var activeAccent: NSColor {
        mode == .record ? accentRecordRed : accentPurple
    }

    init(
        frame: NSRect,
        display: FrozenDisplay,
        windows: [CaptureWindowTarget],
        mode: CaptureOverlayMode
    ) {
        self.display = display
        self.windows = windows
        self.mode = mode
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    func setInitialCursor(_ point: NSPoint) {
        cursorPoint = point
        updateHoveredWindow(atLocalPoint: point)
        needsDisplay = true
    }

    func setCursorActive(_ active: Bool) {
        if !active {
            cursorPoint = nil
            hoveredWindow = nil
            needsDisplay = true
        }
    }

    func setMode(_ newMode: CaptureOverlayMode) {
        mode = newMode
        isDragging = false
        dragStart = nil
        dragCurrent = nil
        if let pt = cursorPoint {
            updateHoveredWindow(atLocalPoint: pt)
        }
        needsDisplay = true
    }

    override func mouseEntered(with event: NSEvent) {
        onCursorEntered?()
        let pt = convert(event.locationInWindow, from: nil)
        cursorPoint = pt
        updateHoveredWindow(atLocalPoint: pt)
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        onCursorEntered?()
        let pt = convert(event.locationInWindow, from: nil)
        cursorPoint = pt
        updateHoveredWindow(atLocalPoint: pt)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        cursorPoint = pt

        if mode == .window {
            updateHoveredWindow(atLocalPoint: pt)
            if let win = hoveredWindow {
                let localRect = localRect(fromAppKitGlobal: win.appKitFrame).intersection(bounds)
                if localRect.width >= 4 && localRect.height >= 4,
                   let cropped = cropFrozenImage(toViewRect: localRect) {
                    onCaptureImage?(cropped)
                    return
                }
            }
            onCancel?()
            return
        }

        dragStart = pt
        dragCurrent = pt
        isDragging = true
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        let pt = clampedPoint(convert(event.locationInWindow, from: nil))
        cursorPoint = pt
        dragCurrent = pt
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging, let start = dragStart else { return }
        let end = clampedPoint(convert(event.locationInWindow, from: nil))
        isDragging = false
        dragStart = nil
        dragCurrent = nil

        let rect = selectionRect(from: start, to: end)
        guard rect.width >= 12 && rect.height >= 12 else {
            // Tiny click without drag -> cancel cleanly
            onCancel?()
            return
        }

        if mode == .record {
            onSelectRecordRegion?(display, rect)
            return
        }

        if let cropped = cropFrozenImage(toViewRect: rect) {
            onCaptureImage?(cropped)
        } else {
            onCancel?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            onCancel?()
        } else if event.keyCode == 49 { // Space
            onToggleWindowMode?()
        } else if event.keyCode == 15 { // R
            onToggleRecordMode?()
        }
    }

    private func clampedPoint(_ pt: NSPoint) -> NSPoint {
        NSPoint(
            x: min(max(pt.x, 0), bounds.width),
            y: min(max(pt.y, 0), bounds.height)
        )
    }

    private func selectionRect(from p1: NSPoint, to p2: NSPoint) -> CGRect {
        CGRect(
            x: min(p1.x, p2.x),
            y: min(p1.y, p2.y),
            width: abs(p2.x - p1.x),
            height: abs(p2.y - p1.y)
        )
    }

    private func localRect(fromAppKitGlobal globalRect: CGRect) -> CGRect {
        CGRect(
            x: globalRect.origin.x - display.screen.frame.origin.x,
            y: globalRect.origin.y - display.screen.frame.origin.y,
            width: globalRect.width,
            height: globalRect.height
        )
    }

    private func updateHoveredWindow(atLocalPoint pt: NSPoint) {
        guard mode == .window else {
            hoveredWindow = nil
            return
        }
        let globalPt = NSPoint(
            x: pt.x + display.screen.frame.origin.x,
            y: pt.y + display.screen.frame.origin.y
        )
        hoveredWindow = windows.first { $0.appKitFrame.contains(globalPt) }
    }

    private func cropFrozenImage(toViewRect viewRect: CGRect) -> CGImage? {
        let cgImage = display.cgImage
        let scaleX = CGFloat(cgImage.width) / bounds.width
        let scaleY = CGFloat(cgImage.height) / bounds.height

        let cropX = (viewRect.minX * scaleX).rounded(.down)
        let cropY = ((bounds.height - viewRect.maxY) * scaleY).rounded(.down)
        let cropW = (viewRect.width * scaleX).rounded()
        let cropH = (viewRect.height * scaleY).rounded()

        let imgBounds = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
        let pixelRect = CGRect(x: cropX, y: cropY, width: cropW, height: cropH).intersection(imgBounds)
        guard pixelRect.width >= 2 && pixelRect.height >= 2 else { return nil }
        return cgImage.cropping(to: pixelRect)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // 1. Draw the frozen Retina desktop image 1:1
        ctx.draw(display.cgImage, in: bounds)

        if mode == .window {
            drawWindowModeOverlay(in: ctx)
            return
        }

        // 2. If dragging, dim outside selection rect and draw crisp border
        var activeSelection: CGRect?
        if isDragging, let start = dragStart, let current = dragCurrent {
            let sel = selectionRect(from: start, to: current)
            activeSelection = sel
            drawDimOutside(sel, in: ctx)

            ctx.saveGState()
            ctx.setStrokeColor(darkBacking.cgColor)
            ctx.setLineWidth(3.0)
            ctx.stroke(sel)
            ctx.setStrokeColor(activeAccent.cgColor)
            ctx.setLineWidth(1.5)
            ctx.stroke(sel)
            ctx.restoreGState()
        }

        // 3. Draw full-screen dotted crosshairs + centered 2.5x circular magnifier loupe
        if let cursor = cursorPoint {
            drawFullScreenDottedCrosshairs(at: cursor, in: ctx)
            drawCenteredMagnifierLoupe(at: cursor, activeSelection: activeSelection, in: ctx)
        }

        // 4. Subtle top hint pill before drag begins
        if !isDragging, cursorPoint != nil {
            let hint = mode == .record
                ? "● Drag area to record  •  R: Screenshot  •  Esc: Cancel"
                : "Drag to capture  •  Space: Window  •  R: Record  •  Esc: Cancel"
            drawTopHintPill(text: hint, in: ctx)
        }
    }

    private func drawWindowModeOverlay(in ctx: CGContext) {
        if let win = hoveredWindow {
            let local = localRect(fromAppKitGlobal: win.appKitFrame).intersection(bounds)
            drawDimOutside(local, in: ctx)

            ctx.saveGState()
            ctx.setFillColor(accentPurpleSoft.cgColor)
            ctx.fill(local)
            ctx.setStrokeColor(darkBacking.cgColor)
            ctx.setLineWidth(4.5)
            ctx.stroke(local)
            ctx.setStrokeColor(accentPurple.cgColor)
            ctx.setLineWidth(2.5)
            ctx.stroke(local)
            ctx.restoreGState()

            let labelParts = [win.appName, "\(Int(local.width)) × \(Int(local.height))"]
                .filter { !$0.isEmpty }
                .joined(separator: "  •  ")
            drawPill(
                text: labelParts,
                centeredAt: NSPoint(x: local.midX, y: max(28, min(bounds.height - 28, local.midY))),
                in: ctx
            )
        } else {
            ctx.saveGState()
            ctx.setFillColor(dimOverlayColor.cgColor)
            ctx.fill(bounds)
            ctx.restoreGState()
        }

        if cursorPoint != nil {
            drawTopHintPill(text: "Click a window to capture  •  Space: Region  •  Esc: Cancel", in: ctx)
        }
    }

    private func drawDimOutside(_ clearRect: CGRect, in ctx: CGContext) {
        ctx.saveGState()
        let path = CGMutablePath()
        path.addRect(bounds)
        path.addRect(clearRect)
        ctx.addPath(path)
        ctx.setFillColor(dimOverlayColor.cgColor)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()
    }

    private func drawFullScreenDottedCrosshairs(at cursor: NSPoint, in ctx: CGContext) {
        let radius = loupeDiameter / 2.0
        let alignedX = cursor.x.rounded() + 0.5
        let alignedY = cursor.y.rounded() + 0.5
        let viewW = bounds.width
        let viewH = bounds.height

        let drawLinePass: (CGColor, CGFloat, [CGFloat]) -> Void = { color, width, dash in
            ctx.saveGState()
            ctx.setStrokeColor(color)
            ctx.setLineWidth(width)
            ctx.setLineDash(phase: 0, lengths: dash)

            // Horizontal segments (left and right of loupe)
            if alignedX - radius > 0 {
                ctx.move(to: CGPoint(x: 0, y: alignedY))
                ctx.addLine(to: CGPoint(x: alignedX - radius, y: alignedY))
            }
            if alignedX + radius < viewW {
                ctx.move(to: CGPoint(x: alignedX + radius, y: alignedY))
                ctx.addLine(to: CGPoint(x: viewW, y: alignedY))
            }

            // Vertical segments (bottom and top of loupe)
            if alignedY - radius > 0 {
                ctx.move(to: CGPoint(x: alignedX, y: 0))
                ctx.addLine(to: CGPoint(x: alignedX, y: alignedY - radius))
            }
            if alignedY + radius < viewH {
                ctx.move(to: CGPoint(x: alignedX, y: alignedY + radius))
                ctx.addLine(to: CGPoint(x: alignedX, y: viewH))
            }
            ctx.strokePath()
            ctx.restoreGState()
        }

        // Dual-stroke: subtle dark backing + crisp accent dotted lines
        drawLinePass(darkBacking.cgColor, 2.5, [4, 4])
        drawLinePass(activeAccent.cgColor, 1.25, [4, 4])
    }

    private func drawCenteredMagnifierLoupe(at cursor: NSPoint, activeSelection: CGRect?, in ctx: CGContext) {
        let radius = loupeDiameter / 2.0
        let loupeRect = CGRect(
            x: cursor.x - radius,
            y: cursor.y - radius,
            width: loupeDiameter,
            height: loupeDiameter
        )

        // Outer drop shadow behind the loupe circle
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 10, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.45))
        ctx.setFillColor(NSColor(srgbRed: 0.118, green: 0.118, blue: 0.180, alpha: 1.0).cgColor)
        ctx.fillEllipse(in: loupeRect)
        ctx.restoreGState()

        // Clipped 2.5x zoomed frozen desktop preview
        ctx.saveGState()
        ctx.addEllipse(in: loupeRect)
        ctx.clip()

        // Dark Catppuccin base fill for regions beyond monitor edge
        ctx.setFillColor(NSColor(srgbRed: 0.118, green: 0.118, blue: 0.180, alpha: 1.0).cgColor)
        ctx.fill(loupeRect)

        // Crisp nearest-neighbor zoom centered exactly on `cursor`
        ctx.interpolationQuality = .none
        let drawW = bounds.width * loupeZoom
        let drawH = bounds.height * loupeZoom
        let drawX = cursor.x - cursor.x * loupeZoom
        let drawY = cursor.y - cursor.y * loupeZoom
        ctx.draw(display.cgImage, in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))

        // Fine inner crosshair inside the lens leading to the exact center pixel
        let cx = cursor.x.rounded() + 0.5
        let cy = cursor.y.rounded() + 0.5
        let gap: CGFloat = 5.0

        ctx.setStrokeColor(darkBacking.cgColor)
        ctx.setLineWidth(2.0)
        strokeInnerReticle(ctx: ctx, cx: cx, cy: cy, radius: radius, gap: gap)

        ctx.setStrokeColor(activeAccent.withAlphaComponent(0.9).cgColor)
        ctx.setLineWidth(1.0)
        strokeInnerReticle(ctx: ctx, cx: cx, cy: cy, radius: radius, gap: gap)

        // Center pixel aim box
        let pixelBox = CGRect(x: cx - 3.5, y: cy - 3.5, width: 7, height: 7)
        ctx.setStrokeColor(darkBacking.cgColor)
        ctx.setLineWidth(2.0)
        ctx.stroke(pixelBox)
        ctx.setStrokeColor(activeAccent.cgColor)
        ctx.setLineWidth(1.2)
        ctx.stroke(pixelBox)

        ctx.restoreGState()

        // Crisp outer lens ring (dark backing + active accent)
        ctx.saveGState()
        ctx.setStrokeColor(darkBacking.cgColor)
        ctx.setLineWidth(3.5)
        ctx.strokeEllipse(in: loupeRect)
        ctx.setStrokeColor(activeAccent.cgColor)
        ctx.setLineWidth(2.0)
        ctx.strokeEllipse(in: loupeRect)
        ctx.restoreGState()

        // Compact coordinate / W x H pill tucked below (or above near bottom edge) the loupe
        let badgeText: String
        if let sel = activeSelection {
            badgeText = "\(Int(sel.width.rounded())) × \(Int(sel.height.rounded()))"
        } else {
            let displayY = Int((bounds.height - cursor.y).rounded())
            badgeText = "\(Int(cursor.x.rounded())), \(displayY)"
        }

        let belowY = cursor.y - radius - 18
        let pillY = belowY < 20 ? (cursor.y + radius + 18) : belowY
        let clampedX = min(max(cursor.x, 56), bounds.width - 56)
        drawPill(text: badgeText, centeredAt: NSPoint(x: clampedX, y: pillY), in: ctx)
    }

    private func strokeInnerReticle(ctx: CGContext, cx: CGFloat, cy: CGFloat, radius: CGFloat, gap: CGFloat) {
        ctx.move(to: CGPoint(x: cx - radius, y: cy))
        ctx.addLine(to: CGPoint(x: cx - gap, y: cy))
        ctx.move(to: CGPoint(x: cx + gap, y: cy))
        ctx.addLine(to: CGPoint(x: cx + radius, y: cy))

        ctx.move(to: CGPoint(x: cx, y: cy - radius))
        ctx.addLine(to: CGPoint(x: cx, y: cy - gap))
        ctx.move(to: CGPoint(x: cx, y: cy + gap))
        ctx.addLine(to: CGPoint(x: cx, y: cy + radius))
        ctx.strokePath()
    }

    private func drawTopHintPill(text: String, in ctx: CGContext) {
        drawPill(
            text: text,
            centeredAt: NSPoint(x: bounds.midX, y: bounds.height - 46),
            in: ctx
        )
    }

    private func drawPill(text: String, centeredAt center: NSPoint, in ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium),
            .foregroundColor: pillText
        ]
        let nsText = NSString(string: text)
        let textSize = nsText.size(withAttributes: attrs)
        let padX: CGFloat = 10
        let padY: CGFloat = 5
        let pillRect = CGRect(
            x: (center.x - (textSize.width + padX * 2) / 2.0).rounded(),
            y: (center.y - (textSize.height + padY * 2) / 2.0).rounded(),
            width: (textSize.width + padX * 2).rounded(),
            height: (textSize.height + padY * 2).rounded()
        )

        ctx.saveGState()
        let path = CGPath(roundedRect: pillRect, cornerWidth: 7, cornerHeight: 7, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(pillBg.cgColor)
        ctx.fillPath()

        ctx.addPath(path)
        ctx.setStrokeColor(activeAccent.withAlphaComponent(0.6).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()
        ctx.restoreGState()

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        nsText.draw(
            at: NSPoint(x: pillRect.minX + padX, y: pillRect.minY + padY),
            withAttributes: attrs
        )
        NSGraphicsContext.restoreGraphicsState()
    }
}
