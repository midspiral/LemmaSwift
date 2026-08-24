// The type rules of the verification subset: which Swift type references have a semantic
// counterpart, whether two types agree, and what a bounded integer can hold.
// Every other resolver defers to this one, so the subset is defined in a single place.

struct SemanticTypeResolver {
  let sink: DiagnosticSink
  let nominals: NominalTable

  /// The same type interpretation as `resolveType`, without diagnostics. Analyses of unselected
  /// declarations use this to ask whether a type is demonstrably the same as a selected type;
  /// an unsupported spelling is simply not evidence and therefore fails closed.
  func resolveTypeIfSupported(_ rawType: RawTypeReference) -> SemanticType? {
    switch rawType.kind {
    case .named:
      return supportedNamedType(rawType)
    case .optional:
      guard rawType.children.count == 1,
        let wrapped = resolveTypeIfSupported(rawType.children[0]),
        wrapped != .void
      else { return nil }
      return .optional(wrapped)
    case .array:
      guard rawType.children.count == 1,
        let element = resolveTypeIfSupported(rawType.children[0]),
        element != .void
      else { return nil }
      return .sequence(element)
    case .dictionary, .tuple, .function, .unsupported:
      return nil
    }
  }

  func resolveType(_ rawType: RawTypeReference, span: SourceSpan) -> SemanticType? {
    switch rawType.kind {
    case .named: return resolveNamedType(rawType, span: span)
    case .optional: return resolveOptionalType(rawType, span: span)
    case .array: return resolveArrayType(rawType, span: span)
    case .dictionary, .tuple, .function, .unsupported: return reportUnsupportedType(rawType, span: span)
    }
  }

  /// The closed table of scalar types the subset admits, spelled both bare and
  /// module-qualified because the extractor preserves whichever the source wrote.
  private func resolveNamedType(_ rawType: RawTypeReference, span: SourceSpan) -> SemanticType? {
    guard let type = supportedNamedType(rawType) else {
      return reportUnsupportedType(rawType, span: span)
    }
    return type
  }

  private func supportedNamedType(_ rawType: RawTypeReference) -> SemanticType? {
    switch rawType.name ?? rawType.spelling {
    case "Bool", "Swift.Bool": return .boolean
    case "Int", "Swift.Int": return .swiftInt
    case "UInt8", "Swift.UInt8": return .swiftUInt8
    case "Void", "Swift.Void", "()": return .void
    case "String", "Swift.String": return .string
    default:
      // A user-defined type is admitted once the module declares it; anything else is refused.
      guard let nominal = nominals.lookup(rawType.name ?? rawType.spelling) else { return nil }
      return .nominal(symbolID: nominal.symbolID)
    }
  }

  /// An unsupported wrapped type reports twice on purpose: once for the inner type from the
  /// recursive call, then once for the optional that cannot be formed around it.
  private func resolveOptionalType(_ rawType: RawTypeReference, span: SourceSpan) -> SemanticType? {
    guard rawType.children.count == 1, let wrapped = resolveType(rawType.children[0], span: span) else {
      sink.diagnostic(
        code: "semantic.type.invalid-optional",
        message: "Optional type '\(rawType.spelling)' must have one supported wrapped type.",
        span: span
      )
      return nil
    }
    guard wrapped != .void else {
      sink.diagnostic(
        code: "semantic.type.optional-void",
        message: "Void cannot be wrapped in an optional type.",
        span: span
      )
      return nil
    }
    return .optional(wrapped)
  }

  /// As with optionals, an unsupported element reports both the inner failure and this one.
  private func resolveArrayType(_ rawType: RawTypeReference, span: SourceSpan) -> SemanticType? {
    guard rawType.children.count == 1, let element = resolveType(rawType.children[0], span: span) else {
      sink.diagnostic(
        code: "semantic.type.invalid-array",
        message: "Array type '\(rawType.spelling)' must have one supported element type.",
        span: span
      )
      return nil
    }
    guard element != .void else {
      sink.diagnostic(
        code: "semantic.type.sequence-void",
        message: "Void cannot be an array element type.",
        span: span
      )
      return nil
    }
    return .sequence(element)
  }

  /// Named types the table does not list and shapes the subset has no counterpart for share
  /// one code, so "outside the subset" always reads the same way.
  private func reportUnsupportedType(_ rawType: RawTypeReference, span: SourceSpan) -> SemanticType? {
    sink.diagnostic(
      code: "semantic.type.unsupported",
      message: "Type '\(rawType.spelling)' is outside the scalar/sequence subset.",
      span: span
    )
    return nil
  }

  /// The no-expectation case succeeds silently: an expression resolved without a type
  /// context is free to be whatever it is.
  func requireExpected(
    _ actual: SemanticType,
    expected: SemanticType?,
    span: SourceSpan
  ) -> Bool {
    guard let expected else { return true }
    return requireType(actual, equals: expected, span: span)
  }

  func requireType(
    _ actual: SemanticType,
    equals expected: SemanticType,
    span: SourceSpan
  ) -> Bool {
    guard actual == expected else {
      sink.diagnostic(
        code: "semantic.type.mismatch",
        message: "Expected \(expected.displayName), found \(actual.displayName).",
        span: span
      )
      return false
    }
    return true
  }

  func isSignedInteger(_ type: SemanticType) -> Bool {
    if case .boundedInteger(_, let signed) = type { return signed }
    return false
  }

  /// Widths outside 1...64 are rejected outright, and the 64- and 63-bit cases short-circuit
  /// because computing their bound would overflow Int64 itself.
  func integerIsRepresentable(_ value: Int64, in type: SemanticType) -> Bool {
    guard case .boundedInteger(let bits, let signed) = type, bits > 0, bits <= 64 else {
      return false
    }
    if signed {
      guard bits < 64 else { return true }
      let limit = Int64(1) << Int64(bits - 1)
      return value >= -limit && value < limit
    }
    guard value >= 0 else { return false }
    guard bits < 63 else { return true }
    return value <= (Int64(1) << Int64(bits)) - 1
  }
}
