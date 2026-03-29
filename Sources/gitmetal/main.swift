import Foundation

private func runCLI() throws {
    let options = try CommandLineOptions.parse(arguments: Array(CommandLine.arguments.dropFirst()))
    let searcher = try MetalSearcher()
    let ui = TerminalUI()

    if options.bench {
        try runBenchmark(with: options, searcher: searcher, ui: ui)
    } else {
        try runSearch(with: options, searcher: searcher, ui: ui)
    }
}

private func runBenchmark(with options: CommandLineOptions, searcher: MetalSearcher, ui: TerminalUI) throws {
    let input = try benchmarkInput()

    ui.printBenchmarkHeader(
        device: searcher.deviceName(),
        shape: input.source,
        globalSize: options.globalSize
    )

    let result = try searcher.benchmark(
        objectWithHeader: input.prepared.searchObject,
        placeholderOffset: input.prepared.placeholderOffset,
        globalSize: options.globalSize
    )

    ui.printBenchmarkResult(result)
}

private func runSearch(with options: CommandLineOptions, searcher: MetalSearcher, ui: TerminalUI) throws {
    guard let prefix = options.prefix else {
        throw CLIError("Missing hex prefix")
    }

    let commitBody = try Git.extractHeadCommit()
    let prepared = try Git.prepareCommitterMutation(commitBody: commitBody)

    if !options.quiet {
        ui.printSearchHeader(
            device: searcher.deviceName(),
            prefix: prefix,
            start: options.start,
            globalSize: options.globalSize
        )
    }

    let result = try searcher.search(
        objectWithHeader: prepared.searchObject,
        prefix: prefix,
        placeholderOffset: prepared.placeholderOffset,
        start: options.start,
        globalSize: options.globalSize,
        quiet: options.quiet,
        progress: options.quiet ? nil : ui.printSearchProgress
    )

    let counterHex = String(format: "%016llX", result.counter)
    let finalSHA = prepared.finalSHA1Hex(counterHex: counterHex)

    if options.writeChanges {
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
            updatedHead: nil
        )
    }
}

private func benchmarkInput() throws -> (prepared: PreparedCommit, source: String) {
    if let headPrepared = try? Git.prepareCommitterMutation(commitBody: Git.extractHeadCommit()) {
        return (headPrepared, "HEAD commit shape")
    }

    return (try Git.makeBenchmarkCommit(), "synthetic fallback shape")
}

do {
    try runCLI()
} catch CLIExit.help {
    print(CommandLineOptions.usage)
    Foundation.exit(EXIT_SUCCESS)
} catch {
    TerminalUI().printError(error.localizedDescription)
    Foundation.exit(EXIT_FAILURE)
}
