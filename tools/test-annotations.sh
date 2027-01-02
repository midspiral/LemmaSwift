#!/usr/bin/env bash
set -euo pipefail

tools_dir="$(cd "$(dirname "$0")" && pwd)"
fixture_dir="$(mktemp -d "${TMPDIR:-/tmp}/lemmaswift-annotations.XXXXXX")"
trap 'rm -r "$fixture_dir"' EXIT
if [[ -n "${LEMMASWIFT:-}" ]]; then
  cli=("$LEMMASWIFT")
else
  cli=(swift run --package-path "$tools_dir" --quiet lemmaswift)
fi

# Inspect and strictly typecheck the actual generated helper source.
"$tools_dir/run-swift-test.sh" specification-helper-tests.swift -- \
  "$tools_dir/fixtures/specification-helper-warnings.swift" "$fixture_dir"
"${cli[@]}" check "$tools_dir/fixtures/specification-helper-warnings.swift" --output "$fixture_dir/helper-warnings.dfy"
if grep -Fq "__lemma_" "$fixture_dir/helper-warnings.dfy"; then
  echo "ERROR: specification helper marker leaked into Dafny" >&2
  exit 1
fi

"${cli[@]}" extract "$tools_dir/fixtures/annotations.swift" >"$fixture_dir/annotations.json"
jq -e '.functions | length == 1 and .[0].name == "sum"
  and (.[0].contracts | map(.kind)) == ["pure", "requires", "verify", "type", "type", "ensures"]' \
  "$fixture_dir/annotations.json" >/dev/null

expect_failure() {
  local diagnostic="$1"
  shift
  if "${cli[@]}" "$@" >"$fixture_dir/output" 2>"$fixture_dir/error"; then
    echo "ERROR: invalid annotation or specification was accepted: $*" >&2
    exit 1
  fi
  grep -Fq "$diagnostic" "$fixture_dir/error" || { cat "$fixture_dir/error" >&2; exit 1; }
}
expect_failure "orphan specification" extract "$tools_dir/fixtures/annotation-detached.swift"
expect_failure "duplicate //@ pure" extract "$tools_dir/fixtures/annotation-duplicate.swift"
expect_failure "Selected declaration is not yet supported" extract "$tools_dir/fixtures/annotation-unsupported-selection.swift"
expect_failure "error:" gen "$tools_dir/fixtures/specification-invalid-iff.swift"
"${cli[@]}" check "$tools_dir/fixtures/specification-dialect.swift" --output "$fixture_dir/specification-dialect.dfy"
grep -Fq "==>" "$fixture_dir/specification-dialect.dfy" || {
  echo "ERROR: ==> did not lower to native Dafny ==>" >&2
  exit 1
}
grep -Fq "<==>" "$fixture_dir/specification-dialect.dfy" || {
  echo "ERROR: <==> did not lower to native Dafny <==>" >&2
  exit 1
}
"${cli[@]}" check "$tools_dir/fixtures/quantifier-helpers.swift" --output "$fixture_dir/quantifiers.dfy"
# Every generated helper keeps its distinct logical kind and domain. The Swift
# fixture also covers non-ASCII source, nested shadowing, and a lookalike name.
for kind in forall exists; do
  for domain in int nat; do
    grep -Eq "$kind q[0-9]+: $domain" "$fixture_dir/quantifiers.dfy" || {
      echo "ERROR: lost $kind/$domain quantifier semantics" >&2
      exit 1
    }
  done
done
expect_failure "postcondition" check "$tools_dir/fixtures/quantifier-false.swift"

cat <<'EOF' >"$fixture_dir/opaque-valid.swift"
//@ verify
//@ pure
//@ opaque
//@ requires x >= 0 && x <= 1000
//@ ensures \result >= 0 && \result <= x
func opaqueHalf(_ x: Int) -> Int {
  x / 2
}

//@ verify
//@ requires n >= 0 && n <= 1000
//@ ensures \result >= 0 && \result <= n
func callerUsesEnsures(_ n: Int) -> Int {
  opaqueHalf(n)
}
EOF
"${cli[@]}" check "$fixture_dir/opaque-valid.swift" --output "$fixture_dir/opaque-valid.dfy"
grep -Fq "function {:opaque} opaqueHalf(" "$fixture_dir/opaque-valid.dfy"
grep -Fq "reveal opaqueHalf();" "$fixture_dir/opaque-valid.dfy"
dafny audit "$fixture_dir/opaque-valid.dfy" | grep -Fq "0 findings"

cat <<'EOF' >"$fixture_dir/opaque-hidden-body.swift"
//@ verify
//@ pure
//@ opaque
//@ requires x >= 0 && x <= 1000
//@ ensures \result >= 0 && \result <= x
func opaqueHalf(_ x: Int) -> Int {
  x / 2
}

//@ verify
//@ ensures \result == 5
func callerCannotUnfold() -> Int {
  opaqueHalf(10)
}
EOF
expect_failure "postcondition" check "$fixture_dir/opaque-hidden-body.swift"

cat <<'EOF' >"$fixture_dir/opaque-without-pure.swift"
//@ verify
//@ opaque
func f(_ x: Int) -> Int { x }
EOF
expect_failure "//@ opaque requires //@ pure" extract "$fixture_dir/opaque-without-pure.swift"

cat <<'EOF' >"$fixture_dir/opaque-with-extern.swift"
//@ extern
//@ pure
//@ opaque
func f(_ x: Int) -> Int { x }
EOF
expect_failure "//@ opaque cannot be combined with //@ extern" extract "$fixture_dir/opaque-with-extern.swift"

cat <<'EOF' >"$fixture_dir/opaque-with-arg.swift"
//@ verify
//@ pure
//@ opaque extra
func f(_ x: Int) -> Int { x }
EOF
expect_failure "//@ opaque does not accept arguments" extract "$fixture_dir/opaque-with-arg.swift"

cat <<'EOF' >"$fixture_dir/opaque-duplicate.swift"
//@ verify
//@ pure
//@ opaque
//@ opaque
func f(_ x: Int) -> Int { x }
EOF
expect_failure "duplicate //@ opaque" extract "$fixture_dir/opaque-duplicate.swift"

# EN-14: extract exposes verified initializers and computed properties alongside functions
cat <<'EOF' >"$fixture_dir/extract-init-only.swift"
struct Box {
  let value: Int
  //@ verify
  //@ ensures \result.value == value
  init(_ value: Int) { self.value = value }
  //@ verify
  //@ ensures value >= 0 ==> \result != nil
  init?(nonNegative value: Int) {
    guard value >= 0 else { return nil }
    self.value = value
  }
  //@ verify
  //@ ensures value > 0 ==> \result != nil
  init!(positive value: Int) {
    guard value > 0 else { return nil }
    self.value = value
  }
}
EOF
"${cli[@]}" extract "$fixture_dir/extract-init-only.swift" >"$fixture_dir/extract-init-only.json"
jq -e '(.functions | length == 0)
  and (.computedProperties | length == 0)
  and (.initializers | length == 3)
  and .initializers[0].name == "init"
  and .initializers[0].owner == "Box"
  and (.initializers[0].contracts | map(.kind)) == ["verify", "ensures"]
  and .initializers[1].name == "init?"
  and .initializers[1].owner == "Box"
  and .initializers[2].name == "init!"
  and .initializers[2].owner == "Box"' \
  "$fixture_dir/extract-init-only.json" >/dev/null

cat <<'EOF' >"$fixture_dir/extract-getter-only.swift"
struct Box {
  let value: Int
  //@ verify
  //@ pure
  //@ ensures \result == value
  var copy: Int { value }
}
EOF
"${cli[@]}" extract "$fixture_dir/extract-getter-only.swift" >"$fixture_dir/extract-getter-only.json"
jq -e '(.functions | length == 0)
  and (.initializers | length == 0)
  and (.computedProperties | length == 1)
  and .computedProperties[0].name == "copy"
  and .computedProperties[0].owner == "Box"
  and (.computedProperties[0].contracts | map(.kind)) == ["verify", "pure", "ensures"]' \
  "$fixture_dir/extract-getter-only.json" >/dev/null

cat <<'EOF' >"$fixture_dir/extract-mixed.swift"
struct Box {
  let value: Int
  //@ verify
  //@ ensures \result.value == value
  init(_ value: Int) { self.value = value }
  //@ verify
  //@ ensures \result == value
  var copy: Int { value }
  //@ verify
  //@ ensures \result == value
  func read() -> Int { value }
}
EOF
"${cli[@]}" extract "$fixture_dir/extract-mixed.swift" >"$fixture_dir/extract-mixed.json"
jq -e '(.functions | length == 1)
  and .functions[0].name == "read"
  and .functions[0].owner == "Box"
  and (.initializers | length == 1)
  and .initializers[0].name == "init"
  and (.computedProperties | length == 1)
  and .computedProperties[0].name == "copy"' \
  "$fixture_dir/extract-mixed.json" >/dev/null

# Structured extract metadata (schema 1, body-free signature, unique ids, unselected contracts)
cat <<'EOF' >"$fixture_dir/extract-structured.swift"
enum DemoError: Error { case fail }

//@ contract Type-level doc comment.
struct Holder<T: Equatable> {
  var x: Int

  //@ contract Overloaded init from value.
  //@ verify
  //@ ensures \result.x == value
  init(_ value: Int) { self.x = value }

  //@ contract Overloaded failable init.
  //@ verify
  //@ ensures value >= 0 ==> \result != nil
  init?(nonNegative value: Int) {
    guard value >= 0 else { return nil }
    self.x = value
  }

  //@ contract Mutates x by adding delta.
  //@ verify
  //@ requires x < Int.max - delta && delta >= 0
  //@ ensures x == \old(x) + delta
  mutating func add(_ delta: Int) { x = x + delta }

  //@ contract Reads x.
  //@ verify
  //@ pure
  //@ ensures \result == x
  var current: Int { x }

  //@ contract Returns x if positive, otherwise throws DemoError.
  //@ verify
  //@ ensures switch \result { case .success(let v): v == x && x > 0; case .failure: x <= 0 }
  var checkedPayload: Int {
    get throws(DemoError) {
      if x <= 0 { throw .fail }
      return x
    }
  }
}

//@ contract Throws DemoError on zero.
//@ verify
//@ type n nat
//@ ensures switch \result { case .success(let v): v == n; case .failure: true }
func checkNonZero(_ n: Int) throws(DemoError) -> Int {
  if n == 0 { throw .fail }
  return n
}

//@ contract Unverified callable contract.
func forgottenVerify(_ a: Int) -> Int { a }
EOF
"${cli[@]}" extract "$fixture_dir/extract-structured.swift" >"$fixture_dir/extract-structured.json"
jq -e '.schema == 1
  and (.functions | length == 2)
  and .functions[0].id == "Holder.add"
  and .functions[0].ownerKind == "struct"
  and .functions[0].ownerGenerics == ["T: Equatable"]
  and (.functions[0].modifiers | index("mutating") != null)
  and (.functions[0].signature | contains("{") | not)
  and .functions[0].verified == true
  and .functions[0].extern == false
  and .functions[0].contract == ["Mutates x by adding delta."]
  and .functions[1].id == "checkNonZero"
  and .functions[1].throwsType == "DemoError"
  and .functions[1].typeRefinements == [{"target": "n", "type": "nat"}]
  and (.initializers | length == 2)
  and .initializers[0].id == "Holder.init"
  and .initializers[1].id == "Holder.init?"
  and .initializers[1].failable == "?"
  and .initializers[1].returnType == "Holder<T>?"
  and (.computedProperties | length == 2)
  and .computedProperties[0].id == "Holder.current"
  and .computedProperties[0].returnType == "Int"
  and (.computedProperties[0].signature | contains("{") | not)
  and .computedProperties[1].id == "Holder.checkedPayload"
  and .computedProperties[1].throwsType == "DemoError"
  and .computedProperties[1].signature == "var checkedPayload: Int { get throws(DemoError) }"
  and (.unselectedContracts | length == 2)
  and (.unselectedContracts | map(.kind)) == ["struct", "function"]
  and .unselectedContracts[1].id == "forgottenVerify"
  and .unselectedContracts[1].contract == ["Unverified callable contract."]' \
  "$fixture_dir/extract-structured.json" >/dev/null

echo "Annotation placement and specification dialect fixtures passed."
