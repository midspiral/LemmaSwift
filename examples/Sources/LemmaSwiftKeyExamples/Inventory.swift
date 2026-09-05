// A local struct as a dictionary key. Swift keys on the synthesized Hashable, which is
// structural, and so is Dafny's map: two equal SKUs are one key, and a second write replaces
// the first. The conformance is admitted from the declaration boundary — no `==`, no
// `hash(into:)`, no attribute, no foreign import — the way generic declarations are.

public struct Sku: Hashable, Sendable {
  public let vendor: Int
  public let item: Int
}

//@ verify
//@ ensures \result.count == 1
//@ ensures \result[Sku(1, 7)] == 3
public func restocked() -> [Sku: Int] {
  var stock: [Sku: Int] = [:]
  stock[Sku(vendor: 1, item: 7)] = 1
  stock[Sku(vendor: 1, item: 7)] = 3
  return stock
}
