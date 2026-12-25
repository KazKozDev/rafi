import AppKit
import MetalKit

final class OrbRenderer {
    let device: MTLDevice, queue: MTLCommandQueue, pipeline: MTLRenderPipelineState
    /// nil only on a Mac with no Metal; the reason is in the log.
    @MainActor static let shared: OrbRenderer? = {
        do { return try OrbRenderer() } catch { NSLog("Rafi: the orb cannot be drawn: \(error)"); return nil }
    }()

    init() throws {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { throw CocoaError(.featureUnsupported) }
        let lib = try d.makeLibrary(source: orbShader, options: nil)
        let p = MTLRenderPipelineDescriptor()
        p.vertexFunction = lib.makeFunction(name: "vmain")
        p.fragmentFunction = lib.makeFunction(name: "fmain")
        p.colorAttachments[0].pixelFormat = .bgra8Unorm
        (device, queue, pipeline) = (d, q, try d.makeRenderPipelineState(descriptor: p))
    }

    func draw(_ u: OrbUniforms, pass: MTLRenderPassDescriptor, into buffer: MTLCommandBuffer) {
        var u = u
        guard let e = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        e.setRenderPipelineState(pipeline)
        e.setFragmentBytes(&u, length: MemoryLayout<OrbUniforms>.stride, index: 0)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e.endEncoding()
    }
}

/// What the orb asks the app to do.
struct OrbActions {
    var press: () -> Void = {}
    var open: () -> Void = {}
    var close: () -> Void = {}
    var closed: () -> Void = {}
    var flat: () -> Void = {}
    var submit: () -> Void = {}
    var type: (String) -> Void = { _ in }
    var moved: () -> Void = {}
    var menu: () -> NSMenu? = { nil }
    var level: () -> Double = { 0 }
    /// Where the pointer is across the screen: the wheel steers after it.
    var pointer: () -> Double = { NSEvent.mouseLocation.x }
}

/// The orb, a steering wheel, that is Rafi on the screen: one click talks or stops, a double
/// click stretches it into a text field, a drag moves it.
final class OrbView: MTKView, MTKViewDelegate, NSTextFieldDelegate {
    static let height: CGFloat = 112, openWidth: CGFloat = 700
    /// From the end of the shape to its cross, in the field and in the card.
    static let edge: CGFloat = 24
    /// Long enough to tell a double click, short enough not to feel late.
    private static let doubleClick = 0.24

    var actions = OrbActions()
    private(set) var motion = OrbMotion()
    let field = NSTextField()
    private let send = NSButton(), cross = NSButton()
    private var last = CACurrentMediaTime()
    private var single: DispatchWorkItem?
    private var pressedAt: CGPoint?
    private var toldClosed = true, toldFlat = true
    private var hasCard = false
    private var observers: [NSObjectProtocol] = []

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.height, height: Self.height), device: OrbRenderer.shared?.device)
        colorPixelFormat = .bgra8Unorm
        colorspace = CGColorSpace(name: CGColorSpace.sRGB)  // else a wide display makes the paint gaudy
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        layer?.isOpaque = false
        layerContentsPlacement = .top  // the wheel stays put while the window grows
        delegate = self
        buildField()
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Rafi")
        setAccessibilityCustomActions([NSAccessibilityCustomAction(name: "Type a request") { [weak self] in self?.actions.open(); return true }])
    }
    required init(coder: NSCoder) { fatalError("not used") }

    /// `card`: something is written in the shape, as tall as this view allows.
    func show(mode: OrbMode, hears: Bool = false, card: Bool = false, text: String, hint: String, help: String) {
        let opened = mode == .open && motion.mode != .open
        if motion.mode == .open, mode != .open { window?.makeFirstResponder(nil) }
        hasCard = card
        motion.mode = mode
        motion.hears = hears
        fitCard()
        if motion.expanded { toldClosed = false }
        preferredFramesPerSecond = mode == .idle && motion.closed ? 30 : 60
        if field.stringValue != text { field.stringValue = text }
        field.placeholderAttributedString = NSAttributedString(string: hint, attributes: [
            .foregroundColor: NSColor.white.withAlphaComponent(0.66), .font: Self.font])
        toolTip = motion.expanded ? nil : help
        setAccessibilityHelp(help)
        if opened { DispatchQueue.main.async { [weak self] in self?.focusField() } }
    }

    private func fitCard() {
        motion.card = hasCard ? max(0, bounds.height - Self.height) : nil
        if hasCard { toldFlat = false }
    }

    // MARK: Field

    private static let font = NSFont.systemFont(ofSize: 17)

    private func buildField() {
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Self.font
        field.textColor = .white
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = self
        field.setAccessibilityLabel("Command")
        // The cross looks and sits like the one of an answer (`PopoverView`).
        for (b, icon, size, tint, label, action) in [
            (send, "arrow.up", 14.0, NSColor.white.withAlphaComponent(0.72), "Send", #selector(sendPressed)),
            (cross, "xmark", 13.0, NSColor(P.ink2), "Close", #selector(crossPressed)),
        ] {
            b.isBordered = false
            b.imagePosition = .imageOnly
            b.image = NSImage(systemSymbolName: icon, accessibilityDescription: label)?
                .withSymbolConfiguration(.init(pointSize: size, weight: b === send ? .medium : .regular))
            b.contentTintColor = tint
            b.toolTip = label
            b.setAccessibilityLabel(label)
            b.target = self
            b.action = action
        }
        for v in [field, send, cross] as [NSView] { v.isHidden = true; addSubview(v) }
    }

    override func layout() {
        super.layout()
        fitCard()
        let row = isFlipped ? Self.height / 2 : bounds.maxY - Self.height / 2
        let left = bounds.midX - OrbMotion.openWidth / 2, right = bounds.midX + OrbMotion.openWidth / 2
        field.frame = CGRect(x: left + 26, y: row - 12, width: OrbMotion.openWidth - 124, height: 24)
        let side = ButtonLook.height
        for (b, x) in [(cross, right - Self.edge - side), (send, right - Self.edge - side * 2 - 10)] {
            b.frame = CGRect(x: x, y: row - side / 2, width: side, height: side)
        }
    }

    private func focusField() {
        guard motion.mode == .open, let window else { return }
        window.makeKey()
        field.isHidden = false
        if field.currentEditor() == nil { window.makeFirstResponder(field) }
        guard let editor = field.currentEditor() as? NSTextView else { return }
        editor.insertionPointColor = .white
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
    }

    @objc private func sendPressed() { actions.submit() }
    @objc private func crossPressed() { actions.close() }
    func controlTextDidChange(_ n: Notification) { actions.type(field.stringValue) }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        switch s {
        case #selector(NSResponder.insertNewline(_:)): actions.submit(); return true
        case #selector(NSResponder.cancelOperation(_:)): actions.close(); return true
        default: return false
        }
    }

    // MARK: Frames

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let window else { return }
        let center = NotificationCenter.default
        observers = [
            // Clicked elsewhere with nothing typed.
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.motion.mode == .open, self.field.stringValue.isEmpty else { return }
                    self.actions.close()
                }
            },
            // Nothing is drawn for a hidden window.
            center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isPaused = self?.window?.occlusionState.contains(.visible) != true }
            },
        ]
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        motion.follow(x: actions.pointer(), now - last)
        motion.advance(min(0.05, now - last), voice: motion.mode == .open && !motion.hears ? 0 : actions.level())
        last = now
        let shown = motion.mode == .open ? max(0, min(1, (motion.open.value - 0.72) / 0.26)) : 0
        for v in [field, cross, send] as [NSView] {
            let a = v === send && field.stringValue.isEmpty ? 0 : shown
            v.alphaValue = a
            // The field takes the keys from the start, before it can be seen.
            v.isHidden = a == 0 && !(v === field && motion.mode == .open)
        }
        if motion.flat, !toldFlat {
            toldFlat = true
            actions.flat()
        }
        if motion.closed, !toldClosed {
            toldClosed = true
            preferredFramesPerSecond = motion.mode == .idle ? 30 : 60
            actions.closed()
        }
        guard bounds.width > 0, let renderer = OrbRenderer.shared, let pass = currentRenderPassDescriptor, let target = currentDrawable,
              let b = renderer.queue.makeCommandBuffer() else { return }
        renderer.draw(motion.uniforms(view: bounds.size, scale: drawableSize.width / bounds.width), pass: pass, into: b)
        b.present(target)
        b.commit()
    }

    // MARK: Mouse

    override func hitTest(_ p: NSPoint) -> NSView? {
        let u = motion.uniforms(view: bounds.size, scale: 1)
        let middle = isFlipped ? Double(u.middle) : bounds.maxY - Double(u.middle)
        let shape = CGRect(x: bounds.midX - Double(u.half.x), y: middle - Double(u.half.y),
                           width: Double(u.half.x) * 2, height: Double(u.half.y) * 2)
        guard shape.contains(convert(p, from: superview)), let hit = super.hitTest(p) else { return nil }
        // Nothing to select in an empty field: a press there can move the window.
        return hit.isDescendant(of: field) && field.stringValue.isEmpty ? self : hit
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var needsPanelToBecomeKey: Bool { motion.mode == .open }

    override func mouseDown(with event: NSEvent) {
        pressedAt = event.locationInWindow
        guard motion.mode != .open else { return focusField() }
        guard event.clickCount < 2 else { single?.cancel(); return actions.open() }
        motion.pressed = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard let from = pressedAt, WindowDrag.began(from: from, to: event.locationInWindow) else { return }
        pressedAt = nil
        motion.pressed = false
        window?.followPointer(pressedAt: from)
        actions.moved()
    }
    override func mouseUp(with event: NSEvent) {
        motion.pressed = false
        guard pressedAt != nil, event.clickCount == 1, motion.mode != .open else { return }
        let work = DispatchWorkItem { [weak self] in
            if let self, self.motion.mode != .open { self.actions.press() }
        }
        single = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.doubleClick, execute: work)
    }
    override func rightMouseDown(with event: NSEvent) {
        if let m = actions.menu() { NSMenu.popUpContextMenu(m, with: event, for: self) }
    }
    override func accessibilityPerformPress() -> Bool { actions.press(); return true }
}
