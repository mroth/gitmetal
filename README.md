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
