struct OptionalRecord { let value: Int? }
indirect enum OptionalChain { case node(Int, OptionalChain?) }

//@ verify
//@ pure
//@ ensures \result == (value ?? 0)
func optionalOrZero(_ value: Int?) -> Int { value ?? 0 }

//@ verify
//@ ensures \result == value
func optionalWrap(_ value: Int) -> Int? { value }

//@ verify
//@ ensures \result == nil
func optionalNone() -> Int? { .none }

//@ verify
//@ ensures \result != nil
//@ ensures (\result ?? nil) == value
func optionalNested(_ value: Int?) -> Int?? { value }

//@ verify
//@ ensures \result != nil
//@ ensures (\result ?? nil) == nil
func optionalSomeNil() -> Int?? { .some(nil) }

//@ verify
//@ ensures \result == (value ?? 9)
func optionalIf(_ value: Int?) -> Int {
  if let value {
    //@ assert value >= 0 || value < 0
    return value
  } else { return 9 }
}

//@ verify
//@ ensures \result == (value ?? 9)
func optionalGuard(_ value: Int?) -> Int {
  guard let value else { return 9 }
  //@ assert value >= 0 || value < 0
  return value
}

//@ verify
//@ ensures \result >= 0
func optionalConditions(_ first: Int??, _ second: Int?) -> Int {
  guard let inner = first, let x = inner, let y = second, x > 0, y > 0 else { return 0 }
  //@ assert x > 0 && y > 0
  return x
}

//@ verify
//@ ensures \result == 7
func optionalMutable(_ input: Int?) -> Int {
  if var value = input, value > 0 {
    value = 7
    return value
  }
  var value: Int?
  value = 7
  return value ?? 0
}

//@ verify
//@ ensures \result == (value ?? 0)
func optionalSwitch(_ value: Int?) -> Int {
  switch value {
  case .none: return 0
  case .some(let payload): return payload
  }
}

//@ verify
//@ ensures \result == (value == nil)
func optionalPresence<T>(_ value: T?) -> Bool {
  switch value {
  case nil: return true
  default: return false
  }
}

//@ verify
//@ ensures (left != nil) ==> \result == left
//@ ensures (left == nil) ==> \result == right
func optionalAlternative(_ left: Int?, _ right: Int?) -> Int? { left ?? right }

//@ verify
//@ ensures \result == 7
func optionalLazy(_ divisor: Int) -> Int {
  let value: Int? = .some(7)
  return value ?? (10 / divisor)
}

//@ verify
//@ ensures \result == value
func optionalCalls(_ value: Int) -> Int {
  optionalWrap(value) ?? 0
}

//@ verify
//@ ensures \result == value
func optionalCollections(_ value: Int) -> Int {
  let record = OptionalRecord(value: value)
  var values: [Int?] = [nil, .some(0), value]
  values.append(value)
  values[1] = record.value
  return values[1] ?? 0
}

//@ verify
//@ pure
func optionalGeneric<T>(_ value: T?) -> T? { value }

//@ verify
//@ ensures \result == value
func optionalArgumentPromotion(_ value: Int) -> Int {
  optionalGeneric(value) ?? 0
}

//@ verify
//@ ensures \result
func optionalRecursive(_ value: Int) -> Bool {
  let node = OptionalChain.node(value, nil)
  let tail = OptionalChain.node(value, node)
  switch tail {
  case .node(_, let next): return next != nil
  }
}

//@ verify
//@ ensures \result == value
func optionalQualified(_ value: Int) -> Int {
  let present = Swift.Optional<Int>.some(value)
  let absent = Optional<Int>.none
  return absent ?? present ?? 0
}

//@ verify
//@ ensures \result == 0
func optionalLazyCondition(_ divisor: Int) -> Int {
  let input: Int? = nil
  if let value = input, 10 / divisor > value { return 1 }
  return 0
}

//@ verify
//@ ensures \result == original
func optionalCopy(_ original: Int?) -> Int? {
  if var value = original { value = 0 }
  return original
}

//@ verify
//@ ensures \result == 42
func optionalNames(_ value: Int?) -> Int {
  let value_2 = 42
  let tmp0 = value_2
  guard let value else { return tmp0 }
  if let value = Optional<Int>.some(value) { return value_2 }
  return tmp0
}

//@ verify
//@ ensures \result == (value ?? 0)
func optionalElseIf(_ value: Int?, _ choose: Bool) -> Int {
  if choose, let value { return value }
  else if let other = value { return other }
  else { return 0 }
}

//@ verify
//@ ensures \result
func optionalEqualityPromotion(_ value: Int?) -> Bool {
  let nested: Int?? = value
  return value == nested && nested == value
}

//@ verify
//@ ensures \result != nil
func optionalCoalescingPromotion(_ value: Int?, _ nested: Int??) -> Int?? {
  return value ?? nested ?? .some(nil)
}

//@ verify
//@ requires (value ?? 0) >= 0
//@ ensures \result >= 0
//@ type payload nat
func optionalRefined(_ value: Int?) -> Int {
  guard let payload = value else { return 0 }
  return payload
}

//@ verify
//@ pure
//@ requires value != nil
//@ ensures \result == (value ?? 0)
func optionalForced(_ value: Int?) -> Int { value! }

//@ verify
//@ ensures \result == (value ?? 0)
func optionalImplicit(_ value: Int?) -> Int {
  let number: Int! = value
  let copy = number
  if number == nil { return copy ?? 0 }
  let unwrapped: Int = number
  //@ assert number! == unwrapped
  return unwrapped
}

//@ verify
//@ ensures \result == (value ?? 0)
func optionalImplicitArithmetic(_ value: Int?) -> Int {
  let number: Int! = value
  if number == nil { return 0 }
  return number + 0
}

//@ verify
//@ ensures \result == value
func optionalImplicitResult(_ value: Int?) -> Int! { value }

//@ verify
//@ requires value != nil
//@ ensures \result == (value ?? 0)
func optionalImplicitCall(_ value: Int?) -> Int { optionalImplicitResult(value) }

struct OptionalLink { let next: OptionalRecord? }
struct OptionalImplicitRecord { let value: Int! }

//@ verify
//@ requires value != nil
//@ ensures \result == (value ?? 0)
func optionalImplicitField(_ value: Int?) -> Int {
  let record: OptionalImplicitRecord! = OptionalImplicitRecord(value: value)
  return record.value
}

//@ verify
//@ pure
//@ ensures (record == nil) ==> \result == nil
//@ ensures (record != nil) ==> \result == record!.value
func optionalChainedField(_ record: OptionalRecord?) -> Int? { record?.value }

//@ verify
//@ ensures (record == nil) ==> \result == nil
//@ ensures (record != nil && record!.next != nil) ==> \result == record!.next!.value
func optionalChainedNested(_ record: OptionalLink?) -> Int? { record?.next?.value }

//@ verify
//@ ensures \result == nil
func optionalChainedLazy(_ divisor: Int) -> Int? {
  let values: [Int]? = nil
  return values?[10 / divisor]
}

//@ verify
//@ ensures \result == (values == nil ? nil : values!.count)
func optionalChainedCount(_ values: [Int]?) -> Int? { values?.count }

//@ verify
//@ requires values == nil || values!.count > 0
//@ ensures \result == (values == nil ? nil : values![0])
func optionalChainedIndex(_ values: [Int]?) -> Int? { values?[0] }

//@ verify
//@ ensures \result == (value ?? 0)
func optionalPattern(_ value: Int?) -> Int {
  switch value { case let payload?: return payload; case nil: return 0 }
}

//@ verify
//@ ensures \result != nil
//@ ensures (\result ?? nil) == value
func optionalInitializer(_ value: Int?) -> Int?? { Optional(value) }

//@ verify
//@ ensures \result == value
func optionalExplicitInitializer(_ value: Int) -> Int? { Optional<Int>.init(value) }

//@ verify
//@ requires (input ?? 0) >= 0
//@ ensures \result == 0
func optionalWhile(_ input: Int?) -> Int {
  var current = input
  //@ invariant (current ?? 0) >= 0
  //@ decreases current ?? 0
  while let value = current, value > 0 {
    current = value - 1
    continue
  }
  return current ?? 0
}

//@ verify
//@ ensures \result == (input ?? 0)
func optionalWhileBreak(_ input: Int?) -> Int {
  var result = 0
  while let value = input {
    result = value
    break
  }
  return result
}

//@ verify
//@ ensures \result == (value > 0 ? value : nil)
func optionalCountdownValue(_ value: Int) -> Int? { value > 0 ? value : nil }

//@ verify
//@ requires input >= 0
//@ ensures \result == 0
func optionalWhileCall(_ input: Int) -> Int {
  var remaining = input
  //@ invariant remaining >= 0
  //@ decreases remaining
  while let value = optionalCountdownValue(remaining) {
    //@ assert value == remaining
    remaining = value - 1
  }
  return remaining
}

//@ verify
//@ ensures \result != nil
func optionalInitializerGeneric<T>(_ value: T) -> T? { Swift.Optional<T>(value) }

//@ verify
//@ ensures \result == value
func optionalImplicitBoolean(_ value: Bool) -> Bool {
  let flag: Bool! = value
  //@ assert flag || !flag
  if flag { return true }
  return false
}

//@ verify
//@ ensures \result == 0
func optionalWhileLazy(_ divisor: Int) -> Int {
  let input: Int? = nil
  while let input, input > 10 / divisor { return 1 }
  return 0
}

//@ verify
//@ ensures \result == 0
func optionalWhileMutable(_ input: Int?) -> Int {
  while var value = input { value = 0; return value }
  return 0
}

//@ verify
//@ ensures \result == (input != nil)
func optionalWildcardPattern(_ input: Int?) -> Bool {
  switch input { case _?: return true; case nil: return false }
}

struct OptionalNestedRecord { let value: Int?? }

//@ verify
//@ ensures \result == value
func optionalNestedField(_ value: Int??) -> Int?? {
  let record: OptionalNestedRecord? = OptionalNestedRecord(value: value)
  return record?.value
}

//@ verify
//@ ensures \result == value
func optionalChainedArrayElement(_ value: Int?) -> Int? {
  let values: [Int?]? = [value]
  return values?[0]
}

//@ verify
//@ ensures \result != nil
//@ ensures (\result ?? nil) == (record == nil ? nil : record!.value)
func optionalChainedPromotion(_ record: OptionalRecord?) -> Int?? { record?.value }

//@ verify
//@ requires value > 0
//@ ensures \result == 0
func optionalRequiredIndex(_ value: Int) -> Int { 0 }

//@ verify
//@ ensures \result == 7
func optionalLazyFallbackCall() -> Int {
  let value: Int? = 7
  return value ?? optionalRequiredIndex(0)
}

//@ verify
//@ ensures \result == nil
func optionalLazyIndexCall() -> Int? {
  let values: [Int]? = nil
  return values?[optionalRequiredIndex(0)]
}

//@ verify
//@ pure
//@ ensures \result == (input ?? 0)
func optionalPureSwitch(_ input: Int?) -> Int {
  switch input { case let value?: return value; case nil: return 0 }
}

//@ verify
//@ pure
//@ ensures \result == (input == nil ? 7 : 0)
func optionalPureBinding(_ input: Int?) -> Int {
  var result = 7
  if var value = input { value = 0; result = value }
  return result
}

//@ verify
//@ ensures \result == 7
func optionalInputSnapshot(_ input: Int?) -> Int {
  var current = input
  if var value = current {
    current = nil
    value = 7
    //@ assert current == nil
    return value
  }
  return 7
}
