struct UniqueList<Element> where Element: Hashable {
  var ordered: [Element] = []
  var seen: Set<Element> = []

  //@ verify
  //@ requires Set(members).count < 100
  //@ ensures \result.ordered.count == \result.seen.count
  //@ ensures Set(\result.ordered) == \result.seen
  init(_ members: [Element]) {
    seen = []
    ordered = []
    //@ invariant ordered.count == seen.count
    //@ invariant Set(ordered) == seen
    //@ invariant seen.subtracting(Set(members)).isEmpty
    for element in members {
      append(element)
    }
  }

  //@ verify
  //@ requires ordered.count == seen.count
  //@ requires Set(ordered) == seen
  //@ requires ordered.count < 100
  //@ ensures ordered.count == seen.count
  //@ ensures Set(ordered) == seen
  //@ ensures seen == \old(seen).union([element])
  //@ ensures ordered.count <= \old(ordered).count + 1
  @discardableResult
  mutating func append(_ element: Element) -> (Bool, Element) {
    let (inserted, after) = seen.insert(element)
    if inserted {
      ordered.append(element)
    }
    return (inserted, after)
  }
}

struct PositiveBox {
  let value: Int

  init(value: Int) {
    self.value = value
  }

  //@ verify
  //@ ensures value > 0 ==> (\result != nil && \result!.value == value)
  //@ ensures value <= 0 ==> \result == nil
  init?(positive value: Int) {
    self.value = value
    if value <= 0 {
      return nil
    }
  }

  //@ verify
  //@ requires n >= 0 && n < 100
  //@ ensures \result.value == n + 1
  init(incremented n: Int) {
    self.init(value: n + 1)
  }

  //@ verify
  //@ requires n >= 0 && n < 100
  //@ ensures \result.value == (enabled ? n + 1 : 1)
  init(enabled: Bool, base n: Int) {
    assert(n >= 0)
    let adjusted = enabled ? n + 1 : 1
    self.init(value: adjusted)
  }

  //@ verify
  //@ requires n >= 0 && n < 100
  //@ ensures \result.value == n + 1
  static func makeViaLeadingDot(_ n: Int) -> Self {
    return .init(enabled: true, base: n)
  }
}

//@ verify
//@ requires n >= 0 && n < 100
//@ ensures \result == n + 1
func makeIncremented(_ n: Int) -> Int {
  let box = PositiveBox(incremented: n)
  return box.value
}
