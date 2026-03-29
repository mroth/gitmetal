import Foundation

private func runCLI() throws {
    let options = try CommandLineOptions.parse(arguments: Array(CommandLine.arguments.dropFirst()))
    let searcher = try MetalVanitySearcher()

    if options.bench {
        try runBenchmark(with: options, searcher: searcher)
    } else {
        try runSearch(with: options, searcher: searcher)
    }
}

private func runBenchmark(with options: CommandLineOptions, searcher: MetalVanitySearcher) throws {
    let input = try benchmarkInput()

    print("Using device: \(searcher.deviceName())")
    print("Benchmark target: synthetic 36-bit prefix")
    print("Benchmark shape: \(input.source)")

    let result = try searcher.benchmark(
        objectWithHeader: input.prepared.searchObject,
        placeholderOffset: input.prepared.placeholderOffset,
        globalSize: options.globalSize
    )

    print("Benchmark attempts: \(result.attempts)")
    print("Benchmark elapsed: \(String(format: "%.2f", result.elapsed)) s")
    print("Average throughput: \(String(format: "%.2f", result.averageMHPerSecond)) MH/s")
}

private func runSearch(with options: CommandLineOptions, searcher: MetalVanitySearcher) throws {
    guard let prefix = options.prefix else {
        throw CLIError("Missing hex prefix")
    }

    let commitBody = try GitCommitTool.extractHeadCommit()
    let prepared = try GitCommitTool.prepareCommitterMutation(commitBody: commitBody)

    if !options.quiet {
        print("Using device: \(searcher.deviceName())")
        print("Searching for prefix \(prefix) from counter \(options.start)")
    }

    let counter = try searcher.search(
        objectWithHeader: prepared.searchObject,
        prefix: prefix,
        placeholderOffset: prepared.placeholderOffset,
        start: options.start,
        globalSize: options.globalSize,
        quiet: options.quiet
    )

    let counterHex = String(format: "%016llX", counter)
    let finalSHA = prepared.finalSHA1Hex(counterHex: counterHex)

    print("Found matching suffix: \(counterHex)")
    print("Final SHA-1: \(finalSHA)")

    if options.writeChanges {
        try GitCommitTool.amendHead(preparedCommit: prepared, counterHex: counterHex)
        let head = try GitCommitTool.currentHeadSHA()
        print("Updated HEAD: \(head)")
    } else {
        print("Dry run only. Re-run with --write to amend HEAD.")
    }
}

private func benchmarkInput() throws -> (prepared: PreparedCommit, source: String) {
    if let headPrepared = try? GitCommitTool.prepareCommitterMutation(commitBody: GitCommitTool.extractHeadCommit()) {
        return (headPrepared, "HEAD commit shape")
    }

    return (try GitCommitTool.makeBenchmarkCommit(), "synthetic fallback shape")
}

do {
    try runCLI()
} catch CLIExit.help {
    print(CommandLineOptions.usage)
    Foundation.exit(EXIT_SUCCESS)
} catch {
    fputs("error: \(error.localizedDescription)\n", stderr)
    Foundation.exit(EXIT_FAILURE)
}
