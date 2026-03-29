import Darwin
import Foundation

final class TerminalUI {
    private enum ANSI: String {
        case reset = "\u{001B}[0m"
        case bold = "\u{001B}[1m"
        case dim = "\u{001B}[2m"
        case graphite = "\u{001B}[38;5;238m"
        case steel = "\u{001B}[38;5;245m"
        case green = "\u{001B}[38;5;107m"
        case yellow = "\u{001B}[38;5;179m"
        case magenta = "\u{001B}[38;5;140m"
        case red = "\u{001B}[38;5;88m"
    }

    private let output: FileHandle
    private let supportsANSI: Bool
    private let supportsDynamicUpdates: Bool
    private var lastTransientLineCount = 0

    init(output: FileHandle = .standardOutput) {
        self.output = output

        let isTTY = isatty(output.fileDescriptor) != 0
        let environment = ProcessInfo.processInfo.environment
        let hasColorTerm = environment["TERM"].map { $0 != "dumb" } ?? false
        let suppressesColor = environment["NO_COLOR"] != nil

        self.supportsANSI = isTTY && hasColorTerm && !suppressesColor
        self.supportsDynamicUpdates = supportsANSI
    }

    func printSearchHeader(device: String, prefix: String, start: UInt64, globalSize: Int) {
        writeBlock([
            heading("gitmetal"),
            row("mode", "vanity search"),
            row("device", device),
            row("prefix", prefix),
            row("start", formatInteger(start)),
            row("dispatch", formatInteger(globalSize) + " threads"),
        ])
    }

    func printBenchmarkHeader(device: String, shape: String, globalSize: Int) {
        writeBlock([
            heading("gitmetal"),
            row("mode", "benchmark"),
            row("device", device),
            row("target", "synthetic 36-bit prefix"),
            row("shape", shape),
            row("dispatch", formatInteger(globalSize) + " threads"),
        ])
    }

    func printSearchProgress(_ snapshot: ProgressSnapshot, precisionBits: Int) {
        let optimisticRemaining = max(
            0, 100.0 * (1.0 - Double(snapshot.attempts) / pow(2.0, Double(precisionBits))))
        let cdf =
            100.0
            * (1.0 - pow(1.0 - 1.0 / pow(2.0, Double(precisionBits)), Double(snapshot.attempts)))

        if supportsDynamicUpdates {
            renderTransientBlock([
                heading("search", color: .yellow),
                row("attempts", formatInteger(snapshot.attempts)),
                row("elapsed", formatDuration(snapshot.elapsed)),
                row("avg rate", formatDecimal(snapshot.averageRateMH) + " MH/s"),
                row("last rate", formatDecimal(snapshot.lastRateMH) + " MH/s"),
                meterRow("chance", percentage: cdf, barColor: .yellow),
                meterRow(
                    "remaining", percentage: optimisticRemaining, barColor: .graphite,
                    valueColor: .steel),
            ])
        } else {
            writeLine(
                "[search] " + "\(formatInteger(snapshot.attempts)) tries | "
                    + "\(formatDuration(snapshot.elapsed)) | "
                    + "\(formatDecimal(snapshot.averageRateMH)) MH/s avg | "
                    + "\(formatDecimal(cdf, fractionDigits: 1))% chance"
            )
        }
    }

    func printBenchmarkProgress(_ snapshot: ProgressSnapshot, completion: Double) {
        if supportsDynamicUpdates {
            renderTransientBlock([
                heading("benchmark", color: .yellow),
                row("attempts", formatInteger(snapshot.attempts)),
                row("elapsed", formatDuration(snapshot.elapsed)),
                meterRow("progress", percentage: completion, barColor: .yellow, valueColor: .steel),
            ])
        } else {
            writeLine(
                "[benchmark] " + "\(formatInteger(snapshot.attempts)) tries | "
                    + "\(formatDuration(snapshot.elapsed)) | "
                    + "\(formatDecimal(completion, fractionDigits: 1))% complete"
            )
        }
    }

    func printBenchmarkResult(_ result: BenchmarkResult) {
        clearTransientBlock()
        writeBlock([
            heading("benchmark complete", color: .green),
            row("attempts", formatInteger(result.attempts)),
            row("elapsed", formatDecimal(result.elapsed) + " s"),
            row("throughput", formatDecimal(result.averageMHPerSecond) + " MH/s"),
        ])
    }

    func printSearchResult(
        attempts: UInt64,
        elapsed: TimeInterval,
        counterHex: String,
        finalSHA: String,
        updatedHead: String?,
        rerunHint: String? = nil
    ) {
        clearTransientBlock()

        var lines = [
            heading("match found", color: .green),
            row("attempts", formatInteger(attempts)),
            row("elapsed", formatDuration(elapsed)),
            row("suffix", counterHex),
            row("sha1", finalSHA),
        ]

        if let updatedHead {
            lines.append(row("head", updatedHead))
            lines.append(row("result", "amended HEAD", valueColor: .green))
        } else {
            lines.append(row("result", "dry run", valueColor: .steel))
            if let rerunHint {
                lines.append(row("hint", rerunHint, valueColor: .yellow))
            }
        }

        writeBlock(lines)
    }

    func printError(_ message: String) {
        writeLine(colorize("error: \(message)", [.bold, .yellow]), to: .standardError)
    }

    private func clearTransientBlock() {
        guard lastTransientLineCount > 0 else { return }
        if supportsDynamicUpdates {
            writeRaw("\u{001B}[\(lastTransientLineCount)A")
            for index in 0..<lastTransientLineCount {
                writeRaw("\u{001B}[2K")
                if index < lastTransientLineCount - 1 {
                    writeRaw("\u{001B}[1B")
                }
            }
            if lastTransientLineCount > 1 {
                writeRaw("\u{001B}[\(lastTransientLineCount - 1)A")
            }
        } else {
            writeLine("")
        }
        lastTransientLineCount = 0
    }

    private func heading(_ title: String, color: ANSI = .red) -> String {
        colorize("[ \(title) ]", [.bold, color])
    }

    private func row(_ label: String, _ value: String, valueColor: ANSI? = nil) -> String {
        let renderedLabel = colorize(
            label.padding(toLength: 10, withPad: " ", startingAt: 0), [.dim, .steel])
        let renderedValue =
            valueColor.map { colorize(value, [.bold, $0]) } ?? colorize(value, [.bold])
        return "  \(renderedLabel) \(renderedValue)"
    }

    private func meterRow(
        _ label: String,
        percentage: Double,
        barColor: ANSI,
        valueColor: ANSI? = nil
    ) -> String {
        let renderedLabel = colorize(
            label.padding(toLength: 10, withPad: " ", startingAt: 0), [.dim, .steel])
        let bar = colorize(renderProgressBar(percentage: percentage, width: 24), [.bold, barColor])
        let percentageText = colorize(
            formatDecimal(percentage, fractionDigits: 1) + "%",
            [.bold, valueColor ?? barColor]
        )
        let renderedValue = "\(bar) \(percentageText)"
        return "  \(renderedLabel) \(renderedValue)"
    }

    private func renderTransientBlock(_ lines: [String]) {
        if lastTransientLineCount > 0 {
            writeRaw("\u{001B}[\(lastTransientLineCount)A")
            for _ in 0..<lastTransientLineCount {
                writeRaw("\u{001B}[2K\u{001B}[1B")
            }
            writeRaw("\u{001B}[\(lastTransientLineCount)A")
        }

        writeBlock(lines)
        lastTransientLineCount = lines.count
    }

    private func writeBlock(_ lines: [String]) {
        writeLine(lines.joined(separator: "\n"))
    }

    private func writeLine(_ line: String, to handle: FileHandle? = nil) {
        writeRaw(line + "\n", to: handle)
    }

    private func writeRaw(_ string: String, to handle: FileHandle? = nil) {
        let destination = handle ?? output
        destination.write(Data(string.utf8))
    }

    private func colorize(_ string: String, _ styles: [ANSI]) -> String {
        guard supportsANSI else { return string }
        let prefix = styles.map(\.rawValue).joined()
        return prefix + string + ANSI.reset.rawValue
    }
}

private func formatDuration(_ interval: TimeInterval) -> String {
    if interval < 1 {
        let milliseconds = max(1, Int((interval * 1_000).rounded()))
        return "\(milliseconds) ms"
    }

    let totalSeconds = Int(interval)
    let hours = totalSeconds / 3600
    let minutes = (totalSeconds % 3600) / 60
    let seconds = totalSeconds % 60
    return String(format: "%02d:%02d:%02d", hours, minutes, seconds)
}

private func formatDecimal(_ value: Double, fractionDigits: Int = 2) -> String {
    value.formatted(.number.precision(.fractionLength(fractionDigits)))
}

private func formatInteger(_ value: some BinaryInteger) -> String {
    let digits = String(value)
    let prefix = digits.hasPrefix("-") ? "-" : ""
    let body = prefix.isEmpty ? digits : String(digits.dropFirst())

    let groupedReversed = body.reversed().enumerated().reduce(into: "") { partial, element in
        let (offset, character) = element
        if offset != 0 && offset.isMultiple(of: 3) {
            partial.append(",")
        }
        partial.append(character)
    }

    return prefix + String(groupedReversed.reversed())
}

private func renderProgressBar(percentage: Double, width: Int) -> String {
    let clamped = min(max(percentage, 0), 100)
    let filledUnits = (clamped / 100) * Double(width * 8)
    let fullCells = Int(filledUnits) / 8
    let partialCell = Int(filledUnits) % 8
    let partialGlyphs = ["", "▏", "▎", "▍", "▌", "▋", "▊", "▉"]

    var bar = String(repeating: "█", count: fullCells)
    if fullCells < width, partialCell > 0 {
        bar += partialGlyphs[partialCell]
    }

    let remainingCells = width - fullCells - (partialCell > 0 ? 1 : 0)
    if remainingCells > 0 {
        bar += String(repeating: "·", count: remainingCells)
    }

    return bar
}
