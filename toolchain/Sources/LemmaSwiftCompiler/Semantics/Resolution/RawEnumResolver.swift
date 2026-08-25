// Resolves the part of an enum that Swift's RawRepresentable synthesis contributes: the admitted
// backing type and the complete, unique integer assigned to each payload-free case.

struct ResolvedRawEnum: Sendable {
  let type: SemanticType?
  let valuesByCaseSymbolID: [String: Int64]
}

struct ResolvedRawEnumInheritance: Sendable {
  let type: SemanticType?
}

struct RawEnumResolver {
  private static let markerConformances = Set([
    "Equatable", "Sendable", "Hashable", "CaseIterable", "Codable",
  ])
  private static let unsupportedSwiftRawTypes = Set([
    "String", "Character", "Float", "Double", "Int8", "Int16", "Int32", "Int64", "UInt",
    "UInt16", "UInt32", "UInt64",
  ])

  let sink: DiagnosticSink

  func resolveCases(
    _ cases: [RawDeclaration],
    inheritance: ResolvedRawEnumInheritance
  ) -> ResolvedRawEnum? {
    guard let values = resolveValues(for: cases, rawType: inheritance.type) else { return nil }
    return ResolvedRawEnum(type: inheritance.type, valuesByCaseSymbolID: values)
  }

  /// The wrapper distinguishes "ordinary enum" from "inheritance was invalid", both of which
  /// would otherwise be nil.
  func resolveInheritance(of enumeration: RawDeclaration) -> ResolvedRawEnumInheritance? {
    let inherited = enumeration.nominalSignature?.inheritedTypes ?? []
    let rawTypes = inherited.filter { $0.kind == .named && supportedRawType($0.name) != nil }
    guard rawTypes.count <= 1 else {
      diagnose(
        "semantic.enum.multiple-raw-types",
        "A raw-value enum must have exactly one raw type.",
        at: enumeration.span
      )
      return nil
    }
    if let rawType = rawTypes.first, inherited.first != rawType {
      diagnose(
        "semantic.enum.raw-type-position",
        "The raw type '\(rawType.spelling)' must be first in the inheritance clause.",
        at: enumeration.span
      )
      return nil
    }
    if let unsupported = inherited.first(where: { !isAdmittedInheritance($0) }) {
      diagnoseUnsupportedInheritance(unsupported, enumeration: enumeration)
      return nil
    }
    return ResolvedRawEnumInheritance(
      type: rawTypes.first.flatMap { supportedRawType($0.name) }
    )
  }

  private func resolveValues(
    for cases: [RawDeclaration],
    rawType: SemanticType?
  ) -> [String: Int64]? {
    guard let rawType else {
      guard let explicit = cases.first(where: { $0.enumRawValue != nil }) else { return [:] }
      diagnose(
        "semantic.enum.raw-value-without-type",
        "An enum case may declare a raw value only when its enum declares a raw type.",
        at: explicit.enumRawValue?.span ?? explicit.span
      )
      return nil
    }
    if let payload = cases.first(where: { !($0.callableSignature?.parameters.isEmpty ?? true) }) {
      diagnose(
        "semantic.enum.raw-associated-value",
        "A raw-value enum case cannot carry associated values.",
        at: payload.span
      )
      return nil
    }

    var previous: Int64?
    var owners: [Int64: RawDeclaration] = [:]
    var values: [String: Int64] = [:]
    for enumCase in cases {
      guard let value = resolveValue(for: enumCase, after: previous) else { return nil }
      guard valueFits(value, rawType) else {
        diagnose(
          "semantic.enum.raw-value-range",
          "Raw value \(value) is outside \(rawType.displayName).",
          at: enumCase.enumRawValue?.span ?? enumCase.span
        )
        return nil
      }
      if let owner = owners[value] {
        diagnose(
          "semantic.enum.duplicate-raw-value",
          "Raw value \(value) is already used by case '\(owner.qualifiedName)'.",
          at: enumCase.enumRawValue?.span ?? enumCase.span
        )
        return nil
      }
      previous = value
      owners[value] = enumCase
      values[enumCase.symbolID] = value
    }
    return values
  }

  private func resolveValue(
    for enumCase: RawDeclaration,
    after previous: Int64?
  ) -> Int64? {
    if let expression = enumCase.enumRawValue {
      guard let value = integerLiteral(expression) else {
        diagnose(
          "semantic.enum.raw-value-expression",
          "An Int or UInt8 enum raw value must be a decimal integer literal.",
          at: expression.span
        )
        return nil
      }
      return value
    }
    guard let previous else { return 0 }
    let incremented = previous.addingReportingOverflow(1)
    guard !incremented.overflow else {
      diagnose(
        "semantic.enum.raw-value-overflow",
        "The implicitly assigned enum raw value overflows Int.",
        at: enumCase.span
      )
      return nil
    }
    return incremented.partialValue
  }

  /// Accepts the literal forms SwiftSyntax gives decimal raw values, including a directly
  /// prefixed minus. Arithmetic expressions are deliberately not folded into constants here.
  private func integerLiteral(_ expression: ParsedExpression) -> Int64? {
    switch expression {
    case .integer(let value, _):
      value
    case .unary("-", .integer(let magnitude, _), _):
      magnitude == Int64.min ? nil : -magnitude
    default:
      nil
    }
  }

  private func supportedRawType(_ name: String?) -> SemanticType? {
    guard let name, let standardName = standardLibraryName(name) else { return nil }
    switch standardName {
    case "Int": return .swiftInt
    case "UInt8": return .swiftUInt8
    default: return nil
    }
  }

  private func isAdmittedInheritance(_ inherited: RawTypeReference) -> Bool {
    guard inherited.kind == .named, let name = inherited.name,
      let standardName = standardLibraryName(name)
    else { return false }
    return Self.markerConformances.contains(standardName) || supportedRawType(name) != nil
  }

  private func diagnoseUnsupportedInheritance(
    _ inherited: RawTypeReference,
    enumeration: RawDeclaration
  ) {
    let name = inherited.name ?? inherited.spelling
    let isRawType = standardLibraryName(name).map(Self.unsupportedSwiftRawTypes.contains) ?? false
    diagnose(
      isRawType ? "semantic.enum.raw-type" : "semantic.enum.inheritance",
      isRawType
        ? "Enum raw type '\(inherited.spelling)' is unsupported; use Int or UInt8."
        : "Enum inheritance '\(inherited.spelling)' is not a supported marker conformance.",
      at: enumeration.span
    )
  }

  /// SwiftSyntax preserves qualified standard-library spellings. Treat `Swift.Int` exactly like
  /// `Int`, but do not silently accept a similarly named type from another module.
  private func standardLibraryName(_ name: String) -> String? {
    if !name.contains(".") { return name }
    guard name.hasPrefix("Swift.") else { return nil }
    return String(name.dropFirst("Swift.".count))
  }

  private func valueFits(_ value: Int64, _ type: SemanticType) -> Bool {
    switch type {
    case .boundedInteger(bits: 64, signed: true): true
    case .boundedInteger(bits: 8, signed: false): value >= 0 && value <= Int64(UInt8.max)
    default: false
    }
  }

  private func diagnose(_ code: String, _ message: String, at span: SourceSpan) {
    sink.diagnostic(code: code, message: message, span: span)
  }
}
