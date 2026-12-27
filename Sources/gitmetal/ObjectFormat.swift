import CryptoKit
import Foundation

/// The hash algorithm a repository uses to name its objects.
enum ObjectFormat: String, CaseIterable {
    case sha1
    case sha256

    var hexLength: Int {
        initialState.count * 8
    }

    var initialState: [UInt32] {
        switch self {
        case .sha1: sha1InitialState
        case .sha256: sha256InitialState
        }
    }

    func compress(words: [UInt32]) -> [UInt32] {
        switch self {
        case .sha1: sha1Compress(words: words)
        case .sha256: sha256Compress(words: words)
        }
    }

    func roundInputs(block: ArraySlice<UInt32>) -> [UInt32] {
        switch self {
        case .sha1: sha1RoundInputs(block: block)
        case .sha256: sha256RoundInputs(block: block)
        }
    }

    func hex(of data: Data) -> String {
        switch self {
        case .sha1: hexString(Insecure.SHA1.hash(data: data))
        case .sha256: hexString(SHA256.hash(data: data))
        }
    }
}

private func hexString(_ digest: some Sequence<UInt8>) -> String {
    digest.map { String(format: "%02x", $0) }.joined()
}
