// The entry point of the `parse` stage: Swift source text in, Raw IR out.
// It owns nothing but sequencing — parsing, declaration collection and the three diagnostic
// sources are combined here so the rest of the frontend never has to think about ordering.

import LemmaSwiftCompiler
import LemmaSwiftHashing
import SwiftDiagnostics
import SwiftOperators
import SwiftParser
import SwiftParserDiagnostics
import SwiftSyntax

public struct SwiftSourceFrontend: SourceFrontend, Sendable {
  /// Stamped into every RawSourceFile and printed by the CLI's `--version`, so a Raw IR bundle
  /// can be traced back to the extractor that produced it.
  public static let generatorVersion = LemmaSwiftVersion.current

  /// The annotation dialect this frontend accepts. It is recorded in the bundle so a consumer
  /// can refuse Raw IR written against a spec language it does not understand.
  public static let specificationLanguageVersion = "lemmaswift-spec-0.3"

  public init() {}

  /// Never throws and never returns partially: a file that fails to parse still yields a
  /// RawSourceFile, carrying the parse diagnostics and whatever declarations survived, so the
  /// rest of the pipeline can report on it instead of stopping.
  public func parse(source: String, sourcePath: String, moduleName: String?) -> RawSourceFile {
    let tree = Parser.parse(source: source)
    let sourceMapper = SourceMapper(
      file: sourcePath,
      converter: SourceLocationConverter(fileName: sourcePath, tree: tree)
    )

    // Operator folding is what gives infix expressions Swift's grouping; body lowering reads the
    // folded tree, so precedence is the standard operator table's, never a table of this
    // project's. A fold error is recorded and recovered from: it only surfaces if a selected
    // body still contains the flat sequence it left behind.
    var foldErrors = FoldErrorIndex()
    let folded =
      OperatorTable.standardOperators
      .foldAll(tree) { foldErrors.record($0, sourceMapper: sourceMapper) }
      .as(SourceFileSyntax.self) ?? tree

    let collector = DeclarationCollector(
      moduleName: moduleName, sourceMapper: sourceMapper, foldErrors: foldErrors)
    collector.walk(folded)
    let collected = collector.result
    let diagnostics = sortedDiagnostics(
      source: source, tree: tree, sourceMapper: sourceMapper, collected: collected)

    return RawSourceFile(
      generatorVersion: Self.generatorVersion,
      specificationLanguageVersion: Self.specificationLanguageVersion,
      moduleName: moduleName,
      sourcePath: sourcePath,
      sourceHash: SourceDigest.sha256(source),
      hasPotentialDeclarationMacros: DeclarationMacroScanner.hasPotentialDeclarationMacros(
        in: tree),
      imports: collected.imports,
      declarations: collected.declarations,
      diagnostics: diagnostics
    )
  }

  /// Gathers parse, declaration and detached-annotation diagnostics in exactly that order and
  /// then sorts them. `Array.sort` is not stable, so the gathering order is part of the
  /// observable output and must not be rearranged.
  private func sortedDiagnostics(
    source: String,
    tree: SourceFileSyntax,
    sourceMapper: SourceMapper,
    collected: CollectedDeclarations
  ) -> [CompilerDiagnostic] {
    var diagnostics = parseDiagnostics(in: tree, sourceMapper: sourceMapper)
    diagnostics += collected.diagnostics
    diagnostics += DetachedAnnotationScanner.diagnostics(
      source: source,
      sourceMapper: sourceMapper,
      attachedOffsets: collected.attachedAnnotationOffsets
    )
    diagnostics.sort(by: Self.isOrderedBefore)
    return diagnostics
  }

  private func parseDiagnostics(
    in tree: SourceFileSyntax,
    sourceMapper: SourceMapper
  ) -> [CompilerDiagnostic] {
    ParseDiagnosticsGenerator.diagnostics(for: tree).map { diagnostic in
      CompilerDiagnostic(
        severity: severity(diagnostic.diagMessage.severity),
        code: "swift.parse",
        message: diagnostic.message,
        span: sourceMapper.point(at: diagnostic.position)
      )
    }
  }

  private func severity(
    _ severity: SwiftDiagnostics.DiagnosticSeverity
  ) -> LemmaSwiftCompiler.DiagnosticSeverity {
    switch severity {
    case .error: .error
    case .warning: .warning
    case .note, .remark: .note
    }
  }

  /// Frontend diagnostics are ordered by source offset, then by code. Spanless diagnostics sort
  /// last via an `Int.max` sentinel. This is deliberately NOT the compiler's
  /// `[CompilerDiagnostic].sortedForDeterminism()`; the two orderings must not be unified.
  private static func isOrderedBefore(
    _ left: CompilerDiagnostic,
    _ right: CompilerDiagnostic
  ) -> Bool {
    let leftOffset = left.span?.start.utf8Offset ?? Int.max
    let rightOffset = right.span?.start.utf8Offset ?? Int.max
    if leftOffset == rightOffset { return left.code < right.code }
    return leftOffset < rightOffset
  }
}
