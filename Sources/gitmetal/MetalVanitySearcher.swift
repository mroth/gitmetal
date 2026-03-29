import Foundation
import Metal

enum MetalSearcherError: LocalizedError {
    case unavailable
    case shaderSourceMissing
    case commandQueueCreationFailed
    case dispatchFailed(String)
    case searchSpaceExhausted

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "Metal is not available on this machine"
        case .shaderSourceMissing:
            return "Could not load the Metal shader source"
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
    let elapsed: TimeInterval
    let lastRateMH: Double
    let averageRateMH: Double
}

struct BenchmarkResult {
    let attempts: UInt64
    let elapsed: TimeInterval

    var averageMHPerSecond: Double {
        guard elapsed > 0 else { return 0 }
        return Double(attempts) / elapsed / 1_000_000
    }
}

final class MetalVanitySearcher {
    private static let iterationsPerThread = 8
    private static let benchmarkDuration: TimeInterval = 5
    private static let benchmarkPrecisionBits: UInt32 = 36
    private static let benchmarkTarget: [UInt32] = [
        0x00000000, 0, 0, 0, 0,
    ]

    private struct PipelineShape: Hashable {
        let chunkCount: UInt32
        let variantWordIndex: UInt32
        let variantByteOffset: UInt32
    }

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let library: MTLLibrary
    private var pipelineCache: [PipelineShape: MTLComputePipelineState] = [:]

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw MetalSearcherError.unavailable
        }
        guard let queue = device.makeCommandQueue() else {
            throw MetalSearcherError.commandQueueCreationFailed
        }

        let sourceURL = Bundle.module.url(forResource: "SHA1PrefixSearch", withExtension: "metal")
        guard
            let sourceURL,
            let source = try? String(contentsOf: sourceURL, encoding: .utf8)
        else {
            throw MetalSearcherError.shaderSourceMissing
        }

        self.library = try device.makeLibrary(source: source, options: nil)
        self.device = device
        self.queue = queue
    }

    func search(
        objectWithHeader: Data,
        prefix: String,
        placeholderOffset: Int,
        start: UInt64,
        globalSize: Int,
        quiet: Bool
    ) throws -> UInt64 {
        let layout = prepareSHA1SearchLayout(data: objectWithHeader, placeholderOffset: placeholderOffset)
        let (targetWords, precisionBits) = try makeTarget(prefix: prefix)
        let shape = PipelineShape(
            chunkCount: UInt32(layout.tailWords.count / 16),
            variantWordIndex: UInt32(layout.variantWordIndex),
            variantByteOffset: UInt32(layout.variantByteOffset)
        )
        let pipeline = try specializedPipeline(for: shape)

        guard let messageBuffer = device.makeBuffer(copying: layout.tailWords) else {
            throw MetalSearcherError.dispatchFailed("failed to allocate message buffer")
        }
        guard let stateBuffer = device.makeBuffer(copying: layout.prefixState) else {
            throw MetalSearcherError.dispatchFailed("failed to allocate initial state buffer")
        }
        guard let foundBuffer = device.makeBuffer(length: MemoryLayout<UInt32>.stride, options: .storageModeShared) else {
            throw MetalSearcherError.dispatchFailed("failed to allocate result flag buffer")
        }
        guard let resultBuffer = device.makeBuffer(length: MemoryLayout<UInt64>.stride, options: .storageModeShared) else {
            throw MetalSearcherError.dispatchFailed("failed to allocate result value buffer")
        }

        let threadsPerGroupWidth = min(
            pipeline.maxTotalThreadsPerThreadgroup,
            max(pipeline.threadExecutionWidth, pipeline.threadExecutionWidth * 8)
        )
        let threadsPerThreadgroup = MTLSize(
            width: threadsPerGroupWidth,
            height: 1,
            depth: 1
        )
        let candidatesPerDispatch = UInt64(globalSize * Self.iterationsPerThread)

        var currentStart = start
        let searchStarted = CFAbsoluteTimeGetCurrent()
        var lastTimestamp = searchStarted
        var lastAttempts: UInt64 = 0

        while true {
            foundBuffer.contents().storeBytes(of: UInt32(0), as: UInt32.self)
            resultBuffer.contents().storeBytes(of: UInt64(0), as: UInt64.self)

            guard let commandBuffer = queue.makeCommandBuffer(),
                  let encoder = commandBuffer.makeComputeCommandEncoder() else {
                throw MetalSearcherError.dispatchFailed("failed to create command encoder")
            }

            encoder.setComputePipelineState(pipeline)
            encoder.setBuffer(messageBuffer, offset: 0, index: 0)
            encoder.setBuffer(stateBuffer, offset: 0, index: 1)

            var precisionBitsValue = UInt32(precisionBits)
            var startValue = currentStart
            var threadsInGrid = UInt32(globalSize)

            targetWords.withUnsafeBytes {
                encoder.setBytes($0.baseAddress!, length: $0.count, index: 2)
            }
            encoder.setBytes(&precisionBitsValue, length: MemoryLayout<UInt32>.stride, index: 3)
            encoder.setBytes(&startValue, length: MemoryLayout<UInt64>.stride, index: 4)
            encoder.setBytes(&threadsInGrid, length: MemoryLayout<UInt32>.stride, index: 5)
            layout.variantBytes.withUnsafeBytes {
                encoder.setBytes($0.baseAddress!, length: $0.count, index: 6)
            }
            encoder.setBuffer(foundBuffer, offset: 0, index: 7)
            encoder.setBuffer(resultBuffer, offset: 0, index: 8)

            let threads = MTLSize(width: globalSize, height: 1, depth: 1)
            encoder.dispatchThreads(threads, threadsPerThreadgroup: threadsPerThreadgroup)
            encoder.endEncoding()

            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()

            if let error = commandBuffer.error {
                throw MetalSearcherError.dispatchFailed(error.localizedDescription)
            }

            let found = foundBuffer.contents().load(as: UInt32.self)
            if found != 0 {
                return resultBuffer.contents().load(as: UInt64.self)
            }

            if !quiet {
                let attempts = currentStart &+ candidatesPerDispatch &- start
                let now = CFAbsoluteTimeGetCurrent()
                if now - lastTimestamp >= 1.0 {
                    let elapsed = now - searchStarted
                    let deltaAttempts = attempts &- lastAttempts
                    let deltaTime = now - lastTimestamp
                    let snapshot = ProgressSnapshot(
                        attempts: attempts,
                        elapsed: elapsed,
                        lastRateMH: deltaTime > 0 ? Double(deltaAttempts) / deltaTime / 1_000_000 : 0,
                        averageRateMH: elapsed > 0 ? Double(attempts) / elapsed / 1_000_000 : 0
                    )
                    printProgress(snapshot, precisionBits: precisionBits)
                    lastTimestamp = now
                    lastAttempts = attempts
                }
            }

            if currentStart > UInt64.max - candidatesPerDispatch {
                throw MetalSearcherError.searchSpaceExhausted
            }
            currentStart += candidatesPerDispatch
        }
    }

    func benchmark(
        objectWithHeader: Data,
        placeholderOffset: Int,
        globalSize: Int
    ) throws -> BenchmarkResult {
        let resources = try makeSearchResources(
            objectWithHeader: objectWithHeader,
            placeholderOffset: placeholderOffset
        )
        let threadsPerGroupWidth = min(
            resources.pipeline.maxTotalThreadsPerThreadgroup,
            max(resources.pipeline.threadExecutionWidth, resources.pipeline.threadExecutionWidth * 8)
        )
        let threadsPerThreadgroup = MTLSize(
            width: threadsPerGroupWidth,
            height: 1,
            depth: 1
        )
        let candidatesPerDispatch = UInt64(globalSize * Self.iterationsPerThread)

        let started = CFAbsoluteTimeGetCurrent()
        var currentStart: UInt64 = 0
        var attempts: UInt64 = 0

        while CFAbsoluteTimeGetCurrent() - started < Self.benchmarkDuration {
            _ = try runDispatch(
                pipeline: resources.pipeline,
                threadsPerThreadgroup: threadsPerThreadgroup,
                globalSize: globalSize,
                messageBuffer: resources.messageBuffer,
                stateBuffer: resources.stateBuffer,
                targetWords: Self.benchmarkTarget,
                precisionBits: Self.benchmarkPrecisionBits,
                startValue: currentStart,
                variantBytes: resources.variantBytes,
                foundBuffer: resources.foundBuffer,
                resultBuffer: resources.resultBuffer
            )
            attempts &+= candidatesPerDispatch

            if currentStart > UInt64.max - candidatesPerDispatch {
                break
            }
            currentStart &+= candidatesPerDispatch
        }

        let elapsed = CFAbsoluteTimeGetCurrent() - started
        return BenchmarkResult(attempts: attempts, elapsed: elapsed)
    }

    func deviceName() -> String {
        device.name
    }

    private func makeSearchResources(
        objectWithHeader: Data,
        placeholderOffset: Int
    ) throws -> (
        pipeline: MTLComputePipelineState,
        messageBuffer: MTLBuffer,
        stateBuffer: MTLBuffer,
        variantBytes: [UInt8],
        foundBuffer: MTLBuffer,
        resultBuffer: MTLBuffer
    ) {
        let layout = prepareSHA1SearchLayout(data: objectWithHeader, placeholderOffset: placeholderOffset)
        let shape = PipelineShape(
            chunkCount: UInt32(layout.tailWords.count / 16),
            variantWordIndex: UInt32(layout.variantWordIndex),
            variantByteOffset: UInt32(layout.variantByteOffset)
        )
        let pipeline = try specializedPipeline(for: shape)

        guard let messageBuffer = device.makeBuffer(copying: layout.tailWords) else {
            throw MetalSearcherError.dispatchFailed("failed to allocate message buffer")
        }
        guard let stateBuffer = device.makeBuffer(copying: layout.prefixState) else {
            throw MetalSearcherError.dispatchFailed("failed to allocate initial state buffer")
        }
        guard let foundBuffer = device.makeBuffer(length: MemoryLayout<UInt32>.stride, options: .storageModeShared) else {
            throw MetalSearcherError.dispatchFailed("failed to allocate result flag buffer")
        }
        guard let resultBuffer = device.makeBuffer(length: MemoryLayout<UInt64>.stride, options: .storageModeShared) else {
            throw MetalSearcherError.dispatchFailed("failed to allocate result value buffer")
        }

        return (
            pipeline: pipeline,
            messageBuffer: messageBuffer,
            stateBuffer: stateBuffer,
            variantBytes: layout.variantBytes,
            foundBuffer: foundBuffer,
            resultBuffer: resultBuffer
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
        var iterationsPerThread = UInt32(Self.iterationsPerThread)

        constants.setConstantValue(&chunkCount, type: .uint, index: 0)
        constants.setConstantValue(&variantWordIndex, type: .uint, index: 1)
        constants.setConstantValue(&variantByteOffset, type: .uint, index: 2)
        constants.setConstantValue(&iterationsPerThread, type: .uint, index: 3)

        let function = try library.makeFunction(name: "sha1PrefixSearch", constantValues: constants)
        let pipeline = try device.makeComputePipelineState(function: function)
        pipelineCache[shape] = pipeline
        return pipeline
    }

    private func runDispatch(
        pipeline: MTLComputePipelineState,
        threadsPerThreadgroup: MTLSize,
        globalSize: Int,
        messageBuffer: MTLBuffer,
        stateBuffer: MTLBuffer,
        targetWords: [UInt32],
        precisionBits: UInt32,
        startValue: UInt64,
        variantBytes: [UInt8],
        foundBuffer: MTLBuffer,
        resultBuffer: MTLBuffer
    ) throws -> UInt64? {
        foundBuffer.contents().storeBytes(of: UInt32(0), as: UInt32.self)
        resultBuffer.contents().storeBytes(of: UInt64(0), as: UInt64.self)

        guard let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw MetalSearcherError.dispatchFailed("failed to create command encoder")
        }

        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(messageBuffer, offset: 0, index: 0)
        encoder.setBuffer(stateBuffer, offset: 0, index: 1)

        var precisionBitsValue = precisionBits
        var dispatchStartValue = startValue
        var threadsInGrid = UInt32(globalSize)

        targetWords.withUnsafeBytes {
            encoder.setBytes($0.baseAddress!, length: $0.count, index: 2)
        }
        encoder.setBytes(&precisionBitsValue, length: MemoryLayout<UInt32>.stride, index: 3)
        encoder.setBytes(&dispatchStartValue, length: MemoryLayout<UInt64>.stride, index: 4)
        encoder.setBytes(&threadsInGrid, length: MemoryLayout<UInt32>.stride, index: 5)
        variantBytes.withUnsafeBytes {
            encoder.setBytes($0.baseAddress!, length: $0.count, index: 6)
        }
        encoder.setBuffer(foundBuffer, offset: 0, index: 7)
        encoder.setBuffer(resultBuffer, offset: 0, index: 8)

        let threads = MTLSize(width: globalSize, height: 1, depth: 1)
        encoder.dispatchThreads(threads, threadsPerThreadgroup: threadsPerThreadgroup)
        encoder.endEncoding()

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        if let error = commandBuffer.error {
            throw MetalSearcherError.dispatchFailed(error.localizedDescription)
        }

        let found = foundBuffer.contents().load(as: UInt32.self)
        return found != 0 ? resultBuffer.contents().load(as: UInt64.self) : nil
    }

    private func makeTarget(prefix: String) throws -> ([UInt32], Int) {
        guard prefix.allSatisfy(\.isHexDigit) else {
            throw CLIError("Prefix must be hexadecimal")
        }

        let padded = prefix.padding(toLength: 40, withPad: "0", startingAt: 0)
        let words = stride(from: 0, to: 40, by: 8).map { index in
            UInt32(padded[padded.index(padded.startIndex, offsetBy: index)..<padded.index(padded.startIndex, offsetBy: index + 8)], radix: 16)!
        }
        return (words, prefix.count * 4)
    }

    private func printProgress(_ snapshot: ProgressSnapshot, precisionBits: Int) {
        let optimistic = 100.0 * (1.0 - Double(snapshot.attempts) / Double(pow(2.0, Double(precisionBits))))
        let cdf = 100.0 * (1.0 - pow(1.0 - 1.0 / pow(2.0, Double(precisionBits)), Double(snapshot.attempts)))

        print(
            """
            Attempts: \(snapshot.attempts)
              Elapsed: \(formatDuration(snapshot.elapsed))
              Last rate: \(String(format: "%.2f", snapshot.lastRateMH)) MH/s
              Avg rate:  \(String(format: "%.2f", snapshot.averageRateMH)) MH/s
              Optimistic remaining: \(String(format: "%.6f", max(0, optimistic)))%
              Chance (CDF):         \(String(format: "%.6f", cdf))%
            """
        )
    }
}

private extension MTLDevice {
    func makeBuffer(copying data: Data) -> MTLBuffer? {
        data.withUnsafeBytes { rawBuffer in
            makeBuffer(bytes: rawBuffer.baseAddress!, length: rawBuffer.count, options: .storageModeShared)
        }
    }

    func makeBuffer<T>(copying array: [T]) -> MTLBuffer? {
        array.withUnsafeBytes { rawBuffer in
            makeBuffer(bytes: rawBuffer.baseAddress!, length: rawBuffer.count, options: .storageModeShared)
        }
    }
}

private func formatDuration(_ interval: TimeInterval) -> String {
    let totalSeconds = Int(interval)
    let hours = totalSeconds / 3600
    let minutes = (totalSeconds % 3600) / 60
    let seconds = totalSeconds % 60
    return String(format: "%02d:%02d:%02d", hours, minutes, seconds)
}
