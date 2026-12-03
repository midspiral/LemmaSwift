import Foundation

struct DafnyOptions {
  var integerModel: VerificationIntegerModel = .swiftChecked
  var names: [String: String] = [:]
  var logicalBodies: [String: String] = [:]
  var extraDeclarations = ""
  var includeSupport = true
  var functions: [VerificationFunction] = []
  var datatypes: [VerificationDatatype] = []
  var opaqueTypes: [VerificationOpaqueType] = []
  var textProfile = "asciiNoCR"
  var textLiterals: [String] = []
}

struct DafnyContext {
  var options: DafnyOptions
  var names: DafnyNameAllocator
  var result = "res"
  var substitutions: [String: String] = [:]
  var oldSelfSubstitution: (id: String, name: String)? = nil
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
    if id == "result.success" { return "Ok" }
    if id == "result.failure" { return "Err" }
    return names.name(.declaration(id))
  }

  func type(_ type: VerificationType) -> String {
    switch type {
    case .int: checked ? "SwiftInt" : "int"
    case .natural: "nat"
    case .bool: "bool"
    case .void: "()"
    case .uint8: "SwiftUInt8"
    case .fixedInt(let kind): kind.dafnyTypeName
    case .data: "SwiftData"
    case .uuid: "SwiftUUID"
    case .opaque(let id, _): datatype(id)
    case .anyError: "SwiftAnyError"
    case .text: "SwiftText"
    case .textIndex: "SwiftTextIndex"
    case .character: "SwiftCharacter"
    case .optional(let value): "Option<\(self.type(value))>"
    case .result(let success, let failure): "SwiftResult<\(self.type(success)), \(self.type(failure))>"
    case .range(let value): "SwiftRange<\(self.type(value))>"
    case .closedRange(let value): "SwiftClosedRange<\(self.type(value))>"
    case .set(let element): "\(checked ? "SwiftSet" : "set")<\(self.type(element))>"
    case .dictionary(let key, let value): "\(checked ? "SwiftMap" : "map")<\(self.type(key)), \(self.type(value))>"
    case .nominal(let id, let args):
      args.isEmpty ? datatype(id) : "\(datatype(id))<\(args.map { self.type($0) }.joined(separator: ", "))>"
    case .parameter(let name): names.name(.typeParameter(name))
    case .sequence(let element), .arraySlice(let element): "\(checked ? "SwiftArray" : "seq")<\(self.type(element))>"
    case .tuple(let elements): "(\(elements.map { self.type($0) }.joined(separator: ", ")))"
    }
  }

  func validity(_ value: String, type: VerificationType, nested: Bool = false, visited: Set<String> = []) -> String? {
    guard checked else { return nil }
    switch type {
    case .int, .natural: return nested ? nil : "(\(swiftIntMinimum) <= \(value) <= \(swiftIntMaximum))"
    case .uint8: return nested ? nil : "(0 <= \(value) <= 255)"
    case .fixedInt(let kind): return nested ? nil : "(\(kind.minLiteral) <= \(value) <= \(kind.maxLiteral))"
    case .data: return "(|\(value).bytes| <= \(swiftIntMaximum) && 0 <= \(value).startIndex && \(value).startIndex + |\(value).bytes| <= \(swiftIntMaximum))"
    case .bool, .void, .uuid, .opaque, .anyError, .parameter, .text, .textIndex, .character, .range, .closedRange: return nil
    case .optional(let wrapped):
      guard let inner = validity("(\(value)).value", type: wrapped, nested: true, visited: visited) else { return nil }
      return "((\(value)).Some? ==> \(inner))"
    case .result(let success, let failure):
      var clauses: [String] = []
      if let ok = validity("(\(value)).value", type: success, nested: true, visited: visited) {
        clauses.append("((\(value)).Ok? ==> \(ok))")
      }
      if let err = validity("(\(value)).error", type: failure, nested: true, visited: visited) {
        clauses.append("((\(value)).Err? ==> \(err))")
      }
      return clauses.isEmpty ? nil : "(\(clauses.joined(separator: " && ")))"
    case .tuple(let elements):
      let clauses = elements.enumerated().compactMap { index, element in
        validity("(\(value)).\(index)", type: element, nested: true, visited: visited)
      }
      return clauses.isEmpty ? nil : "(\(clauses.joined(separator: " && ")))"
    case .nominal(let id, let args):
      guard !visited.contains(id),
            let shape = options.datatypes.first(where: { $0.id == id }),
            shape.constructors.count == 1,
            shape.generics.count == args.count else { return nil }
      let subst = Dictionary(uniqueKeysWithValues: zip(shape.generics, args))
      let nextVisited = visited.union([id])
      let clauses = shape.constructors[0].fields.compactMap { field -> String? in
        let fieldType = subst.isEmpty ? field.type : field.type.substituting(subst)
        let fieldName = names.name(.declaration(field.id))
        return validity("(\(value)).\(fieldName)", type: fieldType, nested: true, visited: nextVisited)
      }
      return clauses.isEmpty ? nil : "(\(clauses.joined(separator: " && ")))"
    case .set, .dictionary: return "(|\(value)| <= \(swiftIntMaximum))"
    case .sequence(let element), .arraySlice(let element):
      let length = "(|\(value)| <= \(swiftIntMaximum))"
      var scope = self
      let index = scope.fresh("i")
      guard let domain = scope.validity("\(value)[\(index)]", type: element, nested: nested, visited: visited) else { return length }
      return "(\(length) && (forall \(index): int :: 0 <= \(index) < |\(value)| ==> \(domain)))"
    }
  }

  mutating func fresh(_ prefix: String = "tmp") -> String { names.fresh(prefix) }

  mutating func prepare(_ function: VerificationFunction) {
    names.resetCounter()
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
      case .declare(let id, _), .bind(let id, _, _), .refinedBind(let id, _, _), .ghostBind(let id, _, _): bind(id)
      case .mutatingCall(_, _, _, _, let result):
        if let result { bind(result.id) }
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
      case .forRange(let id, _, _, _, _, let body), .forSequence(let id, _, _, _, _, let body):
        bind(id); bind(body)
      case .doCatch(let body, let errorParam, let catchBody):
        bind(body); bind(errorParam.id); bind(catchBody)
      case .labeledBlock(_, let body):
        bind(body)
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

  mutating func resetCounter() {
    counter = 0
  }

  /// Allocate a datatype destructor/field name scoped to its owning datatype.
  /// It does not occupy the global function/local namespace, and constructors of
  /// the same datatype share a destructor spelling when their Dafny types match.
  mutating func registerField(_ id: DafnyNameID, name: String) {
    assigned[id] = name
  }

  func name(_ id: DafnyNameID) -> String {
    guard let name = assigned[id] else { preconditionFailure("Unallocated Dafny identity: \(id)") }
    return name
  }
}

func dafnyGlobalNames(_ functions: [VerificationFunction], options: DafnyOptions) -> DafnyNameAllocator {
  var names = DafnyNameAllocator()
  for opaque in options.opaqueTypes {
    names.allocate(.declaration(opaque.id), preferred: options.names[opaque.id] ?? opaque.name)
  }
  for shape in options.datatypes {
    names.allocate(.declaration(shape.id), preferred: options.names[shape.id] ?? shape.name)
    for constructor in shape.constructors {
      names.allocate(.declaration(constructor.id), preferred: options.names[constructor.id] ?? constructor.name)
    }
    // Datatype destructors are scoped per datatype in Dafny, not globally.
    var destructorTypes: [String: VerificationType] = [:]
    var datatypeCounter = 0
    for constructor in shape.constructors {
      var usedInConstructor = Set<String>()
      for field in constructor.fields {
        let base = dafnySourceName(options.names[field.id] ?? "field")
        let chosen: String
        if !usedInConstructor.contains(base),
           (destructorTypes[base] == nil || destructorTypes[base] == field.type) {
          chosen = base
        } else {
          var candidate = "\(base)\(datatypeCounter)"
          datatypeCounter += 1
          while usedInConstructor.contains(candidate)
            || (destructorTypes[candidate] != nil && destructorTypes[candidate] != field.type)
            || dafnyKeywords.contains(candidate) {
            candidate = "\(base)\(datatypeCounter)"
            datatypeCounter += 1
          }
          chosen = candidate
        }
        usedInConstructor.insert(chosen)
        destructorTypes[chosen] = field.type
        names.registerField(.declaration(field.id), name: chosen)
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
  "SwiftSet", "SwiftMap", "SwiftUInt8", "SwiftUInt16", "SwiftUInt32", "SwiftUInt64",
  "SwiftInt32", "SwiftInt64", "SwiftUInt", "SwiftData", "MakeSwiftData", "SwiftUUID", "SwiftRange", "SwiftClosedRange", "MakeRange", "MakeClosedRange",
  "SeqLastIndexFrom", "SeqLastIndex",
  "Option", "Some", "None", "SwiftResult", "Ok", "Err", "SwiftAnyError", "AnyError", "erasedErr", "MapAddUnique",
  "AsUInt8", "AsSwiftUInt16", "AsSwiftUInt32", "AsSwiftUInt64", "AsSwiftInt32", "AsSwiftInt64", "AsSwiftUInt",
  "Pow2", "BitAndNat", "BitOrBounded", "BitXorBounded", "BitShrNat",
  "BitAnd8", "BitOr8", "BitXor8", "BitShl8", "BitShr8",
  "BitAnd16", "BitOr16", "BitXor16", "BitShl16", "BitShr16",
  "BitAnd32", "BitOr32", "BitXor32", "BitShl32", "BitShr32",
  "BitAnd64", "BitOr64", "BitXor64", "BitShl64", "BitShr64",
  "BitAndInt", "BitOrInt", "BitXorInt", "BitShlInt", "BitShrInt",
  "AddUInt8", "SubtractUInt8", "MultiplyUInt8", "DivideUInt8", "RemainderUInt8", "IsASCII", "IsASCIIWithoutCR",
  "UTF8ScalarLength", "UTF8Length", "UTF8LengthAdditive", "NFC", "IsNFC", "NFCConcatCongruence",
  "ConcatString", "StringChars", "SwiftText", "SwiftCharacter", "IsDecimalText", "DigitChar", "NatToString",
  "IntToString", "BoolToString", "Flatten", "FlattenLengthBound", "IsCluster", "Clusters",
  "GraphemeCount", "HasPrefix", "HasSuffix", "ClustersOfPrefix", "ClustersOfSuffix", "MinInt",
  "PrefixClusters", "DropFirstClusters", "DropLastClusters", "FirstCluster", "LastCluster",
  "ContainsIn", "ContainsInIff", "ContainsCluster", "TextSequenceContains",
  "DropFirst", "PrefixSeq", "SuffixSeq", "ReverseSeq", "SeqToSet", "ParseAsciiDigits", "ParseAsciiSigned",
  "AsciiDigitValue", "ParseAsciiRadixDigits", "ParseAsciiRadixSigned", "AsciiUpperChar", "AsciiUppercased", "AsciiLexLess", "AsciiLexLessStrictTotalOrder",
  "SwiftTextIndex", "SeqMap", "SeqCompactMap", "MapFromSeq", "SeqFilter", "SeqFirst", "SeqFirstIndex", "Perm", "OpaqueText",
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
      if let bounds = type.fixedBounds { return execution ? "\(bounds.asHelper)(\(literal))" : literal }
      return execution && checked ? "AsInt64(\(literal))" : literal
    case .text(let value): return dafnyTextLiteral(value, profile: options.textProfile)
    case .boolean(let value): return value ? "true" : "false"
    case .unary(let operation, let operand, let type):
      guard ["!", "-"].contains(operation) else { throw TranslationError("unsupported unary operator '\(operation)'") }
      if operation == "-", case .integer(let digits) = operand {
        let literal = "(-\(try dafnyInteger(digits)))"
        if let bounds = type.fixedBounds { return execution ? "\(bounds.asHelper)(\(literal))" : literal }
        return execution && checked ? "AsInt64(\(literal))" : literal
      }
      if operation == "-", case .typedInteger(let digits, _) = operand {
        let literal = "(-\(try dafnyInteger(digits)))"
        if let bounds = type.fixedBounds { return execution ? "\(bounds.asHelper)(\(literal))" : literal }
        return execution && checked ? "AsInt64(\(literal))" : literal
      }
      var value = try self.expression(operand, execution: execution)
      if operation == "-", !execution && (checked || type.fixedBounds != nil) { value = "(\(value) as int)" }
      if execution && operation == "-" {
        if let bounds = type.fixedBounds { return "\(bounds.asHelper)(-\(value))" }
        if checked { return "NegateInt64(\(value))" }
      }
      return "(\(operation)\(value))"
    case .binary(let operation, let lhs, let rhs, let type):
      var left = try self.expression(lhs, execution: execution)
      var right = try self.expression(rhs, execution: execution)
      if operation == "/" || operation == "%" {
        if execution && type == .uint8 {
          return "\(operation == "/" ? "DivideUInt8" : "RemainderUInt8")(\(left), \(right))"
        }
        if execution, let bounds = type.fixedBounds {
          let fn = operation == "/" ? "JSTruncDiv" : "JSRem"
          return "\(bounds.asHelper)(\(fn)(\(left), \(right)))"
        }
        let function = execution && checked ? (operation == "/" ? "DivideInt64" : "RemainderInt64")
          : (operation == "/" ? "JSTruncDiv" : "JSRem")
        return "\(function)(\(left), \(right))"
      }
      if execution && type == .uint8,
        let function = ["+": "AddUInt8", "-": "SubtractUInt8", "*": "MultiplyUInt8"][operation] {
        return "\(function)(\(left), \(right))"
      }
      if execution, let bounds = type.fixedBounds, ["+", "-", "*"].contains(operation) {
        return "\(bounds.asHelper)((\(left) as int) \(try dafnyOperator(operation)) (\(right) as int))"
      }
      if execution && checked && type == .int,
        let function = ["+": "AddInt64", "-": "SubtractInt64", "*": "MultiplyInt64"][operation] {
        return "\(function)(\(left), \(right))"
      }
      if ["&", "|", "^", "<<", ">>"].contains(operation) {
        return try bitwiseHelperCall(operation: operation, left: left, right: right, type: type)
      }
      if !execution && (checked || type.fixedBounds != nil) && ["+", "-", "*"].contains(operation) && type.isIntegerLike {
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
    case .letIn(let param, let value, let body):
      var scope = self
      let bound = scope.fresh()
      let loweredValue = try scope.expression(value, execution: execution)
      scope.substitutions[param.id] = bound
      return "(var \(bound) := \(loweredValue); \(try scope.expression(body, execution: execution)))"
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
      let receiver = try self.expression(base, execution: execution)
      if id.hasPrefix("tuple#") {
        return "(\(receiver)).\(id.dropFirst("tuple#".count))"
      }
      return "(\(receiver)).\(variable(id))"
    case .collectionClosure(let op, let sequence, let parameter, let body, _):
      var scope = self
      let seqExpr = try scope.expression(sequence, execution: execution)
      switch op {
      case .allSatisfy:
        if case .boolean(let constant) = body {
          return constant ? "true" : "(|\(seqExpr)| == 0)"
        }
        let idx = scope.fresh("i")
        scope.substitutions[parameter.id] = "(\(seqExpr))[\(idx)]"
        let bodyExpr = try scope.expression(body, execution: false)
        return "(forall \(idx): int {:nowarn} :: 0 <= \(idx) < |\(seqExpr)| ==> \(bodyExpr))"
      case .containsWhere:
        if case .boolean(let constant) = body {
          return constant ? "(|\(seqExpr)| > 0)" : "false"
        }
        let idx = scope.fresh("i")
        scope.substitutions[parameter.id] = "(\(seqExpr))[\(idx)]"
        let bodyExpr = try scope.expression(body, execution: false)
        return "(exists \(idx): int {:nowarn} :: 0 <= \(idx) < |\(seqExpr)| && \(bodyExpr))"
      case .map:
        let idx = scope.fresh("i")
        let paramName = scope.fresh("x")
        scope.substitutions[parameter.id] = paramName
        let bodyExpr = try scope.expression(body, execution: false)
        return "seq(|\(seqExpr)|, \(idx) requires 0 <= \(idx) < |\(seqExpr)| => var \(paramName) := (\(seqExpr))[\(idx)]; \(bodyExpr))"
      case .compactMap:
        let paramName = scope.fresh("x")
        scope.substitutions[parameter.id] = paramName
        let bodyExpr = try scope.expression(body, execution: false)
        return "SeqCompactMap(\(seqExpr), (\(paramName): \(scope.type(parameter.type))) => \(bodyExpr))"
      case .filter:
        let paramName = scope.fresh("x")
        scope.substitutions[parameter.id] = paramName
        let bodyExpr = try scope.expression(body, execution: false)
        return "SeqFilter(\(seqExpr), (\(paramName): \(scope.type(parameter.type))) => \(bodyExpr))"
      case .firstWhere:
        let paramName = scope.fresh("x")
        scope.substitutions[parameter.id] = paramName
        let bodyExpr = try scope.expression(body, execution: false)
        return "SeqFirst(\(seqExpr), (\(paramName): \(scope.type(parameter.type))) => \(bodyExpr))"
      case .firstIndexWhere:
        let paramName = scope.fresh("x")
        scope.substitutions[parameter.id] = paramName
        let bodyExpr = try scope.expression(body, execution: false)
        return "SeqFirstIndex(\(seqExpr), (\(paramName): \(scope.type(parameter.type))) => \(bodyExpr))"
      case .lastIndexWhere:
        let paramName = scope.fresh("x")
        scope.substitutions[parameter.id] = paramName
        let bodyExpr = try scope.expression(body, execution: false)
        return "SeqLastIndex(\(seqExpr), (\(paramName): \(scope.type(parameter.type))) => \(bodyExpr))"
      }
    case .zipMap(let lhs, let rhs, let leftParam, let rightParam, let body, _):
      var scope = self
      let a = try scope.expression(lhs, execution: execution)
      let b = try scope.expression(rhs, execution: execution)
      let aTmp = scope.fresh("za")
      let bTmp = scope.fresh("zb")
      let nTmp = scope.fresh("zn")
      let idx = scope.fresh("zi")
      let x = scope.fresh("zx")
      let y = scope.fresh("zy")
      scope.substitutions[leftParam.id] = x
      scope.substitutions[rightParam.id] = y
      let mapped = try scope.expression(body, execution: false)
      return "(var \(aTmp) := \(a); var \(bTmp) := \(b); var \(nTmp) := if |\(aTmp)| <= |\(bTmp)| then |\(aTmp)| else |\(bTmp)|; seq(\(nTmp), \(idx) requires 0 <= \(idx) < \(nTmp) => (var \(x) := \(aTmp)[\(idx)]; var \(y) := \(bTmp)[\(idx)]; \(mapped))))"
    case .dictionaryMerge(let lhs, let rhs, let leftParam, let rightParam, let body, _):
      var scope = self
      let a = try scope.expression(lhs, execution: execution)
      let b = try scope.expression(rhs, execution: execution)
      let k = scope.fresh("k")
      let x = scope.fresh("x")
      let y = scope.fresh("y")
      scope.substitutions[leftParam.id] = x
      scope.substitutions[rightParam.id] = y
      let combined = try scope.expression(body, execution: false)
      let comp = "(map \(k) | \(k) in (\(a)).Keys + (\(b)).Keys :: if \(k) in (\(a)) && \(k) in (\(b)) then (var \(x) := (\(a))[\(k)]; var \(y) := (\(b))[\(k)]; \(combined)) else if \(k) in (\(a)) then (\(a))[\(k)] else (\(b))[\(k)])"
      if checked {
        let m = scope.fresh("m")
        return "(var \(m) := \(comp); MapKeysUnionBound(\(m), \(a), \(b)); \(m))"
      }
      return comp
    case .builtin(let operation, let arguments, let type):
      if operation == "spec.old", arguments.count == 1 {
        guard let oldSub = oldSelfSubstitution else {
          throw TranslationError("\\old(...) requires a mutating method pre-state")
        }
        var oldCtx = self
        oldCtx.substitutions[oldSub.id] = oldSub.name
        return try oldCtx.expression(arguments[0], execution: execution)
      }
      return try builtin(operation, arguments: arguments.map { try self.expression($0, execution: execution) }, type: type,
        execution: execution)
    case .tryPropagate:
      throw TranslationError("try propagation requires statement-level lowering")
    case .tryOptional(let inner, _, let flatten):
      var scope = self
      let tmp = scope.fresh()
      let innerStr = try scope.expression(inner, execution: execution)
      let okVal = flatten ? "\(tmp).value" : "Some(\(tmp).value)"
      return "(var \(tmp) := \(innerStr); if \(tmp).Ok? then \(okVal) else None)"
    }
  }
}

extension DafnyContext {
  func builtin(_ operation: String, arguments a: [String], type: VerificationType,
    execution: Bool = false) throws -> String {
    if let text = try dafnyTextOperation(operation, a, profile: options.textProfile) { return text }
    switch operation {
    case "void.unit" where a.isEmpty: return "()"
    case "optional.none" where a.isEmpty: return "None"
    case "optional.some" where a.count == 1: return "Some(\(a[0]))"
    case "optional.isSome" where a.count == 1: return "(\(a[0])).Some?"
    case "optional.value" where a.count == 1: return "(\(a[0])).value"
    case "result.success" where a.count == 1: return "Ok(\(a[0]))"
    case "result.failure" where a.count == 1: return "Err(\(a[0]))"
    case "error.erase" where a.count == 1:
      return execution ? "AnyError" : "(var erasedErr := \(a[0]); AnyError)"
    case "result.isSuccess" where a.count == 1: return "(\(a[0])).Ok?"
    case "result.value" where a.count == 1: return "(\(a[0])).value"
    case "result.error" where a.count == 1: return "(\(a[0])).error"
    case "uint8.convert" where a.count == 1: return "AsUInt8(\(a[0]))"
    case "int.convert" where a.count == 1: return execution && checked ? "AsInt64(\(a[0]))" : "(\(a[0]) as int)"
    case "fixed.convert" where a.count == 1:
      if let bounds = type.fixedBounds { return "\(bounds.asHelper)(\(a[0]))" }
      return execution && checked ? "AsInt64(\(a[0]))" : "(\(a[0]) as int)"
    case "fixed.bitPattern" where a.count == 1:
      if let bounds = type.fixedBounds {
        if bounds.isSigned {
          return "\(bounds.asHelper)(var bpVal := (\(a[0]) as int); if bpVal <= \(bounds.max) then bpVal else bpVal - \(bounds.mod))"
        } else {
          return "\(bounds.asHelper)(var bpVal := (\(a[0]) as int); if bpVal >= 0 then bpVal else bpVal + \(bounds.mod))"
        }
      }
      if type == .int {
        let expr = "(var bpVal := (\(a[0]) as int); if bpVal <= \(swiftIntMaximum) then bpVal else bpVal - 18446744073709551616)"
        return execution && checked ? "AsInt64\(expr)" : expr
      }
      throw TranslationError("unsupported fixed.bitPattern target type")
    case "fixed.exactly" where a.count == 1:
      if case .optional(let inner) = type {
        if let bounds = inner.fixedBounds {
          return "(if \(bounds.min) <= (\(a[0]) as int) <= \(bounds.max) then Some(\(bounds.asHelper)(\(a[0]))) else None)"
        }
        if inner == .int {
          return checked
            ? "(if \(swiftIntMinimum) <= (\(a[0]) as int) <= \(swiftIntMaximum) then Some(AsInt64(\(a[0]))) else None)"
            : "Some(\(a[0]) as int)"
        }
      }
      throw TranslationError("unsupported fixed.exactly target type")
    case "fixed.addOverflow" where a.count == 2:
      if case .tuple(let elems) = type, elems.count == 2 {
        let (minL, maxL, modL) = intBoundsOrInt64(elems[0])
        return "(var rawVal := (\(a[0]) as int) + (\(a[1]) as int); if \(minL) <= rawVal <= \(maxL) then (rawVal, false) else if rawVal > \(maxL) then (rawVal - \(modL), true) else (rawVal + \(modL), true))"
      }
      throw TranslationError("unsupported fixed.addOverflow type")
    case "fixed.subOverflow" where a.count == 2:
      if case .tuple(let elems) = type, elems.count == 2 {
        let (minL, maxL, modL) = intBoundsOrInt64(elems[0])
        return "(var rawVal := (\(a[0]) as int) - (\(a[1]) as int); if \(minL) <= rawVal <= \(maxL) then (rawVal, false) else if rawVal > \(maxL) then (rawVal - \(modL), true) else (rawVal + \(modL), true))"
      }
      throw TranslationError("unsupported fixed.subOverflow type")
    case "fixed.advanced" where a.count == 2:
      if let bounds = type.fixedBounds {
        return "\(bounds.asHelper)((\(a[0]) as int) + (\(a[1]) as int))"
      }
      return execution && checked ? "AsInt64((\(a[0]) as int) + (\(a[1]) as int))" : "((\(a[0]) as int) + (\(a[1]) as int))"
    case "int.isMultiple" where a.count == 2:
      return "(if \(a[1]) == 0 then \(a[0]) == 0 else JSRem(\(a[0]), \(a[1])) == 0)"
    case "range.make" where a.count == 2: return "MakeRange(\(a[0]), \(a[1]))"
    case "closedRange.make" where a.count == 2: return "MakeClosedRange(\(a[0]), \(a[1]))"
    case "range.lowerBound" where a.count == 1: return "(\(a[0])).lowerBound"
    case "range.upperBound" where a.count == 1: return "(\(a[0])).upperBound"
    case "range.contains" where a.count == 2: return "((\(a[0])).lowerBound <= \(a[1]) && \(a[1]) < (\(a[0])).upperBound)"
    case "closedRange.contains" where a.count == 2: return "((\(a[0])).lowerBound <= \(a[1]) && \(a[1]) <= (\(a[0])).upperBound)"
    case "range.isEmpty" where a.count == 1: return "((\(a[0])).lowerBound == (\(a[0])).upperBound)"
    case "data.empty" where a.isEmpty: return "MakeSwiftData([], 0)"
    case "data.zeroFilled" where a.count == 1: return "MakeSwiftData(seq(\(a[0]), _ => 0), 0)"
    case "data.fromBytes" where a.count == 1: return "MakeSwiftData(\(a[0]), 0)"
    case "data.bytes" where a.count == 1: return "(\(a[0])).bytes"
    case "data.count" where a.count == 1:
      return execution && checked ? "AsInt64(|(\(a[0])).bytes|)" : "|(\(a[0])).bytes|"
    case "data.isEmpty" where a.count == 1: return "(|(\(a[0])).bytes| == 0)"
    case "data.startIndex" where a.count == 1: return "(\(a[0])).startIndex"
    case "data.endIndex" where a.count == 1: return "((\(a[0])).startIndex + |(\(a[0])).bytes|)"
    case "data.index" where a.count == 2: return "(\(a[0])).bytes[(\(a[1])) - (\(a[0])).startIndex]"
    case "data.slice" where a.count == 3:
      return "MakeSwiftData((\(a[0])).bytes[(\(a[1])) - (\(a[0])).startIndex .. (\(a[2])) - (\(a[0])).startIndex], \(a[1]))"
    case "data.sliceTo" where a.count == 2:
      return "MakeSwiftData((\(a[0])).bytes[.. (\(a[1])) - (\(a[0])).startIndex], (\(a[0])).startIndex)"
    case "data.sliceFrom" where a.count == 2:
      return "MakeSwiftData((\(a[0])).bytes[(\(a[1])) - (\(a[0])).startIndex ..], \(a[1]))"
    case "data.concat" where a.count == 2: return "MakeSwiftData((\(a[0])).bytes + (\(a[1])).bytes, 0)"
    case "data.concatSeq" where a.count == 2: return "MakeSwiftData((\(a[0])).bytes + (\(a[1])), 0)"
    case "data.appendByte" where a.count == 2: return "MakeSwiftData((\(a[0])).bytes + [\(a[1])], (\(a[0])).startIndex)"
    case "data.appendData" where a.count == 2: return "MakeSwiftData((\(a[0])).bytes + (\(a[1])).bytes, (\(a[0])).startIndex)"
    case "data.removeFirst" where a.count == 1: return "MakeSwiftData((\(a[0])).bytes[1..], (\(a[0])).startIndex)"
    case "data.removeFirstN" where a.count == 2: return "MakeSwiftData((\(a[0])).bytes[\(a[1])..], (\(a[0])).startIndex)"
    case "data.firstByte" where a.count == 1: return "(\(a[0])).bytes[0]"
    case "data.prefix" where a.count == 2: return "MakeSwiftData(PrefixSeq((\(a[0])).bytes, \(a[1])), (\(a[0])).startIndex)"
    case "data.dropFirst" where a.count == 2: return "MakeSwiftData(DropFirst((\(a[0])).bytes, \(a[1])), (\(a[0])).startIndex + MinInt(\(a[1]), |(\(a[0])).bytes|))"
    case "data.equal" where a.count == 2: return "((\(a[0])).bytes == (\(a[1])).bytes)"
    case "data.shiftOptionalIndex" where a.count == 2:
      return "(if (\(a[1])).Some? then Some((\(a[0])).startIndex + (\(a[1])).value) else None)"
    case "set.literal": return "{\(a.joined(separator: ", "))}"
    case "set.fromSeq" where a.count == 1: return "SeqToSet(\(a[0]))"
    case "set.contains" where a.count == 2: return "(\(a[1]) in \(a[0]))"
    case "set.union" where a.count == 2: return "(\(a[0]) + \(a[1]))"
    case "set.intersection" where a.count == 2: return "(\(a[0]) * \(a[1]))"
    case "set.subtracting" where a.count == 2: return "(\(a[0]) - \(a[1]))"
    case "set.isSubset" where a.count == 2: return "(\(a[0]) <= \(a[1]))"
    case "set.isSuperset" where a.count == 2: return "(\(a[0]) >= \(a[1]))"
    case "set.isStrictSubset" where a.count == 2: return "(\(a[0]) < \(a[1]))"
    case "set.isStrictSuperset" where a.count == 2: return "(\(a[0]) > \(a[1]))"
    case "set.isDisjoint" where a.count == 2: return "(\(a[0]) !! \(a[1]))"
    case "dictionary.distinctLiteral":
      guard a.count % 2 == 0 else { throw TranslationError("dictionary literal requires key/value pairs") }
      guard case .dictionary(let keyType, let valType) = type else {
        throw TranslationError("dictionary literal requires Dictionary type")
      }
      if a.count <= 16 {
        let entries = stride(from: 0, to: a.count, by: 2).map { "\(a[$0]) := \(a[$0 + 1])" }
        return "map[\(entries.joined(separator: ", "))]"
      }
      let pairs = stride(from: 0, to: a.count, by: 2).map { "(\(a[$0]), \(a[$0 + 1]))" }
      var chunks: [String] = []
      for start in stride(from: 0, to: pairs.count, by: 8) {
        let end = min(start + 8, pairs.count)
        chunks.append("[\(pairs[start..<end].joined(separator: ", "))]")
      }
      func concatBalanced(_ slice: ArraySlice<String>) -> String {
        if slice.count == 1 { return slice.first! }
        let mid = slice.startIndex + slice.count / 2
        return "(\(concatBalanced(slice[..<mid])) + \(concatBalanced(slice[mid...])))"
      }
      return "MapFromSeq<\(self.type(keyType)), \(self.type(valType))>(\(concatBalanced(chunks[...])))"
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
    case "dictionary.updateKey" where a.count == 3:
      return "(\(a[0])[\(a[1]) := \(a[2])])"
    case "dictionary.removeKey" where a.count == 2:
      return "(\(a[0]) - {\(a[1])})"
    case "dictionary.keys" where a.count == 1: return "(\(a[0])).Keys"
    case "dictionary.contains" where a.count == 2: return "(\(a[1]) in \(a[0]))"
    case "collection.isEmpty" where a.count == 1: return "(|\(a[0])| == 0)"
    case "collection.count" where a.count == 1:
      return execution && checked ? "AsInt64(|\(a[0])|)" : "|\(a[0])|"
    case "array.concat" where a.count == 2: return "(\(a[0]) + \(a[1]))"
    case "array.repeating" where a.count == 2: return "seq(\(a[1]), _ => \(a[0]))"
    case "array.fromSlice" where a.count == 1: return a[0]
    case "array.insertAt" where a.count == 3:
      return "(\(a[0])[..\(a[2])] + [\(a[1])] + \(a[0])[\(a[2])..])"
    case "array.removeAt" where a.count == 2:
      return "(\(a[0])[..\(a[1])] + \(a[0])[\(a[1]) + 1..])"
    case "array.first" where a.count == 1: return "(if |\(a[0])| > 0 then Some(\(a[0])[0]) else None)"
    case "array.last" where a.count == 1: return "(if |\(a[0])| > 0 then Some(\(a[0])[|\(a[0])| - 1]) else None)"
    case "array.contains" where a.count == 2: return "(\(a[1]) in \(a[0]))"
    case "array.dropFirst" where a.count == 2: return "DropFirst(\(a[0]), \(a[1]))"
    case "seq.reversed" where a.count == 1: return "ReverseSeq(\(a[0]))"
    case "char.literal" where a.count == 1:
      return "((\(a[0]))[0] as SwiftCharacter)"
    case "text.parseInt" where a.count == 1:
      guard case .optional(let target) = type else {
        throw TranslationError("text.parseInt requires an Optional integer result type")
      }
      if target == .int {
        if !checked { return "ParseAsciiSigned(\(a[0]))" }
        return "(var parsedVal := ParseAsciiSigned(\(a[0])); if parsedVal.Some? && \(swiftIntMinimum) <= parsedVal.value <= \(swiftIntMaximum) then Some(AsInt64(parsedVal.value)) else None)"
      } else if target == .uint8 {
        return "(var parsedVal := ParseAsciiSigned(\(a[0])); if parsedVal.Some? && 0 <= parsedVal.value <= 255 then Some(AsUInt8(parsedVal.value)) else None)"
      } else if case .fixedInt(let kind) = target {
        return "(var parsedVal := ParseAsciiSigned(\(a[0])); if parsedVal.Some? && \(kind.minLiteral) <= parsedVal.value <= \(kind.maxLiteral) then Some(\(kind.asHelperName)(parsedVal.value)) else None)"
      }
      throw TranslationError("Unsupported text.parseInt target type")
    case "text.parseIntRadix" where a.count == 2:
      guard case .optional(let target) = type else {
        throw TranslationError("text.parseIntRadix requires an Optional integer result type")
      }
      if target == .int {
        if !checked { return "ParseAsciiRadixSigned(\(a[0]), \(a[1]))" }
        return "(var parsedVal := ParseAsciiRadixSigned(\(a[0]), \(a[1])); if parsedVal.Some? && \(swiftIntMinimum) <= parsedVal.value <= \(swiftIntMaximum) then Some(AsInt64(parsedVal.value)) else None)"
      } else if target == .uint8 {
        return "(var parsedVal := ParseAsciiRadixSigned(\(a[0]), \(a[1])); if parsedVal.Some? && 0 <= parsedVal.value <= 255 then Some(AsUInt8(parsedVal.value)) else None)"
      } else if case .fixedInt(let kind) = target {
        return "(var parsedVal := ParseAsciiRadixSigned(\(a[0]), \(a[1])); if parsedVal.Some? && \(kind.minLiteral) <= parsedVal.value <= \(kind.maxLiteral) then Some(\(kind.asHelperName)(parsedVal.value)) else None)"
      }
      throw TranslationError("Unsupported text.parseIntRadix target type")
    case "array.prefix" where a.count == 2: return "PrefixSeq(\(a[0]), \(a[1]))"
    case "array.suffix" where a.count == 2: return "SuffixSeq(\(a[0]), \(a[1]))"
    case "tuple.make": return "(\(a.joined(separator: ", ")))"
    case "seq.perm" where a.count == 2: return "Perm(\(a[0]), \(a[1]))"
    default: throw TranslationError("unsupported modeled operation '\(operation)'")
    }
  }
}

func bitwiseHelperCall(operation: String, left: String, right: String, type: VerificationType) throws -> String {
  let opName: String
  switch operation {
  case "&": opName = "BitAnd"
  case "|": opName = "BitOr"
  case "^": opName = "BitXor"
  case "<<": opName = "BitShl"
  case ">>": opName = "BitShr"
  default: throw TranslationError("unsupported bitwise operator '\(operation)'")
  }
  let suffix: String
  switch type {
  case .uint8: suffix = "8"
  case .fixedInt(.uint16): suffix = "16"
  case .fixedInt(.uint32): suffix = "32"
  case .fixedInt(.uint64), .fixedInt(.uint): suffix = "64"
  case .int, .fixedInt(.int64), .fixedInt(.int32): suffix = "Int"
  default: throw TranslationError("unsupported bitwise operand type")
  }
  return "\(opName)\(suffix)(\(left), \(right))"
}

private func intBoundsOrInt64(_ type: VerificationType) -> (String, String, String) {
  if let bounds = type.fixedBounds { return (bounds.min, bounds.max, bounds.mod) }
  return (swiftIntMinimum, swiftIntMaximum, "18446744073709551616")
}

private func isAtomicLogicalExpression(_ expr: VerificationExpression) -> Bool {
  switch expr {
  case .variable, .integer, .typedInteger, .text, .boolean: return true
  default: return false
  }
}

private func countUses(_ id: String, in expr: VerificationExpression) -> Int {
  switch expr {
  case .variable(let name, _): return name == id ? 1 : 0
  case .integer, .typedInteger, .text, .boolean: return 0
  case .unary(_, let operand, _), .count(let operand), .project(let operand, _, _):
    return countUses(id, in: operand)
  case .binary(_, let lhs, let rhs, _), .index(let lhs, let rhs, _):
    return countUses(id, in: lhs) + countUses(id, in: rhs)
  case .call(_, let args, _), .array(let args, _), .construct(_, let args, _, _), .builtin(_, let args, _):
    return args.reduce(0) { $0 + countUses(id, in: $1) }
  case .conditional(let c, let y, let n, _):
    return countUses(id, in: c) + countUses(id, in: y) + countUses(id, in: n)
  case .letIn(let param, let value, let body):
    return countUses(id, in: value) + (param.id == id ? 0 : countUses(id, in: body))
  case .optionalMatch(let m):
    let inPresent = m.binding?.id == id ? 0 : countUses(id, in: m.present)
    return countUses(id, in: m.input) + inPresent + countUses(id, in: m.absent)
  case .matched(let m, _):
    return countUses(id, in: m.input) + m.cases.reduce(0) { acc, c in
      c.bindings.contains(where: { $0?.id == id }) ? acc : acc + countUses(id, in: c.body)
    }
  case .quantified(_, let params, let body):
    return params.contains(where: { $0.id == id }) ? 0 : countUses(id, in: body)
  case .slice(let seq, let lo, let hi, _):
    return countUses(id, in: seq) + (lo.map { countUses(id, in: $0) } ?? 0) + (hi.map { countUses(id, in: $0) } ?? 0)
  case .collectionClosure(_, let seq, let param, let body, _):
    return countUses(id, in: seq) + (param.id == id ? 0 : countUses(id, in: body))
  case .dictionaryMerge(let lhs, let rhs, let lp, let rp, let body, _),
    .zipMap(let lhs, let rhs, let lp, let rp, let body, _):
    return countUses(id, in: lhs) + countUses(id, in: rhs)
      + ((lp.id == id || rp.id == id) ? 0 : countUses(id, in: body))
  case .tryPropagate(let inner, _, _), .tryOptional(let inner, _, _):
    return countUses(id, in: inner)
  }
}

private func containsTryPropagate(_ expr: VerificationExpression) -> Bool {
  switch expr {
  case .tryPropagate: return true
  case .variable, .integer, .typedInteger, .text, .boolean: return false
  case .unary(_, let op, _), .count(let op), .project(let op, _, _), .tryOptional(let op, _, _):
    return containsTryPropagate(op)
  case .binary(_, let l, let r, _), .index(let l, let r, _):
    return containsTryPropagate(l) || containsTryPropagate(r)
  case .call(_, let args, _), .array(let args, _), .construct(_, let args, _, _), .builtin(_, let args, _):
    return args.contains(where: containsTryPropagate)
  case .conditional(let c, let y, let n, _):
    return containsTryPropagate(c) || containsTryPropagate(y) || containsTryPropagate(n)
  case .letIn(_, let value, let body):
    return containsTryPropagate(value) || containsTryPropagate(body)
  case .optionalMatch(let m):
    return containsTryPropagate(m.input) || containsTryPropagate(m.present) || containsTryPropagate(m.absent)
  case .matched(let m, _):
    return containsTryPropagate(m.input) || m.cases.contains { containsTryPropagate($0.body) }
  case .quantified(_, _, let body):
    return containsTryPropagate(body)
  case .slice(let seq, let lo, let hi, _):
    return containsTryPropagate(seq) || (lo.map(containsTryPropagate) ?? false) || (hi.map(containsTryPropagate) ?? false)
  case .collectionClosure(_, let seq, _, let body, _):
    return containsTryPropagate(seq) || containsTryPropagate(body)
  case .dictionaryMerge(let lhs, let rhs, _, _, let body, _),
    .zipMap(let lhs, let rhs, _, _, let body, _):
    return containsTryPropagate(lhs) || containsTryPropagate(rhs) || containsTryPropagate(body)
  }
}

/// CPS lowering for expressions that may contain `tryPropagate` inside a `//@ pure` throwing function.
private func lowerPureExpression(_ expr: VerificationExpression, context: DafnyContext,
  cont: (String, DafnyContext) throws -> String?) throws -> String? {
  if !containsTryPropagate(expr) {
    return try cont(try context.expression(expr), context)
  }
  switch expr {
  case .tryPropagate(let inner, let successType, let targetErrorType):
    return try lowerPureExpression(inner, context: context) { innerStr, ctx in
      var scope = ctx
      let tmp = scope.fresh("tryRes")
      guard let tail = try cont(successType == .void ? "()" : "\(tmp).value", scope) else { return nil }
      let errExpr: String
      if targetErrorType == .anyError, case .result(_, let srcErr) = inner.type, srcErr != .anyError {
        errExpr = "AnyError"
      } else {
        errExpr = "\(tmp).error"
      }
      return "(var \(tmp) := \(innerStr); if \(tmp).Err? then Err(\(errExpr)) else \(tail))"
    }
  case .unary(let op, let operand, let type):
    return try lowerPureExpression(operand, context: context) { opStr, ctx in
      var scope = ctx
      let ph = "#pure_u:\(scope.fresh())"
      scope.substitutions[ph] = opStr
      return try cont(try scope.expression(.unary(op, .variable(ph, operand.type), type)), ctx)
    }
  case .binary(let op, let lhs, let rhs, let type):
    if op == "&&" || op == "||" {
      return try lowerPureExpression(lhs, context: context) { lStr, ctx1 in
        var scope = ctx1
        let lTmp = scope.fresh("sc")
        guard let rhsDone = try lowerPureExpression(rhs, context: scope, cont: { rStr, ctx2 in
          try cont(rStr, ctx2)
        }) else { return nil }
        guard let shortDone = try cont(op == "&&" ? "false" : "true", scope) else { return nil }
        return "(var \(lTmp) := \(lStr); if \(op == "&&" ? lTmp : "!" + lTmp) then \(rhsDone) else \(shortDone))"
      }
    }
    return try lowerPureExpression(lhs, context: context) { lStr, ctx1 in
      try lowerPureExpression(rhs, context: ctx1) { rStr, ctx2 in
        var scope = ctx2
        let lp = "#pure_l:\(scope.fresh())"
        let rp = "#pure_r:\(scope.fresh())"
        scope.substitutions[lp] = lStr
        scope.substitutions[rp] = rStr
        return try cont(try scope.expression(.binary(op, .variable(lp, lhs.type), .variable(rp, rhs.type), type)), ctx2)
      }
    }
  case .conditional(let cond, let yes, let no, _):
    return try lowerPureExpression(cond, context: context) { cStr, ctx1 in
      guard let yesDone = try lowerPureExpression(yes, context: ctx1, cont: cont),
        let noDone = try lowerPureExpression(no, context: ctx1, cont: cont) else { return nil }
      return "(if \(cStr) then \(yesDone) else \(noDone))"
    }
  case .letIn(let param, let value, let body):
    return try lowerPureExpression(value, context: context) { vStr, ctx1 in
      var scope = ctx1
      let bound = scope.fresh()
      scope.substitutions[param.id] = bound
      guard let bodyDone = try lowerPureExpression(body, context: scope, cont: cont) else { return nil }
      return "(var \(bound) := \(vStr); \(bodyDone))"
    }
  case .call(let id, let args, let type):
    return try lowerPureExpressions(args, context: context) { loweredArgs, ctx in
      var scope = ctx
      let placeholders = zip(args, loweredArgs).map { arg, str -> VerificationExpression in
        let ph = "#pure_a:\(scope.fresh())"
        scope.substitutions[ph] = str
        return .variable(ph, arg.type)
      }
      return try cont(try scope.expression(.call(id, placeholders, type)), ctx)
    }
  case .construct(let id, let args, let type, let fieldOrder):
    return try lowerPureExpressions(args, context: context) { loweredArgs, ctx in
      var scope = ctx
      let placeholders = zip(args, loweredArgs).map { arg, str -> VerificationExpression in
        let ph = "#pure_c:\(scope.fresh())"
        scope.substitutions[ph] = str
        return .variable(ph, arg.type)
      }
      return try cont(try scope.expression(.construct(id, placeholders, type, fieldOrder: fieldOrder)), ctx)
    }
  case .array(let args, _):
    return try lowerPureExpressions(args, context: context) { loweredArgs, ctx in
      try cont("[\(loweredArgs.joined(separator: ", "))]", ctx)
    }
  case .builtin(let op, let args, let type):
    return try lowerPureExpressions(args, context: context) { loweredArgs, ctx in
      try cont(try ctx.builtin(op, arguments: loweredArgs, type: type, execution: false), ctx)
    }
  case .project(let base, let id, let type):
    return try lowerPureExpression(base, context: context) { baseStr, ctx in
      var scope = ctx
      let ph = "#pure_p:\(scope.fresh())"
      scope.substitutions[ph] = baseStr
      return try cont(try scope.expression(.project(.variable(ph, base.type), id, type)), ctx)
    }
  case .index(let seq, let idx, _):
    return try lowerPureExpression(seq, context: context) { sStr, ctx1 in
      try lowerPureExpression(idx, context: ctx1) { iStr, ctx2 in
        try cont("(\(sStr))[\(iStr)]", ctx2)
      }
    }
  case .count(let seq):
    return try lowerPureExpression(seq, context: context) { sStr, ctx in
      try cont("|\(sStr)|", ctx)
    }
  default:
    return nil
  }
}

private func lowerPureExpressions(_ exprs: [VerificationExpression], context: DafnyContext,
  acc: [String] = [], cont: ([String], DafnyContext) throws -> String?) throws -> String? {
  guard let first = exprs.first else { return try cont(acc, context) }
  let rest = Array(exprs.dropFirst())
  return try lowerPureExpression(first, context: context) { val, ctx in
    try lowerPureExpressions(rest, context: ctx, acc: acc + [val], cont: cont)
  }
}

private func countUses(_ id: String, in statements: [VerificationStatement]) -> Int {
  var total = 0
  for (index, stmt) in statements.enumerated() {
    switch stmt {
    case .returned(let v):
      if let v { total += countUses(id, in: v) }
      return total
    case .thrown(let v):
      total += countUses(id, in: v)
      return total
    case .discard(let v):
      total += countUses(id, in: v)
    case .declare(let target, _):
      if target == id { return total }
    case .bind(let target, _, let v), .refinedBind(let target, _, let v), .assign(let target, let v):
      total += countUses(id, in: v)
      if target == id { return total }
    case .pathUpdate(let target, let steps, let v):
      if target == id { total += 1 }
      for step in steps {
        if case .index(let idx, _) = step { total += countUses(id, in: idx) }
      }
      total += countUses(id, in: v)
      if target == id { return total }
    case .update(let target, let idx, let v), .insert(let target, let v, let idx):
      if target == id { total += 1 }
      total += countUses(id, in: idx) + countUses(id, in: v)
      if target == id { return total }
    case .remove(let target, let v), .append(let target, let v),
      .setInsert(let target, let v), .setRemove(let target, let v),
      .dictionaryRemove(let target, let v):
      if target == id { total += 1 }
      total += countUses(id, in: v)
      if target == id { return total }
    case .dictionaryUpdate(let target, let k, let v):
      if target == id { total += 1 }
      total += countUses(id, in: k) + countUses(id, in: v)
      if target == id { return total }
    case .branch(let c, let yes, let no):
      let after = Array(statements.dropFirst(index + 1))
      return total + countUses(id, in: c) + countUses(id, in: yes + after) + countUses(id, in: no + after)
    case .matched(let m):
      let after = Array(statements.dropFirst(index + 1))
      var branchTotal = total + countUses(id, in: m.input)
      for c in m.cases {
        if !c.bindings.contains(where: { $0?.id == id }) {
          branchTotal += countUses(id, in: c.body + after)
        }
      }
      return branchTotal
    case .optionalMatch(let m):
      let after = Array(statements.dropFirst(index + 1))
      let inPresent = m.binding?.id == id ? 0 : countUses(id, in: m.present + after)
      return total + countUses(id, in: m.input) + inPresent + countUses(id, in: m.absent + after)
    default: break
    }
  }
  return total
}

// Symbolic derivation lowers supported pure statements into a linear Dafny
// expression using `var` let-bindings whenever a non-atomic local is referenced
// more than once along derived control paths, preventing exponential blowup while
// avoiding unnecessary nested `var` wrappers on single-use temporaries.
func derivedLogicalBody(_ body: [VerificationStatement], context: DafnyContext,
  wrappingOk: Bool = false, voidDefaultOk: Bool = false) throws -> String? {
  guard let first = body.first else { return voidDefaultOk ? "Ok(())" : nil }
  let rest = Array(body.dropFirst())
  let scope = context

  func bindValue(_ id: String, rhs: String, atomic: Bool = false, inScope current: DafnyContext) throws -> String? {
    var nextScope = current
    let uses = countUses(id, in: rest)
    if atomic || uses <= 1 {
      nextScope.substitutions[id] = rhs
      return try derivedLogicalBody(rest, context: nextScope, wrappingOk: wrappingOk, voidDefaultOk: voidDefaultOk)
    }
    let bound = nextScope.fresh(nextScope.options.names[id] ?? "v")
    nextScope.substitutions[id] = bound
    guard let tail = try derivedLogicalBody(rest, context: nextScope, wrappingOk: wrappingOk, voidDefaultOk: voidDefaultOk) else { return nil }
    return "(var \(bound) := \(rhs); \(tail))"
  }

  switch first {
  case .returned(let value):
    if wrappingOk {
      guard let value else { return "Ok(())" }
      return try lowerPureExpression(value, context: scope) { val, _ in "Ok(\(val))" }
    }
    guard let value else { return nil }
    return try scope.expression(value)
  case .thrown(let value):
    return try lowerPureExpression(value, context: scope) { val, _ in "Err(\(val))" }
  case .discard(let value):
    return try lowerPureExpression(value, context: scope) { _, ctx in
      try derivedLogicalBody(rest, context: ctx, wrappingOk: wrappingOk, voidDefaultOk: voidDefaultOk)
    }
  case .declare:
    break
  case .bind(let id, _, let value), .refinedBind(let id, _, let value), .assign(let id, let value):
    return try lowerPureExpression(value, context: scope) { rhs, ctx in
      try bindValue(id, rhs: rhs, atomic: isAtomicLogicalExpression(value), inScope: ctx)
    }
  case .pathUpdate(let id, let steps, let value):
    return try lowerPureExpression(value, context: scope) { rhs, ctx in
      let updated = try functionalPathUpdate(root: ctx.variable(id), steps: steps, rhs: rhs, context: ctx)
      return try bindValue(id, rhs: updated, inScope: ctx)
    }
  case .mutatingCall, .doCatch:
    return nil
  case .update(let id, let index, let value):
    return try bindValue(id, rhs: "\(scope.variable(id))[\(try scope.expression(index)) := \(try scope.expression(value))]", inScope: scope)
  case .insert(let id, let value, let index):
    let base = scope.variable(id)
    let position = try scope.expression(index)
    let inserted = try scope.expression(value)
    return try bindValue(id, rhs: "(\(base)[..\(position)] + [\(inserted)] + \(base)[\(position)..])", inScope: scope)
  case .remove(let id, let index):
    let base = scope.variable(id)
    let position = try scope.expression(index)
    return try bindValue(id, rhs: "(\(base)[..\(position)] + \(base)[\(position) + 1..])", inScope: scope)
  case .append(let id, let value):
    return try lowerPureExpression(value, context: scope) { rhs, ctx in
      try bindValue(id, rhs: "(\(ctx.variable(id)) + [\(rhs)])", inScope: ctx)
    }
  case .setInsert(let id, let value):
    return try bindValue(id, rhs: "(\(scope.variable(id)) + {\(try scope.expression(value))})", inScope: scope)
  case .setRemove(let id, let value):
    return try bindValue(id, rhs: "(\(scope.variable(id)) - {\(try scope.expression(value))})", inScope: scope)
  case .dictionaryUpdate(let id, let key, let value):
    return try bindValue(id, rhs: "\(scope.variable(id))[\(try scope.expression(key)) := \(try scope.expression(value))]", inScope: scope)
  case .dictionaryRemove(let id, let key):
    return try bindValue(id, rhs: "(\(scope.variable(id)) - {\(try scope.expression(key))})", inScope: scope)
  case .branch(let condition, let yes, let no):
    return try lowerPureExpression(condition, context: scope) { condStr, ctx in
      guard let positive = try derivedLogicalBody(yes + rest, context: ctx, wrappingOk: wrappingOk, voidDefaultOk: voidDefaultOk),
        let negative = try derivedLogicalBody(no + rest, context: ctx, wrappingOk: wrappingOk, voidDefaultOk: voidDefaultOk) else { return nil }
      return "(if \(condStr) then \(positive) else \(negative))"
    }
  case .matched(let match):
    return try lowerPureExpression(match.input, context: scope) { inputStr, ctx in
      var arms: [String] = []
      for arm in match.cases {
        var branch = ctx
        let bindings = arm.bindings.map { binding in
          let name = branch.fresh()
          if let binding { branch.substitutions[binding.id] = name }
          return name
        }
        guard let value = try derivedLogicalBody(arm.body + rest, context: branch, wrappingOk: wrappingOk, voidDefaultOk: voidDefaultOk) else { return nil }
        arms.append("case \(ctx.constructor(arm.constructorID))(\(bindings.joined(separator: ", "))) => \(value)")
      }
      return "(match \(inputStr) { \(arms.joined(separator: " ")) })"
    }
  case .optionalMatch(let match):
    return try lowerPureExpression(match.input, context: scope) { inputStr, ctx in
      var inner = ctx
      let value = inner.fresh()
      guard let absent = try derivedLogicalBody(match.absent + rest, context: inner, wrappingOk: wrappingOk, voidDefaultOk: voidDefaultOk) else { return nil }
      if let binding = match.binding { inner.substitutions[binding.id] = value + ".value" }
      guard let present = try derivedLogicalBody(match.present + rest, context: inner, wrappingOk: wrappingOk, voidDefaultOk: voidDefaultOk) else { return nil }
      return "(var \(value) := \(inputStr); if \(value).Some? then \(present) else \(absent))"
    }
  case .asserted, .runtimeAssert, .assumed, .ghostBind, .ghostAssign: break
  case .loop, .forRange, .forSequence, .broken, .continued, .labeledBlock, .breakLabel: return nil
  }
  return try derivedLogicalBody(rest, context: scope, wrappingOk: wrappingOk, voidDefaultOk: voidDefaultOk)
}

func functionalPathUpdate(root: String, steps: [VerificationPathStep], rhs: String, context: DafnyContext) throws -> String {
  var prefixes = [root]
  var loweredIndices: [String?] = []
  for step in steps {
    let parent = prefixes.last!
    switch step {
    case .field(let fieldID, _):
      prefixes.append("(\(parent)).\(context.variable(fieldID))")
      loweredIndices.append(nil)
    case .index(let indexExpr, _):
      let idx = try context.expression(indexExpr)
      prefixes.append("(\(parent))[\(idx)]")
      loweredIndices.append(idx)
    }
  }
  var current = rhs
  for i in stride(from: steps.count - 1, through: 0, by: -1) {
    let parent = prefixes[i]
    switch steps[i] {
    case .field(let fieldID, _):
      current = "(\(parent)).(\(context.variable(fieldID)) := \(current))"
    case .index:
      current = "(\(parent))[\(loweredIndices[i]!) := \(current)]"
    }
  }
  return current
}

private struct DafnySupportNeeds {
  var seqLastIndex = false
  var seqCompactMap = false
  var mapUnion = false
  var ranges = false
  var data = false
  var uuid = false
  var anyError = false
  var characters = false
  var textIndex = false
  var asciiUppercased = false
  var asciiLexLess = false
  var reverseSeq = false
  var seqToSet = false
  var parseAsciiInt = false
  var parseAsciiRadix = false
  var fixedInts: Set<FixedIntKind> = []
  var bitwiseWidths: Set<Int> = []

  static func collect(options: DafnyOptions) -> DafnySupportNeeds {
    var needs = DafnySupportNeeds()
    for shape in options.datatypes {
      for ctor in shape.constructors {
        for field in ctor.fields { needs.visit(type: field.type) }
      }
    }
    for fn in options.functions {
      for param in fn.parameters { needs.visit(type: param.type) }
      needs.visit(type: fn.resultType)
      if let err = fn.errorType { needs.visit(type: err) }
      for (_, refined) in fn.refinements { needs.visit(type: refined) }
      for req in fn.requires { needs.visit(expr: req) }
      for ens in fn.ensures { needs.visit(expr: ens) }
      for dec in fn.decreases { needs.visit(expr: dec) }
      needs.visit(statements: fn.body)
    }
    return needs
  }

  private mutating func visit(type: VerificationType) {
    switch type {
    case .data: data = true
    case .uuid: uuid = true
    case .anyError: anyError = true
    case .range(let inner), .closedRange(let inner): ranges = true; visit(type: inner)
    case .character: characters = true
    case .textIndex: textIndex = true
    case .fixedInt(let kind): fixedInts.insert(kind)
    case .optional(let inner), .sequence(let inner), .arraySlice(let inner), .set(let inner):
      visit(type: inner)
    case .result(let s, let f): visit(type: s); visit(type: f)
    case .dictionary(let k, let v): visit(type: k); visit(type: v)
    case .nominal(_, let args): for arg in args { visit(type: arg) }
    case .tuple(let elems): for elem in elems { visit(type: elem) }
    case .int, .natural, .bool, .void, .uint8, .text, .parameter, .opaque: break
    }
  }

  private mutating func visit(statements: [VerificationStatement]) {
    for stmt in statements {
      switch stmt {
      case .declare(_, let t): visit(type: t)
      case .bind(_, let t, let e), .refinedBind(_, let t, let e), .ghostBind(_, let t, let e):
        visit(type: t); visit(expr: e)
      case .assign(_, let e), .ghostAssign(_, let e), .discard(let e),
           .asserted(let e), .assumed(let e), .runtimeAssert(let e), .thrown(let e),
           .remove(_, let e), .append(_, let e), .setInsert(_, let e), .setRemove(_, let e),
           .dictionaryRemove(_, let e):
        visit(expr: e)
      case .update(_, let i, let v), .insert(_, let i, let v), .dictionaryUpdate(_, let i, let v):
        visit(expr: i); visit(expr: v)
      case .returned(let e): if let e { visit(expr: e) }
      case .pathUpdate(_, let steps, let e):
        for step in steps {
          switch step {
          case .field(_, let t): visit(type: t)
          case .index(let idx, let t): visit(expr: idx); visit(type: t)
          }
        }
        visit(expr: e)
      case .mutatingCall(_, let steps, _, let args, let bind):
        for step in steps {
          switch step {
          case .field(_, let t): visit(type: t)
          case .index(let idx, let t): visit(expr: idx); visit(type: t)
          }
        }
        for arg in args { visit(expr: arg) }
        if let bind { visit(type: bind.type) }
      case .branch(let c, let y, let n):
        visit(expr: c); visit(statements: y); visit(statements: n)
      case .matched(let m):
        visit(expr: m.input)
        for arm in m.cases {
          for b in arm.bindings.compactMap({ $0 }) { visit(type: b.type) }
          visit(statements: arm.body)
        }
      case .optionalMatch(let m):
        visit(expr: m.input)
        if let b = m.binding { visit(type: b.type) }
        visit(statements: m.present); visit(statements: m.absent)
      case .loop(let c, let invs, let decs, let body):
        visit(expr: c)
        for inv in invs { visit(expr: inv) }
        for dec in decs { visit(expr: dec) }
        visit(statements: body)
      case .forRange(_, let lo, let hi, _, let invs, let body):
        visit(expr: lo); visit(expr: hi)
        for inv in invs { visit(expr: inv) }
        visit(statements: body)
      case .forSequence(_, _, let elemType, let seq, let invs, let body):
        visit(type: elemType); visit(expr: seq)
        for inv in invs { visit(expr: inv) }
        visit(statements: body)
      case .doCatch(let body, let err, let catchBody):
        visit(type: err.type); visit(statements: body); visit(statements: catchBody)
      case .labeledBlock(_, let body):
        visit(statements: body)
      case .breakLabel, .broken, .continued: break
      }
    }
  }

  private mutating func visit(expr: VerificationExpression) {
    visit(type: expr.type)
    switch expr {
    case .variable, .integer, .typedInteger, .text, .boolean: break
    case .unary(_, let op, _): visit(expr: op)
    case .binary(let op, let lhs, let rhs, let type):
      visit(expr: lhs); visit(expr: rhs)
      if ["&", "|", "^", "<<", ">>"].contains(op) {
        switch type {
        case .uint8: bitwiseWidths.insert(8)
        case .fixedInt(.uint16): bitwiseWidths.insert(16); fixedInts.insert(.uint16)
        case .fixedInt(.uint32): bitwiseWidths.insert(32); fixedInts.insert(.uint32)
        case .fixedInt(.uint64), .fixedInt(.uint): bitwiseWidths.insert(64); fixedInts.insert(.uint64)
        default: bitwiseWidths.insert(0)
        }
      }
    case .count(let s): visit(expr: s)
    case .index(let s, let i, _): visit(expr: s); visit(expr: i)
    case .array(let elems, _): for e in elems { visit(expr: e) }
    case .call(_, let args, _): for a in args { visit(expr: a) }
    case .builtin(let op, let args, _):
      if op == "text.chars" || op == "text.appendChar" || op == "text.fromChar" || op == "text.first" || op == "text.charAtIndex" || op == "char.literal" { characters = true }
      if op == "text.uppercased" { asciiUppercased = true }
      if op == "text.less" || op == "text.greater" || op == "text.lessOrEqual" || op == "text.greaterOrEqual" { asciiLexLess = true }
      if op == "text.startIndex" || op == "text.endIndex" || op == "text.indexOffset"
        || op == "text.slicePrefix" || op == "text.sliceSuffix" || op == "text.sliceRange" || op == "text.charAtIndex" { textIndex = true }
      if op == "seq.reversed" { reverseSeq = true }
      if op == "set.fromSeq" { seqToSet = true }
      if op == "text.parseInt" { parseAsciiInt = true }
      if op == "text.parseIntRadix" { parseAsciiRadix = true }
      if op == "dictionary.distinctLiteral" && args.count > 16 { mapUnion = true }
      for a in args { visit(expr: a) }
    case .conditional(let c, let y, let n, _): visit(expr: c); visit(expr: y); visit(expr: n)
    case .letIn(let p, let v, let b): visit(type: p.type); visit(expr: v); visit(expr: b)
    case .optionalMatch(let m):
      visit(expr: m.input)
      if let b = m.binding { visit(type: b.type) }
      visit(expr: m.present); visit(expr: m.absent)
    case .matched(let m, _):
      visit(expr: m.input)
      for arm in m.cases {
        for b in arm.bindings.compactMap({ $0 }) { visit(type: b.type) }
        visit(expr: arm.body)
      }
    case .quantified(_, let params, let body):
      for p in params { visit(type: p.type) }
      visit(expr: body)
    case .slice(let s, let lo, let hi, _):
      visit(expr: s)
      if let lo { visit(expr: lo) }
      if let hi { visit(expr: hi) }
    case .construct(_, let args, _, _): for a in args { visit(expr: a) }
    case .project(let base, _, _): visit(expr: base)
    case .collectionClosure(let op, let seq, let param, let body, _):
      if op == .lastIndexWhere { seqLastIndex = true }
      if op == .compactMap { seqCompactMap = true }
      visit(expr: seq); visit(type: param.type); visit(expr: body)
    case .dictionaryMerge(let lhs, let rhs, let lp, let rp, let body, _),
    .zipMap(let lhs, let rhs, let lp, let rp, let body, _):
      visit(expr: lhs); visit(expr: rhs); visit(type: lp.type); visit(type: rp.type); visit(expr: body)
    case .tryPropagate(let inner, let s, let e):
      visit(expr: inner); visit(type: s); visit(type: e)
    case .tryOptional(let inner, let r, _):
      visit(expr: inner); visit(type: r)
    }
  }
}

// The truncating definitions retain LemmaScript's names for portable proof additions.
// They are the proven, nonnegative-quotient definitions from the previous backend.
func emitDafnySupport(options: DafnyOptions = .init(), names: DafnyNameAllocator? = nil) throws -> String {
  let needs = DafnySupportNeeds.collect(options: options)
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

    function DropFirst<T>(s: seq<T>, n: int): seq<T>
      requires n >= 0
    {
      if n >= |s| then [] else s[n..]
    }

    function PrefixSeq<T>(s: seq<T>, n: int): seq<T>
      requires n >= 0
    {
      if n >= |s| then s else s[..n]
    }

    function SuffixSeq<T>(s: seq<T>, n: int): seq<T>
      requires n >= 0
    {
      if n >= |s| then s else s[|s| - n..]
    }

    predicate Perm<T(==)>(a: seq<T>, b: seq<T>)
    {
      multiset(a) == multiset(b)
    }

    function SeqFilter<T>(s: seq<T>, p: T -> bool): seq<T>
      ensures |SeqFilter(s, p)| <= |s|
      ensures forall x {:nowarn} :: x in SeqFilter(s, p) ==> x in s && p(x)
      ensures forall x {:nowarn} :: x in s && p(x) ==> x in SeqFilter(s, p)
      decreases |s|
    {
      if |s| == 0 then []
      else if p(s[0]) then [s[0]] + SeqFilter(s[1..], p)
      else SeqFilter(s[1..], p)
    }

    function SeqFirst<T>(s: seq<T>, p: T -> bool): Option<T>
      ensures SeqFirst(s, p).Some? ==> SeqFirst(s, p).value in s && p(SeqFirst(s, p).value)
      ensures SeqFirst(s, p).None? ==> forall i {:nowarn} :: 0 <= i < |s| ==> !p(s[i])
      decreases |s|
    {
      if |s| == 0 then None
      else if p(s[0]) then Some(s[0])
      else SeqFirst(s[1..], p)
    }

    function SeqFirstIndexFrom<T>(s: seq<T>, p: T -> bool, start: int): Option<int>
      requires 0 <= start <= |s|
      ensures SeqFirstIndexFrom(s, p, start).Some? ==>
        start <= SeqFirstIndexFrom(s, p, start).value < |s|
        && p(s[SeqFirstIndexFrom(s, p, start).value])
        && (forall j {:nowarn} :: start <= j < SeqFirstIndexFrom(s, p, start).value ==> !p(s[j]))
      ensures SeqFirstIndexFrom(s, p, start).None? ==>
        forall i {:nowarn} :: start <= i < |s| ==> !p(s[i])
      decreases |s| - start
    {
      if start == |s| then None
      else if p(s[start]) then Some(start)
      else SeqFirstIndexFrom(s, p, start + 1)
    }

    function SeqFirstIndex<T>(s: seq<T>, p: T -> bool): Option<int>
      ensures SeqFirstIndex(s, p).Some? ==>
        0 <= SeqFirstIndex(s, p).value < |s|
        && p(s[SeqFirstIndex(s, p).value])
        && (forall j {:nowarn} :: 0 <= j < SeqFirstIndex(s, p).value ==> !p(s[j]))
      ensures SeqFirstIndex(s, p).None? ==>
        forall i {:nowarn} :: 0 <= i < |s| ==> !p(s[i])
    {
      SeqFirstIndexFrom(s, p, 0)
    }

    """
  if needs.seqLastIndex {
    result += """
      function SeqLastIndexFrom<T>(s: seq<T>, p: T -> bool, i: int): Option<int>
        requires 0 <= i <= |s|
        ensures SeqLastIndexFrom(s, p, i).Some? ==>
          0 <= SeqLastIndexFrom(s, p, i).value < i
          && p(s[SeqLastIndexFrom(s, p, i).value])
          && (forall j {:nowarn} :: SeqLastIndexFrom(s, p, i).value < j < i ==> !p(s[j]))
        ensures SeqLastIndexFrom(s, p, i).None? ==>
          forall j {:nowarn} :: 0 <= j < i ==> !p(s[j])
        decreases i
      {
        if i == 0 then None
        else if p(s[i - 1]) then Some(i - 1)
        else SeqLastIndexFrom(s, p, i - 1)
      }

      function SeqLastIndex<T>(s: seq<T>, p: T -> bool): Option<int>
        ensures SeqLastIndex(s, p).Some? ==>
          0 <= SeqLastIndex(s, p).value < |s|
          && p(s[SeqLastIndex(s, p).value])
          && (forall j {:nowarn} :: SeqLastIndex(s, p).value < j < |s| ==> !p(s[j]))
        ensures SeqLastIndex(s, p).None? ==>
          forall i {:nowarn} :: 0 <= i < |s| ==> !p(s[i])
      {
        SeqLastIndexFrom(s, p, |s|)
      }

      """
  }
  result += "datatype Option<+T> = None | Some(value: T)\n"
  result += "datatype SwiftResult<+T, +E> = Ok(value: T) | Err(error: E)\n"
  if needs.anyError {
    result += "datatype SwiftAnyError = AnyError\n"
  }
  if needs.ranges {
    result += "datatype SwiftRange<+T> = MakeRange(lowerBound: T, upperBound: T)\n"
    result += "datatype SwiftClosedRange<+T> = MakeClosedRange(lowerBound: T, upperBound: T)\n"
  }
  if needs.reverseSeq {
    result += """
      function ReverseSeq<T>(s: seq<T>): seq<T>
        ensures |ReverseSeq(s)| == |s|
        ensures forall i :: 0 <= i < |s| ==> ReverseSeq(s)[i] == s[|s| - 1 - i]
      {
        seq(|s|, i requires 0 <= i < |s| => s[|s| - 1 - i])
      }
      """ + "\n"
  }
  if needs.seqToSet {
    result += """
      function SeqToSet<T>(s: seq<T>): set<T>
        ensures |SeqToSet(s)| <= |s|
        ensures SeqToSet(s) == (set x | x in s)
      {
        if |s| == 0 then {} else {s[0]} + SeqToSet(s[1..])
      }
      """ + "\n"
  }
  if needs.seqCompactMap {
    result += """
      function SeqCompactMap<T, U>(s: seq<T>, f: T -> Option<U>): seq<U>
        ensures |SeqCompactMap(s, f)| <= |s|
        ensures |SeqCompactMap(s, f)| == |s| <==> (forall i :: 0 <= i < |s| ==> f(s[i]).Some?)
        ensures |SeqCompactMap(s, f)| == |s| ==>
          forall i :: 0 <= i < |s| ==> f(s[i]).Some? && SeqCompactMap(s, f)[i] == f(s[i]).value
        ensures forall v :: v in SeqCompactMap(s, f) ==> exists x :: x in s && f(x) == Some(v)
        decreases |s|
      {
        if |s| == 0 then []
        else if |s| == 1 then
          var mapped := f(s[0]);
          if mapped.Some? then [mapped.value] else []
        else
          var rest := SeqCompactMap(s[1..], f);
          var mapped := f(s[0]);
          if mapped.Some? then [mapped.value] + rest else rest
      }
      """ + "\n"
  }
  if needs.mapUnion {
    result += """
      function {:opaque} MapFromSeq<K(==), V>(entries: seq<(K, V)>): map<K, V>
        ensures |MapFromSeq(entries)| <= |entries|
        ensures forall k :: k in MapFromSeq(entries) ==> (k, MapFromSeq(entries)[k]) in entries
        ensures forall i :: 0 <= i < |entries| ==> entries[i].0 in MapFromSeq(entries)
        ensures (forall i, j :: 0 <= i < j < |entries| ==> entries[i].0 != entries[j].0) ==>
          forall i :: 0 <= i < |entries| ==> MapFromSeq(entries)[entries[i].0] == entries[i].1
        decreases |entries|
      {
        if |entries| == 0 then map[]
        else MapFromSeq(entries[..|entries| - 1])[entries[|entries| - 1].0 := entries[|entries| - 1].1]
      }
      """ + "\n"
  }
  if needs.parseAsciiInt {
    result += """
      function ParseAsciiDigits(s: string): Option<nat>
        decreases |s|
      {
        if |s| == 0 then None
        else if |s| == 1 then
          if '0' <= s[0] <= '9' then Some((s[0] as int) - 48) else None
        else if |s| == 2 then
          if '0' <= s[0] <= '9' && '0' <= s[1] <= '9' then Some(((s[0] as int) - 48) * 10 + ((s[1] as int) - 48)) else None
        else
          var last := s[|s| - 1];
          if '0' <= last <= '9' then
            var prefix := ParseAsciiDigits(s[..|s| - 1]);
            if prefix.Some? then Some(prefix.value * 10 + ((last as int) - 48)) else None
          else None
      }
      function ParseAsciiSigned(s: string): Option<int>
      {
        if |s| == 0 then None
        else if s[0] == '-' then
          var mag := ParseAsciiDigits(s[1..]);
          if mag.Some? then Some(-(mag.value as int)) else None
        else if s[0] == '+' then
          var mag := ParseAsciiDigits(s[1..]);
          if mag.Some? then Some(mag.value as int) else None
        else
          var mag := ParseAsciiDigits(s);
          if mag.Some? then Some(mag.value as int) else None
      }
      """ + "\n"
  }
  if needs.parseAsciiRadix {
    result += """
      function AsciiDigitValue(c: char, radix: int): Option<nat>
        requires 2 <= radix <= 36
        ensures AsciiDigitValue(c, radix).Some? ==> AsciiDigitValue(c, radix).value < radix
      {
        var v: int :=
          if '0' <= c <= '9' then (c as int) - 48
          else if 'a' <= c <= 'z' then (c as int) - 87
          else if 'A' <= c <= 'Z' then (c as int) - 55
          else -1;
        if 0 <= v < radix then Some(v) else None
      }
      function ParseAsciiRadixDigits(s: string, radix: int): Option<nat>
        requires 2 <= radix <= 36
        decreases |s|
      {
        if |s| == 0 then None
        else if |s| == 1 then AsciiDigitValue(s[0], radix)
        else if |s| == 2 then
          var d0 := AsciiDigitValue(s[0], radix);
          var d1 := AsciiDigitValue(s[1], radix);
          if d0.Some? && d1.Some? then Some(d0.value * radix + d1.value) else None
        else
          var d := AsciiDigitValue(s[|s| - 1], radix);
          if d.Some? then
            var prefix := ParseAsciiRadixDigits(s[..|s| - 1], radix);
            if prefix.Some? then Some(prefix.value * radix + d.value) else None
          else None
      }
      function ParseAsciiRadixSigned(s: string, radix: int): Option<int>
        requires 2 <= radix <= 36
      {
        if |s| == 0 then None
        else if s[0] == '-' then
          var mag := ParseAsciiRadixDigits(s[1..], radix);
          if mag.Some? then Some(-(mag.value as int)) else None
        else if s[0] == '+' then
          var mag := ParseAsciiRadixDigits(s[1..], radix);
          if mag.Some? then Some(mag.value as int) else None
        else
          var mag := ParseAsciiRadixDigits(s, radix);
          if mag.Some? then Some(mag.value as int) else None
      }
      """ + "\n"
  }
  result += "\n"
  result += "function MapAddUnique<K, V>(values: map<K, V>, key: K, value: V): map<K, V>\n"
    + "  requires key !in values\n{ values[key := value] }\n\n"
  result += try dafnyTextSupport(profile: options.textProfile, literals: options.textLiterals,
    includeCharacters: needs.characters)
  if needs.textIndex {
    result += "datatype SwiftTextIndex = SwiftTextIndex(source: SwiftText, offset: int)\n"
  }
  if needs.asciiUppercased {
    result += """
      function AsciiUpperChar(c: char): char
        requires c as int < 128 && c as int != 13
        ensures AsciiUpperChar(c) as int < 128 && AsciiUpperChar(c) as int != 13
      {
        if 'a' <= c <= 'z' then ((c as int) - 32) as char else c
      }
      function AsciiUppercased(s: SwiftText): SwiftText
        ensures |AsciiUppercased(s)| == |s|
        ensures forall i :: 0 <= i < |s| ==> AsciiUppercased(s)[i] == AsciiUpperChar(s[i])
      {
        seq(|s|, i requires 0 <= i < |s| => AsciiUpperChar(s[i]))
      }
      """ + "\n"
  }
  if options.textProfile == "asciiNoCR" && needs.asciiLexLess {
    result += """
      function AsciiLexLess(a: SwiftText, b: SwiftText): bool
        decreases |a| + |b|
      {
        if |b| == 0 then false
        else if |a| == 0 then true
        else if a[0] != b[0] then (a[0] as int) < (b[0] as int)
        else AsciiLexLess(a[1..], b[1..])
      }
      lemma AsciiLexLessStrictTotalOrder(a: SwiftText, b: SwiftText)
        ensures !AsciiLexLess(a, a)
        ensures !(AsciiLexLess(a, b) && AsciiLexLess(b, a))
        ensures a != b ==> (AsciiLexLess(a, b) || AsciiLexLess(b, a))
        decreases |a| + |b|
      {
        if |a| > 0 && |b| > 0 && a[0] == b[0] {
          AsciiLexLessStrictTotalOrder(a[1..], b[1..]);
        } else if |a| > 0 {
          AsciiLexLessStrictTotalOrder(a[1..], "");
        }
      }
      """ + "\n"
  }
  result += "type SwiftUInt8 = value: int | 0 <= value <= 255 witness 0\n"
  if needs.data {
    result += "datatype SwiftData = MakeSwiftData(bytes: seq<SwiftUInt8>, startIndex: int)\n"
  }
  if needs.uuid {
    result += "type SwiftUUID(==, !new)\n"
  }
  result += "function AsUInt8(value: int): SwiftUInt8 requires 0 <= value <= 255 { value }\n"
  for (name, operation) in [("Add", "+"), ("Subtract", "-"), ("Multiply", "*")] {
    result += "function \(name)UInt8(a: int, b: int): SwiftUInt8\n"
      + "  requires 0 <= a <= 255 && 0 <= b <= 255\n  requires 0 <= a \(operation) b <= 255\n{ a \(operation) b }\n"
  }
  for (name, operation) in [("Divide", "JSTruncDiv"), ("Remainder", "JSRem")] {
    result += "function \(name)UInt8(a: int, b: int): SwiftUInt8\n"
      + "  requires 0 <= a <= 255 && 0 <= b <= 255\n  requires b != 0\n  requires 0 <= \(operation)(a, b) <= 255\n{ \(operation)(a, b) }\n"
  }
  for kind in FixedIntKind.allCases where needs.fixedInts.contains(kind) {
    result += "type \(kind.dafnyTypeName) = value: int | \(kind.minLiteral) <= value <= \(kind.maxLiteral) witness 0\n"
    result += "function \(kind.asHelperName)(value: int): \(kind.dafnyTypeName) requires \(kind.minLiteral) <= value <= \(kind.maxLiteral) { value }\n"
  }
  if !needs.bitwiseWidths.isEmpty {
    result += """
      function Pow2(n: nat): nat
        ensures Pow2(n) >= 1
        ensures n > 0 ==> Pow2(n) >= 2
        ensures n == 7 ==> Pow2(n) == 128
        ensures n == 8 ==> Pow2(n) == 256
      {
        if n == 0 then 1
        else if n == 7 then 128
        else if n == 8 then 256
        else 2 * Pow2(n - 1)
      }
      function BitShrNat(a: nat, s: nat): nat
        ensures BitShrNat(a, s) <= a
        ensures s > 0 && a > 0 ==> BitShrNat(a, s) < a
        ensures s == 7 ==> BitShrNat(a, s) == a / 128
        ensures s == 8 ==> BitShrNat(a, s) == a / 256
        decreases s
      {
        if s == 0 then a
        else if s == 7 then a / 128
        else if s == 8 then a / 256
        else BitShrNat(a / 2, s - 1)
      }
      function BitAndNat(a: nat, b: nat): nat
        ensures BitAndNat(a, b) <= a && BitAndNat(a, b) <= b
        decreases a
      {
        if a == 0 || b == 0 then 0
        else (if a % 2 == 1 && b % 2 == 1 then 1 else 0) + 2 * BitAndNat(a / 2, b / 2)
      }
      function BitOrBounded(a: nat, b: nat, bound: nat): nat
        requires bound > 0 && a < bound && b < bound
        ensures BitOrBounded(a, b, bound) < bound
        ensures BitOrBounded(a, b, bound) >= a && BitOrBounded(a, b, bound) >= b
        ensures BitOrBounded(a, b, bound) <= a + b
        decreases bound
      {
        if a == 0 then b
        else if b == 0 then a
        else if bound == 1 then 0
        else if bound % 2 == 0 then
          (if a % 2 == 1 || b % 2 == 1 then 1 else 0) + 2 * BitOrBounded(a / 2, b / 2, bound / 2)
        else if a >= b then a else b
      }
      function BitXorBounded(a: nat, b: nat, bound: nat): nat
        requires bound > 0 && a < bound && b < bound
        ensures BitXorBounded(a, b, bound) < bound
        ensures BitXorBounded(a, b, bound) <= a + b
        decreases bound
      {
        if a == 0 then b
        else if b == 0 then a
        else if bound == 1 then 0
        else if bound % 2 == 0 then
          (if (a % 2) != (b % 2) then 1 else 0) + 2 * BitXorBounded(a / 2, b / 2, bound / 2)
        else a
      }

      """
    for (bits, ty, bound) in [
      (8, "SwiftUInt8", "256"),
      (16, "SwiftUInt16", "65536"),
      (32, "SwiftUInt32", "4294967296"),
      (64, "SwiftUInt64", "18446744073709551616"),
    ] where needs.bitwiseWidths.contains(bits) {
      result += """
        function BitAnd\(bits)(a: \(ty), b: \(ty)): \(ty)
          ensures BitAnd\(bits)(a, b) <= a && BitAnd\(bits)(a, b) <= b
        { BitAndNat(a, b) }
        function BitOr\(bits)(a: \(ty), b: \(ty)): \(ty)
          ensures BitOr\(bits)(a, b) >= a && BitOr\(bits)(a, b) >= b
          ensures BitOr\(bits)(a, b) <= a + b
        { BitOrBounded(a, b, \(bound)) }
        function BitXor\(bits)(a: \(ty), b: \(ty)): \(ty)
          ensures BitXor\(bits)(a, b) <= a + b
        { BitXorBounded(a, b, \(bound)) }
        function BitShl\(bits)(a: \(ty), s: int): \(ty)
          requires 0 <= s < \(bits)
        { (a * Pow2(s)) % \(bound) }
        function BitShr\(bits)(a: \(ty), s: int): \(ty)
          requires 0 <= s < \(bits)
          ensures BitShr\(bits)(a, s) <= a
          ensures s > 0 && a > 0 ==> BitShr\(bits)(a, s) < a
        { BitShrNat(a, s) }

        """
    }
    if needs.bitwiseWidths.contains(0) {
      result += """
        function BitAndInt(a: int, b: int): int
          requires 0 <= a <= \(swiftIntMaximum) && 0 <= b <= \(swiftIntMaximum)
          ensures 0 <= BitAndInt(a, b) <= a && BitAndInt(a, b) <= b
        { BitAndNat(a, b) }
        function BitOrInt(a: int, b: int): int
          requires 0 <= a <= \(swiftIntMaximum) && 0 <= b <= \(swiftIntMaximum)
          ensures 0 <= BitOrInt(a, b) <= \(swiftIntMaximum)
          ensures BitOrInt(a, b) >= a && BitOrInt(a, b) >= b
          ensures BitOrInt(a, b) <= a + b
        { BitOrBounded(a, b, 9223372036854775808) }
        function BitXorInt(a: int, b: int): int
          requires 0 <= a <= \(swiftIntMaximum) && 0 <= b <= \(swiftIntMaximum)
          ensures 0 <= BitXorInt(a, b) <= \(swiftIntMaximum)
          ensures BitXorInt(a, b) <= a + b
        { BitXorBounded(a, b, 9223372036854775808) }
        function BitShlInt(a: int, s: int): int
          requires 0 <= a <= \(swiftIntMaximum) && 0 <= s < 63
          ensures 0 <= BitShlInt(a, s)
          ensures BitShlInt(a, s) == a * Pow2(s)
        { a * Pow2(s) }
        function BitShrInt(a: int, s: int): int
          requires 0 <= a <= \(swiftIntMaximum) && 0 <= s < 63
          ensures 0 <= BitShrInt(a, s) <= a
          ensures s > 0 && a > 0 ==> BitShrInt(a, s) < a
        { BitShrNat(a, s) }

        """
    }
  }
  result += "\n"
  if !options.opaqueTypes.isEmpty {
    let opaqueContext = DafnyContext(options: options, names: names)
    for opaque in options.opaqueTypes {
      let chars = opaque.capability.supportsEquatable ? "==, !new" : "!new"
      result += "type {:axiom} \(opaqueContext.datatype(opaque.id))(\(chars))\n"
    }
    result += "\n"
  }
  for shape in options.datatypes {
    guard !shape.constructors.isEmpty else { continue }
    var dtContext = DafnyContext(options: options, names: names)
    let dtGenerics: String
    if shape.generics.isEmpty {
      dtGenerics = ""
    } else {
      let params = shape.generics.map { generic in
        let name = dtContext.names.allocate(.typeParameter(generic), preferred: generic)
        return shape.equatableGenerics.contains(generic) ? "\(name)(==)" : name
      }
      dtGenerics = "<\(params.joined(separator: ", "))>"
    }
    let constructors = shape.constructors.map { constructor in
      let fields = constructor.fields.map { "\(dtContext.variable($0.id)): \(dtContext.type($0.type))" }.joined(separator: ", ")
      return dtContext.constructor(constructor.id) + (fields.isEmpty ? "" : "(\(fields))")
    }
    result += "datatype \(dtContext.datatype(shape.id))\(dtGenerics) = \(constructors.joined(separator: " | "))\n\n"
  }
  guard options.integerModel == .swiftChecked else { return result }
  result += """
    type SwiftInt = value: int | \(swiftIntMinimum) <= value <= \(swiftIntMaximum) witness 0
    type SwiftArray<T> = value: seq<T> | |value| <= \(swiftIntMaximum) witness []
    type SwiftSet<T> = value: set<T> | |value| <= \(swiftIntMaximum) witness {}
    type SwiftMap<K, V> = value: map<K, V> | |value| <= \(swiftIntMaximum) witness map[]
    lemma MapKeysUnionBound<K, V>(m: map<K, V>, a: map<K, V>, b: map<K, V>)
      requires m.Keys == a.Keys + b.Keys
      ensures |m| <= |a| + |b|
    {
      assert |m| == |m.Keys|;
      assert |a.Keys + b.Keys| <= |a.Keys| + |b.Keys|;
      assert |a| == |a.Keys| && |b| == |b.Keys|;
    }
    ghost predicate InInt64(value: int) { \(swiftIntMinimum) <= value <= \(swiftIntMaximum) }
    function AsInt64(value: int): SwiftInt requires InInt64(value) { value }
    function NegateInt64(value: int): SwiftInt requires InInt64(value) requires InInt64(-value) { -value }

    """
  for (name, operation) in [("Add", "+"), ("Subtract", "-"), ("Multiply", "*")] {
    result += "function \(name)Int64(a: int, b: int): SwiftInt\n"
      + "  requires InInt64(a) && InInt64(b)\n  requires InInt64(a \(operation) b)\n{ a \(operation) b }\n\n"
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
    let generics = function.generics.isEmpty ? "" : "<" + function.generics.map { generic in
      let name = context.type(.parameter(generic))
      return function.equatableGenerics.contains(generic) ? "\(name)(==)" : name
    }.joined(separator: ", ") + ">"
    let ghostGenerics = function.generics.isEmpty ? "" : "<" + function.generics.map {
      context.type(.parameter($0))
    }.joined(separator: ", ") + ">"
    let name = context.callable(function.id)
    let effectiveResultType = function.dafnyResultType
    let outputType = context.type(function.refinements["result"] ?? effectiveResultType)
    let mutatingInSelf = function.isMutating ? context.fresh("self_in") : nil
    let parameterList = function.parameters.enumerated().map { idx, param -> String in
      let paramName = (function.isMutating && idx == 0) ? mutatingInSelf! : context.variable(param.id)
      return "\(paramName): \(context.type(function.refinements[param.id] ?? param.type))"
    }.joined(separator: ", ")
    let signature = "\(name)\(generics)(\(parameterList))"
    let application = "\(name)\(ghostGenerics)(\(function.parameters.map { context.variable($0.id) }.joined(separator: ", ")))"
    var lines = ["// Swift: \(function.sourceName)\(function.isExtern ? " (extern)" : "")"]
    if function.isExtern {
      if function.isPure {
        lines.append("function {:axiom} \(signature): \(outputType)")
      } else if effectiveResultType == .void {
        lines.append("method {:axiom} \(signature)")
      } else {
        lines.append("method {:axiom} \(signature) returns (\(context.result): \(outputType))")
      }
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
      var contractContext = context
      if function.isPure { contractContext.result = application }
      if effectiveResultType != .void, let domain = contractContext.validity(contractContext.result, type: effectiveResultType) {
        lines.append("  ensures \(domain)")
      }
      if function.isNever {
        lines.append("  ensures false")
      }
      for postcondition in function.ensures {
        lines.append("  ensures \(try contractContext.expression(postcondition))")
      }
      declarations.append(lines.joined(separator: "\n"))
      continue
    }
    if function.isPure {
      lines.append("function \(signature): \(outputType)")
    } else if function.isMutating, let receiverID = function.receiverID, let selfType = function.parameters.first?.type {
      let selfOut = context.variable(receiverID)
      if effectiveResultType == .void {
        lines.append("method \(signature) returns (\(selfOut): \(context.type(selfType)))")
      } else {
        lines.append("method \(signature) returns (\(selfOut): \(context.type(selfType)), \(context.result): \(outputType))")
      }
    } else if effectiveResultType == .void {
      lines.append("method \(signature)")
    } else {
      lines.append("method \(signature) returns (\(context.result): \(outputType))")
    }
    var reqContext = context
    if function.isMutating, let receiverID = function.receiverID, let mutatingInSelf {
      reqContext.substitutions[receiverID] = mutatingInSelf
    }
    var requirements: [String] = []
    for (idx, parameter) in function.parameters.enumerated() {
      let pName = (function.isMutating && idx == 0) ? mutatingInSelf! : context.variable(parameter.id)
      if let domain = reqContext.validity(pName, type: parameter.type) {
        requirements.append("  requires \(domain)")
      }
    }
    for requirement in function.requires {
      requirements.append("  requires \(try reqContext.expression(requirement))")
    }
    lines += requirements
    if !function.decreases.isEmpty {
      lines.append("  decreases \(try function.decreases.map { try reqContext.expression($0) }.joined(separator: ", "))")
    }
    var contractContext = context
    if function.isMutating, let receiverID = function.receiverID, let mutatingInSelf {
      contractContext.oldSelfSubstitution = (receiverID, mutatingInSelf)
      context.oldSelfSubstitution = (receiverID, mutatingInSelf)
    }
    if function.isPure { contractContext.result = application }
    var postconditions: [String] = []
    if effectiveResultType != .void, let domain = contractContext.validity(contractContext.result, type: effectiveResultType) {
      postconditions.append("  ensures \(domain)")
    }
    for postcondition in function.ensures { postconditions.append("  ensures \(try contractContext.expression(postcondition))") }
    let derived = function.isPure ? try? derivedLogicalBody(function.body, context: context,
      wrappingOk: function.errorType != nil, voidDefaultOk: function.errorType != nil && function.resultType == .void) : nil
    let usesSlot = function.isPure && (derived == nil || options.logicalBodies[function.id] != nil)
    if function.isPure {
      let body = usesSlot ? "\(context.names.name(.pure(function.id)))\(ghostGenerics)(\(function.parameters.map { context.variable($0.id) }.joined(separator: ", ")))" : derived!
      lines += ["{", "  \(body)", "}", "by method {"]
    } else {
      lines += postconditions + ["{"]
    }
    var lowering = DafnyLowering(context: context, directReturns: function.isPure, wrappingOk: function.errorType != nil)
    lowering.localTypes = Dictionary(uniqueKeysWithValues: function.parameters.map { ($0.id, $0.type) })
    if function.isMutating, let receiverID = function.receiverID, let mutatingInSelf {
      lowering.write("\(context.variable(receiverID)) := \(mutatingInSelf);")
    }
    try lowering.statements(function.body)
    if function.errorType != nil && function.resultType == .void {
      if function.isPure { lowering.write("return Ok(());") }
      else { lowering.write("\(context.result) := Ok(());") }
    } else if effectiveResultType != .void {
      // The compiler requires a return on every terminating path. Preserve that
      // obligation instead of accepting Dafny's automatically initialized result.
      lowering.write("assert false;")
    }
    lines += lowering.lines
    lines.append("}")
    if usesSlot {
      lines += ["", "function \(context.names.name(.pure(function.id)))\(generics)(\(parameterList)): \(outputType)"] + requirements
      if let body = options.logicalBodies[function.id] { lines += ["{", body, "}"] }
    }
    if function.isPure && !postconditions.isEmpty {
      lines += ["", "lemma \(context.names.name(.ensures(function.id)))\(ghostGenerics)(\(parameterList))"] + requirements + postconditions + ["{", "}"]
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
  let binary = ProcessInfo.processInfo.environment["LEMMASWIFT_DAFNY"]
  process.executableURL = URL(fileURLWithPath: binary ?? "/usr/bin/env")
  process.arguments = (binary == nil ? ["dafny"] : []) + ["verify", "--verification-time-limit", "30", input.path]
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
