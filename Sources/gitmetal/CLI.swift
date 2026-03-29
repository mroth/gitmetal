import Foundation

struct CommandLineOptions {
    let prefix: String?
    let start: UInt64
    let globalSize: Int
    let writeChanges: Bool
    let quiet: Bool
    let bench: Bool

    static let usage = """
    Usage: gitmetal [--bench] [--start VALUE] [--global-size COUNT] [--write] [--quiet] [<hex-prefix>]

      --bench              Run a fixed synthetic throughput benchmark
      --start VALUE        Start counter (decimal, or hex with 0x prefix)
      --global-size COUNT  Candidates per Metal dispatch (default: 1048576)
      --write              Amend HEAD with the matching committer suffix
      --quiet              Disable progress output
      --help               Show this help
    """

    static func parse(arguments: [String]) throws -> CommandLineOptions {
        var prefix: String?
        var start: UInt64 = 0
        var globalSize = 1 << 20
        var writeChanges = false
        var quiet = false
        var bench = false

        var index = 0
        while index < arguments.count {
            let argument = arguments[index]

            switch argument {
            case "--help", "-h":
                throw CLIExit.help

            case "--write", "-W":
                writeChanges = true

            case "--quiet", "-q":
                quiet = true

            case "--bench":
                bench = true

            case "--start", "-s":
                index += 1
                guard index < arguments.count else {
                    throw CLIError("Missing value for \(argument)")
                }
                start = try parseUInt64(arguments[index], flag: argument)

            case "--global-size", "-g":
                index += 1
                guard index < arguments.count else {
                    throw CLIError("Missing value for \(argument)")
                }
                guard let parsed = Int(arguments[index]), parsed > 0 else {
                    throw CLIError("Invalid global size: \(arguments[index])")
                }
                globalSize = parsed

            default:
                if argument.hasPrefix("-") {
                    throw CLIError("Unknown flag: \(argument)")
                }
                if prefix != nil {
                    throw CLIError("Only one hex prefix can be provided")
                }
                prefix = argument
            }

            index += 1
        }

        if bench {
            if writeChanges {
                throw CLIError("--bench cannot be combined with --write")
            }
            if prefix != nil {
                throw CLIError("--bench does not take a hex prefix")
            }
        } else {
            guard let prefix, !prefix.isEmpty else {
                throw CLIExit.help
            }

            guard prefix.count <= 40, prefix.allSatisfy(\.isHexDigit) else {
                throw CLIError("Prefix must be 1-40 hexadecimal characters")
            }
        }

        return CommandLineOptions(
            prefix: prefix?.lowercased(),
            start: start,
            globalSize: globalSize,
            writeChanges: writeChanges,
            quiet: quiet,
            bench: bench
        )
    }

    private static func parseUInt64(_ value: String, flag: String) throws -> UInt64 {
        if value.hasPrefix("0x") || value.hasPrefix("0X") {
            guard let parsed = UInt64(value.dropFirst(2), radix: 16) else {
                throw CLIError("Invalid hex value for \(flag): \(value)")
            }
            return parsed
        }

        guard let parsed = UInt64(value) else {
            throw CLIError("Invalid integer value for \(flag): \(value)")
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

enum CLIExit: Error {
    case help
}
