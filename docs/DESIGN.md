# Design: GPU-accelerated commit hash prefix search

This document explains how gitmetal achieves gigahash-level throughput by
splitting hashing work between the CPU and GPU.

## Background: SHA-1 block structure

SHA-1 processes input in 64-byte (512-bit) blocks. Each block is compressed into
a running 5-word (160-bit) state via 80 rounds of mixing. The final state is the
hash digest.

A git commit object looks like:

    commit <length>\0<body>

For a typical commit this is 200-400 bytes, which SHA-1 pads out to 4-7 blocks.

## SHA-256 repositories

Repositories created with `--object-format=sha256` name objects with SHA-256
instead. gitmetal detects this via `git rev-parse --show-object-format`.

SHA-256 uses the same 64-byte blocks and the same padding as SHA-1, so
everything below about precomputation and alignment applies to both. Only the
state size (8 words rather than 5) and the compression function (64 more
expensive rounds rather than 80) differ.

## The key insight: partial precomputation

The variant (the bytes we mutate during the search) always falls within a known
region of the commit object. Every block _before_ the one containing the variant
is identical across all candidates. The CPU compresses those prefix blocks once,
producing an intermediate hash state. The GPU then only needs to compress the
remaining "tail" blocks — typically 1-2 blocks instead of 4-7.

This is implemented in `prepareSearchLayout()` in SHA1.swift:

1. Preprocess the full commit object with SHA-1 padding (append 0x80 bit,
   zero-pad, append 64-bit big-endian length).
2. Locate which 64-byte block the variant starts in.
3. CPU-compress all blocks before that one → `prefixState`.
4. Pass `prefixState` + remaining `tailWords` (and `tailRoundInputs`, see below) to
   the GPU.

## Mutation strategies and block alignment

### Committer strategy

Inserts a 16-byte hex counter into the committer name field. This lands in the
middle of the commit object, so the variant typically falls in block 2-3 of 5-6.
The GPU hashes ~2 tail blocks per candidate for a short commit message, plus one
more for every additional 64 bytes of message.

The blocks after the variant are the same for every candidate, but still have to
be compressed since their input state differs. Their message schedule does not
depend on that state though, so the CPU expands it once, adds in the round
constants, and passes the results as `tailRoundInputs`. On an M4 Pro this
measured 19% (SHA-1) and 26% (SHA-256) faster for a short message, and 41% and
64% faster for a 1 KB commit.

### Whitespace strategy (~1.5x faster or more)

Appends 48 bytes of space/tab encoded padding to the end of the commit message.
The padding offset is carefully chosen so it starts exactly on a 64-byte block
boundary. Since SHA-1 padding (the 0x80 byte and length field) occupies at most
9 bytes after the variant, the variant + SHA-1 padding fit in a single final
block. The GPU hashes just 1 block per candidate.

The alignment calculation in `prepareWhitespaceMutation()` iterates to converge
because the git object header (`commit <length>\0`) is itself variable-length —
adding padding changes the body length, which changes the header length, which
shifts the alignment. Three iterations are sufficient.

## Metal shader design

The shader (`PrefixSearch.metal`) is specialized per-search using Metal
function constants:

| Constant              | Purpose                                          |
|-----------------------|--------------------------------------------------|
| `kChunkCount`         | Number of 64-byte tail blocks to hash            |
| `kVariantWordIndex`   | Word offset of the variant within the tail       |
| `kVariantByteOffset`  | Byte offset within the variant's first word      |
| `kVariantByteCount`   | Total variant bytes (16 for hex, 48 for ws)      |
| `kVariantEncoding`    | 0 = hex (4 bits/byte), 1 = whitespace (1 bit/byte) |
| `kIsSHA256`           | Selects the SHA-256 compression function         |
| `kIterationsPerThread`| Candidates per thread per dispatch (8)           |

Using function constants rather than runtime branches lets the Metal compiler
eliminate dead code paths and unroll loops with known bounds. The pipeline is
compiled once per unique shape and cached.

### Per-thread work

Each GPU thread:

1. Computes its candidate counter value from `start + gid + iteration * gridSize`.
2. Copies the tail message words into registers.
3. Patches the variant words by encoding the counter as hex digits or
   space/tab bytes (`buildPatchedWord`).
4. Runs SHA-1 or SHA-256 compression on the tail blocks, starting from `prefixState`.
   Blocks after the variant use their precomputed round inputs.
5. Compares the resulting digest against the target prefix using a precision
   bitmask (only the first N bits matter, where N = prefix hex chars * 4).
6. On match, atomically writes the result.

The shader uses `#pragma unroll` on all round loops and the chunk loop.
The 80 SHA-1 rounds are split into four groups matching SHA-1's round functions, with
the message schedule computed inline using the standard circular buffer trick
(`W[round & 15]`).

The 64 SHA-256 rounds are likewise split into four separate loops of 16. This
matters for speed: a single 64-round loop, or an outer loop around a 16-round
one, measured about 3x slower on an M4 Pro.

### Early exit

Each thread checks an atomic `found` flag before starting a new iteration. Once
any thread finds a match, remaining threads exit on their next iteration
boundary. This wastes at most one iteration's worth of work across the grid.

## Dispatch model

The host dispatches `globalSize` threads (default 2^20 ≈ 1M) per command buffer.
Each thread processes `kIterationsPerThread` (8) candidates, so each dispatch
covers `globalSize * 8` candidates. The host loops, bumping the start counter,
until a match is found or the 64-bit search space is exhausted.

Progress is sampled every 100ms between dispatches for the terminal UI.
