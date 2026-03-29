#include <metal_stdlib>

using namespace metal;

constant uchar kHexDigits[16] = {
    '0', '1', '2', '3', '4', '5', '6', '7',
    '8', '9', 'A', 'B', 'C', 'D', 'E', 'F'
};

inline uint buildPatchedWord(
    constant uchar *variantBytes,
    ulong current,
    uint localWord,
    uint variantByteOffset
) {
    const uint byteBase = localWord * 4u;
    uint result = 0u;

    for (uint i = 0; i < 4; ++i) {
        const uint absoluteByte = byteBase + i;
        uchar byte = variantBytes[absoluteByte];
        if (absoluteByte >= variantByteOffset && absoluteByte < variantByteOffset + 16u) {
            const uint nibbleIndex = absoluteByte - variantByteOffset;
            byte = kHexDigits[(current >> (60u - nibbleIndex * 4u)) & 0xFu];
        }
        result = (result << 8u) | uint(byte);
    }

    return result;
}

#define SHA1_STEP(FUNC, K, WORD) \
    { \
        const uint temp = rotate(A, 5u) + FUNC + E + K + WORD; \
        E = D; \
        D = C; \
        C = rotate(B, 30u); \
        B = A; \
        A = temp; \
    }

kernel void sha1PrefixSearch(
    device const uint *messageWords [[buffer(0)]],
    constant uint &messageWordCount [[buffer(1)]],
    constant uint *target [[buffer(2)]],
    constant uint &precisionBits [[buffer(3)]],
    constant uint &variantWordIndex [[buffer(4)]],
    constant uint &variantByteOffset [[buffer(5)]],
    constant ulong &start [[buffer(6)]],
    constant uint &threadsInGrid [[buffer(7)]],
    constant uint &iterationsPerThread [[buffer(8)]],
    constant uchar *variantBytes [[buffer(9)]],
    device atomic_uint *found [[buffer(10)]],
    device ulong *matchedValue [[buffer(11)]],
    uint gid [[thread_position_in_grid]]
) {
    const uint chunkCount = messageWordCount / 16u;
    const uint fullWords = precisionBits / 32u;
    const uint remainder = precisionBits & 31u;

    for (uint iteration = 0; iteration < iterationsPerThread; ++iteration) {
        if (atomic_load_explicit(found, memory_order_relaxed) != 0u) {
            return;
        }

        const ulong current = start + ulong(gid) + ulong(iteration) * ulong(threadsInGrid);

        uint H0 = 0x67452301u;
        uint H1 = 0xEFCDAB89u;
        uint H2 = 0x98BADCFEu;
        uint H3 = 0x10325476u;
        uint H4 = 0xC3D2E1F0u;

        for (uint chunkIndex = 0; chunkIndex < chunkCount; ++chunkIndex) {
            uint W[16];
            const uint chunkBase = chunkIndex * 16u;
            #pragma unroll
            for (uint t = 0; t < 16; ++t) {
                W[t] = messageWords[chunkBase + t];
            }

            if (chunkBase <= variantWordIndex + 4u && variantWordIndex <= chunkBase + 15u) {
                const int firstLocalWord = int(variantWordIndex) - int(chunkBase);
                #pragma unroll
                for (uint patchedWord = 0; patchedWord < 5; ++patchedWord) {
                    const int localWord = firstLocalWord + int(patchedWord);
                    if (localWord >= 0 && localWord < 16) {
                        W[localWord] = buildPatchedWord(
                            variantBytes,
                            current,
                            patchedWord,
                            variantByteOffset
                        );
                    }
                }
            }

            uint A = H0;
            uint B = H1;
            uint C = H2;
            uint D = H3;
            uint E = H4;

            #pragma unroll
            for (uint round = 0; round < 16u; ++round) {
                SHA1_STEP((B & C) | ((~B) & D), 0x5A827999u, W[round]);
            }

            #pragma unroll
            for (uint round = 16u; round < 20u; ++round) {
                const uint word = rotate(
                    W[(round - 3u) & 15u] ^
                    W[(round - 8u) & 15u] ^
                    W[(round - 14u) & 15u] ^
                    W[round & 15u],
                    1u
                );
                W[round & 15u] = word;
                SHA1_STEP((B & C) | ((~B) & D), 0x5A827999u, word);
            }

            #pragma unroll
            for (uint round = 20u; round < 40u; ++round) {
                const uint word = rotate(
                    W[(round - 3u) & 15u] ^
                    W[(round - 8u) & 15u] ^
                    W[(round - 14u) & 15u] ^
                    W[round & 15u],
                    1u
                );
                W[round & 15u] = word;
                SHA1_STEP(B ^ C ^ D, 0x6ED9EBA1u, word);
            }

            #pragma unroll
            for (uint round = 40u; round < 60u; ++round) {
                const uint word = rotate(
                    W[(round - 3u) & 15u] ^
                    W[(round - 8u) & 15u] ^
                    W[(round - 14u) & 15u] ^
                    W[round & 15u],
                    1u
                );
                W[round & 15u] = word;
                SHA1_STEP((B & C) | (B & D) | (C & D), 0x8F1BBCDCu, word);
            }

            #pragma unroll
            for (uint round = 60u; round < 80u; ++round) {
                const uint word = rotate(
                    W[(round - 3u) & 15u] ^
                    W[(round - 8u) & 15u] ^
                    W[(round - 14u) & 15u] ^
                    W[round & 15u],
                    1u
                );
                W[round & 15u] = word;
                SHA1_STEP(B ^ C ^ D, 0xCA62C1D6u, word);
            }

            H0 += A;
            H1 += B;
            H2 += C;
            H3 += D;
            H4 += E;
        }

        const uint digest[5] = { H0, H1, H2, H3, H4 };

        bool matches = true;
        for (uint i = 0; i < fullWords; ++i) {
            if (digest[i] != target[i]) {
                matches = false;
                break;
            }
        }

        if (!matches) {
            continue;
        }

        if (remainder != 0u) {
            const uint mask = 0xFFFFFFFFu << (32u - remainder);
            if ((digest[fullWords] & mask) != target[fullWords]) {
                continue;
            }
        }

        if (atomic_exchange_explicit(found, 1u, memory_order_relaxed) == 0u) {
            *matchedValue = current;
        }
        return;
    }
}

#undef SHA1_STEP
