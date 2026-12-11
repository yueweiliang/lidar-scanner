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
    func testPlanarArea() {
        let square: [SIMD3<Float>] = [.zero, SIMD3<Float>(2,0,0), SIMD3<Float>(2,3,0), SIMD3<Float>(0,3,0)]
        XCTAssertEqual(MeshData.polygonArea(square), 6, accuracy: 0.00001)
        XCTAssertEqual(MeshData.polygonArea(Array(square.reversed())), 6, accuracy: 0.00001)
        XCTAssertEqual(MeshData.polygonArea([]), 0)
    }
    func testModelRoundTripAndExports() throws {
        let mesh = triangle()
        let r = try ScanStore.save(mesh, mode: .object)
        defer { try? FileManager.default.removeItem(at: r.folder) }
        let data = try Data(contentsOf: r.folder.appendingPathComponent("mesh.json"))
        let restored = try JSONDecoder().decode(MeshData.self, from: data)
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
