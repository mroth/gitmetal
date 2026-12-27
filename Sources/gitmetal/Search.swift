import Foundation
import Metal

enum VariantEncoding: UInt32 {
    case hex = 0         // 4 bits per byte, 16 bytes = 64-bit search space
    case whitespace = 1  // 1 bit per byte, 48 bytes = 48-bit search space
}

enum MetalSearcherError: LocalizedError {
    case unavailable
    case commandQueueCreationFailed
    case dispatchFailed(String)
    case searchSpaceExhausted

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "Metal is not available on this machine"
        case .commandQueueCreationFailed:
            return "Could not create a Metal command queue"
        case .dispatchFailed(let message):
            return "Metal dispatch failed: \(message)"
        case .searchSpaceExhausted:
            return "Exhausted the UInt64 search space without a match"
        }
    }
}

struct ProgressSnapshot {
    let attempts: UInt64
    let elapsed: Duration
    let lastRateMH: Double
    let averageRateMH: Double
}

struct BenchmarkResult {
    let attempts: UInt64
    let elapsed: Duration

    var averageMHPerSecond: Double {
        let seconds = elapsed.seconds
        guard seconds > 0 else { return 0 }
        return Double(attempts) / seconds / 1_000_000
    }
}

struct SearchResult {
    let counter: UInt64
    let attempts: UInt64
    let elapsed: Duration

    var averageRateMH: Double {
        let seconds = elapsed.seconds
        guard seconds > 0 else { return 0 }
        return Double(attempts) / seconds / 1_000_000
    }
}

private extension Duration {
    var seconds: Double {
        let c = self.components
        return Double(c.seconds) + Double(c.attoseconds) * 1e-18
    }
}

final class MetalSearcher {
    private static let iterationsPerThread: UInt32 = 8
    private static let benchmarkDuration: Duration = .seconds(5)
    private static let progressRefreshInterval: Duration = .milliseconds(100)
    private static let benchmarkPrecisionBits: UInt32 = 36
    private static let benchmarkTarget: [UInt32] = Array(repeating: 0, count: 8)

    private struct PipelineShape: Hashable {
        let format: ObjectFormat
        let chunkCount: UInt32
        let variantWordIndex: UInt32
        let variantByteOffset: UInt32
        let variantByteCount: UInt32
        let variantEncoding: VariantEncoding
    }

    private struct SearchResources {
        let pipeline: MTLComputePipelineState
        let messageBuffer: MTLBuffer
        let stateBuffer: MTLBuffer
        let roundInputsBuffer: MTLBuffer
        let variantBytes: [UInt8]
        let foundBuffer: MTLBuffer
        let resultBuffer: MTLBuffer
    }

    private struct DispatchConfiguration {
        let threadsPerThreadgroup: MTLSize
        let candidatesPerDispatch: UInt64
    }

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let library: MTLLibrary
    private let commandBufferDescriptor: MTLCommandBufferDescriptor
    private let clock = ContinuousClock()
    private var pipelineCache: [PipelineShape: MTLComputePipelineState] = [:]

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw MetalSearcherError.unavailable
        }
        let queueDescriptor = MTLCommandQueueDescriptor()
        guard let queue = device.makeCommandQueue(descriptor: queueDescriptor) else {
            throw MetalSearcherError.commandQueueCreationFailed
        }
        let source = String(decoding: PackageResources.PrefixSearch_metal, as: UTF8.self)

        self.device = device
        self.queue = queue
        device.shouldMaximizeConcurrentCompilation = true
        self.library = try device.makeLibrary(source: source, options: nil)
        let commandBufferDescriptor = MTLCommandBufferDescriptor()
        commandBufferDescriptor.retainedReferences = false
        self.commandBufferDescriptor = commandBufferDescriptor
    }

    func search(
        objectWithHeader: Data,
        prefix: String,
        placeholderOffset: Int,
        start: UInt64,
        globalSize: Int,
        encoding: VariantEncoding = .hex,
        format: ObjectFormat,
        progress: ((ProgressSnapshot, Int) -> Void)? = nil
    ) throws -> SearchResult {
        let resources = try makeSearchResources(
            objectWithHeader: objectWithHeader,
            placeholderOffset: placeholderOffset,
            encoding: encoding,
            format: format
        )
        let dispatchConfiguration = makeDispatchConfiguration(
            pipeline: resources.pipeline,
            globalSize: globalSize
        )
        let (targetWords, precisionBits) = try makeTarget(prefix: prefix, hexLength: format.hexLength)

        var currentStart = start
        let searchStarted = clock.now
        var lastTimestamp = searchStarted
        var lastAttempts: UInt64 = 0

        while true {
            if let found = try runDispatch(
                resources: resources,
                targetWords: targetWords,
                precisionBits: UInt32(precisionBits),
                startValue: currentStart,
                globalSize: globalSize,
                dispatchConfiguration: dispatchConfiguration
            ) {
                let elapsed = searchStarted.duration(to: clock.now)
                let attempts = found &- start &+ 1
                return SearchResult(counter: found, attempts: attempts, elapsed: elapsed)
            }

            if let progress {
                let attempts = currentStart &+ dispatchConfiguration.candidatesPerDispatch &- start
                let now = clock.now
                if lastTimestamp.duration(to: now) >= Self.progressRefreshInterval {
                    let elapsed = searchStarted.duration(to: now)
                    let deltaElapsed = lastTimestamp.duration(to: now)
                    let deltaAttempts = attempts &- lastAttempts
                    let snapshot = ProgressSnapshot(
                        attempts: attempts,
                        elapsed: elapsed,
                        lastRateMH: deltaElapsed.seconds > 0 ? Double(deltaAttempts) / deltaElapsed.seconds / 1_000_000 : 0,
                        averageRateMH: elapsed.seconds > 0 ? Double(attempts) / elapsed.seconds / 1_000_000 : 0
                    )
                    progress(snapshot, precisionBits)
                    lastTimestamp = now
                    lastAttempts = attempts
                }
            }

            if currentStart > UInt64.max - dispatchConfiguration.candidatesPerDispatch {
                throw MetalSearcherError.searchSpaceExhausted
            }
            currentStart += dispatchConfiguration.candidatesPerDispatch
        }
    }

    func benchmark(
        objectWithHeader: Data,
        placeholderOffset: Int,
        globalSize: Int,
        encoding: VariantEncoding = .hex,
        format: ObjectFormat,
        progress: ((ProgressSnapshot, Double) -> Void)? = nil
    ) throws -> BenchmarkResult {
        let resources = try makeSearchResources(
            objectWithHeader: objectWithHeader,
            placeholderOffset: placeholderOffset,
            encoding: encoding,
            format: format
        )
        let dispatchConfiguration = makeDispatchConfiguration(
            pipeline: resources.pipeline,
            globalSize: globalSize
        )

        let started = clock.now
        var currentStart: UInt64 = 0
        var attempts: UInt64 = 0
        var lastTimestamp = started

        while started.duration(to: clock.now) < Self.benchmarkDuration {
            _ = try runDispatch(
                resources: resources,
                targetWords: Self.benchmarkTarget,
                precisionBits: Self.benchmarkPrecisionBits,
                startValue: currentStart,
                globalSize: globalSize,
                dispatchConfiguration: dispatchConfiguration
            )
            attempts &+= dispatchConfiguration.candidatesPerDispatch

            let now = clock.now
            if let progress, lastTimestamp.duration(to: now) >= Self.progressRefreshInterval {
                let elapsed = started.duration(to: now)
                progress(
                    ProgressSnapshot(
                        attempts: attempts,
                        elapsed: elapsed,
                        lastRateMH: 0,
                        averageRateMH: elapsed.seconds > 0 ? Double(attempts) / elapsed.seconds / 1_000_000 : 0
                    ),
                    min(100, (elapsed.seconds / Self.benchmarkDuration.seconds) * 100)
                )
                lastTimestamp = now
            }

            if currentStart > UInt64.max - dispatchConfiguration.candidatesPerDispatch {
                break
            }
            currentStart &+= dispatchConfiguration.candidatesPerDispatch
        }

        return BenchmarkResult(
            attempts: attempts,
            elapsed: started.duration(to: clock.now)
        )
    }

    func deviceName() -> String {
        device.name
    }

    private func makeSearchResources(
        objectWithHeader: Data,
        placeholderOffset: Int,
        encoding: VariantEncoding = .hex,
        format: ObjectFormat
    ) throws -> SearchResources {
        let layout = prepareSearchLayout(
            data: objectWithHeader,
            placeholderOffset: placeholderOffset,
            placeholderByteCount: encoding == .hex ? 16 : 48,
            format: format
        )
        let shape = PipelineShape(
            format: format,
            chunkCount: UInt32(layout.tailWords.count / 16),
            variantWordIndex: UInt32(layout.variantWordIndex),
            variantByteOffset: UInt32(layout.variantByteOffset),
            variantByteCount: UInt32(layout.variantByteCount),
            variantEncoding: encoding
        )
        let pipeline = try specializedPipeline(for: shape)

        guard let messageBuffer = device.makeBuffer(copying: layout.tailWords) else {
            throw MetalSearcherError.dispatchFailed("failed to allocate message buffer")
        }
        guard let stateBuffer = device.makeBuffer(copying: layout.prefixState) else {
            throw MetalSearcherError.dispatchFailed("failed to allocate initial state buffer")
        }
        guard let roundInputsBuffer = device.makeBuffer(copying: layout.tailRoundInputs) else {
            throw MetalSearcherError.dispatchFailed("failed to allocate round inputs buffer")
        }
        guard let foundBuffer = device.makeBuffer(length: MemoryLayout<UInt32>.stride, options: .storageModeShared) else {
            throw MetalSearcherError.dispatchFailed("failed to allocate result flag buffer")
        }
        guard let resultBuffer = device.makeBuffer(length: MemoryLayout<UInt64>.stride, options: .storageModeShared) else {
            throw MetalSearcherError.dispatchFailed("failed to allocate result value buffer")
        }

        return SearchResources(
            pipeline: pipeline,
            messageBuffer: messageBuffer,
            stateBuffer: stateBuffer,
            roundInputsBuffer: roundInputsBuffer,
            variantBytes: layout.variantBytes,
            foundBuffer: foundBuffer,
            resultBuffer: resultBuffer
        )
    }

    private func makeDispatchConfiguration(
        pipeline: MTLComputePipelineState,
        globalSize: Int
    ) -> DispatchConfiguration {
        let threadsPerGroupWidth = min(
            pipeline.maxTotalThreadsPerThreadgroup,
            max(pipeline.threadExecutionWidth, pipeline.threadExecutionWidth * 8)
        )

        return DispatchConfiguration(
            threadsPerThreadgroup: MTLSize(width: threadsPerGroupWidth, height: 1, depth: 1),
            candidatesPerDispatch: UInt64(globalSize) * UInt64(Self.iterationsPerThread)
        )
    }

    private func specializedPipeline(for shape: PipelineShape) throws -> MTLComputePipelineState {
        if let cached = pipelineCache[shape] {
            return cached
        }

        let constants = MTLFunctionConstantValues()
        var chunkCount = shape.chunkCount
        var variantWordIndex = shape.variantWordIndex
        var variantByteOffset = shape.variantByteOffset
        var iterationsPerThread = Self.iterationsPerThread
        var variantByteCount = shape.variantByteCount
        var variantEncoding = shape.variantEncoding.rawValue
        var isSHA256 = shape.format == .sha256

        constants.setConstantValue(&chunkCount, type: .uint, index: 0)
        constants.setConstantValue(&variantWordIndex, type: .uint, index: 1)
        constants.setConstantValue(&variantByteOffset, type: .uint, index: 2)
        constants.setConstantValue(&iterationsPerThread, type: .uint, index: 3)
        constants.setConstantValue(&variantByteCount, type: .uint, index: 4)
        constants.setConstantValue(&variantEncoding, type: .uint, index: 5)
        constants.setConstantValue(&isSHA256, type: .bool, index: 6)

        let function = try library.makeFunction(name: "prefixSearch", constantValues: constants)
        let pipeline = try device.makeComputePipelineState(function: function)
        pipelineCache[shape] = pipeline
        return pipeline
    }

    private func runDispatch(
        resources: SearchResources,
        targetWords: [UInt32],
        precisionBits: UInt32,
        startValue: UInt64,
        globalSize: Int,
        dispatchConfiguration: DispatchConfiguration
    ) throws -> UInt64? {
        guard
            let commandBuffer = queue.makeCommandBuffer(descriptor: commandBufferDescriptor),
            let encoder = commandBuffer.makeComputeCommandEncoder()
        else {
            throw MetalSearcherError.dispatchFailed("failed to create command encoder")
        }

        resources.foundBuffer.contents().storeBytes(of: UInt32(0), as: UInt32.self)
        resources.resultBuffer.contents().storeBytes(of: UInt64(0), as: UInt64.self)
        encoder.setComputePipelineState(resources.pipeline)
        encoder.setBuffer(resources.messageBuffer, offset: 0, index: 0)
        encoder.setBuffer(resources.stateBuffer, offset: 0, index: 1)

        var precisionBitsValue = precisionBits
        var dispatchStartValue = startValue
        var threadsInGrid = UInt32(globalSize)

        targetWords.withUnsafeBytes {
            encoder.setBytes($0.baseAddress!, length: $0.count, index: 2)
        }
        encoder.setBytes(&precisionBitsValue, length: MemoryLayout<UInt32>.stride, index: 3)
        encoder.setBytes(&dispatchStartValue, length: MemoryLayout<UInt64>.stride, index: 4)
        encoder.setBytes(&threadsInGrid, length: MemoryLayout<UInt32>.stride, index: 5)
        resources.variantBytes.withUnsafeBytes {
            encoder.setBytes($0.baseAddress!, length: $0.count, index: 6)
        }
        encoder.setBuffer(resources.foundBuffer, offset: 0, index: 7)
        encoder.setBuffer(resources.resultBuffer, offset: 0, index: 8)
        encoder.setBuffer(resources.roundInputsBuffer, offset: 0, index: 9)

        let threads = MTLSize(width: globalSize, height: 1, depth: 1)
        encoder.dispatchThreads(threads, threadsPerThreadgroup: dispatchConfiguration.threadsPerThreadgroup)
        encoder.endEncoding()

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        if let error = commandBuffer.error {
            throw MetalSearcherError.dispatchFailed(error.localizedDescription)
        }

        let found = resources.foundBuffer.contents().load(as: UInt32.self)
        return found != 0 ? resources.resultBuffer.contents().load(as: UInt64.self) : nil
    }

    private func makeTarget(prefix: String, hexLength: Int) throws -> ([UInt32], Int) {
        guard prefix.allSatisfy(\.isHexDigit) else {
            throw CLIError("Prefix must be hexadecimal")
        }

        let padded = prefix.padding(toLength: hexLength, withPad: "0", startingAt: 0)
        let words = try stride(from: 0, to: hexLength, by: 8).map { index in
            let start = padded.index(padded.startIndex, offsetBy: index)
            let end = padded.index(start, offsetBy: 8)
            guard let word = UInt32(padded[start..<end], radix: 16) else {
                throw CLIError("Invalid hex in prefix")
            }
            return word
        }
        return (words, prefix.count * 4)
    }
}

private extension MTLDevice {
    func makeBuffer(copying data: Data) -> MTLBuffer? {
        guard !data.isEmpty else { return nil }
        return data.withUnsafeBytes { rawBuffer in
            makeBuffer(bytes: rawBuffer.baseAddress!, length: rawBuffer.count, options: .storageModeShared)
        }
    }

    func makeBuffer<T>(copying array: [T]) -> MTLBuffer? {
        guard !array.isEmpty else { return nil }
        return array.withUnsafeBytes { rawBuffer in
            makeBuffer(bytes: rawBuffer.baseAddress!, length: rawBuffer.count, options: .storageModeShared)
        }
    }

}

