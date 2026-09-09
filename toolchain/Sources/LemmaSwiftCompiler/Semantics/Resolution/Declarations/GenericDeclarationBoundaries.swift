// Generic declarations require facts that SourceKit binds but the verification IR cannot yet
// model: imported implementations and macro-expanded bodies. Keep both fail-closed checks here.

struct GenericDeclarationBoundaries {
  static func diagnose(in bundle: RawExtractionBundle, sink: DiagnosticSink) {
    let declarations = bundle.files.flatMap(\.declarations).filter {
      $0.selection == .selected
        && $0.kind == .freeFunction
        && $0.callableSignature?.genericParameters.isEmpty == false
    }
    guard !declarations.isEmpty else { return }

    if bundle.files.contains(where: { !$0.imports.isEmpty }) {
      for declaration in declarations {
        sink.diagnostic(
          code: "semantic.generics.imports-unsupported",
          message:
            "Generic declaration '\(declaration.qualifiedName)' cannot be verified in a source "
            + "bundle with explicit imports because imported type and member bindings are absent "
            + "from Raw extraction.",
          span: declaration.span)
      }
    }

    if bundle.files.contains(where: \.hasPotentialDeclarationMacros) {
      for declaration in declarations {
        sink.diagnostic(
          code: "semantic.generics.macro-expansion-uncertain",
          message:
            "Generic declaration '\(declaration.qualifiedName)' cannot be verified because this "
            + "module contains an attribute or freestanding declaration macro that syntax-only "
            + "extraction cannot expand; generated bodies or same-module overloads could change "
            + "Swift semantics.",
          span: declaration.span)
      }
    }
  }
}
