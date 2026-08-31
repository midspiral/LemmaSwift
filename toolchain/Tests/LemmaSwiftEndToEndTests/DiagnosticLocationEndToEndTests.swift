// Diagnostic locations (LS-10): every rendered diagnostic that knows its source position
// says so, in the compiler-standard `file:line:column:` prefix editors hyperlink. These pin
// the renderer (the description of a failed resolution names file and line), the parse
// diagnostics' locations, and the annotation refinement — a malformed specification
// expression points at the exact column inside the expression, not at the comment.

import Foundation
import LemmaSwiftCompiler
import LemmaSwiftSwiftFrontend
import Testing

private func resolve(_ source: String, path: String = "Located.swift") -> SemanticResolutionResult
{
  let raw = SwiftSourceFrontend().parse(source: source, sourcePath: path, moduleName: "Core")
  return SemanticResolver(defaultModuleName: "Core")
    .resolve(RawExtractionBundle(files: [raw]))
}

@Test
func failedResolutionDescribesItselfWithFileAndLine() {
  let source = """
    //@ pure
    //@ verify
    //@ ensures \\result == unknownName(x)
    public func f(_ x: Int) -> Int { return x }
    """
  let result = resolve(source)
  #expect(!result.succeeded)
  let described = SemanticResolutionError(diagnostics: result.diagnostics).description
  #expect(described.contains("Located.swift:3:"), Comment(rawValue: described))
  #expect(described.contains("semantic.call.unknown"))
}

@Test
func annotationExpressionErrorsPointInsideTheExpression() throws {
  let source = """
    //@ pure
    //@ verify
    //@ ensures \\result >=
    public func f(_ x: Int) -> Int { return x }
    """
  let result = resolve(source)
  let diagnostic = try #require(
    result.diagnostics.first { $0.code == "annotation.invalid-expression" })
  let span = try #require(diagnostic.span)
  #expect(span.start.line == 3)
  // The error is pinpointed after `>=`, where the missing operand belongs — not at the
  // start of the comment. Computed from the source so the fixture cannot drift.
  let annotationLine = "//@ ensures \\result >="
  #expect(span.start.column > annotationLine.count - 2)
  #expect(diagnostic.consoleDescription.hasPrefix("Located.swift:3:"))
}

@Test
func swiftParseDiagnosticsRenderLocated() {
  let result = resolve("let a = 1 let b = 2\n", path: "Junk.swift")
  let parse = result.diagnostics.first { $0.code == "swift.parse" }
  #expect(parse != nil)
  #expect(parse?.consoleDescription.hasPrefix("Junk.swift:1:") == true)
}

@Test
func spanlessDiagnosticsRenderWithoutAPhantomLocation() {
  let diagnostic = CompilerDiagnostic(
    severity: .error, code: "sample.code", message: "message text")
  #expect(diagnostic.consoleDescription == "sample.code: message text")
  let located = CompilerDiagnostic(
    severity: .error, code: "sample.code", message: "message text",
    span: SourceSpan(
      file: "A.swift",
      start: SourcePosition(utf8Offset: 10, line: 2, column: 5),
      end: SourcePosition(utf8Offset: 12, line: 2, column: 7)
    )
  )
  #expect(located.consoleDescription == "A.swift:2:5: sample.code: message text")
}
