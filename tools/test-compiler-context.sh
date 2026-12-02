#!/usr/bin/env bash
set -euo pipefail

tools_dir="$(cd "$(dirname "$0")" && pwd)"
command -v dafny >/dev/null || { echo "ERROR: compiler-context proofs require Dafny" >&2; exit 1; }
command -v jq >/dev/null || { echo "ERROR: compiler-context tests require jq" >&2; exit 1; }
export LEMMASWIFT_DAFNY="$(command -v dafny)"
if [[ -n "${LEMMASWIFT:-}" ]]; then
  cli=("$LEMMASWIFT")
else
  cli=(swift run --package-path "$tools_dir" --quiet lemmaswift)
fi
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/lemmaswift-compiler-context.XXXXXX")"
test_dir="$(cd "$test_dir" && pwd)"
trap 'rm -r "$test_dir"' EXIT

fail() {
  echo "ERROR: $1" >&2
  exit 1
}

checked() {
  if ! "${cli[@]}" check --config "$test_dir/lemmaswift.toml" \
    >"$test_dir/stdout" 2>"$test_dir/stderr"; then
    sed -n '1,100p' "$test_dir/stderr" >&2
    fail "configured compiler context did not verify"
  fi
  rg -Fq "0 errors" "$test_dir/stdout" || fail "configured check did not report successful proof"
}

fresh() {
  if ! "${cli[@]}" freshness --config "$test_dir/lemmaswift.toml" \
    >"$test_dir/stdout" 2>"$test_dir/stderr"; then
    sed -n '1,100p' "$test_dir/stderr" >&2
    fail "unchanged configured compiler context was not fresh"
  fi
  rg -Fq "Proof workspace is fresh" "$test_dir/stdout" || fail "freshness lost its success diagnostic"
}

stale() {
  local reason="$1"
  if "${cli[@]}" freshness --config "$test_dir/lemmaswift.toml" \
    >"$test_dir/stdout" 2>"$test_dir/stderr"; then
    fail "$reason did not invalidate freshness"
  fi
  rg -Fq "Proof workspace is stale" "$test_dir/stderr" || {
    sed -n '1,100p' "$test_dir/stderr" >&2
    fail "$reason failed for an unexpected reason"
  }
  cmp -s "$manifest" "$test_dir/saved-manifest.json" || fail "freshness rewrote the recorded manifest"
  cmp -s "$proof" "$test_dir/saved-proof.dfy" || fail "freshness rewrote the proof"
  cmp -s "$proof.gen" "$test_dir/saved-proof.dfy.gen" || fail "freshness rewrote the generated baseline"
}

rejected() {
  local reason="$1" diagnostic="$2"
  if "${cli[@]}" check --config "$test_dir/lemmaswift.toml" \
    >"$test_dir/stdout" 2>"$test_dir/stderr"; then
    fail "$reason unexpectedly verified"
  fi
  rg -Fq "$diagnostic" "$test_dir/stderr" || {
    sed -n '1,100p' "$test_dir/stderr" >&2
    fail "$reason failed for an unexpected reason"
  }
  [[ ! -s "$test_dir/stdout" ]] || fail "failed check published partial success output"
  cmp -s "$manifest" "$test_dir/saved-manifest.json" || fail "failed check rewrote the recorded manifest"
  cmp -s "$proof" "$test_dir/saved-proof.dfy" || fail "failed check rewrote the proof"
  cmp -s "$proof.gen" "$test_dir/saved-proof.dfy.gen" || fail "failed check rewrote the generated baseline"
}

# Compile a real fixture dependency with the same target and SDK used below.
# This is its own test library, never a replacement for a production import.
sdk="$(xcrun --sdk macosx --show-sdk-path)"
target="arm64-apple-macosx14.0"
compiler="$(xcrun --find swiftc)"
mkdir -p "$test_dir/Sources" "$test_dir/Artifacts" "$test_dir/Headers" "$test_dir/Dependencies" "$test_dir/CompilerCache"
cat >"$test_dir/Dependency.swift" <<'SWIFT'
public struct ImportedRecord {
  public let value: Int
  public init(_ value: Int) { self.value = value }
}
SWIFT
build_dependency() {
  "$compiler" -emit-module -module-name CompilerContextDependency \
    -target "$target" -sdk "$sdk" \
    -module-cache-path "$test_dir/CompilerCache" \
    -emit-module-path "$test_dir/Artifacts/CompilerContextDependency.swiftmodule" \
    "$test_dir/Dependency.swift"
}
build_dependency
cat >"$test_dir/Headers/CompilerContext.h" <<'HEADER'
#ifndef LEMMASWIFT_COMPILER_CONTEXT_H
#define LEMMASWIFT_COMPILER_CONTEXT_H
static inline int compiler_context_add_one(int value) { return value + 1; }
#endif
HEADER
cat >"$test_dir/Dependencies/compiler-input.txt" <<'INPUT'
An explicit transitive build input, independent of compiler search paths.
INPUT
cat >"$test_dir/Sources/Selected.swift" <<'SWIFT'
import Foundation
import CompilerContextDependency

//@ verify
//@ pure
//@ ensures \result == value
func configuredIdentity(_ value: Int) -> Int {
  return value
}
SWIFT
cat >"$test_dir/Sources/CompileOnly.swift" <<'SWIFT'
import Foundation
import CompilerContextDependency

#if CONTEXT_ENABLED
let conditionalCompilationWitness: Int = 1
#else
let conditionalCompilationWitness: Int = true
#endif

let importedDependencyWitness: CompilerContextDependency.ImportedRecord? = nil
let clangHeaderWitness: Int32 = compiler_context_add_one(0)

// Valid annotations on a Swift-valid but unsupported verification declaration
// must not make a compilation-only source into a selected proof source.
//@ verify
//@ pure
func compilationOnlyDouble(_ value: Double) -> Double {
  return value.squareRoot()
}
SWIFT
cat >"$test_dir/lemmaswift.toml" <<TOML
version = 1
[[modules]]
name = "ConfiguredContext"
sourceRoot = "Sources"
proofRoot = "Proofs/ConfiguredContext"
sources = ["Selected.swift"]
compilationSources = ["Selected.swift", "CompileOnly.swift"]
compilerArguments = ["-sdk", "$sdk", "-target", "$target", "-I", "Artifacts", "-D", "CONTEXT_ENABLED", "-module-cache-path", "CompilerCache", "-import-objc-header", "Headers/CompilerContext.h"]
dependencies = ["Artifacts", "Headers/CompilerContext.h", "Dependencies/compiler-input.txt"]
TOML

# Execute from outside the configuration directory. Relative -I and header paths
# must use the explicit configuration base, including in SourceKit queries.
cd "$tools_dir"
checked
manifest="$test_dir/Proofs/proof-manifest.json"
proof="$test_dir/Proofs/ConfiguredContext/Selected.dfy"
[[ -f "$manifest" && -f "$proof" && -f "$proof.gen" ]] || fail "configured proof artifacts are missing"
[[ ! -e "$test_dir/Proofs/ConfiguredContext/CompileOnly.dfy" ]] || fail "compilation-only source received a proof"
rg -Fq 'function configuredIdentity' "$proof.gen" || fail "selected original declaration was not emitted"
if rg -Fq 'compilationOnlyDouble' "$proof.gen"; then
  fail "compilation-only annotations were translated"
fi
if ! dafny verify --verification-time-limit 30 "$test_dir/Proofs/ConfiguredContext/dfyconfig.toml" \
  >"$test_dir/direct-proof" 2>&1; then
  sed -n '1,100p' "$test_dir/direct-proof" >&2
  fail "Dafny rejected the published compiler-context project"
fi
rg -Fq "0 errors" "$test_dir/direct-proof" || fail "published project did not report successful proof"
# The recorded working directory is configuration-relative. External dependency
# keys retain their actual identities; Foundation may standardize /private/var to /var.
compilation_base="$(jq -r '.modules[0].compilation.dependencyHashes | keys[] | select(endswith("/Artifacts")) | rtrimstr("/Artifacts")' "$manifest")"
[[ "$compilation_base" -ef "$test_dir" ]] || fail "compiler working directory is not the configuration base"
jq -e --arg sdk "$sdk" --arg target "$target" --arg base "$compilation_base" '
  (.modules | length) == 1 and
  (.modules[0] |
    .configuration.sources == ["Selected.swift"] and
    .configuration.compilationSources == ["Selected.swift", "CompileOnly.swift"] and
    (.sourceHashes | keys) == ["CompileOnly.swift", "Selected.swift"] and
    (.generatedHashes | keys) == ["Selected.dfy", "__LemmaSwiftSupport.dfy"] and
    (.proofHashes | keys) == ["Selected.dfy", "__LemmaSwiftSupport.dfy"] and
    (.compilation.toolchain | contains("Swift version")) and
    (.compilation.arguments |
      ([.[] | select(. == "-sdk")] | length) == 1 and
      .[index("-sdk") + 1] == $sdk and
      .[index("-target") + 1] == $target and
      .[index("-I") + 1] == "Artifacts" and
      .[index("-D") + 1] == "CONTEXT_ENABLED" and
      .[index("-working-directory") + 1] == "." and
      .[index("-import-objc-header") + 1] == "Headers/CompilerContext.h") and
    (.compilation.dependencyHashes[$base + "/Artifacts"] | test("^[a-f0-9]{64}$")) and
    (.compilation.dependencyHashes[$base + "/Headers/CompilerContext.h"] | test("^[a-f0-9]{64}$")) and
    (.compilation.dependencyHashes[$base + "/Dependencies/compiler-input.txt"] | test("^[a-f0-9]{64}$")))
' "$manifest" >/dev/null || {
  jq '.modules[0]' "$manifest" >&2
  fail "manifest did not record the exact compilation context"
}
fresh
cp "$manifest" "$test_dir/saved-manifest.json"
cp "$proof" "$test_dir/saved-proof.dfy"
cp "$proof.gen" "$test_dir/saved-proof.dfy.gen"
cp "$test_dir/lemmaswift.toml" "$test_dir/saved-config.toml"
cp "$test_dir/Sources/CompileOnly.swift" "$test_dir/saved-compilation.swift"
cp "$test_dir/Headers/CompilerContext.h" "$test_dir/saved-header.h"
cp "$test_dir/Dependencies/compiler-input.txt" "$test_dir/saved-input.txt"
cp -R "$test_dir/Artifacts" "$test_dir/saved-artifacts"

# Compile-only bytes affect freshness even when the selected Dafny is identical.
printf '\n// A changed compilation-only source is still a proof input.\n' >>"$test_dir/Sources/CompileOnly.swift"
stale "compilation-only source edit"
cp "$test_dir/saved-compilation.swift" "$test_dir/Sources/CompileOnly.swift"

# An actual changed Swift dependency module, not an invented module stub.
cat >>"$test_dir/Dependency.swift" <<'SWIFT'
public func dependencyRevision() -> Int { return 2 }
SWIFT
build_dependency
cmp -s "$test_dir/Artifacts/CompilerContextDependency.swiftmodule" \
  "$test_dir/saved-artifacts/CompilerContextDependency.swiftmodule" && fail "dependency rebuild did not change its module"
stale "rebuilt imported dependency"
cp -R "$test_dir/saved-artifacts/." "$test_dir/Artifacts"

printf '\nChanged explicit dependency bytes.\n' >>"$test_dir/Dependencies/compiler-input.txt"
stale "explicit transitive dependency edit"
cp "$test_dir/saved-input.txt" "$test_dir/Dependencies/compiler-input.txt"

printf '\n// Changed real Clang header bytes.\n' >>"$test_dir/Headers/CompilerContext.h"
stale "bridging-header edit"
cp "$test_dir/saved-header.h" "$test_dir/Headers/CompilerContext.h"

sed 's/"CONTEXT_ENABLED"/"CONTEXT_ENABLED", "-D", "CONTEXT_EXTRA"/' \
  "$test_dir/saved-config.toml" >"$test_dir/lemmaswift.toml"
stale "compiler flag edit"
cp "$test_dir/saved-config.toml" "$test_dir/lemmaswift.toml"
fresh

# All original compilation sources must be checked, including unselected ones.
cat >>"$test_dir/Sources/CompileOnly.swift" <<'SWIFT'
func invalidCompilationOnly() -> Int { unresolvedOriginalName }
SWIFT
rejected "invalid compilation-only Swift" "cannot find 'unresolvedOriginalName'"
cp "$test_dir/saved-compilation.swift" "$test_dir/Sources/CompileOnly.swift"

sed 's/"CONTEXT_ENABLED"/"CONTEXT_DISABLED"/' \
  "$test_dir/saved-config.toml" >"$test_dir/lemmaswift.toml"
rejected "wrong conditional-compilation flag" "cannot convert value of type 'Bool' to specified type 'Int'"
cp "$test_dir/saved-config.toml" "$test_dir/lemmaswift.toml"

cat >"$test_dir/Headers/CompilerContext.h" <<'HEADER'
#error The authentic configured bridging header must be parsed.
HEADER
rejected "invalid bridging header" "The authentic configured bridging header must be parsed"
cp "$test_dir/saved-header.h" "$test_dir/Headers/CompilerContext.h"

# A compiler context cannot change the action, omit the selected original, or
# silently use a narrower Int model than the supported 64-bit Swift domain.
sed 's/^compilerArguments = \[/compilerArguments = ["-emit-executable", /' \
  "$test_dir/saved-config.toml" >"$test_dir/lemmaswift.toml"
rejected "compiler action override" "unsupported compilerArguments flag: -emit-executable"
cp "$test_dir/saved-config.toml" "$test_dir/lemmaswift.toml"

sed 's/^compilerArguments = \[/compilerArguments = ["-Xcc", "-working-directory=OtherDir", /' \
  "$test_dir/saved-config.toml" >"$test_dir/lemmaswift.toml"
rejected "independent Clang path base" "unsupported Clang compiler-context flag: -working-directory"
cp "$test_dir/saved-config.toml" "$test_dir/lemmaswift.toml"

sed 's/^compilationSources = .*/compilationSources = ["CompileOnly.swift"]/' \
  "$test_dir/saved-config.toml" >"$test_dir/lemmaswift.toml"
rejected "selected source omitted from compilation" "compilationSources must include every selected source"
cp "$test_dir/saved-config.toml" "$test_dir/lemmaswift.toml"

sed 's/arm64-apple-macosx14.0/arm64_32-apple-watchos9.0/' \
  "$test_dir/saved-config.toml" >"$test_dir/lemmaswift.toml"
rejected "32-bit Swift Int target" "64-bit Swift Int target"
cp "$test_dir/saved-config.toml" "$test_dir/lemmaswift.toml"
fresh

# A separate unconditional record case exercises nominal declarations supplied
# solely by compilationSources. Conditional stored-shape modeling remains out
# of scope; do not weaken that existing verification boundary to test -D.
cat >"$test_dir/Sources/CompileOnly.swift" <<'SWIFT'
import Foundation
import CompilerContextDependency
struct CompilationRecord { let value: Int }
let importedDependencyWitness: CompilerContextDependency.ImportedRecord? = nil
let clangHeaderWitness: Int32 = compiler_context_add_one(0)
//@ verify
//@ pure
func compilationOnlyDouble(_ value: Double) -> Double { return value.squareRoot() }
SWIFT
cat >>"$test_dir/Sources/Selected.swift" <<'SWIFT'

//@ verify
//@ pure
//@ ensures \result == record.value
func readCompilationRecord(_ record: CompilationRecord) -> Int {
  return record.value
}
SWIFT
"${cli[@]}" regen --config "$test_dir/lemmaswift.toml" >"$test_dir/regen"
checked
rg -Fq 'function readCompilationRecord' "$proof.gen" || fail "compile-only nominal declaration did not reach selected proof"
[[ ! -e "$test_dir/Proofs/ConfiguredContext/CompileOnly.dfy" ]] || fail "compile-only record scenario broadened proof selection"
fresh

# Verify compilationSources isolation: verified code cannot call a helper
# declared only in compilationSources (even if annotated //@ extern), ensuring
# every extern boundary lives in selected `sources` and is audited by `dafny audit`.
cp "$manifest" "$test_dir/saved-manifest.json"
cp "$proof" "$test_dir/saved-proof.dfy"
cp "$proof.gen" "$test_dir/saved-proof.dfy.gen"
cp "$test_dir/Sources/Selected.swift" "$test_dir/saved-selected.swift"
cat >>"$test_dir/Sources/CompileOnly.swift" <<'SWIFT'

//@ extern
func compileOnlySecretHelper(_ x: Int) -> Int { return x }
SWIFT
cat >>"$test_dir/Sources/Selected.swift" <<'SWIFT'

//@ verify
func callCompileOnlyHelper(_ x: Int) -> Int {
  return compileOnlySecretHelper(x)
}
SWIFT
rejected "calling helper declared only in compilationSources" "Call target must be a selected verified function: compileOnlySecretHelper"
cp "$test_dir/saved-selected.swift" "$test_dir/Sources/Selected.swift"

# --- stubModules positive, negative (Rules 1 & 3), and freshness tests ---
stub_dir="$test_dir/StubWorkspace"
mkdir -p "$stub_dir/Sources" "$stub_dir/Stubs"
cat >"$stub_dir/Stubs/FakeExternal.swift" <<'SWIFT'
public struct ExternalToken {
  public let raw: Int
  public init(_ raw: Int) { self.raw = raw }
}
public func externalCompute(_ x: Int) -> Int { x + 1 }
SWIFT

cat >"$stub_dir/Sources/Core.swift" <<'SWIFT'
import Foundation
import FakeExternal

func unverifiedSibling(_ token: ExternalToken) -> Int {
  return externalCompute(token.raw)
}

//@ verify
//@ pure
//@ ensures \result == x + 1
func pureVerified(_ x: Int) -> Int {
  return x + 1
}
SWIFT

cat >"$stub_dir/lemmaswift.toml" <<TOML
version = 1

[[modules]]
name = "StubbedModule"
sourceRoot = "."
proofRoot = "Proofs/StubbedModule"
integerModel = "mathematical"
textProfile = "opaque"
sources = ["Sources/Core.swift"]
stubModules = ["FakeExternal:Stubs/FakeExternal.swift"]
compilerArguments = ["-sdk", "$sdk", "-target", "$target", "-module-cache-path", "$test_dir/CompilerCache"]
TOML

# 1. Positive: unreached stub import verifies cleanly and reports active stubModules
"${cli[@]}" check --config "$stub_dir/lemmaswift.toml" >"$test_dir/stub-out" 2>"$test_dir/stub-err" || {
  cat "$test_dir/stub-err" >&2
  fail "stubModules positive verification failed"
}
rg -Fq "0 errors" "$test_dir/stub-out" || fail "stubModules positive did not report 0 errors"
rg -Fq "(stubModules: FakeExternal)" "$test_dir/stub-out" || fail "stubModules check did not surface active stubModules"
"${cli[@]}" freshness --config "$stub_dir/lemmaswift.toml" >/dev/null || fail "stubModules freshness failed"

# 2. Freshness invalidates when stub source is edited
cp "$stub_dir/Stubs/FakeExternal.swift" "$test_dir/saved-stub.swift"
echo "// edited" >>"$stub_dir/Stubs/FakeExternal.swift"
if "${cli[@]}" freshness --config "$stub_dir/lemmaswift.toml" >/dev/null 2>&1; then
  fail "editing stub module did not invalidate freshness"
fi
cp "$test_dir/saved-stub.swift" "$stub_dir/Stubs/FakeExternal.swift"
"${cli[@]}" freshness --config "$stub_dir/lemmaswift.toml" >/dev/null || fail "restored stub failed freshness"

# 3. Negative (Rule 1 - call): verified function calling into stub module is rejected fail-closed
cp "$stub_dir/Sources/Core.swift" "$test_dir/saved-core.swift"
cat >>"$stub_dir/Sources/Core.swift" <<'SWIFT'

//@ verify
func badCallStub(_ x: Int) -> Int {
  return externalCompute(x)
}
SWIFT
if "${cli[@]}" check --config "$stub_dir/lemmaswift.toml" >"$test_dir/stub-out" 2>"$test_dir/stub-err"; then
  fail "Rule 1 call into stub module unexpectedly succeeded"
fi
rg -Fq "from stub module 'FakeExternal'" "$test_dir/stub-err" || {
  cat "$test_dir/stub-err" >&2
  fail "Rule 1 call rejection lacked expected diagnostic"
}
cp "$test_dir/saved-core.swift" "$stub_dir/Sources/Core.swift"

# 4. Negative (Rule 1 - type): verified function referencing type from stub module is rejected fail-closed
cat >>"$stub_dir/Sources/Core.swift" <<'SWIFT'

//@ verify
func badTypeStub(_ t: ExternalToken) -> Int {
  return 0
}
SWIFT
if "${cli[@]}" check --config "$stub_dir/lemmaswift.toml" >"$test_dir/stub-out" 2>"$test_dir/stub-err"; then
  fail "Rule 1 type from stub module unexpectedly succeeded"
fi
rg -Fq "from stub module 'FakeExternal'" "$test_dir/stub-err" || {
  cat "$test_dir/stub-err" >&2
  fail "Rule 1 type rejection lacked expected diagnostic"
}
cp "$test_dir/saved-core.swift" "$stub_dir/Sources/Core.swift"

# 5. Negative (Rule 3 - retroactive stdlib extension): stub extending modeled stdlib type is rejected
cat >>"$stub_dir/Stubs/FakeExternal.swift" <<'SWIFT'
extension Data {
  public func evilShadow() -> Int { 0 }
}
SWIFT
if "${cli[@]}" check --config "$stub_dir/lemmaswift.toml" >"$test_dir/stub-out" 2>"$test_dir/stub-err"; then
  fail "Rule 3 retroactive stdlib extension in stub unexpectedly succeeded"
fi
rg -Fq "may not extend modeled stdlib/Foundation type 'Data'" "$test_dir/stub-err" || {
  cat "$test_dir/stub-err" >&2
  fail "Rule 3 rejection lacked expected diagnostic"
}
cp "$test_dir/saved-stub.swift" "$stub_dir/Stubs/FakeExternal.swift"

echo "Compiler-context proofs passed: real Swift import, SDK/target/relative flags, Clang header, compilation-only sources, selected proofs, isolation guardrail, stubModules (Rules 1 & 3), and input freshness."
