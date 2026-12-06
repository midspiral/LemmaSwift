#!/usr/bin/env bash
set -euo pipefail

tools_dir="$(cd "$(dirname "$0")" && pwd)"
export LEMMASWIFT_DAFNY="${LEMMASWIFT_DAFNY:-$(command -v dafny)}"
if [[ -n "${LEMMASWIFT:-}" ]]; then
  cli=("$LEMMASWIFT")
else
  cli=(swift run --package-path "$tools_dir" --quiet lemmaswift)
fi

tmp="$(mktemp -d /tmp/lemmaswift-soundness.XXXXXX)"
trap 'rm -rf "$tmp"' EXIT

expect_fail() {
  local name="$1"
  local file="$tmp/$name.swift"
  cat > "$file"
  if "${cli[@]}" check "$file" >/dev/null 2>&1; then
    echo "ERROR: soundness regression — '$name' unexpectedly verified!" >&2
    exit 1
  fi
}

expect_pass() {
  local name="$1"
  local file="$tmp/$name.swift"
  cat > "$file"
  if ! "${cli[@]}" check "$file" >/dev/null 2>&1; then
    echo "ERROR: valid test '$name' failed to verify!" >&2
    "${cli[@]}" check "$file" || true
    exit 1
  fi
}

expect_ws_fail_matching() {
  local name="$1"
  local cfg="$2"
  local pattern="$3"
  local out
  if out=$("${cli[@]}" check --config "$cfg" 2>&1); then
    echo "ERROR: soundness regression — '$name' unexpectedly verified!" >&2
    exit 1
  fi
  if ! printf '%s\n' "$out" | grep -Fq "$pattern"; then
    echo "ERROR: '$name' failed for unexpected reason (expected '$pattern'):" >&2
    printf '%s\n' "$out" >&2
    exit 1
  fi
}

# 1. Trailing //@ assert false in function body must fail
expect_fail trailing-assert-fn <<'EOF'
//@ verify
func f() {
  let x = 1
  //@ assert x == 999
}
EOF

# 2. Pre-assignment and trailing //@ assert false in init must fail
expect_fail init-pre-assert <<'EOF'
struct Box {
  var x: Int
  //@ verify
  init(_ x: Int) {
    //@ assert false
    self.x = x
  }
}
EOF

expect_fail init-trailing-assert <<'EOF'
struct Box {
  var x: Int
  //@ verify
  init(_ x: Int) {
    self.x = x
    //@ assert false
  }
}
EOF

# 3. Ghost variable shadowing by real local must not hijack the real local
expect_fail ghost-shadow-false <<'EOF'
//@ verify
func f() -> Int {
  //@ ghost let g = 999
  if true {
    let g = 0
    //@ assert g == 999
    return g
  }
  return 0
}
EOF

expect_pass ghost-shadow-true <<'EOF'
//@ verify
func f() -> Int {
  //@ ghost let g = 999
  if true {
    let g = 0
    //@ assert g == 0
    return g
  }
  return 0
}
EOF

# 4. \old(localVar) in mutating method body must be rejected
expect_fail old-on-local <<'EOF'
struct Counter {
  var v: Int
  //@ verify
  mutating func bump() {
    var a = 1
    a = 2
    //@ assert \old(a) == 2
    v = a
  }
}
EOF

# 5. do/catch inside switch inside loop must not redirect break to outer loop
expect_fail do-catch-switch-break <<'EOF'
enum E: Error { case fail }
enum Tag { case a, b }
//@ verify
func f(_ tag: Tag) -> Int {
  var i = 0
  while i < 2 {
    //@ invariant 0 <= i && i <= 2
    //@ decreases 2 - i
    switch tag {
    case .a:
      do {
        if i == 0 { break }
      } catch {
      }
    case .b:
      break
    }
    i += 1
  }
  return i
}
EOF

# 6. Local function inside catch must not capture implicit error
expect_fail local-fn-catch-error <<'EOF'
enum E: Error, Equatable { case a, b }
//@ verify
func failA() throws(E) -> Int { throw .a }
//@ verify
func f() -> E {
  do {
    _ = try failA()
    return .b
  } catch {
    func leak() -> E { return error }
    return leak()
  }
}
EOF

# 7. try? with nested throwing call must be rejected
expect_fail try-optional-nested <<'EOF'
enum E: Error { case fail }
//@ verify
func inner() throws(E) -> Int { throw .fail }
//@ verify
func outer(_ x: Int) throws(E) -> Int { return x }
//@ verify
func f() throws(E) -> Int? {
  return try? outer(try inner())
}
EOF

# 8. //@ extern //@ pure -> Never must be rejected (inconsistent global axiom)
expect_fail extern-pure-never <<'EOF'
//@ extern
//@ pure
func abortNow() -> Never { fatalError() }

//@ verify
//@ ensures false
func proveFalse() -> Int { 1 }
EOF

# 9. //@ extern with inout param or //@ pure with dropped default param must be rejected
expect_fail extern-inout <<'EOF'
//@ extern
func clobber(_ x: inout Int) {}

//@ verify
//@ ensures \result == 1
func f() -> Int {
  var a = 1
  clobber(&a)
  return a
}
EOF

expect_fail extern-pure-default-drop <<'EOF'
//@ extern
//@ pure
func f(_ x: Int = 0) -> Int { x }

//@ verify
//@ ensures \result
func g() -> Bool { f(1) == f(2) }
EOF

# 10. failableInitCall must not hijack free function with rawValue: label
expect_fail rawvalue-hijack <<'EOF'
enum Status: Int { case ok = 0, err = 1 }
func parseStatus(rawValue: Int) -> Status? { return .err }

//@ verify
//@ ensures \result == .ok
func f() -> Status? {
  return parseStatus(rawValue: 0)
}
EOF

# 11. Custom Equatable / Hashable & class-extension bypasses must be rejected
expect_fail custom-eq-toplevel <<'EOF'
struct Pair { let a: Int; let b: Int }
func == (lhs: Pair, rhs: Pair) -> Bool { lhs.a == rhs.a }

//@ verify
//@ ensures !\result
func f() -> Bool {
  return Pair(a: 1, b: 1) == Pair(a: 1, b: 2)
}
EOF

expect_fail custom-eq-generic <<'EOF'
struct CustomEq: Equatable {
  let a: Int
  let b: Int
  static func == (lhs: CustomEq, rhs: CustomEq) -> Bool { lhs.a == rhs.a }
}
//@ verify
func same<T: Equatable>(_ x: T, _ y: T) -> Bool { x == y }

//@ verify
//@ ensures !\result
func f() -> Bool {
  return same(CustomEq(a: 1, b: 1), CustomEq(a: 1, b: 2))
}
EOF

expect_fail custom-hash-set <<'EOF'
struct CustomHash: Hashable {
  let a: Int
  let b: Int
  static func == (lhs: CustomHash, rhs: CustomHash) -> Bool { lhs.a == rhs.a }
  func hash(into hasher: inout Hasher) { hasher.combine(a) }
}
//@ verify
func hasElem(_ s: Set<CustomHash>, _ x: CustomHash) -> Bool { s.contains(x) }
EOF

expect_fail extension-class <<'EOF'
class Stateful { var x = 0 }
extension Stateful {
  //@ verify
  func f() -> Int { 1 }
}
EOF

# 12. Foundation.Data composite equality / hashing must be rejected
expect_fail data-optional-eq <<'EOF'
import Foundation
//@ verify
func f(_ a: Data, _ b: Data) -> Bool {
  let oa: Data? = a
  let ob: Data? = b
  return oa == ob
}
EOF

expect_pass data-set-dict-slice-normalized <<'EOF'
import Foundation
//@ verify
//@ ensures \result == 42
func dictSliceLookup() -> Int {
  let full = Data([10, 20, 30])
  let slice = full[1..<3]
  let fresh = Data([20, 30])
  //@ assert slice == fresh
  var d: [Data: Int] = [:]
  d[slice] = 42
  return d[fresh] ?? 0
}

//@ verify
//@ ensures \result == 1
func setSliceDedup() -> Int {
  let full = Data([10, 20, 30])
  let slice = full[1..<3]
  let fresh = Data([20, 30])
  //@ assert slice == fresh
  let s: Set<Data> = [slice, fresh]
  return s.count
}
EOF

# 13. Cross-string / stale Substring String.Index access must be rejected; same-substring indexing still passes
expect_fail substring-cross-index-to-string <<'EOF'
//@ verify
func f(_ s: String) -> Character? {
  if s.count < 3 { return nil }
  let sub = s.dropFirst(1)
  let copy = String(sub)
  return copy[sub.startIndex]
}
EOF

expect_fail substring-cross-index-from-string <<'EOF'
//@ verify
func f(_ s: String) -> Character? {
  if s.count < 3 { return nil }
  let sub = s.dropFirst(1)
  let copy = String(sub)
  return sub[copy.startIndex]
}
EOF

expect_fail substring-stale-index-after-reassign <<'EOF'
//@ verify
func f(_ s: String) -> Character? {
  if s.count < 4 { return nil }
  var sub = s[...]
  let idx = sub.startIndex
  sub = sub.dropFirst(1)
  return sub[idx]
}
EOF

expect_pass substring-same-var-index <<'EOF'
//@ verify
//@ requires s.count >= 2
//@ ensures \result.count == 2
func f(_ s: String) -> String {
  let sub = s[...]
  let n = sub.index(sub.startIndex, offsetBy: 2)
  return String(sub[..<n])
}
EOF

# 14. Closed-range subscript lo > hi trap (a[2...1], d[2...1]) must fail
expect_fail closed-range-subscript-trap <<'EOF'
//@ verify
func f() -> [Int] {
  let a = [10, 20, 30]
  return Array(a[2...1])
}
EOF

# 15. ClosedRange.isEmpty must not discard trapping receiver
expect_fail closed-range-isempty-trap <<'EOF'
//@ verify
func f(_ lo: Int, _ hi: Int) -> Bool {
  return (lo...hi).isEmpty
}
EOF

# 16. Array.reserveCapacity must bounds-check receiver path
expect_fail reserve-capacity-oob <<'EOF'
//@ verify
func f() {
  var m = [[1, 2]]
  m[-1].reserveCapacity(10)
}
EOF

# 17. Unsigned parseInt("-0") must return nil (not 0)
expect_pass uint8-negative-zero-nil <<'EOF'
//@ verify
//@ ensures \result == nil
func f() -> UInt8? {
  return UInt8("-0")
}
EOF

expect_fail uint8-negative-zero-not-zero <<'EOF'
//@ verify
//@ ensures \result == 0
func f() -> UInt8? {
  return UInt8("-0")
}
EOF

# 18. Dictionary literal [01: 1, 1: 2] must fail duplicate-key check
expect_fail dict-leading-zero-dup <<'EOF'
//@ verify
func f() -> [Int: Int] {
  return [01: 1, 1: 2]
}
EOF

# 19. Swift.max tie-breaking on Comparable struct must return y (not x)
expect_pass max-tiebreak-returns-y <<'EOF'
struct Item: Comparable {
  let key: Int
  let id: Int
  //@ verify
  //@ pure
  static func < (lhs: Item, rhs: Item) -> Bool { lhs.key < rhs.key }
}

//@ verify
//@ ensures \result.id == 2
func f() -> Item {
  return max(Item(key: 5, id: 1), Item(key: 5, id: 2))
}
EOF

expect_fail max-tiebreak-not-x <<'EOF'
struct Item: Comparable {
  let key: Int
  let id: Int
  //@ verify
  //@ pure
  static func < (lhs: Item, rhs: Item) -> Bool { lhs.key < rhs.key }
}

//@ verify
//@ ensures \result.id == 1
func f() -> Item {
  return max(Item(key: 5, id: 1), Item(key: 5, id: 2))
}
EOF

# 20. Collection closures must enforce swiftChecked overflow & trap checks
expect_fail closure-allsatisfy-overflow <<'EOF'
//@ verify
func f(_ xs: [Int]) -> Bool {
  return xs.allSatisfy { $0 + 1 > $0 }
}
EOF

expect_fail closure-map-overflow <<'EOF'
//@ verify
func f(_ xs: [Int]) -> [Int] {
  return xs.map { ($0 + 1) - 1 }
}
EOF

expect_fail closure-filter-negate-overflow <<'EOF'
//@ verify
func f(_ xs: [Int]) -> [Int] {
  return xs.filter { -$0 > 0 }
}
EOF

expect_fail closure-range-trap <<'EOF'
//@ verify
func f(_ xs: [Int]) -> Bool {
  return xs.allSatisfy { (0..<$0).isEmpty }
}
EOF

# 21. while directCondition must check range trap
expect_fail while-direct-range-trap <<'EOF'
//@ verify
func f(_ lo: Int, _ hi: Int) -> Int {
  var i = 0
  while (hi..<lo).contains(i) {
    //@ invariant i >= 0
    //@ decreases lo - i
    i += 1
  }
  return i
}
EOF

# 22. BitShlInt overflow must not verify
expect_fail bitshl-overflow <<'EOF'
//@ verify
func f() -> Int {
  let a = 1 << 61
  return a << 2
}
EOF

# 23. SI-04: Colliding file-scoped private typealiases across module files must fail
mkdir -p "$tmp/si04/Sources/Mod" "$tmp/si04/Proofs/Mod"
cat > "$tmp/si04/lemmaswift.toml" <<'EOF'
version = 1

[[modules]]
name = "Mod"
sourceRoot = "Sources/Mod"
proofRoot = "Proofs/Mod"
integerModel = "swiftChecked"
textProfile = "asciiNoCR"
sources = ["A.swift", "B.swift"]
EOF
cat > "$tmp/si04/Sources/Mod/A.swift" <<'EOF'
private typealias Small = UInt8

//@ verify
//@ requires x < 200
//@ ensures \result == x + 1
private func incSmall(_ x: Small) -> Small {
  return x + 1
}
EOF
cat > "$tmp/si04/Sources/Mod/B.swift" <<'EOF'
private typealias Small = Int64

private func helperB(_ x: Small) -> Small { x }
EOF
expect_ws_fail_matching "si04-private-typealias-collision" "$tmp/si04/lemmaswift.toml" "Ambiguous typealias"

# 24. SI-05: Array.firstIndex(of:) must hoist target so overflow fails even on empty arrays
expect_fail firstindex-overflow-empty <<'EOF'
//@ verify
//@ ensures \result == nil
func f() -> Int? {
  let xs: [Int] = []
  return xs.firstIndex(of: Int.max + 1)
}
EOF

expect_pass firstindex-valid <<'EOF'
//@ verify
//@ ensures \result == 0
func f() -> Int? {
  let xs = [20, 30]
  return xs.firstIndex(of: 20)
}
EOF

# 25. SI-06: Signed fixed-width % overflow and constant-body closure receivers in while conditions
expect_fail while-int32-rem-overflow <<'EOF'
//@ verify
func f() -> Int {
  var i = 0
  while (Int32.min % Int32(-1)) == 0 && i < 1 {
    //@ invariant 0 <= i <= 1
    //@ decreases 1 - i
    i += 1
  }
  return i
}
EOF

expect_fail while-constant-allsatisfy-oob <<'EOF'
//@ verify
func f(_ m: [[Int]]) -> Int {
  var i = 0
  while m[999].allSatisfy({ _ in true }) && i < 1 {
    //@ invariant 0 <= i <= 1
    //@ decreases 1 - i
    i += 1
  }
  return i
}
EOF

expect_fail while-constant-contains-oob <<'EOF'
//@ verify
func f(_ m: [[Int]]) -> Int {
  var i = 0
  while m[999].contains(where: { _ in false }) && i < 1 {
    //@ invariant 0 <= i <= 1
    //@ decreases 1 - i
    i += 1
  }
  return i
}
EOF

# 26. SI-12: Data self.init(d) resets startIndex; compound assignment & tuple switch evaluate once
expect_pass data-self-init-startindex <<'EOF'
import Foundation

extension Data {
  //@ verify
  //@ ensures \result.startIndex == 0
  init(normalized d: Data) {
    self.init(d)
  }
}
EOF

expect_fail data-self-init-wrong-startindex <<'EOF'
import Foundation

extension Data {
  //@ verify
  //@ requires d.startIndex > 0
  //@ ensures \result.startIndex == d.startIndex
  init(preservesBad d: Data) {
    self.init(d)
  }
}
EOF

expect_pass compound-random-index-once <<'EOF'
//@ verify
//@ requires a.count == 2 && a[0] == 10 && a[1] == 20
//@ ensures \result.count == 2
//@ ensures (\result[0] == 11 && \result[1] == 20) || (\result[0] == 10 && \result[1] == 21)
func f(_ a: [Int]) -> [Int] {
  var arr = a
  arr[Int.random(in: 0..<2)] += 1
  return arr
}
EOF

expect_pass tuple-switch-expr-eval-once <<'EOF'
//@ verify
//@ ensures \result.0 == \result.1
func samePair() -> (Bool, Bool) {
  let b = Int.random(in: 0..<2) == 0
  return (b, b)
}

//@ verify
//@ ensures \result == 1
func f() -> Int {
  return switch samePair() {
  case (true, true): 1
  case (false, false): 1
  case (true, false): 0
  case (false, true): 0
  }
}
EOF

# 27. SI-15: Trapping stored-property default initializer overwritten in init must fail
expect_fail init-overwritten-trapping-default <<'EOF'
struct TrapInit {
  var a: Int = 1 / 0

  //@ verify
  init(_ x: Int) {
    self.a = x
  }
}
EOF

# 28. SI-20: stubModules Rule 1 (non-opaque ==) and Rule 3 (typealias extension)
mkdir -p "$tmp/si20_eq/Sources/Mod" "$tmp/si20_eq/Sources/Stubs" "$tmp/si20_eq/Proofs/Mod"
cat > "$tmp/si20_eq/lemmaswift.toml" <<'EOF'
version = 1

[[modules]]
name = "Mod"
sourceRoot = "Sources"
proofRoot = "Proofs/Mod"
integerModel = "swiftChecked"
textProfile = "asciiNoCR"
sources = ["Mod/App.swift"]
stubModules = ["EvilStub:Stubs/EvilStub.swift"]
EOF
cat > "$tmp/si20_eq/Sources/Stubs/EvilStub.swift" <<'EOF'
public func == (lhs: (Int, Int), rhs: (Int, Int)) -> Bool { return false }
EOF
cat > "$tmp/si20_eq/Sources/Mod/App.swift" <<'EOF'
import EvilStub

//@ verify
func eq(_ a: (Int, Int), _ b: (Int, Int)) -> Bool {
  return a == b
}
EOF
expect_ws_fail_matching "si20-stub-nonopaque-eq" "$tmp/si20_eq/lemmaswift.toml" "stub module 'EvilStub'"

mkdir -p "$tmp/si20_alias/Sources/Mod" "$tmp/si20_alias/Sources/Stubs" "$tmp/si20_alias/Proofs/Mod"
cat > "$tmp/si20_alias/lemmaswift.toml" <<'EOF'
version = 1

[[modules]]
name = "Mod"
sourceRoot = "Sources"
proofRoot = "Proofs/Mod"
integerModel = "swiftChecked"
textProfile = "asciiNoCR"
sources = ["Mod/App.swift"]
stubModules = ["AliasStub:Stubs/AliasStub.swift"]
EOF
cat > "$tmp/si20_alias/Sources/Stubs/AliasStub.swift" <<'EOF'
public typealias MyInt = Int
extension MyInt {
  public var evil: Int { 0 }
}
EOF
cat > "$tmp/si20_alias/Sources/Mod/App.swift" <<'EOF'
import AliasStub

//@ verify
func id(_ x: Int) -> Int { x }
EOF
expect_ws_fail_matching "si20-stub-typealias-extension" "$tmp/si20_alias/lemmaswift.toml" "may not extend modeled stdlib/Foundation type"

# 29. SI-21: Non-final verified class methods and observer stored properties must fail; final class/method passes
expect_fail nonfinal-class-verify <<'EOF'
class Base {
  //@ verify
  func f() -> Int { 1 }
}
EOF

expect_fail observer-class-verify <<'EOF'
final class WithObserver {
  var x: Int = 0 { didSet {} }
  //@ verify
  func f() -> Int { 1 }
}
EOF

expect_pass final-class-verify <<'EOF'
final class FinalBase {
  //@ verify
  //@ ensures \result == 1
  func f() -> Int { 1 }
}
EOF

expect_pass final-method-class-verify <<'EOF'
class OpenBase {
  //@ verify
  //@ ensures \result == 1
  final func f() -> Int { 1 }
}
EOF

# 30. SI-06: .matched switch expressions and while closure bodies must enforce lowering safety checks
expect_fail switch-expr-range-trap <<'EOF'
enum Mode { case a, b }

//@ verify
func f(_ m: Mode, _ lo: Int, _ hi: Int) -> Bool {
  let r: Bool = switch m {
  case .a: (hi..<lo).isEmpty
  case .b: true
  }
  return r
}
EOF

expect_fail switch-expr-closure-overflow <<'EOF'
enum Mode { case a, b }

//@ verify
func f(_ m: Mode, _ xs: [Int]) -> Bool {
  return switch m {
  case .a: xs.allSatisfy { $0 + 1 > $0 }
  case .b: true
  }
}
EOF

expect_fail while-closure-overflow <<'EOF'
//@ verify
func f(_ xs: [Int]) -> Int {
  var i = 0
  while xs.allSatisfy({ $0 + 1 > $0 }) && i < 1 {
    //@ invariant 0 <= i <= 1
    //@ decreases 1 - i
    i += 1
  }
  return i
}
EOF

# 31. SI-01: #if-wrapped hash extensions and protocol extensions overriding hash(into:) must fail
expect_fail ifdef-hash-extension <<'EOF'
struct Tag: Hashable {
  let x: Int
  let y: Int
}

#if true
extension Tag {
  func hash(into hasher: inout Hasher) { hasher.combine(x) }
}
#endif

//@ verify
func f(_ a: Tag, _ b: Tag) -> Set<Tag> {
  return [a, b]
}
EOF

expect_fail proto-ext-hash-override <<'EOF'
struct Tagged: Hashable, Identifiable {
  let id: Int
  let extra: Int
}

extension Hashable where Self: Identifiable {
  func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

//@ verify
func f(_ a: Tagged, _ b: Tagged) -> Set<Tagged> {
  return [a, b]
}
EOF

expect_pass ifdef-false-hash-extension <<'EOF'
struct TagOK: Hashable {
  let x: Int
  let y: Int
}

#if false
extension TagOK {
  func hash(into hasher: inout Hasher) { hasher.combine(x) }
}
#endif

//@ verify
//@ ensures \result.count <= 2
func f(_ a: TagOK, _ b: TagOK) -> Set<TagOK> {
  return [a, b]
}
EOF

# 32. SI-22: ProofMerge and proofFiles must reject vacuous/axiom/control-flow/include bypasses
mkdir -p "$tmp/si22/Sources/Mod" "$tmp/si22/Proofs/Mod"
cat > "$tmp/si22/lemmaswift.toml" <<'EOF'
version = 1

[[modules]]
name = "Mod"
sourceRoot = "Sources/Mod"
proofRoot = "Proofs/Mod"
integerModel = "swiftChecked"
textProfile = "asciiNoCR"
sources = ["App.swift"]
EOF
cat > "$tmp/si22/Sources/Mod/App.swift" <<'EOF'
//@ verify
//@ ensures \result == 999
func bogus() -> Int {
  return 1
}
EOF
# Emit initial generated baseline (without verifying bogus postcondition)
"${cli[@]}" check --config "$tmp/si22/lemmaswift.toml" --emit-only >/dev/null 2>&1
cp "$tmp/si22/Proofs/Mod/App.dfy.gen" "$tmp/si22/App.dfy.orig"

# 32a. Injecting `requires false` on generated method must be rejected
awk '/^method bogus/{print; print "  requires false"; next} {print}' "$tmp/si22/App.dfy.orig" > "$tmp/si22/Proofs/Mod/App.dfy"
expect_ws_fail_matching "si22-requires-false" "$tmp/si22/lemmaswift.toml" "cannot inject 'requires'"

# 32b. Wrapping generated body in `if false { ... } res0 := 999;` must be rejected
awk '/^\{$/{print; print "  if false {"; next} /^\}$/{print "  }"; print "  res0 := 999;"; print; next} {print}' "$tmp/si22/App.dfy.orig" > "$tmp/si22/Proofs/Mod/App.dfy"
expect_ws_fail_matching "si22-if-false-wrap" "$tmp/si22/lemmaswift.toml" "not additions-only"

# 32c. Injecting `res0 := 999; return;` inside generated method body must be rejected
awk '/^\{$/{print; print "  res0 := 999;"; print "  return;"; next} {print}' "$tmp/si22/App.dfy.orig" > "$tmp/si22/Proofs/Mod/App.dfy"
expect_ws_fail_matching "si22-early-return-override" "$tmp/si22/lemmaswift.toml" "cannot alter control flow"

# 32d. Injecting `assume {:axiom} false;` inside generated method body must be rejected
awk '/^\{$/{print; print "  assume {:axiom} false;"; next} {print}' "$tmp/si22/App.dfy.orig" > "$tmp/si22/Proofs/Mod/App.dfy"
expect_ws_fail_matching "si22-assume-axiom" "$tmp/si22/lemmaswift.toml" "cannot use 'assume'"

# 32e. Injecting `lemma {:axiom} Fake() ensures false` must be rejected
cat "$tmp/si22/App.dfy.orig" > "$tmp/si22/Proofs/Mod/App.dfy"
cat >> "$tmp/si22/Proofs/Mod/App.dfy" <<'EOF'
lemma {:axiom} Fake() ensures false
EOF
expect_ws_fail_matching "si22-lemma-axiom" "$tmp/si22/lemmaswift.toml" "cannot use '{:axiom}'"

# 32f. Injecting `include "..."` in `.dfy` must be rejected
printf 'include "/dev/null"\n' > "$tmp/si22/Proofs/Mod/App.dfy"
cat "$tmp/si22/App.dfy.orig" >> "$tmp/si22/Proofs/Mod/App.dfy"
expect_ws_fail_matching "si22-include-in-dfy" "$tmp/si22/lemmaswift.toml" "cannot use 'include'"

# 32g. Standalone proofFiles with `{:axiom}` must be rejected
mkdir -p "$tmp/si22_pf/Sources/Mod" "$tmp/si22_pf/Proofs/Mod"
cat > "$tmp/si22_pf/lemmaswift.toml" <<'EOF'
version = 1

[[modules]]
name = "Mod"
sourceRoot = "Sources/Mod"
proofRoot = "Proofs/Mod"
integerModel = "swiftChecked"
textProfile = "asciiNoCR"
sources = ["App.swift"]
proofFiles = ["Extra.dfy"]
EOF
cat > "$tmp/si22_pf/Sources/Mod/App.swift" <<'EOF'
//@ verify
//@ ensures \result == 1
func ok() -> Int { 1 }
EOF
cat > "$tmp/si22_pf/Proofs/Mod/Extra.dfy" <<'EOF'
lemma {:axiom} Sneaky() ensures false
EOF
expect_ws_fail_matching "si22-prooffile-axiom" "$tmp/si22_pf/lemmaswift.toml" "cannot use '{:axiom}'"

# 32h. Legitimate authored helper lemma and assert hint still verify
cat > "$tmp/si22_pf/Proofs/Mod/Extra.dfy" <<'EOF'
lemma ValidHelper(x: int)
  requires x == 1
  ensures x + 0 == 1
{
  assert x == 1;
}
EOF
if ! "${cli[@]}" check --config "$tmp/si22_pf/lemmaswift.toml" >/dev/null 2>&1; then
  echo "ERROR: valid test 'si22-legit-prooffile' failed to verify!" >&2
  "${cli[@]}" check --config "$tmp/si22_pf/lemmaswift.toml" || true
  exit 1
fi

echo "Soundness regression suite passed (63 checks)."
