---
title: "Installation"
description: "Build LemmaSwift from source with SwiftPM and connect it to the pinned Dafny prover."
---

LemmaSwift currently runs from a source checkout.

## Prerequisites

- macOS 13 or newer
- a Swift 6.1-compatible toolchain
- [Dafny 4.11.0](https://github.com/dafny-lang/dafny/releases/tag/v4.11.0)
- git

The repository pins swift-syntax 601.0.1, swift-crypto 3.15.1, and Dafny 4.11.0. The `grapheme`
text profile has an additional compatibility gate: the executing Swift standard library's
segmentation must match a Unicode version carried by the toolchain. Run the full tests before using
that profile on a new toolchain.

## Build the CLI

```sh
git clone https://github.com/midspiral/LemmaSwift.git
cd LemmaSwift
./scripts/swift-toolchain-build.sh
toolchain/.build/debug/lemmaswift version
```

For convenient local use, add the debug binary directory to your shell's `PATH`:

```sh
export PATH="$PWD/toolchain/.build/debug:$PATH"
```

## Validate the checkout

```sh
./scripts/swift-toolchain-test.sh
dafny --version
```

The Dafny version must be exactly 4.11.0. A test failure in the host-Swift grapheme conformance gate
means that toolchain/runtime is not currently supported for `textProfile = "grapheme"`. As of
2026-09-04 that gate fails on Swift 6.3.3, whose segmentation matches neither carried Unicode
version; `lemmaswift check` does not enforce the gate, so a `grapheme` proof built on such a host
is a claim about runtimes in the carried range rather than about that host.

## Configure a module

Create `lemmaswift.toml` at the project root:

```toml
version = 1

[[modules]]
name = "Core"
sourceRoot = "Sources/Core"
proofRoot = "Proofs/Core"
integerModel = "mathematical"
textProfile = "asciiNoCR"
```

Both model keys are optional. Their defaults are `mathematical` and `asciiNoCR`. A module may also
set `sources = ["Verified.swift", "Verified"]` to select exact files or subdirectories beneath its
source root.

## Next

- [Hello, LemmaSwift](/tutorials/hello-lemmaswift/) — create and verify a first module
- [CLI reference](/reference/cli/) — commands and flags
- [Annotations and contracts](/annotations/) — the complete directive language
