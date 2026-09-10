# LemmaSwift tools spike

This directory is a clean tooling experiment. It is deliberately smaller than the
current LemmaSwift verifier and does **not** claim feature parity yet.

```text
tools/
  Package.swift
  check.sh
  test-fixtures.sh
  fixtures/
  src/
```

The layout follows LemmaScript's tooling project:

- implementation files live directly in `src/`;
- independent fixture inputs live directly in `fixtures/`;
- a fixture gets a directory only when filesystem or project configuration is
  part of the behavior under test;
- `test-fixtures.sh` lists every scenario explicitly;
- `check.sh` is the single local validation entry point.

## First vertical slice

The `bindings` command first runs `swiftc -typecheck`, then asks SourceKit for
declaration identities, references, and inferred types and prints that evidence as
JSON. Invalid Swift exits unsuccessfully without publishing a partial report.
Swift USRs remain the
identity throughout this slice; there is no second LemmaSwift symbol-ID system and
no fallback source-name resolver.

```text
Swift source -> swiftc typecheck -> SourceKit -> binding report
```

Dafny emission, specification parsing, verification-subset policy, proof workspace
management, and the production `check` command have not been ported. They must be
added as explicit stages without reintroducing a parallel Swift semantic analyzer.

## Run locally

Use Swift 6.1 or newer with SourceKit available, plus `jq` for fixture assertions.
On macOS, select an Xcode toolchain with `xcode-select`; its macOS SDK is passed
explicitly to both compiler and SourceKit. On Linux, `swiftc` and SourceKit must
come from the same Swift installation; no macOS SDK argument is added. The Linux
branch is not yet CI-validated. Windows is not supported by these shell tools.

```sh
./tools/check.sh
swift run --package-path tools lemmaswift bindings tools/fixtures/bindings.swift
```

`src/` stays flat, and `check.sh` enforces a 200-line limit per implementation file.
The fixtures check overload identities and call targets, generic inference,
shadowed local types, UTF-8 offsets, deterministic JSON, paths containing spaces,
empty input, invalid Swift, and CLI failures.

## Evidence boundary

This slice accepts one standalone Swift library file, not a package, app target,
or multi-file module. It does not accept custom build flags or dependency paths.
Use a consistent compiler/SourceKit installation and do not edit the file while
the command runs; the requests read from disk rather than an atomic snapshot.

The report is the subset exposed by SourceKit, not a complete typed AST. In
particular, indexing omits local-variable identities and references; their type
facts do not establish reference-to-declaration bindings. Reference USRs can also
denote imported declarations outside this report. Types are compiler display
strings, not a normalized type system. USRs and facts can change with Swift
versions. Index positions are one-based lines/UTF-8 columns; type ranges use
zero-based UTF-8 byte offsets and byte lengths. No verification claim follows from
this evidence alone.

Only this tooling spike has moved to `tools/`. Root documentation, scripts, CI,
and examples still describe or depend on the previous `toolchain/` project and
have deliberately not been migrated on this branch.
