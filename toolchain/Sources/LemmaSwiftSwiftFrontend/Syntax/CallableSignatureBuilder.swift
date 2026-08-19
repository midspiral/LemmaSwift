// Builds the Raw IR signature of anything callable: functions, initializers and the getter of a
// computed property. Part of the `extract` stage — it records the declared shape only, and makes
// no judgement about whether that shape can be verified (that is EligibilityRules' job).

import LemmaSwiftCompiler
import SwiftSyntax

struct CallableSignatureBuilder {
  let sourceMapper: SourceMapper
  let typeBuilder = TypeReferenceBuilder()

  /// A function's own signature. A missing return clause reads as `Void`, never as inferred.
  func build(
    _ signature: FunctionSignatureSyntax,
    modifiers: [String],
    genericParameters: GenericParameterClauseSyntax?
  ) -> RawCallableSignature {
    build(
      parameters: signature.parameterClause.parameters,
      effectSpecifiers: signature.effectSpecifiers,
      returnType: signature.returnClause.map { typeBuilder.build($0.type) } ?? typeBuilder.void,
      modifiers: modifiers,
      genericParameters: genericParameters
    )
  }

  /// The general form. Initializers use it with a return type synthesised from their context,
  /// because swift-syntax gives them no return clause to read.
  func build(
    parameters: FunctionParameterListSyntax,
    effectSpecifiers: FunctionEffectSpecifiersSyntax?,
    returnType: RawTypeReference,
    modifiers: [String],
    genericParameters: GenericParameterClauseSyntax?
  ) -> RawCallableSignature {
    RawCallableSignature(
      parameters: parameters.map(parameter),
      returnType: returnType,
      effects: effects(effectSpecifiers, modifiers: modifiers),
      genericParameters: genericParameters?.parameters.map { $0.name.text } ?? []
    )
  }

  /// A computed property presents as a no-argument callable returning the property's type.
  /// It has no syntax to read effects from, so only the modifier-derived ones can be set.
  func propertySignature(type: RawTypeReference, modifiers: [String]) -> RawCallableSignature {
    RawCallableSignature(
      parameters: [],
      returnType: type,
      effects: RawCallableEffects(
        isStatic: isTypeLevel(modifiers),
        isMutating: modifiers.contains("mutating"),
        isAsync: false,
        throwsKind: .none,
        thrownType: nil
      )
    )
  }

  private func effects(
    _ effectSpecifiers: FunctionEffectSpecifiersSyntax?,
    modifiers: [String]
  ) -> RawCallableEffects {
    let throwsClause = effectSpecifiers?.throwsClause
    let thrownType = throwsClause?.type.map(typeBuilder.build)
    return RawCallableEffects(
      isStatic: isTypeLevel(modifiers),
      isMutating: modifiers.contains("mutating"),
      isAsync: effectSpecifiers?.asyncSpecifier != nil,
      throwsKind: throwsKind(isThrowing: throwsClause != nil, thrownType: thrownType),
      thrownType: thrownType
    )
  }

  /// `throws(E)` and a bare `throws` are distinguished here because a typed throw constrains
  /// what a caller has to handle, and the resolver relies on that distinction.
  private func throwsKind(isThrowing: Bool, thrownType: RawTypeReference?) -> RawThrowsKind {
    guard isThrowing else { return .none }
    return thrownType == nil ? .untyped : .typed
  }

  /// `class` is the older spelling of a type-level member, so both spellings mean "static" here.
  private func isTypeLevel(_ modifiers: [String]) -> Bool {
    modifiers.contains("static") || modifiers.contains("class")
  }

  private func parameter(_ parameter: FunctionParameterSyntax) -> RawParameter {
    let firstName = parameter.firstName.text
    let localName = parameter.secondName?.text ?? firstName
    let externalName = firstName == "_" ? nil : firstName
    let type = typeBuilder.build(parameter.type)
    return RawParameter(
      externalName: externalName,
      localName: localName,
      type: type,
      isInOut: parameter.type.trimmedDescription.hasPrefix("inout "),
      isVariadic: parameter.ellipsis != nil,
      hasDefaultValue: parameter.defaultValue != nil,
      span: sourceMapper.span(of: parameter)
    )
  }
}
