import Foundation

/// Versioned binary storage. Coordinates are Float32 meters, indices UInt32,
/// both little endian. Header: magic (8), vertex count (4), index count (4).
/// Legacy JSON is read-only compatible. All incoming meshes are validated.
enum MeshArchive {
    static let magic: [UInt8] = [76, 68, 77, 69, 83, 72, 1, 0]
    static let maxVertices = 5_000_000
    static let maxIndices = 6_000_000
    static let maxBytes = 16 + maxVertices * 12 + maxIndices * 4

    private static func invalid() -> NSError {
        NSError(domain: "LidarStudio.MeshArchive", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "模型文件损坏、格式不支持或超出安全大小。"])
    }

    static func encode(_ mesh: MeshData) throws -> Data {
        guard mesh.count <= maxVertices, mesh.faces.count <= maxIndices, mesh.isValid else { throw invalid() }
        var data = Data(magic)
        data.reserveCapacity(16 + mesh.points.count * 4 + mesh.faces.count * 4)
        func add(_ n: UInt32) {
            var le = n.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        add(UInt32(mesh.count)); add(UInt32(mesh.faces.count))
        // All supported iOS devices and simulator targets use little endian.
        mesh.points.withUnsafeBytes { data.append(contentsOf: $0) }
        mesh.faces.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    static func decode(_ data: Data) throws -> MeshData {
        guard data.count >= 16, data.count <= maxBytes, data.prefix(8).elementsEqual(magic) else { throw invalid() }
        let mesh: MeshData = try data.withUnsafeBytes { raw in
            func word(_ offset: Int) -> UInt32 {
                UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
            let vertices = Int(word(8)), indices = Int(word(12))
            guard vertices > 0, vertices <= maxVertices, indices > 0,
                  indices <= maxIndices, indices % 3 == 0,
                  raw.count == 16 + vertices * 12 + indices * 4 else { throw invalid() }
            var points = [Float](); points.reserveCapacity(vertices * 3)
            var faces = [UInt32](); faces.reserveCapacity(indices)
            for offset in stride(from: 16, to: 16 + vertices * 12, by: 4) {
                points.append(Float(bitPattern: word(offset)))
            }
            for offset in stride(from: 16 + vertices * 12, to: raw.count, by: 4) {
                faces.append(word(offset))
            }
            return MeshData(points: points, faces: faces)
        }
        guard mesh.isValid else { throw invalid() }
        return mesh
    }

    static func read(folder: URL) throws -> MeshData {
        let binary = folder.appendingPathComponent("mesh.ldm")
        let fm = FileManager.default
        if fm.fileExists(atPath: binary.path) {
            let size = try binary.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size >= 16, size <= maxBytes else { throw invalid() }
            return try decode(Data(contentsOf: binary, options: .mappedIfSafe))
        }
        let legacy = folder.appendingPathComponent("mesh.json")
        let size = try legacy.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= 300_000_000 else { throw invalid() }
        let mesh = try JSONDecoder().decode(MeshData.self, from: Data(contentsOf: legacy, options: .mappedIfSafe))
        guard mesh.count <= maxVertices, mesh.faces.count <= maxIndices, mesh.isValid else { throw invalid() }
        return mesh
    }
}
