// Comprehensive positive verification fixture for the principled Value-Semantics Core.

enum Priority: String, Equatable, Hashable {
  case low
  case high
}

struct TaskItem: Equatable, Hashable {
  let id: Int
  var priority: Priority
  var tags: Set<String>
}

struct Box<T: Equatable>: Equatable {
  var value: T
}

//@ extern
//@ pure
//@ requires n >= 0
//@ ensures \result >= n
func trustedNextId(_ n: Int) -> Int {
  return n + 1
}

extension TaskItem {
  //@ verify
  //@ pure
  var isUrgent: Bool {
    return priority == .high
  }

  //@ verify
  //@ ensures self.priority == p
  mutating func reprioritize(to p: Priority) {
    self.priority = p
  }
}

//@ verify
//@ pure
//@ ensures \result.priority == .high
func promote(_ item: TaskItem) -> TaskItem {
  var copy = item
  copy.priority = .high
  return copy
}

//@ verify
//@ requires -1000000 <= a && a <= 1000000 && -1000000 <= b && b <= 1000000
//@ ensures \result.0 == a + b && \result.1 == a - b
func sumAndDiff(_ a: Int, _ b: Int) -> (Int, Int) {
  return (a + b, a - b)
}

//@ verify
//@ pure
//@ ensures \result.count == items.count
func extractIds(_ items: [TaskItem]) -> [Int] {
  return items.map { $0.id }
}

//@ verify
//@ pure
//@ ensures \result.count <= items.count
func urgentOnly(_ items: [TaskItem]) -> [TaskItem] {
  return items.filter { $0.isUrgent }
}

//@ verify
//@ ensures \result >= 0
func countPositive(_ xs: [Int]) -> Int {
  var total = 0
  //@ ghost let steps = 0
  for i in 0..<xs.count {
    //@ invariant 0 <= total && total <= i
    //@ invariant steps == i
    if xs[i] > 0 {
      total += 1
    }
    //@ ghost steps = steps + 1
  }
  return total
}

//@ verify
//@ pure
//@ requires a.count + b.count <= 1000000
//@ ensures perm(\result, a + b)
func concatPreservesPerm(_ a: [Int], _ b: [Int]) -> [Int] {
  return a + b
}

//@ verify
//@ requires initial.count < 1000000
//@ ensures \result.contains("verified")
func addVerifiedTag(_ initial: Set<String>) -> Set<String> {
  var s = initial
  s.insert("verified")
  return s
}

//@ verify
//@ requires initial.count < 1000000
//@ ensures \result["k"] == 42
func putFortyTwo(_ initial: [String: Int]) -> [String: Int] {
  var m = initial
  m["k"] = 42
  return m
}

//@ verify
//@ requires n >= 0
//@ ensures \result >= n
func allocateId(_ n: Int) -> Int {
  return trustedNextId(n)
}

//@ verify
//@ pure
//@ ensures \result.value == v
func wrapBox<T: Equatable>(_ v: T) -> Box<T> {
  return Box(value: v)
}

//@ verify
//@ pure
//@ requires -1000000 <= x && x <= 1000000
//@ ensures \result >= x
func definiteInitLet(_ x: Int, _ floor: Int?) -> Int {
  let chosen: Int
  if let f = floor {
    chosen = x < f ? f : x
  } else {
    chosen = x
  }
  return chosen
}

//@ verify
//@ pure
//@ ensures \result.count <= ids.count
func filterPositiveLookup(_ ids: [Int], _ table: [Int: Int]) -> [Int] {
  ids.filter { id in
    if let v = table[id] {
      return v > 0
    } else {
      return false
    }
  }
}

//@ verify
//@ pure
//@ requires xs.allSatisfy { -1000000 <= $0 && $0 <= 1000000 }
//@ ensures \result.count == xs.count
func pureMapIncrement(_ xs: [Int]) -> [Int] {
  xs.map { $0 + 1 }
}

struct TaggedBag<K: Hashable>: Equatable {
  let entries: [K: Int]
  let keys: Set<K>

  //@ verify
  //@ pure
  static var empty: TaggedBag<K> {
    TaggedBag(entries: [:], keys: [])
  }

  //@ verify
  //@ pure
  //@ requires entries.count + other.entries.count <= 1000000
  //@ requires keys.count + other.keys.count <= 1000000
  func merge(with other: TaggedBag<K>) -> TaggedBag<K> {
    TaggedBag(
      entries: entries.merging(other.entries) { a, b in a >= b ? a : b },
      keys: keys.union(other.keys)
    )
  }
}

extension TaggedBag: Codable where K: Codable {}

//@ verify
//@ pure
//@ requires a.count + b.count <= 1000000
//@ ensures \result.keys.contains(k) <==> (a.keys.contains(k) || b.keys.contains(k))
func mergeMaxCounts(_ a: [Int: Int], _ b: [Int: Int], _ k: Int) -> [Int: Int] {
  a.merging(b) { $0 >= $1 ? $0 : $1 }
}

struct SpanRecord: Equatable {
  let length: Int
}

enum TokenTree: Equatable {
  case none
  case single(Int)
  case pair(Int, Int)
}

//@ verify
//@ pure
//@ requires span.length >= 0 && values.length >= 0
//@ ensures \result == span.length + values.count
//@ requires span.length <= 1000000 && values.count <= 1000000
func spanPlusArrayLength(_ span: SpanRecord, _ values: [Int]) -> Int {
  span.length + values.count
}

//@ verify
//@ pure
//@ requires -1000000 <= a && a <= 1000000 && -1000000 <= b && b <= 1000000
//@ ensures \result == a + b
func destructurePairSum(_ a: Int, _ b: Int) -> Int {
  let (x, y) = (a, b)
  let (_, z) = (x, y)
  return x + z
}

//@ verify
//@ pure
func isNonEmptyToken(_ t: TokenTree) -> Bool {
  switch t {
  case .none:
    return false
  case .single(_), .pair(_, _):
    return true
  }
}

//@ verify
//@ pure
//@ requires s.count < 1000000
//@ ensures \result.contains(x)
func unionArrayLiteral(_ s: Set<Int>, _ x: Int) -> Set<Int> {
  s.union([x])
}

//@ verify
//@ pure
//@ ensures forall(i: int, 0 <= i && i < xs.count && xs[i] > 0 ==> \result.contains(xs[i]))
func filterPositivesComplete(_ xs: [Int]) -> [Int] {
  xs.filter { $0 > 0 }
}
