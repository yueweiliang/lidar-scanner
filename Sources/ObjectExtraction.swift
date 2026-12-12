import Foundation
import simd

/// Operates on the gravity-aligned, sanitized radius crop. Filtering never
/// modifies the input coordinates, winding or camera sample counts.
enum ObjectExtraction {
    struct Result {
        let mesh: MeshData
        let supportHeight: Float?
        let removedFaces: Int
    }
    enum Failure: LocalizedError {
        case invalid, noSurface, flatSelection, wrongHeight
        var errorDescription: String? {
            switch self {
            case .flatSelection: return "选中区域几乎是平面。请从侧面补扫，或在“全部”中点物体侧面。"
            case .wrongHeight: return "桌面应低于物体选点至少 1.5 厘米。请重新点选。"
            case .invalid: return "网格或选点超出有效范围。"
            case .noSurface: return "选点附近没有可保留的表面。请重新选点，或改用半径裁剪。"
            }
        }
    }

    // Multiple anchors can fragment one object. Only use proximity for
    // connectivity; do not snap coordinates or average colors across seams.
    private struct Components {
        var parent: [Int32]
        init(_ count: Int) { parent = Array(repeating: -1, count: count) }

        mutating func root(_ index: Int) -> Int {
            var i = index
            while parent[i] >= 0 {
                let next = Int(parent[i])
                if parent[next] >= 0 { parent[i] = parent[next] }
                i = next
            }
            return i
        }

        mutating func join(_ a: Int, _ b: Int) {
            var lhs = root(a)
            var rhs = root(b)
            guard lhs != rhs else { return }
            if parent[lhs] > parent[rhs] { swap(&lhs, &rhs) }
            parent[lhs] += parent[rhs]
            parent[rhs] = Int32(lhs)
        }

        mutating func bridge(_ mesh: MeshData, gap: Float, origin: SIMD3<Float>) throws {
            guard gap > 0 else { return }
            typealias Cell = SIMD3<Int32>
            var buckets: [Cell: Int] = [:]
            var next = [Int32](repeating: -1, count: mesh.count)
            let gapSquared = gap * gap
            for i in 0..<mesh.count {
                if i % 2048 == 0 { try Task.checkCancellation() }
                let p = mesh.point(i)
                let scaled = (p - origin) / gap
                guard abs(scaled.x) < 1e8, abs(scaled.y) < 1e8, abs(scaled.z) < 1e8 else { throw Failure.invalid }
                let cell = Cell(Int32(floor(scaled.x)), Int32(floor(scaled.y)), Int32(floor(scaled.z)))
                for x: Int32 in -1...1 {
                    for y: Int32 in -1...1 {
                        for z: Int32 in -1...1 {
                            let neighbor = cell &+ Cell(x, y, z)
                            var j = buckets[neighbor] ?? -1
                            while j >= 0 {
                                if j % 2048 == 0 { try Task.checkCancellation() }
                                if simd_distance_squared(p, mesh.point(j)) <= gapSquared { join(i, j) }
                                j = Int(next[j])
                            }
                        }
                    }
                }
                next[i] = Int32(buckets[cell] ?? -1)
                buckets[cell] = i
            }
        }
    }

    private struct PlaneEvidence {
        var area: Float = 0
        var weightedY: Float = 0
        var sides: UInt8 = 0

        mutating func observe(_ p: SIMD3<Float>, reach: Float) {
            if p.x < -reach { sides |= 1 }
            if p.x > reach { sides |= 2 }
            if p.z < -reach { sides |= 4 }
            if p.z > reach { sides |= 8 }
        }
    }

    // Require a broad horizontal patch below the selected surface. Two
    // overlapping height grids reduce sensitivity to a bin boundary.
    private static func support(_ chunks: [MeshData], seed: SIMD3<Float>, radius: Float) throws -> Float? {
        var evidence: [Int: PlaneEvidence] = [:]
        let reach = radius * 0.28
        let reachLimit = min(2.0, max(0.30, radius * 1.5))
        for mesh in chunks {
            guard mesh.isValid else { throw Failure.invalid }
            for i in stride(from: 0, to: mesh.faces.count, by: 3) {
                if i % 12288 == 0 { try Task.checkCancellation() }
                let a = mesh.point(Int(mesh.faces[i])) - seed
                let b = mesh.point(Int(mesh.faces[i+1])) - seed
                let c = mesh.point(Int(mesh.faces[i+2])) - seed
                // Keep the context local even if a large room is being edited.
                let minX = min(a.x, min(b.x, c.x)), maxX = max(a.x, max(b.x, c.x))
                let minZ = min(a.z, min(b.z, c.z)), maxZ = max(a.z, max(b.z, c.z))
                guard minX <= reachLimit, maxX >= -reachLimit,
                      minZ <= reachLimit, maxZ >= -reachLimit else { continue }
                let normal = simd_cross(b-a, c-a)
                let projection = abs(normal.y)
                guard projection > 0, projection >= 0.975 * simd_length(normal) else { continue }
                let h = (a.y + b.y + c.y) / 3
                guard h <= -0.025, h >= -radius,
                      max(a.y, max(b.y,c.y)) - min(a.y, min(b.y,c.y)) < 0.024 else { continue }
                let area = projection * 0.5
                for shift in 0...1 {
                    let bin = 2 * Int(floor(h / 0.016 + Float(shift) * 0.5)) + shift
                    var e = evidence[bin, default: PlaneEvidence()]
                    e.area += area
                    e.weightedY += h * area
                    e.observe(a, reach: reach)
                    e.observe(b, reach: reach)
                    e.observe(c, reach: reach)
                    evidence[bin] = e
                }
            }
        }
        var best: PlaneEvidence?
        for key in evidence.keys.sorted() {
            guard let e = evidence[key], e.sides == 15, e.area >= radius * radius * 0.18 else { continue }
            if e.area > (best?.area ?? 0) { best = e }
        }
        guard let best else { return nil }
        return seed.y + best.weightedY / best.area
    }

    // Distance to the entire triangle, not just its vertices. A tap can be
    // near the middle of a large face with unrelated small fragments nearby.
    static func distanceSquared(_ p: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> Float {
        func segment(_ u: SIMD3<Float>, _ v: SIMD3<Float>) -> Float {
            let edge = v-u
            let length = simd_length_squared(edge)
            guard length > 0 else { return simd_distance_squared(p,u) }
            let t = min(1, max(0, simd_dot(p-u,edge)/length))
            return simd_distance_squared(p,u+edge*t)
        }
        let normal = simd_cross(b-a,c-a)
        let norm2 = simd_length_squared(normal)
        if norm2 > 0,
           simd_dot(simd_cross(b-a,p-a),normal) >= 0,
           simd_dot(simd_cross(c-b,p-b),normal) >= 0,
           simd_dot(simd_cross(a-c,p-c),normal) >= 0 {
            let d = simd_dot(p-a,normal)
            return d*d/norm2
        }
        return min(segment(a,b), min(segment(b,c),segment(c,a)))
    }

    static func extract(_ crop: MeshData, seed: SIMD3<Float>, radius: Float,
                        removeSupport: Bool, gap: Float, context: [MeshData]? = nil,
                        manualTable: Float? = nil) throws -> Result {
        try Task.checkCancellation()
        guard crop.isValid, crop.count <= MeshArchive.maxVertices,
              crop.faces.count <= MeshArchive.maxIndices,
              (0.15...2.0).contains(radius), gap == 0 || (0.001...0.02).contains(gap),
              seed.x.isFinite, seed.y.isFinite, seed.z.isFinite else { throw Failure.invalid }
        let height: Float?
        if !removeSupport {
            height = nil
        } else if let manualTable {
            guard manualTable.isFinite, seed.y - manualTable >= 0.015 else { throw Failure.wrongHeight }
            height = manualTable
        } else {
            // A tight sphere can discard the large triangles that identify a desk.
            height = try support(context ?? [crop], seed: seed, radius: radius)
        }
        var mesh = crop
        if let height {
            // Slice crossing triangles at the support boundary. Simply dropping
            // triangles by centroid can leave the table attached to the object.
            guard var bounds = MeshCropBox.bounds(of: crop) else { throw Failure.invalid }
            var low = bounds.lower
            low.y = max(low.y, height + 0.008)
            bounds = MeshCropBox(lower: low, upper: bounds.upper)
            guard bounds.valid else { throw Failure.noSurface }
            mesh = try bounds.clip(crop)
        }
        if removeSupport && radius <= 0.30 && mesh.dimensions.y < 0.012 {
            throw Failure.flatSelection
        }
        var groups = Components(mesh.count)
        var selected = -1
        var nearest = Float.infinity
        for i in stride(from: 0, to: mesh.faces.count, by: 3) {
            if i % 12288 == 0 { try Task.checkCancellation() }
            let a = Int(mesh.faces[i]), b = Int(mesh.faces[i+1]), c = Int(mesh.faces[i+2])
            groups.join(a,b)
            groups.join(b,c)
            let d = distanceSquared(seed,mesh.point(a),mesh.point(b),mesh.point(c))
            if d < nearest { nearest = d; selected = a }
        }
        let limit = min(Float(0.06), radius * 0.20)
        guard selected >= 0, nearest <= limit*limit else { throw Failure.noSurface }
        let initialRoot = groups.root(selected)
        if -Int(groups.parent[initialRoot]) == mesh.count {
            return Result(mesh: mesh, supportHeight: height, removedFaces: 0)
        }
        try groups.bridge(mesh, gap: gap, origin: seed)
        let target = groups.root(selected)
        var remap = [UInt32](repeating: .max, count: mesh.count)
        var output = MeshData()
        if mesh.colors != nil { output.colors = [] }
        for i in stride(from: 0, to: mesh.faces.count, by: 3) {
            if i % 12288 == 0 { try Task.checkCancellation() }
            guard groups.root(Int(mesh.faces[i])) == target else { continue }
            for j in i..<(i+3) {
                let old = Int(mesh.faces[j])
                if remap[old] == UInt32.max {
                    remap[old] = UInt32(output.count)
                    let start = old * 3
                    output.points.append(contentsOf: mesh.points[start..<(start+3)])
                    if let colors = mesh.colors {
                        let offset = old * 4
                        output.colors?.append(contentsOf: colors[offset..<(offset+4)])
                    }
                }
                output.faces.append(remap[old])
            }
        }
        guard output.isValid else { throw Failure.noSurface }
        if removeSupport && radius <= 0.30 && output.dimensions.y < 0.012 {
            throw Failure.flatSelection
        }
        return Result(mesh: output, supportHeight: height, removedFaces: mesh.triangles - output.triangles)
    }
}
