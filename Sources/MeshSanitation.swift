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
        var unique = MeshData()
        var remap = [UInt32](); remap.reserveCapacity(count)
        for i in 0..<count {
            let p = point(i), key = VertexKey(p)
            if let id = map[key] {
                remap.append(id)
                if colors != nil, color(at:i)[3] > unique.color(at:Int(id))[3] {
                    unique.colors?.replaceSubrange(Int(id)*4..<(Int(id)*4+4), with:color(at:i))
                }
            }
            else {
                let id = UInt32(unique.count)
                map[key] = id; remap.append(id)
                if colors != nil { unique.appendColor(color(at:i), previousCount:unique.count) }
                unique.points.append(contentsOf: [p.x,p.y,p.z])
            }
        }
        var seen = Set<FaceKey>()
        var compact = [UInt32: UInt32]()
        var result = MeshData()
        result.faces.reserveCapacity(faces.count)
        for i in stride(from: 0, to: faces.count, by: 3) {
            let a = remap[Int(faces[i])], b = remap[Int(faces[i+1])], c = remap[Int(faces[i+2])]
            guard a != b, b != c, a != c else { continue }
            let p = unique.point(Int(a)), q = unique.point(Int(b)), r = unique.point(Int(c))
            let area2 = simd_length(simd_cross(q-p,r-p))
            guard area2.isFinite, area2 > 1e-10 else { continue }
            guard seen.insert(FaceKey(a,b,c)).inserted else { continue }
            for old in [a,b,c] {
                if let id = compact[old] { result.faces.append(id) }
                else {
                    let id = UInt32(result.count), p = unique.point(Int(old))
                    compact[old] = id
                    if unique.colors != nil { result.appendColor(unique.color(at:Int(old)), previousCount:result.count) }
                    result.points.append(contentsOf: [p.x,p.y,p.z])
                    result.faces.append(id)
                }
            }
        }
        return result
    }
}
