import AppKit
import MetalKit
import SwiftUI

/// Uniforms shared with the Metal shader (layout must match `struct U` in `ferroShaderSource`).
struct FerroUniforms {
    var size = SIMD2<Float>(600, 84)   // points
    var scale: Float = 2               // pixels per point
    var time: Float = 0
    var energy: Float = 0.2
    var magnetX: Float = 0             // points, in the pool's own coordinates
    var magnet: Float = 0              // 0...1
    var corner: Float = 36             // bottom corner radius, points
    var accent = SIMD4<Float>(1, 1, 1, 1)
    var spread: Float = 58             // magnet field width, points
}

/// Renders realistic ferrofluid: Rosensweig spikes (concave cones on a hexagonal lattice, in depth rows)
/// over a mirror-glossy pool, shaded by reflecting a studio light environment. The shader is compiled
/// at runtime by macOS, so building Ferro needs no Metal toolchain.
final class FerroRenderer {
    static let shared: FerroRenderer? = FerroRenderer()

    let device: MTLDevice
    let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    static let pixelFormat: MTLPixelFormat = .bgra8Unorm

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        do {
            let lib = try device.makeLibrary(source: ferroShaderSource, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = lib.makeFunction(name: "ferro_vertex")
            desc.fragmentFunction = lib.makeFunction(name: "ferro_fragment")
            desc.colorAttachments[0].pixelFormat = Self.pixelFormat
            pipeline = try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            NSLog("Ferro: ferrofluid shader failed: \(error)")
            return nil
        }
        self.device = device
        self.queue = queue
    }

    func encode(_ cb: MTLCommandBuffer, pass: MTLRenderPassDescriptor, uniforms: FerroUniforms) {
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        var u = uniforms
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentBytes(&u, length: MemoryLayout<FerroUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }

    /// Offscreen render (snapshots and tests). Premultiplied BGRA.
    func image(_ u: FerroUniforms) -> CGImage? {
        let w = Int((u.size.x * u.scale).rounded()), h = Int((u.size.y * u.scale).rounded())
        guard w > 0, h > 0 else { return nil }
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.pixelFormat, width: w, height: h, mipmapped: false)
        td.usage = [.renderTarget]
        td.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let tex = device.makeTexture(descriptor: td), let cb = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = tex
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        encode(cb, pass: pass, uniforms: u)
        if tex.storageMode == .managed, let blit = cb.makeBlitCommandEncoder() {
            blit.synchronize(resource: tex)
            blit.endEncoding()
        }
        cb.commit()
        cb.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    static func rgba(_ c: Color) -> SIMD4<Float> {
        let n = NSColor(c).usingColorSpace(.sRGB) ?? .white
        return SIMD4(Float(n.redComponent), Float(n.greenComponent), Float(n.blueComponent), 1)
    }
}

/// Live, animated ferrofluid (60 fps on the GPU). The cursor is the magnet; `energy` (music, Claude, drops)
/// raises the field so spikes grow.
struct FerroLiquid: View {
    var energy: Double
    var accent: Color
    /// Offset from the island body's left edge to this view (to place the cursor magnet).
    var magnetOffset: CGFloat
    var corner: CGFloat

    var body: some View {
        if GlassMode.fallback {
            // Offscreen snapshots can't capture a live Metal layer: render one frame to an image instead.
            GeometryReader { g in
                let f = MagnetField.shared
                let u = FerroUniforms(size: SIMD2(Float(g.size.width), Float(g.size.height)), scale: 2, time: 12,
                                      energy: Float(energy), magnetX: Float(f.x - magnetOffset), magnet: Float(f.smoothed),
                                      corner: Float(corner), accent: FerroRenderer.rgba(accent), spread: Float(f.spread))
                if let img = FerroRenderer.shared?.image(u) {
                    Image(decorative: img, scale: 2)
                }
            }
        } else {
            FerroMetalView(energy: energy, accent: accent, magnetOffset: magnetOffset, corner: corner)
        }
    }
}

private struct FerroMetalView: NSViewRepresentable {
    var energy: Double
    var accent: Color
    var magnetOffset: CGFloat
    var corner: CGFloat

    func makeNSView(context: Context) -> FerroMTKView { FerroMTKView() }

    func updateNSView(_ v: FerroMTKView, context: Context) {
        v.targetEnergy = Float(energy)
        v.accent = FerroRenderer.rgba(accent)
        v.magnetOffset = magnetOffset
        v.corner = Float(corner)
    }
}

final class FerroMTKView: MTKView, MTKViewDelegate {
    var targetEnergy: Float = 0.2
    var accent = SIMD4<Float>(1, 1, 1, 1)
    var magnetOffset: CGFloat = 0
    var corner: Float = 36

    private var energy: Float = 0.2
    private(set) var framesDrawn = 0
    private var shownAccent = SIMD4<Float>(1, 1, 1, 1)
    private var magnetX: Float = 0
    private var spread: Float = 58
    private let start = CACurrentMediaTime()

    init() {
        super.init(frame: .zero, device: FerroRenderer.shared?.device)
        delegate = self
        colorPixelFormat = FerroRenderer.pixelFormat
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        framebufferOnly = true
        preferredFramesPerSecond = 60
        colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer?.isOpaque = false
        (layer as? CAMetalLayer)?.isOpaque = false
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }   // never steal clicks or drops

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let r = FerroRenderer.shared, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let cb = r.queue.makeCommandBuffer() else { return }
        // Viscous response: like real ferrofluid following a magnet, it lags behind and eases in
        // (rising a little faster than it relaxes).
        let field = MagnetField.shared
        let rate = field.strength > field.smoothed ? 0.045 : 0.03
        field.smoothed += (field.strength - field.smoothed) * rate
        let mx = Float(field.x - magnetOffset)
        magnetX += (mx - magnetX) * (field.smoothed < 0.02 ? 1 : 0.06)
        spread += (Float(field.spread) - spread) * 0.05
        energy += (targetEnergy - energy) * 0.035
        shownAccent += (accent - shownAccent) * 0.05

        let scale = Float(window?.backingScaleFactor ?? 2)
        let u = FerroUniforms(size: SIMD2(Float(bounds.width), Float(bounds.height)), scale: scale,
                              time: Float((CACurrentMediaTime() - start).truncatingRemainder(dividingBy: 3600)),
                              energy: energy, magnetX: magnetX, magnet: Float(field.smoothed),
                              corner: corner, accent: shownAccent, spread: spread)
        r.encode(cb, pass: pass, uniforms: u)
        cb.present(drawable)
        cb.commit()
        framesDrawn += 1
    }
}
