# LemmaSwift Rules for This Repo

This repository uses [LemmaSwift](https://docs.lemmaswift.org/) to formally verify pure Swift domain logic via `//@` comment contracts translated to Dafny 4.11.

## Architecture Split

- **`Sources/Core` (Verified):** Put domain models, invariants, state transitions, reducers, and integer/data calculations here as pure value types (`struct`, `enum`).
- **App / UI target (Unverified):** Keep SwiftUI, UIKit, Combine, `Double` formatting, `JSONDecoder` / `Codable` I/O, networking, and `class` / `actor` state outside verified files.
- **Load the `lemmaswift` skill:** Before writing `//@` contracts, editing `lemmaswift.toml`, authoring `.dfy` proof helpers, or fixing verification errors, read `.agents/skills/lemmaswift/SKILL.md` (and its `references/` files as needed).

## Protecting Unverified Boundaries

- `//@ requires` only constrains verified callers. Never expose unchecked public initializers or rely on raw synthesized `Decodable` to protect type invariants.
- Enforce domain invariants at unverified SwiftUI, JSON, and network boundaries using validated `init?` or `throws` constructors in Swift.

## Proof Workspace Ownership

- Never edit `*.dfy.gen` files.
- Add helper assertions or lemmas only in `*.dfy` (leaving all generated lines unchanged and in order) or in standalone files listed under `proofFiles` in `lemmaswift.toml`.
- Never add `{:axiom}`, `assume`, `{:verify false}`, or unapproved `//@ assume` / `//@ extern` to make a check pass.

## Definition of Done

Run all four checks before finishing any task that touches `Sources/Core` or `Proofs/`:

1. `lemmaswift check` — exits `0` with `0 errors` (prefix `CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache` if running inside a restricted macOS sandbox).
2. `lemmaswift freshness` — confirms recorded `Proofs/` match current Swift sources.
3. `dafny audit Proofs/Core/dfyconfig.toml` — reports `0 findings` (or only explicitly approved boundaries).
4. Your Swift / Xcode build and test suite pass.
