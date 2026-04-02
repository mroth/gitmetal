# git 𝖒𝖊𝖙𝖆𝖑 👹
 
Wickedly fast brute forcing of vanity git commit SHAs on Apple Silicon using Metal shaders.

## Demo

<!-- ![demo recording](./docs/demo/demo.gif) -->
<img src="./docs/demo/demo.gif" width="600" />

## Rough speed comparisons

```text
Apple M2 Pro
bradfitz/gitbrute   3.1 MH/s  ▏
mroth/gitbrute     47.8 MH/s  ██
mroth/gitmetal      1.2 GH/s  ██████████████████████████████████████████████████

Apple M4 Pro
bradfitz/gitbrute   3.9 MH/s  ▏
mroth/gitbrute     62.1 MH/s  █▊
mroth/gitmetal      1.7 GH/s  ██████████████████████████████████████████████████
```

On my M2 Pro laptop, 8 character prefixes can typically be found in ~2 seconds.

## How it works

Vanity commit tools work by tweaking some part of the commit object and
re-hashing until the SHA-1 prefix matches the target. They differ in *what*
they mutate and *where* the variant lands in the SHA-1 input, which affects both
hashing speed and ecosystem compatibility.

**gitmetal** inserts a 16-character hex suffix into the committer name field
(e.g. `Jane Doe A1B2C3D4E5F6G7H8`). This is hidden in normal `git log`
output since it shows the author, not the committer. Because the variant is in
the middle of the commit object, the GPU must compress from the variant block
onward — typically two SHA-1 blocks per candidate.

[lucky-commit](https://github.com/not-an-aardvark/lucky-commit) appends
whitespace padding to the end of the commit message, aligned so only a single
SHA-1 block needs to be hashed per attempt. This is faster per candidate, but
the padding can be stripped by editors, hooks, `--cleanup`, or
`git format-patch`/`git am` roundtrips, silently invalidating the vanity hash.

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
| Message whitespace | Fragile — easily stripped by tooling | Fastest (~1 block) | lucky-commit |
| Custom header | Poor — discouraged, silently dropped | Varies | gitc0ffee |
