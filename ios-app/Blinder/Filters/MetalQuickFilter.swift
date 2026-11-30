import CoreVideo
import Metal

/// Runs the three kernels in QuickFilter.metal on a camera frame and turns the per-row partial
/// sums into `FrameScores`.
///
/// The GPU work is encoded with the **Metal 4** API (`MTL4CommandQueue`, command allocators,
/// argument tables, residency sets) on devices that support it — every iPhone that runs
/// iOS 26 with an A14 chip or newer. The iOS simulator SDK contains no Metal 4 API, so there
/// the same kernels run through the classic Metal 3 API. Both paths share the buffers and the
/// shader code; only the command encoding differs.
///
/// Not thread-safe: owned by the `FramePipeline` actor, which calls it one frame at a time.
nonisolated final class MetalQuickFilter {
    static let thumbnailWidth = 64
    static let thumbnailHeight = 36

    let device: any MTLDevice
    private let gpu: any QuickFilterGPU
    private let resources: QuickFilterResources
    private var textureCache: CVMetalTextureCache?
    private var hasReference = false

    /// "Metal 4" or "Metal 3", shown on the status screen.
    var apiName: String { gpu.apiName }

    init?(device: (any MTLDevice)? = MTLCreateSystemDefaultDevice(), allowMetal4: Bool = true) {
        guard let device,
              let library = try? device.makeDefaultLibrary(bundle: .main),
              let resources = QuickFilterResources(device: device)
        else { return nil }
        self.device = device
        self.resources = resources

        if let gpu = Self.makeGPU(device: device, library: library, resources: resources, allowMetal4: allowMetal4) {
            self.gpu = gpu
        } else {
            return nil
        }
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCache)
    }

    /// Metal 4 when the GPU supports it, otherwise Metal 3.
    private static func makeGPU(
        device: any MTLDevice, library: any MTLLibrary, resources: QuickFilterResources, allowMetal4: Bool
    ) -> (any QuickFilterGPU)? {
        #if !targetEnvironment(simulator)
        // The simulator SDK has no Metal 4 API at all, so this branch only exists on devices.
        if allowMetal4, device.supportsFamily(.metal4),
           let metal4 = Metal4QuickFilterGPU(device: device, library: library, resources: resources) {
            return metal4
        }
        #endif
        return Metal3QuickFilterGPU(device: device, library: library, resources: resources)
    }

    /// Scores one BGRA camera frame. Returns nil if the GPU could not run.
    func analyze(_ pixelBuffer: CVPixelBuffer) -> FrameScores? {
        guard let textureCache else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        var cvTexture: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, textureCache, pixelBuffer, nil, .bgra8Unorm, width, height, 0, &cvTexture
        )
        // `cvTexture` must stay alive until the GPU is done; analyze(texture:) waits for that.
        guard let cvTexture, let texture = CVMetalTextureGetTexture(cvTexture) else { return nil }
        let scores = analyze(texture: texture)
        CVMetalTextureCacheFlush(textureCache, 0)
        return scores
    }

    /// Scores a texture (used directly by the unit tests with synthetic images).
    func analyze(texture: any MTLTexture) -> FrameScores? {
        // Sample every 2nd pixel on large frames (every 3rd on 1080p): same answer, far less work,
        // and the same ~640-sample grid on the long side, so the sharpness thresholds calibrated on
        // 720p frames still hold at 1080p.
        let longSide = max(texture.width, texture.height)
        let step = longSide >= 1600 ? 3 : longSide >= 960 ? 2 : 1
        let rows = texture.height / step - 2
        guard rows > 0, rows <= QuickFilterResources.maxRows, texture.width / step > 2 else { return nil }

        resources.setStatsParams(StatsParams(
            width: UInt32(texture.width), height: UInt32(texture.height), step: UInt32(step), rows: UInt32(rows)
        ))
        resources.setThumbParams(ThumbParams(
            width: UInt32(texture.width), height: UInt32(texture.height),
            thumbWidth: UInt32(Self.thumbnailWidth), thumbHeight: UInt32(Self.thumbnailHeight)
        ))

        let job = QuickFilterJob(texture: texture, statsRows: rows, compareWithReference: hasReference)
        guard gpu.run(job) else { return nil }
        return readScores(rows: rows)
    }

    /// The frame just analyzed was sent: it becomes the reference for "is this new?".
    func markKept() {
        resources.copyCurrentThumbnailToReference()
        hasReference = true
    }

    /// Forget the reference (camera restarted).
    func reset() {
        hasReference = false
    }

    private func readScores(rows: Int) -> FrameScores {
        var lapSum = 0.0, lapSquares = 0.0, lumaSum = 0.0, count = 0.0
        for partial in resources.partials(rows: rows) {
            lapSum += Double(partial.x)
            lapSquares += Double(partial.y)
            lumaSum += Double(partial.z)
            count += Double(partial.w)
        }
        guard count > 0 else { return FrameScores(sharpness: 0, brightness: 0, novelty: 1) }
        let mean = lapSum / count
        let variance = max(0, lapSquares / count - mean * mean)

        var novelty = 1.0
        if hasReference {
            let pixels = Double(Self.thumbnailWidth * Self.thumbnailHeight)
            novelty = resources.rowDifferences().reduce(0) { $0 + Double($1) } / pixels
        }
        return FrameScores(sharpness: variance, brightness: lumaSum / count, novelty: novelty)
    }
}

// MARK: - Shared GPU resources

/// Mirrors `StatsParams` in QuickFilter.metal.
nonisolated struct StatsParams {
    var width: UInt32
    var height: UInt32
    var step: UInt32
    var rows: UInt32
}

/// Mirrors `ThumbParams` in QuickFilter.metal.
nonisolated struct ThumbParams {
    var width: UInt32
    var height: UInt32
    var thumbWidth: UInt32
    var thumbHeight: UInt32
}

/// The buffers every kernel reads or writes. Shared memory, so the CPU reads results directly.
nonisolated final class QuickFilterResources {
    static let maxRows = 2048
    let partials: any MTLBuffer          // float4 per row: Laplacian sum, sum of squares, luma sum, count
    let statsParams: any MTLBuffer
    let thumbParams: any MTLBuffer
    let currentThumbnail: any MTLBuffer  // 64x36 floats
    let referenceThumbnail: any MTLBuffer
    let rowDifference: any MTLBuffer     // one float per thumbnail row

    var all: [any MTLBuffer] {
        [partials, statsParams, thumbParams, currentThumbnail, referenceThumbnail, rowDifference]
    }

    init?(device: any MTLDevice) {
        let thumbBytes = MetalQuickFilter.thumbnailWidth * MetalQuickFilter.thumbnailHeight * MemoryLayout<Float>.stride
        guard let partials = device.makeBuffer(length: Self.maxRows * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared),
              let statsParams = device.makeBuffer(length: MemoryLayout<StatsParams>.stride, options: .storageModeShared),
              let thumbParams = device.makeBuffer(length: MemoryLayout<ThumbParams>.stride, options: .storageModeShared),
              let current = device.makeBuffer(length: thumbBytes, options: .storageModeShared),
              let reference = device.makeBuffer(length: thumbBytes, options: .storageModeShared),
              let rowDifference = device.makeBuffer(
                  length: MetalQuickFilter.thumbnailHeight * MemoryLayout<Float>.stride, options: .storageModeShared
              )
        else { return nil }
        self.partials = partials
        self.statsParams = statsParams
        self.thumbParams = thumbParams
        currentThumbnail = current
        referenceThumbnail = reference
        self.rowDifference = rowDifference
    }

    func setStatsParams(_ params: StatsParams) {
        statsParams.contents().storeBytes(of: params, as: StatsParams.self)
    }

    func setThumbParams(_ params: ThumbParams) {
        thumbParams.contents().storeBytes(of: params, as: ThumbParams.self)
    }

    func partials(rows: Int) -> UnsafeBufferPointer<SIMD4<Float>> {
        UnsafeBufferPointer(start: partials.contents().assumingMemoryBound(to: SIMD4<Float>.self), count: rows)
    }

    func rowDifferences() -> UnsafeBufferPointer<Float> {
        UnsafeBufferPointer(
            start: rowDifference.contents().assumingMemoryBound(to: Float.self),
            count: MetalQuickFilter.thumbnailHeight
        )
    }

    func copyCurrentThumbnailToReference() {
        referenceThumbnail.contents().copyMemory(from: currentThumbnail.contents(), byteCount: currentThumbnail.length)
    }
}

/// One analysis pass to encode.
nonisolated struct QuickFilterJob {
    let texture: any MTLTexture
    let statsRows: Int
    let compareWithReference: Bool

    var statsThreadgroups: (groups: MTLSize, perGroup: MTLSize) {
        let width = 64
        return (MTLSize(width: (statsRows + width - 1) / width, height: 1, depth: 1), MTLSize(width: width, height: 1, depth: 1))
    }

    var thumbnailThreadgroups: (groups: MTLSize, perGroup: MTLSize) {
        let perGroup = MTLSize(width: 16, height: 4, depth: 1)
        let groups = MTLSize(
            width: (MetalQuickFilter.thumbnailWidth + 15) / 16,
            height: (MetalQuickFilter.thumbnailHeight + 3) / 4,
            depth: 1
        )
        return (groups, perGroup)
    }

    var differenceThreadgroups: (groups: MTLSize, perGroup: MTLSize) {
        (MTLSize(width: 1, height: 1, depth: 1), MTLSize(width: MetalQuickFilter.thumbnailHeight, height: 1, depth: 1))
    }
}

/// Encodes and runs one `QuickFilterJob`, waiting until the GPU is done.
nonisolated protocol QuickFilterGPU: AnyObject {
    var apiName: String { get }
    func run(_ job: QuickFilterJob) -> Bool
}

// MARK: - Metal 4 (devices only: the simulator SDK does not contain the Metal 4 API)

#if !targetEnvironment(simulator)
nonisolated final class Metal4QuickFilterGPU: QuickFilterGPU {
    let apiName = "Metal 4"
    private let queue: any MTL4CommandQueue
    private let allocator: any MTL4CommandAllocator
    private let commandBuffer: any MTL4CommandBuffer
    private let residency: any MTLResidencySet
    private let event: any MTLSharedEvent
    private var eventValue: UInt64 = 0
    private let rowStats: any MTLComputePipelineState
    private let thumbnail: any MTLComputePipelineState
    private let difference: any MTLComputePipelineState
    // Metal 4 binds resources through argument tables: one per kernel, filled once.
    private let statsTable: any MTL4ArgumentTable
    private let thumbnailTable: any MTL4ArgumentTable
    private let differenceTable: any MTL4ArgumentTable

    init?(device: any MTLDevice, library: any MTLLibrary, resources: QuickFilterResources) {
        do {
            guard let queue = device.makeMTL4CommandQueue(),
                  let allocator = device.makeCommandAllocator(),
                  let commandBuffer = device.makeCommandBuffer(),
                  let event = device.makeSharedEvent()
            else { return nil }
            self.queue = queue
            self.allocator = allocator
            self.commandBuffer = commandBuffer
            self.event = event

            // Pipelines are compiled with the Metal 4 compiler object.
            let compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
            func pipeline(_ name: String) throws -> any MTLComputePipelineState {
                let function = MTL4LibraryFunctionDescriptor()
                function.name = name
                function.library = library
                let descriptor = MTL4ComputePipelineDescriptor()
                descriptor.computeFunctionDescriptor = function
                return try compiler.makeComputePipelineState(descriptor: descriptor)
            }
            rowStats = try pipeline("rowStats")
            thumbnail = try pipeline("lumaThumbnail")
            difference = try pipeline("thumbnailDifference")

            let tableDescriptor = MTL4ArgumentTableDescriptor()
            tableDescriptor.maxBufferBindCount = 4
            tableDescriptor.maxTextureBindCount = 1
            statsTable = try device.makeArgumentTable(descriptor: tableDescriptor)
            thumbnailTable = try device.makeArgumentTable(descriptor: tableDescriptor)
            differenceTable = try device.makeArgumentTable(descriptor: tableDescriptor)

            statsTable.setAddress(resources.partials.gpuAddress, index: 0)
            statsTable.setAddress(resources.statsParams.gpuAddress, index: 1)
            thumbnailTable.setAddress(resources.currentThumbnail.gpuAddress, index: 0)
            thumbnailTable.setAddress(resources.thumbParams.gpuAddress, index: 1)
            differenceTable.setAddress(resources.currentThumbnail.gpuAddress, index: 0)
            differenceTable.setAddress(resources.referenceThumbnail.gpuAddress, index: 1)
            differenceTable.setAddress(resources.rowDifference.gpuAddress, index: 2)
            differenceTable.setAddress(resources.thumbParams.gpuAddress, index: 3)

            // Metal 4 makes residency explicit: every buffer the GPU touches is in this set.
            residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
            for buffer in resources.all {
                residency.addAllocation(buffer)
            }
            residency.commit()
            queue.addResidencySet(residency)
        } catch {
            Log.pipeline.error("Metal 4 setup failed, falling back to Metal 3: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func run(_ job: QuickFilterJob) -> Bool {
        // The camera texture is new for every frame, so it joins the residency set for one pass.
        residency.addAllocation(job.texture)
        residency.commit()
        defer {
            residency.removeAllocation(job.texture)
            residency.commit()
        }

        allocator.reset()
        commandBuffer.beginCommandBuffer(allocator: allocator)
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            commandBuffer.endCommandBuffer()
            return false
        }

        statsTable.setTexture(job.texture.gpuResourceID, index: 0)
        encoder.setArgumentTable(statsTable)
        encoder.setComputePipelineState(rowStats)
        let stats = job.statsThreadgroups
        encoder.dispatchThreadgroups(threadgroupsPerGrid: stats.groups, threadsPerThreadgroup: stats.perGroup)

        thumbnailTable.setTexture(job.texture.gpuResourceID, index: 0)
        encoder.setArgumentTable(thumbnailTable)
        encoder.setComputePipelineState(thumbnail)
        let thumb = job.thumbnailThreadgroups
        encoder.dispatchThreadgroups(threadgroupsPerGrid: thumb.groups, threadsPerThreadgroup: thumb.perGroup)

        if job.compareWithReference {
            // The difference kernel reads the thumbnail the previous dispatch wrote.
            encoder.barrier(afterEncoderStages: .dispatch, beforeEncoderStages: .dispatch, visibilityOptions: .device)
            encoder.setArgumentTable(differenceTable)
            encoder.setComputePipelineState(difference)
            let diff = job.differenceThreadgroups
            encoder.dispatchThreadgroups(threadgroupsPerGrid: diff.groups, threadsPerThreadgroup: diff.perGroup)
        }
        encoder.endEncoding()
        commandBuffer.endCommandBuffer()

        queue.commit([commandBuffer])
        eventValue += 1
        queue.signalEvent(event, value: eventValue)
        // Synchronous by design: the frame pipeline needs the scores before deciding.
        return event.wait(untilSignaledValue: eventValue, timeoutMS: 250)
    }
}
#endif

// MARK: - Metal 3 (simulator and older GPUs)

nonisolated final class Metal3QuickFilterGPU: QuickFilterGPU {
    let apiName = "Metal 3"
    private let queue: any MTLCommandQueue
    private let resources: QuickFilterResources
    private let rowStats: any MTLComputePipelineState
    private let thumbnail: any MTLComputePipelineState
    private let difference: any MTLComputePipelineState

    init?(device: any MTLDevice, library: any MTLLibrary, resources: QuickFilterResources) {
        guard let queue = device.makeCommandQueue(),
              let rowStatsFunction = library.makeFunction(name: "rowStats"),
              let thumbnailFunction = library.makeFunction(name: "lumaThumbnail"),
              let differenceFunction = library.makeFunction(name: "thumbnailDifference"),
              let rowStats = try? device.makeComputePipelineState(function: rowStatsFunction),
              let thumbnail = try? device.makeComputePipelineState(function: thumbnailFunction),
              let difference = try? device.makeComputePipelineState(function: differenceFunction)
        else { return nil }
        self.queue = queue
        self.resources = resources
        self.rowStats = rowStats
        self.thumbnail = thumbnail
        self.difference = difference
    }

    func run(_ job: QuickFilterJob) -> Bool {
        guard let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeComputeCommandEncoder()
        else { return false }

        encoder.setComputePipelineState(rowStats)
        encoder.setTexture(job.texture, index: 0)
        encoder.setBuffer(resources.partials, offset: 0, index: 0)
        encoder.setBuffer(resources.statsParams, offset: 0, index: 1)
        let stats = job.statsThreadgroups
        encoder.dispatchThreadgroups(stats.groups, threadsPerThreadgroup: stats.perGroup)

        encoder.setComputePipelineState(thumbnail)
        encoder.setBuffer(resources.currentThumbnail, offset: 0, index: 0)
        encoder.setBuffer(resources.thumbParams, offset: 0, index: 1)
        let thumb = job.thumbnailThreadgroups
        encoder.dispatchThreadgroups(thumb.groups, threadsPerThreadgroup: thumb.perGroup)

        if job.compareWithReference {
            encoder.memoryBarrier(scope: .buffers)
            encoder.setComputePipelineState(difference)
            encoder.setBuffer(resources.currentThumbnail, offset: 0, index: 0)
            encoder.setBuffer(resources.referenceThumbnail, offset: 0, index: 1)
            encoder.setBuffer(resources.rowDifference, offset: 0, index: 2)
            encoder.setBuffer(resources.thumbParams, offset: 0, index: 3)
            let diff = job.differenceThreadgroups
            encoder.dispatchThreadgroups(diff.groups, threadsPerThreadgroup: diff.perGroup)
        }
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        return commandBuffer.status == .completed
    }
}
