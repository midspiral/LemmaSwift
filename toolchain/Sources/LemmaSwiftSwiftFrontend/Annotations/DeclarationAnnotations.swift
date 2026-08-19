// Gives one declaration its annotation list and its selection.
// A declaration may carry annotations above it OR at the top of its body, never both, so this is
// where the two candidate sets are gathered and one of them is chosen.

import LemmaSwiftCompiler
import SwiftSyntax

extension DeclarationScanner {
  /// Annotations may sit above the declaration or at the top of its body, never both. Both
  /// placements are parsed unconditionally, so a malformed comment is reported wherever it was
  /// written even when the other placement is the one that wins.
  func annotations(
    declaration: Syntax,
    bodyFirstToken: TokenSyntax?,
    declarationKind: RawDeclarationKind,
    hasBody: Bool
  ) -> [RawAnnotation] {
    let leading = parsedAnnotations(
      preceding: declaration.firstToken(viewMode: .sourceAccurate),
      placement: .declarationLeading
    )
    let body = parsedAnnotations(preceding: bodyFirstToken, placement: .bodyPrefix)

    // A statement directive above the body's first statement is not a second contract — it
    // governs that statement, and the body preserver has already recorded it there. Counting it
    // as a body-prefix contract made `//@ assert` illegal as the first line of any function that
    // has a leading contract, which is where a proof step most naturally goes.
    let bodyContract = body.filter { !$0.kind.governsAStatement }

    if !leading.isEmpty, !bodyContract.isEmpty {
      reportMixedPlacement(span: bodyContract.first?.span)
      return []
    }


    let annotations = leading.isEmpty ? bodyContract : leading
    validateAnnotations(annotations, declarationKind: declarationKind, hasBody: hasBody)
    return annotations
  }

  /// `extern` outranks `verify`, and any annotation at all — even a bare contract — makes a
  /// declaration contract-only rather than unannotated.
  func selection(for annotations: [RawAnnotation]) -> RawSelection {
    if annotations.contains(where: { $0.kind == .extern }) { return .external }
    if annotations.contains(where: { $0.kind == .verify }) { return .selected }
    if !annotations.isEmpty { return .contractOnly }
    return .unannotated
  }

  private func parsedAnnotations(
    preceding token: TokenSyntax?,
    placement: AnnotationPlacement
  ) -> [RawAnnotation] {
    annotationAttachment.parse(
      comments: annotationAttachment.comments(preceding: token),
      placement: placement,
      diagnostics: &collectedDiagnostics,
      attachedOffsets: &attachedAnnotationOffsets
    )
  }

  private func reportMixedPlacement(span: SourceSpan?) {
    collectedDiagnostics.append(
      CompilerDiagnostic(
        severity: .error,
        code: "annotation.mixed-placement",
        message: "Do not mix declaration-leading and body-prefix annotations on one declaration.",
        span: span
      )
    )
  }
}
