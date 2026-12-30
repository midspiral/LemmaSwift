# Get Started with LemmaSwift

LemmaSwift is a **build-time CLI verifier**, not a library you link into your app. You write contracts in ordinary `//@` Swift comments; Xcode ignores them at compile time, and `lemmaswift check` translates your verified module to Dafny 4.11.0 to prove contract correctness and 64-bit arithmetic safety (`swiftChecked`).

To use it effectively with a coding agent, split your iOS project into two layers:

1. **`Core` (Verified Swift module):** Pure value types (`struct`, `enum`), state machines, reducers, and domain math/parsers. No SwiftUI, UIKit, Combine, `actor`, or mutable `class` state.
2. **`App` / `UI` (Standard iOS target):** SwiftUI views, `@Observable` view models, persistence, and networking that `import Core`.

---

## 1. Install `lemmaswift` and Dafny (One-Time Mac Setup)

Requires macOS 14+ (validated with Xcode 26.5 / Swift 6.3.2) and Dafny 4.11.0.

```sh
git clone https://github.com/midspiral/LemmaSwift.git ~/Tools/LemmaSwift
cd ~/Tools/LemmaSwift

# 1. Build the lemmaswift CLI
./scripts/swift-toolchain-build.sh

# 2. Install pinned Dafny 4.11.0 + bundled Z3 solver
dafny_bin="$(./scripts/install-dafny.sh "$PWD/.cache/dafny-4.11.0")"
```

Add both binaries to your shell profile (`~/.zshrc`) so your terminal and coding agent see them:

```sh
export PATH="$HOME/Tools/LemmaSwift/tools/.build/debug:$(dirname "$dafny_bin"):$PATH"
export LEMMASWIFT_DAFNY="$dafny_bin"
```

Verify the install:

```sh
lemmaswift version
dafny --version
```

---

## 2. Set Up Your iOS Repo Layout

Use a local Swift Package (or separate Xcode framework target) for `Core` alongside your iOS app target, and add `lemmaswift.toml` at the repo root:

```text
MyApp/
├── lemmaswift.toml
├── AGENTS.md
├── Sources/
│   ├── Core/                 # Verified Swift value-type domain logic
│   └── App/                  # SwiftUI views, persistence, networking
└── Proofs/
    └── Core/                 # Generated + authored Dafny proofs (commit to git)
```

Create `lemmaswift.toml`:

```toml
version = 1

[[modules]]
name = "Core"
sourceRoot = "Sources/Core"
proofRoot = "Proofs/Core"
integerModel = "swiftChecked"
textProfile = "opaque"
```

- **`integerModel = "swiftChecked"`** (default): Proves `Int` and fixed-width integer operations never trap on 64-bit overflow or division by zero.
- **`textProfile = "opaque"`**: Supports arbitrary Unicode `String` values (emoji, accents, CJK) for `==`, `!=`, `.isEmpty`, and `Set`/`Dictionary` keys with zero caller assumptions. Switch a module to `"asciiNoCR"` only if you need `.count`, `+`, `.hasPrefix`, or radix parsing on validated ASCII inputs.
- **Selective verification (optional):** Add `sources = ["Verified/"]` and `compilationSources = ["."]` if only part of `Core` carries `//@ verify` annotations. Add `proofFiles = ["Lemmas.dfy"]` for standalone Dafny helper lemmas.

---

## 3. Drop In Rules & Skill for Your Coding Agent (`for-agents/`)

Copy [`for-agents/`](../for-agents/) into your project root to install `AGENTS.md` and the bundled `lemmaswift` skill (`.agents/skills/lemmaswift/SKILL.md` + offline subset and proof/diagnostics references):

```sh
cp -R ~/Tools/LemmaSwift/for-agents/{AGENTS.md,.agents} .
```

Or paste the core rules directly into `AGENTS.md` at your project root:

````markdown
# LemmaSwift Rules for This Repo

## Architecture Split
- Put domain models, state transitions, invariants, and calculations in `Sources/Core` as value types (`struct`, `enum`).
- Keep SwiftUI, UIKit, Combine, `Double`/floating-point formatting, `JSONDecoder`/`Codable` I/O, networking, and `class`/`actor` state in `Sources/App`.
- Consult https://docs.lemmaswift.org/llms.txt, `/subset/`, `/annotations/`, and `/diagnostics/` when hitting unsupported Swift forms.

## Writing Contracts & Protecting Boundaries
- Mark verified declarations with `//@ verify` (add `//@ pure` if called inside other contracts).
- Write preconditions (`//@ requires`), postconditions (`//@ ensures`, using `\result` and `\old(...)` in `mutating` methods), and loop `//@ invariant` / `//@ decreases` clauses in `//@` comments directly above declarations or loops.
- `//@ requires` only constrains verified callers. Never expose unchecked public initializers or raw synthesized `Decodable` on types with invariants—enforce invariants at unverified SwiftUI/JSON boundaries via validated `init?` / `throws` constructors.

## Proof Workspace Ownership
- Never edit `*.dfy.gen` files.
- Put helper proof assertions/lemmas only in `*.dfy` (keeping all generated lines intact and in order) or in standalone `proofFiles` configured in `lemmaswift.toml`.
- Never introduce `{:axiom}`, `assume`, `{:verify false}`, or unapproved `//@ assume` / `//@ extern` to force verification through.

## Definition of Done (Run Before Finishing Any Task)
1. `lemmaswift check` (must exit 0; prefix with `CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache` if running inside a restricted sandbox).
2. `lemmaswift freshness` (must confirm recorded proofs match Swift sources).
3. `dafny audit Proofs/Core/dfyconfig.toml` (must report `0 findings`).
4. Build and test the iOS app (`swift test` or `xcodebuild test`).
````

---

## 4. Verify Your First Slice

Create `Sources/Core/Budget.swift`:

```swift
public struct Budget: Equatable, Sendable {
  public let limitCents: Int
  public private(set) var spentCents: Int

  //@ verify
  //@ ensures \result != nil ==> \result!.limitCents == limitCents
  //@ ensures \result != nil ==> \result!.spentCents == 0
  //@ ensures \result != nil ==> \result!.limitCents >= 0
  public init?(limitCents: Int) {
    guard limitCents >= 0 else { return nil }
    self.limitCents = limitCents
    self.spentCents = 0
  }

  //@ verify
  //@ requires limitCents >= 0
  //@ requires spentCents >= 0 && spentCents <= limitCents
  //@ ensures spentCents >= 0 && spentCents <= limitCents
  //@ ensures \result ==> amountCents >= 0 && spentCents == \old(spentCents) + amountCents
  //@ ensures !\result ==> spentCents == \old(spentCents)
  public mutating func spend(_ amountCents: Int) -> Bool {
    guard amountCents >= 0, amountCents <= limitCents - spentCents else {
      return false
    }
    spentCents += amountCents
    return true
  }
}
```

Run the verifier and auditor from the repo root:

```sh
lemmaswift check
dafny audit Proofs/Core/dfyconfig.toml
```

Expected output:

```text
check: Core [swiftChecked, opaque]
Dafny program verifier finished with 20 verified, 0 errors
...
Dafny auditor completed with 0 findings
```

Call `Core` directly from SwiftUI in `Sources/App/`:

```swift
import SwiftUI
import Core

struct BudgetView: View {
  @State private var budget = Budget(limitCents: 5_000)!

  var body: some View {
    VStack {
      Text("Remaining: \(budget.limitCents - budget.spentCents)¢")
      Button("Spend $12") { _ = budget.spend(1_200) }
    }
  }
}
```

Commit both `Sources/` and `Proofs/` (including `Proofs/proof-manifest.json`).

---

## 5. Day-to-Day Workflow with Your Agent

Prompt your agent by naming **both the feature and the invariants** it must prove:

> *"Build the split-bill calculator in `Core` and wire up `SplitBillView` in `App`. Prove with LemmaSwift that allocated shares are non-negative, never overflow `Int`, and always sum exactly to `totalCents`."*

The agent loops on four commands:

| Command | When to run it |
| --- | --- |
| `lemmaswift check` | Translate `Core`, merge proof additions, prove with Dafny, and update `Proofs/`. |
| `lemmaswift regen` | Re-generate `.dfy.gen` and three-way merge `.dfy` *without* running Dafny (when authoring helper proofs in `.dfy`). |
| `lemmaswift freshness` | CI gate: verify committed `Proofs/` match current Swift sources. |
| `dafny audit Proofs/Core/dfyconfig.toml` | CI gate: confirm zero hidden `{:axiom}`, `//@ assume`, or unapproved `//@ extern` escapes. |

## Next

- [Signal-iOS with LemmaSwift (`midspiral/Signal-iOS-lemmaswift`)](https://github.com/midspiral/Signal-iOS-lemmaswift/tree/lemmaswift) — real-world brownfield verification (145 declarations across 35 unmodified production Signal-iOS Swift files; see [`README_LemmaSwift.md`](https://github.com/midspiral/Signal-iOS-lemmaswift/blob/lemmaswift/README_LemmaSwift.md))
- [LemmaSwift Showcase (`midspiral/lemmaswift-showcase`)](https://github.com/midspiral/lemmaswift-showcase) *(soon to be public)* — 17 greenfield Swift 6 + Dafny 4.11 case studies and 16 macOS/iOS SwiftUI apps following this `Core` / `App` split
- [Verified Swift subset](SUBSET.md) — accepted Swift constructs and explicit refusals
- [Annotation reference](ANNOTATIONS.md) — `//@` directives, `\old(...)`, quantifiers, and loop invariants
- [Diagnostics](DIAGNOSTICS.md) — interpreting compiler, frontend, and Dafny verification errors
