// The rules for where an annotation may appear and how annotations may combine.
// Every rule is checked and every violation reported: validation never stops at the first
// failure, because an author fixing one misuse should see all of them in a single run.

import LemmaSwiftCompiler

extension DeclarationScanner {
  /// Runs all seven rules in a fixed order. The order is observable — diagnostics are later sorted
  /// by offset and then by code, so two rules firing on the same span keep this relative order.
  func validateAnnotations(
    _ annotations: [RawAnnotation],
    declarationKind: RawDeclarationKind,
    hasBody: Bool
  ) {
    reportUnsupportedDeclarationKind(annotations, declarationKind: declarationKind)
    reportDuplicateSingletons(annotations)
    reportDuplicateTypeRefinements(annotations)
    reportExternMisuse(annotations, declarationKind: declarationKind, hasBody: hasBody)
    reportVerifyExternConflict(annotations)
    reportVerifyWithoutBody(annotations, hasBody: hasBody)
    reportStatementDirectivePlacement(annotations)
  }

  /// Only the first offending annotation is reported, so a type carrying five directives does not
  /// produce five copies of the same complaint.
  private func reportUnsupportedDeclarationKind(
    _ annotations: [RawAnnotation],
    declarationKind: RawDeclarationKind
  ) {
    guard !isCallableDeclarationKind(declarationKind),
      let annotation = annotations.first(where: { $0.kind != .contract })
    else { return }

    collectedDiagnostics.append(
      CompilerDiagnostic(
        severity: .error,
        code: "annotation.unsupported-declaration",
        message: "Only 'contract' may annotate this declaration kind.",
        span: annotation.span
      )
    )
  }

  /// The kinds that carry a callable signature, and therefore the only ones a directive other
  /// than 'contract' can say anything meaningful about.
  private func isCallableDeclarationKind(_ kind: RawDeclarationKind) -> Bool {
    let callableKinds: Set<RawDeclarationKind> = [
      .freeFunction, .staticMethod, .instanceMethod,
      .initializer, .computedProperty, .protocolRequirement,
    ]
    return callableKinds.contains(kind)
  }

  /// The span points at the SECOND occurrence, which is the one the author should remove.
  private func reportDuplicateSingletons(_ annotations: [RawAnnotation]) {
    for singleton in [AnnotationKind.verify, .extern, .pure, .decreases] {
      let matches = annotations.filter { $0.kind == singleton }
      guard matches.count > 1 else { continue }
      collectedDiagnostics.append(
        CompilerDiagnostic(
          severity: .error,
          code: "annotation.duplicate-\(singleton.rawValue)",
          message: "Annotation '\(singleton.rawValue)' may appear at most once.",
          span: matches[1].span
        )
      )
    }
  }

  private func reportDuplicateTypeRefinements(_ annotations: [RawAnnotation]) {
    var targets: Set<String> = []
    for annotation in annotations where annotation.kind == .type {
      guard let target = annotation.typeRefinement?.target else { continue }
      guard targets.insert(target).inserted else {
        collectedDiagnostics.append(
          CompilerDiagnostic(
            severity: .error,
            code: "annotation.duplicate-type-refinement",
            message: "Binding '\(target)' may have at most one 'type' refinement.",
            span: annotation.span
          )
        )
        continue
      }
    }
  }

  /// Both checks run. A body-prefix 'extern' on a bodied declaration deliberately emits TWO
  /// diagnostics — wrong placement and wrong declaration — because they are independent mistakes.
  private func reportExternMisuse(
    _ annotations: [RawAnnotation],
    declarationKind: RawDeclarationKind,
    hasBody: Bool
  ) {
    guard let annotation = annotations.first(where: { $0.kind == .extern }) else { return }

    if annotation.placement != .declarationLeading {
      reportExternPlacement(annotation)
    }
    if declarationKind != .protocolRequirement || hasBody {
      reportExternDeclaration(annotation)
    }
  }

  private func reportExternPlacement(_ annotation: RawAnnotation) {
    collectedDiagnostics.append(
      CompilerDiagnostic(
        severity: .error,
        code: "annotation.extern-placement",
        message: "Annotation 'extern' must be declaration-leading.",
        span: annotation.span
      )
    )
  }

  private func reportExternDeclaration(_ annotation: RawAnnotation) {
    collectedDiagnostics.append(
      CompilerDiagnostic(
        severity: .error,
        code: "annotation.extern-declaration",
        message: "'extern' is permitted only on bodyless protocol requirements.",
        span: annotation.span
      )
    )
  }

  /// The span is the 'verify' annotation, not the 'extern' one: 'extern' wins in `selection`, so
  /// 'verify' is the annotation that has no effect and should go.
  private func reportVerifyExternConflict(_ annotations: [RawAnnotation]) {
    guard let verify = annotations.first(where: { $0.kind == .verify }),
      annotations.contains(where: { $0.kind == .extern })
    else { return }

    collectedDiagnostics.append(
      CompilerDiagnostic(
        severity: .error,
        code: "annotation.verify-extern-conflict",
        message: "A declaration cannot be both verified and external.",
        span: verify.span
      )
    )
  }

  private func reportVerifyWithoutBody(_ annotations: [RawAnnotation], hasBody: Bool) {
    guard let verify = annotations.first(where: { $0.kind == .verify }), !hasBody else { return }

    collectedDiagnostics.append(
      CompilerDiagnostic(
        severity: .error,
        code: "annotation.verify-without-body",
        message: "A verified declaration must have a Swift implementation body.",
        span: verify.span
      )
    )
  }

  /// Unlike the rules above, this one reports every misplaced statement-only directive.
  private func reportStatementDirectivePlacement(_ annotations: [RawAnnotation]) {
    let statementDirectives: Set<AnnotationKind> = [.invariant, .assert, .assume]
    for annotation in annotations where statementDirectives.contains(annotation.kind) {
      collectedDiagnostics.append(
        CompilerDiagnostic(
          severity: .error,
          code: "annotation.statement-directive-placement",
          message:
            "Annotation '\(annotation.kind.rawValue)' must attach to a loop or statement inside a body.",
          span: annotation.span
        )
      )
    }
  }
}
