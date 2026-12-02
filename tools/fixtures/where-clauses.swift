struct KeyedBag<Element> where Element: Hashable {
  var items: [Element]
  var seen: Set<Element>

  //@ verify
  //@ pure
  //@ ensures \result == seen.contains(element)
  func has(_ element: Element) -> Bool {
    return seen.contains(element)
  }

  //@ verify
  //@ pure
  //@ ensures \result == (items.count > 0 && items[0] == element)
  func startsWith(_ element: Element) -> Bool {
    if items.isEmpty {
      return false
    }
    return items[0] == element
  }
}

enum Tagged<Value>: Equatable where Value: Equatable {
  case none
  case some(Value)

  //@ verify
  //@ pure
  //@ ensures \result == (self == .some(expected))
  func matches(_ expected: Value) -> Bool {
    switch self {
    case .none:
      return false
    case .some(let v):
      return v == expected
    }
  }
}

//@ verify
//@ pure
//@ ensures \result == (a == b)
func sameValue<T>(_ a: T, _ b: T) -> Bool where T: Equatable {
  return a == b
}
