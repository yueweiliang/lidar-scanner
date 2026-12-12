import Foundation
import simd

// The overlay and the stored crop use the same three-vertices-inside rule.
// Keep original anchors for re-selection, table detection and draft recovery.
enum ObjectFocus {
    static func overlay(_ chunks: [MeshData], center: SIMD3<Float>, radius: Float) -> MeshData {
        var output = MeshData()
        let limit = radius * radius
        for part in chunks {
            // Only consume validated scanner chunks. Most anchors are entirely
            // outside the sphere, so reject those in a single pass.
            var inside = [Bool](repeating: false, count: part.count)
            var hits = 0
            for i in 0..<part.count {
                if simd_distance_squared(part.point(i),center) <= limit {
                    inside[i] = true
                    hits += 1
                }
            }
            if hits < 3 { continue }
            var ids = [UInt32](repeating: .max, count: part.count)
            for i in stride(from: 0, to: part.faces.count, by: 3) {
                let a = Int(part.faces[i]), b = Int(part.faces[i+1]), c = Int(part.faces[i+2])
                guard inside[a], inside[b], inside[c] else { continue }
                for old in [a,b,c] {
                    if ids[old] == .max {
                        ids[old] = UInt32(output.count)
                        let base = old*3
                        output.points.append(contentsOf: part.points[base..<(base+3)])
                    }
                    output.faces.append(ids[old])
                }
            }
        }
        return output
    }
}
