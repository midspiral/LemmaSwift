// The pipeline's first stage, as a contract: source text in, Raw IR out. Declared here
// rather than beside the Raw IR so the compiler does not have to depend on any particular
// Swift parser — `LemmaSwiftSwiftFrontend` supplies the only implementation today.

/// `parse` never fails: a source it cannot handle still returns a `RawSourceFile`, with
/// the reasons recorded in that file's `diagnostics` rather than thrown.
public protocol SourceFrontend: Sendable {
  func parse(source: String, sourcePath: String, moduleName: String?) -> RawSourceFile
}
