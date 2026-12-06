#!/usr/bin/env bash
set -euo pipefail

tools_dir="$(cd "$(dirname "$0")" && pwd)"
command -v dafny >/dev/null || { echo "ERROR: opaque-type tests require Dafny" >&2; exit 1; }
export LEMMASWIFT_DAFNY="$(command -v dafny)"
if [[ -n "${LEMMASWIFT:-}" ]]; then
  cli=("$LEMMASWIFT")
else
  cli=(swift run --package-path "$tools_dir" --quiet lemmaswift)
fi
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/lemmaswift-opaque-types.XXXXXX")"
test_dir="$(cd "$test_dir" && pwd)"
trap 'rm -rf "$test_dir"' EXIT

fail() {
  echo "ERROR: $1" >&2
  exit 1
}

audit_findings() {
  local out
  out="$("$LEMMASWIFT_DAFNY" audit "$@" 2>&1 || true)"
  echo "$out" | awk '/Warning:/ { c++ } END { print c + 0 }'
}

# ---------------------------------------------------------------------------
# 1. Positive (Tier A): Built-in Foundation.UUID — 0 dafny audit findings
# ---------------------------------------------------------------------------
cat >"$test_dir/uuid.swift" <<'SWIFT'
import Foundation

struct Record: Equatable, Hashable {
  let id: UUID
  let version: Int
}

//@ verify
//@ pure
//@ ensures \result == (a == b)
func uuidSame(_ a: UUID, _ b: UUID) -> Bool {
  return a == b
}

//@ verify
//@ pure
//@ ensures \result == (a != b)
func uuidDifferent(_ a: UUID, _ b: UUID) -> Bool {
  return a != b
}

//@ verify
//@ ensures \result == (ids.contains(target) && scores[target] != nil)
func hasScoredRecord(_ target: UUID, _ ids: Set<UUID>, _ scores: [UUID: Int]) -> Bool {
  return ids.contains(target) && scores[target] != nil
}

//@ verify
//@ pure
//@ ensures \result == (r1.id == r2.id && r1.version == r2.version)
func recordsEqual(_ r1: Record, _ r2: Record) -> Bool {
  return r1 == r2
}

//@ verify
//@ ensures \result == (forall(i: int, 0 <= i && i < items.count ==> items[i] != forbidden))
func noneForbidden(_ items: [UUID], _ forbidden: UUID) -> Bool {
  var idx = 0
  //@ invariant 0 <= idx && idx <= items.count
  //@ invariant forall(j: int, 0 <= j && j < idx ==> items[j] != forbidden)
  //@ decreases items.count - idx
  while idx < items.count {
    if items[idx] == forbidden { return false }
    idx += 1
  }
  return true
}
SWIFT

"${cli[@]}" check "$test_dir/uuid.swift" --output "$test_dir/uuid.dfy" \
  >"$test_dir/stdout" 2>"$test_dir/stderr" || {
  cat "$test_dir/stderr" >&2
  fail "Foundation.UUID verification failed"
}
rg -Fq "0 errors" "$test_dir/stdout" || fail "Foundation.UUID did not report 0 errors"
rg -Fq "type SwiftUUID(==, !new)" "$test_dir/uuid.dfy" || fail "Foundation.UUID did not emit SwiftUUID"
uuid_audit="$(audit_findings "$test_dir/uuid.dfy")"
[[ "$uuid_audit" == "0" ]] || fail "Foundation.UUID expected 0 dafny audit findings, got $uuid_audit"

# ---------------------------------------------------------------------------
# 2. Positive (Tier B): Bare //@ extern opaque — exact 1 dafny audit finding
# ---------------------------------------------------------------------------
cat >"$test_dir/opaque_raw.swift" <<'SWIFT'
//@ extern opaque
struct RawHandle {
  let fd: Int
}

struct Envelope {
  let handle: RawHandle
  let count: Int
}

//@ verify
//@ pure
//@ ensures \result.count == n
func wrapHandle(_ h: RawHandle, _ n: Int) -> Envelope {
  return Envelope(handle: h, count: n)
}

//@ verify
//@ ensures \result == e.count
func readCount(_ e: Envelope) -> Int {
  return e.count
}
SWIFT

"${cli[@]}" check "$test_dir/opaque_raw.swift" --output "$test_dir/opaque_raw.dfy" \
  >"$test_dir/stdout" 2>"$test_dir/stderr" || {
  cat "$test_dir/stderr" >&2
  fail "Bare opaque verification failed"
}
rg -Fq "0 errors" "$test_dir/stdout" || fail "Bare opaque did not report 0 errors"
rg -Fq "type {:axiom} RawHandle(!new)" "$test_dir/opaque_raw.dfy" || fail "Bare opaque did not emit {:axiom} type"
raw_audit="$(audit_findings "$test_dir/opaque_raw.dfy")"
[[ "$raw_audit" == "1" ]] || fail "Bare opaque expected 1 dafny audit finding, got $raw_audit"

# ---------------------------------------------------------------------------
# 3. Positive (Tier B + stubModules): equatable, hashable, class, extern method
# ---------------------------------------------------------------------------
sdk="$(xcrun --sdk macosx --show-sdk-path)"
target="arm64-apple-macosx14.0"
ws="$test_dir/ws"
mkdir -p "$ws/Sources" "$ws/Stubs" "$ws/Proofs" "$test_dir/CompilerCache"
cat >"$ws/Stubs/StubLib.swift" <<'SWIFT'
public struct Aci: Hashable {
  public let raw: Int
  public init(raw: Int) { self.raw = raw }
  public func rawMethod() -> Int { raw }
}

public struct EqToken: Equatable {
  public let id: Int
  public init(id: Int) { self.id = id }
}

public final class ServiceAddress: Hashable {
  public let tag: Int
  public init(tag: Int) { self.tag = tag }
  public static func == (lhs: ServiceAddress, rhs: ServiceAddress) -> Bool { lhs.tag == rhs.tag }
  public func hash(into hasher: inout Hasher) { hasher.combine(tag) }
}

public struct UndeclaredSecret: Hashable {
  public let s: Int
  public init(s: Int) { self.s = s }
}
SWIFT

cat >"$ws/Sources/Externs.swift" <<'SWIFT'
import StubLib

//@ extern opaque(hashable)
extension StubLib.Aci {}

//@ extern opaque(equatable)
extension StubLib.EqToken {}

//@ extern opaque(hashable)
extension StubLib.ServiceAddress {}

extension StubLib.Aci {
  //@ extern
  //@ pure
  func isCanonical() -> Bool { true }
}
SWIFT

cat >"$ws/Sources/Verified.swift" <<'SWIFT'
import StubLib

struct Member: Equatable, Hashable {
  let aci: Aci
  let isAdmin: Bool
}

enum MembershipEvent: Equatable {
  case joined(Aci)
  case left(Aci)
}

//@ verify
//@ requires members.contains(localAci)
//@ requires admins.isSubset(of: members)
//@ requires !admins.isEmpty
//@ ensures \result ==> (admins.subtracting(Set([localAci])).count > 0 || members.subtracting(Set([localAci])).isEmpty)
func canLeaveWithoutNewAdmin(
  localAci: Aci,
  members: Set<Aci>,
  admins: Set<Aci>
) -> Bool {
  guard admins.contains(localAci) else {
    return true
  }
  let isSoleAdmin = Set([localAci]) == admins
  if !isSoleAdmin {
    return true
  }
  return members.count == 1
}

//@ verify
//@ ensures \result == (roles[target] != nil && target.isCanonical())
func hasCanonicalRole(_ target: Aci, _ roles: [Aci: Int]) -> Bool {
  return roles[target] != nil && target.isCanonical()
}

//@ verify
//@ pure
//@ ensures \result == (a == b)
func eqTokensMatch(_ a: EqToken, _ b: EqToken) -> Bool {
  return a == b
}

//@ verify
//@ ensures \result == (addresses.contains(addr))
func hasAddress(_ addr: ServiceAddress, _ addresses: Set<ServiceAddress>) -> Bool {
  return addresses.contains(addr)
}

//@ verify
//@ pure
//@ ensures \result == (m1.aci == m2.aci && m1.isAdmin == m2.isAdmin)
func sameMember(_ m1: Member, _ m2: Member) -> Bool {
  return m1 == m2
}

//@ verify
//@ pure
//@ ensures \result == (e1 == e2)
func sameEvent(_ e1: MembershipEvent, _ e2: MembershipEvent) -> Bool {
  return e1 == e2
}
SWIFT

cat >"$ws/lemmaswift.toml" <<TOML
version = 1

[[modules]]
name = "OpaqueStubDemo"
sourceRoot = "."
proofRoot = "Proofs"
integerModel = "swiftChecked"
textProfile = "asciiNoCR"
sources = ["Sources/Externs.swift", "Sources/Verified.swift"]
stubModules = ["StubLib:Stubs/StubLib.swift"]
compilerArguments = ["-sdk", "$sdk", "-target", "$target", "-module-cache-path", "$test_dir/CompilerCache"]
TOML

"${cli[@]}" check --config "$ws/lemmaswift.toml" \
  >"$test_dir/stdout" 2>"$test_dir/stderr" || {
  cat "$test_dir/stderr" >&2
  fail "stubModules + opaque types workspace verification failed"
}
rg -Fq "0 errors" "$test_dir/stdout" || fail "workspace check did not report 0 errors"
rg -Fq "type {:axiom} Aci(==, !new)" "$ws/Proofs/__LemmaSwiftSupport.dfy" || fail "missing {:axiom} Aci"
rg -Fq "type {:axiom} EqToken(==, !new)" "$ws/Proofs/__LemmaSwiftSupport.dfy" || fail "missing {:axiom} EqToken"
rg -Fq "type {:axiom} ServiceAddress(==, !new)" "$ws/Proofs/__LemmaSwiftSupport.dfy" || fail "missing {:axiom} ServiceAddress"

"${cli[@]}" freshness --config "$ws/lemmaswift.toml" \
  >"$test_dir/stdout" 2>"$test_dir/stderr" || {
  cat "$test_dir/stderr" >&2
  fail "workspace freshness failed"
}

ws_audit="$(audit_findings "$ws/Proofs/__LemmaSwiftSupport.dfy" "$ws/Proofs/Sources/Externs.dfy" "$ws/Proofs/Sources/Verified.dfy")"
[[ "$ws_audit" == "4" ]] || fail "workspace expected 4 dafny audit findings (3 opaque types + 1 extern method), got $ws_audit"

# ---------------------------------------------------------------------------
# Negative tests (fail-closed guardrails)
# ---------------------------------------------------------------------------
expect_fail_single() {
  local label="$1" expected="$2" swift_file="$3"
  if "${cli[@]}" check "$swift_file" >"$test_dir/stdout" 2>"$test_dir/stderr"; then
    fail "negative test '$label' unexpectedly succeeded"
  fi
  if ! rg -Fq "$expected" "$test_dir/stderr"; then
    cat "$test_dir/stderr" >&2
    fail "negative test '$label' failed with unexpected error (expected '$expected')"
  fi
}

# Neg 1: == on bare //@ extern opaque (non-equatable)
cat >"$test_dir/neg_eq_on_opaque.swift" <<'SWIFT'
//@ extern opaque
struct BareEq: Equatable { let x: Int }

//@ verify
func cmp(_ a: BareEq, _ b: BareEq) -> Bool {
  return a == b
}
SWIFT
expect_fail_single "equality on bare opaque" "No verification model for operator '=='" "$test_dir/neg_eq_on_opaque.swift"

# Neg 2: Set<T> and Dictionary<T, Int> on //@ extern opaque(equatable) (non-hashable)
cat >"$test_dir/neg_set_on_eq.swift" <<'SWIFT'
//@ extern opaque(equatable)
struct EqOnly: Hashable { let x: Int }

//@ verify
func countSet(_ s: Set<EqOnly>) -> Int {
  return s.count
}
SWIFT
expect_fail_single "Set on equatable-only opaque" "must be declared //@ extern opaque(hashable)" "$test_dir/neg_set_on_eq.swift"

cat >"$test_dir/neg_dict_on_eq.swift" <<'SWIFT'
//@ extern opaque(equatable)
struct EqOnly: Hashable { let x: Int }

//@ verify
func countDict(_ d: [EqOnly: Int]) -> Int {
  return d.count
}
SWIFT
expect_fail_single "Dictionary key on equatable-only opaque" "must be declared //@ extern opaque(hashable)" "$test_dir/neg_dict_on_eq.swift"

# Neg 3: Compiler conformance probe rejects non-Hashable / non-Equatable
cat >"$test_dir/neg_not_hashable.swift" <<'SWIFT'
//@ extern opaque(hashable)
struct NotHashable: Equatable { let x: Int }

//@ verify
func id(_ a: NotHashable) -> NotHashable { return a }
SWIFT
expect_fail_single "non-Hashable probe" "Hashable" "$test_dir/neg_not_hashable.swift"

cat >"$test_dir/neg_not_equatable.swift" <<'SWIFT'
//@ extern opaque(equatable)
struct NotEquatable { let x: Int }

//@ verify
func id(_ a: NotEquatable) -> NotEquatable { return a }
SWIFT
expect_fail_single "non-Equatable probe" "Equatable" "$test_dir/neg_not_equatable.swift"

# Neg 4: Zero structural leakage (field read, memberwise init, un-externed method, mutating method)
cat >"$test_dir/neg_field_read.swift" <<'SWIFT'
//@ extern opaque(hashable)
struct LocalSecret: Hashable { let x: Int }

//@ verify
func leak(_ s: LocalSecret) -> Int {
  return s.x
}
SWIFT
expect_fail_single "field read on local opaque" "Unsupported expression: s.x" "$test_dir/neg_field_read.swift"

cat >"$test_dir/neg_init_call.swift" <<'SWIFT'
//@ extern opaque(hashable)
struct LocalSecret: Hashable { let x: Int }

//@ verify
func makeSecret(_ n: Int) -> LocalSecret {
  return LocalSecret(x: n)
}
SWIFT
expect_fail_single "init call on local opaque" "Call target must be a selected verified function" "$test_dir/neg_init_call.swift"

cat >"$test_dir/neg_mutating.swift" <<'SWIFT'
//@ extern opaque(hashable)
struct LocalSecret: Hashable { var x: Int }

extension LocalSecret {
  //@ verify
  mutating func touch() {}
}
SWIFT
expect_fail_single "mutating method on opaque" "mutating methods are not supported on opaque types" "$test_dir/neg_mutating.swift"

# Neg 5: Non-empty extension body with //@ extern opaque(...)
cat >"$test_dir/neg_nonempty_ext.swift" <<'SWIFT'
struct Plain: Hashable { let x: Int }

//@ extern opaque(hashable)
extension Plain {
  func helper() -> Int { 1 }
}

//@ verify
func id(_ p: Plain) -> Plain { return p }
SWIFT
expect_fail_single "non-empty opaque extension" "must have an empty body" "$test_dir/neg_nonempty_ext.swift"

# Neg 6: Generic struct with //@ extern opaque
cat >"$test_dir/neg_generic_opaque.swift" <<'SWIFT'
//@ extern opaque
struct GenBox<T> { let v: T }

//@ verify
func ok(_ x: Int) -> Int { return x }
SWIFT
expect_fail_single "generic opaque struct" "does not support generic types" "$test_dir/neg_generic_opaque.swift"

# Neg 7: stubModules Rule 1 preserved — undeclared stub type & un-externed stub method rejected
ws_neg="$test_dir/ws_neg"
mkdir -p "$ws_neg/Sources" "$ws_neg/Stubs" "$ws_neg/Proofs"
cp "$ws/Stubs/StubLib.swift" "$ws_neg/Stubs/StubLib.swift"
cp "$ws/Sources/Externs.swift" "$ws_neg/Sources/Externs.swift"
cat >"$ws_neg/lemmaswift.toml" <<TOML
version = 1

[[modules]]
name = "OpaqueStubNeg"
sourceRoot = "."
proofRoot = "Proofs"
integerModel = "swiftChecked"
textProfile = "asciiNoCR"
sources = ["Sources/Externs.swift", "Sources/Bad.swift"]
stubModules = ["StubLib:Stubs/StubLib.swift"]
compilerArguments = ["-sdk", "$sdk", "-target", "$target", "-module-cache-path", "$test_dir/CompilerCache"]
TOML

# 7a: Undeclared type from same stub module
cat >"$ws_neg/Sources/Bad.swift" <<'SWIFT'
import StubLib

//@ verify
func bad(_ u: UndeclaredSecret) -> Bool {
  return u == u
}
SWIFT
if "${cli[@]}" check --config "$ws_neg/lemmaswift.toml" >"$test_dir/stdout" 2>"$test_dir/stderr"; then
  fail "undeclared stub type unexpectedly succeeded"
fi
rg -Fq "stub module 'StubLib'" "$test_dir/stderr" || {
  cat "$test_dir/stderr" >&2
  fail "undeclared stub type failed for unexpected reason"
}

# 7b: Un-externed method on declared opaque stub type
cat >"$ws_neg/Sources/Bad.swift" <<'SWIFT'
import StubLib

//@ verify
func bad(_ a: Aci) -> Int {
  return a.rawMethod()
}
SWIFT
if "${cli[@]}" check --config "$ws_neg/lemmaswift.toml" >"$test_dir/stdout" 2>"$test_dir/stderr"; then
  fail "un-externed method on opaque stub type unexpectedly succeeded"
fi
rg -Fq "stub module 'StubLib'" "$test_dir/stderr" || {
  cat "$test_dir/stderr" >&2
  fail "un-externed stub method failed for unexpected reason"
}

# 7c: Field read on declared opaque stub type
cat >"$ws_neg/Sources/Bad.swift" <<'SWIFT'
import StubLib

//@ verify
func bad(_ a: Aci) -> Int {
  return a.raw
}
SWIFT
if "${cli[@]}" check --config "$ws_neg/lemmaswift.toml" >"$test_dir/stdout" 2>"$test_dir/stderr"; then
  fail "field read on opaque stub type unexpectedly succeeded"
fi
rg -Fq "stub module 'StubLib'" "$test_dir/stderr" || {
  cat "$test_dir/stderr" >&2
  fail "field read on opaque stub type failed for unexpected reason"
}

echo "OK: opaque-types test suite passed (all positive, audit, and fail-closed negative checks)"
