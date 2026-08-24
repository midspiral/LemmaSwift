// Lowers an exhaustive enum switch. The syntax tree already separates arms, patterns and
// bindings, so what this file decides is which pattern shapes have a verified meaning: `.case`
// and `Type.case` patterns, with associated values bound immutably or ignored. The semantic
// resolver checks constructor arity, labels, types, and exhaustiveness.

import LemmaSwiftCompiler
import SwiftSyntax

extension BodyLowerer {
  func lowerSwitch(_ node: SwitchExprSyntax, store: AnnotationStore) throws -> ParsedStatement {
    let subject = try lowerExpression(node.subject)
    var cases: [ParsedCase] = []
    var defaultBody: [ParsedStatement]?
    var defaultSpan: SourceSpan?

    for arm in node.cases {
      guard case .switchCase(let switchCase) = arm else {
        throw LoweringError(
          code: "semantic.body.unsupported-statement",
          message: "Conditional compilation inside a switch is outside the verification subset.",
          span: span(of: node)
        )
      }
      switch switchCase.label {
      case .case(let label):
        let patterns = try label.caseItems.map(lowerCaseItem)
        let body = try lowerItems(switchCase.statements, store: store)
        cases.append(
          ParsedCase(
            patterns: patterns,
            body: body,
            span: span(of: switchCase)
          )
        )
      case .default(let label):
        guard defaultBody == nil else {
          throw LoweringError(
            code: "semantic.switch.duplicate-default",
            message: "A switch may contain only one default arm.",
            span: span(of: label)
          )
        }
        defaultSpan = span(of: label)
        defaultBody = try lowerItems(switchCase.statements, store: store)
      }
    }
    guard !cases.isEmpty || defaultBody != nil else {
      throw LoweringError(
        code: "semantic.switch.empty",
        message: "A switch in the verification subset must contain at least one arm.",
        span: span(of: node.switchKeyword)
      )
    }
    return .switchStatement(
      subject: subject,
      cases: cases,
      defaultBody: defaultBody,
      defaultSpan: defaultSpan,
      span: span(of: node)
    )
  }

  private func lowerCaseItem(_ item: SwitchCaseItemSyntax) throws -> ParsedCasePattern {
    guard item.whereClause == nil else {
      throw LoweringError(
        code: "semantic.switch.where-clause",
        message: "Switch case 'where' clauses are outside the current verification subset.",
        span: span(of: item)
      )
    }
    return try lowerCasePattern(item.pattern, bindingIntroducer: nil)
  }

  private func lowerCasePattern(
    _ pattern: PatternSyntax, bindingIntroducer: String?
  ) throws -> ParsedCasePattern {
    if let binding = pattern.as(ValueBindingPatternSyntax.self) {
      let introducer = binding.bindingSpecifier.text
      guard introducer != "var" else {
        throw mutableBinding(at: span(of: binding.bindingSpecifier))
      }
      guard bindingIntroducer == nil else {
        throw nestedBinding(at: span(of: binding.bindingSpecifier))
      }
      return try lowerCasePattern(binding.pattern, bindingIntroducer: introducer)
    }
    guard let expressionPattern = pattern.as(ExpressionPatternSyntax.self) else {
      throw LoweringError(
        code: "semantic.switch.bare-binding-pattern",
        message: "Enum cases in a verified switch must be written as '.case' or 'Type.case'.",
        span: span(of: pattern)
      )
    }
    return try lowerCaseExpression(
      expressionPattern.expression, bindingIntroducer: bindingIntroducer)
  }

  private func lowerCaseExpression(
    _ expression: ExprSyntax, bindingIntroducer: String?
  ) throws -> ParsedCasePattern {
    if let member = expression.as(MemberAccessExprSyntax.self) {
      let components = try caseComponents(of: member)
      return ParsedCasePattern(
        typeName: components.typeName,
        caseName: components.caseName,
        bindings: nil,
        span: span(of: member)
      )
    }
    if let call = expression.as(FunctionCallExprSyntax.self),
      let member = call.calledExpression.as(MemberAccessExprSyntax.self)
    {
      let components = try caseComponents(of: member)
      let bindings = try call.arguments.map {
        try lowerCaseBinding($0, bindingIntroducer: bindingIntroducer)
      }
      return ParsedCasePattern(
        typeName: components.typeName,
        caseName: components.caseName,
        bindings: bindings,
        span: span(of: call)
      )
    }
    throw LoweringError(
      code: "semantic.switch.bare-binding-pattern",
      message: "Enum cases in a verified switch must be written as '.case' or 'Type.case'.",
      span: span(of: expression)
    )
  }

  /// `.case` is contextual; `Type.case` and `Outer.Type.case` carry their qualification. The
  /// chain must bottom out in plain names — anything else is not an enum case pattern.
  private func caseComponents(
    of member: MemberAccessExprSyntax
  ) throws -> (typeName: String?, caseName: String) {
    guard member.declName.argumentNames == nil else {
      throw LoweringError(
        code: "semantic.switch.bare-binding-pattern",
        message: "Enum cases in a verified switch must be written as '.case' or 'Type.case'.",
        span: span(of: member)
      )
    }
    let caseName = member.declName.baseName.text
    guard let base = member.base else { return (nil, caseName) }
    var components: [String] = []
    var current: ExprSyntax? = base
    while let expression = current {
      if let reference = expression.as(DeclReferenceExprSyntax.self) {
        components.insert(reference.baseName.text, at: 0)
        current = nil
      } else if let nested = expression.as(MemberAccessExprSyntax.self) {
        components.insert(nested.declName.baseName.text, at: 0)
        current = nested.base
        if current == nil {
          throw LoweringError(
            code: "semantic.switch.bare-binding-pattern",
            message: "Enum cases in a verified switch must be written as '.case' or 'Type.case'.",
            span: span(of: member)
          )
        }
      } else {
        throw LoweringError(
          code: "semantic.switch.bare-binding-pattern",
          message: "Enum cases in a verified switch must be written as '.case' or 'Type.case'.",
          span: span(of: expression)
        )
      }
    }
    return (components.joined(separator: "."), caseName)
  }

  /// One associated value in the pattern. A binding may be introduced once for the whole case
  /// (`case let .value(x)`) or at its own position (`case .value(let x)`); `_` deliberately
  /// binds nothing.
  private func lowerCaseBinding(
    _ argument: LabeledExprSyntax, bindingIntroducer: String?
  ) throws -> ParsedCaseBinding {
    let label = argument.label.flatMap { $0.text == "_" ? nil : $0.text }
    let expression = argument.expression

    if expression.is(DiscardAssignmentExprSyntax.self) {
      return ParsedCaseBinding(label: label, name: nil, span: span(of: argument))
    }
    if let patternExpression = expression.as(PatternExprSyntax.self) {
      return try lowerCaseBindingPattern(
        patternExpression.pattern,
        label: label,
        argumentSpan: span(of: argument),
        bindingIntroducer: bindingIntroducer
      )
    }
    if let reference = expression.as(DeclReferenceExprSyntax.self),
      reference.argumentNames == nil
    {
      guard bindingIntroducer == "let" else {
        throw LoweringError(
          code: "semantic.switch.value-pattern",
          message: "Enum associated values must be bound with 'let' or ignored with '_'.",
          span: span(of: reference)
        )
      }
      return ParsedCaseBinding(
        label: label, name: reference.baseName.text, span: span(of: argument))
    }
    throw LoweringError(
      code: "semantic.syntax.expected-identifier",
      message: "Expected an immutable binding or '_' in the enum associated-value pattern.",
      span: span(of: expression)
    )
  }

  private func lowerCaseBindingPattern(
    _ pattern: PatternSyntax,
    label: String?,
    argumentSpan: SourceSpan,
    bindingIntroducer: String?
  ) throws -> ParsedCaseBinding {
    if let binding = pattern.as(ValueBindingPatternSyntax.self) {
      guard binding.bindingSpecifier.text != "var" else {
        throw mutableBinding(at: span(of: binding.bindingSpecifier))
      }
      guard bindingIntroducer == nil else {
        throw nestedBinding(at: span(of: binding.bindingSpecifier))
      }
      guard let identifier = binding.pattern.as(IdentifierPatternSyntax.self) else {
        throw LoweringError(
          code: "semantic.syntax.expected-identifier",
          message: "Expected an immutable binding or '_' in the enum associated-value pattern.",
          span: span(of: binding.pattern)
        )
      }
      return ParsedCaseBinding(
        label: label, name: identifier.identifier.text, span: argumentSpan)
    }
    if pattern.is(WildcardPatternSyntax.self) {
      return ParsedCaseBinding(label: label, name: nil, span: argumentSpan)
    }
    // A bare name in pattern position — `case let .pair(left, right)` — binds through the
    // case-wide introducer; without one it is a value pattern the subset refuses.
    if let identifier = pattern.as(IdentifierPatternSyntax.self) {
      guard bindingIntroducer == "let" else {
        throw LoweringError(
          code: "semantic.switch.value-pattern",
          message: "Enum associated values must be bound with 'let' or ignored with '_'.",
          span: span(of: identifier)
        )
      }
      return ParsedCaseBinding(
        label: label, name: identifier.identifier.text, span: argumentSpan)
    }
    throw LoweringError(
      code: "semantic.syntax.expected-identifier",
      message: "Expected an immutable binding or '_' in the enum associated-value pattern.",
      span: span(of: pattern)
    )
  }

  private func mutableBinding(at span: SourceSpan) -> LoweringError {
    LoweringError(
      code: "semantic.switch.mutable-binding",
      message: "Mutable enum case bindings are outside the current verification subset.",
      span: span
    )
  }

  private func nestedBinding(at span: SourceSpan) -> LoweringError {
    LoweringError(
      code: "semantic.switch.nested-binding",
      message: "An enum pattern cannot nest 'let' inside a case-wide 'let'.",
      span: span
    )
  }
}
