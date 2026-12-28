import ModelIO
import SwiftUI
import UniformTypeIdentifiers
import simd

/// A 3D file the user opened (USDZ, OBJ or STL), read with Model I/O into one mesh in scene units: it fits the stage
/// (1.6 wide and deep, 0.9 tall) and stands on its floor. Each part keeps its material's base colour, else grey.
/// Textures are not read. The file is read on the phone; nothing is downloaded.
struct HologramModel: Sendable {
    struct Part: Sendable { let start: Int; let count: Int; let color: HologramColor }
    let name: String
    let mesh: HologramMesh
    let parts: [Part]

    static let maxTriangles = HologramMesh.maxTriangles
    static let types: [UTType] = [UTType.usdz, UTType(filenameExtension: "usd"), UTType(filenameExtension: "obj"),
                                  UTType(filenameExtension: "stl"), UTType.threeDContent].compactMap { $0 }

    enum LoadError: LocalizedError {
        case unreadable, empty, tooDetailed
        var errorDescription: String? {
            switch self {
            case .empty: return "The file has no shapes that can be shown."
            case .tooDetailed: return "This 3D model is too detailed to open here."
            case .unreadable: return "The file could not be read as a 3D model."
            }
        }
    }

    static func load(_ url: URL) throws -> HologramModel {
        guard MDLAsset.canImportFileExtension(url.pathExtension.lowercased()) else { throw LoadError.unreadable }
        if url.pathExtension.lowercased() == "stl", let file = try? FileHandle(forReadingFrom: url) {
            // Refused before Model I/O reads it: that alone takes hundreds of MB for a large scan.
            defer { try? file.close() }
            let head = (try? file.read(upToCount: 84)) ?? Data()
            let size = Int((try? file.seekToEnd()) ?? 0)
            if let count = HologramMesh.stlTriangles(head: head, size: size), count > maxTriangles { throw LoadError.tooDetailed }
        }
        let asset = MDLAsset(url: url)
        // STL files are mostly made with z up; the stage has y up.
        let zUp = url.pathExtension.lowercased() == "stl"
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], indices: [UInt32] = []
        var parts: [Part] = []

        func visit(_ object: MDLObject) throws {
            if let mesh = object as? MDLMesh { try add(mesh, transform: MDLTransform.globalTransform(with: object, atTime: 0)) }
            for child in object.children.objects { try visit(child) }
        }
        func add(_ mesh: MDLMesh, transform: simd_float4x4) throws {
            guard indices.count / 3 < maxTriangles else { return }
            var count = 0
            for case let sub as MDLSubmesh in mesh.submeshes ?? [] where sub.geometryType == .triangles { count += sub.indexCount / 3 }
            // One mesh past the limit is refused before its points are copied.
            guard count <= maxTriangles, mesh.vertexCount <= maxTriangles * 3 else { throw LoadError.tooDetailed }
            if mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeNormal, as: .float3) == nil {
                mesh.addNormals(withAttributeNamed: MDLVertexAttributeNormal, creaseThreshold: 0.5)
            }
            guard let pos = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributePosition, as: .float3) else { return }
            let nor = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeNormal, as: .float3)
            var m = transform
            if zUp { m = HologramMesh.rotationX(-.pi / 2) * m }
            let nm = m.normalMatrix
            let base = UInt32(positions.count)
            for i in 0..<mesh.vertexCount {
                let p = pos.dataStart.advanced(by: i * pos.stride).assumingMemoryBound(to: Float.self)
                let w = m * SIMD4(p[0], p[1], p[2], 1)
                positions.append(SIMD3(w.x, w.y, w.z))
                if let nor {
                    let n = nor.dataStart.advanced(by: i * nor.stride).assumingMemoryBound(to: Float.self)
                    let t = nm * SIMD4(n[0], n[1], n[2], 0)
                    normals.append(SIMD3(t.x, t.y, t.z))
                } else {
                    normals.append(SIMD3(0, 1, 0))
                }
            }
            for case let sub as MDLSubmesh in mesh.submeshes ?? [] where sub.geometryType == .triangles {
                let start = indices.count
                let map = sub.indexBuffer.map()
                for i in 0..<sub.indexCount {
                    let v: UInt32
                    switch sub.indexType {
                    case .uInt8: v = UInt32(map.bytes.load(fromByteOffset: i, as: UInt8.self))
                    case .uInt16: v = UInt32(map.bytes.load(fromByteOffset: i * 2, as: UInt16.self))
                    default: v = map.bytes.load(fromByteOffset: i * 4, as: UInt32.self)
                    }
                    guard Int(v) < mesh.vertexCount else { continue }
                    indices.append(base + v)
                }
                indices.removeLast((indices.count - start) % 3)   // a broken index list keeps whole triangles only
                parts.append(Part(start: start, count: indices.count - start, color: color(of: sub.material)))
                if indices.count / 3 >= maxTriangles { break }
            }
        }
        for i in 0..<asset.count { try visit(asset.object(at: i)) }
        guard !indices.isEmpty, !positions.isEmpty else { throw LoadError.empty }

        // Fit the stage: centred, on the floor.
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for p in positions where p.x.isFinite && p.y.isFinite && p.z.isFinite { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        let extent = simd_max(hi - lo, SIMD3(repeating: 1e-6))
        let s = min(1.6 / extent.x, 0.9 / extent.y, 1.6 / extent.z)
        let shift = SIMD3((lo.x + hi.x) / 2, lo.y, (lo.z + hi.z) / 2)
        var mesh = HologramMesh()
        mesh.vertices.reserveCapacity(positions.count * HologramMesh.floatsPerVertex)
        for (p, n) in zip(positions, normals) {
            let q = (p - shift) * s
            let l = simd_length(n)
            let u = l > 1e-6 ? n / l : SIMD3(0, 1, 0)
            mesh.vertices += [q.x, q.y, q.z, u.x, u.y, u.z, 0, 0]
        }
        mesh.indices = indices
        return HologramModel(name: url.deletingPathExtension().lastPathComponent, mesh: mesh, parts: parts)
    }

    private static func color(of material: MDLMaterial?) -> HologramColor {
        guard let p = material?.property(with: .baseColor) else { return HologramColor(0.72, 0.72, 0.76) }
        switch p.type {
        case .float3: return HologramColor(p.float3Value.x, p.float3Value.y, p.float3Value.z)
        case .float4: return HologramColor(p.float4Value.x, p.float4Value.y, p.float4Value.z)
        case .color:
            if let c = p.color?.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
               let k = c.components, k.count >= 3 {
                return HologramColor(Float(k[0]), Float(k[1]), Float(k[2]))
            }
            return HologramColor(0.72, 0.72, 0.76)
        default: return HologramColor(0.72, 0.72, 0.76)
        }
    }
}

/// The 3D menu beside Canvas's buttons: the built-in samples, and opening a 3D file from Files.
struct Hologram3DMenu: View {
    let onOpen: (CanvasPage) -> Void
    /// On the face: in a dark circle that takes the tap as a whole, like the layout button beside it.
    var onFace = false
    @State private var importing = false
    @State private var loading = false
    @State private var failure: String?

    var body: some View {
        Menu {
            Section("3D samples") {
                ForEach(HologramSamples.all) { sample in
                    Button {
                        if let scene = sample.scene {
                            onOpen(CanvasPage(html: "", prompt: sample.title, threeD: .scene(scene)))
                        }
                    } label: { Label(sample.title, systemImage: sample.icon) }
                }
            }
            Button { importing = true } label: { Label("Open a 3D file (USDZ, OBJ, STL)", systemImage: "folder") }
        } label: {
            Image(systemName: loading ? "hourglass" : "cube")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(TFTheme.lavender)
                .padding(onFace ? 9 : 0)
                .background(onFace ? Color.black.opacity(0.65) : .clear, in: Circle())
                .frame(width: onFace ? 44 : nil, height: onFace ? 44 : nil)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("3D")
        .fileImporter(isPresented: $importing, allowedContentTypes: HologramModel.types) { result in
            guard case .success(let url) = result else { return }
            open(url)
        }
        .alert("3D file", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    /// Copies the file out of Files first (its access is for now only), then reads it away from the main thread.
    private func open(_ picked: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Imported3D/" + UUID().uuidString)
        let copy = dir.appendingPathComponent(picked.lastPathComponent)
        let scoped = picked.startAccessingSecurityScopedResource()
        defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: picked, to: copy)
        } catch {
            failure = "The file could not be opened: \(error.localizedDescription)"
            return
        }
        loading = true
        Task.detached(priority: .userInitiated) {
            let result = Result { try HologramModel.load(copy) }
            await MainActor.run {
                loading = false
                switch result {
                case .success(let model):
                    EventLog.add("3D canvas: opened a \(copy.pathExtension) file, \(model.mesh.indices.count / 3) triangles")
                    onOpen(CanvasPage(html: "", prompt: model.name, threeD: .model(model)))
                case .failure(let error):
                    failure = error.localizedDescription
                }
            }
        }
    }
}
