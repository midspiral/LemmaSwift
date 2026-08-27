// Generic declaration semantics must come entirely from the extracted source module. Imported
// types, overloads, and extensions are absent from Raw IR, so syntax-only resolution cannot prove
// that an imported declaration did not change a generic helper's Swift meaning.

struct GenericImportBoundary {
  static func diagnose(in bundle: RawExtractionBundle, sink: DiagnosticSink) {
    guard bundle.files.contains(where: { !$0.imports.isEmpty }) else { return }

    for declaration in bundle.files.flatMap(\.declarations)
    where declaration.selection == .selected
      && declaration.kind == .freeFunction
      && declaration.callableSignature?.genericParameters.isEmpty == false
    {
      sink.diagnostic(
        code: "semantic.generics.imports-unsupported",
        message:
          "Generic declaration '\(declaration.qualifiedName)' cannot be verified in a source "
          + "bundle with explicit imports because imported type and member bindings are absent "
          + "from Raw extraction.",
        span: declaration.span
      )
    }
  }
}
