import Foundation
import simd

/// Exports in bounded chunks rather than holding entire OBJ/PLY/STL strings
/// in memory simultaneously. Caller publishes the staging folder atomically.
enum MeshExporter {
    private final class Writer {
        private let handle: FileHandle
        private var buffer = Data()
        private let limit = 256 * 1024
        init(_ url: URL) throws {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            handle = try FileHandle(forWritingTo: url)
            buffer.reserveCapacity(limit + 256)
        }
        deinit { try? handle.close() }
        func append(_ text: String) throws {
            buffer.append(contentsOf: text.utf8)
            try flushIfNeeded()
        }
        func append(_ bytes: Data) throws {
            buffer.append(bytes)
            try flushIfNeeded()
        }
        func append(word: UInt32) throws {
            var le = word.littleEndian
            withUnsafeBytes(of: &le) { buffer.append(contentsOf: $0) }
            try flushIfNeeded()
        }
        private func flushIfNeeded() throws {
            if buffer.count >= limit { try flush() }
        }
        private func flush() throws {
            guard !buffer.isEmpty else { return }
            try handle.write(contentsOf: buffer)
            buffer.removeAll(keepingCapacity: true)
        }
        func finish() throws {
            try flush()
            try handle.synchronize()
            try handle.close()
        }
    }
    static func write(_ mesh: MeshData, to folder: URL) throws {
        guard mesh.isValid else { throw CocoaError(.fileWriteUnknown) }
        let obj = try Writer(folder.appendingPathComponent("model.obj"))
        let ply = try Writer(folder.appendingPathComponent("model.ply"))
        let stl = try Writer(folder.appendingPathComponent("model.stl"))
        try obj.append("# LidarStudio / meters\n")
        try ply.append("ply\nformat ascii 1.0\ncomment units meters\nelement vertex \(mesh.count)\nproperty float x\nproperty float y\nproperty float z\n\(mesh.colors == nil ? "" : "property uchar red\nproperty uchar green\nproperty uchar blue\nproperty uchar color_samples\n")element face \(mesh.triangles)\nproperty list uchar int vertex_indices\nend_header\n")
        try stl.append(Data(repeating: 0, count: 80))
        try stl.append(word: UInt32(mesh.triangles))
        for i in 0..<mesh.count {
            let p = mesh.point(i), line = "\(p.x) \(p.y) \(p.z)\n"
            try obj.append("v " + line)
            if mesh.colors != nil {
                let c = mesh.color(at:i)
                try ply.append("\(p.x) \(p.y) \(p.z) \(c[0]) \(c[1]) \(c[2]) \(c[3])\n")
            } else { try ply.append(line) }
        }
        for i in stride(from: 0, to: mesh.faces.count, by: 3) {
            let a = mesh.faces[i], b = mesh.faces[i+1], c = mesh.faces[i+2]
            try obj.append("f \(a+1) \(b+1) \(c+1)\n")
            try ply.append("3 \(a) \(b) \(c)\n")
            let p = mesh.point(Int(a)), q = mesh.point(Int(b)), r = mesh.point(Int(c))
            let cross = simd_cross(q-p,r-p)
            let n = simd_length(cross) > 1e-10 ? simd_normalize(cross) : SIMD3<Float>.zero
            // Binary STL has no unit field; the agreed convention is mm.
            for value in [n.x,n.y,n.z,p.x*1000,p.y*1000,p.z*1000,q.x*1000,q.y*1000,q.z*1000,r.x*1000,r.y*1000,r.z*1000] {
                guard value.isFinite else { throw CocoaError(.fileWriteUnknown) }
                try stl.append(word: value.bitPattern)
            }
            try stl.append(Data([0,0]))
        }
        try obj.finish(); try ply.finish(); try stl.finish()
    }
}
