import Foundation
import simd

enum MeshMeasurement {
    static func height(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        abs(b.y - a.y)
    }
    static func angle(_ a: SIMD3<Float>, _ vertex: SIMD3<Float>, _ b: SIMD3<Float>) -> Float? {
        let u = a - vertex
        let v = b - vertex
        let lu = simd_length(u)
        let lv = simd_length(v)
        guard lu.isFinite, lv.isFinite, lu >= 0.001, lv >= 0.001 else { return nil }
        let cosine = simd_dot(u / lu, v / lv)
        guard cosine.isFinite else { return nil }
        return acos(max(-1, min(1, cosine))) * 180 / Float.pi
    }
}
