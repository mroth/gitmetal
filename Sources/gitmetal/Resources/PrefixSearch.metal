#include <metal_stdlib>

using namespace metal;

constant uchar kHexDigits[16] = {
    '0', '1', '2', '3', '4', '5', '6', '7',
    '8', '9', 'A', 'B', 'C', 'D', 'E', 'F'
};

constant uint kChunkCount [[function_constant(0)]];
constant uint kVariantWordIndex [[function_constant(1)]];
constant uint kVariantByteOffset [[function_constant(2)]];
constant uint kIterationsPerThread [[function_constant(3)]];
constant uint kVariantByteCount [[function_constant(4)]];
constant uint kVariantEncoding [[function_constant(5)]]; // 0 = hex, 1 = whitespace
constant bool kIsSHA256 [[function_constant(6)]];
constant uint kStateWords = kIsSHA256 ? 8u : 5u;
constant uint kRounds = kIsSHA256 ? 64u : 80u;
constant uint kVariantWordCount = (kVariantByteOffset + kVariantByteCount + 3u) / 4u;
constant uint kLastVariantChunk = (kVariantWordIndex + kVariantWordCount - 1u) / 16u;

inline uint buildPatchedWord(
    constant uchar *variantBytes,
    ulong current,
    uint localWord
) {
    const uint byteBase = localWord * 4u;
    uint result = 0u;

    for (uint i = 0; i < 4; ++i) {
        const uint absoluteByte = byteBase + i;
        uchar byte = variantBytes[absoluteByte];
        if (absoluteByte >= kVariantByteOffset && absoluteByte < kVariantByteOffset + kVariantByteCount) {
            const uint bitIndex = absoluteByte - kVariantByteOffset;
            if (kVariantEncoding == 0u) {
                // Hex: 4 bits per byte, 16 bytes = 64 bits
                byte = kHexDigits[(current >> (60u - bitIndex * 4u)) & 0xFu];
            } else {
                // Whitespace: 1 bit per byte, space=0 tab=1
                byte = ((current >> (47u - bitIndex)) & 1u) ? '\t' : ' ';
            }
        }
        result = (result << 8u) | uint(byte);
    }

    return result;
}

#define SHA1_STEP(FUNC, K, WORD) \
    { \
        const uint temp = rotate(A, 5u) + (FUNC) + E + (K) + (WORD); \
        E = D; \
        D = C; \
        C = rotate(B, 30u); \
        B = A; \
        A = temp; \
    }

inline void sha1Compress(thread uint *H, thread uint *W) {
    uint A = H[0];
    uint B = H[1];
    uint C = H[2];
    uint D = H[3];
    uint E = H[4];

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

    H[0] += A;
    H[1] += B;
    H[2] += C;
    H[3] += D;
    H[4] += E;
}

// As above, but for a block whose round inputs were precomputed by the host.
inline void sha1CompressFixed(thread uint *H, constant uint *roundInputs) {
    uint A = H[0];
    uint B = H[1];
    uint C = H[2];
    uint D = H[3];
    uint E = H[4];

    #pragma unroll
    for (uint round = 0u; round < 20u; ++round) {
        SHA1_STEP((B & C) | ((~B) & D), 0u, roundInputs[round]);
    }

    #pragma unroll
    for (uint round = 20u; round < 40u; ++round) {
        SHA1_STEP(B ^ C ^ D, 0u, roundInputs[round]);
    }

    #pragma unroll
    for (uint round = 40u; round < 60u; ++round) {
        SHA1_STEP((B & C) | (B & D) | (C & D), 0u, roundInputs[round]);
    }

    #pragma unroll
    for (uint round = 60u; round < 80u; ++round) {
        SHA1_STEP(B ^ C ^ D, 0u, roundInputs[round]);
    }

    H[0] += A;
    H[1] += B;
    H[2] += C;
    H[3] += D;
    H[4] += E;
}

#undef SHA1_STEP

constant uint kSHA256RoundConstants[64] = {
    0x428A2F98u, 0x71374491u, 0xB5C0FBCFu, 0xE9B5DBA5u, 0x3956C25Bu, 0x59F111F1u, 0x923F82A4u, 0xAB1C5ED5u,
    0xD807AA98u, 0x12835B01u, 0x243185BEu, 0x550C7DC3u, 0x72BE5D74u, 0x80DEB1FEu, 0x9BDC06A7u, 0xC19BF174u,
    0xE49B69C1u, 0xEFBE4786u, 0x0FC19DC6u, 0x240CA1CCu, 0x2DE92C6Fu, 0x4A7484AAu, 0x5CB0A9DCu, 0x76F988DAu,
    0x983E5152u, 0xA831C66Du, 0xB00327C8u, 0xBF597FC7u, 0xC6E00BF3u, 0xD5A79147u, 0x06CA6351u, 0x14292967u,
    0x27B70A85u, 0x2E1B2138u, 0x4D2C6DFCu, 0x53380D13u, 0x650A7354u, 0x766A0ABBu, 0x81C2C92Eu, 0x92722C85u,
    0xA2BFE8A1u, 0xA81A664Bu, 0xC24B8B70u, 0xC76C51A3u, 0xD192E819u, 0xD6990624u, 0xF40E3585u, 0x106AA070u,
    0x19A4C116u, 0x1E376C08u, 0x2748774Cu, 0x34B0BCB5u, 0x391C0CB3u, 0x4ED8AA4Au, 0x5B9CCA4Fu, 0x682E6FF3u,
    0x748F82EEu, 0x78A5636Fu, 0x84C87814u, 0x8CC70208u, 0x90BEFFFAu, 0xA4506CEBu, 0xBEF9A3F7u, 0xC67178F2u
};

inline uint rotateRight(uint value, uint amount) {
    return rotate(value, 32u - amount);
}

#define SHA256_STEP(K, WORD) \
    { \
        const uint temp1 = I + \
            (rotateRight(E, 6u) ^ rotateRight(E, 11u) ^ rotateRight(E, 25u)) + \
            ((E & F) | (~E & G)) + (K) + (WORD); \
        const uint temp2 = \
            (rotateRight(A, 2u) ^ rotateRight(A, 13u) ^ rotateRight(A, 22u)) + \
            ((A & B) | (C & (A | B))); \
        I = G; \
        G = F; \
        F = E; \
        E = D + temp1; \
        D = C; \
        C = B; \
        B = A; \
        A = temp1 + temp2; \
    }

// Computes the message word for rounds 16 and up, updating the circular buffer in place.
inline uint sha256NextWord(thread uint *W, uint round) {
    const uint w15 = W[(round - 15u) & 15u];
    const uint w2 = W[(round - 2u) & 15u];
    W[round & 15u] +=
        (rotateRight(w15, 7u) ^ rotateRight(w15, 18u) ^ (w15 >> 3u)) +
        W[(round - 7u) & 15u] +
        (rotateRight(w2, 17u) ^ rotateRight(w2, 19u) ^ (w2 >> 10u));
    return W[round & 15u];
}

inline void sha256Compress(thread uint *H, thread uint *W) {
    uint A = H[0];
    uint B = H[1];
    uint C = H[2];
    uint D = H[3];
    uint E = H[4];
    uint F = H[5];
    uint G = H[6];
    uint I = H[7];

    // Keep these as separate 16-round loops. Folding them into one 64-round loop, or nesting
    // them in an outer loop, measured roughly 3x slower on an M4 Pro.
    #pragma unroll
    for (uint round = 0u; round < 16u; ++round) {
        SHA256_STEP(kSHA256RoundConstants[round], W[round]);
    }

    #pragma unroll
    for (uint round = 16u; round < 32u; ++round) {
        const uint word = sha256NextWord(W, round);
        SHA256_STEP(kSHA256RoundConstants[round], word);
    }

    #pragma unroll
    for (uint round = 32u; round < 48u; ++round) {
        const uint word = sha256NextWord(W, round);
        SHA256_STEP(kSHA256RoundConstants[round], word);
    }

    #pragma unroll
    for (uint round = 48u; round < 64u; ++round) {
        const uint word = sha256NextWord(W, round);
        SHA256_STEP(kSHA256RoundConstants[round], word);
    }

    H[0] += A;
    H[1] += B;
    H[2] += C;
    H[3] += D;
    H[4] += E;
    H[5] += F;
    H[6] += G;
    H[7] += I;
}

// As above, but for a block whose round inputs were precomputed by the host.
inline void sha256CompressFixed(thread uint *H, constant uint *roundInputs) {
    uint A = H[0];
    uint B = H[1];
    uint C = H[2];
    uint D = H[3];
    uint E = H[4];
    uint F = H[5];
    uint G = H[6];
    uint I = H[7];

    #pragma unroll
    for (uint round = 0u; round < 16u; ++round) {
        SHA256_STEP(0u, roundInputs[round]);
    }

    #pragma unroll
    for (uint round = 16u; round < 32u; ++round) {
        SHA256_STEP(0u, roundInputs[round]);
    }

    #pragma unroll
    for (uint round = 32u; round < 48u; ++round) {
        SHA256_STEP(0u, roundInputs[round]);
    }

    #pragma unroll
    for (uint round = 48u; round < 64u; ++round) {
        SHA256_STEP(0u, roundInputs[round]);
    }

    H[0] += A;
    H[1] += B;
    H[2] += C;
    H[3] += D;
    H[4] += E;
    H[5] += F;
    H[6] += G;
    H[7] += I;
}

#undef SHA256_STEP

kernel void prefixSearch(
    device const uint *messageWords [[buffer(0)]],
    device const uint *initialState [[buffer(1)]],
    constant uint *target [[buffer(2)]],
    constant uint &precisionBits [[buffer(3)]],
    constant ulong &start [[buffer(4)]],
    constant uint &threadsInGrid [[buffer(5)]],
    constant uchar *variantBytes [[buffer(6)]],
    device atomic_uint *found [[buffer(7)]],
    device ulong *matchedValue [[buffer(8)]],
    constant uint *tailRoundInputs [[buffer(9)]],
    uint gid [[thread_position_in_grid]]
) {
    const uint fullWords = precisionBits / 32u;
    const uint remainder = precisionBits & 31u;

    for (uint iteration = 0; iteration < kIterationsPerThread; ++iteration) {
        if (atomic_load_explicit(found, memory_order_relaxed) != 0u) {
            return;
        }

        const ulong current = start + ulong(gid) + ulong(iteration) * ulong(threadsInGrid);

        uint H[8];
        #pragma unroll
        for (uint i = 0; i < kStateWords; ++i) {
            H[i] = initialState[i];
        }

        #pragma unroll
        for (uint chunkIndex = 0; chunkIndex < kChunkCount; ++chunkIndex) {
            if (chunkIndex > kLastVariantChunk) {
                constant uint *roundInputs = tailRoundInputs + chunkIndex * kRounds;
                if (kIsSHA256) {
                    sha256CompressFixed(H, roundInputs);
                } else {
                    sha1CompressFixed(H, roundInputs);
                }
                continue;
            }

            uint W[16];
            const uint chunkBase = chunkIndex * 16u;
            #pragma unroll
            for (uint t = 0; t < 16; ++t) {
                W[t] = messageWords[chunkBase + t];
            }

            if (chunkBase <= kVariantWordIndex + kVariantWordCount - 1u && kVariantWordIndex <= chunkBase + 15u) {
                const int firstLocalWord = int(kVariantWordIndex) - int(chunkBase);
                #pragma unroll
                for (uint patchedWord = 0; patchedWord < kVariantWordCount; ++patchedWord) {
                    const int localWord = firstLocalWord + int(patchedWord);
                    if (localWord >= 0 && localWord < 16) {
                        W[localWord] = buildPatchedWord(
                            variantBytes,
                            current,
                            patchedWord
                        );
                    }
                }
            }

            if (kIsSHA256) {
                sha256Compress(H, W);
            } else {
                sha1Compress(H, W);
            }
        }

        bool matches = true;
        for (uint i = 0; i < fullWords; ++i) {
            if (H[i] != target[i]) {
                matches = false;
                break;
            }
        }

        if (!matches) {
            continue;
        }

        if (remainder != 0u) {
            const uint mask = 0xFFFFFFFFu << (32u - remainder);
            if ((H[fullWords] & mask) != target[fullWords]) {
                continue;
            }
        }

        if (atomic_exchange_explicit(found, 1u, memory_order_relaxed) == 0u) {
            *matchedValue = current;
        }
        return;
    }
}
