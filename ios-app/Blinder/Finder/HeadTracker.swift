import CoreMotion

/// How far the head has turned relative to the phone, with AirPods that track the head
/// (`CMHeadphoneMotionManager`): the finder's sound then stays where the thing is when the person
/// turns their head but not the phone.
///
/// Both the phone (CoreMotion device motion) and the AirPods report a rotation rate and gravity in
/// their own axes. The turn about the vertical is the rotation rate along "up" (−gravity), whatever
/// way the device is held (`YawIntegrator`); integrating both from the finder's start and taking the
/// difference gives the head's turn relative to the phone. Gyro drift is about a degree a minute,
/// nothing over a two-minute search. Without such AirPods `headTurn` stays 0 (plain HRTF / stereo).
final class HeadTracker {
    private let headphones = CMHeadphoneMotionManager()
    private let phone = CMMotionManager()
    private var head = YawIntegrator()
    private var device = YawIntegrator()
    private var lastHeadSample = -Double.infinity
    private(set) var isRunning = false

    /// Degrees the head has turned to the left of the phone; 0 when the AirPods are silent.
    var headTurn: Double {
        guard ProcessInfo.processInfo.systemUptime - lastHeadSample < 1 else { return 0 }
        return (head.yaw - device.yaw) * 180 / .pi
    }

    func start() {
        guard !isRunning, headphones.isDeviceMotionAvailable, phone.isDeviceMotionAvailable else { return }
        // Not asked for at all when the person never allowed Motion & Fitness: plain 3D sound then.
        guard CMHeadphoneMotionManager.authorizationStatus() != .denied,
              CMHeadphoneMotionManager.authorizationStatus() != .restricted else { return }
        isRunning = true
        head = YawIntegrator()
        device = YawIntegrator()
        phone.deviceMotionUpdateInterval = 1.0 / 50
        phone.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let motion else { return }
            let sample = YawIntegrator.Sample(motion)
            MainActor.assumeIsolated { self?.device.add(sample) }
        }
        headphones.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let motion else { return }
            let sample = YawIntegrator.Sample(motion)
            MainActor.assumeIsolated {
                self?.head.add(sample)
                self?.lastHeadSample = ProcessInfo.processInfo.systemUptime
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        headphones.stopDeviceMotionUpdates()
        phone.stopDeviceMotionUpdates()
        isRunning = false
    }
}

/// Turn about the vertical axis (radians, counter-clockwise seen from above = to the left), from a
/// stream of rotation rates and gravity vectors in the device's own axes. Pure: unit-tested.
nonisolated struct YawIntegrator: Sendable, Equatable {
    nonisolated struct Sample: Sendable, Equatable {
        /// Seconds.
        var t: Double
        /// rad/s, device axes.
        var rotation: Vector3
        /// g, device axes (points down).
        var gravity: Vector3

        init(t: Double, rotation: Vector3, gravity: Vector3) {
            self.t = t
            self.rotation = rotation
            self.gravity = gravity
        }

        init(_ motion: CMDeviceMotion) {
            self.init(t: motion.timestamp,
                      rotation: Vector3(x: motion.rotationRate.x, y: motion.rotationRate.y, z: motion.rotationRate.z),
                      gravity: Vector3(x: motion.gravity.x, y: motion.gravity.y, z: motion.gravity.z))
        }

        /// The rotation rate about "up" (−gravity): positive when turning left.
        var yawRate: Double {
            let norm = gravity.length
            guard norm > 0.1 else { return 0 }
            return -rotation.dot(gravity) / norm
        }
    }

    private(set) var yaw = 0.0
    private var lastTime: Double?

    mutating func add(_ sample: Sample) {
        defer { lastTime = sample.t }
        guard let lastTime else { return }
        let dt = sample.t - lastTime
        guard dt > 0, dt < 0.5 else { return } // a gap: don't guess what happened in it
        yaw += sample.yawRate * dt
    }
}
