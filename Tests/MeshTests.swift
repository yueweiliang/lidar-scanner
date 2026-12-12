import XCTest
import simd
@testable import LidarStudio

final class MeshTests: XCTestCase {
    private func triangle() -> MeshData {
        MeshData(points: [0,0,0, 2,0,0, 0,3,0], faces: [0,1,2])
    }
    func testMeshValidationAndMetrics() {
        let m = triangle()
        XCTAssertTrue(m.isValid)
        XCTAssertEqual(m.count, 3)
        XCTAssertEqual(m.triangles, 1)
        XCTAssertEqual(m.surfaceArea, 3, accuracy: 0.00001)
        XCTAssertEqual(m.dimensions, SIMD3<Float>(2,3,0))
        XCTAssertFalse(MeshData(points: [0,0,0], faces: [0,1,2]).isValid)
        XCTAssertFalse(MeshData(points: [.nan,0,0,0,0,0,0,0,0], faces: [0,1,2]).isValid)
    }
    func testMergeRebasesIndices() {
        var result = MeshData()
        result.append(triangle(), center: nil, radius: 1)
        result.append(triangle(), center: nil, radius: 1)
        XCTAssertEqual(result.faces, [0,1,2,3,4,5])
        XCTAssertEqual(result.count, 6)
        XCTAssertTrue(result.isValid)
    }
    func testCropExcludesOutOfRangeTriangles() {
        var result = MeshData()
        result.append(triangle(), center: .zero, radius: 1)
        XCTAssertEqual(result.triangles, 0)
        result.append(triangle(), center: .zero, radius: 4)
        XCTAssertEqual(result.triangles, 1)
        XCTAssertTrue(result.isValid)
    }
    func testAdvancedMeasurements() throws {
        let x = SIMD3<Float>(1,0,0)
        let y = SIMD3<Float>(0,1,0)
        XCTAssertEqual(try XCTUnwrap(MeshMeasurement.angle(x,.zero,y)),90,accuracy:0.001)
        XCTAssertEqual(try XCTUnwrap(MeshMeasurement.angle(x,.zero,-x)),180,accuracy:0.001)
        XCTAssertEqual(try XCTUnwrap(MeshMeasurement.angle(x,.zero,x)),0,accuracy:0.001)
        XCTAssertNil(MeshMeasurement.angle(.zero,.zero,x))
        XCTAssertEqual(MeshMeasurement.height(SIMD3<Float>(2,3,4),SIMD3<Float>(9,1,0)),2)
    }
    func testPlanarArea() {
        let square: [SIMD3<Float>] = [.zero, SIMD3<Float>(2,0,0), SIMD3<Float>(2,3,0), SIMD3<Float>(0,3,0)]
        XCTAssertEqual(MeshData.polygonArea(square), 6, accuracy: 0.00001)
        XCTAssertEqual(MeshData.polygonArea(Array(square.reversed())), 6, accuracy: 0.00001)
        XCTAssertEqual(MeshData.polygonArea([]), 0)
    }
    func testBinaryArchiveRejectsCorruption() throws {
        let encoded = try MeshArchive.encode(triangle())
        XCTAssertEqual(encoded.count, 16 + 36 + 12)
        XCTAssertEqual(try MeshArchive.decode(encoded).points, triangle().points)
        XCTAssertThrowsError(try MeshArchive.decode(Data(encoded.dropLast())))
        var broken = encoded
        broken[0] = 0
        XCTAssertThrowsError(try MeshArchive.decode(broken))
        broken = encoded
        broken[8] = 255
        XCTAssertThrowsError(try MeshArchive.decode(broken))
        broken = encoded
        broken[broken.count - 1] = 255
        XCTAssertThrowsError(try MeshArchive.decode(broken))
        XCTAssertThrowsError(try MeshArchive.encode(MeshData()))
    }
    func testLegacyArchiveStillOpens() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try JSONEncoder().encode(triangle()).write(to: folder.appendingPathComponent("mesh.json"))
        XCTAssertEqual(try MeshArchive.read(folder: folder).faces, triangle().faces)
    }
    func testSanitizeExactDuplicateAndDegenerateFaces() {
        let m = MeshData(points: [0,0,0, 2,0,0, 0,3,0, 0,-0.0,0, 99,99,99, 1,0,0],
                         faces: [0,1,2, 3,2,1, 0,0,1, 0,5,1])
        let clean = m.sanitized()
        XCTAssertTrue(clean.isValid)
        XCTAssertEqual(clean.count, 3)
        XCTAssertEqual(clean.triangles, 1)
        XCTAssertEqual(clean.surfaceArea, 3, accuracy: 0.00001)
        XCTAssertEqual(clean.sanitized().faces, clean.faces)
        XCTAssertEqual(clean.sanitized().points, clean.points)
    }
    func testStreamedExportsLargeMesh() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var mesh = MeshData()
        for _ in 0..<12000 { mesh.append(triangle(), center: nil, radius: 1) }
        try MeshExporter.write(mesh, to: folder)
        let stl = try Data(contentsOf: folder.appendingPathComponent("model.stl"))
        XCTAssertEqual(stl.count, 84 + 50 * 12000)
        XCTAssertEqual(Array(stl[80..<84]), [224,46,0,0])
        let obj = try String(contentsOf: folder.appendingPathComponent("model.obj"), encoding: .utf8)
        XCTAssertTrue(obj.hasSuffix("f 35998 35999 36000\n"))
    }
    func testCropSplitsCrossingTriangle() throws {
        let mesh = triangle()
        let box = MeshCropBox(lower: SIMD3<Float>(0,0,0), upper: SIMD3<Float>(1,3,0))
        let result = try box.clip(mesh)
        XCTAssertTrue(result.isValid)
        XCTAssertEqual(result.triangles, 2)
        XCTAssertEqual(result.surfaceArea, 2.25, accuracy: 0.00001)
        for i in 0..<result.count { XCTAssertLessThanOrEqual(result.point(i).x, 1) }
        XCTAssertEqual(mesh.triangles, 1)
    }
    func testCropFullBoundsAndEmpty() throws {
        let mesh = triangle()
        let box = try XCTUnwrap(MeshCropBox.bounds(of: mesh))
        XCTAssertEqual(try box.clip(mesh).surfaceArea, mesh.surfaceArea, accuracy: 0.00001)
        let empty = MeshCropBox(lower: SIMD3<Float>(4,4,4), upper: SIMD3<Float>(5,5,5))
        XCTAssertThrowsError(try empty.clip(mesh))
        let invalid = MeshCropBox(lower: SIMD3<Float>(1,1,1), upper: .zero)
        XCTAssertThrowsError(try invalid.clip(mesh))
    }
    func testColorViewAngle() {
        let n = SIMD3<Float>(0,0,1)
        XCTAssertTrue(MeshColor.acceptsView(normal: n, towardCamera: n))
        XCTAssertTrue(MeshColor.acceptsView(normal: -n, towardCamera: n))
        XCTAssertFalse(MeshColor.acceptsView(normal: n, towardCamera: SIMD3<Float>(1,0,0.1)))
        XCTAssertFalse(MeshColor.acceptsView(normal: .zero, towardCamera: n))
        XCTAssertFalse(MeshColor.acceptsView(normal: n, towardCamera: .zero))
        XCTAssertFalse(MeshColor.acceptsView(normal: n, towardCamera: SIMD3<Float>(.nan,0,1)))
        let normals = MeshColor.vertexNormals(triangle())
        XCTAssertEqual(normals, Array(repeating: SIMD3<Float>(0,0,6), count: 3))
    }
    func testColorArchiveAndCrop() throws {
        var mesh = triangle()
        mesh.colors = [255,0,0,2, 0,255,0,3, 0,0,255,4]
        XCTAssertEqual(mesh.colorCoverage, 1)
        let data = try MeshArchive.encode(mesh)
        XCTAssertEqual(data[6], 2)
        XCTAssertEqual(try MeshArchive.decode(data).colors, mesh.colors)
        XCTAssertEqual(mesh.sanitized().colors, mesh.colors)
        let box = MeshCropBox(lower:.zero,upper:SIMD3<Float>(1,3,0))
        let cut = try box.clip(mesh)
        XCTAssertTrue(cut.isValid)
        XCTAssertEqual(cut.colorCoverage, 1)
        XCTAssertTrue((0..<cut.count).contains { i in
            abs(cut.point(i).x-1) < 0.00001 && cut.color(at:i)[0] > 0 && cut.color(at:i)[1] > 0
        })
        let missing = MeshColor.rgb(y:128,cb:128,cr:128,fullRange:true,bt709:true)
        XCTAssertEqual(missing,SIMD3<UInt8>(128,128,128))
        XCTAssertEqual(MeshColor.blend([100,100,100,1],SIMD3<UInt8>(200,200,200)),[150,150,150,2])
    }
    func testUSDZPackageAlignmentAndGeometry() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".usdz")
        defer { try? FileManager.default.removeItem(at:url) }
        try USDZExporter.write(triangle(),to:url)
        let data = try Data(contentsOf:url)
        func word16(_ i:Int) -> Int { Int(data[i]) | Int(data[i+1]) << 8 }
        func word32(_ i:Int) -> Int { word16(i) | word16(i+2) << 16 }
        XCTAssertEqual(word32(0),0x04034b50)
        XCTAssertEqual(word16(8),0)
        let start = 30+word16(26)+word16(28), size = word32(18)
        XCTAssertEqual(start%64,0)
        let layer = try XCTUnwrap(String(data:data[start..<start+size],encoding:.utf8))
        XCTAssertTrue(layer.contains("metersPerUnit = 1"))
        XCTAssertTrue(layer.contains("int[] faceVertexIndices = [0,1,2]"))
        XCTAssertEqual(word32(start+size),0x02014b50)
        XCTAssertEqual(word32(data.count-22),0x06054b50)
    }
    func testModelRoundTripAndExports() throws {
        let mesh = triangle()
        let r = try ScanStore.save(mesh, mode: .object)
        defer { try? FileManager.default.removeItem(at: r.folder) }
        let restored = try MeshArchive.read(folder: r.folder)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: r.folder.path)), Set(["mesh.ldm", "record.json"]))
        _ = try MeshExporter.export(restored, format: .stl, to: r.folder)
        _ = try MeshExporter.export(restored, format: .obj, to: r.folder)
        XCTAssertEqual(restored.faces, mesh.faces)
        XCTAssertEqual(restored.points, mesh.points)
        let stl = try Data(contentsOf: r.folder.appendingPathComponent("model.stl"))
        XCTAssertEqual(stl.count, 84 + 50)
        XCTAssertEqual(Array(stl[80..<84]), [1,0,0,0])
        let obj = try String(contentsOf: r.folder.appendingPathComponent("model.obj"), encoding: .utf8)
        XCTAssertTrue(obj.contains("f 1 2 3"))
        try ScanStore.rename(r, to: "重命名测试")
        XCTAssertEqual(ScanStore.records().first(where: { $0.id == r.id })?.name, "重命名测试")
    }
}
