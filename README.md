# git 𝖒𝖊𝖙𝖆𝖑 👹
 
Wickedly fast brute forcing of vanity git commit SHAs on Apple Silicon using Metal shaders.

## Demo

<img src="./docs/demo/demo.gif" width="600" />

## Install

Download the latest binary from [GitHub Releases](https://github.com/mroth/gitmetal/releases). 
Requires macOS 26 or newer on Apple Silicon.

## Rough speed comparisons

<!--
```text
Apple M2 Pro
bradfitz/gitbrute              3.1 MH/s  ▏
mroth/gitbrute                  78 MH/s  █▊
gitmetal (committer)           1.2 GH/s  ████████████████████████████▎
gitmetal (whitespace)          2.1 GH/s  ██████████████████████████████████████████████████
```
-->

```text
Apple M4 Pro
bradfitz/gitbrute              3.9 MH/s  ▏
mroth/gitbrute                 118 MH/s  █▋
gitmetal (committer)           2.3 GH/s  ████████████████████████████████▎
gitmetal (whitespace)          3.5 GH/s  ██████████████████████████████████████████████████

SHA-256 repositories
gitmetal (committer)           0.9 GH/s  ████████████▍
gitmetal (whitespace)          1.4 GH/s  ███████████████████▎
```

On a MacBook M4 Pro, 8 character prefixes can typically be found in under one second.

Repositories using the SHA-256 object format are detected automatically. SHA-256
is more expensive to compute, so searches run at a bit under 40% of SHA-1 speed.

## How it works

Vanity commit tools work by tweaking some part of the commit object and
re-hashing until the hash prefix matches the target. They differ in *what*
they mutate and *where* the variant lands in the hash input, which affects both
hashing speed and ecosystem compatibility.

**gitmetal** supports two mutation strategies, selected via `--strategy`:

- **committer** (default): Inserts a 16-character hex suffix into the committer
  name field (e.g. `Jane Doe A1B2C3D4E5F6G7H8`). Hidden in normal `git log`
  output since it shows the author, not the committer. The variant lands in the
  middle of the commit object, so the GPU hashes ~2 blocks per candidate for a
  short commit message, and more (so more slowly) as the message grows.

- **whitespace**: Appends space/tab encoded padding to the end of the commit
  message, aligned so the GPU only hashes a single block per candidate —
  roughly 1.5x faster for short messages, and unaffected by message length. The
  padding is invisible in `git log` but can be stripped
  by editors, hooks, or `--cleanup`.

[lucky-commit](https://github.com/not-an-aardvark/lucky-commit) uses a similar
whitespace approach with OpenCL GPU acceleration.

[bradfitz/gitbrute](https://github.com/bradfitz/gitbrute) and my
[faster fork](https://github.com/mroth/gitbrute) vary the author and committer
timestamps by whole seconds in an expanding search. The changes are subtle — a
short prefix is usually found within a few seconds of the true time — but the
timestamps are visibly altered in the commit metadata.

Some tools (e.g. [gitc0ffee](https://github.com/trichner/gitc0ffee)) add custom
headers to the commit object. Git ignores unknown headers, but its own
maintainers [discourage them](https://git.vger.kernel.narkive.com/c6WDCFlA/extra-headers-in-commit-objects)
— tools like `git commit --amend` and git-gui silently strip them, and
third-party parsers may not handle unknown fields.

| Method | Compatibility | Speed | Used by |
|---|---|---|---|
| Timestamp | Excellent — core metadata | Slowest (full object) | gitbrute |
| Committer name | Good — freeform field, hidden by default | Medium (~2 blocks) | gitmetal |
| Message whitespace | Fragile — easily stripped by tooling | Fastest (~1 block) | gitmetal, lucky-commit |
| Custom header | Poor — discouraged, silently dropped | Varies | gitc0ffee |

----

> [!WARNING]
> This project was largely generated with AI assistance. I'm not a Swift or
> GPU programming expert so I am unable to verify the code as thoroughly as
> my other projects. Feedback is welcome.
