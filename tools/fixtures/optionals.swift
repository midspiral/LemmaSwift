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
