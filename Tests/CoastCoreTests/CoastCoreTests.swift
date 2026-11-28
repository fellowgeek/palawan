import XCTest
import simd
@testable import CoastCore

final class CoastCoreTests: XCTestCase {
    func testSeedSequenceHasStableReferenceValues() {
        var rng = SeedStream(state: 0)
        XCTAssertEqual(rng.next(), 0xe220a8397b1dcdaf)
        XCTAssertEqual(rng.next(), 0x6e789e6aa1b965f4)
    }

    func testReplayingASeedRebuildsTheSameGeometry() {
        let coast = Coastline(seed: 771)
        let a = coast.makeMesh(), b = Coastline(seed: 771).makeMesh()
        XCTAssertEqual(a.vertices, b.vertices)
        XCTAssertEqual(a.indices, b.indices)
        XCTAssertEqual(MemoryLayout<CoastVertex>.stride, 32)
        XCTAssertTrue(a.indices.allSatisfy { $0 < UInt32(a.vertices.count) })
        XCTAssertTrue(a.vertices.allSatisfy { simd_length_squared($0.normalShade).isFinite })
        XCTAssertTrue(a.vertices.contains { $0.position.y > 10 })
        XCTAssertTrue(a.vertices.contains { $0.position.y < -2 })
    }

    func testCompositionAndWeatherVaryAcrossSeeds() {
        let a = Coastline(seed: 41), b = Coastline(seed: 45)
        XCTAssertEqual(a.view, b.view)
        XCTAssertNotEqual(a.islands[0].centre, b.islands[0].centre)
        XCTAssertNotEqual(a.clarity, b.clarity)
        XCTAssertNotEqual(a.sun(at: 0), b.sun(at: 0))
        XCTAssertEqual(Set((0..<3).map { Coastline(seed: UInt64($0)).view.rawValue }).count, 3)
        XCTAssertEqual((0..<100).filter { Coastline(seed: UInt64($0)).view == .archipelago }.count, 50)
    }

    func testCameraAndLightingAreContinuousAcrossTheirLoops() {
        for seed in [UInt64(0), 1, 2, UInt64.max] {
            let coast = Coastline(seed: seed)
            let a = coast.camera(at: 599.99, aspect: 1.78), b = coast.camera(at: 600.01, aspect: 1.78)
            XCTAssertLessThan(simd_distance(a.eye, b.eye), 0.012)
            XCTAssertLessThan(simd_distance(a.target, b.target), 0.012)
            XCTAssertLessThan(simd_distance(coast.sun(at: 1799.99), coast.sun(at: 1800.01)), 0.001)
            XCTAssertGreaterThan(simd_distance(coast.camera(at: 60, aspect: 1.78).eye, b.eye), 0.12)
            XCTAssertGreaterThan(coast.camera(at: 5, aspect: 0.6).eye.y, 2)
            XCTAssertEqual(simd_length(coast.sun(at: 65)), 1, accuracy: 0.00001)
        }
    }

    func testBundledScansMatchTheirGeometryAndTextureLayouts() throws {
        let q = V3(0.38, 3.64, -1.2), w = V3(0, 0, 1)
        for survey in [CliffRelief.cliff, CliffRelief.joints, CliffRelief.flutes] {
            XCTAssertEqual(survey.pixels.count, survey.side * survey.side)
            XCTAssertEqual(survey.height(at: q, weights: w),
                           survey.height(at: q + V3(1, 0, 0), weights: w), accuracy: 0.00001)
        }
        XCTAssertEqual(TreeDepth.crowns.count, TreeDepth.variants)
        for crown in TreeDepth.crowns {
            XCTAssertGreaterThan(crown.heightScale, 0)
            XCTAssertTrue(crown.slabs.contains { $0 < 64 })
            XCTAssertTrue(crown.slabs.contains { $0 > 192 })
        }
        let ledge = try XCTUnwrap(Outcrop.shared)
        XCTAssertGreaterThan(ledge.indices.count / 3, 1000)
        XCTAssertTrue(ledge.indices.allSatisfy { $0 < UInt32(ledge.vertices.count) })
        var mesh = CoastMesh()
        mesh.coastalTree(at: .zero, height: 4.0, angle: 0.7, spread: 1.05)
        XCTAssertEqual(mesh.indices.count, 3 * 4 * 6 * 16)
        XCTAssertTrue(mesh.vertices.allSatisfy { vertex in
            let v = (vertex.positionMaterial.w - Float(Surface.coastalTree.rawValue)) * 2
            return (0...1).contains(v) && (0...1).contains(vertex.normalShade.w)
        })
    }

    func testDriftFollowsTheRenderedShelfTriangle() {
        let coast = Coastline(seed: 1334722989969336370)
        let normal = unit(V3(-0.04, 1, 0.02))
        var shelf = CoastMesh()
        for xz in [V2(-5, -5), V2(-5, 5), V2(5, -5)] {
            shelf.vertex(V3(xz.x, 0.41 + 0.04*xz.x - 0.02*xz.y, xz.y), normal, .seabed)
        }
        shelf.triangle(0, 1, 2)
        var repeatShelf = shelf
        coast.scatterBeachDrift(on: &shelf)
        coast.scatterBeachDrift(on: &repeatShelf)
        XCTAssertEqual(shelf.vertices, repeatShelf.vertices)
        XCTAssertEqual(shelf.indices, repeatShelf.indices)
        for material in [Surface.dryLeaf, .shell] {
            let fragments = shelf.vertices.filter { Int($0.positionMaterial.w) == material.rawValue }
            XCTAssertFalse(fragments.isEmpty)
            for fragment in fragments {
                let p = fragment.position
                let clearance = simd_dot(p - V3(0, 0.41, 0), normal)
                XCTAssertGreaterThanOrEqual(clearance, -0.00001)
                XCTAssertLessThan(clearance, 0.045)
                XCTAssertEqual(simd_length(fragment.normal), 1, accuracy: 0.0001)
            }
        }
    }

    func testCoveScrubKeepsItsOriginalSeedSequence() throws {
        // First scrub draw in each cove before the forked beach tree was removed.
        let fixtures: [(seed: UInt64, firstDraw: UInt64)] = [
            (1334722989969336370, 0x3233a40c44d3b8a7),
            (114, 0x78ee96d4ff65c5a4),
            (282, 0x06ba57f210f94a53)
        ]
        for (seed, firstDraw) in fixtures {
            let coast = Coastline(seed: seed)
            let bank = try XCTUnwrap(coast.banks.first { $0.elevation > 2 })
            var scrub = SeedStream(state: seed ^ 0x771cab9180c3)
            coast.advanceToCoveScrub(on: bank, side: bank.centre.x > 0 ? -1 : 1, rng: &scrub)
            XCTAssertEqual(scrub.next(), firstDraw, "Seed \(seed)")
        }
    }

    func testPalmDetailPreservesTheNextPlantPlacement() {
        var placement = SeedStream(state: 742), expected = placement
        for _ in 0..<36 { _ = expected.next() }
        var mesh = CoastMesh()
        mesh.palm(at: .zero, height: 5.2, rng: &placement)
        XCTAssertEqual(placement.next(), expected.next())
        XCTAssertTrue(mesh.vertices.contains { Int($0.positionMaterial.w) == Surface.palmTrunk.rawValue })
        XCTAssertTrue(mesh.vertices.contains { Int($0.positionMaterial.w) == Surface.palm.rawValue && $0.position.y > 5.3 })
        XCTAssertTrue(mesh.vertices.allSatisfy { abs(simd_length($0.normal) - 1) < 0.0001 })
    }

    func testIslandSheltersWaterDownwindAndReturnsToOpenSea() {
        let island = Island(centre: WindExposure.centre, radii: V2(5, 8), height: 14, angle: 0, distant: false, seed: 0)
        let map = WindExposure(islands: [island], downwind: V2(1, 0))
        let mid = WindExposure.side / 2
        func sample(_ dx: Int, _ dz: Int) -> V4 {
            map.samples[(mid + dz) * WindExposure.side + mid + dx]
        }
        XCTAssertLessThan(sample(8, 0).x, 0.40)
        XCTAssertEqual(sample(-8, 0).x, 1)
        XCTAssertEqual(sample(8, 20).x, 1)
        XCTAssertGreaterThan(sample(12, 0).y, 0)
        XCTAssertEqual(sample(mid-1, 0), SIMD4(1, 0, 0, 0))
    }

    func testErosionCannotLeaveAFloatingRockOrTreeAnchor() {
        let side = 8
        var density = [Float](repeating: -1, count: side * side * side)
        func index(_ x: Int, _ y: Int, _ z: Int) -> Int { x + y * side + z * side * side }
        for y in 1...5 { density[index(2, y, 2)] = 1 }
        density[index(3, 5, 2)] = 0.025
        density[index(5, 5, 2)] = 1
        retainBedrock(&density, width: side, height: side, depth: side, foundation: 1)
        XCTAssertGreaterThan(density[index(2, 5, 2)], 0)
        XCTAssertGreaterThan(density[index(3, 5, 2)], 0)
        XCTAssertLessThan(density[index(5, 5, 2)], 0)
    }
}
