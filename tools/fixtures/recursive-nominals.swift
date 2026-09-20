// Whole-enum indirection: constructors and matching keep Swift value semantics.
indirect enum Peano {
  case zero
  case successor(Peano)
}

//@ verify
//@ pure
func isZero(_ value: Peano) -> Bool {
  switch value {
  case .zero: return true
  case .successor: return false
  }
}

//@ verify
//@ ensures isZero(\result)
func zero() -> Peano { .zero }

//@ verify
//@ ensures !isZero(\result)
func successor(_ value: Peano) -> Peano { .successor(value) }

//@ verify
//@ ensures isZero(\result) == isZero(value)
func unwrapSuccessor(_ value: Peano) -> Peano {
  let wrapped = Peano.successor(value)
  switch wrapped {
  case .zero: return .successor(.zero)
  case .successor(let previous): return previous
  }
}

// Dafny infers structural descent; there is no hand-written termination axiom.
//@ verify
//@ ensures isZero(\result)
func eraseSuccessors(_ value: Peano) -> Peano {
  switch value {
  case .zero: return .zero
  case .successor(let previous): return eraseSuccessors(previous)
  }
}

// Case-level indirection and a product containing a recursive payload.
enum IntChain {
  case end
  indirect case link(value: Int, next: IntChain)
}

//@ verify
//@ pure
func firstValue(_ chain: IntChain) -> Int {
  switch chain {
  case .end: return 0
  case .link(let value, _): return value
  }
}

//@ verify
//@ ensures firstValue(\result) == value
func prepend(_ value: Int, _ rest: IntChain) -> IntChain {
  .link(value: value, next: rest)
}

// Array storage supplies indirection and a finite empty value without `indirect`.
struct ValueTree {
  let value: Int
  let children: [ValueTree]
}

//@ verify
//@ ensures \result.value == value
//@ ensures \result.children.count == 0
func leaf(_ value: Int) -> ValueTree { ValueTree(value: value, children: []) }

//@ verify
//@ ensures \result.children.count == 1
//@ ensures \result.children[0].value == child.value
func parent(_ child: ValueTree) -> ValueTree {
  ValueTree(value: 0, children: [child])
}

//@ verify
//@ ensures \result == original.value
func recursiveCopy(_ original: ValueTree, _ replacement: Int) -> Int {
  var copy = original
  copy = ValueTree(value: replacement, children: original.children)
  //@ assert copy.value == replacement
  //@ assert copy.children.count == original.children.count
  return original.value
}

enum Forest {
  case children([Forest])
}

//@ verify
//@ pure
func childCount(_ forest: Forest) -> Int {
  switch forest { case .children(let values): return values.count }
}

//@ verify
//@ ensures childCount(\result) == 0
func emptyForest() -> Forest { .children([]) }

// Mutual recursion across a record and an enum; the end case grounds the cycle.
struct Link {
  let value: Int
  let tail: Links
}

enum Links {
  case end
  indirect case next(Link)
}

//@ verify
//@ pure
func linkValue(_ links: Links) -> Int {
  switch links {
  case .end: return 0
  case .next(let link): return link.value
  }
}

//@ verify
//@ ensures linkValue(\result) == value
func link(_ value: Int, _ tail: Links) -> Links {
  .next(Link(value: value, tail: tail))
}
