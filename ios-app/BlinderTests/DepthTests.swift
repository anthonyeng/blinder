import CoreGraphics
import XCTest
@testable import Blinder

/// Depth (Depth/): the letterbox geometry, the phone's tilt, metres from known-size things, and the
/// head-height and step-down warnings on synthetic depth maps (a ray-cast floor, step, overhang,
/// ceiling and wall, normalised to 0…1 like Apple's Core ML Depth Anything output).
final class DepthTests: XCTestCase {
    static let optics = CameraOptics.typical
    static let frame = CGSize(width: 1080, height: 1920)
    /// A quarter of the model's 518 x 392 grid (the frame stretched over it, as in the app): faster tests.
    static let grid = CGSize(width: 130, height: 98)

    struct Scene {
        var pitchDown = 10.0
        var cameraHeight = 1.3
        /// The floor drops by `drop` metres from this horizontal distance on.
        var step: (distance: Double, drop: Double)?
        /// A thing hanging at head height: its front at `distance`, from `bottom` to `top` metres high.
        var overhang: (distance: Double, bottom: Double, top: Double, halfWidth: Double)? // swiftlint:disable:this large_tuple
        var ceiling: Double?
        var wall = 12.0
        /// A box standing on the floor (a chair): front at `distance`, `height` tall.
        var box: (distance: Double, height: Double, halfWidth: Double)? // swiftlint:disable:this large_tuple
    }

    /// Inverse depth (along the camera's axis) of the scene, min-max normalised over the grid.
    static func map(_ scene: Scene) -> DepthMap {
        let content = CGRect(origin: .zero, size: grid)
        let theta = scene.pitchDown * .pi / 180
        var raw = [Float]()
        for gy in 0..<Int(grid.height) {
            for gx in 0..<Int(grid.width) {
                // Frame-normalised point.
                let u = (Double(gx) + 0.5 - content.minX) / content.width
                let v = (Double(gy) + 0.5 - content.minY) / content.height
                let xc = (u - 0.5) * 2 * optics.tanHalfWidth
                let yc = (0.5 - v) * 2 * optics.tanHalfHeight
                // Ray in the world (X right, Y up, Z forward), for one unit of camera depth.
                let ray = (x: xc, y: yc * cos(theta) - sin(theta), z: yc * sin(theta) + cos(theta))
                raw.append(Float(1 / depth(ray, scene)))
            }
        }
        let low = raw.min() ?? 0
        let high = raw.max() ?? 1
        return DepthMap(width: Int(grid.width), height: Int(grid.height), values: raw.map { ($0 - low) / (high - low) },
                        contentRect: content)
    }

    // swiftlint:disable:next large_tuple
    private static func depth(_ ray: (x: Double, y: Double, z: Double), _ scene: Scene) -> Double {
        let h = scene.cameraHeight
        var hits: [Double] = []
        if ray.y < 0 {
            let near = h / -ray.y
            if let step = scene.step, ray.z * near > step.distance {
                hits.append((h + step.drop) / -ray.y)
            } else {
                hits.append(near)
            }
        }
        if let ceiling = scene.ceiling, ray.y > 0 { hits.append((ceiling - h) / ray.y) }
        if ray.z > 0 { hits.append(scene.wall / ray.z) }
        if let hang = scene.overhang, ray.z > 0 {
            let t = hang.distance / ray.z
            let y = h + ray.y * t
            if y >= hang.bottom, y <= hang.top, abs(ray.x * t) <= hang.halfWidth { hits.append(t) }
        }
        if let box = scene.box, ray.z > 0 {
            let t = box.distance / ray.z
            let y = h + ray.y * t
            if y >= 0, y <= box.height, abs(ray.x * t) <= box.halfWidth { hits.append(t) }
        }
        return hits.filter { $0 > 0 }.min() ?? 100
    }

    /// Feeds `frames` identical depth frames 0.45 s apart; returns each frame's warnings.
    static func run(_ scene: Scene, frames: Int = 5, items: [DetectionPacket.Item] = [], attitude: CameraAttitude? = nil,
                    policy: inout DepthHazardPolicy, start: Double = 0) -> [[DepthWarning]] {
        let depth = map(scene)
        let tilt = attitude ?? CameraAttitude(pitchDown: scene.pitchDown)
        return (0..<frames).map { index in
            policy.update(map: depth, items: items, attitude: tilt, optics: optics, scale: nil, at: start + Double(index) * 0.45)
        }
    }

    // MARK: - Geometry

    func testLetterboxOfThePortraitFrame() {
        let rect = DepthMap.contentRect(frame: Self.frame, grid: CGSize(width: 518, height: 392))
        XCTAssertEqual(rect.minX, 148.75, accuracy: 0.01)
        XCTAssertEqual(rect.width, 220.5, accuracy: 0.01)
        XCTAssertEqual(rect.minY, 0, accuracy: 0.01)
        XCTAssertEqual(rect.height, 392, accuracy: 0.01)
        let map = DepthMap(width: 4, height: 2, values: [0, 1, 2, 3, 4, 5, 6, 7], contentRect: CGRect(x: 1, y: 0, width: 2, height: 2))
        XCTAssertEqual(map.value(atX: 0.1, y: 0.1), 1)
        XCTAssertEqual(map.value(atX: 0.9, y: 0.9), 6)
        XCTAssertEqual(map.quantile(0.5, in: CGRect(x: 0, y: 0, width: 1, height: 1)), 5) // 1, 2, 5, 6
    }

    func testTiltFromGravity() {
        let upright = CameraAttitude(gravityX: 0, y: -1, z: 0)
        XCTAssertEqual(upright.pitchDown, 0, accuracy: 1e-9)
        XCTAssertEqual(upright.roll, 0, accuracy: 1e-9)
        XCTAssertEqual(CameraAttitude(gravityX: 0, y: 0, z: -1).pitchDown, 90, accuracy: 1e-9) // lying flat, camera down
        let down30 = CameraAttitude(gravityX: 0, y: -cos(.pi / 6), z: -sin(.pi / 6))
        XCTAssertEqual(down30.pitchDown, 30, accuracy: 1e-9)
        XCTAssertEqual(CameraAttitude(gravityX: -1, y: 0, z: 0).roll, -90, accuracy: 1e-9) // sideways
        // Rows and elevations are each other's inverse; the centre row looks along the camera's axis.
        XCTAssertEqual(down30.elevation(ofRow: 0.5, optics: Self.optics), -30, accuracy: 1e-9)
        XCTAssertEqual(down30.row(atElevation: down30.elevation(ofRow: 0.2, optics: Self.optics), optics: Self.optics), 0.2, accuracy: 1e-9)
    }

    // MARK: - Metres

    func testScaleFromTwoReferencesRecoversShiftAndScale() throws {
        // d = 0.8 / Z − 0.1
        let refs = [2.0, 4.0, 1.5].map { DepthScale.Reference(depth: 0.8 / $0 - 0.1, metres: $0) }
        let scale = try XCTUnwrap(DepthScale.fit(refs))
        XCTAssertEqual(scale.scale, 0.8, accuracy: 1e-9)
        XCTAssertEqual(scale.shift, -0.1, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(scale.metres(0.8 / 3 - 0.1)), 3, accuracy: 1e-9)
        XCTAssertNil(scale.metres(-0.2)) // beyond the far end
        XCTAssertNil(scale.metres(0.8 / 20 - 0.1)) // 20 m: outside what is said
    }

    func testOneReferenceGivesAScaleWithoutShift() throws {
        let scale = try XCTUnwrap(DepthScale.fit([DepthScale.Reference(depth: 0.5, metres: 2)]))
        XCTAssertEqual(scale.shift, 0)
        XCTAssertEqual(try XCTUnwrap(scale.metres(0.25)), 4, accuracy: 1e-9)
        XCTAssertNil(DepthScale.fit([]))
        XCTAssertNil(DepthScale.fit([DepthScale.Reference(depth: 0.5, metres: 30)])) // a guess too far to trust
    }

    func testReferencesComeFromKnownSizesInTheSameFrame() throws {
        // A door 2.03 m tall filling 40 % of the picture's height stands about 4 m away (pinhole).
        let map = DepthMap(width: 10, height: 10, values: Array(repeating: 0.6, count: 100), contentRect: CGRect(x: 0, y: 0, width: 10, height: 10))
        let door = DetectionPacket.Item(id: "door", conf: 0.8, box: CGRect(x: 0.4, y: 0.3, width: 0.2, height: 0.4), src: .yolo)
        let chair = DetectionPacket.Item(id: "chair", conf: 0.9, box: CGRect(x: 0.1, y: 0.6, width: 0.2, height: 0.3), src: .yolo)
        let refs = DepthScale.references([door, chair], map: map, optics: Self.optics)
        XCTAssertEqual(refs.count, 1) // chairs have no reliable size
        let expected = Distance.metres(to: try XCTUnwrap(door.box), size: .door, optics: Self.optics)
        XCTAssertEqual(try XCTUnwrap(refs.first).metres, expected, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(refs.first).depth, 0.6, accuracy: 1e-6)
    }

    // MARK: - Warnings

    func testAFlatFloorAndAWallNeverWarn() {
        for pitch in [-10.0, 0, 10, 25, 40] {
            var policy = DepthHazardPolicy()
            XCTAssertEqual(Self.run(Scene(pitchDown: pitch), policy: &policy).flatMap(\.self), [], "pitch \(pitch)")
        }
    }

    func testAStepDownIsWarnedOnTheThirdFrameThenRests() {
        var policy = DepthHazardPolicy()
        let scene = Scene(pitchDown: 20, step: (distance: 2.2, drop: 0.5))
        let first = Self.run(scene, frames: 5, policy: &policy)
        XCTAssertEqual(first.map(\.count), [0, 0, 1, 0, 0])
        XCTAssertEqual(first[2], [.stepDown(metres: nil)])
        // The 10 s cooldown, then again.
        XCTAssertEqual(Self.run(scene, frames: 3, policy: &policy, start: 5).flatMap(\.self), [])
        XCTAssertEqual(Self.run(scene, frames: 3, policy: &policy, start: 12.5).flatMap(\.self), [.stepDown(metres: nil)])
    }

    func testThingsStandingOnTheFloorAreNotDropOffs() {
        var policy = DepthHazardPolicy()
        let chair = Scene(pitchDown: 20, box: (distance: 2.0, height: 0.9, halfWidth: 0.3))
        XCTAssertEqual(Self.run(chair, policy: &policy).flatMap(\.self), [])
    }

    func testStairsTheDetectorsSeeAreLeftToTheStairsWarning() {
        var policy = DepthHazardPolicy()
        let stairs = DetectionPacket.Item(id: "stairs", conf: 0.7, box: CGRect(x: 0.3, y: 0.55, width: 0.4, height: 0.4), src: .yolo)
        let scene = Scene(pitchDown: 20, step: (distance: 2.2, drop: 0.5))
        XCTAssertEqual(Self.run(scene, items: [stairs], policy: &policy).flatMap(\.self), [])
    }

    func testAnOverhangWithSpaceBelowIsAHeadHeightObstacle() {
        var policy = DepthHazardPolicy()
        let sign = Scene(pitchDown: 0, overhang: (distance: 1.5, bottom: 1.6, top: 2.1, halfWidth: 0.5))
        let warnings = Self.run(sign, frames: 4, policy: &policy)
        XCTAssertEqual(warnings.map(\.count), [0, 0, 1, 0])
        XCTAssertEqual(warnings[2], [.headHeight(metres: nil)])
    }

    func testACeilingIsNotAnObstacle() {
        for pitch in [-15.0, -5, 0, 10] {
            var policy = DepthHazardPolicy()
            let corridor = Scene(pitchDown: pitch, ceiling: 2.4, wall: 15)
            XCTAssertEqual(Self.run(corridor, policy: &policy).flatMap(\.self), [], "pitch \(pitch)")
        }
    }

    func testDoorwaysSidewaysPhonesAndNoTiltDoNotWarn() {
        let sign = Scene(pitchDown: 0, overhang: (distance: 1.5, bottom: 1.6, top: 2.1, halfWidth: 0.5))
        let door = DetectionPacket.Item(id: "door", conf: 0.8, box: CGRect(x: 0.3, y: 0.1, width: 0.4, height: 0.8), src: .yolo)
        var policy = DepthHazardPolicy()
        XCTAssertEqual(Self.run(sign, items: [door], policy: &policy).flatMap(\.self), [])
        policy = DepthHazardPolicy()
        XCTAssertEqual(Self.run(sign, attitude: CameraAttitude(pitchDown: 0, roll: 60), policy: &policy).flatMap(\.self), [])
        // No motion reading: nothing at all.
        policy = DepthHazardPolicy()
        let map = Self.map(sign)
        let none = (0..<4).flatMap { policy.update(map: map, items: [], attitude: nil, optics: Self.optics, scale: nil, at: Double($0)) }
        XCTAssertEqual(none, [])
    }

    func testAHeadHeightWarningFartherThanTwoMetresIsDropped() throws {
        let policy = DepthHazardPolicy()
        let map = Self.map(Scene(pitchDown: 0, overhang: (distance: 1.5, bottom: 1.6, top: 2.1, halfWidth: 0.5)))
        let far = DepthScale(scale: 0.5, shift: 0, references: 1) // the overhang's depth (1.0) reads as 0.5 m
        let tooFar = DepthScale(scale: 3.0, shift: 0, references: 1) // … or as 3 m
        let near = try XCTUnwrap(policy.headHeight(map, items: [], attitude: CameraAttitude(pitchDown: 0), optics: Self.optics, scale: far))
        guard case let .headHeight(metres) = near else { return XCTFail("expected head height") }
        XCTAssertEqual(try XCTUnwrap(metres), 0.5, accuracy: 0.05)
        XCTAssertNil(policy.headHeight(map, items: [], attitude: CameraAttitude(pitchDown: 0), optics: Self.optics, scale: tooFar))
    }

    /// Real model output (recorded on the Mac with depth_anything.py's model, the photos stretched like the
    /// app does, 130 x 98): a room with chairs and a flat door facade warn of nothing, level or tilted down.
    func testRecordedDepthMapsOfOrdinaryScenesDoNotWarn() throws {
        for name in ["room-depth-130x98", "door-depth-130x98"] {
            let url = try XCTUnwrap(TestSupport.bundle.url(forResource: name, withExtension: "f16"), name)
            let data = try Data(contentsOf: url)
            let values = data.withUnsafeBytes { raw in raw.bindMemory(to: Float16.self).map(Float.init) }
            XCTAssertEqual(values.count, 130 * 98)
            let map = DepthMap(width: 130, height: 98, values: values, contentRect: CGRect(x: 0, y: 0, width: 130, height: 98))
            for pitch in [0.0, 15, 30] {
                var policy = DepthHazardPolicy()
                let warnings = (0..<4).flatMap {
                    policy.update(map: map, items: [], attitude: CameraAttitude(pitchDown: pitch), optics: Self.optics, scale: nil,
                                  at: Double($0) * 0.45)
                }
                XCTAssertEqual(warnings, [], "\(name) at \(pitch)°")
            }
        }
    }

    func testOnlyACoolPhoneRunsDepth() {
        XCTAssertTrue(FramePipeline.depthAllowed(heat: .nominal, lowPower: false))
        XCTAssertFalse(FramePipeline.depthAllowed(heat: .nominal, lowPower: true))
        // "fair" is the ladder's first step: depth is off while YOLOE still runs.
        XCTAssertFalse(FramePipeline.depthAllowed(heat: .fair, lowPower: false))
        XCTAssertTrue(FramePipeline.slowDetectors(heat: .fair, slowFrame: 2).open)
        XCTAssertFalse(FramePipeline.depthAllowed(heat: .serious, lowPower: false))
    }

    func testWhatIsSaidAndTapped() throws {
        XCTAssertEqual(DepthWarnings.sentence(.headHeight(metres: nil), language: .english), "Obstacle at head height.")
        XCTAssertEqual(DepthWarnings.sentence(.headHeight(metres: 0.7), language: .english), "Obstacle at head height, about one step.")
        XCTAssertEqual(DepthWarnings.sentence(.stepDown(metres: 2.4), language: .french), "Marche descendante devant vous, à environ trois pas.")
        XCTAssertEqual(DepthWarnings.sentence(.stepDown(metres: nil), language: .arabic), "درجة نازلة أمامك.")
        XCTAssertEqual(DepthWarnings.sentence(.stepDown(metres: 1.4), language: .arabic), "درجة نازلة أمامك، على بعد خطوتين تقريبًا.")
        XCTAssertEqual(DepthWarnings.sentence(.headHeight(metres: 5), language: .english), "Obstacle at head height, a few steps.")
        XCTAssertEqual(DepthWarnings.watchObject(for: .headHeight(metres: nil)), .obstacle)
        XCTAssertEqual(DepthWarnings.watchObject(for: .stepDown(metres: 2)), .stairs)
        let filter = try TestSupport.safetyFilter()
        for language in AppLanguage.allCases {
            for warning in [DepthWarning.headHeight(metres: nil), .headHeight(metres: 3), .stepDown(metres: nil), .stepDown(metres: 1)] {
                XCTAssertFalse(filter.isBlocked(DepthWarnings.sentence(warning, language: language)))
            }
        }
    }
}
