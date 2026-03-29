import CryptoKit
import Foundation

struct PreparedCommit {
    let originalBody: Data
    let searchObject: Data
    let headerLength: Int
    let placeholderOffset: Int
    let committerName: String
    let committerEmail: String
    let committerDate: String

    func finalizedObject(counterHex: String) -> Data {
        precondition(counterHex.utf8.count == 16, "Counter must be 16 hex characters")

        var finalObject = searchObject
        let start = placeholderOffset
        let end = start + 16
        finalObject.replaceSubrange(start..<end, with: counterHex.utf8)
        return finalObject
    }

    func finalizedBody(counterHex: String) -> Data {
        let object = finalizedObject(counterHex: counterHex)
        return Data(object.dropFirst(headerLength))
    }

    func finalSHA1Hex(counterHex: String) -> String {
        sha1Hex(of: finalizedObject(counterHex: counterHex))
    }
}

enum GitCommitError: LocalizedError, Equatable {
    case notUTF8
    case missingCommitter
    case invalidCommitterLine(String)
    case signedCommitUnsupported
    case gitFailed(String)

    var errorDescription: String? {
        switch self {
        case .notUTF8:
            return "The HEAD commit could not be decoded as UTF-8"
        case .missingCommitter:
            return "Could not find the committer line in HEAD"
        case .invalidCommitterLine(let line):
            return "Could not parse committer line: \(line)"
        case .signedCommitUnsupported:
            return "Signed commits are not supported in this basic version; remove the signature first and try again"
        case .gitFailed(let message):
            return message
        }
    }
}

enum GitCommitTool {
    static func extractHeadCommit() throws -> Data {
        try runGit(["cat-file", "-p", "HEAD"])
    }

    static func prepareCommitterMutation(commitBody: Data) throws -> PreparedCommit {
        guard let commitString = String(data: commitBody, encoding: .utf8) else {
            throw GitCommitError.notUTF8
        }

        if commitString.contains("\ngpgsig ") {
            throw GitCommitError.signedCommitUnsupported
        }

        let pattern = try NSRegularExpression(
            pattern: #"^committer (.*?)(?: [0-9A-F]{16})? <(.*)> (.*)$"#,
            options: [.anchorsMatchLines]
        )

        let fullRange = NSRange(commitString.startIndex..<commitString.endIndex, in: commitString)
        guard let match = pattern.firstMatch(in: commitString, options: [], range: fullRange) else {
            throw GitCommitError.missingCommitter
        }

        guard
            let nameRange = Range(match.range(at: 1), in: commitString),
            let emailRange = Range(match.range(at: 2), in: commitString),
            let dateRange = Range(match.range(at: 3), in: commitString),
            let fullMatchRange = Range(match.range(at: 0), in: commitString)
        else {
            throw GitCommitError.invalidCommitterLine(commitString)
        }

        let committerName = String(commitString[nameRange])
        let committerEmail = String(commitString[emailRange])
        let committerDate = String(commitString[dateRange])
        let replacement = "committer \(committerName) FFFFFFFFFFFFFFFF <\(committerEmail)> \(committerDate)"

        let before = String(commitString[..<fullMatchRange.lowerBound])
        let after = String(commitString[fullMatchRange.upperBound...])
        let mutatedBodyString = before + replacement + after
        let mutatedBody = Data(mutatedBodyString.utf8)
        let header = commitHeader(length: mutatedBody.count)
        let placeholderOffset = header.count + before.utf8.count + "committer ".utf8.count + committerName.utf8.count + 1

        return PreparedCommit(
            originalBody: commitBody,
            searchObject: header + mutatedBody,
            headerLength: header.count,
            placeholderOffset: placeholderOffset,
            committerName: committerName,
            committerEmail: committerEmail,
            committerDate: committerDate
        )
    }

    static func makeBenchmarkCommit() throws -> PreparedCommit {
        let benchmarkBody = Data(
            """
            tree 1111111111111111111111111111111111111111
            parent 2222222222222222222222222222222222222222
            author Benchmark User <bench@example.com> 1711670400 +0000
            committer Benchmark User <bench@example.com> 1711670400 +0000

            bench
            """.utf8
        )

        return try prepareCommitterMutation(commitBody: benchmarkBody)
    }

    static func amendHead(preparedCommit: PreparedCommit, counterHex: String) throws {
        let environment: [String: String] = [
            "GIT_COMMITTER_NAME": "\(preparedCommit.committerName) \(counterHex)",
            "GIT_COMMITTER_EMAIL": preparedCommit.committerEmail,
            "GIT_COMMITTER_DATE": preparedCommit.committerDate,
        ]

        _ = try runGit(
            ["-c", "commit.gpgsign=false", "commit", "--amend", "--allow-empty", "--no-edit"],
            environment: environment
        )
    }

    static func currentHeadSHA() throws -> String {
        let data = try runGit(["rev-parse", "HEAD"])
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    private static func runGit(
        _ arguments: [String],
        input: Data? = nil,
        environment: [String: String] = [:]
    ) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git"] + arguments

        var mergedEnvironment = ProcessInfo.processInfo.environment
        environment.forEach { mergedEnvironment[$0.key] = $0.value }
        process.environment = mergedEnvironment

        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        if let input {
            let inputPipe = Pipe()
            process.standardInput = inputPipe
            try process.run()
            inputPipe.fileHandleForWriting.write(input)
            inputPipe.fileHandleForWriting.closeFile()
        } else {
            try process.run()
        }

        process.waitUntilExit()

        let output = outputPipe.fileHandleForReading.readDataToEndOfFile()
        let error = errorPipe.fileHandleForReading.readDataToEndOfFile()

        guard process.terminationStatus == 0 else {
            let message = String(decoding: error.isEmpty ? output : error, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitCommitError.gitFailed("git \(arguments.joined(separator: " ")) failed: \(message)")
        }

        return output
    }
}

func commitHeader(length: Int) -> Data {
    Data("commit \(length)\u{0}".utf8)
}

func sha1Hex(of data: Data) -> String {
    Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
