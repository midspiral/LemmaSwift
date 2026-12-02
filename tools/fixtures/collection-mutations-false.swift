struct MiniSet<Element> where Element: Hashable {
  var seen: Set<Element>

  //@ verify
  //@ requires seen.count < 1000
  //@ ensures \result == true
  mutating func insertAlwaysNew(_ element: Element) -> Bool {
    return seen.insert(element).inserted
  }
}
