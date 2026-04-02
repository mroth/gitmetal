import ArgumentParser
import Foundation

@main
struct GitMetal: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "gitmetal",
        abstract: "Search for SHA-1 vanity Git commit prefixes using Apple's Metal framework.",
        version: appVersion
    )

    @Flag(help: "Run a fixed synthetic throughput benchmark.")
    var bench = false

    @Option(name: .shortAndLong, help: "Start counter (decimal, or hex with 0x prefix).")
    var start = "0"

    @Option(name: .shortAndLong, help: "Candidates per Metal dispatch.")
    var globalSize = 1 << 20

    @Flag(
        name: [.customLong("write"), .customShort("W")],
        help: "Amend HEAD with the matching committer suffix.")
    var writeChanges = false

    @Flag(name: .shortAndLong, help: "Disable progress output.")
    var quiet = false

    @Argument(help: "Hex prefix to search for.")
    var prefix: String?

    mutating func validate() throws {
        _ = try parsedStart()

        guard globalSize > 0 else {
            throw ValidationError("Global size must be a positive integer")
        }

        if bench {
            if writeChanges {
                throw ValidationError("--bench cannot be combined with --write")
            }
            if prefix != nil {
                throw ValidationError("--bench does not take a hex prefix")
            }
            return
        }

        guard let prefix, !prefix.isEmpty else {
            throw ValidationError("Missing hex prefix")
        }

        guard prefix.count <= 40, prefix.allSatisfy(\.isHexDigit) else {
            throw ValidationError("Prefix must be 1-40 hexadecimal characters")
        }
    }

    mutating func run() throws {
        let searcher = try MetalSearcher()
        let ui = TerminalUI()

        if bench {
            try runBenchmark(with: searcher, ui: ui)
        } else {
            try runSearch(with: searcher, ui: ui)
        }
    }

    private func runBenchmark(with searcher: MetalSearcher, ui: TerminalUI) throws {
        let input = try benchmarkInput()

        ui.printBenchmarkHeader(
            device: searcher.deviceName(),
            shape: input.source,
            globalSize: globalSize
        )

        let result = try searcher.benchmark(
            objectWithHeader: input.prepared.searchObject,
            placeholderOffset: input.prepared.placeholderOffset,
            globalSize: globalSize,
            progress: quiet ? nil : ui.printBenchmarkProgress
        )

        ui.printBenchmarkResult(result)
    }

    private func runSearch(with searcher: MetalSearcher, ui: TerminalUI) throws {
        guard let prefix else {
            throw CLIError("Missing hex prefix")
        }

        let start = try parsedStart()
        let commitBody = try Git.extractHeadCommit()
        let prepared = try Git.prepareCommitterMutation(commitBody: commitBody)

        if !quiet {
            ui.printSearchHeader(
                device: searcher.deviceName(),
                prefix: prefix,
                start: start,
                globalSize: globalSize
            )
        }

        let result = try searcher.search(
            objectWithHeader: prepared.searchObject,
            prefix: prefix,
            placeholderOffset: prepared.placeholderOffset,
            start: start,
            globalSize: globalSize,
            progress: quiet ? nil : ui.printSearchProgress
        )

        let counterHex = String(format: "%016llX", result.counter)
        let finalSHA = prepared.finalSHA1Hex(counterHex: counterHex)

        if writeChanges {
            try Git.amendHead(preparedCommit: prepared, counterHex: counterHex)
            let head = try Git.currentHeadSHA()
            ui.printSearchResult(
                attempts: result.attempts,
                elapsed: result.elapsed,
                counterHex: counterHex,
                finalSHA: finalSHA,
                updatedHead: head
            )
        } else {
            ui.printSearchResult(
                attempts: result.attempts,
                elapsed: result.elapsed,
                counterHex: counterHex,
                finalSHA: finalSHA,
                updatedHead: nil,
                rerunHint: "use --start 0x\(counterHex) --write \(prefix) to amend HEAD"
            )
        }
    }

    private func benchmarkInput() throws -> (prepared: PreparedCommit, source: String) {
        if let headPrepared = try? Git.prepareCommitterMutation(commitBody: Git.extractHeadCommit())
        {
            return (headPrepared, "HEAD commit shape")
        }

        return (try Git.makeBenchmarkCommit(), "synthetic fallback shape")
    }

    private func parsedStart() throws -> UInt64 {
        if start.hasPrefix("0x") || start.hasPrefix("0X") {
            guard let parsed = UInt64(start.dropFirst(2), radix: 16) else {
                throw ValidationError("Invalid hex value for --start: \(start)")
            }
            return parsed
        }

        guard let parsed = UInt64(start) else {
            throw ValidationError("Invalid integer value for --start: \(start)")
        }
        return parsed
    }
}

struct CLIError: LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}
