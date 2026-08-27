// Computes source-artifact dependencies from the whole Verification IR. Strongly connected
// components are collapsed before reachability, so mutually recursive functions are one stable
// dependency unit rather than a recursive hash computation.

import LemmaSwiftCompiler

struct DafnyDependencyGraph {
  private let nodes: [String: DafnyDeclarationDependency]
  private let componentOf: [String: Int]
  private let componentNodes: [[String]]
  private let componentEdges: [Int: Set<Int>]

  init(module: VerificationModule) {
    let datatypeIDs = Dictionary(
      module.datatypes.map { ($0.qualifiedName, $0.symbolID) },
      uniquingKeysWith: { first, _ in first }
    )
    var nodes: [String: DafnyDeclarationDependency] = [:]
    var direct: [String: Set<String>] = [:]

    for declaration in module.declarations {
      switch declaration {
      case .datatype(let datatype):
        nodes[datatype.symbolID] = DafnyDeclarationDependency(
          symbolID: datatype.symbolID,
          sourcePath: datatype.span.file,
          kind: .datatype
        )
        let components = datatype.fields + datatype.enumCases.flatMap(\.parameters)
        direct[datatype.symbolID] = components.reduce(into: Set<String>()) {
          $0.formUnion($1.type.referencedDatatypeIDs(using: datatypeIDs))
        }

      case .function(let function):
        nodes[function.symbolID] = DafnyDeclarationDependency(
          symbolID: function.symbolID,
          sourcePath: function.sourcePath,
          kind: function.isTrusted ? .trustedCallable : .verifiedCallable
        )
        direct[function.symbolID] = function.referencedCallableSymbolIDs
          .union(function.referencedDatatypeIDs(using: datatypeIDs))
      }
    }

    // An IR reference outside the module is a backend error elsewhere. Keeping only known nodes
    // here prevents a malformed edge from manufacturing a dependency identity with no owner.
    let known = Set(nodes.keys)
    direct = direct.mapValues { $0.intersection(known) }

    var componentFinder = StronglyConnectedComponents(edges: direct)
    let components = componentFinder.compute()
    var componentOf: [String: Int] = [:]
    for (index, component) in components.enumerated() {
      for symbolID in component { componentOf[symbolID] = index }
    }
    var componentEdges: [Int: Set<Int>] = [:]
    for (symbolID, targets) in direct {
      guard let sourceComponent = componentOf[symbolID] else { continue }
      for target in targets {
        guard let targetComponent = componentOf[target], targetComponent != sourceComponent
        else { continue }
        componentEdges[sourceComponent, default: []].insert(targetComponent)
      }
    }

    self.nodes = nodes
    self.componentOf = componentOf
    self.componentNodes = components
    self.componentEdges = componentEdges
  }

  func dependencies(forOwnedSymbols roots: [String]) -> [DafnyDeclarationDependency] {
    var pending = roots.compactMap { componentOf[$0] }
    var reached = Set<Int>()
    while let component = pending.popLast() {
      guard reached.insert(component).inserted else { continue }
      pending.append(contentsOf: componentEdges[component] ?? [])
    }
    return
      reached
      .flatMap { componentNodes[$0] }
      .compactMap { nodes[$0] }
      .sorted {
        if $0.sourcePath != $1.sourcePath { return $0.sourcePath < $1.sourcePath }
        if $0.symbolID != $1.symbolID { return $0.symbolID < $1.symbolID }
        return $0.kind.rawValue < $1.kind.rawValue
      }
  }
}

private struct StronglyConnectedComponents {
  let edges: [String: Set<String>]
  private var nextIndex = 0
  private var indices: [String: Int] = [:]
  private var lowLinks: [String: Int] = [:]
  private var stack: [String] = []
  private var onStack = Set<String>()
  private var components: [[String]] = []

  init(edges: [String: Set<String>]) {
    self.edges = edges
  }

  mutating func compute() -> [[String]] {
    for symbolID in edges.keys.sorted() where indices[symbolID] == nil {
      connect(symbolID)
    }
    return components
  }

  private mutating func connect(_ symbolID: String) {
    let index = nextIndex
    nextIndex += 1
    indices[symbolID] = index
    lowLinks[symbolID] = index
    stack.append(symbolID)
    onStack.insert(symbolID)

    for target in (edges[symbolID] ?? []).sorted() {
      if indices[target] == nil {
        connect(target)
        lowLinks[symbolID] = min(lowLinks[symbolID] ?? index, lowLinks[target] ?? index)
      } else if onStack.contains(target) {
        lowLinks[symbolID] = min(lowLinks[symbolID] ?? index, indices[target] ?? index)
      }
    }

    guard lowLinks[symbolID] == indices[symbolID] else { return }
    var component: [String] = []
    while let member = stack.popLast() {
      onStack.remove(member)
      component.append(member)
      if member == symbolID { break }
    }
    components.append(component.sorted())
  }
}

extension VerificationFunction {
  fileprivate var referencedCallableSymbolIDs: Set<String> {
    body.calledSymbolIDs
      .union(contract.requires.calledSymbolIDs)
      .union(contract.ensures.calledSymbolIDs)
      .union(contract.decreases?.calledSymbolIDs ?? [])
  }

  fileprivate func referencedDatatypeIDs(using names: [String: String]) -> Set<String> {
    var types = parameters.map(\.type) + [returnType]
    types += contract.requires.flatMap(\.allTypes)
    types += contract.ensures.flatMap(\.allTypes)
    if let decreases = contract.decreases { types += decreases.allTypes }
    types += body.flatMap(\.allTypes)
    return types.reduce(into: Set<String>()) {
      $0.formUnion($1.referencedDatatypeIDs(using: names))
    }
  }
}

extension VerificationType {
  fileprivate func referencedDatatypeIDs(using names: [String: String]) -> Set<String> {
    switch self {
    case .named(let name): names[name].map { [$0] } ?? []
    case .optional(let wrapped), .sequence(let wrapped), .set(let wrapped):
      wrapped.referencedDatatypeIDs(using: names)
    case .dictionary(let key, let value):
      key.referencedDatatypeIDs(using: names).union(value.referencedDatatypeIDs(using: names))
    case .void, .boolean, .boundedInteger, .genericParameter, .string, .character:
      []
    }
  }
}
