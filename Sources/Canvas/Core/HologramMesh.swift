import Foundation
import simd

/// Triangle meshes for the scene's shapes, each fitting the box -0.5...0.5 on every axis, so an object's size scales
/// it straight. Eight floats a vertex: position, normal, texture u and v. Pure Swift, so `swift test` checks them.
public struct HologramMesh: Sendable {
    /// The most triangles one mesh of an opened 3D file may have: the memory is shared with the chat model.
    public static let maxTriangles = 600_000

    /// The triangles a binary STL file says it has, from its first 84 bytes and its size; nil when it is not one. The
    /// count of a text STL would be letters, which name far more triangles than the file can hold.
    public static func stlTriangles(head: Data, size: Int) -> Int? {
        let bytes = [UInt8](head.prefix(84))
        guard bytes.count == 84 else { return nil }
        let count = (0..<4).reduce(0) { $0 | Int(bytes[80 + $1]) << (8 * $1) }
        return 84 + 50 * count <= size ? count : nil
    }

    public static let floatsPerVertex = 8
    public var vertices: [Float] = []
    public var indices: [UInt32] = []

    public init() {}
    public var vertexCount: Int { vertices.count / Self.floatsPerVertex }

    mutating func add(_ p: SIMD3<Float>, _ n: SIMD3<Float>, _ u: Float = 0, _ v: Float = 0) -> UInt32 {
        let l = simd_length(n)
        let nn = l > 1e-6 ? n / l : SIMD3<Float>(0, 1, 0)
        vertices += [p.x, p.y, p.z, nn.x, nn.y, nn.z, u, v]
        return UInt32(vertexCount - 1)
    }

    mutating func quad(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) { indices += [a, b, c, a, c, d] }

    /// The mesh for a shape; a torus depends on its tube and arc.
    public static func shape(_ kind: HologramObject.Kind, tube: Float = 0.2, arc: Float = 360) -> HologramMesh {
        switch kind {
        case .box: return box()
        case .sphere: return sphere()
        case .cylinder: return cylinder(topRadius: 0.5)
        case .cone: return cylinder(topRadius: 0)
        case .pyramid: return pyramid()
        case .torus: return torus(tube: tube, arc: arc)
        case .text: return quad()
        case .tree: return HologramFigure.tree.mesh
        }
    }

    public static func box() -> HologramMesh {
        var m = HologramMesh()
        let faces: [(n: SIMD3<Float>, u: SIMD3<Float>, v: SIMD3<Float>)] = [
            (SIMD3(1, 0, 0), SIMD3(0, 0, -1), SIMD3(0, 1, 0)), (SIMD3(-1, 0, 0), SIMD3(0, 0, 1), SIMD3(0, 1, 0)),
            (SIMD3(0, 1, 0), SIMD3(1, 0, 0), SIMD3(0, 0, -1)), (SIMD3(0, -1, 0), SIMD3(1, 0, 0), SIMD3(0, 0, 1)),
            (SIMD3(0, 0, 1), SIMD3(1, 0, 0), SIMD3(0, 1, 0)), (SIMD3(0, 0, -1), SIMD3(-1, 0, 0), SIMD3(0, 1, 0)),
        ]
        for f in faces {
            let c = f.n * 0.5, u = f.u * 0.5, v = f.v * 0.5
            let a = m.add(c - u - v, f.n, 0, 1), b = m.add(c + u - v, f.n, 1, 1)
            let d = m.add(c + u + v, f.n, 1, 0), e = m.add(c - u + v, f.n, 0, 0)
            m.quad(a, b, d, e)
        }
        return m
    }

    public static func sphere(rings: Int = 16, segments: Int = 28) -> HologramMesh {
        var m = HologramMesh()
        for i in 0...rings {
            let t = Float(i) / Float(rings) * .pi
            for j in 0...segments {
                let p = Float(j) / Float(segments) * 2 * .pi
                let n = SIMD3<Float>(sin(t) * cos(p), cos(t), -sin(t) * sin(p))
                _ = m.add(n * 0.5, n, Float(j) / Float(segments), Float(i) / Float(rings))
            }
        }
        let row = UInt32(segments + 1)
        for i in 0..<UInt32(rings) {
            for j in 0..<UInt32(segments) {
                m.quad(i * row + j, (i + 1) * row + j, (i + 1) * row + j + 1, i * row + j + 1)
            }
        }
        return m
    }

    /// A cylinder up the y axis, or with `topRadius` 0 a cone with its point at the top; both with a base.
    public static func cylinder(topRadius: Float, segments: Int = 32) -> HologramMesh {
        var m = HologramMesh()
        let r0: Float = 0.5, r1 = topRadius
        let slope = (r0 - r1)   // over a height of 1
        for j in 0...segments {
            let p = Float(j) / Float(segments) * 2 * .pi
            let dir = SIMD3<Float>(cos(p), 0, -sin(p))
            let n = dir + SIMD3(0, slope, 0)
            _ = m.add(dir * r0 + SIMD3(0, -0.5, 0), n, Float(j) / Float(segments), 1)
            _ = m.add(dir * r1 + SIMD3(0, 0.5, 0), n, Float(j) / Float(segments), 0)
        }
        for j in 0..<UInt32(segments) {
            m.quad(j * 2, j * 2 + 2, j * 2 + 3, j * 2 + 1)
        }
        m.cap(y: -0.5, radius: r0, up: false, segments: segments)
        if r1 > 0 { m.cap(y: 0.5, radius: r1, up: true, segments: segments) }
        return m
    }

    mutating func cap(y: Float, radius: Float, up: Bool, segments: Int) {
        let n = SIMD3<Float>(0, up ? 1 : -1, 0)
        let centre = add(SIMD3(0, y, 0), n, 0.5, 0.5)
        let first = UInt32(vertexCount)
        for j in 0...segments {
            let p = Float(j) / Float(segments) * 2 * .pi
            _ = add(SIMD3(cos(p) * radius, y, -sin(p) * radius), n)
        }
        for j in 0..<UInt32(segments) {
            indices += up ? [centre, first + j, first + j + 1] : [centre, first + j + 1, first + j]
        }
    }

    public static func pyramid() -> HologramMesh {
        var m = HologramMesh()
        let apex = SIMD3<Float>(0, 0.5, 0)
        let base: [SIMD3<Float>] = [SIMD3(-0.5, -0.5, 0.5), SIMD3(0.5, -0.5, 0.5), SIMD3(0.5, -0.5, -0.5), SIMD3(-0.5, -0.5, -0.5)]
        for i in 0..<4 {
            let a = base[i], b = base[(i + 1) % 4]
            let n = simd_cross(b - a, apex - a)
            m.indices += [m.add(a, n), m.add(b, n), m.add(apex, n)]
        }
        let down = SIMD3<Float>(0, -1, 0)
        let v = base.map { m.add($0, down) }
        m.quad(v[3], v[2], v[1], v[0])
        return m
    }

    /// A ring lying flat (in x and z), its tube `tube` of the ring's width; with `arc` under 360 only that much of it,
    /// from +x toward -z, with closed ends.
    public static func torus(tube: Float, arc: Float, tubeSegments: Int = 14) -> HologramMesh {
        var m = HologramMesh()
        let rt = min(max(tube, 0.02), 0.45) / 2, big = 0.5 - rt
        let sweep = min(max(arc, 10), 360) / 180 * .pi
        let segments = max(8, Int(48 * sweep / (2 * .pi)))
        func centre(_ p: Float) -> SIMD3<Float> { SIMD3(cos(p), 0, -sin(p)) }
        for i in 0...segments {
            let p = Float(i) / Float(segments) * sweep
            let out = centre(p)
            for j in 0...tubeSegments {
                let q = Float(j) / Float(tubeSegments) * 2 * .pi
                let n = out * cos(q) + SIMD3(0, sin(q), 0)
                _ = m.add(out * big + n * rt, n, Float(i) / Float(segments), Float(j) / Float(tubeSegments))
            }
        }
        let row = UInt32(tubeSegments + 1)
        for i in 0..<UInt32(segments) {
            for j in 0..<UInt32(tubeSegments) {
                m.quad(i * row + j, i * row + j + 1, (i + 1) * row + j + 1, (i + 1) * row + j)
            }
        }
        if arc < 360 {
            for (p, sign) in [(Float(0), Float(-1)), (sweep, Float(1))] {
                let out = centre(p), tangent = SIMD3<Float>(-sin(p), 0, -cos(p)) * sign
                let mid = m.add(out * big, tangent)
                let first = UInt32(m.vertexCount)
                for j in 0...tubeSegments {
                    let q = Float(j) / Float(tubeSegments) * 2 * .pi
                    _ = m.add(out * big + (out * cos(q) + SIMD3(0, sin(q), 0)) * rt, tangent)
                }
                for j in 0..<UInt32(tubeSegments) {
                    m.indices += sign > 0 ? [mid, first + j, first + j + 1] : [mid, first + j + 1, first + j]
                }
            }
        }
        return m
    }

    /// A square facing +z, for text and the floor.
    public static func quad() -> HologramMesh {
        var m = HologramMesh()
        let n = SIMD3<Float>(0, 0, 1)
        m.quad(m.add(SIMD3(-0.5, -0.5, 0), n, 0, 1), m.add(SIMD3(0.5, -0.5, 0), n, 1, 1),
               m.add(SIMD3(0.5, 0.5, 0), n, 1, 0), m.add(SIMD3(-0.5, 0.5, 0), n, 0, 0))
        return m
    }

    /// The object's place in scene units at `time` seconds: scale, rotation (x, then y, then z), its own spin, its
    /// bob, then its orbit round the scene's middle.
    public static func modelMatrix(_ o: HologramObject, time: Float) -> simd_float4x4 {
        let r = o.rotation * (.pi / 180)
        let spin = o.spin * time * 2 * .pi
        var t = o.position
        t.y += o.bob * 0.5 * (1 - cos(time * .pi))
        let local = rotationY(spin) * rotationZ(r.z) * rotationY(r.y) * rotationX(r.x) * scale(o.size)
        return rotationY(o.orbit * time * 2 * .pi) * translation(t) * local
    }

    public static func translation(_ t: SIMD3<Float>) -> simd_float4x4 {
        simd_float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(t, 1)))
    }
    public static func scale(_ s: SIMD3<Float>) -> simd_float4x4 { simd_float4x4(diagonal: SIMD4(s, 1)) }
    public static func rotationX(_ a: Float) -> simd_float4x4 {
        simd_float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, cos(a), sin(a), 0), SIMD4(0, -sin(a), cos(a), 0), SIMD4(0, 0, 0, 1)))
    }
    public static func rotationY(_ a: Float) -> simd_float4x4 {
        simd_float4x4(columns: (SIMD4(cos(a), 0, -sin(a), 0), SIMD4(0, 1, 0, 0), SIMD4(sin(a), 0, cos(a), 0), SIMD4(0, 0, 0, 1)))
    }
    public static func rotationZ(_ a: Float) -> simd_float4x4 {
        simd_float4x4(columns: (SIMD4(cos(a), sin(a), 0, 0), SIMD4(-sin(a), cos(a), 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, 0, 0, 1)))
    }
}
