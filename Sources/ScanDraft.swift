import Foundation
import simd

struct ScanDraft: Identifiable {
    var id: UUID { info.id }
    struct Info: Codable {
        let version: Int
        let id: UUID
        let mode: ScanModeRaw
        let center: SIMD3<Float>?
        let radius: Float
        let date: Date
    }
    let info: Info
    let chunks: [MeshData]

    enum Failure: LocalizedError {
        case invalid, empty, tooLarge
        var errorDescription: String? {
            switch self {
            case .invalid: return "草稿格式无效，文件仍保留在本机。"
            case .empty: return "当前范围没有完整三角面。请扩大半径或查看全部网格。"
            case .tooLarge: return "网格超过存储上限，请缩小裁剪范围。"
            }
        }
    }

    func merged(center: SIMD3<Float>?, radius: Float) throws -> MeshData {
        var output = MeshData()
        if center == nil {
            let vertices = chunks.reduce(0) { $0 + $1.count }
            let indices = chunks.reduce(0) { $0 + $1.faces.count }
            guard vertices <= MeshArchive.maxVertices, indices <= MeshArchive.maxIndices else { throw Failure.tooLarge }
            output.points.reserveCapacity(vertices * 3)
            output.faces.reserveCapacity(indices)
        }
        for chunk in chunks {
            try Task.checkCancellation()
            guard chunk.isValid else { throw Failure.invalid }
            output.append(chunk, center: center, radius: radius)
        }
        return output
    }

    func preview(cropped: Bool, radius: Float) throws -> MeshData {
        if cropped && (info.center == nil || info.mode != .object) { throw Failure.invalid }
        let raw = try merged(center: cropped ? info.center : nil, radius: radius)
        try Task.checkCancellation()
        let result = raw.sanitized()
        guard result.triangles > 0 else { throw Failure.empty }
        return result
    }
}

// Single writer. A partial write can never replace the previous checkpoint.
// Keep the raw geometry locally so the crop can still be changed after relaunch.
struct DraftStore {
    static let local = DraftStore(directory: FileManager.default.urls(
        for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Capture", isDirectory: true))
    static let queue = DispatchQueue(label: "studio.draft.disk", qos: .utility)
    let directory: URL
    var url: URL { directory.appendingPathComponent("current.draft") }

    func write(_ draft: ScanDraft) throws {
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try folder.setResourceValues(options)
        let mesh = try draft.merged(center: nil, radius: draft.info.radius)
        let archive = try MeshArchive.encode(mesh)
        var data = try JSONEncoder().encode(draft.info)
        guard data.count <= 2048 else { throw ScanDraft.Failure.invalid }
        data.append(10)
        data.append(archive)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
    }

    func read() throws -> ScanDraft? {
        let size: Int
        do { size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return nil }
        guard size > 16, size <= MeshArchive.maxBytes + 2049 else { throw ScanDraft.Failure.invalid }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard let end = data.prefix(2049).firstIndex(of: 10) else { throw ScanDraft.Failure.invalid }
        let info = try JSONDecoder().decode(ScanDraft.Info.self, from: data.prefix(end))
        guard info.version == 1, (0.15...2.0).contains(info.radius),
              info.mode == .object || info.center == nil else { throw ScanDraft.Failure.invalid }
        if let p = info.center, !p.x.isFinite || !p.y.isFinite || !p.z.isFinite { throw ScanDraft.Failure.invalid }
        let mesh = try MeshArchive.decode(data.subdata(in: (end + 1)..<data.count))
        return ScanDraft(info: info, chunks: [mesh])
    }

    func remove() throws {
        do { try FileManager.default.removeItem(at: url) }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { return }
    }
}
