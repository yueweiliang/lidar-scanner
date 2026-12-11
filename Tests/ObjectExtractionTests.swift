import XCTest
import simd
@testable import LidarStudio

final class ObjectExtractionTests: XCTestCase {
    private func extract(_ mesh: MeshData, seed: SIMD3<Float> = .zero,
                         table: Bool = true, gap: Float = 0.004) throws -> ObjectExtraction.Result {
        try ObjectExtraction.extract(mesh, seed: seed, radius: 1, removeSupport: table, gap: gap)
    }

    private var connectedTable: MeshData {
        // The upright panel shares two vertices with the supporting table.
        var mesh = MeshData(points: [-0.5,0,-0.5, 0.5,0,-0.5, 0.5,0,0.5, -0.5,0,0.5,
                                     -0.5,0.4,-0.5, 0.5,0.4,-0.5],
                            faces: [0,1,2, 2,3,0, 0,1,4, 4,1,5])
        mesh.colors = (0..<6).flatMap { _ in [UInt8(34), 70, 115, 3] }
        return mesh
    }

    func testSupportRemovalEvenWhenFacesAreConnected() throws {
        let source = connectedTable
        // Move the near edge inward so the table extends around the seed.
        var mesh = source
        mesh.points[2] = -0.05
        mesh.points[5] = -0.05
        mesh.points[14] = -0.05
        mesh.points[17] = -0.05
        mesh.points += [-0.5,0,-0.5, 0.5,0,-0.5]
        mesh.colors?.append(contentsOf: [34,70,115,3, 34,70,115,3])
        mesh.faces += [6,7,1, 1,0,6]
        let seed = SIMD3<Float>(0,0.3,-0.05)
        let full = try extract(mesh, seed: seed, table: false)
        XCTAssertNil(full.supportHeight)
        XCTAssertEqual(full.mesh.triangles, 6)
        let cut = try extract(mesh, seed: seed)
        XCTAssertEqual(try XCTUnwrap(cut.supportHeight), 0, accuracy: 0.0001)
        XCTAssertEqual(cut.mesh.surfaceArea, 0.392, accuracy: 0.0001)
        XCTAssertEqual(cut.mesh.colorCoverage, 1)
        for i in 0..<cut.mesh.count { XCTAssertGreaterThanOrEqual(cut.mesh.point(i).y, 0.00799) }
        XCTAssertEqual(mesh.triangles, 6)
    }

    func testOneSidedShelfIsNotASupport() throws {
        let result = try extract(connectedTable, seed: SIMD3<Float>(0,0.2,-0.5))
        XCTAssertNil(result.supportHeight)
        XCTAssertEqual(result.mesh.triangles, 4)
    }

    func testNearestSurfaceBeatsCloserVerticesAndLargerDistractor() throws {
        let mesh = MeshData(points: [-0.3,0,-0.3, 0.3,0,-0.3, 0,0,0.3,
                                      0,0.01,0, 0.01,0.01,0, 0,0.01,0.01,
                                      -0.6,0.3,0, 0.6,0.3,0, 0,0.7,0],
                            faces: [3,4,5, 6,7,8, 0,1,2])
        let result = try extract(mesh)
        XCTAssertEqual(result.removedFaces, 2)
        XCTAssertEqual(result.mesh.points, Array(mesh.points.prefix(9)))
        XCTAssertEqual(result.mesh.faces, [0,1,2])
    }

    func testGapCrossesCellBoundaryWithoutMovingVertices() throws {
        let mesh = MeshData(points: [-0.1,0,0, -0.001,0,0, -0.1,0.12,0,
                                      0.001,0,0, 0.11,0,0, 0.1,0.11,0],
                            faces: [0,1,2, 3,4,5],
                            colors: [1,2,3,1, 5,6,7,2, 9,8,7,1, 11,12,13,4, 3,2,1,3, 0,1,0,2])
        let seed = SIMD3<Float>(-0.04,0,0)
        let split = try extract(mesh, seed: seed, gap: 0)
        XCTAssertEqual(split.mesh.triangles, 1)
        let joined = try extract(mesh, seed: seed, gap: 0.004)
        XCTAssertEqual(joined.mesh.points, mesh.points)
        XCTAssertEqual(joined.mesh.colors, mesh.colors)
        XCTAssertEqual(joined.mesh.faces, mesh.faces)
        XCTAssertEqual(try MeshArchive.decode(MeshArchive.encode(joined.mesh)).colors, mesh.colors)
    }

    func testGapIsEuclideanNotJustCellAdjacency() throws {
        let mesh = MeshData(points: [-0.2,0,0, 0,0,0, -0.2,0.1,0,
                                      0.003,0.003,0, 0.2,0,0, 0.2,0.1,0],
                            faces: [0,1,2, 3,4,5])
        XCTAssertEqual(try extract(mesh, gap: 0.004).mesh.triangles, 1)
        XCTAssertEqual(try extract(mesh, gap: 0.012).mesh.triangles, 2)
    }

    func testNoSilentFallbackWhenSelectionIsLost() {
        XCTAssertThrowsError(try extract(connectedTable, seed: SIMD3<Float>(0,0.7,0)))
        XCTAssertThrowsError(try extract(connectedTable, seed: SIMD3<Float>(.nan,0,0)))
        XCTAssertThrowsError(try extract(connectedTable, gap: -0.1))
        XCTAssertThrowsError(try extract(MeshData()))
    }

    func testDistanceOutsideAndOnDegenerateEdge() {
        let a = SIMD3<Float>.zero
        let b = SIMD3<Float>(1,0,0)
        let c = SIMD3<Float>(0,1,0)
        XCTAssertEqual(ObjectExtraction.distanceSquared(SIMD3<Float>(1,1,0), a,b,c), 0.5, accuracy: 0.000001)
        XCTAssertEqual(ObjectExtraction.distanceSquared(SIMD3<Float>(0.5,0,1), a,b,b), 1, accuracy: 0.000001)
    }
}
