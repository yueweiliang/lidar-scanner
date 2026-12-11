import Foundation
import simd

/// Clips the actual triangles against six axis-aligned planes in world meters.
/// Creates open cut boundaries; this is deliberately not a watertight solid operation.
struct MeshCropBox {
    let lower: SIMD3<Float>
    let upper: SIMD3<Float>

    var valid: Bool {
        (0..<3).allSatisfy { lower[$0].isFinite && upper[$0].isFinite && lower[$0] <= upper[$0] }
    }

    static func bounds(of mesh: MeshData) -> MeshCropBox? {
        guard mesh.isValid else { return nil }
        var lo = mesh.point(0), hi = lo
        for i in 1..<mesh.count {
            let p = mesh.point(i)
            lo = simd_min(lo,p); hi = simd_max(hi,p)
        }
        return MeshCropBox(lower: lo, upper: hi)
    }

    func clip(_ mesh: MeshData) throws -> MeshData {
        guard valid, mesh.isValid else { throw CropError.invalid }
        var out = MeshData()
        out.points.reserveCapacity(min(mesh.points.count, 300_000))
        out.faces.reserveCapacity(min(mesh.faces.count, 300_000))
        func inside(_ p: SIMD3<Float>) -> Bool {
            (0..<3).allSatisfy { p[$0] >= lower[$0] && p[$0] <= upper[$0] }
        }
        struct Vertex {
            var p: SIMD3<Float>
            var color: [UInt8]
        }
        func plane(_ poly: [Vertex], axis: Int, limit: Float, keepAbove: Bool) -> [Vertex] {
            guard var a = poly.last else { return [] }
            var result = [Vertex]()
            func dist(_ p: SIMD3<Float>) -> Float { keepAbove ? p[axis]-limit : limit-p[axis] }
            var da = dist(a.p)
            for b in poly {
                let db = dist(b.p)
                if (da >= 0) != (db >= 0) {
                    let f = da / (da-db)
                    var p = a.p + (b.p-a.p)*f
                    p[axis] = limit
                    result.append(Vertex(p:p,color:MeshColor.interpolate(a.color,b.color,f)))
                }
                if db >= 0 { result.append(b) }
                a = b; da = db
            }
            return result
        }
        for i in stride(from: 0, to: mesh.faces.count, by: 3) {
            if i % 3072 == 0 { try Task.checkCancellation() }
            let ia = Int(mesh.faces[i])
            let ib = Int(mesh.faces[i+1])
            let ic = Int(mesh.faces[i+2])
            let a = mesh.point(ia)
            let b = mesh.point(ib)
            let c = mesh.point(ic)
            let va = Vertex(p: a, color: mesh.color(at: ia))
            let vb = Vertex(p: b, color: mesh.color(at: ib))
            let vc = Vertex(p: c, color: mesh.color(at: ic))
            var poly = [va, vb, vc]
            if !poly.allSatisfy({ inside($0.p) }) {
                let triangleMin: SIMD3<Float> = simd_min(a, simd_min(b, c))
                let triangleMax: SIMD3<Float> = simd_max(a, simd_max(b, c))
                var outside = false
                for axis in 0..<3 {
                    if triangleMax[axis] < lower[axis] || triangleMin[axis] > upper[axis] {
                        outside = true
                        break
                    }
                }
                if outside { continue }
                for axis in 0..<3 {
                    poly = plane(poly, axis: axis, limit: lower[axis], keepAbove: true)
                    poly = plane(poly, axis: axis, limit: upper[axis], keepAbove: false)
                    if poly.count < 3 { break }
                }
            }
            guard poly.count >= 3 else { continue }
            for j in 1..<(poly.count-1) {
                let p = poly[0], q = poly[j], r = poly[j+1]
                let edge1: SIMD3<Float> = q.p - p.p
                let edge2: SIMD3<Float> = r.p - p.p
                let area2 = simd_length(simd_cross(edge1, edge2))
                guard area2.isFinite, area2 > 1e-10 else { continue }
                guard out.count <= MeshArchive.maxVertices-3,
                      out.faces.count <= MeshArchive.maxIndices-3 else { throw CropError.tooLarge }
                let base = UInt32(out.count)
                for v in [p,q,r] {
                    if mesh.colors != nil { out.appendColor(v.color, previousCount:out.count) }
                    out.points += [v.p.x,v.p.y,v.p.z]
                }
                out.faces += [base,base+1,base+2]
            }
        }
        if out.triangles == 0 { throw CropError.empty }
        return out.sanitized()
    }

    enum CropError: LocalizedError {
        case invalid, empty, tooLarge
        var errorDescription: String? {
            switch self {
            case .invalid: return "裁剪范围或原模型无效。"
            case .empty: return "裁剪范围内没有三角面，请扩大范围。"
            case .tooLarge: return "裁剪结果超出模型安全容量，请缩小裁剪范围。"
            }
        }
    }
}
