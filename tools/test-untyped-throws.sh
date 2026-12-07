#!/usr/bin/env bash
set -euo pipefail

tools_dir="$(cd "$(dirname "$0")" && pwd)"
command -v dafny >/dev/null || { echo "ERROR: untyped-throws tests require Dafny" >&2; exit 1; }
export LEMMASWIFT_DAFNY="$(command -v dafny)"
if [[ -n "${LEMMASWIFT:-}" ]]; then
  cli=("$LEMMASWIFT")
else
  cli=(swift run --package-path "$tools_dir" --quiet lemmaswift)
fi
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/lemmaswift-untyped-throws.XXXXXX")"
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

expect_rejected() {
  local name="$1"
  local file="$2"
  local pattern="$3"
  if "${cli[@]}" check "$file" --output "$test_dir/$name.dfy" \
    >"$test_dir/$name.stdout" 2>"$test_dir/$name.stderr"; then
    fail "$name unexpectedly succeeded"
  fi
  if ! rg -Fq "$pattern" "$test_dir/$name.stderr" "$test_dir/$name.stdout"; then
    echo "--- stdout ---" >&2
    cat "$test_dir/$name.stdout" >&2
    echo "--- stderr ---" >&2
    cat "$test_dir/$name.stderr" >&2
    fail "$name did not match expected diagnostic '$pattern'"
  fi
}

# ---------------------------------------------------------------------------
# 1. Positive: Basic, //@ pure, Void, mutating, typed->untyped widening,
#    try? (with flattening), and catch-all do/catch + rethrow (0 audit findings)
# ---------------------------------------------------------------------------
cat >"$test_dir/untyped_core.swift" <<'SWIFT'
enum ParseError: Error, Equatable {
  case negative
  case tooLarge
}

enum OtherError: Error, Equatable {
  case zero
}

//@ verify
//@ pure
//@ ensures switch \result { case .success(let v): 0 <= x && x <= 100 && v == x; case .failure(let e): (x < 0 && e == .negative) || (x > 100 && e == .tooLarge) }
func parseBoundedTyped(_ x: Int) throws(ParseError) -> Int {
  if x < 0 { throw ParseError.negative }
  if x > 100 { throw ParseError.tooLarge }
  return x
}

//@ verify
//@ pure
//@ requires x < 1000000
//@ ensures switch \result { case .success(let v): x >= 0 && v == x + 1; case .failure: x < 0 }
func incNonNegativePure(_ x: Int) throws -> Int {
  if x < 0 { throw ParseError.negative }
  return x + 1
}

//@ verify
//@ pure
//@ ensures switch \result { case .success(let v): 0 <= x && x <= 100 && v == x + 1; case .failure: x < 0 || x > 100 }
func pureWidensTypedAndCallsUntyped(_ x: Int) throws -> Int {
  let bounded = try parseBoundedTyped(x)
  return try incNonNegativePure(bounded)
}

//@ verify
//@ ensures switch \result { case .success: x != 0; case .failure: x == 0 }
func assertNonZero(_ x: Int) throws {
  if x == 0 { throw OtherError.zero }
}

//@ verify
//@ ensures switch \result { case .success(let v): x > 0 && x <= 100 && v == x; case .failure: true }
func widenResultGet(_ r: Result<Int, ParseError>, _ x: Int) throws -> Int {
  try assertNonZero(x)
  let bounded = try parseBoundedTyped(x)
  let _ = try r.get()
  return bounded
}

//@ verify
//@ requires x < 1000000
//@ ensures x >= 0 ==> \result == x + 1
//@ ensures x < 0 ==> \result == nil
func tryOptionalUntyped(_ x: Int) -> Int? {
  return try? incNonNegativePure(x)
}

//@ verify
//@ ensures switch \result { case .success(let v): (x == 0 && v == nil) || (x > 0 && v == x); case .failure: x < 0 }
func maybePositiveUntyped(_ x: Int) throws -> Int? {
  if x < 0 { throw ParseError.negative }
  if x == 0 { return nil }
  return x
}

//@ verify
//@ ensures x > 0 ==> \result == x
//@ ensures x <= 0 ==> \result == nil
func tryOptionalFlattensUntyped(_ x: Int) -> Int? {
  return try? maybePositiveUntyped(x)
}

//@ verify
//@ ensures (0 <= x && x <= 100) ==> \result == x + 1
//@ ensures (x < 0 || x > 100) ==> \result == -1
func doCatchMixedTypedAndUntyped(_ x: Int) -> Int {
  do {
    let a = try parseBoundedTyped(x)
    return try incNonNegativePure(a)
  } catch {
    return -1
  }
}

//@ verify
//@ requires x < 1000000
//@ ensures switch \result { case .success(let v): x >= 0 && v == x + 1; case .failure: x < 0 }
func doCatchAndRethrow(_ x: Int) throws -> Int {
  do {
    return try incNonNegativePure(x)
  } catch let e {
    throw e
  }
}

struct Counter {
  var value: Int
  var failures: Int

  //@ verify
  //@ requires -1000000 <= self.value && self.value <= 1000000
  //@ requires 0 <= self.failures && self.failures <= 1000000
  //@ requires -1000000 <= delta && delta <= 1000000
  //@ ensures switch \result { case .success(let v): delta >= 0 && self.value == \old(self.value) + delta && self.failures == \old(self.failures) && v == self.value; case .failure: delta < 0 && self.value == \old(self.value) && self.failures == \old(self.failures) + 1 }
  mutating func addNonNegative(_ delta: Int) throws -> Int {
    if delta < 0 {
      self.failures += 1
      throw ParseError.negative
    }
    self.value += delta
    return self.value
  }

  //@ verify
  //@ requires -1000000 <= self.value && self.value <= 1000000
  //@ requires 0 <= self.failures && self.failures <= 1000000
  //@ requires -1000000 <= delta && delta <= 1000000
  //@ ensures switch \result { case .success(let v): delta >= 0 && self.value == \old(self.value) + delta && self.failures == \old(self.failures) && v == self.value; case .failure: delta < 0 && self.value == \old(self.value) && self.failures == \old(self.failures) + 1 }
  mutating func forwardAdd(_ delta: Int) throws -> Int {
    return try self.addNonNegative(delta)
  }
}
SWIFT

"${cli[@]}" check "$test_dir/untyped_core.swift" --output "$test_dir/untyped_core.dfy" \
  >"$test_dir/core.stdout" 2>"$test_dir/core.stderr" || {
  cat "$test_dir/core.stderr" >&2
  fail "untyped_core verification failed"
}
rg -Fq "0 errors" "$test_dir/core.stdout" || fail "untyped_core did not report 0 errors"
rg -Fq "datatype SwiftAnyError = AnyError" "$test_dir/untyped_core.dfy" || fail "untyped_core did not emit SwiftAnyError"
core_audit="$(audit_findings "$test_dir/untyped_core.dfy")"
[[ "$core_audit" == "0" ]] || fail "untyped_core expected 0 dafny audit findings, got $core_audit"

# ---------------------------------------------------------------------------
# 2. Positive: //@ extern error initializers with interpolation & defaults
#    (exact 1 audit finding per extern error constructor)
# ---------------------------------------------------------------------------
cat >"$test_dir/untyped_extern_err.swift" <<'SWIFT'
public struct AppGenericError: Error {
  //@ extern
  public init(_ description: String) {}
}

public struct AppAssertionError: Error {
  //@ extern
  public init(
    _ description: String,
    file: String = #fileID,
    function: String = #function,
    line: Int = #line
  ) {}
}

//@ verify
func makeInvalidLengthError(_ parameter: String) -> Error {
  return AppAssertionError("\(parameter) length is invalid")
}

//@ verify
//@ ensures switch \result { case .success(let n): items.count <= 3 && n == items.count; case .failure: items.count > 3 }
func validateItems(_ items: [Int]) throws -> Int {
  let count = items.count
  if count > 3 {
    throw AppGenericError("too many items! \(count)")
  }
  return count
}

//@ verify
//@ ensures switch \result { case .success(let n): items.count == 2 && n == 2; case .failure: items.count != 2 }
func requirePair(_ items: [Int]) throws -> Int {
  guard items.count == 2 else {
    throw makeInvalidLengthError("items")
  }
  return items.count
}
SWIFT

"${cli[@]}" check "$test_dir/untyped_extern_err.swift" --output "$test_dir/untyped_extern_err.dfy" \
  >"$test_dir/extern_err.stdout" 2>"$test_dir/extern_err.stderr" || {
  cat "$test_dir/extern_err.stderr" >&2
  fail "untyped_extern_err verification failed"
}
rg -Fq "0 errors" "$test_dir/extern_err.stdout" || fail "untyped_extern_err did not report 0 errors"
extern_audit="$(audit_findings "$test_dir/untyped_extern_err.dfy")"
[[ "$extern_audit" == "2" ]] || fail "untyped_extern_err expected 2 dafny audit findings (AppGenericError_init + AppAssertionError_init), got $extern_audit"

# ---------------------------------------------------------------------------
# 3. Negative (fail-closed): downcast `catch is E` on untyped do
# ---------------------------------------------------------------------------
cat >"$test_dir/neg_catch_is.swift" <<'SWIFT'
enum Err: Error { case bad }
//@ verify
func f(_ x: Int) throws -> Int {
  if x < 0 { throw Err.bad }
  return x
}
//@ verify
func g(_ x: Int) -> Int {
  do {
    return try f(x)
  } catch is Err {
    return 0
  } catch {
    return -1
  }
}
SWIFT
expect_rejected "neg_catch_is" "$test_dir/neg_catch_is.swift" "Pattern catch clauses require a modeled enum error type"

# ---------------------------------------------------------------------------
# 4. Negative (fail-closed): downcast `catch let e as E` on untyped do
# ---------------------------------------------------------------------------
cat >"$test_dir/neg_catch_as.swift" <<'SWIFT'
enum Err: Error { case bad }
//@ verify
func f(_ x: Int) throws -> Int {
  if x < 0 { throw Err.bad }
  return x
}
//@ verify
func g(_ x: Int) -> Int {
  do {
    return try f(x)
  } catch let _ as Err {
    return 0
  } catch {
    return -1
  }
}
SWIFT
expect_rejected "neg_catch_as" "$test_dir/neg_catch_as.swift" "Pattern catch clauses require a modeled enum error type"

# ---------------------------------------------------------------------------
# 5. Negative (fail-closed): enum case `catch Err.bad` on untyped do
# ---------------------------------------------------------------------------
cat >"$test_dir/neg_catch_case.swift" <<'SWIFT'
enum Err: Error { case bad }
//@ verify
func f(_ x: Int) throws -> Int {
  if x < 0 { throw Err.bad }
  return x
}
//@ verify
func g(_ x: Int) -> Int {
  do {
    return try f(x)
  } catch Err.bad {
    return 0
  } catch {
    return -1
  }
}
SWIFT
expect_rejected "neg_catch_case" "$test_dir/neg_catch_case.swift" "does not match enclosing throws/do-catch error type"

# ---------------------------------------------------------------------------
# 6. Negative (fail-closed): untyped throws called inside typed throws(E)
# ---------------------------------------------------------------------------
cat >"$test_dir/neg_untyped_in_typed.swift" <<'SWIFT'
enum Err: Error { case bad }
//@ verify
func untypedFn(_ x: Int) throws -> Int {
  if x < 0 { throw Err.bad }
  return x
}
//@ verify
func typedCaller(_ x: Int) throws(Err) -> Int {
  return try untypedFn(x)
}
SWIFT
expect_rejected "neg_untyped_in_typed" "$test_dir/neg_untyped_in_typed.swift" "error"

# ---------------------------------------------------------------------------
# 7. Negative (fail-closed): trapping expression in throw (modeled error)
# ---------------------------------------------------------------------------
cat >"$test_dir/neg_throw_trap.swift" <<'SWIFT'
enum DivError: Error { case code(Int) }
//@ verify
func badDivThrow(_ x: Int) throws -> Int {
  throw DivError.code(10 / x)
}
SWIFT
expect_rejected "neg_throw_trap" "$test_dir/neg_throw_trap.swift" "assertion"

# ---------------------------------------------------------------------------
# 8. Negative (fail-closed): trapping expression inside extern error init arg
# ---------------------------------------------------------------------------
cat >"$test_dir/neg_extern_trap_arg.swift" <<'SWIFT'
public struct AppGenericError: Error {
  //@ extern
  public init(_ description: String) {}
}
//@ verify
func badExternArg(_ x: Int) throws -> Int {
  throw AppGenericError("bad \(10 / x)")
}
SWIFT
expect_rejected "neg_extern_trap_arg" "$test_dir/neg_extern_trap_arg.swift" "Ignored extern diagnostic argument cannot contain"

# ---------------------------------------------------------------------------
# 9. Negative (fail-closed): un-externed unmodeled class error in throw
# ---------------------------------------------------------------------------
cat >"$test_dir/neg_unexterned_err.swift" <<'SWIFT'
final class UnregisteredError: Error {
  init(_ msg: String) {}
}
//@ verify
func badUnregistered(_ x: Int) throws -> Int {
  throw UnregisteredError("oops")
}
SWIFT
expect_rejected "neg_unexterned_err" "$test_dir/neg_unexterned_err.swift" "No verification model"

# ---------------------------------------------------------------------------
# 10. Negative (fail-closed): //@ extern init on non-Error type rejected by swiftc
# ---------------------------------------------------------------------------
cat >"$test_dir/neg_non_error_extern_init.swift" <<'SWIFT'
public struct NotAnError {
  //@ extern
  public init(_ msg: String) {}
}
//@ verify
func ok(_ x: Int) -> Int { x }
SWIFT
expect_rejected "neg_non_error_extern_init" "$test_dir/neg_non_error_extern_init.swift" "Error"

# ---------------------------------------------------------------------------
# 11. Negative (fail-closed): == on Result<Int, any Error> rejected
# ---------------------------------------------------------------------------
cat >"$test_dir/neg_result_anyerror_eq.swift" <<'SWIFT'
enum Err: Error { case bad }
//@ verify
//@ ensures \result == .success(1)
func badEq(_ x: Int) throws -> Int {
  if x < 0 { throw Err.bad }
  return x
}
SWIFT
expect_rejected "neg_result_anyerror_eq" "$test_dir/neg_result_anyerror_eq.swift" "cannot"

# ---------------------------------------------------------------------------
# 12. Negative: false ensures on untyped throws caught by Dafny
# ---------------------------------------------------------------------------
cat >"$test_dir/neg_false_ensures.swift" <<'SWIFT'
enum Err: Error { case bad }
//@ verify
//@ ensures switch \result { case .success: true case .failure: false }
func mayFail(_ x: Int) throws -> Int {
  if x < 0 { throw Err.bad }
  return x
}
SWIFT
expect_rejected "neg_false_ensures" "$test_dir/neg_false_ensures.swift" "postcondition"

# ---------------------------------------------------------------------------
# 13. Positive: \index in for-in sequence loop, Data[ClosedRange], zip.map,
#     and custom throwing `^` operator (0 audit findings)
# ---------------------------------------------------------------------------
cat >"$test_dir/for_index_zip_range.swift" <<'SWIFT'
import Foundation

enum SizeError: Error { case mismatch }

//@ verify
//@ ensures \result.0 + \result.1 == xs.count
func partitionCount(_ xs: [Int]) -> (Int, Int) {
  var pos = 0
  var nonPos = 0
  //@ invariant pos + nonPos == \index
  //@ invariant 0 <= pos && 0 <= nonPos
  for x in xs {
    if x > 0 { pos += 1 } else { nonPos += 1 }
  }
  return (pos, nonPos)
}

//@ verify
//@ requires d.count == 8
//@ ensures \result.count == 4
func sliceClosedRange(_ d: Data) -> Data {
  let lo = d.startIndex
  let r = lo...(lo + 3)
  return d[r]
}

extension Data {
  //@ verify
  //@ ensures switch \result { case .success(let out): lhs.count == rhs.count && out.startIndex == 0 && out.count == lhs.count && forall(i: int, 0 <= i && i < lhs.count ==> out[i] == (lhs[lhs.startIndex + i] ^ rhs[rhs.startIndex + i])); case .failure: lhs.count != rhs.count }
  static func ^(lhs: Data, rhs: Data) throws -> Data {
    guard lhs.count == rhs.count else { throw SizeError.mismatch }
    return Data(zip(lhs, rhs).map { $0 ^ $1 })
  }
}
SWIFT

"${cli[@]}" check "$test_dir/for_index_zip_range.swift" --output "$test_dir/for_index_zip_range.dfy" \
  >"$test_dir/fizr.stdout" 2>"$test_dir/fizr.stderr" || {
  cat "$test_dir/fizr.stderr" >&2
  fail "for_index_zip_range verification failed"
}
rg -Fq "0 errors" "$test_dir/fizr.stdout" || fail "for_index_zip_range did not report 0 errors"
fizr_audit="$(audit_findings "$test_dir/for_index_zip_range.dfy")"
[[ "$fizr_audit" == "0" ]] || fail "for_index_zip_range expected 0 dafny audit findings, got $fizr_audit"

# ---------------------------------------------------------------------------
# 14. Negative (fail-closed): \index outside for-in loop rejected
# ---------------------------------------------------------------------------
cat >"$test_dir/neg_index_outside_for.swift" <<'SWIFT'
//@ verify
//@ ensures \result == \index
func badIndex(_ x: Int) -> Int {
  return x
}
SWIFT
expect_rejected "neg_index_outside_for" "$test_dir/neg_index_outside_for.swift" "\\index is only valid inside 'for ... in ...' loop"

# ---------------------------------------------------------------------------
# 15. Positive: \index in wildcard for-in range loops (0..<n and lo...hi)
# ---------------------------------------------------------------------------
cat >"$test_dir/pos_range_for_index.swift" <<'SWIFT'
//@ verify
//@ requires n >= 0 && n <= 100
//@ ensures \result == n
func countWildcardRange(_ n: Int) -> Int {
  var c = 0
  //@ invariant c == \index
  for _ in 0..<n {
    c += 1
  }
  return c
}

//@ verify
//@ requires lo >= 0 && lo <= hi && hi <= 100
//@ ensures \result == hi - lo + 1
func countOffsetClosedRange(_ lo: Int, _ hi: Int) -> Int {
  var c = 0
  //@ invariant c == \index
  for _ in lo...hi {
    c += 1
  }
  return c
}
SWIFT
"${cli[@]}" check "$test_dir/pos_range_for_index.swift" --output "$test_dir/pos_range_for_index.dfy" \
  >"$test_dir/rfi.stdout" 2>"$test_dir/rfi.stderr" || {
  cat "$test_dir/rfi.stderr" >&2
  fail "pos_range_for_index verification failed"
}
rg -Fq "0 errors" "$test_dir/rfi.stdout" || fail "pos_range_for_index did not report 0 errors"
rfi_audit="$(audit_findings "$test_dir/pos_range_for_index.dfy")"
[[ "$rfi_audit" == "0" ]] || fail "pos_range_for_index expected 0 dafny audit findings, got $rfi_audit"

echo "untyped-throws tests passed (15/15)"
