import AVFoundation

/// Owns the AVCaptureSession: back wide camera, 1920x1080 at 30 fps, BGRA frames, rotated to
/// portrait so every later step (Vision, Core ML, the server) sees an upright image.
///
/// An actor whose executor is a private serial queue, because `startRunning()` blocks and
/// must never run on the main thread.
actor CameraController {
    enum CameraError: Error, LocalizedError {
        case permissionDenied
        case noCamera
        case configurationFailed

        var errorDescription: String? {
            let language = AppLanguage.current
            return switch self {
            case .permissionDenied: L10n.string("Camera access is off. Turn it on in Settings.", language)
            case .noCamera: L10n.string("This device has no back camera.", language)
            case .configurationFailed: L10n.string("The camera could not be configured.", language)
            }
        }
    }

    nonisolated let sessionQueue = DispatchSerialQueue(label: "edu.blinder.camera.session", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { sessionQueue.asUnownedSerialExecutor() }

    private let session: AVCaptureSession
    private let output = AVCaptureVideoDataOutput()
    private var isConfigured = false
    /// Key-value observations of the lens (Warnings/ObstacleAhead.swift: LensReading).
    private var lensObservations: [NSKeyValueObservation] = []

    /// The same capture session, for the on-screen preview only (UI/CameraPreview.swift).
    ///
    /// `AVCaptureSession` is not Sendable, so this actor alone configures, starts and stops it.
    /// The preview only hands this reference to an `AVCaptureVideoPreviewLayer` on the main
    /// thread, which AVFoundation supports; nothing else may use it from outside the actor.
    nonisolated(unsafe) let previewSession: AVCaptureSession

    init() {
        let session = AVCaptureSession()
        self.session = session
        previewSession = session
    }

    /// Frames are delivered to `delegate` on `frameQueue` (the frame pipeline's queue).
    func start(delegate: any AVCaptureVideoDataOutputSampleBufferDelegate, frameQueue: DispatchQueue) async throws {
        guard await AVCaptureDevice.requestAccess(for: .video) else { throw CameraError.permissionDenied }
        if !isConfigured {
            try configure()
            isConfigured = true
            publishOptics()
        }
        output.setSampleBufferDelegate(delegate, queue: frameQueue)
        if !session.isRunning {
            session.startRunning()
        }
        Log.camera.info("Camera running")
    }

    func stop() {
        if session.isRunning {
            session.stopRunning()
        }
        output.setSampleBufferDelegate(nil, queue: nil)
    }

    /// The camera's field of view, for distances from box sizes (Detection/Distance.swift). Read
    /// once the configuration is committed, so it is the 1080p format's.
    private func publishOptics() {
        guard let device = session.inputs.compactMap({ ($0 as? AVCaptureDeviceInput)?.device }).first else { return }
        let degrees = Double(device.activeFormat.videoFieldOfView)
        guard degrees > 1 else { return }
        CameraOptics.current = CameraOptics(landscapeHorizontalFOV: degrees)
        Log.camera.info("Field of view: \(degrees, privacy: .public) degrees across the sensor's long side")
    }

    private func configure() throws {
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            throw CameraError.noCamera
        }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        // 1080p: the family's live view is Full HD (docs/STREAMING.md). Vision and Core ML scale
        // their inputs down themselves, so detection costs about the same.
        session.sessionPreset = .hd1920x1080

        let input = try AVCaptureDeviceInput(device: camera)
        guard session.canAddInput(input) else { throw CameraError.configurationFailed }
        session.addInput(input)

        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        // A late frame is useless for a live description: drop it rather than queue it.
        output.alwaysDiscardsLateVideoFrames = true
        guard session.canAddOutput(output) else { throw CameraError.configurationFailed }
        session.addOutput(output)

        if let connection = output.connection(with: .video) {
            // Portrait: the hardware rotates the buffers, so frames arrive 1080x1920.
            if connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
            if connection.isVideoStabilizationSupported {
                connection.preferredVideoStabilizationMode = .standard
            }
        }

        try camera.lockForConfiguration()
        camera.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
        camera.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
        // Focus on the centre of the picture (what is straight ahead), not on faces: the obstacle
        // warning reads the lens position as a distance (Warnings/ObstacleAhead.swift).
        if camera.isFocusPointOfInterestSupported {
            camera.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5)
        }
        if camera.isFaceDrivenAutoFocusEnabled {
            camera.automaticallyAdjustsFaceDrivenAutoFocusEnabled = false
            camera.isFaceDrivenAutoFocusEnabled = false
        }
        if camera.isFocusModeSupported(.continuousAutoFocus) {
            camera.focusMode = .continuousAutoFocus
        }
        if camera.isLowLightBoostSupported {
            camera.automaticallyEnablesLowLightBoostWhenAvailable = true
        }
        // Sharper frames while walking (12-01): indoors auto exposure went up to 1/30 s and a moving
        // hand smeared every frame. 1/60 s at most; the camera raises ISO instead (a little grain,
        // which the encoder and the detectors handle better than motion blur).
        let format = camera.activeFormat
        let cap = CMTime(value: 1, timescale: 60)
        camera.activeMaxExposureDuration = CMTimeClampToRange(
            cap, range: CMTimeRange(start: format.minExposureDuration, end: format.maxExposureDuration)
        )
        camera.unlockForConfiguration()
        lensObservations = Self.observeLens(camera)
    }

    /// Publishes the lens position and whether it is moving (LensReading) as the camera reports them.
    /// Nonisolated: the handlers run on the camera's own threads.
    nonisolated private static func observeLens(_ camera: AVCaptureDevice) -> [NSKeyValueObservation] {
        let closest = camera.minimumFocusDistance > 0
            ? Double(camera.minimumFocusDistance) / 1000 : LensDistance.defaultClosestMetres
        let initial = LensReading(position: camera.lensPosition, adjusting: camera.isAdjustingFocus,
                                  lastAdjustEndedAt: nil, closestMetres: closest)
        LensReading.publish({ _ in }, initial: initial)
        Log.camera.info("Lens: closest focus \(closest, privacy: .public) m, position \(camera.lensPosition, privacy: .public)")
        return [
            camera.observe(\.lensPosition, options: [.new]) { @Sendable device, _ in
                let position = device.lensPosition
                LensReading.publish({ $0.position = position }, initial: initial)
            },
            camera.observe(\.isAdjustingFocus, options: [.new]) { @Sendable device, _ in
                let adjusting = device.isAdjustingFocus
                let now = LensReading.hostNow
                LensReading.publish({ reading in
                    if reading.adjusting, !adjusting { reading.lastAdjustEndedAt = now }
                    reading.adjusting = adjusting
                }, initial: initial)
            },
        ]
    }
}
