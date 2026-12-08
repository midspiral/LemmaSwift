---
title: "Installation"
description: "Build the current tools/ SwiftPM package and install the CI-tested Dafny release."
---

LemmaSwift runs from a source checkout. The active SwiftPM package is `tools/`.

## Prerequisites

- macOS 14 or newer, the package's declared minimum
- Swift 6.3.2 with its matching compiler and SourceKit installation, as used in CI
- [Dafny 4.11.0](https://github.com/dafny-lang/dafny/releases/tag/v4.11.0)
- git

CI runs on macOS 26 with Xcode 26.5 and Swift 6.3.2. Other host/toolchain combinations are not
validated by that gate; Linux is currently unvalidated. The package declares Swift tools version
6.1 and pins SwiftSyntax 603.0.2, but that tools-version declaration is not a tested Swift 6.1
compatibility claim. SourceKit comes from the selected Swift toolchain, and hashing uses CryptoKit.

## Build the CLI

```sh
git clone https://github.com/midspiral/LemmaSwift.git
cd LemmaSwift
./scripts/swift-toolchain-build.sh
tools/.build/debug/lemmaswift version
```

The build script runs SwiftPM in `tools/`. For convenient local use, add its binary directory to
your shell's `PATH` from the repository root:

```sh
export PATH="$(swift build --package-path tools --show-bin-path):$PATH"
```

## Install and validate Dafny

The repository installer downloads the pinned release, checks its archive digest, and returns a
wrapper that uses the bundled solver:

```sh
lemmaswift_dafny="$(./scripts/install-dafny.sh "$PWD/.cache/dafny-4.11.0")"
export PATH="$(dirname "$lemmaswift_dafny"):$PATH"
export LEMMASWIFT_DAFNY="$lemmaswift_dafny"
swift --version
dafny --version
```

Use Dafny 4.11.0, the version installed and checked by CI. The CLI does not itself enforce that
version. Direct-file `check` finds `dafny` on `PATH`; configured workspace checks also accept
`LEMMASWIFT_DAFNY` as an executable path.

## Try a file

From the repository root:

```sh
lemmaswift gen tools/fixtures/contracts.swift
lemmaswift check tools/fixtures/contracts.swift
```

`gen` prints Dafny without proving it. `check` translates the file and invokes Dafny. Neither
command needs a configuration for this fixture.

## Optional development tests

The full fixture and proof suites additionally require Bash, `jq`, Node.js, and npm. Node/npm are
used by the paired LemmaScript reference checks.

```sh
./scripts/swift-toolchain-test.sh
```

The test script builds the current tools and runs the suites. It does not accept SwiftPM
test-filter arguments.

## Configure a module

For persistent, additions-only proof files, create `lemmaswift.toml` at your project root:

```toml
version = 1

[[modules]]
name = "Core"
sourceRoot = "Sources/Core"
proofRoot = "Proofs/Core"
integerModel = "swiftChecked"
textProfile = "asciiNoCR"
```

Both model keys are optional; the defaults are `swiftChecked` and `asciiNoCR` (set
`integerModel = "mathematical"` explicitly to opt into unbounded mathematical `Int`).
The supported text profiles are `asciiNoCR` (ASCII without `\r`, with `.count`, `+`, `.hasPrefix`,
and `.hasSuffix`) and `opaque` (arbitrary Unicode with canonical NFC equality, `.isEmpty`, and
collection membership). `utf8Bytes`, `unicodeNFC`, and `grapheme` are not supported by
Swift-to-Dafny translation.

A module may set `sources = ["Verified.swift", "Verified"]` to select files or subdirectories
beneath its source root. See the [CLI reference](/reference/cli/) for compiler-context settings and
module selection.

## Next

- [Hello, LemmaSwift](/tutorials/hello-lemmaswift/) — verify a function, then create a proof workspace
- [CLI reference](/reference/cli/) — commands, flags, and configuration
- [Verified Swift subset](/subset/) — supported source constructs
