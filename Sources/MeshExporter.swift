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
    enum Format: String, CaseIterable, Identifiable {
        case ply, obj, stl, usdz
        var id: String { rawValue }
        var filename: String { "model." + rawValue }
        var title: String {
            switch self {
            case .ply: return "PLY · 米 · 支持顶点色"
            case .obj: return "OBJ · 米 · 网格"
            case .stl: return "STL · 毫米 · 网格"
            case .usdz: return "USDZ · 米 · 三维预览"
            }
        }
    }

    static func write(_ mesh: MeshData, to folder: URL) throws {
        for format in [Format.obj, .ply, .stl] {
            _ = try export(mesh, format: format, to: folder)
        }
    }

    // Commit only the requested format; a failed/cancelled write leaves the old file intact.
    static func export(_ mesh: MeshData, format: Format, to folder: URL) throws -> URL {
        try Task.checkCancellation()
        guard mesh.isValid else { throw CocoaError(.fileWriteUnknown) }
        let fm = FileManager.default
        let url = folder.appendingPathComponent(format.filename)
        let temp = folder.appendingPathComponent(".export-" + UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        if format == .usdz {
            try USDZExporter.write(mesh, to: temp)
        } else {
            let writer = try Writer(temp)
            switch format {
            case .obj, .ply:
                let ply = format == .ply
                if ply {
                    let rgb = mesh.colors == nil ? "" : "property uchar red\nproperty uchar green\nproperty uchar blue\nproperty uchar color_samples\n"
                    try writer.append("ply\nformat ascii 1.0\ncomment units meters\nelement vertex \(mesh.count)\nproperty float x\nproperty float y\nproperty float z\n\(rgb)element face \(mesh.triangles)\nproperty list uchar int vertex_indices\nend_header\n")
                } else { try writer.append("# LidarStudio / meters\n") }
                for i in 0..<mesh.count {
                    if i % 4096 == 0 { try Task.checkCancellation() }
                    let p = mesh.point(i)
                    var line = ply ? "" : "v "
                    line += "\(p.x) \(p.y) \(p.z)"
                    if ply, let colors = mesh.colors {
                        let k = 4 * i
                        line += " \(colors[k]) \(colors[k+1]) \(colors[k+2]) \(colors[k+3])"
                    }
                    try writer.append(line + "\n")
                }
                for i in stride(from: 0, to: mesh.faces.count, by: 3) {
                    if i % 12288 == 0 { try Task.checkCancellation() }
                    let a = mesh.faces[i], b = mesh.faces[i+1], c = mesh.faces[i+2]
                    try writer.append(ply ? "3 \(a) \(b) \(c)\n" : "f \(a+1) \(b+1) \(c+1)\n")
                }
            case .stl:
                try writer.append(Data(repeating: 0, count: 80))
                try writer.append(word: UInt32(mesh.triangles))
                let padding = Data([0, 0])
                for i in stride(from: 0, to: mesh.faces.count, by: 3) {
                    if i % 12288 == 0 { try Task.checkCancellation() }
                    let p = mesh.point(Int(mesh.faces[i]))
                    let q = mesh.point(Int(mesh.faces[i+1]))
                    let r = mesh.point(Int(mesh.faces[i+2]))
                    let cross = simd_cross(q-p,r-p)
                    let n = simd_length(cross) > 1e-10 ? simd_normalize(cross) : SIMD3<Float>.zero
                    for vector in [n, p*1000, q*1000, r*1000] {
                        for axis in 0..<3 {
                            let value = vector[axis]
                            guard value.isFinite else { throw CocoaError(.fileWriteUnknown) }
                            try writer.append(word: value.bitPattern)
                        }
                    }
                    try writer.append(padding)
                }
            case .usdz: break
            }
            try writer.finish()
        }
        try Task.checkCancellation()
        if fm.fileExists(atPath: url.path) { _ = try fm.replaceItemAt(url, withItemAt: temp) }
        else { try fm.moveItem(at: temp, to: url) }
        return url
    }
}
