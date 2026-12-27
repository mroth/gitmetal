import Foundation

struct PreparedCommit {
    let originalBody: Data
    let searchObject: Data
    let headerLength: Int
    let placeholderOffset: Int
    let placeholderByteCount: Int
    let committerName: String
    let committerEmail: String
    let committerDate: String

    func finalizedObject(counter: UInt64) -> Data {
        var object = searchObject
        let range = placeholderOffset..<(placeholderOffset + placeholderByteCount)

        if placeholderByteCount == 16 {
            let hex = String(format: "%016llX", counter)
            object.replaceSubrange(range, with: hex.utf8)
        } else {
            var whitespace = [UInt8](repeating: 0x20, count: placeholderByteCount)
            for i in 0..<placeholderByteCount {
                if (counter >> (placeholderByteCount - 1 - i)) & 1 != 0 {
                    whitespace[i] = 0x09
                }
            }
            object.replaceSubrange(range, with: whitespace)
        }

        return object
    }

    func finalizedBody(counter: UInt64) -> Data {
        Data(finalizedObject(counter: counter).dropFirst(headerLength))
    }

    func finalHex(counter: UInt64, format: ObjectFormat) -> String {
        format.hex(of: finalizedObject(counter: counter))
    }

    func applyToHead(counter: UInt64) throws {
        if placeholderByteCount == 16 {
            let counterHex = String(format: "%016llX", counter)
            try Git.amendHead(preparedCommit: self, counterHex: counterHex)
        } else {
            let bodyData = finalizedBody(counter: counter)
            let shaOutput = try Git.runGitCommand(["hash-object", "-t", "commit", "-w", "--stdin"], input: bodyData)
            let sha = String(decoding: shaOutput, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try Git.runGitCommand(["update-ref", "HEAD", sha])
        }
    }
}

enum GitError: LocalizedError, Equatable {
    case notUTF8
    case missingCommitter
    case invalidCommitterLine(String)
    case signedCommitUnsupported
    case unknownObjectFormat(String)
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
        case .unknownObjectFormat(let name):
            return "Unsupported repository object format: \(name)"
        case .gitFailed(let message):
            return message
        }
    }
}

enum Git {
    nonisolated(unsafe) private static let committerPattern =
        /(?m)^committer (.*?)(?: [0-9A-F]{16})? <(.*)> (.*)$/

    static func extractHeadCommit() throws -> Data {
        try runGitCommand(["cat-file", "-p", "HEAD"])
    }

    static func objectFormat() throws -> ObjectFormat {
        let data = try runGitCommand(["rev-parse", "--show-object-format"])
        let name = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let format = ObjectFormat(rawValue: name) else {
            throw GitError.unknownObjectFormat(name)
        }
        return format
    }

    // SHA-256 repositories store signatures under a separate header name.
    private static func isSigned(_ commit: String) -> Bool {
        commit.contains("\ngpgsig ") || commit.contains("\ngpgsig-sha256 ")
    }

    static func prepareCommitterMutation(commitBody: Data) throws -> PreparedCommit {
        guard let commitString = String(data: commitBody, encoding: .utf8) else {
            throw GitError.notUTF8
        }

        if isSigned(commitString) {
            throw GitError.signedCommitUnsupported
        }

        guard let match = commitString.firstMatch(of: committerPattern) else {
            throw GitError.missingCommitter
        }

        let (fullMatch, rawName, rawEmail, rawDate) = match.output
        let fullMatchRange = match.range
        let committerName = String(rawName)
        let committerEmail = String(rawEmail)
        let committerDate = String(rawDate)
        guard !fullMatch.isEmpty else {
            throw GitError.invalidCommitterLine(commitString)
        }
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
            placeholderByteCount: 16,
            committerName: committerName,
            committerEmail: committerEmail,
            committerDate: committerDate
        )
    }

    static func prepareWhitespaceMutation(commitBody: Data) throws -> PreparedCommit {
        guard let commitString = String(data: commitBody, encoding: .utf8) else {
            throw GitError.notUTF8
        }

        if isSigned(commitString) {
            throw GitError.signedCommitUnsupported
        }

        guard let match = commitString.firstMatch(of: committerPattern) else {
            throw GitError.missingCommitter
        }
        let (_, rawName, rawEmail, rawDate) = match.output
        let committerName = String(rawName)
        let committerEmail = String(rawEmail)
        let committerDate = String(rawDate)

        // Strip trailing whitespace from the message body.
        let trimmedBody = commitString.replacingOccurrences(
            of: "\\s+$", with: "", options: .regularExpression)

        // Build the git object with padding so the 48-byte placeholder starts at a
        // 64-byte boundary. This ensures the GPU only hashes the final block.
        //
        // Layout: [header][trimmed body]\n[space padding][48 placeholder bytes]
        //
        // The header length depends on the body length, and the body length depends
        // on the padding, which depends on the header length. Iterate to converge.
        let placeholderCount = 48
        let placeholder = String(repeating: " ", count: placeholderCount)
        let baseBody = trimmedBody + "\n"
        let baseBodyCount = baseBody.utf8.count

        var paddingCount = 0
        for _ in 0..<3 {
            let bodyCount = baseBodyCount + paddingCount + placeholderCount
            let headerCount = commitHeader(length: bodyCount).count
            let totalBeforePlaceholder = headerCount + baseBodyCount + paddingCount
            let needed = (64 - (totalBeforePlaceholder % 64)) % 64
            paddingCount = needed
        }

        let mutatedBodyString = baseBody + String(repeating: " ", count: paddingCount) + placeholder
        let mutatedBody = Data(mutatedBodyString.utf8)
        let header = commitHeader(length: mutatedBody.count)
        let searchObject = header + mutatedBody
        let placeholderOffset = searchObject.count - placeholderCount

        return PreparedCommit(
            originalBody: commitBody,
            searchObject: searchObject,
            headerLength: header.count,
            placeholderOffset: placeholderOffset,
            placeholderByteCount: 48,
            committerName: committerName,
            committerEmail: committerEmail,
            committerDate: committerDate
        )
    }

    enum MutationStrategy: String, CaseIterable {
        case committer
        case whitespace

        var encoding: VariantEncoding {
            switch self {
            case .committer: .hex
            case .whitespace: .whitespace
            }
        }

        func prepare(commitBody: Data) throws -> PreparedCommit {
            switch self {
            case .committer: try Git.prepareCommitterMutation(commitBody: commitBody)
            case .whitespace: try Git.prepareWhitespaceMutation(commitBody: commitBody)
            }
        }
    }

    static func makeBenchmarkCommit(
        strategy: MutationStrategy = .committer,
        format: ObjectFormat = .sha1
    ) throws -> PreparedCommit {
        let benchmarkBody = Data(
            """
            tree \(String(repeating: "1", count: format.hexLength))
            parent \(String(repeating: "2", count: format.hexLength))
            author Jane Doe <jane@example.com> 1711670400 +0000
            committer Jane Doe <jane@example.com> 1711670400 +0000

            benchmark commit
            """.utf8
        )

        switch strategy {
        case .committer:
            return try prepareCommitterMutation(commitBody: benchmarkBody)
        case .whitespace:
            return try prepareWhitespaceMutation(commitBody: benchmarkBody)
        }
    }

    static func amendHead(preparedCommit: PreparedCommit, counterHex: String) throws {
        let environment: [String: String] = [
            "GIT_COMMITTER_NAME": "\(preparedCommit.committerName) \(counterHex)",
            "GIT_COMMITTER_EMAIL": preparedCommit.committerEmail,
            "GIT_COMMITTER_DATE": preparedCommit.committerDate,
        ]

        _ = try runGitCommand(
            ["-c", "commit.gpgsign=false", "commit", "--amend", "--allow-empty", "--no-edit"],
            environment: environment
        )
    }

    static func currentHeadSHA() throws -> String {
        let data = try runGitCommand(["rev-parse", "HEAD"])
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    static func runGitCommand(
        _ arguments: [String],
        input: Data? = nil,
        environment: [String: String] = [:]
    ) throws -> Data {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/env")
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

        let output = outputPipe.fileHandleForReading.readDataToEndOfFile()
        let error = errorPipe.fileHandleForReading.readDataToEndOfFile()

        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let message = String(decoding: error.isEmpty ? output : error, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitError.gitFailed("git \(arguments.joined(separator: " ")) failed: \(message)")
        }

        return output
    }
}

func commitHeader(length: Int) -> Data {
    Data("commit \(length)\u{0}".utf8)
}
