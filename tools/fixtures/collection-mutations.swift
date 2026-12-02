struct MiniOrderedSet<Element> where Element: Hashable {
  var orderedMembers: [Element]
  var unorderedMembers: Set<Element>

  //@ verify
  //@ requires orderedMembers.count == unorderedMembers.count
  //@ requires Set(orderedMembers) == unorderedMembers
  //@ requires orderedMembers.count < 1000
  //@ ensures unorderedMembers == \old(unorderedMembers).union([element])
  //@ ensures \result.0 == !\old(unorderedMembers).contains(element)
  //@ ensures \result.1 == element
  //@ ensures \old(unorderedMembers).contains(element) ==> orderedMembers == \old(orderedMembers)
  //@ ensures !\old(unorderedMembers).contains(element) ==> orderedMembers == \old(orderedMembers) + [element]
  @discardableResult
  mutating func append(_ element: Element) -> (Bool, Element) {
    let (wasInserted, elementAfterInsert) = unorderedMembers.insert(element)
    if wasInserted {
      orderedMembers.append(element)
    }
    return (wasInserted, elementAfterInsert)
  }

  //@ verify
  //@ requires orderedMembers.count < 1000
  //@ requires unorderedMembers.count < 1000
  //@ ensures unorderedMembers == \old(unorderedMembers).union([element])
  //@ ensures !\old(unorderedMembers).contains(element) ==> orderedMembers == \old(orderedMembers) + [element]
  //@ ensures \old(unorderedMembers).contains(element) ==> orderedMembers == \old(orderedMembers)
  mutating func pushUnique(_ element: Element) {
    guard unorderedMembers.insert(element).inserted else {
      return
    }
    orderedMembers.append(element)
  }

  //@ verify
  //@ ensures unorderedMembers == \old(unorderedMembers).subtracting([element])
  //@ ensures \old(unorderedMembers).contains(element) ==> !orderedMembers.contains(element)
  //@ ensures !\old(unorderedMembers).contains(element) ==> orderedMembers == \old(orderedMembers)
  mutating func remove(_ element: Element) {
    if let removedMember = unorderedMembers.remove(element) {
      orderedMembers.removeAll(where: { $0 == removedMember })
    }
  }

  //@ verify
  //@ ensures orderedMembers.isEmpty && unorderedMembers.isEmpty
  mutating func clear() {
    orderedMembers.removeAll()
    unorderedMembers.removeAll()
  }
}

struct MiniMap {
  var entries: [Int: Int]

  //@ verify
  //@ requires entries.count < 1000
  //@ ensures \result == \old(entries)[key]
  //@ ensures entries[key] == value
  mutating func put(_ key: Int, _ value: Int) -> Int? {
    return entries.updateValue(value, forKey: key)
  }

  //@ verify
  //@ ensures \result == \old(entries)[key]
  //@ ensures entries[key] == nil
  mutating func take(_ key: Int) -> Int? {
    return entries.removeValue(forKey: key)
  }

  //@ verify
  //@ requires entries.count < 1000
  //@ ensures entries[key] == value
  mutating func setDirect(_ key: Int, _ value: Int) {
    entries[key] = value
  }
}

//@ verify
//@ ensures \result == 0
func emptyShorthandCollections() -> Int {
  let xs = [Int]()
  let dict = [Int: Int]()
  return xs.count + dict.count
}
