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
    if !checked {
      switch type {
      case .set(.data), .dictionary(key: .data, _):
        return "(forall dk: SwiftData {:nowarn} :: dk in \(value) ==> dk.startIndex == 0)"
      default:
        return nil
      }
    }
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
    case .set(let element):
      if element == .data {
        return "((|\(value)| <= \(swiftIntMaximum)) && (forall dk: SwiftData {:nowarn} :: dk in \(value) ==> dk.startIndex == 0))"
      }
      return "(|\(value)| <= \(swiftIntMaximum))"
    case .dictionary(let key, _):
      if key == .data {
        return "((|\(value)| <= \(swiftIntMaximum)) && (forall dk: SwiftData {:nowarn} :: dk in \(value) ==> dk.startIndex == 0))"
      }
      return "(|\(value)| <= \(swiftIntMaximum))"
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
  "object", "old", "opaque", "opened", "predicate", "print", "reads", "real", "refines", "requires",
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
  "DropFirst", "PrefixSeq", "SuffixSeq", "ReverseSeq", "SeqToSet", "ParseAsciiDigits", "ParseAsciiSigned", "ParseAsciiUnsigned", "ParseAsciiRadixUnsigned",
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
          if operation == "%" && bounds.isSigned {
            var scope = self
            let guardVar = scope.fresh("remGuard")
            return "(var \(guardVar) := \(bounds.asHelper)(JSTruncDiv(\(left), \(right))); \(bounds.asHelper)(JSRem(\(left), \(right))))"
          }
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
          if constant {
            if execution {
              let guardVar = scope.fresh("seqGuard")
              return "(var \(guardVar) := \(seqExpr); true)"
            }
            return "true"
          }
          return "(|\(seqExpr)| == 0)"
        }
        let idx = scope.fresh("i")
        scope.substitutions[parameter.id] = "(\(seqExpr))[\(idx)]"
        let bodyExpr = try scope.expression(body, execution: false)
        return "(forall \(idx): int {:nowarn} :: 0 <= \(idx) < |\(seqExpr)| ==> \(bodyExpr))"
      case .containsWhere:
        if case .boolean(let constant) = body {
          if !constant {
            if execution {
              let guardVar = scope.fresh("seqGuard")
              return "(var \(guardVar) := \(seqExpr); false)"
            }
            return "false"
          }
          return "(|\(seqExpr)| > 0)"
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
      if operation == .specOld, arguments.count == 1 {
        guard let oldSub = oldSelfSubstitution else {
          throw TranslationError("\\old(...) requires a mutating method pre-state")
        }
        var oldCtx = self
        oldCtx.substitutions[oldSub.id] = oldSub.name
        return try oldCtx.expression(arguments[0], execution: execution)
      }
      return try builtin(operation, arguments: arguments.map { try self.expression($0, execution: execution) },
        argumentTypes: arguments.map(\.type), type: type, execution: execution)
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
  func builtin(_ operation: BuiltinOp, arguments a: [String], argumentTypes: [VerificationType] = [], type: VerificationType,
    execution: Bool = false, evaluatedArgs: Bool = false) throws -> String {
    func normKey(_ expr: String, _ idx: Int, forcedData: Bool = false) -> String {
      let isData = forcedData || (idx < argumentTypes.count && argumentTypes[idx] == .data)
      return isData ? "MakeSwiftData((\(expr)).bytes, 0)" : expr
    }
    if let text = try dafnyTextOperation(operation, a, profile: options.textProfile) { return text }
    switch operation {
    case .voidUnit where a.isEmpty: return "()"
    case .optionalNone where a.isEmpty: return "None"
    case .optionalSome where a.count == 1: return "Some(\(a[0]))"
    case .optionalIsSome where a.count == 1: return "(\(a[0])).Some?"
    case .optionalValue where a.count == 1: return "(\(a[0])).value"
    case .resultSuccess where a.count == 1: return "Ok(\(a[0]))"
    case .resultFailure where a.count == 1: return "Err(\(a[0]))"
    case .errorErase where a.count == 1:
      return evaluatedArgs ? "AnyError" : "(var erasedErr := \(a[0]); AnyError)"
    case .resultIsSuccess where a.count == 1: return "(\(a[0])).Ok?"
    case .resultValue where a.count == 1: return "(\(a[0])).value"
    case .resultError where a.count == 1: return "(\(a[0])).error"
    case .uint8Convert where a.count == 1: return "AsUInt8(\(a[0]))"
    case .intConvert where a.count == 1: return execution && checked ? "AsInt64(\(a[0]))" : "(\(a[0]) as int)"
    case .fixedConvert where a.count == 1:
      if let bounds = type.fixedBounds { return "\(bounds.asHelper)(\(a[0]))" }
      return execution && checked ? "AsInt64(\(a[0]))" : "(\(a[0]) as int)"
    case .fixedBitPattern where a.count == 1:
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
    case .fixedExactly where a.count == 1:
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
    case .fixedAddOverflow where a.count == 2:
      if case .tuple(let elems) = type, elems.count == 2 {
        let (minL, maxL, modL) = intBoundsOrInt64(elems[0])
        return "(var rawVal := (\(a[0]) as int) + (\(a[1]) as int); if \(minL) <= rawVal <= \(maxL) then (rawVal, false) else if rawVal > \(maxL) then (rawVal - \(modL), true) else (rawVal + \(modL), true))"
      }
      throw TranslationError("unsupported fixed.addOverflow type")
    case .fixedSubOverflow where a.count == 2:
      if case .tuple(let elems) = type, elems.count == 2 {
        let (minL, maxL, modL) = intBoundsOrInt64(elems[0])
        return "(var rawVal := (\(a[0]) as int) - (\(a[1]) as int); if \(minL) <= rawVal <= \(maxL) then (rawVal, false) else if rawVal > \(maxL) then (rawVal - \(modL), true) else (rawVal + \(modL), true))"
      }
      throw TranslationError("unsupported fixed.subOverflow type")
    case .fixedAdvanced where a.count == 2:
      if let bounds = type.fixedBounds {
        return "\(bounds.asHelper)((\(a[0]) as int) + (\(a[1]) as int))"
      }
      return execution && checked ? "AsInt64((\(a[0]) as int) + (\(a[1]) as int))" : "((\(a[0]) as int) + (\(a[1]) as int))"
    case .intIsMultiple where a.count == 2:
      return "(if \(a[1]) == 0 then \(a[0]) == 0 else JSRem(\(a[0]), \(a[1])) == 0)"
    case .rangeMake where a.count == 2: return "MakeRange(\(a[0]), \(a[1]))"
    case .closedRangeMake where a.count == 2: return "MakeClosedRange(\(a[0]), \(a[1]))"
    case .rangeLowerBound where a.count == 1: return "(\(a[0])).lowerBound"
    case .rangeUpperBound where a.count == 1: return "(\(a[0])).upperBound"
    case .rangeContains where a.count == 2: return "((\(a[0])).lowerBound <= \(a[1]) && \(a[1]) < (\(a[0])).upperBound)"
    case .closedRangeContains where a.count == 2: return "((\(a[0])).lowerBound <= \(a[1]) && \(a[1]) <= (\(a[0])).upperBound)"
    case .rangeIsEmpty where a.count == 1: return "((\(a[0])).lowerBound == (\(a[0])).upperBound)"
    case .dataEmpty where a.isEmpty: return "MakeSwiftData([], 0)"
    case .dataZeroFilled where a.count == 1: return "MakeSwiftData(seq(\(a[0]), _ => 0), 0)"
    case .dataFromBytes where a.count == 1: return "MakeSwiftData(\(a[0]), 0)"
    case .dataBytes where a.count == 1: return "(\(a[0])).bytes"
    case .dataCount where a.count == 1:
      return execution && checked ? "AsInt64(|(\(a[0])).bytes|)" : "|(\(a[0])).bytes|"
    case .dataIsEmpty where a.count == 1: return "(|(\(a[0])).bytes| == 0)"
    case .dataStartIndex where a.count == 1: return "(\(a[0])).startIndex"
    case .dataEndIndex where a.count == 1: return "((\(a[0])).startIndex + |(\(a[0])).bytes|)"
    case .dataIndex where a.count == 2: return "(\(a[0])).bytes[(\(a[1])) - (\(a[0])).startIndex]"
    case .dataSlice where a.count == 3:
      return "MakeSwiftData((\(a[0])).bytes[(\(a[1])) - (\(a[0])).startIndex .. (\(a[2])) - (\(a[0])).startIndex], \(a[1]))"
    case .dataSliceTo where a.count == 2:
      return "MakeSwiftData((\(a[0])).bytes[.. (\(a[1])) - (\(a[0])).startIndex], (\(a[0])).startIndex)"
    case .dataSliceFrom where a.count == 2:
      return "MakeSwiftData((\(a[0])).bytes[(\(a[1])) - (\(a[0])).startIndex ..], \(a[1]))"
    case .dataConcat where a.count == 2: return "MakeSwiftData((\(a[0])).bytes + (\(a[1])).bytes, (\(a[0])).startIndex)"
    case .dataConcatSeq where a.count == 2: return "MakeSwiftData((\(a[0])).bytes + (\(a[1])), (\(a[0])).startIndex)"
    case .dataAppendByte where a.count == 2: return "MakeSwiftData((\(a[0])).bytes + [\(a[1])], (\(a[0])).startIndex)"
    case .dataAppendData where a.count == 2: return "MakeSwiftData((\(a[0])).bytes + (\(a[1])).bytes, (\(a[0])).startIndex)"
    case .dataRemoveFirst where a.count == 1: return "MakeSwiftData((\(a[0])).bytes[1..], (\(a[0])).startIndex + 1)"
    case .dataRemoveFirstN where a.count == 2: return "MakeSwiftData((\(a[0])).bytes[\(a[1])..], (\(a[0])).startIndex + (\(a[1])))"
    case .dataFirstByte where a.count == 1: return "(\(a[0])).bytes[0]"
    case .dataPrefix where a.count == 2: return "MakeSwiftData(PrefixSeq((\(a[0])).bytes, \(a[1])), (\(a[0])).startIndex)"
    case .dataDropFirst where a.count == 2: return "MakeSwiftData(DropFirst((\(a[0])).bytes, \(a[1])), (\(a[0])).startIndex + (if \(a[1]) <= |(\(a[0])).bytes| then \(a[1]) else |(\(a[0])).bytes|))"
    case .dataEqual where a.count == 2: return "((\(a[0])).bytes == (\(a[1])).bytes)"
    case .dataShiftOptionalIndex where a.count == 2:
      return "(if (\(a[1])).Some? then Some((\(a[0])).startIndex + (\(a[1])).value) else None)"
    case .setLiteral:
      let isDataSet = (type == .set(.data))
      let items = a.enumerated().map { normKey($1, $0, forcedData: isDataSet) }
      return "{\(items.joined(separator: ", "))}"
    case .setFromSeq where a.count == 1:
      if type == .set(.data) {
        return "SeqToSet(seq(|\(a[0])|, di requires 0 <= di < |\(a[0])| => MakeSwiftData(((\(a[0]))[di]).bytes, 0)))"
      }
      return "SeqToSet(\(a[0]))"
    case .setContains where a.count == 2: return "(\(normKey(a[1], 1)) in \(a[0]))"
    case .setUnion where a.count == 2: return "(\(a[0]) + \(a[1]))"
    case .setIntersection where a.count == 2: return "(\(a[0]) * \(a[1]))"
    case .setSubtracting where a.count == 2: return "(\(a[0]) - \(a[1]))"
    case .setIsSubset where a.count == 2: return "(\(a[0]) <= \(a[1]))"
    case .setIsSuperset where a.count == 2: return "(\(a[0]) >= \(a[1]))"
    case .setIsStrictSubset where a.count == 2: return "(\(a[0]) < \(a[1]))"
    case .setIsStrictSuperset where a.count == 2: return "(\(a[0]) > \(a[1]))"
    case .setIsDisjoint where a.count == 2: return "(\(a[0]) !! \(a[1]))"
    case .dictionaryDistinctLiteral:
      guard a.count % 2 == 0 else { throw TranslationError("dictionary literal requires key/value pairs") }
      guard case .dictionary(let keyType, let valType) = type else {
        throw TranslationError("dictionary literal requires Dictionary type")
      }
      let isDataKey = (keyType == .data)
      if a.count <= 16 {
        let entries = stride(from: 0, to: a.count, by: 2).map { "\(normKey(a[$0], $0, forcedData: isDataKey)) := \(a[$0 + 1])" }
        return "map[\(entries.joined(separator: ", "))]"
      }
      let pairs = stride(from: 0, to: a.count, by: 2).map { "(\(normKey(a[$0], $0, forcedData: isDataKey)), \(a[$0 + 1]))" }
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
    case .dictionaryLiteral:
      guard a.count % 2 == 0 else { throw TranslationError("dictionary literal requires key/value pairs") }
      let isDataKey: Bool
      if case .dictionary(let keyType, _) = type { isDataKey = (keyType == .data) } else { isDataKey = false }
      var map = "map[]"
      for index in stride(from: 0, to: a.count, by: 2) {
        let k = normKey(a[index], index, forcedData: isDataKey)
        map = execution ? "MapAddUnique(\(map), \(k), \(a[index + 1]))"
          : "\(map)[\(k) := \(a[index + 1])]"
      }
      return map
    case .dictionaryLookup where a.count == 2:
      let k = normKey(a[1], 1)
      return "(if \(k) in \(a[0]) then Some(\(a[0])[\(k)]) else None)"
    case .dictionaryUpdateKey where a.count == 3:
      let k = normKey(a[1], 1)
      return "(\(a[0])[\(k) := \(a[2])])"
    case .dictionaryRemoveKey where a.count == 2:
      let k = normKey(a[1], 1)
      return "(\(a[0]) - {\(k)})"
    case .dictionaryKeys where a.count == 1: return "(\(a[0])).Keys"
    case .dictionaryContains where a.count == 2: return "(\(normKey(a[1], 1)) in \(a[0]))"
    case .collectionIsEmpty where a.count == 1: return "(|\(a[0])| == 0)"
    case .collectionCount where a.count == 1:
      return execution && checked ? "AsInt64(|\(a[0])|)" : "|\(a[0])|"
    case .arrayConcat where a.count == 2: return "(\(a[0]) + \(a[1]))"
    case .arrayRepeating where a.count == 2: return "seq(\(a[1]), _ => \(a[0]))"
    case .arrayFromSlice where a.count == 1: return a[0]
    case .arrayInsertAt where a.count == 3:
      return "(\(a[0])[..\(a[2])] + [\(a[1])] + \(a[0])[\(a[2])..])"
    case .arrayRemoveAt where a.count == 2:
      return "(\(a[0])[..\(a[1])] + \(a[0])[\(a[1]) + 1..])"
    case .arrayFirst where a.count == 1: return "(if |\(a[0])| > 0 then Some(\(a[0])[0]) else None)"
    case .arrayLast where a.count == 1: return "(if |\(a[0])| > 0 then Some(\(a[0])[|\(a[0])| - 1]) else None)"
    case .arrayContains where a.count == 2: return "(\(a[1]) in \(a[0]))"
    case .arrayDropFirst where a.count == 2: return "DropFirst(\(a[0]), \(a[1]))"
    case .seqReversed where a.count == 1: return "ReverseSeq(\(a[0]))"
    case .charLiteral where a.count == 1:
      return "((\(a[0]))[0] as SwiftCharacter)"
    case .textParseInt where a.count == 1:
      guard case .optional(let target) = type else {
        throw TranslationError("text.parseInt requires an Optional integer result type")
      }
      if target == .int {
        if !checked { return "ParseAsciiSigned(\(a[0]))" }
        return "(var parsedVal := ParseAsciiSigned(\(a[0])); if parsedVal.Some? && \(swiftIntMinimum) <= parsedVal.value <= \(swiftIntMaximum) then Some(AsInt64(parsedVal.value)) else None)"
      } else if target == .uint8 {
        return "(var parsedVal := ParseAsciiUnsigned(\(a[0])); if parsedVal.Some? && parsedVal.value <= 255 then Some(AsUInt8(parsedVal.value)) else None)"
      } else if case .fixedInt(let kind) = target {
        if kind.isSigned {
          return "(var parsedVal := ParseAsciiSigned(\(a[0])); if parsedVal.Some? && \(kind.minLiteral) <= parsedVal.value <= \(kind.maxLiteral) then Some(\(kind.asHelperName)(parsedVal.value)) else None)"
        }
        return "(var parsedVal := ParseAsciiUnsigned(\(a[0])); if parsedVal.Some? && parsedVal.value <= \(kind.maxLiteral) then Some(\(kind.asHelperName)(parsedVal.value)) else None)"
      }
      throw TranslationError("Unsupported text.parseInt target type")
    case .textParseIntRadix where a.count == 2:
      guard case .optional(let target) = type else {
        throw TranslationError("text.parseIntRadix requires an Optional integer result type")
      }
      if target == .int {
        if !checked { return "ParseAsciiRadixSigned(\(a[0]), \(a[1]))" }
        return "(var parsedVal := ParseAsciiRadixSigned(\(a[0]), \(a[1])); if parsedVal.Some? && \(swiftIntMinimum) <= parsedVal.value <= \(swiftIntMaximum) then Some(AsInt64(parsedVal.value)) else None)"
      } else if target == .uint8 {
        return "(var parsedVal := ParseAsciiRadixUnsigned(\(a[0]), \(a[1])); if parsedVal.Some? && parsedVal.value <= 255 then Some(AsUInt8(parsedVal.value)) else None)"
      } else if case .fixedInt(let kind) = target {
        if kind.isSigned {
          return "(var parsedVal := ParseAsciiRadixSigned(\(a[0]), \(a[1])); if parsedVal.Some? && \(kind.minLiteral) <= parsedVal.value <= \(kind.maxLiteral) then Some(\(kind.asHelperName)(parsedVal.value)) else None)"
        }
        return "(var parsedVal := ParseAsciiRadixUnsigned(\(a[0]), \(a[1])); if parsedVal.Some? && parsedVal.value <= \(kind.maxLiteral) then Some(\(kind.asHelperName)(parsedVal.value)) else None)"
      }
      throw TranslationError("Unsupported text.parseIntRadix target type")
    case .arrayPrefix where a.count == 2: return "PrefixSeq(\(a[0]), \(a[1]))"
    case .arraySuffix where a.count == 2: return "SuffixSeq(\(a[0]), \(a[1]))"
    case .tupleMake: return "(\(a.joined(separator: ", ")))"
    case .seqPerm where a.count == 2: return "Perm(\(a[0]), \(a[1]))"
    default: throw TranslationError("unsupported modeled operation '\(operation.rawValue)'")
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

private func typeContainsData(_ type: VerificationType, datatypes: [VerificationDatatype], visited: Set<String> = []) -> Bool {
  switch type {
  case .data: return true
  case .sequence(let e), .arraySlice(let e), .optional(let e), .set(let e),
    .range(let e), .closedRange(let e):
    return typeContainsData(e, datatypes: datatypes, visited: visited)
  case .dictionary(let k, let v):
    return typeContainsData(k, datatypes: datatypes, visited: visited)
      || typeContainsData(v, datatypes: datatypes, visited: visited)
  case .result(let s, let f):
    return typeContainsData(s, datatypes: datatypes, visited: visited)
      || typeContainsData(f, datatypes: datatypes, visited: visited)
  case .tuple(let es):
    return es.contains { typeContainsData($0, datatypes: datatypes, visited: visited) }
  case .nominal(let id, let args):
    if args.contains(where: { typeContainsData($0, datatypes: datatypes, visited: visited) }) { return true }
    guard !visited.contains(id), let shape = datatypes.first(where: { $0.id == id }) else { return false }
    let next = visited.union([id])
    return shape.constructors.contains { c in
      c.fields.contains { typeContainsData($0.type, datatypes: datatypes, visited: next) }
    }
  default: return false
  }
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

func containsTryPropagate(_ expr: VerificationExpression) -> Bool {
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
      try cont(try ctx.builtin(op, arguments: loweredArgs, argumentTypes: args.map(\.type), type: type, execution: false), ctx)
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
    let v = try scope.expression(value)
    let nv = value.type == .data ? "MakeSwiftData((\(v)).bytes, 0)" : v
    return try bindValue(id, rhs: "(\(scope.variable(id)) + {\(nv)})", inScope: scope)
  case .setRemove(let id, let value):
    let v = try scope.expression(value)
    let nv = value.type == .data ? "MakeSwiftData((\(v)).bytes, 0)" : v
    return try bindValue(id, rhs: "(\(scope.variable(id)) - {\(nv)})", inScope: scope)
  case .dictionaryUpdate(let id, let key, let value):
    let k = try scope.expression(key)
    let nk = key.type == .data ? "MakeSwiftData((\(k)).bytes, 0)" : k
    return try bindValue(id, rhs: "\(scope.variable(id))[\(nk) := \(try scope.expression(value))]", inScope: scope)
  case .dictionaryRemove(let id, let key):
    let k = try scope.expression(key)
    let nk = key.type == .data ? "MakeSwiftData((\(k)).bytes, 0)" : k
    return try bindValue(id, rhs: "(\(scope.variable(id)) - {\(nk)})", inScope: scope)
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
      lines.append("function\(function.isOpaque ? " {:opaque}" : "") \(signature): \(outputType)")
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
    if function.isMutating, let receiverID = function.receiverID, let selfType = function.parameters.first?.type,
      typeContainsData(selfType, datatypes: options.datatypes),
      let domain = contractContext.validity(context.variable(receiverID), type: selfType) {
      postconditions.append("  ensures \(domain)")
    }
    if effectiveResultType != .void, let domain = contractContext.validity(contractContext.result, type: effectiveResultType) {
      postconditions.append("  ensures \(domain)")
    }
    for postcondition in function.ensures { postconditions.append("  ensures \(try contractContext.expression(postcondition))") }
    let derived = function.isPure ? try? derivedLogicalBody(function.body, context: context,
      wrappingOk: function.errorType != nil, voidDefaultOk: function.errorType != nil && function.resultType == .void) : nil
    let usesSlot = function.isPure && (derived == nil || options.logicalBodies[function.id] != nil)
    if function.isPure {
      let body = usesSlot ? "\(context.names.name(.pure(function.id)))\(ghostGenerics)(\(function.parameters.map { context.variable($0.id) }.joined(separator: ", ")))" : derived!
      if function.isOpaque {
        lines += postconditions
      }
      lines += ["{", "  \(body)", "}", "by method {"]
    } else {
      lines += postconditions + ["{"]
    }
    var lowering = DafnyLowering(context: context, directReturns: function.isPure, wrappingOk: function.errorType != nil)
    lowering.localTypes = Dictionary(uniqueKeysWithValues: function.parameters.map { ($0.id, $0.type) })
    if function.isPure && function.isOpaque {
      lowering.write("reveal \(name)();")
    }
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
    if function.isPure && !function.isOpaque && !postconditions.isEmpty {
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
  process.arguments = (binary == nil ? ["dafny"] : []) + ["verify", "--allow-warnings=false", "--verification-time-limit", "30", input.path]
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
