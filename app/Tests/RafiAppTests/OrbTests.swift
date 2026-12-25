import AppKit
import RafiClient
import RafiCore
import Testing
@testable import RafiApp

private func settled(_ mode: OrbMode, from m: OrbMotion = OrbMotion()) -> OrbMotion {
    var m = m
    m.mode = mode
    for _ in 0..<180 { m.advance(1 / 60) }
    return m
}

@Test func theOrbStretchesIntoTheFieldAndComesBackAsACircle() {
    let size = CGSize(width: OrbView.openWidth, height: OrbView.height)
    let open = settled(.open)
    #expect(abs(open.uniforms(view: size, scale: 2).half.x - Float(OrbMotion.openWidth / 2)) < 2)
    #expect(!open.closed)
    let back = settled(.idle, from: open)
    let u = back.uniforms(view: size, scale: 2)
    #expect(back.closed && abs(u.half.x - u.half.y) < 2)
}

@Test func theOrbNeverOutgrowsItsWindowEvenWhenTheVoiceIsLoud() {
    var m = OrbMotion()
    m.mode = .listening
    for _ in 0..<300 {
        m.advance(1 / 60, voice: 5)
        #expect(m.uniforms(view: .zero, scale: 1).half.y < Float(OrbView.height / 2 - 8))
    }
}

@Test func theOrbGrowsDownIntoACardAndKeepsItsTopEdge() {
    var m = OrbMotion()
    m.card = 90
    for _ in 0..<240 { m.advance(1 / 60) }
    let u = m.uniforms(view: CGSize(width: OrbView.openWidth, height: OrbView.height + 90), scale: 2)
    #expect(m.expanded && !m.closed && !m.flat)
    #expect(abs(u.half.y * 2 - Float(OrbMotion.radius * 2 + 90)) < 2)
    #expect(abs(u.middle - u.half.y - Float(OrbMotion.margin)) < 2)
    m.card = nil
    for _ in 0..<240 { m.advance(1 / 60) }
    #expect(m.closed && m.flat)
}

@Test func theRingShowsAnOpenMicrophoneEvenWhileItWorks() {
    var m = settled(.working)
    #expect(m.uniforms(view: .zero, scale: 1).ear < 0.01)
    m.hears = true
    m = settled(.working, from: m)
    #expect(m.uniforms(view: .zero, scale: 1).ear > 0.98)
}

@MainActor @Test func theShaderCompiles() throws { _ = try OrbRenderer() }

@MainActor @Test func theOrbShowsWhatRafiDoes() {
    let s = onboardingState()
    #expect(s.orbMode == .idle)
    s.live = true
    #expect(s.orbMode == .listening)
    s.tasks = [TaskRecord(id: "1", title: "Test", state: "active", started: Date(), mode: "background")]
    #expect(s.orbMode == .working)
    s.commandOpen = true
    #expect(s.orbMode == .open)
}

@MainActor @Test func anEmptyRequestOnlyClosesTheField() {
    let s = onboardingState()
    let before = s.tasks.count
    s.commandOpen = true
    s.draft = "  "
    s.submitDraft()
    #expect(!s.commandOpen)
    #expect(s.tasks.count == before)
}

/// Real mouse events in the real panel: one click talks, two open the field,
/// typed text reaches the draft, Return sends it.
@MainActor @Test func oneClickTalksAndADoubleClickTypes() async throws {
    _ = NSApplication.shared
    let v = OrbView(), size = CGSize(width: OrbView.openWidth, height: OrbView.height)
    let w = RafiPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: false)
    w.contentView = v
    defer { w.orderOut(nil) }
    var log: [String] = []
    v.actions.press = { log.append("press") }
    v.actions.open = { log.append("open"); v.show(mode: .open, text: "", hint: "", help: "") }
    v.actions.type = { log.append($0) }
    v.actions.submit = { log.append("submit") }
    func click(_ n: Int) throws {
        for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let e = try #require(NSEvent.mouseEvent(with: t, location: CGPoint(x: size.width / 2, y: size.height / 2), modifierFlags: [],
                                                    timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 0,
                                                    clickCount: n, pressure: 1))
            if t == .leftMouseDown { v.mouseDown(with: e) } else { v.mouseUp(with: e) }
        }
    }
    try click(1)
    try await Task.sleep(for: .milliseconds(400))
    #expect(log == ["press"])
    try click(1)
    try click(2)
    try await Task.sleep(for: .milliseconds(400))
    #expect(log == ["press", "open"], "a double click never starts to listen")
    let editor = try #require(v.field.currentEditor() as? NSTextView)
    editor.insertText("привет", replacementRange: NSRange(location: 0, length: 0))
    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    #expect(log.suffix(2) == ["привет", "submit"])
}

@MainActor @Test func theFieldHasOnlySendAndTheSameCrossAsAnAnswer() throws {
    let view = OrbView()
    view.frame = CGRect(x: 0, y: 0, width: OrbView.openWidth, height: OrbView.height)
    var closed = false
    view.actions.close = { closed = true }
    view.layout()
    let buttons = view.subviews.compactMap { $0 as? NSButton }
    #expect(Set(buttons.compactMap { $0.accessibilityLabel() }) == ["Send", "Close"])
    let cross = try #require(buttons.first { $0.accessibilityLabel() == "Close" })
    #expect(abs(cross.frame.maxX - (view.bounds.midX + OrbMotion.openWidth / 2 - OrbView.edge)) < 1)
    cross.performClick(nil)
    #expect(closed)
}

@MainActor @Test func theShapeHoldsTheFieldOrAnAnswerNotBoth() {
    let s = onboardingState()
    s.draft = ""
    s.showAnswer("It is +5.")
    s.commandOpen = true
    #expect(s.answer == nil, "the user goes on: the last answer is read")
    s.showAnswer("It is +6.")
    #expect(s.answer == "It is +6." && !s.commandOpen, "an empty field makes room")
    s.commandOpen = true
    s.draft = "open the mail"
    s.showProblem("The connection was lost.")
    #expect(s.commandOpen && s.draft == "open the mail" && s.answer != nil, "nothing typed is lost")
}

@MainActor @Test func anEmptyFieldMovesTheWindowAndTypedTextIsSelected() throws {
    let v = OrbView(), size = CGSize(width: OrbView.openWidth, height: OrbView.height)
    v.frame = CGRect(origin: .zero, size: size)
    let holder = NSView(frame: v.frame)
    holder.addSubview(v)
    v.show(mode: .open, text: "", hint: "", help: "")
    for _ in 0..<600 { v.draw(in: v); usleep(1_000) }  // stretched
    v.field.isHidden = false
    v.layout()
    let place = CGPoint(x: v.field.frame.midX, y: v.field.frame.midY)
    #expect(v.hitTest(place) === v)
    v.show(mode: .open, text: "привет", hint: "", help: "")
    let hit = try #require(v.hitTest(place))
    #expect(hit !== v && hit.isDescendant(of: v.field))
}

/// Moves the pointer at `speed` points a second for a second while it works.
private func steered(_ speed: Double) -> OrbMotion {
    var m = settled(.working)
    for i in 0..<60 { m.follow(x: 500 + speed * Double(i) / 60, 1 / 60); m.advance(1 / 60) }
    return m
}

@Test func theWheelTurnsWhereThePointerGoes() {
    // Reduce Motion keeps it still.
    guard !OrbMotion().calm else { return }
    #expect(steered(900).steer.value > 0.4)
    #expect(steered(-900).steer.value < -0.4)
}

@Test func theWheelLetsGoWhenThePointerRests() {
    var m = steered(900)
    for _ in 0..<180 { m.follow(x: 5, 1 / 60); m.advance(1 / 60) }
    m = settled(.open, from: m)
    #expect(abs(m.pull) < 0.05 && abs(m.steer.value) < 0.02)
}

@Test func theWheelTurnsOnceAndTheRingIsDrawnWhenItWakesUp() {
    var m = settled(.idle)
    guard !m.calm else { return }
    m.mode = .listening
    m.advance(1 / 60)
    #expect(m.uniforms(view: .zero, scale: 1).wake < 0.1)
    m = settled(.listening, from: m)
    #expect(m.uniforms(view: .zero, scale: 1).wake == 1)
    // Between two tasks it goes on listening, it does not wake up again.
    m = settled(.working, from: m)
    m.mode = .listening
    m.advance(1 / 60)
    #expect(m.uniforms(view: .zero, scale: 1).wake == 1)
}

@Test func theRingIsDrawnRoundTheFieldAndFollowsTheVoiceThere() {
    var m = settled(.open)
    guard !m.calm else { return }
    let still = m.uniforms(view: .zero, scale: 1).half
    m.hears = true
    m.advance(1 / 60)
    #expect(m.uniforms(view: .zero, scale: 1).wake < 0.1)
    for _ in 0..<180 { m.advance(1 / 60, voice: 0.8) }
    let u = m.uniforms(view: .zero, scale: 1)
    #expect(u.wake == 1 && u.ear > 0.98 && u.level > 0.7)
    #expect(abs(u.half.x - still.x) < 1 && abs(u.half.y - still.y) < 1, "the field under the text stays still")
}
