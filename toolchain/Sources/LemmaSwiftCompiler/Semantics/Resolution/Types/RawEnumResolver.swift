struct ResolvedRawEnum: Sendable {
  let type: SemanticType?
  let valuesByCaseSymbolID: [String: TypedRawValue]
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
  let bindings: CompilerBindingIndex
  let textProfile: VerificationTextProfile

  func resolveInheritance(of enumeration: RawDeclaration) -> ResolvedRawEnumInheritance? {
    let inherited = enumeration.nominalSignature?.inheritedTypes ?? []
    let rawTypes = inherited.filter {
      $0.kind == .named
        && supportedRawType($0.name, from: enumeration.symbolID, span: enumeration.span) != nil
    }
    guard rawTypes.count <= 1 else {
      return sink.reject(
        "semantic.enum.multiple-raw-types",
        "A raw-value enum must have exactly one raw type.", at: enumeration.span
      )
    }
    if let rawType = rawTypes.first, inherited.first != rawType {
      return sink.reject(
        "semantic.enum.raw-type-position",
        "The raw type '\(rawType.spelling)' must be first in the inheritance clause.",
        at: enumeration.span
      )
    }
    if let unsupported = inherited.first(where: {
      !isAdmittedInheritance($0, from: enumeration.symbolID, span: enumeration.span)
    }) {
      diagnoseUnsupportedInheritance(unsupported, enumeration: enumeration)
      return nil
    }
    return ResolvedRawEnumInheritance(
      type: rawTypes.first.flatMap {
        supportedRawType($0.name, from: enumeration.symbolID, span: enumeration.span)
      }
    )
  }

  private func supportedRawType(
    _ name: String?, from symbolID: String, span: SourceSpan
  ) -> SemanticType? {
    guard let name, let standardName = standardLibraryName(name, from: symbolID, span: span)
    else { return nil }
    switch standardName {
    case "Int": return .swiftInt
    case "UInt8": return .swiftUInt8
    case "String": return textProfile.stringEquality == .unavailable ? nil : .string
    default: return nil
    }
  }

  private func isAdmittedInheritance(
    _ inherited: RawTypeReference, from symbolID: String, span: SourceSpan
  ) -> Bool {
    guard inherited.kind == .named, let name = inherited.name,
      let standardName = standardLibraryName(name, from: symbolID, span: span)
    else { return false }
    return Self.markerConformances.contains(standardName)
      || supportedRawType(name, from: symbolID, span: span) != nil
  }

  private func diagnoseUnsupportedInheritance(
    _ inherited: RawTypeReference,
    enumeration: RawDeclaration
  ) {
    let name = inherited.name ?? inherited.spelling
    let isRawType =
      standardLibraryName(name, from: enumeration.symbolID, span: enumeration.span)
      .map(Self.unsupportedSwiftRawTypes.contains) ?? false
    sink.diagnostic(
      code: isRawType ? "semantic.enum.raw-type" : "semantic.enum.inheritance",
      message: isRawType
        ? "Enum raw type '\(inherited.spelling)' is unsupported here; use Int, UInt8, or String "
          + "under a text profile that models equality (asciiNoCR, unicodeNFC, grapheme)."
        : "Enum inheritance '\(inherited.spelling)' is not a supported marker conformance.",
      span: enumeration.span
    )
  }

  private func standardLibraryName(
    _ name: String, from symbolID: String, span: SourceSpan
  ) -> String? {
    guard
      case .external(let reference) = bindings.lookup(
        at: span, purpose: .type, writtenName: name)
    else { return nil }
    return Self.standardLibraryNamesByUSR[reference.usr]
  }

  private static let standardLibraryNamesByUSR: [String: String] = [
    "s:SQ": "Equatable",
    "s:SH": "Hashable",
    "s:s8SendableP": "Sendable",
    "s:s7Codablea": "Codable",
    "s:s12CaseIterableP": "CaseIterable",
    "s:Si": "Int",
    "s:s5UInt8V": "UInt8",
    "s:SS": "String",
    "s:SJ": "Character",
    "s:Sf": "Float",
    "s:Sd": "Double",
  ]
}
