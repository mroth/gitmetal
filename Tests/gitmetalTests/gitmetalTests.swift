import Foundation
import Metal
import Testing
@testable import gitmetal

@Test func sha1PreprocessingPadsToSingleBlock() async throws {
    let data = Data("abc".utf8)
    let preprocessed = padMessage(data: data)

    #expect(preprocessed.count == 64)
    #expect(preprocessed.prefix(3) == Data("abc".utf8))
    #expect(preprocessed[3] == 0x80)
}

@Test func paddedMessageWordsMatchExpectedEndianLayout() async throws {
    let words = paddedMessageWords(data: Data("abc".utf8))

    #expect(words.count == 16)
    #expect(words[0] == 0x61626380)
    #expect(words[15] == 24)
}

@Test func sha1CompressMatchesKnownDigestState() async throws {
    let words = paddedMessageWords(data: Data("abc".utf8))
    let state = sha1Compress(words: words)

    #expect(state == [0xA9993E36, 0x4706816A, 0xBA3E2571, 0x7850C26C, 0x9CD0D89D])
}

@Test func prepareCommitterMutationInsertsPlaceholder() async throws {
    let commit = Data(
        """
        tree 1111111111111111111111111111111111111111
        parent 2222222222222222222222222222222222222222
        author Jane Doe <jane@example.com> 1711670400 +0000
        committer Jane Doe <jane@example.com> 1711670400 +0000

        Test commit
        """.utf8
    )

    let prepared = try Git.prepareCommitterMutation(commitBody: commit)
    let objectString = String(decoding: prepared.searchObject, as: UTF8.self)

    #expect(objectString.contains("committer Jane Doe FFFFFFFFFFFFFFFF <jane@example.com> 1711670400 +0000"))

    let finalized = prepared.finalizedObject(counter: 0xAF)
    let finalizedString = String(decoding: finalized, as: UTF8.self)
    #expect(finalizedString.contains("committer Jane Doe 00000000000000AF <jane@example.com> 1711670400 +0000"))
}

@Test(arguments: ["gpgsig", "gpgsig-sha256"])
func signedCommitsAreRejected(header: String) async throws {
    let commit = Data(
        """
        tree 1111111111111111111111111111111111111111
        author Jane Doe <jane@example.com> 1711670400 +0000
        committer Jane Doe <jane@example.com> 1711670400 +0000
        \(header) -----BEGIN SSH SIGNATURE-----
         abc123
         -----END SSH SIGNATURE-----

        Signed commit
        """.utf8
    )

    #expect(throws: GitError.signedCommitUnsupported) {
        _ = try Git.prepareCommitterMutation(commitBody: commit)
    }
}

@Test func cliParsesBenchWithoutPrefix() async throws {
    let command = try #require(try GitMetal.parseAsRoot(["--bench"]) as? GitMetal)

    #expect(command.bench)
    #expect(command.prefix == nil)
}

@Test func cliRejectsBenchWithPrefix() async throws {
    #expect(throws: Error.self) {
        _ = try GitMetal.parseAsRoot(["--bench", "deadbeef"])
    }
}

@Test func prepareWhitespaceMutationAlignsProperly() async throws {
    let commit = Data(
        """
        tree 1111111111111111111111111111111111111111
        parent 2222222222222222222222222222222222222222
        author Jane Doe <jane@example.com> 1711670400 +0000
        committer Jane Doe <jane@example.com> 1711670400 +0000

        Test commit
        """.utf8
    )

    let prepared = try Git.prepareWhitespaceMutation(commitBody: commit)

    // Placeholder should be 48 bytes from the end
    #expect(prepared.placeholderByteCount == 48)
    #expect(prepared.searchObject.count - prepared.placeholderOffset == 48)

    // Placeholder offset should be on a 64-byte boundary within the hash input
    #expect(prepared.placeholderOffset % 64 == 0)
}

@Test(arguments: ObjectFormat.allCases)
func compressMatchesCryptoKit(format: ObjectFormat) async throws {
    // Lengths straddle the points where padding spills into another block.
    for length in [0, 3, 55, 56, 63, 64, 119, 120, 300] {
        let data = Data((0..<length).map { UInt8($0 & 0xFF) })
        let state = format.compress(words: paddedMessageWords(data: data))
        let hex = state.map { String(format: "%08x", $0) }.joined()

        #expect(hex == format.hex(of: data), "length \(length)")
        #expect(hex.count == format.hexLength)
    }
}

@Test(
    .enabled(if: MTLCreateSystemDefaultDevice() != nil, "Metal GPU required"),
    arguments: ObjectFormat.allCases, Git.MutationStrategy.allCases)
func metalSearchReturnsActualMatchingPrefix(
    format: ObjectFormat, strategy: Git.MutationStrategy
) async throws {
    let prepared = try Git.makeBenchmarkCommit(strategy: strategy, format: format)
    let searcher = try MetalSearcher()
    let result = try searcher.search(
        objectWithHeader: prepared.searchObject,
        prefix: "00000",
        placeholderOffset: prepared.placeholderOffset,
        start: 0,
        globalSize: 4096,
        encoding: strategy.encoding,
        format: format
    )

    #expect(prepared.finalHex(counter: result.counter, format: format).hasPrefix("00000"))
}
