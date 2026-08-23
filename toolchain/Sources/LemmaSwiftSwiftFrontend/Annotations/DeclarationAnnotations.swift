// Gives one declaration its annotation list and its selection. Annotations above the declaration
// and at the uninterrupted start of its body are two attachment points for the same construct.

import LemmaSwiftCompiler
import SwiftSyntax

extension DeclarationScanner {
  /// Both placements compose in source order. This admits direct LemmaScript body-prefix blocks
  /// while also allowing Swift-facing flags such as `pure` to remain above the declaration.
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

    // `decreases` is meaningful on both a declaration and a loop. At the exact boundary where a
    // loop is the declaration's first statement, the enclosing declaration wins, matching the
    // nested-loop attachment rule and LemmaScript. `assert`, `assume`, and `invariant` have no
    // declaration meaning and stay on the first statement.
    let bodyContract = body.filter {
      !$0.kind.governsAStatement || $0.kind == .decreases
    }

    let annotations = leading + bodyContract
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
}
