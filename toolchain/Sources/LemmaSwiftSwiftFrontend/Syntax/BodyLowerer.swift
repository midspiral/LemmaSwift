// Lowers a preserved Swift body from swift-syntax into the Parsed statement tree the resolver
// verifies. This replaces re-parsing a flattened token stream: the operator-folded syntax tree
// is the authority on structure, so precedence, associativity, trailing commas and statement
// boundaries are Swift's own, not a second grammar's. Anything the subset cannot express fails
// closed as a recorded lowering failure, surfaced only if the declaration is selected.
//
// Statement `//@` directives are scanned here too — they live in comment trivia, which only
// this layer can still see. The scan runs for every preserved body so malformed annotations
// are reported exactly as before, whether or not the body lowers.

import LemmaSwiftCompiler
import SwiftSyntax

/// What lowering one body produced. `failure` is nil exactly when `statements` is present.
struct LoweredBody {
  let statements: [ParsedStatement]?
  let failure: CompilerDiagnostic?
  let diagnostics: [CompilerDiagnostic]
  let attachedOffsets: Set<Int>
}

struct LoweringError: Error {
  let code: String
  let message: String
  let span: SourceSpan
}

struct BodyLowerer {
  let sourceMapper: SourceMapper
  let annotationAttachment: AnnotationAttachment
  let foldErrors: FoldErrorIndex

  /// Directives attached to each statement, mutable because a loop takes the loop clauses off
  /// the first statement inside its body — LemmaScript's attachment rule.
  final class AnnotationStore {
    var byItem: [SyntaxIdentifier: [RawAnnotation]] = [:]
  }

  func lower(_ body: Syntax, excludingAnnotationOffsets: Set<Int>) -> LoweredBody {
    var diagnostics: [CompilerDiagnostic] = []
    var attachedOffsets: Set<Int> = []
    let store = AnnotationStore()
    scanAnnotations(
      in: body,
      excludingOffsets: excludingAnnotationOffsets,
      into: store,
      diagnostics: &diagnostics,
      attachedOffsets: &attachedOffsets
    )
    do {
      let statements = try lowerBodyBlock(body, store: store)
      return LoweredBody(
        statements: statements, failure: nil,
        diagnostics: diagnostics, attachedOffsets: attachedOffsets)
    } catch let error as LoweringError {
      let failure = CompilerDiagnostic(
        severity: .error, code: error.code, message: error.message, span: error.span)
      return LoweredBody(
        statements: nil, failure: failure,
        diagnostics: diagnostics, attachedOffsets: attachedOffsets)
    } catch {
      let failure = CompilerDiagnostic(
        severity: .error,
        code: "semantic.body.invalid",
        message: "Could not lower the preserved Swift body: \(error).",
        span: sourceMapper.span(of: body)
      )
      return LoweredBody(
        statements: nil, failure: failure,
        diagnostics: diagnostics, attachedOffsets: attachedOffsets)
    }
  }

  // MARK: - Statement annotations

  /// Pre-order over every statement in the body, mirroring the order the preserved-tree scan
  /// used to parse them in, so annotation diagnostics keep their order and count.
  private func scanAnnotations(
    in syntax: Syntax,
    excludingOffsets: Set<Int>,
    into store: AnnotationStore,
    diagnostics: inout [CompilerDiagnostic],
    attachedOffsets: inout Set<Int>
  ) {
    if let item = syntax.as(CodeBlockItemSyntax.self) {
      let found = annotationAttachment
        .comments(preceding: item.firstToken(viewMode: .sourceAccurate))
        .filter { !excludingOffsets.contains($0.span.start.utf8Offset) }
      if !found.isEmpty {
        store.byItem[item.id] = annotationAttachment.parse(
          comments: found,
          placement: .statementLeading,
          diagnostics: &diagnostics,
          attachedOffsets: &attachedOffsets
        )
      }
    }
    for child in syntax.children(viewMode: .sourceAccurate) {
      scanAnnotations(
        in: child,
        excludingOffsets: excludingOffsets,
        into: store,
        diagnostics: &diagnostics,
        attachedOffsets: &attachedOffsets
      )
    }
  }

  // MARK: - Blocks

  /// A callable body is a code block; a computed property may instead preserve its accessor
  /// block, of which only the shorthand getter form is a bare statement list.
  private func lowerBodyBlock(_ body: Syntax, store: AnnotationStore) throws -> [ParsedStatement] {
    guard !body.hasError else {
      throw LoweringError(
        code: "semantic.body.missing-token",
        message: "The selected declaration contains parser-recovery tokens.",
        span: sourceMapper.span(of: body)
      )
    }
    // The operator folder recovers from errors so unselected code costs nothing — but recovery
    // invents a grouping, and verifying an invented grouping would prove a program Swift never
    // accepted. A body the folder reported on is therefore refused outright.
    if let reason = foldErrors.message(overlapping: sourceMapper.span(of: body)) {
      throw LoweringError(
        code: "semantic.expression.unsupported",
        message: "Operator sequence could not be folded: \(reason).",
        span: sourceMapper.span(of: body)
      )
    }
    if let block = body.as(CodeBlockSyntax.self) {
      return try lowerItems(block.statements, store: store)
    }
    if let accessors = body.as(AccessorBlockSyntax.self) {
      guard case .getter(let items) = accessors.accessors else {
        throw LoweringError(
          code: "semantic.body.expected-block",
          message: "A selected declaration body must be a Swift code block.",
          span: sourceMapper.span(of: body)
        )
      }
      return try lowerItems(items, store: store)
    }
    throw LoweringError(
      code: "semantic.body.expected-block",
      message: "A selected declaration body must be a Swift code block.",
      span: sourceMapper.span(of: body)
    )
  }

  func lowerItems(
    _ items: CodeBlockItemListSyntax, store: AnnotationStore
  ) throws -> [ParsedStatement] {
    var statements: [ParsedStatement] = []
    for item in items {
      let directives = store.byItem[item.id] ?? []
      statements += proofSteps(above: directives)
      let statement = try lowerItem(item, store: store)
      try requireDirectivesHaveAStatementMeaning(directives, statement: statement)
      statements.append(statement)
    }
    return statements
  }

  /// `assert` and `assume` directives above a statement, as statements in their own right.
  /// Anything else on the item belongs to the statement itself and is left alone.
  private func proofSteps(above directives: [RawAnnotation]) -> [ParsedStatement] {
    directives.compactMap { directive in
      guard let expression = directive.expression else { return nil }
      let step: ProofStep
      switch directive.kind {
      case .assert: step = .assert
      case .assume: step = .assume
      default: return nil
      }
      return .proofStep(
        step,
        ParsedExpression.fromSpecification(expression, span: directive.span),
        directive.span
      )
    }
  }

  /// Every attached directive must be consumed by the construct that owns it. Declaration
  /// body-prefix directives were removed by the exclusion set; seeing one here means it was
  /// written in the middle of a body, where accepting it would silently ignore the author's
  /// intent.
  private func requireDirectivesHaveAStatementMeaning(
    _ directives: [RawAnnotation],
    statement: ParsedStatement
  ) throws {
    let governsLoop: Bool =
      switch statement {
      case .whileLoop, .forLoop, .repeatLoop: true
      default: false
      }
    for directive in directives {
      switch directive.kind {
      case .assert, .assume:
        continue
      case .invariant, .decreases:
        guard governsLoop else {
          throw LoweringError(
            code: "semantic.body.directive-without-loop",
            message:
              "'\(directive.kind.rawValue)' applies to a loop, and the statement below it is not one.",
            span: directive.span
          )
        }
      case .contract, .verify, .requires, .ensures, .type, .pure, .extern:
        throw LoweringError(
          code: "semantic.body.declaration-directive-mid-body",
          message:
            "'\(directive.kind.rawValue)' applies to the enclosing declaration and must be written above it or at the uninterrupted start of its body.",
          span: directive.span
        )
      }
    }
  }

  /// The invariants and measure a loop's directives carry. Shared by every loop form so they
  /// all read the same directives the same way.
  func loopClauses(
    leading: [RawAnnotation],
    bodyPrefix: [RawAnnotation]
  ) throws -> (invariants: [ParsedExpression], decreases: ParsedExpression?) {
    let leadingClauses = leading.filter { $0.kind == .invariant || $0.kind == .decreases }
    let directives = leadingClauses + bodyPrefix
    let decreasesDirectives = directives.filter { $0.kind == .decreases }
    if decreasesDirectives.count > 1 {
      throw LoweringError(
        code: "semantic.loop.duplicate-decreases",
        message: "A loop may have at most one 'decreases' annotation.",
        span: decreasesDirectives[1].span
      )
    }
    var invariants: [ParsedExpression] = []
    var decreases: ParsedExpression?
    for directive in directives {
      guard let expression = directive.expression else { continue }
      let converted = ParsedExpression.fromSpecification(expression, span: directive.span)
      switch directive.kind {
      case .invariant: invariants.append(converted)
      case .decreases: decreases = converted
      default: continue
      }
    }
    return (invariants, decreases)
  }

  /// A loop accepts its clauses in either of the two shared placements: above the loop keyword,
  /// or as the uninterrupted annotation prefix on the first statement inside its braces. Taking
  /// them off the first statement here is what resolves the nested-loop boundary: clauses at the
  /// top of a loop body always describe the enclosing loop, LemmaScript's attachment rule.
  func lowerLoopBody(
    _ block: CodeBlockSyntax, store: AnnotationStore
  ) throws -> (statements: [ParsedStatement], prefixDirectives: [RawAnnotation]) {
    var prefix: [RawAnnotation] = []
    if let first = block.statements.first, var attached = store.byItem[first.id] {
      prefix = attached.filter { $0.kind == .invariant || $0.kind == .decreases }
      attached.removeAll { $0.kind == .invariant || $0.kind == .decreases }
      store.byItem[first.id] = attached
    }
    return (try lowerItems(block.statements, store: store), prefix)
  }

  // MARK: - Shared helpers

  func span(of node: some SyntaxProtocol) -> SourceSpan {
    sourceMapper.span(of: node)
  }

  /// A span running from the start of `start` to the end of `end`, keeping the file of `start`.
  func joined(_ start: SourceSpan, _ end: SourceSpan) -> SourceSpan {
    SourceSpan(file: start.file, start: start.start, end: end.end)
  }

  func unsupportedExpression(_ token: String, at span: SourceSpan) -> LoweringError {
    LoweringError(
      code: "semantic.expression.unsupported",
      message: "Expression token '\(token)' is outside the verification subset.",
      span: span
    )
  }
}
