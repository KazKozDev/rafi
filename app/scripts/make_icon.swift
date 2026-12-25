// Draws the app icon and the logo with the orb's own shader, so all are one wheel.
// Usage, from app/:
//   swiftc -o /tmp/make_icon scripts/make_icon.swift Sources/RafiApp/Orb/OrbShader.swift \
//     Sources/RafiApp/Orb/OrbMotion.swift -parse-as-library && /tmp/make_icon Resources
// It writes AppIcon.icns and Orb.png there.
import AppKit
import Metal

@main struct MakeIcon {
    static let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
    /// Besides the orb itself: its paint alone, for the tile, and its wheel in ink.
    static let shader = orbShader + """
    fragment float4 washes(V in [[stage_in]], constant U& u [[buffer(0)]]) {
        float2 q = (in.pos.xy / u.scale - u.view * .5) / u.side;
        float grain = noise(float3(in.pos.xy * .55, 1.)) - .5;
        return float4(saturate(paint(q * .62, u.phase, 0.) + grain * .03), 1.);
    }
    fragment float4 cut(V in [[stage_in]], constant U& u [[buffer(0)]]) {
        float2 p = in.pos.xy / u.scale - u.view * .5;
        float on = saturate(.5 - wheel(p, turned(p / u.side, u.steer), u) * u.side * u.scale);
        return float4(float3(.13, .125, .115) * on, on);
    }
    """

    /// Chosen by eye: mostly yellow, with a coral edge.
    static let moment: Float = 3.2

    static func canvas(_ px: Int) -> CGContext {
        CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: rgb,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    }

    /// One of the shader's pictures at rest, twice as wide as the wheel. `moment`
    /// picks how the paint lies.
    static func picture(_ fragment: String, _ px: Int, turn: Double = 0, moment: Float) throws -> CGImage {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw CocoaError(.featureUnsupported)
        }
        let library = try device.makeLibrary(source: shader, options: nil)
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "vmain")
        d.fragmentFunction = library.makeFunction(name: fragment)
        d.colorAttachments[0].pixelFormat = .bgra8Unorm
        let t = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: px, height: px, mipmapped: false)
        t.usage = .renderTarget
        t.storageMode = .shared
        let pass = MTLRenderPassDescriptor(), side = OrbMotion.radius * 4
        let texture = device.makeTexture(descriptor: t)!, buffer = queue.makeCommandBuffer()!
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        var u = OrbMotion().uniforms(view: CGSize(width: side, height: side), scale: Double(px) / side)
        u.steer = Float(turn)
        u.phase = moment
        let e = buffer.makeRenderCommandEncoder(descriptor: pass)!
        e.setRenderPipelineState(try device.makeRenderPipelineState(descriptor: d))
        e.setFragmentBytes(&u, length: MemoryLayout<OrbUniforms>.stride, index: 0)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        if let error = buffer.error { throw error }
        let c = canvas(px)
        texture.getBytes(c.data!, bytesPerRow: c.bytesPerRow, from: MTLRegionMake2D(0, 0, px, px), mipmapLevel: 0)
        return c.makeImage()!
    }

    static func icon(_ px: Int, tile: CGImage, wheel: CGImage) -> CGImage {
        let c = canvas(px), s = CGFloat(px) / 1024
        let shape = CGPath(roundedRect: CGRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s),
                           cornerWidth: 186 * s, cornerHeight: 186 * s, transform: nil)
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -8 * s), blur: 20 * s, color: CGColor(gray: 0, alpha: 0.25))
        c.setFillColor(CGColor(srgbRed: 0.95, green: 0.70, blue: 0.16, alpha: 1))
        c.addPath(shape)
        c.fillPath()
        c.restoreGState()
        c.interpolationQuality = .high
        c.saveGState()
        c.addPath(shape)
        c.clip()
        c.draw(tile, in: CGRect(x: 0, y: 0, width: px, height: px))
        c.restoreGState()
        // The small ones fill more of their tile, to be told apart.
        let w = CGFloat(px <= 64 ? 660 : 560) * 2 * s, at = (CGFloat(px) - w) / 2
        c.draw(wheel, in: CGRect(x: at, y: at, width: w, height: w))
        return c.makeImage()!
    }

    static func write(_ image: CGImage, _ url: URL) throws {
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: url)
    }

    static func main() throws {
        guard CommandLine.arguments.count == 2 else { fatalError("give the folder to write to") }
        let out = URL(fileURLWithPath: CommandLine.arguments[1]), fm = FileManager.default
        let set = fm.temporaryDirectory.appendingPathComponent("Rafi-\(ProcessInfo.processInfo.processIdentifier).iconset")
        try fm.createDirectory(at: set, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: set) }
        let dark = try picture("cut", 2048, turn: 0.3, moment: 0), tile = try picture("washes", 1024, moment: moment)
        for pt in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                try write(icon(pt * scale, tile: tile, wheel: dark), set.appendingPathComponent("icon_\(pt)x\(pt)\(scale == 2 ? "@" + "2x" : "").png"))
            }
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
        p.arguments = ["-c", "icns", set.path, "-o", out.appendingPathComponent("AppIcon.icns").path]
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { fatalError("iconutil failed with status \(p.terminationStatus)") }
        // The logo beside the name: the bare wheel with its shadow.
        let bare = try picture("fmain", 512, moment: moment)
        try write(bare.cropping(to: CGRect(x: 96, y: 96, width: 320, height: 320))!, out.appendingPathComponent("Orb.png"))
    }
}
