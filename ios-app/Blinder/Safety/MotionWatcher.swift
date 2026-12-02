import CoreMotion

/// CoreMotion device motion at 50 readings per second, delivered on the main queue (each reading
/// is a few comparisons in `FallDetector` and `StillnessDetector`: cheap, no ML, no permission).
final class MotionWatcher {
    private let manager = CMMotionManager()
    private(set) var isRunning = false

    var isAvailable: Bool { manager.isDeviceMotionAvailable }

    func start(onSample: @escaping (MotionSample) -> Void) {
        guard !isRunning, manager.isDeviceMotionAvailable else { return }
        isRunning = true
        manager.deviceMotionUpdateInterval = 1.0 / 50
        manager.startDeviceMotionUpdates(to: .main) { motion, _ in
            guard let motion else { return }
            let user = motion.userAcceleration
            let gravity = motion.gravity
            let rotation = motion.rotationRate
            CameraAttitude.publish(CameraAttitude(gravityX: gravity.x, y: gravity.y, z: gravity.z)) // Depth/: rows vs the horizon
            let sample = MotionSample(
                t: motion.timestamp,
                userG: (user.x * user.x + user.y * user.y + user.z * user.z).squareRoot(),
                totalG: Self.magnitude(user.x + gravity.x, user.y + gravity.y, user.z + gravity.z),
                rotation: Self.magnitude(rotation.x, rotation.y, rotation.z)
            )
            MainActor.assumeIsolated { onSample(sample) }
        }
    }

    func stop() {
        guard isRunning else { return }
        manager.stopDeviceMotionUpdates()
        isRunning = false
    }

    nonisolated private static func magnitude(_ x: Double, _ y: Double, _ z: Double) -> Double {
        (x * x + y * y + z * z).squareRoot()
    }
}
