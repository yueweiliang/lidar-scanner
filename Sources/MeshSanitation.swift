import Foundation
import simd

/// Conservative mesh sanitation: exact vertex weld only (no geometric
/// displacement), removal of coincident/degenerate faces and unused vertices.
extension MeshData {
    private struct VertexKey: Hashable {
        let x: UInt32, y: UInt32, z: UInt32
        init(_ p: SIMD3<Float>) {
            x = p.x == 0 ? 0 : p.x.bitPattern
            y = p.y == 0 ? 0 : p.y.bitPattern
            z = p.z == 0 ? 0 : p.z.bitPattern
        }
    }
    private struct FaceKey: Hashable {
        let a: UInt32, b: UInt32, c: UInt32
        init(_ x: UInt32, _ y: UInt32, _ z: UInt32) {
            a = min(x, min(y,z)); c = max(x, max(y,z))
            b = x != a && x != c ? x : (y != a && y != c ? y : z)
            // All caller indices are distinct. The middle value is the
            // one which is neither the minimum nor the maximum.
        }
    }

    func sanitized() -> MeshData {
        guard isValid else { return MeshData() }
        var map = [VertexKey: UInt32]()
        // Refer to original vertices instead of allocating a second copy of XYZ and RGB.
        var source = [UInt32]()
        source.reserveCapacity(count)
        var remap = [UInt32]()
        remap.reserveCapacity(count)
        for i in 0..<count {
            let key = VertexKey(point(i))
            if let id = map[key] {
                remap.append(id)
                if let colors, colors[i*4 + 3] > colors[Int(source[Int(id)])*4 + 3] {
                    source[Int(id)] = UInt32(i)
                }
            } else {
                let id = UInt32(source.count)
                map[key] = id
                remap.append(id)
                source.append(UInt32(i))
            }
        }
        map.removeAll(keepingCapacity: false)
        var seen = Set<FaceKey>()
        // IDs are dense. One UInt32 per unique vertex suffices for compaction.
        var compact = [UInt32](repeating: UInt32.max, count: source.count)
        var result = MeshData()
        result.faces.reserveCapacity(faces.count)
        if colors != nil { result.colors = [] }
        for i in stride(from: 0, to: faces.count, by: 3) {
            let a = remap[Int(faces[i])], b = remap[Int(faces[i+1])], c = remap[Int(faces[i+2])]
            guard a != b, b != c, a != c else { continue }
            let p = point(Int(source[Int(a)]))
            let q = point(Int(source[Int(b)]))
            let r = point(Int(source[Int(c)]))
            let area2 = simd_length(simd_cross(q-p,r-p))
            guard area2.isFinite, area2 > 1e-10 else { continue }
            guard seen.insert(FaceKey(a,b,c)).inserted else { continue }
            for old in [Int(a), Int(b), Int(c)] {
                if compact[old] == UInt32.max {
                    compact[old] = UInt32(result.count)
                    let idx = Int(source[old])
                    if let colors {
                        let start = idx * 4
                        result.colors?.append(contentsOf: colors[start..<(start+4)])
                    }
                    let start = idx * 3
                    result.points.append(contentsOf: points[start..<(start+3)])
                }
                result.faces.append(compact[old])
            }
        }
        return result
    }
}
