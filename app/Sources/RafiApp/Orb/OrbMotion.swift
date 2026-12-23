import AppKit

/// What the shader is told about one frame (same layout as `U` in `orbShader`).
struct OrbUniforms {
    var view = SIMD2<Float>(0, 0), half = SIMD2<Float>(0, 0)
    var phase: Float = 0, energy: Float = 0, level: Float = 0, open: Float = 0
    var press: Float = 0, scale: Float = 2, spin: Float = 0, corner: Float = 0
    /// The shape's middle, down from the top of the view.
    var middle: Float = 0
    /// The ring that says the microphone is open, 0 to 1.
    var ear: Float = 0
    var pad = SIMD3<Float>(0, 0, 0)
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
        if mode == .listening { kick.velocity = 3.2 }  // a small bounce: it woke up
    } }
    /// What the user says now reaches Rafi, whatever else it is doing.
    var hears = false { didSet { ear.target = hears ? 1 : 0 } }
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
    var level = 0.0, phase = 0.0, spin = 0.0, time = 0.0
    let calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    private mutating func retarget() {
        open.target = expanded ? 1 : 0
        tall.target = card ?? 0
        energy.target = switch mode { case .idle: 0; case .listening: 1; case .working: 0.75; case .open: 0.25 }
    }

    /// `voice` is how loud the microphone is, 0 to 1.
    mutating func advance(_ dt: Double, voice: Double = 0) {
        let steps = max(1, Int((dt / 0.004).rounded(.up)))
        for _ in 0..<steps {
            let h = dt / Double(steps)
            open.step(h); tall.step(h); energy.step(h); press.step(h); ear.step(h); kick.step(h)
        }
        time += dt
        level += (min(1, max(0, voice)) * (1 - min(1, max(0, open.value))) - level) * min(1, dt * 14)
        phase += dt * (calm ? 0.05 : 0.26 + 0.34 * energy.value + 0.5 * level)
        spin += dt * (calm ? 0 : mode == .working ? 2.6 : 0.12)
    }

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
                        scale: Float(scale), spin: Float(spin), corner: Float(r),
                        middle: Float(Self.margin + Self.radius + extra),
                        ear: Float(min(1, max(0, ear.value))))
    }

    /// The way back to a circle is over.
    var closed: Bool { open.target == 0 && open.value < 0.004 && flat }
    /// No taller than the field any more.
    var flat: Bool { tall.target == 0 && tall.value < 0.5 }
}
