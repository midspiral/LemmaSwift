// The two ways the verification subset reads into a sequence: `s.count` and `s[i]`. They share a
// file because they share a shape — each must first prove its base really is a sequence, and each
// deliberately adds its own diagnostic on top of whatever the base expression already reported, so
// a failure always names the access rule that rejected it and not just the inner mismatch.

extension ExpressionResolver {
  /// Two spellings of one member: `.count` as Swift writes it, and `.length` as the
  /// specification dialect does — contracts are written in LemmaScript's vocabulary, and a
  /// contract ported from there must keep meaning what it meant. Anything else is rejected
  /// before the base is resolved at all, since there is no point typing a receiver we discard.
  func resolveMemberAccess(
    base: ParsedExpression,
    member: String,
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    let rootedInValue = Self.dottedRoot(of: base).map { context.bindings[$0] != nil } ?? false
    // As with calls, a function-scoped generic name wins over a same-named module type. This
    // check must precede enum-case and integer-bound lookup, both of which otherwise interpret
    // their base as a concrete metatype without resolving it lexically.
    if rejectGenericMetatypeReference(base, span: span, context: context) { return nil }
    // `s.utf8.count` and `s.unicodeScalars.count` are text view counts, decided before the
    // general member walk would try to read `utf8` as a stored property of the receiver.
    if case .resolved(let viewCount) = resolveTextViewCount(
      base: base, member: member, span: span, expected: expected, context: &context)
    {
      return viewCount
    }
    if case .resolved(let cluster) = resolveClusterMember(
      base: base, member: member, span: span, expected: expected, context: &context)
    {
      return cluster
    }

    if !rootedInValue {
      if let enumCase = resolveQualifiedEnumCase(
        base: base, member: member, span: span, expected: expected, context: context
      ) {
        return enumCase
      }

      // Swift's fixed-width integer bounds are static properties, but carrying a separate static
      // type-expression node through this small IR would add machinery for four constants only.
      // Recognize the complete admitted table here and lower each bound as a typed literal. The
      // declared type is fixed by the receiver rather than inferred from context: `UInt8.max`
      // remains a UInt8 even where an Int is expected, just as it does in Swift.
      if case .identifier(let typeName, _) = base,
        callables.lexicalTarget(for: typeName, from: context.callableSymbolID) == nil,
        let bound = Self.integerBound(typeName: typeName, member: member)
      {
        guard types.requireExpected(bound.type, expected: expected, span: span) else { return nil }
        return TypedExpression(kind: .integerLiteral(bound.value), type: bound.type, span: span)
      }
    }

    // A user-defined type's stored property is read by the same syntax, so that is tried first:
    // `.count` on a struct that declares one must mean the struct's field, not a sequence count.
    if let typedBase = resolveExpression(base, expected: nil, context: &context),
      case .nominal(let symbolID) = typedBase.type
    {
      if let field = nominals.field(member, of: symbolID) {
        guard types.requireExpected(field.type, expected: expected, span: span) else { return nil }
        return TypedExpression(
          kind: .fieldAccess(base: typedBase, field: member),
          type: field.type,
          span: span
        )
      }
      if member == "rawValue", let nominal = nominals.type(of: symbolID),
        let rawType = nominal.rawType
      {
        let mappings = nominal.rawValueCases
        guard mappings.count == nominal.enumCases.count else {
          sink.diagnostic(
            code: "semantic.enum.incomplete-raw-mapping",
            message: "Enum '\(nominal.qualifiedName)' does not have a complete raw-value mapping.",
            span: span
          )
          return nil
        }
        guard types.requireExpected(rawType, expected: expected, span: span) else { return nil }
        return TypedExpression(
          kind: .enumRawValue(base: typedBase, cases: mappings),
          type: rawType,
          span: span
        )
      }
    }

    // A computed property is written like a field and is a call on the receiver. Tried after a
    // stored property, so a struct that declares both spellings resolves to its own storage.
    if case .identifier(let receiverName, _) = base,
      let binding = context.bindings[receiverName],
      case .nominal(let ownerID) = binding.type,
      let owner = nominals.qualifiedName(of: ownerID),
      case .found(let callable) = callables.lookupExact("\(owner).\(member)"),
      callable.declarationKind == .computedProperty,
      callable.hasReceiver
    {
      let receiver = TypedExpression(
        kind: .identifier(receiverName), type: binding.type, span: base.span)
      return applyCallable(
        callable, receiver: receiver, arguments: [], span: span,
        expected: expected, context: &context)
    }

    if member == "isEmpty" {
      guard let typedBase = resolveExpression(base, expected: nil, context: &context),
        types.requireExpected(.boolean, expected: expected, span: span)
      else { return nil }
      if typedBase.type == .string {
        return TypedExpression(
          kind: .text(.isEmpty, operands: [typedBase]), type: .boolean, span: span)
      }
      // A collection's emptiness is its count reaching zero — desugared here so every layer
      // downstream reuses the count and comparison it already has.
      if case .set = typedBase.type {
        return emptinessComparison(of: typedBase, span: span)
      }
      if case .dictionary = typedBase.type {
        return emptinessComparison(of: typedBase, span: span)
      }
      sink.diagnostic(
        code: "semantic.member.invalid-base",
        message:
          "'.isEmpty' is available only on strings, sets, and dictionaries in the "
          + "verified subset.",
        span: span
      )
      return nil
    }
    if member == "keys" {
      guard let typedBase = resolveExpression(base, expected: nil, context: &context),
        case .dictionary(let keyType, _) = typedBase.type,
        types.requireExpected(.set(element: keyType), expected: expected, span: span)
      else {
        sink.diagnostic(
          code: "semantic.member.invalid-base",
          message: "'.keys' is available only on dictionaries in the verified subset.",
          span: span
        )
        return nil
      }
      return TypedExpression(
        kind: .dictionaryKeys(typedBase), type: .set(element: keyType), span: span)
    }
    guard member == "count" || member == "length" else {
      sink.diagnostic(
        code: "semantic.member.unsupported",
        message: "Member '\(member)' is outside the scalar/sequence subset.",
        span: span
      )
      return nil
    }
    guard let typedBase = resolveExpression(base, expected: nil, context: &context),
      typedBase.type.isCountable,
      types.requireExpected(.swiftInt, expected: expected, span: span)
    else {
      // Emitted alongside whatever the base reported, so `.count` on a non-sequence always
      // names the member rule that failed.
      sink.diagnostic(
        code: "semantic.member.invalid-base",
        message: "'.\(member)' is available only on sequences, strings, sets, and dictionaries.",
        span: span
      )
      return nil
    }
    return textOrSequenceCount(of: typedBase, member: member, span: span)
  }

  /// `.isEmpty` on a collection, as the comparison it means. No overflow or zero check: a count
  /// is never negative and nothing here divides.
  private func emptinessComparison(of base: TypedExpression, span: SourceSpan) -> TypedExpression {
    TypedExpression(
      kind: .binary(
        operator: .equal,
        left: TypedExpression(kind: .sequenceCount(base), type: .swiftInt, span: span),
        right: TypedExpression(kind: .integerLiteral(0), type: .swiftInt, span: span),
        requiresOverflowCheck: false,
        requiresNonZeroCheck: false
      ),
      type: .boolean,
      span: span
    )
  }

  private static func integerBound(typeName: String, member: String) -> (
    value: Int64, type: SemanticType
  )? {
    switch (typeName, member) {
    case ("Int", "min"): (Int64.min, .swiftInt)
    case ("Int", "max"): (Int64.max, .swiftInt)
    case ("UInt8", "min"): (0, .swiftUInt8)
    case ("UInt8", "max"): (Int64(UInt8.max), .swiftUInt8)
    default: nil
    }
  }

  /// A subscript yields the sequence's element type, so the index is checked against `Int` rather
  /// than against the expected type — the expected type belongs to the element that comes out.
  func resolveSubscriptAccess(
    sequence: ParsedExpression,
    index: ParsedExpression,
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard let typedSequence = resolveExpression(sequence, expected: nil, context: &context) else {
      sink.diagnostic(
        code: "semantic.subscript.invalid",
        message: "Subscripts require a sequence or dictionary base.",
        span: span
      )
      return nil
    }
    // `dictionary[key]` is total and optional — Swift's answer for an absent key is nil, so no
    // bounds obligation exists and the result type carries the uncertainty instead.
    if case .dictionary(let keyType, let valueType) = typedSequence.type {
      guard let typedKey = resolveExpression(index, expected: keyType, context: &context),
        types.requireType(typedKey.type, equals: keyType, span: typedKey.span),
        types.requireExpected(.optional(valueType), expected: expected, span: span)
      else { return nil }
      return TypedExpression(
        kind: .dictionaryLookup(dictionary: typedSequence, key: typedKey, default: nil),
        type: .optional(valueType),
        span: span
      )
    }
    guard case .sequence(let elementType) = typedSequence.type,
      let typedIndex = resolveExpression(index, expected: .swiftInt, context: &context),
      types.requireType(typedIndex.type, equals: .swiftInt, span: typedIndex.span),
      types.requireExpected(elementType, expected: expected, span: span)
    else {
      // As above: added to any diagnostic the sequence or index already produced.
      sink.diagnostic(
        code: "semantic.subscript.invalid",
        message: "Subscripts require a sequence and an Int index, or a dictionary and a key.",
        span: span
      )
      return nil
    }
    return TypedExpression(
      kind: .subscriptAccess(sequence: typedSequence, index: typedIndex),
      type: elementType,
      span: span
    )
  }
}
