// Fail-closed checks on the Raw bundle before semantic resolution consumes compiler evidence.

extension SemanticResolverEngine {
  func validateBundleSchema() {
    guard rawBundle.schemaVersion == RawSourceFile.schemaVersion else {
      sink.diagnostic(
        code: "semantic.unsupported-raw-schema",
        message:
          "Raw IR schema v\(rawBundle.schemaVersion) is unsupported; "
          + "expected v\(RawSourceFile.schemaVersion).",
        span: nil)
      return
    }
    for file in rawBundle.files where file.schemaVersion != RawSourceFile.schemaVersion {
      sink.diagnostic(
        code: "semantic.unsupported-raw-file-schema",
        message:
          "Raw source '\(file.sourcePath)' uses schema v\(file.schemaVersion); "
          + "expected v\(RawSourceFile.schemaVersion).",
        span: nil)
    }
  }

  func validateCompilerBindings() {
    for file in rawBundle.files
    where file.compilerBindings == nil && !file.declarations.isEmpty {
      sink.diagnostic(
        code: "semantic.compiler-bindings-unavailable",
        message:
          "Raw source '\(file.sourcePath)' has no SourceKit bindings; run semantic resolution "
          + "through the compiler-backed extract stage.",
        span: file.declarations.first?.span)
    }
  }
}
