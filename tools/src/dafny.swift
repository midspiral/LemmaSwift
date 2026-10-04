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

// Copied expression scopes share feature usage; each emitted function starts fresh.
final class DafnyFeatures {
  var collections = false
}

struct DafnyContext {
  var options: DafnyOptions
  var names: DafnyNameAllocator
  let features: DafnyFeatures
  var result = "res"
  var substitutions: [String: String] = [:]
  private var obligations: DafnyExpressionObligations?
  var checked: Bool { options.integerModel == .swiftChecked }

  init(options: DafnyOptions, names: DafnyNameAllocator? = nil, features: DafnyFeatures = .init()) {
    self.options = options
    self.names = names ?? dafnyGlobalNames(options.functions, options: options)
    self.features = features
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

// A callback's term and ordered source obligations share one traversal. Scoped
// captures keep branch guards and locally bound names inside their own formula.
private final class DafnyExpressionObligations {
  private var conditions: [String] = []
  var condition: String { conditions.isEmpty ? "true" : "(" + conditions.joined(separator: " && ") + ")" }
  func add(_ condition: String?) {
    if let condition, condition != "true" { conditions.append(condition) }
  }
  func capture<T>(_ body: () throws -> T) rethrows -> (T, String) {
    let saved = conditions
    conditions = []
    defer { conditions = saved }
    let value = try body()
    return (value, condition)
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
  "CollectionQueryReady", "CollectionQueryCallbackFacts", "CollectionFind",
  "CollectionEagerReady", "CollectionMap", "CollectionFilter",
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
  func checkedExpression(_ value: VerificationExpression) throws -> (term: String, safety: String) {
    var scope = self
    let collected = DafnyExpressionObligations()
    scope.obligations = collected
    let term = try scope.expression(value, execution: true)
    collected.add(validity(term, type: value.type))
    return (term, collected.condition)
  }

  private func collecting(_ body: () throws -> String) rethrows -> (String, String) {
    if let obligations { return try obligations.capture(body) }
    return (try body(), "true")
  }

  private func guarded(_ condition: String, _ body: () throws -> String) rethrows -> String {
    let (term, safety) = try collecting(body)
    if safety != "true" { obligations?.add("(\(condition) ==> \(safety))") }
    return term
  }

  private func integerObligation(_ term: String, type: VerificationType = .int) {
    if checked { obligations?.add(type == .uint8 ? "(0 <= \(term) <= 255)" : "(\(swiftIntMinimum) <= \(term) <= \(swiftIntMaximum))") }
  }

  // Contracts use mathematical arithmetic; execution opts into checked helpers.
  func expression(_ expression: VerificationExpression, execution: Bool = false) throws -> String {
    if obligations != nil {
      switch expression {
      case .quantified, .collectionOperation:
        throw TranslationError("nested collection operations and quantifiers are not supported in collection callbacks")
      default: break
      }
    }
    switch expression {
    case .variable(let id, _): return variable(id)
    case .integer(let value):
      let literal = try dafnyInteger(value)
      integerObligation(literal)
      return execution && checked ? "AsInt64(\(literal))" : literal
    case .typedInteger(let value, let type):
      let literal = try dafnyInteger(value)
      integerObligation(literal, type: type)
      return execution && checked ? "\(type == .uint8 ? "AsUInt8" : "AsInt64")(\(literal))" : literal
    case .text(let value):
      let term = dafnyTextLiteral(value)
      obligations?.add(validity(term, type: expression.type))
      return term
    case .boolean(let value): return value ? "true" : "false"
    case .unary(let operation, let operand, let type):
      guard ["!", "-"].contains(operation) else { throw TranslationError("unsupported unary operator '\(operation)'") }
      if operation == "-", case .integer(let digits) = operand {
        let literal = "(-\(try dafnyInteger(digits)))"
        integerObligation(literal, type: type)
        return execution && checked ? "AsInt64(\(literal))" : literal
      }
      var value = try self.expression(operand, execution: execution)
      if operation == "-" { integerObligation("(-\(value))", type: type) }
      if operation == "-", !execution && checked { value = "(\(value) as int)" }
      return execution && checked && operation == "-" ? "NegateInt64(\(value))" : "(\(operation)\(value))"
    case .binary(let operation, let lhs, let rhs, let type):
      var left = try self.expression(lhs, execution: execution)
      if ["&&", "||", "==>"].contains(operation) {
        let right = try guarded(operation == "||" ? "(!\(left))" : left) { try self.expression(rhs, execution: execution) }
        return "(\(left) \(try dafnyOperator(operation)) \(right))"
      }
      var right = try self.expression(rhs, execution: execution)
      if operation == "/" || operation == "%" {
        obligations?.add("(\(right) != 0)")
        if checked { obligations?.add("!(\(left) == \(swiftIntMinimum) && \(right) == -1)") }
        let function = execution && checked ? (operation == "/" ? "DivideInt64" : "RemainderInt64")
          : (operation == "/" ? "JSTruncDiv" : "JSRem")
        return "\(function)(\(left), \(right))"
      }
      if execution && checked && (type == .int || type == .uint8),
        let function = ["+": "AddInt64", "-": "SubtractInt64", "*": "MultiplyInt64"][operation] {
        integerObligation("(\(left) \(operation) \(right))", type: type)
        return "\(type == .uint8 ? function.replacingOccurrences(of: "Int64", with: "UInt8") : function)(\(left), \(right))"
      }
      if !execution && checked && ["+", "-", "*"].contains(operation) && type == .int {
        left = "(\(left) as int)"; right = "(\(right) as int)"
      }
      return "(\(left) \(try dafnyOperator(operation)) \(right))"
    case .count(let sequence):
      let count = "|\(try self.expression(sequence, execution: execution))|"
      integerObligation(count)
      return execution && checked ? "AsInt64(\(count))" : count
    case .index(let sequence, let index, _):
      let input = try self.expression(sequence, execution: execution), position = try self.expression(index, execution: execution)
      obligations?.add("(0 <= \(position) < |\(input)|)")
      return "\(input)[\(position)]"
    case .array(let values, _):
      return "[\(try values.map { try self.expression($0, execution: execution) }.joined(separator: ", "))]"
    case .call(let id, let arguments, _):
      guard isPure(id) else { throw TranslationError("a logical expression cannot call a non-pure method") }
      let values = try arguments.map { try self.expression($0, execution: execution) }
      if let obligations, let function = options.functions.first(where: { $0.id == id }) {
        guard function.parameters.count == values.count else { throw TranslationError("a collection callback call must match its selected callee parameters") }
        var callee = self
        callee.obligations = nil
        for (parameter, argument) in zip(function.parameters, values) {
          callee.substitutions[parameter.id] = argument
          obligations.add(validity(argument, type: parameter.type))
          if function.refinements[parameter.id] == .natural { obligations.add("(0 <= \(argument))") }
        }
        for requirement in function.requires { obligations.add(try callee.expression(requirement)) }
      }
      return "\(callable(id))(\(values.joined(separator: ", ")))"
    case .conditional(let condition, let yes, let no, _):
      let test = try self.expression(condition, execution: execution)
      let yes = try guarded(test) { try self.expression(yes, execution: execution) }
      let no = try guarded("(!\(test))") { try self.expression(no, execution: execution) }
      return "(if \(test) then \(yes) else \(no))"
    case .optionalMatch(let match):
      var scope = self
      let value = scope.fresh()
      let input = try scope.expression(match.input, execution: execution)
      let (absent, absentSafety) = try collecting { try scope.expression(match.absent, execution: execution) }
      if let binding = match.binding { scope.substitutions[binding.id] = value + ".value" }
      let (present, presentSafety) = try collecting { try scope.expression(match.present, execution: execution) }
      if presentSafety != "true" || absentSafety != "true" {
        obligations?.add("(var \(value) := \(input); if \(value).Some? then \(presentSafety) else \(absentSafety))")
      }
      return "(var \(value) := \(input); if \(value).Some? then \(present) else \(absent))"
    case .matched(let match, _):
      let input = try self.expression(match.input, execution: execution)
      var arms: [String] = [], safetyArms: [String] = []
      for arm in match.cases {
        var branch = self
        let bindings = arm.bindings.map { binding in
          let name = branch.fresh()
          if let binding { branch.substitutions[binding.id] = name }
          return name
        }
        let (body, safety) = try collecting { try branch.expression(arm.body, execution: execution) }
        let pattern = "case \(constructor(arm.constructorID))(\(bindings.joined(separator: ", "))) => "
        arms.append(pattern + body)
        safetyArms.append(pattern + safety)
      }
      obligations?.add("(match \(input) { \(safetyArms.joined(separator: " ")) })")
      return "(match \(input) { \(arms.joined(separator: " ")) })"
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
      let input = try self.expression(sequence, execution: execution)
      let begin = try lower.map { try self.expression($0, execution: execution) }, end = try upper.map { try self.expression($0, execution: execution) }
      obligations?.add("(0 <= \(begin ?? "0") <= \(end ?? "|\(input)|") <= |\(input)|)")
      return "\(input)[\(begin ?? "")..\(end ?? "")]"
    case .construct(let id, let arguments, _, let fieldOrder):
      let values = try arguments.map { try self.expression($0, execution: execution) }
      let ordered = fieldOrder.map { order in order.map { values[$0] } } ?? values
      return "\(constructor(id))(\(ordered.joined(separator: ", ")))"
    case .project(let base, let id, _):
      return "(\(try self.expression(base, execution: execution))).\(variable(id))"
    case .builtin(let operation, let arguments, let type):
      let values = try arguments.map { try self.expression($0, execution: execution) }
      switch operation {
      case "optional.value": obligations?.add("(\(values[0])).Some?")
      case "uint8.convert": obligations?.add("(0 <= \(values[0]) <= 255)")
      case "text.prefix", "text.dropFirst", "text.dropLast": obligations?.add("(0 <= \(values[1]))")
      case "dictionary.literal":
        for index in stride(from: 0, to: values.count, by: 2) {
          for previous in stride(from: 0, to: index, by: 2) { obligations?.add("(\(values[index]) != \(values[previous]))") }
        }
      default: break
      }
      let term = try builtin(operation, arguments: values, type: type, execution: execution)
      obligations?.add(validity(term, type: type))
      return term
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
      let call = try scope.collection(operation, input: stored, initial: initial)
      return "(\((bindings + call.statements).joined(separator: " ")) \(call.value))"
    }
  }
}

extension DafnyContext {
  // Both logical and executable calls snapshot captures and use the same callback.
  // Its exact source obligations stay separate from Dafny's partial-arrow domain.
  mutating func collection(_ operation: VerificationCollectionOperation, input: String,
    initial: String?, executable: Bool = false) throws -> (statements: [String], value: String) {
    features.collections = true
    var scope = self
    defer { names = scope.names }
    var lines: [String] = []
    for capture in operation.callback.captures {
      let snapshot = scope.fresh("queryCapture")
      lines.append("var \(snapshot): \(type(capture.type)) := \(variable(capture.id));")
      scope.substitutions[capture.id] = snapshot
    }
    let parameters = operation.callback.parameters.map { parameter in
      let name = scope.fresh("queryElement")
      scope.substitutions[parameter.id] = name
      return name
    }
    let types = operation.callback.parameters.map { type($0.type) }
    let domain = types.count == 1 ? types[0] : "(" + types.joined(separator: ", ") + ")"
    let bindings = zip(parameters, types).map { "\($0): \($1)" }.joined(separator: ", ")
    let arguments = parameters.joined(separator: ", ")
    let body = try scope.checkedExpression(operation.callback.body)
    let safe = scope.fresh("querySafety"), predicate = scope.fresh("queryPredicate")
    lines.append("\(executable ? "ghost " : "")var \(safe): \(domain) -> bool := ((\(bindings)) => \(body.safety));")
    lines.append("var \(predicate): \(domain) --> \(type(operation.callback.body.type)) := ((\(bindings)) requires \(body.safety) => \(body.term));")
    // Lemmas quantify outside the enclosing function, including over generic
    // types that may contain references. These are proved equations, not axioms.
    let lemma = parameters.count == 2 ? "CollectionReduceCallbackFacts" : "CollectionQueryCallbackFacts"
    lines.append("\(lemma)(((\(bindings)) => \(safe)(\(arguments)) == \(body.safety)));")
    lines.append("\(lemma)(((\(bindings)) => \(body.safety) ==> (\(predicate).requires(\(arguments)) && \(predicate)(\(arguments)) == \(body.term))));")
    var inputs = "\(input), \(predicate), \(safe), 0"
    let helper: String, ready: String, projection: String
    switch operation.kind {
    case .contains, .allSatisfy, .firstIndex:
      inputs += operation.kind == .allSatisfy ? ", false" : ", true"
      helper = "CollectionFind"; ready = "CollectionQueryReady"
      projection = operation.kind == .contains ? ".Some?" : operation.kind == .allSatisfy ? ".None?" : ""
    case .map, .filter:
      helper = operation.kind == .map ? "CollectionMap" : "CollectionFilter"
      ready = "CollectionEagerReady"; projection = ""
    case .reduce:
      guard let initial else { throw TranslationError("reduce requires an initial accumulator") }
      inputs += ", " + initial
      helper = "CollectionReduce"; ready = "CollectionReduceReady"; projection = ""
      lines.append("CollectionReduceTotalReady(\(inputs));")
    }
    if executable { lines.append("assert \(ready)(\(inputs));") }
    if operation.kind == .filter { lines.append("CollectionFilterFacts(\(inputs));") }
    return (lines, "\(helper)(\(inputs))\(projection)")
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
func emitDafnySupport(options: DafnyOptions = .init(), names: DafnyNameAllocator? = nil,
  features: DafnyFeatures = .init()) throws -> String {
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
  if dafnyUsesCollectionOperations(options, features: features) {
    result += emitDafnyCollectionOperationSupport()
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

// Modules without emitted collection operations keep their existing support unchanged.
// Raw logical overrides can reference the reserved helpers as well; recognize
// those conservatively without trying to parse authored Dafny proof text.
private func dafnyUsesCollectionOperations(_ options: DafnyOptions, features: DafnyFeatures) -> Bool {
  if features.collections { return true }
  let authored = Array(options.logicalBodies.values) + [options.extraDeclarations]
  return authored.contains { text in
    ["CollectionQueryReady", "CollectionQueryCallbackFacts", "CollectionFind",
      "CollectionEagerReady", "CollectionMap", "CollectionFilter", "CollectionFilterFacts",
      "CollectionReduceCallbackFacts", "CollectionReduceReady", "CollectionReduceTotalReady", "CollectionReduce"]
      .contains { text.contains($0) }
  }
}

// Exact source obligations remain ghost proof conditions. Recursive helpers
// preserve short-circuit queries and the actual left-fold accumulator states.
func emitDafnyCollectionOperationSupport() -> String {
  """
    ghost predicate CollectionQueryReady<T>(values: seq<T>, p: T --> bool, safe: T -> bool, i: int, stop: bool)
      requires 0 <= i <= |values|
      ensures (forall j: int :: i <= j < |values| ==> safe(values[j]) && p.requires(values[j])) ==> CollectionQueryReady(values, p, safe, i, stop)
      decreases |values| - i
    {
      i == |values| || (safe(values[i]) && p.requires(values[i]) &&
        (p(values[i]) == stop || CollectionQueryReady(values, p, safe, i + 1, stop)))
    }

    lemma CollectionQueryCallbackFacts<T>(facts: T -> bool)
      requires forall value: T :: facts(value)
      ensures forall value: T :: facts(value)
    { }

    lemma CollectionReduceCallbackFacts<A, T>(facts: (A, T) -> bool)
      requires forall accumulator: A, value: T :: facts(accumulator, value)
      ensures forall accumulator: A, value: T :: facts(accumulator, value)
    { }

    function CollectionFind<T>(values: seq<T>, p: T --> bool, ghost safe: T -> bool, i: int, stop: bool): Option<int>
      requires 0 <= i <= |values|
      requires CollectionQueryReady(values, p, safe, i, stop)
      ensures CollectionFind(values, p, safe, i, stop).Some? == (exists j: int :: i <= j < |values| && safe(values[j]) && p.requires(values[j]) && p(values[j]) == stop)
      ensures CollectionFind(values, p, safe, i, stop).Some? ==> i <= CollectionFind(values, p, safe, i, stop).value < |values|
      ensures CollectionFind(values, p, safe, i, stop).Some? ==> safe(values[CollectionFind(values, p, safe, i, stop).value]) && p.requires(values[CollectionFind(values, p, safe, i, stop).value]) && p(values[CollectionFind(values, p, safe, i, stop).value]) == stop
      ensures CollectionFind(values, p, safe, i, stop).Some? ==> forall j: int :: i <= j < CollectionFind(values, p, safe, i, stop).value ==> safe(values[j]) && p.requires(values[j]) && p(values[j]) != stop
      ensures CollectionFind(values, p, safe, i, stop).None? ==> forall j: int :: i <= j < |values| ==> safe(values[j]) && p.requires(values[j]) && p(values[j]) != stop
      decreases |values| - i
    {
      if i == |values| then None else if p(values[i]) == stop then Some(i) else CollectionFind(values, p, safe, i + 1, stop)
    }

    ghost predicate CollectionEagerReady<T, U>(values: seq<T>, p: T --> U, safe: T -> bool, i: int)
      requires 0 <= i <= |values|
    { forall j: int :: i <= j < |values| ==> safe(values[j]) && p.requires(values[j]) }

    function CollectionMap<T, U>(values: seq<T>, p: T --> U, ghost safe: T -> bool, i: int): seq<U>
      requires 0 <= i <= |values|
      requires CollectionEagerReady(values, p, safe, i)
      ensures |CollectionMap(values, p, safe, i)| == |values| - i
      ensures forall j: int :: 0 <= j < |values| - i ==> CollectionMap(values, p, safe, i)[j] == p(values[i + j])
    { seq(|values| - i, j requires 0 <= j < |values| - i => p(values[i + j])) }

    function CollectionFilter<T>(values: seq<T>, p: T --> bool, ghost safe: T -> bool, i: int): seq<T>
      requires 0 <= i <= |values|
      requires CollectionEagerReady(values, p, safe, i)
      ensures |CollectionFilter(values, p, safe, i)| <= |values| - i
      decreases |values| - i
    {
      if i == |values| then [] else (if p(values[i]) then [values[i]] else []) + CollectionFilter(values, p, safe, i + 1)
    }

    lemma {:induction false} CollectionFilterFacts<T>(values: seq<T>, p: T --> bool, safe: T -> bool, i: int)
      requires 0 <= i <= |values|
      requires CollectionEagerReady(values, p, safe, i)
      ensures forall element: T :: (element in CollectionFilter(values, p, safe, i)) == (element in values[i..] && safe(element) && p.requires(element) && p(element))
      ensures forall j: int :: 0 <= j < |CollectionFilter(values, p, safe, i)| ==> safe(CollectionFilter(values, p, safe, i)[j]) && p.requires(CollectionFilter(values, p, safe, i)[j]) && p(CollectionFilter(values, p, safe, i)[j])
      ensures (forall j: int :: i <= j < |values| ==> p(values[j])) ==> CollectionFilter(values, p, safe, i) == values[i..]
      ensures CollectionFilter(values, p, safe, |values|) == []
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

    lemma CollectionReduceTotalReady<T, A>(values: seq<T>, p: (A, T) --> A, safe: (A, T) -> bool, i: int, accumulator: A)
      requires 0 <= i <= |values|
      ensures (forall a: A, j: int :: i <= j < |values| ==> safe(a, values[j]) && p.requires(a, values[j])) ==> CollectionReduceReady(values, p, safe, i, accumulator)
      decreases |values| - i
    {
      if i < |values| && (forall a: A, j: int :: i <= j < |values| ==> safe(a, values[j]) && p.requires(a, values[j])) {
        CollectionReduceTotalReady(values, p, safe, i + 1, p(accumulator, values[i]));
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
    }
    """
}

func emitDafny(_ functions: [VerificationFunction], options requested: DafnyOptions = .init(),
  features collected: DafnyFeatures? = nil) throws -> String {
  guard !functions.isEmpty else { throw TranslationError("no verified functions found") }
  guard Set(functions.map(\.id)).count == functions.count else {
    throw TranslationError("duplicate compiler identity in verification input")
  }
  var options = requested
  let features = collected ?? DafnyFeatures()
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
    if function.isPure && !usesSlot && context.features.collections {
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
    features.collections = features.collections || context.features.collections
  }
  return "// Generated by LemmaSwift. Integer model: \(options.integerModel.rawValue).\n\n"
    + (options.includeSupport ? try emitDafnySupport(options: options, names: globalNames, features: features) + "\n\n" : "")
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
