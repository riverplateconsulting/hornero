import AppKit

/// A floating panel that never becomes key or main, so the app he is typing in keeps focus.
final class PillPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class PillView: NSView {
    var model = PillModel() { didSet { needsDisplay = true } }
    var onCancel: (() -> Void)?
    var onFinish: (() -> Void)?
    private var hit = PillDrawing.Hit()

    override var isFlipped: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        hit = PillDrawing.draw(model, in: bounds)
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if hit.cancel.insetBy(dx: -4, dy: -4).contains(p) { onCancel?() }
        else if hit.finish.insetBy(dx: -4, dy: -4).contains(p) { onFinish?() }
    }
}

/// Shows, resizes (growing upward) and hides the pill at the bottom centre of the screen with the pointer.
final class PillController {
    let panel: PillPanel
    let view = PillView()
    private var screen: NSScreen?
    private var gen = 0

    init() {
        panel = PillPanel(contentRect: NSRect(x: 0, y: 0, width: 500, height: 200),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.worksWhenModal = true
        panel.isReleasedWhenClosed = false
        panel.contentView = view
    }

    var isVisible: Bool { panel.isVisible && panel.alphaValue > 0 }

    func show(_ m: PillModel) {
        gen += 1
        screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        update(m)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }

    func update(_ m: PillModel) {
        view.model = m
        guard let vf = (screen ?? NSScreen.main)?.visibleFrame else { return }
        let size = PillLayout.windowSize(m)
        let frame = NSRect(x: round(vf.midX - size.width / 2), y: vf.minY + 4, width: size.width, height: size.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    func hide(after delay: TimeInterval = 0, fade: TimeInterval = 0.25) {
        let g = gen
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, g == self.gen else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = fade
                self.panel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                guard let self, g == self.gen, self.panel.alphaValue == 0 else { return }
                self.panel.orderOut(nil)
            })
        }
    }
}
