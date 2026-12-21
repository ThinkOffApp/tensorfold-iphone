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
}

/// Draws a Canvas3D with Metal. In a fold stage the top part of the view is the upright wall panel and the part
/// below the fold the floor panel, each with Kooima's projection from the eye (FoldStage); otherwise one perspective
/// view that a drag turns. Every number from a scene is clamped already (HologramCore); a mesh that cannot be made
/// is left out, so a bad scene draws less, never crashes.
final class HologramRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let opaque: MTLRenderPipelineState
    private let blended: MTLRenderPipelineState
    private let depthWrite: MTLDepthStencilState
    private let depthRead: MTLDepthStencilState
    private let blank: MTLTexture

    private struct GPUMesh { let vertices: MTLBuffer; let indices: MTLBuffer; let count: Int }
    private struct Item {
        let object: HologramObject
        let mesh: GPUMesh
        var label: MTLTexture?
        var aspect: Float = 1
    }
    private var items: [Item] = []
    private var model: (mesh: GPUMesh, parts: [HologramModel.Part])?
    private var quad: GPUMesh?
    private var sceneSpin: Float = 0
    private var mood: HologramScene.Mood = .dark
    private let start = CACurrentMediaTime()

    /// Turned by a drag (radians about the vertical) and tilted (flat view only); `zoom` from a pinch.
    var yaw: Float = 0.5
    var pitch: Float = 0.38
    /// Fold stage only: the scene tipped towards or away from the viewer (radians, any amount) by an up-down drag.
    var tilt: Float = 0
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
        func pipeline(blend: Bool) -> MTLRenderPipelineState? {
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
                c.sourceRGBBlendFactor = .sourceAlpha
                c.destinationRGBBlendFactor = .oneMinusSourceAlpha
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
              let dw = device.makeDepthStencilState(descriptor: write), let dr = device.makeDepthStencilState(descriptor: read),
              let blank = device.makeTexture(descriptor: t) else { return nil }
        self.opaque = opaque
        self.blended = blended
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
            var cache: [String: GPUMesh] = [:]
            for o in scene.objects {
                let key = o.kind == .torus ? "torus \(o.tube) \(o.arc)" : o.kind.rawValue
                if cache[key] == nil { cache[key] = upload(HologramMesh.shape(o.kind, tube: o.tube, arc: o.arc)) }
                guard let mesh = cache[key] else { continue }
                var item = Item(object: o, mesh: mesh)
                if o.kind == .text {
                    guard let (tex, aspect) = labelTexture(o.text) else { continue }
                    item.label = tex
                    item.aspect = aspect
                }
                items.append(item)
            }
        case .model(let m):
            if let mesh = upload(m.mesh) { model = (mesh, m.parts) }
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
    }
    private struct Object {
        var model: simd_float4x4
        var normalMatrix: simd_float4x4
        var color: SIMD4<Float>
        var params: SIMD4<Float>
    }

    private struct Look { let clear: SIMD3<Float>; let light: SIMD3<Float>; let sky: SIMD3<Float>; let ground: SIMD3<Float>; let grid: SIMD3<Float> }
    private var look: Look {
        switch mood {
        case .dark: return Look(clear: SIMD3(0.035, 0.03, 0.055), light: SIMD3(1, 0.96, 0.9), sky: SIMD3(0.34, 0.32, 0.42),
                                ground: SIMD3(0.12, 0.1, 0.14), grid: SIMD3(0.9, 0.72, 1))
        case .night: return Look(clear: SIMD3(0.015, 0.025, 0.07), light: SIMD3(0.72, 0.8, 1), sky: SIMD3(0.22, 0.27, 0.45),
                                 ground: SIMD3(0.06, 0.07, 0.12), grid: SIMD3(0.5, 0.7, 1))
        case .day: return Look(clear: SIMD3(0.13, 0.17, 0.24), light: SIMD3(1, 0.98, 0.94), sky: SIMD3(0.5, 0.56, 0.66),
                               ground: SIMD3(0.2, 0.18, 0.16), grid: SIMD3(0.85, 0.92, 1))
        case .sunset: return Look(clear: SIMD3(0.09, 0.035, 0.06), light: SIMD3(1, 0.76, 0.55), sky: SIMD3(0.42, 0.3, 0.4),
                                  ground: SIMD3(0.16, 0.08, 0.08), grid: SIMD3(1, 0.6, 0.55))
        case .space: return Look(clear: SIMD3(0, 0, 0.015), light: SIMD3(1, 0.95, 0.85), sky: SIMD3(0.16, 0.16, 0.22),
                                 ground: SIMD3(0.04, 0.04, 0.06), grid: SIMD3(0.4, 0.45, 0.7))
        }
    }

    func draw(in view: MTKView) {
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let buffer = queue.makeCommandBuffer() else { return }
        let l = look
        pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(l.clear.x), green: Double(l.clear.y), blue: Double(l.clear.z), alpha: 1)
        guard let enc = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        let size = view.drawableSize
        let pose = poseProvider?(view.bounds.size) ?? HologramPose()
        let time = Float(CACurrentMediaTime() - start)
        let turn = simd_float4x4.rotationY(yaw + sceneSpin * time * 2 * .pi)
        enc.setCullMode(.none)
        enc.setFragmentTexture(blank, index: 0)

        if let stage = pose.stage {
            // Scene units to stage metres: on the floor panel, a little in front of the hinge.
            // Tipped about the scene's middle (0.3 up), so an up-down drag turns it over in place.
            let pivot = SIMD3<Float>(0, 0.3, 0)
            let tip = simd_float4x4.translation(pivot) * simd_float4x4.rotationX(tilt) * simd_float4x4.translation(-pivot)
            // The floor grid, back wall and shadows tip with the objects: the whole scene turns as one.
            let toWorld = simd_float4x4.translation(stage.sceneOrigin) * simd_float4x4.scale(SIMD3(repeating: stage.unitMeters * zoom)) * tip * turn
            let width = drawable.texture.width, height = drawable.texture.height
            let split = stage.pixelSplit(height: height)
            for (panel, top, end) in [(stage.wallPanel, 0, split), (stage.floorPanel, split, height)] {
                guard end > top else { continue }
                enc.setViewport(MTLViewport(originX: 0, originY: Double(top), width: Double(width), height: Double(end - top), znear: 0, zfar: 1))
                enc.setScissorRect(MTLScissorRect(x: 0, y: top, width: width, height: end - top))
                let p = PanelProjection.compute(panel: panel, eye: pose.eye)
                drawScene(enc, viewProjection: p.projection * p.view, eye: pose.eye, toWorld: toWorld, time: time, look: l)
            }
        } else {
            let aspect = Float(size.width / max(size.height, 1))
            let distance = 3.1 / zoom
            let target = SIMD3<Float>(0, 0.3, 0)
            let eye = target + SIMD3(0, sin(pitch), cos(pitch)) * distance
            let proj = PanelProjection.perspective(fovY: aspect < 1 ? 0.75 : 0.6, aspect: aspect, near: 0.05, far: 40)
            drawScene(enc, viewProjection: proj * PanelProjection.lookAt(eye: eye, target: target), eye: eye, toWorld: turn, time: time, look: l)
        }
        enc.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }

    private func drawScene(_ enc: MTLRenderCommandEncoder, viewProjection: simd_float4x4, eye: SIMD3<Float>,
                           toWorld: simd_float4x4, time: Float, look l: Look) {
        let light = simd_normalize(SIMD3<Float>(-0.45, 1, 0.65))
        var frame = Frame(viewProjection: viewProjection, eye: SIMD4(eye, 1), lightDir: SIMD4(light, 0),
                          lightColor: SIMD4(l.light, 1), sky: SIMD4(l.sky, 1), ground: SIMD4(l.ground, 1), grid: SIMD4(l.grid, 0.55))
        enc.setVertexBytes(&frame, length: MemoryLayout<Frame>.stride, index: 1)
        enc.setFragmentBytes(&frame, length: MemoryLayout<Frame>.stride, index: 1)

        // Opaque shapes first.
        enc.setRenderPipelineState(opaque)
        enc.setDepthStencilState(depthWrite)
        for item in items where item.object.kind != .text {
            let o = item.object
            draw(enc, item.mesh, model: toWorld * HologramMesh.modelMatrix(o, time: time),
                 color: SIMD4(o.color.r, o.color.g, o.color.b, 1), mode: o.glow ? 1 : 0)
        }
        if let model {
            let m = toWorld
            enc.setVertexBuffer(model.mesh.vertices, offset: 0, index: 0)
            for part in model.parts where part.count > 0 {
                var u = Object(model: m, normalMatrix: m.normalMatrix, color: SIMD4(part.color.r, part.color.g, part.color.b, 1),
                               params: SIMD4(0, 0, 1, 0))
                enc.setVertexBytes(&u, length: MemoryLayout<Object>.stride, index: 2)
                enc.setFragmentBytes(&u, length: MemoryLayout<Object>.stride, index: 2)
                enc.drawIndexedPrimitives(type: .triangle, indexCount: part.count, indexType: .uint32,
                                          indexBuffer: model.mesh.indices, indexBufferOffset: part.start * 4)
            }
        }

        // Then the see-through parts: floor grid, back wall, shadows, text.
        enc.setRenderPipelineState(blended)
        enc.setDepthStencilState(depthRead)
        guard let quad else { return }
        let floor = toWorld * .translation(SIMD3(0, 0.001, 0)) * .rotationX(-.pi / 2) * .scale(SIMD3(2.6, 2.6, 1))
        draw(enc, quad, model: floor, color: SIMD4(l.ground * 1.6, 1), mode: 2, cells: 13, strength: 0.9)
        // Meet the far edge of the floor exactly, with 0.2 scene units per square.
        let wall = toWorld * .translation(SIMD3(0, 0.601, -1.3)) * .scale(SIMD3(2.6, 1.2, 1))
        draw(enc, quad, model: wall, color: SIMD4(l.sky * 0.5, 1), mode: 5, cells: 13, strength: 0.8)
        for item in items where item.object.kind != .text && !item.object.glow {
            let o = item.object
            let centre = HologramMesh.modelMatrix(o, time: time) * SIMD4<Float>(0, 0, 0, 1)
            let lift = max(centre.y - o.size.y / 2, 0)
            guard lift < 0.8 else { continue }
            let r = max(o.size.x, o.size.z) * 1.35 + lift * 0.4
            let shadow = toWorld * .translation(SIMD3(centre.x, 0.002, centre.z)) * .rotationX(-.pi / 2) * .scale(SIMD3(r, r, 1))
            draw(enc, quad, model: shadow, color: .zero, mode: 3, strength: 0.42 * (1 - lift / 0.8))
        }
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

    private func draw(_ enc: MTLRenderCommandEncoder, _ mesh: GPUMesh, model: simd_float4x4, color: SIMD4<Float>,
                      mode: Float, cells: Float = 0, strength: Float = 1) {
        var u = Object(model: model, normalMatrix: model.normalMatrix, color: color, params: SIMD4(mode, cells, strength, 0))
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
