import Foundation

func paddedSHA1Size(for byteCount: Int) -> Int {
    if byteCount % 64 > 55 {
        return ((byteCount / 64) + 2) * 64
    }
    return ((byteCount / 64) + 1) * 64
}

func sha1Preprocess(data: Data) -> Data {
    var output = Data(count: paddedSHA1Size(for: data.count))
    output.replaceSubrange(0..<data.count, with: data)
    output[data.count] = 0x80

    let bitLength = UInt64(data.count) * 8
    let lengthBytes = withUnsafeBytes(of: bitLength.bigEndian) { Data($0) }
    output.replaceSubrange((output.count - 8)..<output.count, with: lengthBytes)
    return output
}

func sha1PreprocessedWords(data: Data) -> [UInt32] {
    let preprocessed = sha1Preprocess(data: data)
    precondition(preprocessed.count.isMultiple(of: 4), "SHA-1 preprocessed data must be word-aligned")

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

func placeholderVariantContext(data: Data, placeholderOffset: Int) -> (wordIndex: Int, byteOffset: Int, bytes: [UInt8]) {
    let preprocessed = sha1Preprocess(data: data)
    let alignedOffset = placeholderOffset & ~0x3
    let end = alignedOffset + 20
    precondition(end <= preprocessed.count, "Placeholder window must fit within preprocessed SHA-1 data")

    let bytes = Array(preprocessed[alignedOffset..<end])
    return (alignedOffset / 4, placeholderOffset & 0x3, bytes)
}
