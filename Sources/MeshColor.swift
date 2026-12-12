import ARKit
import CoreVideo
import Foundation
import simd

/// RGBA bytes use the fourth channel for sample count, not transparency.
/// A zero count means the camera has not reliably observed that vertex.
enum MeshColor {
    static let missing: [UInt8] = [107, 194, 201, 0]
    static func blend(_ old: [UInt8], _ rgb: SIMD3<UInt8>) -> [UInt8] {
        let weight = min(7, Int(old[3]))
        var result = [UInt8]()
        for i in 0..<3 {
            let total = Int(old[i]) * weight + Int(rgb[i])
            result.append(UInt8(total / (weight+1)))
        }
        result.append(UInt8(weight+1))
        return result
    }
    static func interpolate(_ a: [UInt8], _ b: [UInt8], _ f: Float) -> [UInt8] {
        if f <= 0 { return a }; if f >= 1 { return b }
        guard a[3] > 0, b[3] > 0 else { return missing }
        var result = [UInt8]()
        for i in 0..<3 {
            let from = Float(a[i])
            let to = Float(b[i])
            let value = from + (to-from)*f
            result.append(UInt8(clamping: Int(value.rounded())))
        }
        result.append(min(a[3], b[3]))
        return result
    }
    static func rgb(y: UInt8, cb: UInt8, cr: UInt8, fullRange: Bool, bt709: Bool) -> SIMD3<UInt8> {
        let yy = fullRange ? Float(y) : (Float(y)-16)*255/219
        let scale: Float = fullRange ? 1 : 255/224
        let u = (Float(cb)-128)*scale, v = (Float(cr)-128)*scale
        let r = yy+(bt709 ? 1.5748 : 1.402)*v
        let g = yy-(bt709 ? 0.187324 : 0.344136)*u-(bt709 ? 0.468124 : 0.714136)*v
        let b = yy+(bt709 ? 1.8556 : 1.772)*u
        func byte(_ f: Float) -> UInt8 { UInt8(clamping: Int(f.rounded())) }
        return SIMD3(byte(r),byte(g),byte(b))
    }

    // Mesh winding may vary; reject grazing angles using the absolute cosine.
    static func acceptsView(normal: SIMD3<Float>, towardCamera: SIMD3<Float>) -> Bool {
        let n = simd_length(normal), v = simd_length(towardCamera)
        guard n.isFinite, v.isFinite, n > 1e-8, v > 1e-6 else { return false }
        let cosine = abs(simd_dot(normal / n, towardCamera / v))
        return cosine.isFinite && cosine >= 0.5
    }
    static func vertexNormals(_ mesh: MeshData) -> [SIMD3<Float>] {
        var normals = Array(repeating: SIMD3<Float>.zero, count: mesh.count)
        for i in stride(from: 0, to: mesh.triangles * 3, by: 3) {
            let a = Int(mesh.faces[i]), b = Int(mesh.faces[i+1]), c = Int(mesh.faces[i+2])
            guard a < mesh.count, b < mesh.count, c < mesh.count else { continue }
            let n = simd_cross(mesh.point(b)-mesh.point(a), mesh.point(c)-mesh.point(a))
            normals[a] += n; normals[b] += n; normals[c] += n
        }
        return normals
    }

    /// Projects each mesh vertex into the actual native camera image and rejects
    /// samples without matching medium/high-confidence LiDAR depth.
    /// A prior sample is retained only if that indexed world vertex remains close.
    static func capture(_ mesh: inout MeshData, frame: ARFrame, previous: MeshData?) {
        guard case .normal = frame.camera.trackingState,
              let depth = frame.sceneDepth else { return }
        let image = frame.capturedImage, depthMap = depth.depthMap
        let confidence = depth.confidenceMap
        let format = CVPixelBufferGetPixelFormatType(image)
        guard format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
              format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
              CVPixelBufferGetPlaneCount(image) == 2,
              CVPixelBufferGetPixelFormatType(depthMap) == kCVPixelFormatType_DepthFloat32,
              let confidence,
              CVPixelBufferGetPixelFormatType(confidence) == kCVPixelFormatType_OneComponent8 else { return }
        guard CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard CVPixelBufferLockBaseAddress(depthMap, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }
        guard CVPixelBufferLockBaseAddress(confidence, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(confidence, .readOnly) }
        guard let yBase = CVPixelBufferGetBaseAddressOfPlane(image,0),
              let uvBase = CVPixelBufferGetBaseAddressOfPlane(image,1),
              let dBase = CVPixelBufferGetBaseAddress(depthMap),
              let cBase = CVPixelBufferGetBaseAddress(confidence) else { return }
        let width = CVPixelBufferGetWidthOfPlane(image,0), height = CVPixelBufferGetHeightOfPlane(image,0)
        let uw = CVPixelBufferGetWidthOfPlane(image,1), uh = CVPixelBufferGetHeightOfPlane(image,1)
        let dw = CVPixelBufferGetWidth(depthMap), dh = CVPixelBufferGetHeight(depthMap)
        guard width > 0, height > 0, dw > 0, dh > 0, uw > 0, uh > 0,
              CVPixelBufferGetWidth(confidence) == dw, CVPixelBufferGetHeight(confidence) == dh else { return }
        let ys = CVPixelBufferGetBytesPerRowOfPlane(image,0), us = CVPixelBufferGetBytesPerRowOfPlane(image,1)
        let ds = CVPixelBufferGetBytesPerRow(depthMap), cs = CVPixelBufferGetBytesPerRow(confidence)
        let worldToCamera = simd_inverse(frame.camera.transform)
        let k = frame.camera.intrinsics
        let sx = Float(width)/Float(frame.camera.imageResolution.width)
        let sy = Float(height)/Float(frame.camera.imageResolution.height)
        let matrix = CVBufferCopyAttachment(image, kCVImageBufferYCbCrMatrixKey, nil)
        let bt709 = matrix.map { CFEqual($0, kCVImageBufferYCbCrMatrix_ITU_R_709_2) } ?? false
        let normals = vertexNormals(mesh)
        let camera = frame.camera.transform.columns.3
        let cameraPosition = SIMD3<Float>(camera.x, camera.y, camera.z)
        var colors = [UInt8](); colors.reserveCapacity(mesh.count*4)
        for i in 0..<mesh.count {
            let p = mesh.point(i)
            var prior = missing
            if let previous, i < previous.count, simd_distance(p, previous.point(i)) <= 0.015 {
                prior = previous.color(at: i)
            }
            guard acceptsView(normal: normals[i], towardCamera: cameraPosition - p) else {
                colors += prior; continue
            }
            let q = worldToCamera * SIMD4<Float>(p.x,p.y,p.z,1)
            let z = -q.z
            guard z.isFinite, z > 0.15, z < 5 else { colors += prior; continue }
            let x = (k.columns.0.x*q.x/z+k.columns.2.x)*sx
            let y = (k.columns.1.y*(-q.y)/z+k.columns.2.y)*sy
            guard x.isFinite, y.isFinite, x >= 0, y >= 0, x < Float(width), y < Float(height) else { colors += prior; continue }
            let ix = Int(x), iy = Int(y)
            let dx = min(dw-1, ix*dw/width), dy = min(dh-1, iy*dh/height)
            let measured = dBase.loadUnaligned(fromByteOffset: dy*ds+dx*4, as: Float.self)
            let quality = cBase.load(fromByteOffset: dy*cs+dx, as: UInt8.self)
            guard quality >= 1, measured.isFinite, measured > 0,
                  abs(measured-z) <= 0.045+0.015*z else { colors += prior; continue }
            let luma = yBase.load(fromByteOffset: iy*ys+ix, as: UInt8.self)
            let ux = min(uw-1, ix*uw/width), uy = min(uh-1, iy*uh/height)
            let cb = uvBase.load(fromByteOffset: uy*us+ux*2, as: UInt8.self)
            let cr = uvBase.load(fromByteOffset: uy*us+ux*2+1, as: UInt8.self)
            colors += blend(prior,rgb(y:luma,cb:cb,cr:cr,fullRange:format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,bt709:bt709))
        }
        mesh.colors = colors
    }
}
