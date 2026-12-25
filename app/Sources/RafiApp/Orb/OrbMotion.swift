import AppKit

/// What the shader is told about one frame (same layout as `U` in `orbShader`).
struct OrbUniforms {
    var view = SIMD2<Float>(0, 0), half = SIMD2<Float>(0, 0)
    var phase: Float = 0, energy: Float = 0, level: Float = 0, open: Float = 0
    var press: Float = 0, scale: Float = 2, steer: Float = 0, corner: Float = 0
    /// The shape's middle, down from the top of the view.
    var middle: Float = 0
    /// The ring that says the microphone is open, 0 to 1.
    var ear: Float = 0
    /// The radius of the closed wheel, and how far its horn is pushed, 0 to 1.
    var side: Float = 1, horn: Float = 0
    /// How far it is with waking up, 0 to 1: the wave of paint and the ring.
    var wake: Float = 1
}

/// A value that follows its target like a spring, and may be redirected midway.
struct Spring {
    var value: Double, target: Double, velocity = 0.0
    let stiffness: Double, damping: Double
    init(_ v: Double, stiffness: Double, damping: Double) { value = v; target = v; self.stiffness = stiffness; self.damping = damping }
    mutating func step(_ dt: Double) {
        velocity += (stiffness * (target - value) - damping * velocity) * dt
        value += velocity * dt
    }
}

/// `open` is the text field.
enum OrbMode { case idle, listening, working, open }

/// Everything that moves, apart from any view: the mode sets the targets.
struct OrbMotion {
    static let radius = 28.0, openWidth = 620.0
    /// Room around the shape for its edge and shadow.
    static let margin = 28.0
    /// The spring takes its target by itself; the same mode again changes nothing.
    var mode = OrbMode.idle { didSet {
        guard mode != oldValue else { return }
        retarget()
        guard mode == .listening else { return }
        kick.velocity = 3.2
        if oldValue != .working, !calm { waking = 0 }  // between two tasks it only bounces
    } }
    /// What the user says now reaches Rafi, whatever else it is doing.
    var hears = false { didSet {
        ear.target = hears ? 1 : 0
        if hears, !oldValue, expanded, !calm { waking = 0 }  // the ring is drawn round the field too
    } }
    var pressed = false { didSet { press.target = pressed ? 1 : 0 } }
    /// How much taller than the field the card is; nil when there is no card.
    var card: Double? { didSet { if card != oldValue { retarget() } } }
    var expanded: Bool { mode == .open || card != nil }
    var open = Spring(0, stiffness: 210, damping: 23)
    var tall = Spring(0, stiffness: 190, damping: 27)
    var energy = Spring(0, stiffness: 60, damping: 14)
    var press = Spring(0, stiffness: 700, damping: 34)
    var ear = Spring(0, stiffness: 210, damping: 29)
    var kick = Spring(0, stiffness: 260, damping: 13)
    /// How long it has been waking up: one turn of the wheel, and the ring after it.
    private(set) var waking = OrbMotion.wakeTime
    static let wakeTime = 0.95
    /// How far the wheel is turned, in radians. It swings a little past straight on its way back.
    var steer = Spring(0, stiffness: 70, damping: 8.5)
    /// The furthest it turns: more, and it no longer looks like a wheel that is held.
    static let lock = 0.75
    /// The pointer goes this fast, in points a second, when the wheel is at its lock.
    private static let fast = 700.0
    /// Where the pointer goes now, -1 left to 1 right.
    private(set) var pull = 0.0
    private var pointer: Double?
    var level = 0.0, phase = 0.0, time = 0.0
    let calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    private mutating func retarget() {
        open.target = expanded ? 1 : 0
        tall.target = card ?? 0
        energy.target = switch mode { case .idle: 0; case .listening: 1; case .working: 0.75; case .open: 0.25 }
    }

    /// `x` is where the pointer is now.
    mutating func follow(x: Double, _ dt: Double) {
        defer { pointer = x }
        guard let pointer, dt > 0 else { return }
        let speed = max(-1, min(1, (x - pointer) / dt / Self.fast))
        // It turns at once and lets go slowly, so a short move is seen too.
        pull += (speed - pull) * min(1, dt * (abs(speed) > abs(pull) ? 16 : 3))
    }

    /// `voice` is how loud the microphone is, 0 to 1.
    mutating func advance(_ dt: Double, voice: Double = 0) {
        let steps = max(1, Int((dt / 0.004).rounded(.up)))
        for _ in 0..<steps {
            let h = dt / Double(steps)
            open.step(h); tall.step(h); energy.step(h); press.step(h); ear.step(h); kick.step(h); steer.step(h)
        }
        time += dt
        waking = min(Self.wakeTime, waking + dt)
        level += (min(1, max(0, voice)) - level) * min(1, dt * 14)
        phase += dt * (calm ? 0.05 : 0.26 + 0.34 * energy.value + 0.5 * level)
        steer.target = calm ? 0 : bend
    }

    /// Where the road goes. At rest: straight on, and now and then a small
    /// correction. While it works: with the pointer, else one easy bend after another.
    private var bend: Double {
        switch mode {
        case .open: 0
        case .idle: 0.05 * sin(time * 0.8) + 0.22 * pow(max(0, sin(time * 0.55)), 12) * sin(time * 2.6)
        case .listening: 0.07 * sin(time * 1.6) + 0.20 * level * sin(time * 6)
        case .working: max(-Self.lock, min(Self.lock, Self.lock * pull + (1 - abs(pull)) * (0.42 * sin(time * 1.9) + 0.20 * sin(time * 3.3))))
        }
    }

    /// Fast at first, then it settles.
    private var wake: Double { 1 - pow(1 - waking / Self.wakeTime, 3) }

    func uniforms(view: CGSize, scale: Double) -> OrbUniforms {
        let e = min(1.06, max(0, open.value))
        let breath = calm ? 0 : sin(time * 1.55) * 0.028 * (1 - e)
        let size = 1 + breath + 0.10 * level * (1 - e) + 0.09 * kick.value - 0.09 * press.value * (1 - e)
        // While it runs sideways it gets a little thinner, like something stretched.
        let thin = 1 - 0.16 * sin(.pi * min(1, e))
        let r = Self.radius * size * thin
        let half = r + (Self.openWidth / 2 - Self.radius) * e
        let extra = min(max(0, tall.value), max(0, view.height - 2 * (Self.margin + Self.radius))) / 2
        return OrbUniforms(view: [Float(view.width), Float(view.height)], half: [Float(half), Float(r + extra)], phase: Float(phase),
                        energy: Float(energy.value), level: Float(level), open: Float(min(1, e)), press: Float(press.value),
                        scale: Float(scale), steer: Float(steer.value + 2 * .pi * wake), corner: Float(r),
                        middle: Float(Self.margin + Self.radius + extra),
                        ear: Float(min(1, max(0, ear.value))), side: Float(r),
                        horn: Float(min(1, max(0, level + 0.35 * abs(kick.value)))), wake: Float(wake))
    }

    /// The way back to a circle is over.
    var closed: Bool { open.target == 0 && open.value < 0.004 && flat }
    /// No taller than the field any more.
    var flat: Bool { tall.target == 0 && tall.value < 0.5 }
}
