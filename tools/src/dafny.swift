import Foundation

struct DafnyOptions {
  var integerModel: VerificationIntegerModel = .swiftChecked
  var names: [String: String] = [:]
  var logicalBodies: [String: String] = [:]
  var extraDeclarations = ""
  var includeSupport = true
  var functions: [VerificationFunction] = []
  var datatypes: [VerificationDatatype] = []
  var textProfile = "asciiNoCR"
  var textLiterals: [String] = []
}

struct DafnyContext {
  var options: DafnyOptions
  var names: DafnyNameAllocator
  var result = "res"
  var substitutions: [String: String] = [:]
  var checked: Bool { options.integerModel == .swiftChecked }

  init(options: DafnyOptions, names: DafnyNameAllocator? = nil) {
    self.options = options
    self.names = names ?? dafnyGlobalNames(options.functions, options: options)
  }

  func variable(_ id: String) -> String {
    if let replacement = substitutions[id] { return replacement }
    return id == "result" ? result : names.name(.declaration(id))
  }

  func callable(_ id: String) -> String { names.name(.declaration(id)) }
  func isPure(_ id: String) -> Bool { options.functions.contains { $0.id == id && $0.isPure } }
  func datatype(_ id: String) -> String { names.name(.declaration(id)) }
  func constructor(_ id: String) -> String {
    if id == "optional.some" { return "Some" }
    if id == "optional.none" { return "None" }
    return names.name(.declaration(id))
  }

  func type(_ type: VerificationType) -> String {
    switch type {
    case .int: checked ? "SwiftInt" : "int"
    case .natural: "nat"
    case .bool: "bool"
    case .uint8: checked ? "SwiftUInt8" : "int"
    case .text: "SwiftText"
    case .character: "SwiftCharacter"
    case .optional(let value): "Option<\(self.type(value))>"
    case .set(let element): "\(checked ? "SwiftSet" : "set")<\(self.type(element))>"
    case .dictionary(let key, let value): "\(checked ? "SwiftMap" : "map")<\(self.type(key)), \(self.type(value))>"
    case .nominal(let id): datatype(id)
    case .parameter(let name): names.name(.typeParameter(name))
    case .sequence(let element): "\(checked ? "SwiftArray" : "seq")<\(self.type(element))>"
    }
  }

  func validity(_ value: String, type: VerificationType) -> String? {
    if type == .text || type == .character {
      return dafnyTextValidity(value, isCharacter: type == .character, profile: options.textProfile)
    }
    guard checked else { return nil }
    switch type {
    case .int, .natural: return "(\(swiftIntMinimum) <= \(value) <= \(swiftIntMaximum))"
    case .uint8: return "(0 <= \(value) <= 255)"
    case .bool, .parameter: return nil
    case .text, .character, .optional, .nominal: return nil
    case .set, .dictionary: return "(|\(value)| <= \(swiftIntMaximum))"
    case .sequence(let element):
      let length = "(|\(value)| <= \(swiftIntMaximum))"
      var scope = self
      let index = scope.fresh("i")
      guard let domain = scope.validity("\(value)[\(index)]", type: element) else { return length }
      return "(\(length) && (forall \(index): int :: 0 <= \(index) < |\(value)| ==> \(domain)))"
    }
  }

  mutating func fresh(_ prefix: String = "tmp") -> String { names.fresh(prefix) }

  mutating func prepare(_ function: VerificationFunction) {
    for generic in function.generics { names.allocate(.typeParameter(generic), preferred: generic) }
    for parameter in function.parameters { bind(parameter.id) }
    bind(function.body)
    result = fresh("res")
  }

  private mutating func bind(_ id: String) {
    names.allocate(.declaration(id), preferred: options.names[id] ?? "v")
  }

  // Allocate in IR declaration order, never dictionary/USR order: local USRs
  // can contain a fresh temporary checking path. Reserve nested bindings too.
  private mutating func bind(_ body: [VerificationStatement]) {
    for statement in body {
      switch statement {
      case .bind(let id, _, _), .refinedBind(let id, _, _): bind(id)
      case .branch(_, let yes, let no): bind(yes); bind(no)
      case .matched(let match):
        for arm in match.cases {
          for binding in arm.bindings.compactMap({ $0 }) { bind(binding.id) }
          bind(arm.body)
        }
      case .optionalMatch(let match):
        if let binding = match.binding { bind(binding.id) }
        bind(match.present); bind(match.absent)
      case .loop(_, _, _, let body): bind(body)
      case .forRange(let id, _, _, _, _, let body), .forSequence(let id, _, _, _, let body):
        bind(id); bind(body)
      default: break
      }
    }
  }
}

// Generated companions and generic parameters cannot alias a source identity.
enum DafnyNameID: Hashable {
  case declaration(String), typeParameter(String), pure(String), ensures(String)
}

struct DafnyNameAllocator {
  private var assigned: [DafnyNameID: String] = [:]
  private var occupied = dafnyKeywords
  private var counter = 0

  @discardableResult
  mutating func allocate(_ id: DafnyNameID, preferred: String) -> String {
    if let existing = assigned[id] { return existing }
    let base = dafnySourceName(preferred)
    let name = occupied.insert(base).inserted ? base : fresh(base)
    assigned[id] = name
    return name
  }

  // One counter for every generated name in this scope, regardless of prefix.
  // Checking the whole occupied set also catches authored names such as tmp0.
  mutating func fresh(_ prefix: String = "tmp") -> String {
    let base = dafnySourceName(prefix)
    while true {
      let candidate = "\(base)\(counter)"
      counter += 1
      if occupied.insert(candidate).inserted { return candidate }
    }
  }

  func name(_ id: DafnyNameID) -> String {
    guard let name = assigned[id] else { preconditionFailure("Unallocated Dafny identity: \(id)") }
    return name
  }
}

func dafnyGlobalNames(_ functions: [VerificationFunction], options: DafnyOptions) -> DafnyNameAllocator {
  var names = DafnyNameAllocator()
  for shape in options.datatypes {
    names.allocate(.declaration(shape.id), preferred: options.names[shape.id] ?? shape.name)
    for constructor in shape.constructors {
      names.allocate(.declaration(constructor.id), preferred: options.names[constructor.id] ?? constructor.name)
      for field in constructor.fields {
        names.allocate(.declaration(field.id), preferred: options.names[field.id] ?? "field")
      }
    }
  }
  for function in functions {
    names.allocate(.declaration(function.id), preferred: options.names[function.id] ?? function.sourceName)
  }
  for function in functions where function.isPure {
    let name = names.name(.declaration(function.id))
    names.allocate(.pure(function.id), preferred: name + "_pure")
    names.allocate(.ensures(function.id), preferred: name + "_ensures")
  }
  return names
}

private let dafnyKeywords: Set<String> = [
  "abstract", "as", "assert", "assume", "bool", "break", "by", "calc", "case", "char",
  "class", "const", "constructor", "continue", "datatype", "decreases", "else", "ensures",
  "exists", "export", "extends", "false", "forall", "for", "fresh", "function", "ghost",
  "if", "import", "in", "include", "int", "invariant", "is", "iterator", "label", "lemma",
  "map", "match", "method", "modifies", "module", "multiset", "nat", "new", "newtype", "null",
  "object", "old", "opaque", "predicate", "print", "reads", "real", "refines", "requires",
  "return", "returns", "reveal", "seq", "set", "static", "string", "then", "this", "to",
  "trait", "true", "twostate", "type", "unchanged", "var", "while", "witness", "yield",
  "SwiftInt", "SwiftArray", "InInt64", "AsInt64", "JSTruncDiv", "JSRem", "AddInt64",
  "SubtractInt64", "MultiplyInt64", "DivideInt64", "RemainderInt64", "NegateInt64",
  "SwiftSet", "SwiftMap", "SwiftUInt8", "Option", "Some", "None", "MapAddUnique",
  "AsUInt8", "AddUInt8", "SubtractUInt8", "MultiplyUInt8", "IsASCII", "IsASCIIWithoutCR",
  "UTF8ScalarLength", "UTF8Length", "UTF8LengthAdditive", "NFC", "IsNFC", "NFCConcatCongruence",
  "ConcatString", "SwiftText", "SwiftCharacter", "IsDecimalText", "DigitChar", "NatToString",
  "IntToString", "BoolToString", "Flatten", "FlattenLengthBound", "IsCluster", "Clusters",
  "GraphemeCount", "HasPrefix", "HasSuffix", "ClustersOfPrefix", "ClustersOfSuffix", "MinInt",
  "PrefixClusters", "DropFirstClusters", "DropLastClusters", "FirstCluster", "LastCluster",
  "ContainsIn", "ContainsInIff", "ContainsCluster", "TextSequenceContains",
  "CollectionQueryReady", "CollectionQueryTotalReady", "CollectionQueryCallbackFacts",
  "CollectionContains", "CollectionAllSatisfy", "CollectionFirstIndex",
  "CollectionEagerReady", "CollectionEagerTotalReady", "CollectionMap", "CollectionFilter",
  "CollectionFilterFacts", "CollectionReduceCallbackFacts", "CollectionReduceReady", "CollectionReduceTotalReady", "CollectionReduce",
]

func dafnySourceName(_ source: String) -> String {
  guard !source.isEmpty, source.utf8.allSatisfy({
    (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95
  }) else { return "v" }
  if source.first == "_" || source.first?.isNumber == true || dafnyKeywords.contains(source) {
    return "swift_" + source
  }
  return source
}

let swiftIntMinimum = "-9223372036854775808"
let swiftIntMaximum = "9223372036854775807"

func dafnyInteger(_ source: String) throws -> String {
  let digits = source.replacingOccurrences(of: "_", with: "")
  guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }) else {
    throw TranslationError("only decimal integer literals are supported")
  }
  let normalized = digits.drop(while: { $0 == "0" })
  return normalized.isEmpty ? "0" : String(normalized)
}

func dafnyOperator(_ operation: String) throws -> String {
  guard ["+", "-", "*", "==", "!=", "<", "<=", ">", ">=", "&&", "||", "==>", "<==>"].contains(operation) else {
    throw TranslationError("unsupported operator '\(operation)' in Dafny translation")
  }
  return operation
}

extension DafnyContext {
  // Contracts use mathematical arithmetic; execution opts into checked helpers.
  func expression(_ expression: VerificationExpression, execution: Bool = false) throws -> String {
    switch expression {
    case .variable(let id, _): return variable(id)
    case .integer(let value):
      let literal = try dafnyInteger(value)
      return execution && checked ? "AsInt64(\(literal))" : literal
    case .typedInteger(let value, let type):
      let literal = try dafnyInteger(value)
      return execution && checked ? "\(type == .uint8 ? "AsUInt8" : "AsInt64")(\(literal))" : literal
    case .text(let value): return dafnyTextLiteral(value)
    case .boolean(let value): return value ? "true" : "false"
    case .unary(let operation, let operand, _):
      guard ["!", "-"].contains(operation) else { throw TranslationError("unsupported unary operator '\(operation)'") }
      if operation == "-", case .integer(let digits) = operand {
        let literal = "(-\(try dafnyInteger(digits)))"
        return execution && checked ? "AsInt64(\(literal))" : literal
      }
      var value = try self.expression(operand, execution: execution)
      if operation == "-", !execution && checked { value = "(\(value) as int)" }
      return execution && checked && operation == "-" ? "NegateInt64(\(value))" : "(\(operation)\(value))"
    case .binary(let operation, let lhs, let rhs, let type):
      var left = try self.expression(lhs, execution: execution)
      var right = try self.expression(rhs, execution: execution)
      if operation == "/" || operation == "%" {
        let function = execution && checked ? (operation == "/" ? "DivideInt64" : "RemainderInt64")
          : (operation == "/" ? "JSTruncDiv" : "JSRem")
        return "\(function)(\(left), \(right))"
      }
      if execution && checked && (type == .int || type == .uint8),
        let function = ["+": "AddInt64", "-": "SubtractInt64", "*": "MultiplyInt64"][operation] {
        return "\(type == .uint8 ? function.replacingOccurrences(of: "Int64", with: "UInt8") : function)(\(left), \(right))"
      }
      if !execution && checked && ["+", "-", "*"].contains(operation) && type == .int {
        left = "(\(left) as int)"; right = "(\(right) as int)"
      }
      return "(\(left) \(try dafnyOperator(operation)) \(right))"
    case .count(let sequence):
      let count = "|\(try self.expression(sequence, execution: execution))|"
      return execution && checked ? "AsInt64(\(count))" : count
    case .index(let sequence, let index, _):
      return "\(try self.expression(sequence, execution: execution))[\(try self.expression(index, execution: execution))]"
    case .array(let values, _):
      return "[\(try values.map { try self.expression($0, execution: execution) }.joined(separator: ", "))]"
    case .call(let id, let arguments, _):
      guard isPure(id) else { throw TranslationError("a logical expression cannot call a non-pure method") }
      return "\(callable(id))(\(try arguments.map { try self.expression($0, execution: execution) }.joined(separator: ", ")))"
    case .conditional(let condition, let yes, let no, _):
      return "(if \(try self.expression(condition, execution: execution)) then \(try self.expression(yes, execution: execution)) else \(try self.expression(no, execution: execution)))"
    case .optionalMatch(let match):
      var scope = self
      let value = scope.fresh()
      let input = try scope.expression(match.input, execution: execution)
      let absent = try scope.expression(match.absent, execution: execution)
      if let binding = match.binding { scope.substitutions[binding.id] = value + ".value" }
      return "(var \(value) := \(input); if \(value).Some? then \(try scope.expression(match.present, execution: execution)) else \(absent))"
    case .matched(let match, _):
      var arms: [String] = []
      for arm in match.cases {
        var branch = self
        let bindings = arm.bindings.map { binding in
          let name = branch.fresh()
          if let binding { branch.substitutions[binding.id] = name }
          return name
        }
        let body = try branch.expression(arm.body, execution: execution)
        arms.append("case \(constructor(arm.constructorID))(\(bindings.joined(separator: ", "))) => \(body)")
      }
      return "(match \(try self.expression(match.input, execution: execution)) { \(arms.joined(separator: " ")) })"
    case .quantified(let kind, let parameters, let body):
      var scope = self
      // Compiler binder identities include the temporary checking file. Alpha-
      // rename only their emitted spelling; identity and nested scope stay intact.
      for parameter in parameters {
        scope.substitutions[parameter.id] = scope.fresh("q")
      }
      let bindings = parameters.map {
        "\(scope.variable($0.id)): \($0.type == .int ? "int" : scope.type($0.type))"
      }.joined(separator: ", ")
      // Some valid source formulas have no useful SMT trigger (e.g. exists i ::
      // i == 0). Suppress that advisory locally, not axiom warnings or proof errors.
      return "(\(kind.rawValue) \(bindings) {:nowarn} :: \(try scope.expression(body)))"
    case .slice(let sequence, let lower, let upper, _):
      return "\(try self.expression(sequence, execution: execution))[\(try lower.map { try self.expression($0, execution: execution) } ?? "")..\(try upper.map { try self.expression($0, execution: execution) } ?? "")]"
    case .construct(let id, let arguments, _, let fieldOrder):
      let values = try arguments.map { try self.expression($0, execution: execution) }
      let ordered = fieldOrder.map { order in order.map { values[$0] } } ?? values
      return "\(constructor(id))(\(ordered.joined(separator: ", ")))"
    case .project(let base, let id, _):
      return "(\(try self.expression(base, execution: execution))).\(variable(id))"
    case .builtin(let operation, let arguments, let type):
      return try builtin(operation, arguments: arguments.map { try self.expression($0, execution: execution) }, type: type,
        execution: execution)
    case .collectionOperation(let operation):
      var scope = self
      let input = try scope.expression(operation.input, execution: execution)
      let stored = scope.fresh("queryValues")
      var bindings = ["var \(stored): \(scope.type(operation.input.type)) := \(input);"]
      var initial: String?
      if let value = operation.initial {
        let snapshot = scope.fresh("queryInitial")
        bindings.append("var \(snapshot): \(scope.type(value.type)) := \(try scope.expression(value, execution: execution));")
        initial = snapshot
      }
      for capture in operation.callback.captures {
        let captured = scope.variable(capture.id)
        let snapshot = scope.fresh("queryCapture")
        bindings.append("var \(snapshot): \(scope.type(capture.type)) := \(captured);")
        scope.substitutions[capture.id] = snapshot
      }
      let safetyCallback = try scope.collectionSafetyCallback(operation.callback)
      let safety = scope.fresh("querySafety")
      bindings.append("var \(safety): \(scope.collectionCallbackType(operation.callback, total: true)) := \(safetyCallback);")
      let callback = try scope.collectionCallback(operation.callback)
      let predicate = scope.fresh("queryPredicate")
      bindings.append("var \(predicate): \(scope.collectionCallbackType(operation.callback, total: false)) := \(callback);")
      bindings += try scope.collectionCallbackFacts(operation.callback, predicate: predicate, safety: safety)
      let arguments = try operation.kind.dafnyArguments(input: stored, predicate: predicate, safety: safety, initial: initial)
      bindings.append("\(operation.kind.dafnyTotalReadyFunction)(\(arguments.readiness));")
      if operation.kind == .filter { bindings.append("CollectionFilterFacts(\(arguments.result));") }
      return "(\(bindings.joined(separator: " ")) \(operation.kind.dafnyFunction)(\(arguments.result)))"
    }
  }
}

extension CollectionOperationKind {
  var dafnyFunction: String {
    switch self {
    case .contains: "CollectionContains"
    case .allSatisfy: "CollectionAllSatisfy"
    case .firstIndex: "CollectionFirstIndex"
    case .map: "CollectionMap"
    case .filter: "CollectionFilter"
    case .reduce: "CollectionReduce"
    }
  }

  var shortCircuitValue: String { self == .allSatisfy ? "false" : "true" }

  var dafnyReadyFunction: String {
    switch self {
    case .contains, .allSatisfy, .firstIndex: "CollectionQueryReady"
    case .map, .filter: "CollectionEagerReady"
    case .reduce: "CollectionReduceReady"
    }
  }

  var dafnyTotalReadyFunction: String {
    switch self {
    case .contains, .allSatisfy, .firstIndex: "CollectionQueryTotalReady"
    case .map, .filter: "CollectionEagerTotalReady"
    case .reduce: "CollectionReduceTotalReady"
    }
  }

  func dafnyArguments(input: String, predicate: String, safety: String, initial: String?) throws -> (readiness: String, result: String) {
    let base = "\(input), \(predicate), \(safety), 0"
    switch self {
    case .contains, .allSatisfy, .firstIndex: return (base + ", " + shortCircuitValue, base)
    case .map, .filter: return (base, base)
    case .reduce:
      guard let initial else { throw TranslationError("reduce requires an initial accumulator") }
      return (base + ", " + initial, base + ", " + initial)
    }
  }
}

extension DafnyContext {
  func collectionCallbackType(_ callback: VerificationCallback, total: Bool) -> String {
    let types = callback.parameters.map { type($0.type) }
    let input = types.count == 1 ? types[0] : "(" + types.joined(separator: ", ") + ")"
    return "\(input) \(total ? "-> bool" : "--> " + type(callback.body.type))"
  }

  private mutating func collectionCallbackScope(_ callback: VerificationCallback, prefix: String) -> (DafnyContext, [String]) {
    let parameters = callback.parameters.map { _ in fresh(prefix) }
    var scope = self
    for (parameter, name) in zip(callback.parameters, parameters) { scope.substitutions[parameter.id] = name }
    return (scope, parameters)
  }

  private func collectionBodySafety(_ body: VerificationExpression) throws -> String {
    let safety = try expressionSafety(body)
    guard let domain = validity(try expression(body, execution: true), type: body.type) else { return safety }
    return safety == "true" ? domain : "(\(safety) && \(domain))"
  }

  // A partial no-read arrow keeps callback safety local to actual invocations.
  // Its requires is proved well-defined and sufficient for the executable body;
  // Each operation's readiness predicate decides which invocations must be safe.
  // Logical and executable operations use this same callback.
  mutating func collectionCallback(_ callback: VerificationCallback) throws -> String {
    let (scope, parameters) = collectionCallbackScope(callback, prefix: "queryElement")
    let safety = try scope.collectionBodySafety(callback.body)
    let body = try scope.expression(callback.body, execution: true)
    let bindings = zip(callback.parameters, parameters).map { "\($1): \(scope.type($0.type))" }.joined(separator: ", ")
    return "((\(bindings)) requires \(safety) => \(body))"
  }

  // The source safety predicate is total even when the callback is partial.
  // Do not identify it with p.requires: Dafny can leave the native arrow's
  // domain unspecified beyond its declared sufficient precondition.
  mutating func collectionSafetyCallback(_ callback: VerificationCallback) throws -> String {
    let (scope, parameters) = collectionCallbackScope(callback, prefix: "querySafetyElement")
    let bindings = zip(callback.parameters, parameters).map { "\($1): \(scope.type($0.type))" }.joined(separator: ", ")
    return "((\(bindings)) => \(try scope.collectionBodySafety(callback.body)))"
  }

  // Prove the safety and conditional body equations separately. The generic
  // lemmas quantify over their inputs, so pure function bodies need no forall
  // over potentially reference-containing types. Neither equation claims that
  // every input is safe or that the native arrow domain is exact.
  mutating func collectionCallbackFacts(_ callback: VerificationCallback, predicate: String, safety safetyFunction: String) throws -> [String] {
    let (scope, parameters) = collectionCallbackScope(callback, prefix: "queryFactElement")
    let safety = try scope.collectionBodySafety(callback.body)
    let body = try scope.expression(callback.body, execution: true)
    let bindings = zip(callback.parameters, parameters).map { "\($1): \(scope.type($0.type))" }.joined(separator: ", ")
    let arguments = parameters.joined(separator: ", ")
    let lemma = parameters.count == 2 ? "CollectionReduceCallbackFacts" : "CollectionQueryCallbackFacts"
    return [
      "\(lemma)(((\(bindings)) => \(safetyFunction)(\(arguments)) == \(safety)));",
      "\(lemma)(((\(bindings)) => \(safety) ==> (\(predicate).requires(\(arguments)) && \(predicate)(\(arguments)) == \(body))));",
    ]
  }

  // This is the expression counterpart of DafnyLowering's reached safety
  // assertions and checked helper preconditions. Ordered conjunctions ensure
  // that a parent precondition is never evaluated before its children are safe.
  // Branch and Boolean RHS obligations are guarded by source short-circuiting.
  func expressionSafety(_ value: VerificationExpression) throws -> String {
    func conjunction(_ conditions: [String]) -> String {
      let useful = conditions.filter { $0 != "true" }
      return useful.isEmpty ? "true" : "(" + useful.joined(separator: " && ") + ")"
    }
    func evaluated(_ expressions: [VerificationExpression], then conditions: [String] = []) throws -> String {
      try conjunction(expressions.map { try expressionSafety($0) } + conditions)
    }
    func integerDomain(_ term: String, type: VerificationType) -> String {
      guard checked else { return "true" }
      return type == .uint8 ? "(0 <= \(term) <= 255)"
        : "(\(swiftIntMinimum) <= \(term) <= \(swiftIntMaximum))"
    }
    func term(_ expression: VerificationExpression) throws -> String {
      try self.expression(expression, execution: true)
    }
    switch value {
    case .variable, .boolean: return "true"
    case .text:
      return validity(try term(value), type: value.type) ?? "true"
    case .integer(let digits): return integerDomain(try dafnyInteger(digits), type: .int)
    case .typedInteger(let digits, let type): return integerDomain(try dafnyInteger(digits), type: type)
    case .unary(let operation, let operand, let type):
      if operation == "-", case .integer(let digits) = operand {
        return integerDomain("(-\(try dafnyInteger(digits)))", type: type)
      }
      let domain = operation == "-" ? integerDomain("(-\(try term(operand)))", type: type) : "true"
      return try evaluated([operand], then: [domain])
    case .binary(let operation, let lhs, let rhs, let type):
      let leftSafe = try expressionSafety(lhs)
      let left = try term(lhs)
      if operation == "&&" || operation == "||" || operation == "==>" {
        let reached = operation == "||" ? "!\(left)" : left
        return conjunction([leftSafe, "(\(reached) ==> \(try expressionSafety(rhs)))"])
      }
      let right = try term(rhs)
      var conditions: [String] = []
      if operation == "/" || operation == "%" {
        conditions.append("(\(right) != 0)")
        if checked { conditions.append("!(\(left) == \(swiftIntMinimum) && \(right) == -1)") }
      } else if ["+", "-", "*"].contains(operation), type == .int || type == .uint8 {
        conditions.append(integerDomain("(\(left) \(operation) \(right))", type: type))
      }
      return try evaluated([lhs, rhs], then: conditions)
    case .call(let id, let arguments, _):
      guard let function = options.functions.first(where: { $0.id == id && $0.isPure }) else {
        throw TranslationError("a collection callback cannot call a non-pure method")
      }
      guard function.parameters.count == arguments.count else {
        throw TranslationError("a collection callback call must match its selected callee parameters")
      }
      let values = try arguments.map(term)
      var callee = self
      var conditions: [String] = []
      for (parameter, argument) in zip(function.parameters, values) {
        callee.substitutions[parameter.id] = argument
        if let domain = validity(argument, type: parameter.type) { conditions.append(domain) }
        if function.refinements[parameter.id] == .natural {
          conditions.append("(0 <= \(argument))")
        }
      }
      // Inline the known source contract instead of taking a naked function
      // value through f.requires. Recursive functions cannot be used as such
      // values in Dafny; actual calls in the callback body must still discharge
      // their ordinary termination/decreases obligations.
      for requirement in function.requires { conditions.append(try callee.expression(requirement)) }
      return try evaluated(arguments, then: conditions)
    case .count(let input):
      return try evaluated([input], then: [integerDomain("|\(try term(input))|", type: .int)])
    case .index(let input, let index, _):
      return try evaluated([input, index], then: ["(0 <= \(try term(index)) < |\(try term(input))|)"])
    case .array(let elements, _): return try evaluated(elements)
    case .conditional(let condition, let yes, let no, _):
      return try evaluated([condition], then: ["(if \(try term(condition)) then \(try expressionSafety(yes)) else \(try expressionSafety(no)))"])
    case .optionalMatch(let match):
      var scope = self
      let stored = scope.fresh("queryOptional")
      let absent = try scope.expressionSafety(match.absent)
      if let binding = match.binding { scope.substitutions[binding.id] = stored + ".value" }
      let present = try scope.expressionSafety(match.present)
      let branch = "(var \(stored) := \(try term(match.input)); if \(stored).Some? then \(present) else \(absent))"
      return try evaluated([match.input], then: [branch])
    case .matched(let match, _):
      var arms: [String] = []
      for arm in match.cases {
        var scope = self
        let bindings = arm.bindings.map { binding in
          let name = scope.fresh("queryField")
          if let binding { scope.substitutions[binding.id] = name }
          return name
        }
        arms.append("case \(constructor(arm.constructorID))(\(bindings.joined(separator: ", "))) => \(try scope.expressionSafety(arm.body))")
      }
      return try evaluated([match.input], then: ["(match \(try term(match.input)) { \(arms.joined(separator: " ")) })"])
    case .slice(let input, let lower, let upper, _):
      let begin = try lower.map(term) ?? "0"
      let end = try upper.map(term) ?? "|\(try term(input))|"
      return try evaluated([input] + [lower, upper].compactMap { $0 }, then: ["(0 <= \(begin) <= \(end) <= |\(try term(input))|)"])
    case .construct(_, let fields, _, _): return try evaluated(fields)
    case .project(let input, _, _): return try evaluated([input])
    case .builtin(let operation, let arguments, let type):
      let values = try arguments.map(term)
      var conditions: [String] = []
      switch operation {
      case "optional.value": conditions.append("(\(values[0])).Some?")
      case "uint8.convert": conditions.append("(0 <= \(values[0]) <= 255)")
      case "text.prefix", "text.dropFirst", "text.dropLast": conditions.append("(0 <= \(values[1]))")
      case "dictionary.literal":
        for index in stride(from: 0, to: values.count, by: 2) {
          for previous in stride(from: 0, to: index, by: 2) {
            conditions.append("(\(values[index]) != \(values[previous]))")
          }
        }
      default: break
      }
      if let domain = validity(try builtin(operation, arguments: values, type: type, execution: true), type: type) {
        conditions.append(domain)
      }
      return try evaluated(arguments, then: conditions)
    case .quantified, .collectionOperation:
      throw TranslationError("nested collection operations and quantifiers are not supported in collection callbacks")
    }
  }
}

extension DafnyContext {
  func builtin(_ operation: String, arguments a: [String], type: VerificationType,
    execution: Bool = false) throws -> String {
    if let text = try dafnyTextOperation(operation, a, profile: options.textProfile) { return text }
    switch operation {
    case "optional.none" where a.isEmpty: return "None"
    case "optional.some" where a.count == 1: return "Some(\(a[0]))"
    case "optional.isSome" where a.count == 1: return "(\(a[0])).Some?"
    case "optional.value" where a.count == 1: return "(\(a[0])).value"
    case "uint8.convert" where a.count == 1: return "AsUInt8(\(a[0]))"
    case "int.convert" where a.count == 1: return "(\(a[0]) as int)"
    case "set.literal": return "{\(a.joined(separator: ", "))}"
    case "set.contains" where a.count == 2: return "(\(a[1]) in \(a[0]))"
    case "dictionary.literal":
      guard a.count % 2 == 0 else { throw TranslationError("dictionary literal requires key/value pairs") }
      var map = "map[]"
      for index in stride(from: 0, to: a.count, by: 2) {
        map = execution ? "MapAddUnique(\(map), \(a[index]), \(a[index + 1]))"
          : "\(map)[\(a[index]) := \(a[index + 1])]"
      }
      return map
    case "dictionary.lookup" where a.count == 2:
      return "(if \(a[1]) in \(a[0]) then Some(\(a[0])[\(a[1])]) else None)"
    case "dictionary.keys" where a.count == 1: return "(\(a[0])).Keys"
    case "dictionary.contains" where a.count == 2: return "(\(a[1]) in \(a[0]))"
    case "collection.isEmpty" where a.count == 1: return "(|\(a[0])| == 0)"
    default: throw TranslationError("unsupported modeled operation '\(operation)'")
    }
  }
}

// Symbolic substitution derives a logical expression only from supported source
// statements. Function-by-method subsequently proves agreement with execution.
func derivedLogicalBody(_ body: [VerificationStatement], context: DafnyContext) throws -> String? {
  guard let first = body.first else { return nil }
  let rest = Array(body.dropFirst())
  var scope = context
  switch first {
  case .returned(let value): return try scope.expression(value)
  case .bind(let id, _, let value), .refinedBind(let id, _, let value), .assign(let id, let value):
    scope.substitutions[id] = try scope.expression(value)
  case .update(let id, let index, let value):
    scope.substitutions[id] = "\(scope.variable(id))[\(try scope.expression(index)) := \(try scope.expression(value))]"
  case .remove(let id, let index):
    let base = scope.variable(id)
    let position = try scope.expression(index)
    scope.substitutions[id] = "(\(base)[..\(position)] + \(base)[\(position) + 1..])"
  case .append(let id, let value):
    scope.substitutions[id] = "(\(scope.variable(id)) + [\(try scope.expression(value))])"
  case .setInsert(let id, let value):
    scope.substitutions[id] = "(\(scope.variable(id)) + {\(try scope.expression(value))})"
  case .setRemove(let id, let value):
    scope.substitutions[id] = "(\(scope.variable(id)) - {\(try scope.expression(value))})"
  case .dictionaryUpdate(let id, let key, let value):
    scope.substitutions[id] = "\(scope.variable(id))[\(try scope.expression(key)) := \(try scope.expression(value))]"
  case .dictionaryRemove(let id, let key):
    scope.substitutions[id] = "(\(scope.variable(id)) - {\(try scope.expression(key))})"
  case .branch(let condition, let yes, let no):
    guard let positive = try derivedLogicalBody(yes + rest, context: scope),
      let negative = try derivedLogicalBody(no + rest, context: scope) else { return nil }
    return "(if \(try scope.expression(condition)) then \(positive) else \(negative))"
  case .matched(let match):
    var arms: [String] = []
    for arm in match.cases {
      var branch = scope
      let bindings = arm.bindings.map { binding in
        let name = branch.fresh()
        if let binding { branch.substitutions[binding.id] = name }
        return name
      }
      guard let value = try derivedLogicalBody(arm.body + rest, context: branch) else { return nil }
      arms.append("case \(scope.constructor(arm.constructorID))(\(bindings.joined(separator: ", "))) => \(value)")
    }
    return "(match \(try scope.expression(match.input)) { \(arms.joined(separator: " ")) })"
  case .optionalMatch(let match):
    let value = scope.fresh()
    let input = try scope.expression(match.input)
    guard let absent = try derivedLogicalBody(match.absent + rest, context: scope) else { return nil }
    if let binding = match.binding { scope.substitutions[binding.id] = value + ".value" }
    guard let present = try derivedLogicalBody(match.present + rest, context: scope) else { return nil }
    return "(var \(value) := \(input); if \(value).Some? then \(present) else \(absent))"
  case .asserted, .assumed: break
  case .loop, .forRange, .forSequence, .broken, .continued: return nil
  }
  return try derivedLogicalBody(rest, context: scope)
}

// The truncating definitions retain LemmaScript's names for portable proof additions.
// They are the proven, nonnegative-quotient definitions from the previous backend.
func emitDafnySupport(options: DafnyOptions = .init(), names: DafnyNameAllocator? = nil) throws -> String {
  var result = """
    function JSTruncDiv(a: int, b: int): int
      requires b != 0
    {
      var q := (if a < 0 then -a else a) / (if b < 0 then -b else b);
      if (a < 0) != (b < 0) then -q else q
    }

    function JSRem(a: int, b: int): int
      requires b != 0
    {
      var r := (if a < 0 then -a else a) % (if b < 0 then -b else b);
      if a < 0 then -r else r
    }

    """
  result += "datatype Option<T> = None | Some(value: T)\n\n"
  if dafnyUsesCollectionOperations(options) {
    result += emitDafnyCollectionOperationSupport(checked: options.integerModel == .swiftChecked)
  }
  result += "function MapAddUnique<K, V>(values: map<K, V>, key: K, value: V): map<K, V>\n"
    + "  requires key !in values\n{ values[key := value] }\n\n"
  result += try dafnyTextSupport(profile: options.textProfile, literals: options.textLiterals)
  result += "type SwiftUInt8 = value: int | 0 <= value <= 255 witness 0\n"
  result += "function AsUInt8(value: int): SwiftUInt8 requires 0 <= value <= 255 { value }\n\n"
  let context = DafnyContext(options: options, names: names)
  for shape in options.datatypes {
    guard !shape.constructors.isEmpty else { continue }
    let constructors = shape.constructors.map { constructor in
      let fields = constructor.fields.map { "\(context.variable($0.id)): \(context.type($0.type))" }.joined(separator: ", ")
      return context.constructor(constructor.id) + (fields.isEmpty ? "" : "(\(fields))")
    }
    result += "datatype \(context.datatype(shape.id)) = \(constructors.joined(separator: " | "))\n\n"
  }
  guard options.integerModel == .swiftChecked else { return result }
  result += """
    type SwiftInt = value: int | \(swiftIntMinimum) <= value <= \(swiftIntMaximum) witness 0
    type SwiftArray<T> = value: seq<T> | |value| <= \(swiftIntMaximum) witness []
    type SwiftSet<T> = value: set<T> | |value| <= \(swiftIntMaximum) witness {}
    type SwiftMap<K, V> = value: map<K, V> | |value| <= \(swiftIntMaximum) witness map[]
    ghost predicate InInt64(value: int) { \(swiftIntMinimum) <= value <= \(swiftIntMaximum) }
    function AsInt64(value: int): SwiftInt requires InInt64(value) { value }
    function NegateInt64(value: int): SwiftInt requires InInt64(value) requires InInt64(-value) { -value }

    """
  for (name, operation) in [("Add", "+"), ("Subtract", "-"), ("Multiply", "*")] {
    result += "function \(name)Int64(a: int, b: int): SwiftInt\n"
      + "  requires InInt64(a) && InInt64(b)\n  requires InInt64(a \(operation) b)\n{ a \(operation) b }\n\n"
    result += "function \(name)UInt8(a: int, b: int): SwiftUInt8\n"
      + "  requires 0 <= a <= 255 && 0 <= b <= 255\n  requires 0 <= a \(operation) b <= 255\n{ a \(operation) b }\n\n"
  }
  for (name, operation) in [("Divide", "JSTruncDiv"), ("Remainder", "JSRem")] {
    result += "function \(name)Int64(a: int, b: int): SwiftInt\n"
      + "  requires InInt64(a) && InInt64(b)\n  requires b != 0\n  requires !(a == \(swiftIntMinimum) && b == -1)\n"
      + "{ \(operation)(a, b) }\n\n"
  }
  return result
}

// Modules without collection IR keep their existing generated support unchanged.
// Raw logical overrides can reference the reserved helpers as well; recognize
// those conservatively without trying to parse authored Dafny proof text.
private func dafnyUsesCollectionOperations(_ options: DafnyOptions) -> Bool {
  if options.functions.contains(where: { function in
    (function.requires + function.ensures + function.decreases).contains(where: dafnyContainsCollectionOperation)
      || function.body.contains(where: dafnyContainsCollectionOperation)
  }) { return true }
  let authored = Array(options.logicalBodies.values) + [options.extraDeclarations]
  return authored.contains { text in
    ["CollectionQueryReady", "CollectionQueryTotalReady", "CollectionQueryCallbackFacts", "CollectionContains", "CollectionAllSatisfy", "CollectionFirstIndex",
      "CollectionEagerReady", "CollectionEagerTotalReady", "CollectionMap", "CollectionFilter", "CollectionFilterFacts",
      "CollectionReduceCallbackFacts", "CollectionReduceReady", "CollectionReduceTotalReady", "CollectionReduce"]
      .contains { text.contains($0) }
  }
}

private func dafnyContainsCollectionOperation(_ value: VerificationExpression) -> Bool {
  switch value {
  case .collectionOperation: return true
  case .variable, .integer, .typedInteger, .text, .boolean: return false
  case .unary(_, let input, _), .count(let input), .project(let input, _, _):
    return dafnyContainsCollectionOperation(input)
  case .binary(_, let lhs, let rhs, _), .index(let lhs, let rhs, _):
    return dafnyContainsCollectionOperation(lhs) || dafnyContainsCollectionOperation(rhs)
  case .call(_, let arguments, _), .array(let arguments, _), .construct(_, let arguments, _, _),
    .builtin(_, let arguments, _):
    return arguments.contains(where: dafnyContainsCollectionOperation)
  case .conditional(let condition, let yes, let no, _):
    return [condition, yes, no].contains(where: dafnyContainsCollectionOperation)
  case .optionalMatch(let match):
    return [match.input, match.present, match.absent].contains(where: dafnyContainsCollectionOperation)
  case .matched(let match, _):
    return dafnyContainsCollectionOperation(match.input) || match.cases.contains { dafnyContainsCollectionOperation($0.body) }
  case .quantified(_, _, let body): return dafnyContainsCollectionOperation(body)
  case .slice(let input, let lower, let upper, _):
    return ([input] + [lower, upper].compactMap { $0 }).contains(where: dafnyContainsCollectionOperation)
  }
}

private func dafnyContainsCollectionOperation(_ statement: VerificationStatement) -> Bool {
  switch statement {
  case .bind(_, _, let value), .refinedBind(_, _, let value), .assign(_, let value), .remove(_, let value),
    .returned(let value), .append(_, let value), .asserted(let value), .assumed(let value),
    .setInsert(_, let value), .setRemove(_, let value), .dictionaryRemove(_, let value):
    return dafnyContainsCollectionOperation(value)
  case .update(_, let index, let value), .dictionaryUpdate(_, let index, let value):
    return dafnyContainsCollectionOperation(index) || dafnyContainsCollectionOperation(value)
  case .branch(let condition, let yes, let no):
    return dafnyContainsCollectionOperation(condition) || (yes + no).contains(where: dafnyContainsCollectionOperation)
  case .matched(let match):
    return dafnyContainsCollectionOperation(match.input)
      || match.cases.contains { $0.body.contains(where: dafnyContainsCollectionOperation) }
  case .optionalMatch(let match):
    return dafnyContainsCollectionOperation(match.input) || (match.present + match.absent).contains(where: dafnyContainsCollectionOperation)
  case .loop(let condition, let invariants, let decreases, let body):
    return ([condition] + invariants + decreases).contains(where: dafnyContainsCollectionOperation)
      || body.contains(where: dafnyContainsCollectionOperation)
  case .forRange(_, let lower, let upper, _, let invariants, let body):
    return ([lower, upper] + invariants).contains(where: dafnyContainsCollectionOperation)
      || body.contains(where: dafnyContainsCollectionOperation)
  case .forSequence(_, _, let sequence, let invariants, let body):
    return ([sequence] + invariants).contains(where: dafnyContainsCollectionOperation)
      || body.contains(where: dafnyContainsCollectionOperation)
  case .broken, .continued: return false
  }
}

// Source safety is separate from the native arrow domain, whose extension is
// not required to equal the lambda's written precondition. Readiness checks
// both only on the reached suffix. No skipped callback is assumed safe.
// The function-by-method scans prove ordered short-circuit
// agreement with the recursive logical definitions using a finite suffix.
func emitDafnyCollectionOperationSupport(checked: Bool) -> String {
  let indexType = checked ? "SwiftInt" : "int"
  let bound = checked ? " <= \(swiftIntMaximum)" : ""
  return """
    ghost predicate CollectionQueryReady<T>(values: seq<T>, p: T --> bool, safe: T -> bool, i: int, stop: bool)
      requires 0 <= i <= |values|
      decreases |values| - i
    {
      i == |values| || (safe(values[i]) && p.requires(values[i]) &&
        (p(values[i]) == stop || CollectionQueryReady(values, p, safe, i + 1, stop)))
    }

    lemma CollectionQueryTotalReady<T>(values: seq<T>, p: T --> bool, safe: T -> bool, i: int, stop: bool)
      requires 0 <= i <= |values|
      ensures (forall j: int :: i <= j < |values| ==> safe(values[j]) && p.requires(values[j])) ==> CollectionQueryReady(values, p, safe, i, stop)
      decreases |values| - i
    {
      if forall j: int :: i <= j < |values| ==> safe(values[j]) && p.requires(values[j]) {
        if i < |values| && p(values[i]) != stop {
          CollectionQueryTotalReady(values, p, safe, i + 1, stop);
        }
      }
    }

    // Callers prove these equations for every input. Keeping the quantifiers
    // in lemmas allows pure functions to use unconstrained generic callbacks.
    lemma CollectionQueryCallbackFacts<T>(facts: T -> bool)
      requires forall value: T :: facts(value)
      ensures forall value: T :: facts(value)
    { }

    lemma CollectionReduceCallbackFacts<A, T>(facts: (A, T) -> bool)
      requires forall accumulator: A, value: T :: facts(accumulator, value)
      ensures forall accumulator: A, value: T :: facts(accumulator, value)
    { }

    function CollectionContains<T>(values: seq<T>, p: T --> bool, ghost safe: T -> bool, i: int): bool
      requires 0 <= i <= |values|
      requires CollectionQueryReady(values, p, safe, i, true)
      ensures CollectionContains(values, p, safe, i) == (exists j: int :: i <= j < |values| && safe(values[j]) && p.requires(values[j]) && p(values[j]))
      ensures !CollectionContains(values, p, safe, i) ==> forall j: int :: i <= j < |values| ==> safe(values[j]) && p.requires(values[j]) && !p(values[j])
      decreases |values| - i
    {
      i < |values| && (p(values[i]) || CollectionContains(values, p, safe, i + 1))
    } by method {
      var cursor: int := i;
      var found: bool := false;
      while cursor < |values|
        invariant i <= cursor <= |values|
        invariant CollectionQueryReady(values, p, safe, cursor, true)
        invariant CollectionContains(values, p, safe, i) == CollectionContains(values, p, safe, cursor)
        decreases |values| - cursor
      {
        assert safe(values[cursor]) && p.requires(values[cursor]);
        if p(values[cursor]) {
          found := true;
          break;
        }
        cursor := cursor + 1;
      }
      assert found == CollectionContains(values, p, safe, i);
      return found;
    }

    function CollectionAllSatisfy<T>(values: seq<T>, p: T --> bool, ghost safe: T -> bool, i: int): bool
      requires 0 <= i <= |values|
      requires CollectionQueryReady(values, p, safe, i, false)
      ensures CollectionAllSatisfy(values, p, safe, i) == (forall j: int :: i <= j < |values| ==> safe(values[j]) && p.requires(values[j]) && p(values[j]))
      ensures !CollectionAllSatisfy(values, p, safe, i) ==> exists j: int :: i <= j < |values| && safe(values[j]) && p.requires(values[j]) && !p(values[j])
      decreases |values| - i
    {
      i == |values| || (p(values[i]) && CollectionAllSatisfy(values, p, safe, i + 1))
    } by method {
      var cursor: int := i;
      var satisfied: bool := true;
      while cursor < |values|
        invariant i <= cursor <= |values|
        invariant CollectionQueryReady(values, p, safe, cursor, false)
        invariant CollectionAllSatisfy(values, p, safe, i) == CollectionAllSatisfy(values, p, safe, cursor)
        decreases |values| - cursor
      {
        assert safe(values[cursor]) && p.requires(values[cursor]);
        if !p(values[cursor]) {
          satisfied := false;
          break;
        }
        cursor := cursor + 1;
      }
      assert satisfied == CollectionAllSatisfy(values, p, safe, i);
      return satisfied;
    }

    function CollectionFirstIndex<T>(values: seq<T>, p: T --> bool, ghost safe: T -> bool, i: int): Option<\(indexType)>
      requires 0 <= i <= |values|\(bound)
      requires CollectionQueryReady(values, p, safe, i, true)
      ensures CollectionFirstIndex(values, p, safe, i).Some? == CollectionContains(values, p, safe, i)
      ensures CollectionFirstIndex(values, p, safe, i).Some? ==> i <= CollectionFirstIndex(values, p, safe, i).value < |values|
      ensures CollectionFirstIndex(values, p, safe, i).Some? ==> safe(values[CollectionFirstIndex(values, p, safe, i).value]) && p.requires(values[CollectionFirstIndex(values, p, safe, i).value]) && p(values[CollectionFirstIndex(values, p, safe, i).value])
      ensures CollectionFirstIndex(values, p, safe, i).Some? ==> forall j: int :: i <= j < CollectionFirstIndex(values, p, safe, i).value ==> safe(values[j]) && p.requires(values[j]) && !p(values[j])
      ensures CollectionFirstIndex(values, p, safe, i).None? ==> forall j: int :: i <= j < |values| ==> safe(values[j]) && p.requires(values[j]) && !p(values[j])
      decreases |values| - i
    {
      if i == |values| then None else if p(values[i]) then Some(i) else CollectionFirstIndex(values, p, safe, i + 1)
    } by method {
      var cursor: int := i;
      var found: Option<\(indexType)> := None;
      while cursor < |values|
        invariant i <= cursor <= |values|\(bound)
        invariant CollectionQueryReady(values, p, safe, cursor, true)
        invariant CollectionFirstIndex(values, p, safe, i) == CollectionFirstIndex(values, p, safe, cursor)
        decreases |values| - cursor
      {
        assert safe(values[cursor]) && p.requires(values[cursor]);
        if p(values[cursor]) {
          found := Some(cursor);
          break;
        }
        cursor := cursor + 1;
      }
      assert found == CollectionFirstIndex(values, p, safe, i);
      return found;
    }


    """ + emitDafnyCollectionTransformSupport()
}

// Map and filter visit every element in order. Reduce readiness follows only
// actual accumulator transitions; it does not require safety at unused states.
private func emitDafnyCollectionTransformSupport() -> String {
  """
    ghost predicate CollectionEagerReady<T, U>(values: seq<T>, p: T --> U, safe: T -> bool, i: int)
      requires 0 <= i <= |values|
      ensures CollectionEagerReady(values, p, safe, i) ==> forall j: int :: i <= j < |values| ==> safe(values[j]) && p.requires(values[j])
      decreases |values| - i
    {
      i == |values| || (safe(values[i]) && p.requires(values[i]) && CollectionEagerReady(values, p, safe, i + 1))
    }

    lemma CollectionEagerTotalReady<T, U>(values: seq<T>, p: T --> U, safe: T -> bool, i: int)
      requires 0 <= i <= |values|
      ensures (forall j: int :: i <= j < |values| ==> safe(values[j]) && p.requires(values[j])) ==> CollectionEagerReady(values, p, safe, i)
      decreases |values| - i
    {
      if forall j: int :: i <= j < |values| ==> safe(values[j]) && p.requires(values[j]) {
        if i < |values| { CollectionEagerTotalReady(values, p, safe, i + 1); }
      }
    }

    function CollectionMap<T, U>(values: seq<T>, p: T --> U, ghost safe: T -> bool, i: int): seq<U>
      requires 0 <= i <= |values|
      requires CollectionEagerReady(values, p, safe, i)
      ensures |CollectionMap(values, p, safe, i)| == |values| - i
      ensures forall j: int :: 0 <= j < |values| - i ==> CollectionMap(values, p, safe, i)[j] == p(values[i + j])
      decreases |values| - i
    {
      if i == |values| then [] else [p(values[i])] + CollectionMap(values, p, safe, i + 1)
    } by method {
      var cursor: int := i;
      var mapped: seq<U> := [];
      while cursor < |values|
        invariant i <= cursor <= |values|
        invariant CollectionEagerReady(values, p, safe, cursor)
        invariant mapped + CollectionMap(values, p, safe, cursor) == CollectionMap(values, p, safe, i)
        decreases |values| - cursor
      {
        assert safe(values[cursor]) && p.requires(values[cursor]);
        var element := p(values[cursor]);
        mapped := mapped + [element];
        cursor := cursor + 1;
      }
      return mapped;
    }

    function CollectionFilter<T>(values: seq<T>, p: T --> bool, ghost safe: T -> bool, i: int): seq<T>
      requires 0 <= i <= |values|
      requires CollectionEagerReady(values, p, safe, i)
      ensures |CollectionFilter(values, p, safe, i)| <= |values| - i
      decreases |values| - i
    {
      if i == |values| then [] else (if p(values[i]) then [values[i]] else []) + CollectionFilter(values, p, safe, i + 1)
    } by method {
      var cursor: int := i;
      var filtered: seq<T> := [];
      while cursor < |values|
        invariant i <= cursor <= |values|
        invariant CollectionEagerReady(values, p, safe, cursor)
        invariant filtered + CollectionFilter(values, p, safe, cursor) == CollectionFilter(values, p, safe, i)
        decreases |values| - cursor
      {
        assert safe(values[cursor]) && p.requires(values[cursor]);
        if p(values[cursor]) { filtered := filtered + [values[cursor]]; }
        cursor := cursor + 1;
      }
      return filtered;
    }

    // Export membership and a finite suffix-step ledger separately from the
    // implementation. Separate readiness/equation quantifiers keep their SMT
    // triggers local. This explicit induction needs no automatic induction or
    // recursive unfolding cap. Generic equality is ghost, not an executable test.
    lemma {:induction false} CollectionFilterFacts<T>(values: seq<T>, p: T --> bool, safe: T -> bool, i: int)
      requires 0 <= i <= |values|
      requires CollectionEagerReady(values, p, safe, i)
      ensures forall element: T :: (element in CollectionFilter(values, p, safe, i)) == (element in values[i..] && safe(element) && p.requires(element) && p(element))
      ensures forall j: int :: 0 <= j < |CollectionFilter(values, p, safe, i)| ==> safe(CollectionFilter(values, p, safe, i)[j]) && p.requires(CollectionFilter(values, p, safe, i)[j]) && p(CollectionFilter(values, p, safe, i)[j])
      ensures (forall j: int :: i <= j < |values| ==> p(values[j])) ==> CollectionFilter(values, p, safe, i) == values[i..]
      ensures CollectionEagerReady(values, p, safe, |values|) && CollectionFilter(values, p, safe, |values|) == []
      ensures forall j: int :: i <= j <= |values| ==> CollectionEagerReady(values, p, safe, j)
      ensures forall j: int {:trigger CollectionFilter(values, p, safe, j)} :: i <= j < |values| ==> CollectionFilter(values, p, safe, j) == (if p(values[j]) then [values[j]] else []) + CollectionFilter(values, p, safe, j + 1)
      decreases |values| - i
    {
      if i < |values| {
        CollectionFilterFacts(values, p, safe, i + 1);
        assert values[i..] == [values[i]] + values[i + 1..];
      }
    }

    ghost predicate CollectionReduceReady<T, A>(values: seq<T>, p: (A, T) --> A, safe: (A, T) -> bool, i: int, accumulator: A)
      requires 0 <= i <= |values|
      ensures CollectionReduceReady(values, p, safe, i, accumulator) == (i == |values| || (safe(accumulator, values[i]) && p.requires(accumulator, values[i]) && CollectionReduceReady(values, p, safe, i + 1, p(accumulator, values[i]))))
      decreases |values| - i
    {
      i == |values| || (safe(accumulator, values[i]) && p.requires(accumulator, values[i]) &&
        CollectionReduceReady(values, p, safe, i + 1, p(accumulator, values[i])))
    }

    // This sufficient totality implication is a proved automation hint only.
    // Callers need not establish its antecedent; stateful readiness below is
    // the sole gate and accepts callbacks safe only at the actual fold states.
    lemma CollectionReduceTotalReady<T, A>(values: seq<T>, p: (A, T) --> A, safe: (A, T) -> bool, i: int, accumulator: A)
      requires 0 <= i <= |values|
      ensures (forall a: A, j: int :: i <= j < |values| ==> safe(a, values[j]) && p.requires(a, values[j])) ==> CollectionReduceReady(values, p, safe, i, accumulator)
      decreases |values| - i
    {
      if forall a: A, j: int :: i <= j < |values| ==> safe(a, values[j]) && p.requires(a, values[j]) {
        if i < |values| { CollectionReduceTotalReady(values, p, safe, i + 1, p(accumulator, values[i])); }
      }
    }

    function CollectionReduce<T, A>(values: seq<T>, p: (A, T) --> A, ghost safe: (A, T) -> bool, i: int, initial: A): A
      requires 0 <= i <= |values|
      requires CollectionReduceReady(values, p, safe, i, initial)
      ensures i == |values| ==> CollectionReduce(values, p, safe, i, initial) == initial
      ensures i < |values| ==> CollectionReduce(values, p, safe, i, initial) == CollectionReduce(values, p, safe, i + 1, p(initial, values[i]))
      ensures (forall j: int :: i <= j < |values| ==> safe(initial, values[j]) && p.requires(initial, values[j]) && p(initial, values[j]) == initial) ==> CollectionReduce(values, p, safe, i, initial) == initial
      decreases |values| - i
    {
      if i == |values| then initial else CollectionReduce(values, p, safe, i + 1, p(initial, values[i]))
    } by method {
      var cursor: int := i;
      var accumulator: A := initial;
      while cursor < |values|
        invariant i <= cursor <= |values|
        invariant CollectionReduceReady(values, p, safe, cursor, accumulator)
        invariant CollectionReduce(values, p, safe, cursor, accumulator) == CollectionReduce(values, p, safe, i, initial)
        decreases |values| - cursor
      {
        assert safe(accumulator, values[cursor]) && p.requires(accumulator, values[cursor]);
        accumulator := p(accumulator, values[cursor]);
        cursor := cursor + 1;
      }
      return accumulator;
    }


    """
}

func emitDafny(_ functions: [VerificationFunction], options requested: DafnyOptions = .init()) throws -> String {
  guard !functions.isEmpty else { throw TranslationError("no verified functions found") }
  guard Set(functions.map(\.id)).count == functions.count else {
    throw TranslationError("duplicate compiler identity in verification input")
  }
  var options = requested
  var names: [String: String] = [:]
  for function in functions + requested.functions { names.merge(function.names) { _, new in new } }
  names.merge(requested.names) { _, new in new }
  options.names = names
  if options.functions.isEmpty { options.functions = functions }
  // A configured module supplies a canonical declaration order. Each emitted
  // file must use that same order, not put its own declarations first.
  let globalNames = dafnyGlobalNames(requested.functions + functions, options: options)
  var declarations: [String] = []
  for function in functions {
    var context = DafnyContext(options: options, names: globalNames)
    context.prepare(function)
    let parameters = function.parameters.map {
      "\(context.variable($0.id)): \(context.type(function.refinements[$0.id] ?? $0.type))"
    }.joined(separator: ", ")
    let generics = function.generics.isEmpty ? "" : "<" + function.generics.map {
      context.type(.parameter($0))
    }.joined(separator: ", ") + ">"
    let name = context.callable(function.id)
    let outputType = context.type(function.refinements["result"] ?? function.resultType)
    let signature = "\(name)\(generics)(\(parameters))"
    let application = "\(name)(\(function.parameters.map { context.variable($0.id) }.joined(separator: ", ")))"
    var lines = ["// Swift: \(function.sourceName)"]
    lines.append(function.isPure ? "function \(signature): \(outputType)"
      : "method \(signature) returns (\(context.result): \(outputType))")
    var requirements: [String] = []
    for parameter in function.parameters {
      if let domain = context.validity(context.variable(parameter.id), type: parameter.type) {
        requirements.append("  requires \(domain)")
      }
    }
    for requirement in function.requires {
      requirements.append("  requires \(try context.expression(requirement))")
    }
    lines += requirements
    if !function.decreases.isEmpty {
      lines.append("  decreases \(try function.decreases.map { try context.expression($0) }.joined(separator: ", "))")
    }
    var contractContext = context
    if function.isPure { contractContext.result = application }
    var postconditions: [String] = []
    if let domain = contractContext.validity(contractContext.result, type: function.resultType) {
      postconditions.append("  ensures \(domain)")
    }
    for postcondition in function.ensures { postconditions.append("  ensures \(try contractContext.expression(postcondition))") }
    let derived = function.isPure ? try? derivedLogicalBody(function.body, context: context) : nil
    let usesSlot = function.isPure && (derived == nil || options.logicalBodies[function.id] != nil)
    if function.isPure && !usesSlot && function.body.contains(where: dafnyContainsCollectionOperation) {
      // Collection definitions establish local source-safety and lambda beta facts.
      // Prove their source contracts here and export them to callers; merely
      // unfolding a higher-order body can lose those local proof facts.
      lines += postconditions
    }
    if function.isPure {
      let body = usesSlot ? "\(context.names.name(.pure(function.id)))(\(function.parameters.map { context.variable($0.id) }.joined(separator: ", ")))" : derived!
      lines += ["{", "  \(body)", "}", "by method {"]
    } else {
      lines += postconditions + ["{"]
    }
    var lowering = DafnyLowering(context: context, directReturns: function.isPure)
    lowering.localTypes = Dictionary(uniqueKeysWithValues: function.parameters.map { ($0.id, $0.type) })
    try lowering.statements(function.body)
    // The compiler requires a return on every terminating path. Preserve that
    // obligation instead of accepting Dafny's automatically initialized result.
    lowering.write("assert false;")
    lines += lowering.lines
    lines.append("}")
    if usesSlot {
      lines += ["", "function \(context.names.name(.pure(function.id)))\(generics)(\(parameters)): \(outputType)"] + requirements
      if let body = options.logicalBodies[function.id] { lines += ["{", body, "}"] }
    }
    if function.isPure && !postconditions.isEmpty {
      lines += ["", "lemma \(context.names.name(.ensures(function.id)))\(generics)(\(parameters))"] + requirements + postconditions + ["{", "}"]
    }
    declarations.append(lines.joined(separator: "\n"))
  }
  return "// Generated by LemmaSwift. Integer model: \(options.integerModel.rawValue).\n\n"
    + (options.includeSupport ? try emitDafnySupport(options: options, names: globalNames) + "\n\n" : "")
    + options.extraDeclarations + "\n"
    + declarations.joined(separator: "\n\n") + "\n"
}

func verifyDafny(_ source: String) throws -> String {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("lemmaswift-dafny-" + UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  let input = directory.appendingPathComponent("verification.dfy")
  try source.write(to: input, atomically: true, encoding: .utf8)
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = ["dafny", "verify", "--verification-time-limit", "30", input.path]
  process.currentDirectoryURL = directory
  let output = Pipe()
  process.standardOutput = output
  process.standardError = output
  try process.run()
  let data = output.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  let message = String(decoding: data, as: UTF8.self)
    .trimmingCharacters(in: .whitespacesAndNewlines)
  guard process.terminationReason == .exit, process.terminationStatus == 0 else {
    throw TranslationError(message.isEmpty ? "Dafny verification failed" : message)
  }
  return message
}
