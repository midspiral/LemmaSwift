public struct Counter {
  @usableFromInline
  var items: [Int] = []

  //@ verify
  //@ requires self.items.count < Int.max
  //@ ensures self.items.count == \old(self.items.count) + 1
  @inlinable
  public mutating func push(_ x: Int) {
    self.items.append(x)
  }
}

extension Counter {
  private enum Bucket {
    case empty
    case one(Int)
    case many([Int])

    //@ verify
    //@ requires switch self { case .empty: true case .one(_): true case .many(let xs): xs.count >= 1 && xs.count < Int.max }
    //@ ensures switch self { case .empty: false case .one(_): true case .many(let xs): xs.count >= 2 }
    mutating func add(_ x: Int) {
      switch self {
      case .empty:
        self = .one(x)
      case .one(let a):
        self = .many([a, x])
      case .many(var xs):
        xs.append(x)
        self = .many(xs)
      }
    }
  }
}
