import MetalKit
import UIKit
import simd

/// What a 3D Canvas shows: a scene the model wrote (or a built-in sample), or a model file the user opened.
enum Canvas3D {
    case scene(HologramScene)
    case model(HologramModel)

    var title: String {
        switch self {
        case .scene(let s): return s.title ?? "3D scene"
        case .model(let m): return m.name
        }
    }
}

/// How the scene is drawn this frame: as a fold stage (two panels, seen from the eye) or as one ordinary view.
struct HologramPose {
    var stage: FoldStage?
    var eye: SIMD3<Float> = FoldStage.defaultEye
    /// The camera sees the viewer: their own movement shows the sides, so the scene stops turning by itself.
    var follows = false
    /// Flat view: how far the viewer leans to the right and up, in radians.
    var lean = SIMD2<Float>.zero
}

/// Draws a Canvas3D with Metal. In a fold stage the top part of the view is the upright wall panel and the part
/// below the fold the floor panel, each with Kooima's projection from the eye (FoldStage); otherwise one perspective
/// view that a drag turns and the viewer's own movement looks around (WindowView). The dots lie on the glass itself and never move: they tell the eye where the panels are, and
/// what stands between them then looks solid (24 Dec 2026, on Alcove's tree). Every number from a scene is clamped already (HologramCore); a mesh that cannot be made
/// is left out, so a bad scene draws less, never crashes.
final class HologramRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let opaque: MTLRenderPipelineState
    private let blended: MTLRenderPipelineState
    private let additive: MTLRenderPipelineState
    private let depthWrite: MTLDepthStencilState
    private let depthRead: MTLDepthStencilState
    private let blank: MTLTexture

    private struct GPUMesh { let vertices: MTLBuffer; let indices: MTLBuffer; let count: Int }
    private struct Item {
        let object: HologramObject
        let mesh: GPUMesh
        var label: MTLTexture?
        var aspect: Float = 1
        var figure: HologramFigure?
    }
    private var items: [Item] = []
    private var model: (mesh: GPUMesh, parts: [HologramModel.Part])?
    private var quad: GPUMesh?
    private var fit = HologramFit(lo: SIMD3(-0.5, 0, -0.5), hi: SIMD3(0.5, 1, 0.5))
    private var sceneSpin: Float = 0
    private var spun: Float = 0, spinRate: Float = 1, lastTime: Float = 0
    private var mood: HologramScene.Mood = .dark
    private let start = CACurrentMediaTime()

    /// Turned by a drag (radians about the vertical) and tilted (flat view only); `zoom` from a pinch.
    var yaw: Float = 0.5
    var pitch: Float = 0.38
    /// Fold stage only: the scene tipped towards or away from the viewer (radians, any amount) by an up-down drag.
    var tilt: Float = 0
    /// The tilt drawn now: none in the flat view.
    private var tipped: Float = 0
    var zoom: Float = 1
    /// Asked each frame how to draw: the view fills it in from the hinge, the fold region and the eye.
    var poseProvider: ((CGSize) -> HologramPose)?

    init?(view: MTKView, content: Canvas3D) {
        guard let device = view.device ?? MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let vfn = library.makeFunction(name: "hologramVertex"), let ffn = library.makeFunction(name: "hologramFragment")
        else { return nil }
        self.device = device
        self.queue = queue
        view.device = device
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .depth32Float
        view.sampleCount = 4
        view.preferredFramesPerSecond = 60

        let vd = MTLVertexDescriptor()
        vd.attributes[0].format = .float3; vd.attributes[0].offset = 0; vd.attributes[0].bufferIndex = 0
        vd.attributes[1].format = .float3; vd.attributes[1].offset = 12; vd.attributes[1].bufferIndex = 0
        vd.attributes[2].format = .float2; vd.attributes[2].offset = 24; vd.attributes[2].bufferIndex = 0
        vd.layouts[0].stride = HologramMesh.floatsPerVertex * 4
        func pipeline(blend: Bool, add: Bool = false) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = vfn
            d.fragmentFunction = ffn
            d.vertexDescriptor = vd
            d.rasterSampleCount = view.sampleCount
            d.colorAttachments[0].pixelFormat = view.colorPixelFormat
            d.depthAttachmentPixelFormat = view.depthStencilPixelFormat
            if blend {
                let c = d.colorAttachments[0]!
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = add ? .one : .sourceAlpha
                c.destinationRGBBlendFactor = add ? .one : .oneMinusSourceAlpha
                c.sourceAlphaBlendFactor = .one
                c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        let write = MTLDepthStencilDescriptor()
        write.depthCompareFunction = .less
        write.isDepthWriteEnabled = true
        let read = MTLDepthStencilDescriptor()
        read.depthCompareFunction = .lessEqual
        read.isDepthWriteEnabled = false
        let t = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        guard let opaque = pipeline(blend: false), let blended = pipeline(blend: true),
              let additive = pipeline(blend: true, add: true),
              let dw = device.makeDepthStencilState(descriptor: write), let dr = device.makeDepthStencilState(descriptor: read),
              let blank = device.makeTexture(descriptor: t) else { return nil }
        self.opaque = opaque
        self.blended = blended
        self.additive = additive
        self.depthWrite = dw
        self.depthRead = dr
        self.blank = blank
        super.init()
        quad = upload(HologramMesh.quad())
        load(content)
    }

    private func upload(_ m: HologramMesh) -> GPUMesh? {
        guard !m.indices.isEmpty,
              let v = device.makeBuffer(bytes: m.vertices, length: m.vertices.count * 4, options: .storageModeShared),
              let i = device.makeBuffer(bytes: m.indices, length: m.indices.count * 4, options: .storageModeShared)
        else { return nil }
        return GPUMesh(vertices: v, indices: i, count: m.indices.count)
    }

    private func load(_ content: Canvas3D) {
        switch content {
        case .scene(let scene):
            sceneSpin = scene.spin
            mood = scene.mood
            fit = HologramFit(scene)
            var cache: [String: GPUMesh] = [:]
            for o in scene.objects {
                let key = o.kind == .torus ? "torus \(o.tube) \(o.arc)" : o.kind.rawValue
                if cache[key] == nil { cache[key] = upload(HologramMesh.shape(o.kind, tube: o.tube, arc: o.arc)) }
                guard let mesh = cache[key] else { continue }
                var item = Item(object: o, mesh: mesh)
                if o.kind == .tree { item.figure = .tree }
                if o.kind == .text {
                    guard let (tex, aspect) = labelTexture(o.text) else { continue }
                    item.label = tex
                    item.aspect = aspect
                }
                items.append(item)
            }
        case .model(let m):
            if let mesh = upload(m.mesh) { model = (mesh, m.parts) }
            var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
            for i in stride(from: 0, to: m.mesh.vertices.count, by: HologramMesh.floatsPerVertex) {
                let p = SIMD3(m.mesh.vertices[i], m.mesh.vertices[i + 1], m.mesh.vertices[i + 2])
                lo = simd_min(lo, p); hi = simd_max(hi, p)
            }
            fit = HologramFit(lo: lo, hi: hi)
        }
    }

    /// Text drawn white with Core Text into a texture; the shader colours it.
    private func labelTexture(_ text: String) -> (MTLTexture, Float)? {
        let font = UIFont.systemFont(ofSize: 96, weight: .bold)
        let attributed = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: UIColor.white])
        let size = attributed.size()
        guard size.width > 1, size.height > 1 else { return nil }
        let w = min(ceil(size.width) + 16, 2048), h = ceil(size.height) + 8
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format).image { _ in
            attributed.draw(at: CGPoint(x: 8, y: 4))
        }
        guard let cg = image.cgImage,
              let tex = try? MTKTextureLoader(device: device).newTexture(cgImage: cg, options: [.SRGB: false]) else { return nil }
        return (tex, Float(w / h))
    }

    // MARK: Drawing

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    private struct Frame {
        var viewProjection: simd_float4x4
        var eye: SIMD4<Float>
        var lightDir: SIMD4<Float>
        var lightColor: SIMD4<Float>
        var sky: SIMD4<Float>
        var ground: SIMD4<Float>
        var grid: SIMD4<Float>
        var focus: SIMD4<Float>
        var clear: SIMD4<Float>
    }
    private struct Object {
        var model: simd_float4x4
        var normalMatrix: simd_float4x4
        var color: SIMD4<Float>
        var params: SIMD4<Float>
    }

    private struct Look { let clear: SIMD3<Float>; let light: SIMD3<Float>; let sky: SIMD3<Float>; let ground: SIMD3<Float>; let grid: SIMD3<Float>; let ring: SIMD3<Float> }
    /// Black glass in every mood (on the phone's screen black is off, so only the thing and the dots are lit).
    private var look: Look {
        switch mood {
        case .dark: return Look(clear: SIMD3(0.004, 0.002, 0.008), light: SIMD3(1, 0.96, 0.9), sky: SIMD3(0.34, 0.32, 0.42),
                                ground: SIMD3(0.12, 0.08, 0.13), grid: SIMD3(0.93, 0.80, 1), ring: SIMD3(1, 0.80, 0.52))
        case .night: return Look(clear: SIMD3(0.003, 0.002, 0.012), light: SIMD3(0.86, 0.84, 1), sky: SIMD3(0.27, 0.25, 0.45),
                                 ground: SIMD3(0.09, 0.06, 0.13), grid: SIMD3(0.86, 0.76, 1), ring: SIMD3(1, 0.40, 0.96))
        case .day: return Look(clear: SIMD3(0.006, 0.005, 0.01), light: SIMD3(1, 0.98, 0.94), sky: SIMD3(0.46, 0.46, 0.52),
                               ground: SIMD3(0.18, 0.15, 0.15), grid: SIMD3(0.96, 0.92, 1), ring: SIMD3(1, 0.93, 0.62))
        case .sunset: return Look(clear: SIMD3(0.01, 0.003, 0.008), light: SIMD3(1, 0.84, 0.66), sky: SIMD3(0.42, 0.3, 0.42),
                                  ground: SIMD3(0.17, 0.08, 0.09), grid: SIMD3(1, 0.78, 0.92), ring: SIMD3(1, 0.62, 0.36))
        case .space: return Look(clear: SIMD3(0, 0, 0.004), light: SIMD3(1, 0.95, 0.85), sky: SIMD3(0.18, 0.17, 0.24),
                                 ground: SIMD3(0.05, 0.04, 0.07), grid: SIMD3(0.80, 0.76, 1), ring: SIMD3(0.83, 0.65, 0.91))
        }
    }

    /// One show unit (HologramFit.height, the tallest a thing gets) on the fold stage, in metres.
    static let showUnitMeters: Float = 0.078
    /// The dots' spacing on the glass, in metres.
    static let dotMeters: Float = 0.0040

    func draw(in view: MTKView) {
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let buffer = queue.makeCommandBuffer() else { return }
        let pose = poseProvider?(view.bounds.size) ?? HologramPose()
        encode(buffer, pass: pass, width: drawable.texture.width, height: drawable.texture.height, pose: pose,
               time: Float(CACurrentMediaTime() - start))
        buffer.present(drawable)
        buffer.commit()
    }

    /// One picture into `pass`. Apart from the view, so a test can draw into a texture.
    func encode(_ buffer: MTLCommandBuffer, pass: MTLRenderPassDescriptor, width: Int, height: Int, pose: HologramPose, time: Float) {
        let l = look
        pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(l.clear.x), green: Double(l.clear.y), blue: Double(l.clear.z), alpha: 1)
        guard let enc = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        let dt = min(max(time - lastTime, 0), 0.1)
        lastTime = time
        spinRate += ((pose.follows ? 0 : 1) - spinRate) * min(1, dt * 1.6)
        spun += sceneSpin * spinRate * dt * 2 * .pi
        enc.setCullMode(.none)
        enc.setFragmentTexture(blank, index: 0)
        // Turned about the upright through its middle, tipped about its own middle height.
        let pivot = SIMD3<Float>(0, 0.42, 0)
        tipped = pose.stage == nil ? 0 : tilt
        let tip = simd_float4x4.translation(pivot) * simd_float4x4.rotationX(tipped) * simd_float4x4.translation(-pivot)
        let content = tip * simd_float4x4.rotationY(yaw + spun) * fit.matrix

        if let stage = pose.stage {
            let unit = Self.showUnitMeters * zoom
            let place = simd_float4x4.translation(stage.sceneOrigin) * simd_float4x4.scale(SIMD3(repeating: unit))
            let split = stage.pixelSplit(height: height)
            for (panel, top, end) in [(stage.wallPanel, 0, split), (stage.floorPanel, split, height)] {
                guard end > top else { continue }
                enc.setViewport(MTLViewport(originX: 0, originY: Double(top), width: Double(width), height: Double(end - top), znear: 0, zfar: 1))
                enc.setScissorRect(MTLScissorRect(x: 0, y: top, width: width, height: end - top))
                let p = PanelProjection.compute(panel: panel, eye: pose.eye)
                drawScene(enc, viewProjection: p.projection * p.view, eye: pose.eye, place: place, content: content, unit: unit, time: time, look: l,
                          glass: [Self.glass(stage.floorPanel), Self.glass(stage.wallPanel)])
            }
        } else {
            let aspect = Float(width) / Float(max(height, 1))
            let target = SIMD3<Float>(0, 0.42, 0)
            let w = WindowView.look(target: target, pitch: pitch, distance: 3 / zoom, fovY: aspect < 1 ? 0.62 : 0.5, aspect: aspect, lean: pose.lean)
            let floor = (simd_float4x4.rotationY(yaw + spun) * .rotationX(-.pi / 2) * .scale(SIMD3(3, 3, 1)), SIMD2<Float>(48, 48))
            drawScene(enc, viewProjection: w.viewProjection, eye: w.eye,
                      place: .scale(SIMD3(repeating: 1)), content: content, unit: 1, time: time, look: l, glass: [floor])
        }
        enc.endEncoding()
    }

    /// A panel's own face, for its dots: the unit square laid on it, and how many dots across and up. Counted from the
    /// hinge, so the two panels' dots meet there.
    private static func glass(_ p: PanelQuad) -> (simd_float4x4, SIMD2<Float>) {
        let mid = p.pa + (p.pb - p.pa) * 0.5 + (p.pc - p.pa) * 0.5
        let m = simd_float4x4(columns: (SIMD4(p.right * p.widthMeters, 0), SIMD4(p.up * p.heightMeters, 0), SIMD4(p.normal, 0), SIMD4(mid, 1)))
        return (m, SIMD2((p.widthMeters / dotMeters).rounded(), (p.heightMeters / dotMeters).rounded()))
    }

    /// `place` takes show units to the world, `content` the scene's own units to show units (turned and tipped).
    private func drawScene(_ enc: MTLRenderCommandEncoder, viewProjection: simd_float4x4, eye: SIMD3<Float>, place: simd_float4x4,
                           content: simd_float4x4, unit: Float, time: Float, look l: Look, glass: [(simd_float4x4, SIMD2<Float>)]) {
        let toWorld = place * content
        let light = simd_normalize(SIMD3<Float>(-0.5, 1, 0.75))
        let middle = place * SIMD4<Float>(0, 0, 0, 1)
        var frame = Frame(viewProjection: viewProjection, eye: SIMD4(eye, time), lightDir: SIMD4(light, 0),
                          lightColor: SIMD4(l.light, 1), sky: SIMD4(l.sky, 1), ground: SIMD4(l.ground, 1), grid: SIMD4(l.grid, 0.85),
                          focus: SIMD4(middle.x, middle.y, middle.z, unit), clear: SIMD4(l.clear, 0))
        func use(reflection: Bool) {
            frame.clear.w = reflection ? 1 : 0
            enc.setVertexBytes(&frame, length: MemoryLayout<Frame>.stride, index: 1)
            enc.setFragmentBytes(&frame, length: MemoryLayout<Frame>.stride, index: 1)
        }

        // Solid shapes, first as the floor mirrors them (only while the thing stands upright on it).
        enc.setRenderPipelineState(opaque)
        enc.setDepthStencilState(depthWrite)
        if abs(tipped) < 0.02, eye.y > 0 {
            use(reflection: true)
            drawSolids(enc, toWorld: toWorld, time: time)
        }
        use(reflection: false)
        drawSolids(enc, toWorld: toWorld, time: time)

        // The dots on the glass and the ring of light: added light, so they never darken what is behind them.
        guard let quad else { return }
        enc.setRenderPipelineState(additive)
        enc.setDepthStencilState(depthRead)
        for (m, dots) in glass { draw(enc, quad, model: m, color: SIMD4(l.grid, 1), mode: 2, cells: dots.x, strength: 1, gloss: dots.y) }
        let r = max(fit.footprint, 0.3) * 2 * 1.12 / 0.80
        draw(enc, quad, model: place * .translation(SIMD3(0, 0.003, 0)) * .rotationX(-.pi / 2) * .scale(SIMD3(r, r, 1)),
             color: SIMD4(l.ring, 1), mode: 7, strength: 0.9)

        // Glows face the eye.
        for item in items {
            let o = item.object
            let m = toWorld * HologramMesh.modelMatrix(o, time: time)
            if let figure = item.figure {
                let up = simd_length(SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z))
                for g in figure.lights { glow(enc, quad, at: m * SIMD4(g.position, 1), eye: eye, size: g.size * up, color: g.color, phase: g.phase, star: g.star) }
            } else if o.glow, o.kind != .text {
                let across = min(max(o.size.x, o.size.z), o.size.y * 3) * fit.scale * unit
                glow(enc, quad, at: m * SIMD4(0, 0, 0, 1), eye: eye, size: across * 4.2, color: o.color, phase: 0.25, star: false, strength: 1.5)
            }
        }

        enc.setRenderPipelineState(blended)
        for item in items where item.object.kind == .text {
            guard let tex = item.label else { continue }
            var o = item.object
            o.size = SIMD3(o.size.y * item.aspect, o.size.y, 1)
            enc.setFragmentTexture(tex, index: 0)
            draw(enc, item.mesh, model: toWorld * HologramMesh.modelMatrix(o, time: time),
                 color: SIMD4(o.color.r, o.color.g, o.color.b, 1), mode: 4)
            enc.setFragmentTexture(blank, index: 0)
        }
    }

    private func drawSolids(_ enc: MTLRenderCommandEncoder, toWorld: simd_float4x4, time: Float) {
        for item in items where item.object.kind != .text {
            let o = item.object, m = toWorld * HologramMesh.modelMatrix(o, time: time)
            if let figure = item.figure {
                drawParts(enc, item.mesh, model: m, figure.parts.map { ($0.start, $0.count, $0.color, $0.glow, $0.gloss, $0.shaded) })
            } else {
                draw(enc, item.mesh, model: m, color: SIMD4(o.color.r, o.color.g, o.color.b, 1), mode: o.glow ? 1 : 0, gloss: 0.45)
            }
        }
        if let model { drawParts(enc, model.mesh, model: toWorld, model.parts.map { ($0.start, $0.count, $0.color, false, 0.35, false) }) }
    }

    private func drawParts(_ enc: MTLRenderCommandEncoder, _ mesh: GPUMesh, model: simd_float4x4,
                           _ parts: [(start: Int, count: Int, color: HologramColor, glow: Bool, gloss: Float, shaded: Bool)]) {
        enc.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
        let normals = model.normalMatrix
        for part in parts where part.count > 0 {
            var u = Object(model: model, normalMatrix: normals, color: SIMD4(part.color.r, part.color.g, part.color.b, 1),
                           params: SIMD4(part.glow ? 1 : 0, part.shaded ? 1 : 0, 1, part.gloss))
            enc.setVertexBytes(&u, length: MemoryLayout<Object>.stride, index: 2)
            enc.setFragmentBytes(&u, length: MemoryLayout<Object>.stride, index: 2)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: part.count, indexType: .uint32,
                                      indexBuffer: mesh.indices, indexBufferOffset: part.start * 4)
        }
    }

    /// A square of light at a point, turned to the eye and brought a little nearer so its own bulb does not cut it.
    private func glow(_ enc: MTLRenderCommandEncoder, _ quad: GPUMesh, at p: SIMD4<Float>, eye: SIMD3<Float>, size: Float,
                      color: HologramColor, phase: Float, star: Bool, strength: Float = 0.8) {
        let at = SIMD3(p.x, p.y, p.z), z = simd_normalize(eye - at)
        let x = simd_normalize(simd_cross(SIMD3(0, 1, 0), z)), y = simd_cross(z, x)
        let c = at + z * (star ? size * 0.12 : size * 0.16)
        let m = simd_float4x4(columns: (SIMD4(x * size, 0), SIMD4(y * size, 0), SIMD4(z, 0), SIMD4(c, 1)))
        draw(enc, quad, model: m, color: SIMD4(color.r, color.g, color.b, 1), mode: 6, cells: phase, strength: star ? 1 : strength, gloss: star ? 1 : 0)
    }

    private func draw(_ enc: MTLRenderCommandEncoder, _ mesh: GPUMesh, model: simd_float4x4, color: SIMD4<Float>,
                      mode: Float, cells: Float = 0, strength: Float = 1, gloss: Float = 0) {
        var u = Object(model: model, normalMatrix: model.normalMatrix, color: color, params: SIMD4(mode, cells, strength, gloss))
        enc.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
        enc.setVertexBytes(&u, length: MemoryLayout<Object>.stride, index: 2)
        enc.setFragmentBytes(&u, length: MemoryLayout<Object>.stride, index: 2)
        enc.drawIndexedPrimitives(type: .triangle, indexCount: mesh.count, indexType: .uint32, indexBuffer: mesh.indices, indexBufferOffset: 0)
    }
}

extension simd_float4x4 {
    static func translation(_ t: SIMD3<Float>) -> simd_float4x4 { HologramMesh.translation(t) }
    static func scale(_ s: SIMD3<Float>) -> simd_float4x4 { HologramMesh.scale(s) }
    static func rotationX(_ a: Float) -> simd_float4x4 { HologramMesh.rotationX(a) }
    static func rotationY(_ a: Float) -> simd_float4x4 { HologramMesh.rotationY(a) }
    /// For normals: the inverse transpose, which keeps them square to a surface that was scaled unevenly.
    var normalMatrix: simd_float4x4 {
        let m = simd_float3x3(SIMD3(columns.0.x, columns.0.y, columns.0.z), SIMD3(columns.1.x, columns.1.y, columns.1.z),
                              SIMD3(columns.2.x, columns.2.y, columns.2.z))
        let n = m.determinant != 0 ? m.inverse.transpose : m
        return simd_float4x4(columns: (SIMD4(n.columns.0, 0), SIMD4(n.columns.1, 0), SIMD4(n.columns.2, 0), SIMD4(0, 0, 0, 1)))
    }
}
