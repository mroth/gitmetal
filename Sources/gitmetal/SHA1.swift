import Foundation

// CryptoKit handles whole-object hashing for final verification, but the GPU search path needs
// padded words plus an intermediate compression state that CryptoKit does not expose.
let sha1InitialState: [UInt32] = [
    0x67452301,
    0xEFCDAB89,
    0x98BADCFE,
    0x10325476,
    0xC3D2E1F0,
]

struct SearchLayout {
    let prefixState: [UInt32]
    let tailWords: [UInt32]
    /// Round inputs for each tail block, only valid for blocks that do not contain the variant.
    let tailRoundInputs: [UInt32]
    let variantWordIndex: Int
    let variantByteOffset: Int
    let variantByteCount: Int
    let variantBytes: [UInt8]
}

// SHA-1 and SHA-256 share the same block size and padding, so everything here except the
// compression function applies to both.
func paddedMessageSize(for byteCount: Int) -> Int {
    if byteCount % 64 > 55 {
        return ((byteCount / 64) + 2) * 64
    }
    return ((byteCount / 64) + 1) * 64
}

func padMessage(data: Data) -> Data {
    var output = Data(count: paddedMessageSize(for: data.count))
    output.replaceSubrange(0..<data.count, with: data)
    output[data.count] = 0x80

    let bitLength = UInt64(data.count) * 8
    let lengthBytes = withUnsafeBytes(of: bitLength.bigEndian) { Data($0) }
    output.replaceSubrange((output.count - 8)..<output.count, with: lengthBytes)
    return output
}

func paddedMessageWords(data: Data) -> [UInt32] {
    let preprocessed = padMessage(data: data)
    precondition(preprocessed.count.isMultiple(of: 4), "Padded message must be word-aligned")

    return preprocessed.withUnsafeBytes { rawBuffer in
        let bytes = rawBuffer.bindMemory(to: UInt8.self)
        return stride(from: 0, to: bytes.count, by: 4).map { index in
            (UInt32(bytes[index]) << 24) |
            (UInt32(bytes[index + 1]) << 16) |
            (UInt32(bytes[index + 2]) << 8) |
            UInt32(bytes[index + 3])
        }
    }
}

func placeholderVariantContext(data: Data, placeholderOffset: Int, placeholderByteCount: Int) -> (wordIndex: Int, byteOffset: Int, bytes: [UInt8]) {
    let preprocessed = padMessage(data: data)
    let alignedOffset = placeholderOffset & ~0x3
    let byteOffset = placeholderOffset & 0x3
    let windowSize = ((byteOffset + placeholderByteCount + 3) / 4) * 4
    let end = alignedOffset + windowSize
    precondition(end <= preprocessed.count, "Placeholder window must fit within the padded message")

    let bytes = Array(preprocessed[alignedOffset..<end])
    return (alignedOffset / 4, byteOffset, bytes)
}

/// Expands a block into its message schedule, with the round constants already added.
func sha1RoundInputs(block: ArraySlice<UInt32>) -> [UInt32] {
    var schedule = Array(block)
    for t in 16..<80 {
        schedule.append((schedule[t - 3] ^ schedule[t - 8] ^ schedule[t - 14] ^ schedule[t - 16]).rotatedLeft(1))
    }
    let constants: [UInt32] = [0x5A827999, 0x6ED9EBA1, 0x8F1BBCDC, 0xCA62C1D6]
    return schedule.enumerated().map { $1 &+ constants[$0 / 20] }
}

func sha1Compress(words: [UInt32], initialState: [UInt32] = sha1InitialState) -> [UInt32] {
    precondition(words.count.isMultiple(of: 16), "SHA-1 compression requires complete 512-bit chunks")
    precondition(initialState.count == 5, "SHA-1 state must have five words")

    var state = initialState
    var schedule = Array(repeating: UInt32.zero, count: 16)

    for chunkBase in stride(from: 0, to: words.count, by: 16) {
        for index in 0..<16 {
            schedule[index] = words[chunkBase + index]
        }

        var a = state[0]
        var b = state[1]
        var c = state[2]
        var d = state[3]
        var e = state[4]

        for round in 0..<80 {
            let word: UInt32
            if round < 16 {
                word = schedule[round]
            } else {
                word = (schedule[(round - 3) & 15] ^ schedule[(round - 8) & 15] ^ schedule[(round - 14) & 15] ^ schedule[round & 15]).rotatedLeft(1)
                schedule[round & 15] = word
            }

            let function: UInt32
            let constant: UInt32
            switch round {
            case 0..<20:
                function = (b & c) | ((~b) & d)
                constant = 0x5A827999
            case 20..<40:
                function = b ^ c ^ d
                constant = 0x6ED9EBA1
            case 40..<60:
                function = (b & c) | (b & d) | (c & d)
                constant = 0x8F1BBCDC
            default:
                function = b ^ c ^ d
                constant = 0xCA62C1D6
            }

            let temp = a.rotatedLeft(5) &+ function &+ e &+ constant &+ word
            e = d
            d = c
            c = b.rotatedLeft(30)
            b = a
            a = temp
        }

        state[0] &+= a
        state[1] &+= b
        state[2] &+= c
        state[3] &+= d
        state[4] &+= e
    }

    return state
}

func prepareSearchLayout(
    data: Data,
    placeholderOffset: Int,
    placeholderByteCount: Int = 16,
    format: ObjectFormat
) -> SearchLayout {
    let words = paddedMessageWords(data: data)
    let variantContext = placeholderVariantContext(data: data, placeholderOffset: placeholderOffset, placeholderByteCount: placeholderByteCount)
    let firstVariantChunk = variantContext.wordIndex / 16
    let prefixWordCount = firstVariantChunk * 16
    let prefixState = prefixWordCount > 0 ? format.compress(words: Array(words.prefix(prefixWordCount))) : format.initialState
    let tailWords = Array(words.dropFirst(prefixWordCount))

    return SearchLayout(
        prefixState: prefixState,
        tailWords: tailWords,
        tailRoundInputs: stride(from: 0, to: tailWords.count, by: 16).flatMap {
            format.roundInputs(block: tailWords[$0..<($0 + 16)])
        },
        variantWordIndex: variantContext.wordIndex - prefixWordCount,
        variantByteOffset: variantContext.byteOffset,
        variantByteCount: placeholderByteCount,
        variantBytes: variantContext.bytes
    )
}

private extension UInt32 {
    func rotatedLeft(_ amount: UInt32) -> UInt32 {
        (self << amount) | (self >> (32 - amount))
    }
}
