// Resolves the part of an enum that Swift's RawRepresentable synthesis contributes: the admitted
// backing type and the complete, unique integer assigned to each payload-free case.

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
  let namespace: RawDeclarationNamespace
  /// A String raw type is admitted only where the profile models Swift's `==`: the synthesized
  /// initializer compares raw values, and comparing them by scalar sequence would be wrong.
  let textProfile: VerificationTextProfile

  /// The wrapper distinguishes "ordinary enum" from "inheritance was invalid", both of which
  /// would otherwise be nil.
  func resolveInheritance(of enumeration: RawDeclaration) -> ResolvedRawEnumInheritance? {
    let inherited = enumeration.nominalSignature?.inheritedTypes ?? []
    let rawTypes = inherited.filter {
      $0.kind == .named
        && supportedRawType($0.name, from: enumeration.symbolID) != nil
    }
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
    if let unsupported = inherited.first(where: {
      !isAdmittedInheritance($0, from: enumeration.symbolID)
    }) {
      diagnoseUnsupportedInheritance(unsupported, enumeration: enumeration)
      return nil
    }
    return ResolvedRawEnumInheritance(
      type: rawTypes.first.flatMap {
        supportedRawType($0.name, from: enumeration.symbolID)
      }
    )
  }

  private func supportedRawType(_ name: String?, from symbolID: String) -> SemanticType? {
    guard let name, let standardName = standardLibraryName(name, from: symbolID) else { return nil }
    switch standardName {
    case "Int": return .swiftInt
    case "UInt8": return .swiftUInt8
    case "String": return textProfile.stringEquality == .unavailable ? nil : .string
    default: return nil
    }
  }

  private func isAdmittedInheritance(_ inherited: RawTypeReference, from symbolID: String) -> Bool {
    guard inherited.kind == .named, let name = inherited.name,
      let standardName = standardLibraryName(name, from: symbolID)
    else { return false }
    return Self.markerConformances.contains(standardName)
      || supportedRawType(name, from: symbolID) != nil
  }

  private func diagnoseUnsupportedInheritance(
    _ inherited: RawTypeReference,
    enumeration: RawDeclaration
  ) {
    let name = inherited.name ?? inherited.spelling
    let isRawType =
      standardLibraryName(name, from: enumeration.symbolID)
      .map(Self.unsupportedSwiftRawTypes.contains) ?? false
    diagnose(
      isRawType ? "semantic.enum.raw-type" : "semantic.enum.inheritance",
      isRawType
        ? "Enum raw type '\(inherited.spelling)' is unsupported here; use Int, UInt8, or String "
          + "under a text profile that models equality (asciiNoCR, unicodeNFC, grapheme)."
        : "Enum inheritance '\(inherited.spelling)' is not a supported marker conformance.",
      at: enumeration.span
    )
  }

  /// SwiftSyntax preserves qualified standard-library spellings, but `Swift` is still a lexical
  /// type root: a local nominal with that name wins over the imported module qualifier.
  private func standardLibraryName(_ name: String, from symbolID: String) -> String? {
    guard namespace.lexicalTypeTarget(for: name, from: symbolID) == nil else { return nil }
    if !name.contains(".") { return name }
    guard name.hasPrefix("Swift.") else { return nil }
    return String(name.dropFirst("Swift.".count))
  }

  private func diagnose(_ code: String, _ message: String, at span: SourceSpan) {
    sink.diagnostic(code: code, message: message, span: span)
  }
}
