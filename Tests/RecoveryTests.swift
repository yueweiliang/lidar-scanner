import XCTest
import simd
@testable import LidarStudio

final class RecoveryTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var store: DraftStore { DraftStore(directory: folder) }
    private var sample: ScanDraft {
        let inside = MeshData(points: [0,0,0, 0.2,0,0, 0,0.3,0], faces: [0,1,2],
                              colors: [255,0,0,2, 0,255,0,3, 0,0,255,4])
        let outside = MeshData(points: [1,0,0, 1.2,0,0, 1,0.3,0], faces: [0,1,2])
        let info = ScanDraft.Info(version: 1, id: UUID(), mode: .object, center: .zero, radius: 0.5, date: Date())
        return ScanDraft(info: info, chunks: [inside, outside])
    }
    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    func testRestoreRecropAndDiscard() throws {
        let source = sample
        XCTAssertNil(try store.read())
        try store.write(source)
        let restored = try XCTUnwrap(store.read())
        XCTAssertEqual(restored.info.id, source.id)
        XCTAssertEqual(restored.info.mode, .object)
        XCTAssertEqual(restored.info.radius, 0.5)
        XCTAssertEqual(restored.info.center, SIMD3<Float>.zero)
        let cut = try restored.preview(cropped: true, radius: 0.5)
        XCTAssertEqual(cut.colors, source.chunks[0].colors)
        XCTAssertEqual(cut.triangles, 1)
        let full = try restored.preview(cropped: false, radius: 0.5)
        XCTAssertEqual(full.triangles, 2)
        XCTAssertEqual(full.colorCoverage, 0.5)
        XCTAssertEqual(try restored.preview(cropped: true, radius: 1.5).faces, full.faces)
        XCTAssertThrowsError(try restored.preview(cropped: true, radius: 0.15))
        try store.remove()
        try store.remove()
        XCTAssertNil(try store.read())
    }

    func testInvalidUpdatePreservesPreviousCheckpoint() throws {
        let source = sample
        try store.write(source)
        XCTAssertThrowsError(try store.write(ScanDraft(info: source.info, chunks: [MeshData()])))
        XCTAssertEqual(try store.read()?.id, source.id)
        let replacement = sample
        try store.write(replacement)
        XCTAssertEqual(try store.read()?.id, replacement.id)
        let bytes = try Data(contentsOf: store.url)
        try Data(bytes.dropLast()).write(to: store.url)
        XCTAssertThrowsError(try store.read())
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.url.path))
    }

    func testMixedColorsInEitherOrder() throws {
        let source = sample
        var result = source.chunks[1]
        result.append(source.chunks[0], center: nil, radius: 1)
        XCTAssertTrue(result.isValid)
        XCTAssertEqual(result.color(at: 0), MeshColor.missing)
        XCTAssertEqual(result.color(at: 3), [255,0,0,2])
        XCTAssertEqual(result.faces, [0,1,2,3,4,5])
    }

    func testExportOnlyRequestedFormatAndPreservePreviousFile() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let mesh = sample.chunks[0]
        let url = try MeshExporter.export(mesh, format: .ply, to: folder)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["model.ply"])
        let ply = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(ply.contains("property uchar color_samples"))
        XCTAssertTrue(ply.contains("255 0 0 2\n"))
        XCTAssertTrue(ply.hasSuffix("3 0 1 2\n"))
        _ = try MeshExporter.export(mesh, format: .ply, to: folder)
        XCTAssertThrowsError(try MeshExporter.export(MeshData(), format: .ply, to: folder))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), ply)
        let package = try MeshExporter.export(mesh, format: .usdz, to: folder)
        XCTAssertEqual(Array(try Data(contentsOf: package).prefix(4)), [80,75,3,4])
    }

    func testSTLWriteFailureRollsBack() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var mesh = sample.chunks[0]
        let url = try MeshExporter.export(mesh, format: .stl, to: folder)
        let original = try Data(contentsOf: url)
        mesh.points[0] = Float.greatestFiniteMagnitude
        XCTAssertThrowsError(try MeshExporter.export(mesh, format: .stl, to: folder))
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["model.stl"])
    }

    func testWeldingKeepsBestColorAndOriginalTriangleOrder() throws {
        var mesh = sample.chunks[0]
        mesh.points += [0,-0.0,0, 2,2,2]
        mesh.colors?.append(contentsOf: [10,20,30,7, 0,0,0,0])
        mesh.faces += [3,2,1]
        let cleaned = mesh.sanitized()
        XCTAssertEqual(cleaned.count, 3)
        XCTAssertEqual(cleaned.faces, [0,1,2])
        XCTAssertEqual(cleaned.color(at: 0), [10,20,30,7])
        XCTAssertEqual(cleaned.color(at: 1), mesh.color(at: 1))
        XCTAssertEqual(cleaned.surfaceArea, sample.chunks[0].surfaceArea, accuracy: 0.00001)
        XCTAssertEqual(cleaned.sanitized().colors, cleaned.colors)
    }

    func testRecoveredDraftDoesNotReuseInterruptedStagingOrOverwriteModel() throws {
        let draft = sample
        let fm = FileManager.default
        let interrupted = ScanStore.base.appendingPathComponent(".staging-" + draft.id.uuidString)
        try fm.createDirectory(at: interrupted, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: interrupted) }
        try Data([1,2,3]).write(to: interrupted.appendingPathComponent("incomplete"))
        let model = try draft.preview(cropped: true, radius: 0.5)
        let saved = try ScanStore.save(model, mode: .object, id: draft.id)
        defer { try? fm.removeItem(at: saved.folder) }
        XCTAssertFalse(fm.fileExists(atPath: saved.folder.appendingPathComponent("incomplete").path))
        XCTAssertThrowsError(try ScanStore.save(draft.chunks[1], mode: .room, id: draft.id))
        XCTAssertEqual(try MeshArchive.read(folder: saved.folder).colors, model.colors)
    }
}
