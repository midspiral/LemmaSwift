// Fails closed where syntax-only macro handling would make generic verification describe a
// different Swift declaration or body. A macro can generate peers inside the current module, and
// an attached body macro can replace the implementation that Raw preserved. Compiler expansion is
// required to make either case safe.

struct GenericMacroBoundary {
  static func diagnose(in bundle: RawExtractionBundle, sink: DiagnosticSink) {
    guard bundle.files.contains(where: \.hasPotentialDeclarationMacros) else { return }

    let declarations = bundle.files.flatMap(\.declarations).filter {
      $0.selection == .selected
        && $0.kind == .freeFunction
        && $0.callableSignature?.genericParameters.isEmpty == false
    }
    for declaration in declarations {
      sink.diagnostic(
        code: "semantic.generics.macro-expansion-uncertain",
        message:
          "Generic declaration '\(declaration.qualifiedName)' cannot be verified because this "
          + "module contains an attribute or freestanding declaration macro that syntax-only "
          + "extraction cannot expand; generated bodies or same-module overloads could change "
          + "Swift semantics.",
        span: declaration.span
      )
    }
  }
}
