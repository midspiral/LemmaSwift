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
    case .void, .boolean, .boundedInteger, .string, .character:
      []
    }
  }
}

extension Array where Element == VerificationExpression {
  fileprivate var calledSymbolIDs: Set<String> {
    reduce(into: Set<String>()) { $0.formUnion($1.calledSymbolIDs) }
  }
}

extension VerificationExpression {
  fileprivate var calledSymbolIDs: Set<String> {
    switch kind {
    case .booleanLiteral, .integerLiteral, .nilLiteral, .variable, .result, .stringLiteral,
      .characterLiteral:
      []
    case .sequenceLiteral(let values), .setLiteral(let values), .constructor(_, let values),
      .text(_, let values):
      values.calledSymbolIDs
    case .unary(_, let value), .sequenceCount(let value), .dictionaryKeys(let value),
      .fieldAccess(let value, _), .enumRawValue(let value, _),
      .rawEnumInitialization(let value, _):
      value.calledSymbolIDs
    case .binary(_, let left, let right, _, _), .subscriptAccess(let left, let right),
      .collectionContains(let left, let right):
      left.calledSymbolIDs.union(right.calledSymbolIDs)
    case .conditional(let condition, let thenValue, let elseValue):
      condition.calledSymbolIDs.union(thenValue.calledSymbolIDs).union(elseValue.calledSymbolIDs)
    case .call(let symbolID, _, let arguments):
      arguments.calledSymbolIDs.union([symbolID])
    case .quantifier(_, _, _, let body):
      body.calledSymbolIDs
    case .sequenceQuantifier(_, let sequence, _, let body):
      sequence.calledSymbolIDs.union(body.calledSymbolIDs)
    case .dictionaryLiteral(let entries):
      entries.reduce(into: Set<String>()) {
        $0.formUnion($1.key.calledSymbolIDs)
        $0.formUnion($1.value.calledSymbolIDs)
      }
    case .dictionaryLookup(let dictionary, let key, let fallback):
      dictionary.calledSymbolIDs.union(key.calledSymbolIDs)
        .union(fallback?.calledSymbolIDs ?? [])
    }
  }

  fileprivate var allTypes: [VerificationType] {
    var result = [type]
    switch kind {
    case .booleanLiteral, .integerLiteral, .nilLiteral, .variable, .result, .stringLiteral,
      .characterLiteral:
      break
    case .sequenceLiteral(let values), .setLiteral(let values), .constructor(_, let values),
      .text(_, let values):
      result += values.flatMap(\.allTypes)
    case .unary(_, let value), .sequenceCount(let value), .dictionaryKeys(let value),
      .fieldAccess(let value, _), .enumRawValue(let value, _),
      .rawEnumInitialization(let value, _):
      result += value.allTypes
    case .binary(_, let left, let right, _, _), .subscriptAccess(let left, let right),
      .collectionContains(let left, let right):
      result += left.allTypes + right.allTypes
    case .conditional(let condition, let thenValue, let elseValue):
      result += condition.allTypes + thenValue.allTypes + elseValue.allTypes
    case .call(_, _, let arguments):
      result += arguments.flatMap(\.allTypes)
    case .quantifier(_, _, _, let body):
      result += body.allTypes
    case .sequenceQuantifier(_, let sequence, _, let body):
      result += sequence.allTypes + body.allTypes
    case .dictionaryLiteral(let entries):
      result += entries.flatMap { $0.key.allTypes + $0.value.allTypes }
    case .dictionaryLookup(let dictionary, let key, let fallback):
      result += dictionary.allTypes + key.allTypes + (fallback?.allTypes ?? [])
    }
    return result
  }
}

extension VerificationStatement {
  fileprivate var allTypes: [VerificationType] {
    switch self {
    case .local(_, let type, _, _, let initializer, _): [type] + initializer.allTypes
    case .assignment(_, let value, _), .sequenceAppend(_, let value, _): value.allTypes
    case .proofStep(_, let claim, _): claim.allTypes
    case .countedLoop(
      _, let indexType, let lower, let upper, _, let element, let invariants, let body, _
    ):
      [indexType] + lower.allTypes + upper.allTypes + (element?.sequence.allTypes ?? [])
        + invariants.flatMap(\.allTypes) + body.flatMap(\.allTypes)
    case .repeatLoop(let body, let condition, let invariants, let decreases, _):
      body.flatMap(\.allTypes) + condition.allTypes + invariants.flatMap(\.allTypes)
        + decreases.allTypes
    case .match(let subject, let arms, _):
      subject.allTypes + arms.flatMap { $0.body.flatMap(\.allTypes) }
    case .unreachableThrow, .reveal:
      []
    case .havoc(_, let type, _, _):
      [type]
    case .ghostBinding(_, let type, _, let initializer, _):
      [type] + initializer.allTypes
    case .ghostAssignment(_, let value, _):
      value.allTypes
    case .lemmaCall(_, let arguments, _):
      arguments.flatMap(\.allTypes)
    case .whileLoop(let condition, let invariants, let decreases, let body, _):
      condition.allTypes + invariants.flatMap(\.allTypes) + (decreases?.allTypes ?? [])
        + body.flatMap(\.allTypes)
    case .ifElse(let condition, let thenBody, let elseBody, _):
      condition.allTypes + thenBody.flatMap(\.allTypes) + elseBody.flatMap(\.allTypes)
    case .return(let value, _):
      value?.allTypes ?? []
    case .expression(let expression):
      expression.allTypes
    }
  }
}
