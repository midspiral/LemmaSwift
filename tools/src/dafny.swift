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
    case .sequenceMap(let input, let index, let body):
      var scope = self
      let position = scope.fresh("i")
      scope.substitutions[index.id] = position
      let source = try scope.expression(input, execution: execution)
      // This map subset has no arithmetic or trapping operations. Its logical
      // scalar term has the same value; the explicit element type still proves
      // checked Int bounds without helper calls inside the constructor lambda.
      let mapped = try scope.expression(body)
      // The constructor fixes length and every element, including duplicates.
      // Its bounded lambda establishes indexing and checked-result obligations.
      return "(seq<\(scope.type(body.type))>(|\(source)|, \(position) requires 0 <= \(position) < |\(source)| => \(mapped)))"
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
