import Foundation
import LemmaSwiftCompiler
import SwiftDiagnostics
import SwiftParser
import SwiftParserDiagnostics
import SwiftSyntax

public struct SwiftSourceFrontend: SourceFrontend, Sendable {
  public static let generatorVersion = "0.1.0-dev"
  public static let specificationLanguageVersion = "lemmaswift-spec-0.1"

  public init() {}

  public func parse(source: String, sourcePath: String, moduleName: String?) -> RawSourceFile {
    let tree = Parser.parse(source: source)
    let converter = SourceLocationConverter(fileName: sourcePath, tree: tree)
    let sourceMapper = SourceMapper(file: sourcePath, converter: converter)

    var diagnostics = ParseDiagnosticsGenerator.diagnostics(for: tree).map { diagnostic in
      CompilerDiagnostic(
        severity: severity(diagnostic.diagMessage.severity),
        code: "swift.parse",
        message: diagnostic.message,
        span: sourceMapper.point(at: diagnostic.position)
      )
    }

    let collector = DeclarationCollector(moduleName: moduleName, sourceMapper: sourceMapper)
    collector.walk(tree)
    let result = collector.result
    diagnostics += result.diagnostics
    diagnostics += detachedAnnotationDiagnostics(
      source: source,
      sourceMapper: sourceMapper,
      attachedOffsets: result.attachedAnnotationOffsets
    )
    diagnostics.sort {
      let left = $0.span?.start.utf8Offset ?? Int.max
      let right = $1.span?.start.utf8Offset ?? Int.max
      if left == right { return $0.code < $1.code }
      return left < right
    }

    return RawSourceFile(
      generatorVersion: Self.generatorVersion,
      specificationLanguageVersion: Self.specificationLanguageVersion,
      moduleName: moduleName,
      sourcePath: sourcePath,
      sourceHash: SourceDigest.sha256(source),
      imports: result.imports,
      declarations: result.declarations,
      diagnostics: diagnostics
    )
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

  private func detachedAnnotationDiagnostics(
    source: String,
    sourceMapper: SourceMapper,
    attachedOffsets: Set<Int>
  ) -> [CompilerDiagnostic] {
    let bytes = Array(source.utf8)
    var diagnostics: [CompilerDiagnostic] = []
    var lineStart = 0

    while lineStart <= bytes.count {
      let lineEnd = bytes[lineStart...].firstIndex(of: 10) ?? bytes.count
      var commentStart = lineStart
      while commentStart < lineEnd, bytes[commentStart] == 32 || bytes[commentStart] == 9 {
        commentStart += 1
      }

      if commentStart + 3 <= lineEnd,
        bytes[commentStart] == 47,
        bytes[commentStart + 1] == 47,
        bytes[commentStart + 2] == 64,
        !attachedOffsets.contains(commentStart)
      {
        let text = String(decoding: bytes[commentStart..<lineEnd], as: UTF8.self)
        let keyword =
          text.dropFirst(3).split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        let span = sourceMapper.span(
          from: AbsolutePosition(utf8Offset: commentStart),
          to: AbsolutePosition(utf8Offset: lineEnd)
        )
        let isLoopDirective = keyword == "invariant" || keyword == "done_with"
        diagnostics.append(
          CompilerDiagnostic(
            severity: .error,
            code: isLoopDirective
              ? "annotation.loop-directive-unavailable"
              : "annotation.detached",
            message: isLoopDirective
              ? "Loop directives are planned for a later Raw IR schema."
              : "Annotation is not directly attached to a supported declaration or body prefix.",
            span: span
          )
        )
      }

      if lineEnd == bytes.count { break }
      lineStart = lineEnd + 1
    }

    return diagnostics
  }
}
