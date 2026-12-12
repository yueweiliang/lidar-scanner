import XCTest
import simd
@testable import LidarStudio

final class DeskTests: XCTestCase {
    private let seed = SIMD3<Float>(0,0.08,0)
    // Vertical 8 x 12 cm patch touching a narrow remnant of the desk.
    private var joined: MeshData {
        MeshData(points: [-0.04,0,0, 0.04,0,0, -0.04,0.12,0, 0.04,0.12,0,
                          0.04,0,0.06, -0.04,0,0.06],
                 faces: [0,1,2, 2,1,3, 0,1,4, 4,5,0])
    }
    private var table: MeshData {
        MeshData(points: [-0.6,0,-0.4, 0.6,0,-0.4, 0.6,0,0.4, -0.6,0,0.4],
                 faces: [0,1,2, 0,2,3])
    }
    func testLargeSupportOutsideSmallCrop() throws {
        let isolated = try ObjectExtraction.extract(joined, seed: seed, radius: 0.18,
            removeSupport: true, gap: 0.004, context: [joined,table])
        XCTAssertEqual(try XCTUnwrap(isolated.supportHeight), 0, accuracy: 0.00001)
        XCTAssertEqual(isolated.mesh.surfaceArea, 0.08 * 0.112, accuracy: 0.00001)
        XCTAssertEqual(isolated.mesh.dimensions.z, 0, accuracy: 0.00001)
        XCTAssertEqual(try XCTUnwrap(MeshCropBox.bounds(of: isolated.mesh)).lower.y, 0.008, accuracy: 0.00001)
    }

    func testManuallyPickedDeskAndUndo() throws {
        let cut = try ObjectExtraction.extract(joined, seed: seed, radius: 0.18,
            removeSupport: true, gap: 0, manualTable: 0.002)
        XCTAssertEqual(cut.mesh.dimensions.y, 0.11, accuracy: 0.00001)
        let restored = try ObjectExtraction.extract(joined, seed: seed, radius: 0.18,
            removeSupport: false, gap: 0, manualTable: 0.002)
        XCTAssertEqual(restored.mesh.points, joined.points)
        XCTAssertEqual(restored.mesh.faces, joined.faces)
        XCTAssertNil(restored.supportHeight)
    }

    func testRejectManualPointAtOrAboveTarget() {
        let invalidHeights: [Float] = [0.08,0.15,0.078,.nan]
        for y in invalidHeights {
            XCTAssertThrowsError(try ObjectExtraction.extract(joined, seed: seed, radius: 0.18,
                removeSupport: true, gap: 0, manualTable: y))
        }
    }

    func testFlatDeskCannotBeMistakenForSmallObject() throws {
        let flat = MeshData(points: [-0.08,0,0, 0.08,0,0, 0,0,0.09], faces: [0,1,2])
        XCTAssertThrowsError(try ObjectExtraction.extract(flat, seed: .zero, radius: 0.18,
            removeSupport: true, gap: 0, context: [flat,table]))
        let explicit = try ObjectExtraction.extract(flat, seed: .zero, radius: 0.18,
            removeSupport: false, gap: 0)
        XCTAssertEqual(explicit.mesh.triangles, 1)
    }

    func testLiveFocusMatchesRadiusCropAndCanBeExpanded() {
        var nearby = joined
        nearby.points[0] = -0.3
        let chunks = [table,joined,nearby]
        var crop = MeshData()
        for mesh in chunks { crop.append(mesh, center: seed, radius: 0.18) }
        let focused = ObjectFocus.overlay(chunks, center: seed, radius: 0.18)
        XCTAssertTrue(focused.isValid)
        XCTAssertEqual(focused.points, crop.points)
        XCTAssertEqual(focused.faces, crop.faces)
        XCTAssertEqual(ObjectFocus.overlay(chunks, center: seed, radius: 1).triangles, 10)
        XCTAssertEqual(ObjectFocus.overlay(chunks, center: SIMD3<Float>(10,0,0), radius: 1).triangles, 0)
    }
}
