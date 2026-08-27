// Swift overload ranking is type-directed and is not recreated by the local resolver. Every
// declaration sharing a qualified callable name therefore matters, including an unannotated one
// that reachability would otherwise remove before semantic resolution.

enum CallableOverloadRules {
  static func overloadedQualifiedNames(in bundle: RawExtractionBundle) -> Set<String> {
    let names = bundle.files.flatMap(\.declarations).compactMap { declaration -> String? in
      guard RawDeclarationNamespace.isCallableOverloadParticipant(declaration) else { return nil }
      return declaration.qualifiedName
    }
    return Set(
      Dictionary(grouping: names, by: { $0 })
        .filter { $0.value.count > 1 }
        .keys
    )
  }

  static func validate(
    _ declaration: RawDeclaration,
    overloadedQualifiedNames: Set<String>,
    sink: DiagnosticSink
  ) -> Bool {
    guard overloadedQualifiedNames.contains(declaration.qualifiedName) else { return true }
    sink.diagnostic(
      code: "semantic.callable.overload-unsupported",
      message:
        "Callable '\(declaration.qualifiedName)' has overloads whose Swift dispatch cannot be "
        + "represented by the current verification subset.",
      span: declaration.span
    )
    return false
  }
}
