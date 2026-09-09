// Translates a SwiftSyntax `TypeSyntax` into the Raw IR's structural type reference.
// Sits inside the `extract` stage: the resolver later gives these shapes meaning, so all this
// layer has to do is record the shape faithfully and admit when it does not recognise one.

import LemmaSwiftCompiler
import SwiftSyntax

struct TypeReferenceBuilder {
  /// LEFT WHOLE ON PURPOSE. This is one exhaustive, precedence-ordered match over the closed set
  /// of `TypeSyntax` shapes, and the order of the checks is load-bearing:
  ///   * the structural shapes (optional, array, dictionary, tuple, function) are tested first
  ///     because each of them can also satisfy a later, broader test;
  ///   * `AttributedTypeSyntax` is tested LAST among the recognised shapes because it wraps any
  ///     of the shapes above and must inherit the kind/name/children of what it wraps;
  ///   * `.unsupported` is the fallback and therefore has to stay at the bottom.
  /// Splitting the cascade into per-shape helpers would scatter that ordering across the file,
  /// and reordering it is a silent behaviour change rather than a compile error. Do not reorder.
  func build(_ type: TypeSyntax) -> RawTypeReference {
    let spelling = type.trimmedDescription

    if let optional = type.as(OptionalTypeSyntax.self) {
      return RawTypeReference(
        kind: .optional,
        spelling: spelling,
        children: [build(optional.wrappedType)]
      )
    }

    if let array = type.as(ArrayTypeSyntax.self) {
      return RawTypeReference(
        kind: .array,
        spelling: spelling,
        children: [build(array.element)]
      )
    }

    if let dictionary = type.as(DictionaryTypeSyntax.self) {
      return RawTypeReference(
        kind: .dictionary,
        spelling: spelling,
        children: [build(dictionary.key), build(dictionary.value)]
      )
    }

    if let tuple = type.as(TupleTypeSyntax.self) {
      return RawTypeReference(
        kind: .tuple,
        spelling: spelling,
        children: tuple.elements.map { build($0.type) }
      )
    }

    if let function = type.as(FunctionTypeSyntax.self) {
      return RawTypeReference(
        kind: .function,
        spelling: spelling,
        children: function.parameters.map { build($0.type) } + [build(function.returnClause.type)]
      )
    }

    if let member = type.as(MemberTypeSyntax.self), member.name.text == "Keys",
      let (baseName, arguments) = genericType(in: member.baseType), baseName == "Dictionary",
      let key = typeArguments(arguments).first
    {
      return RawTypeReference(kind: .set, spelling: spelling, children: [build(key)])
    }

    if let (name, arguments) = genericType(in: type) {
      // The two standard-library collections are recorded structurally, matching their sugar
      // forms. Any other generic-argument spelling keeps its whole text as a `.named` reference
      // and fails closed at resolution, exactly as it did before.
      let argumentTypes = typeArguments(arguments)
      if name == "Array", argumentTypes.count == 1 {
        return RawTypeReference(
          kind: .array, spelling: spelling, children: [build(argumentTypes[0])])
      }
      if name == "Optional", argumentTypes.count == 1 {
        return RawTypeReference(
          kind: .optional, spelling: spelling, children: [build(argumentTypes[0])])
      }
      if name == "Set", argumentTypes.count == 1 {
        return RawTypeReference(
          kind: .set, spelling: spelling, children: [build(argumentTypes[0])])
      }
      if name == "Dictionary", argumentTypes.count == 2 {
        return RawTypeReference(
          kind: .dictionary,
          spelling: spelling,
          children: [build(argumentTypes[0]), build(argumentTypes[1])]
        )
      }
    }

    if type.is(IdentifierTypeSyntax.self) || type.is(MemberTypeSyntax.self)
      || type.is(SomeOrAnyTypeSyntax.self)
    {
      return RawTypeReference(kind: .named, spelling: spelling, name: spelling)
    }

    if let attributed = type.as(AttributedTypeSyntax.self) {
      let child = build(attributed.baseType)
      return RawTypeReference(
        kind: child.kind, spelling: spelling, name: child.name, children: child.children)
    }

    return RawTypeReference(kind: .unsupported, spelling: spelling)
  }

  var void: RawTypeReference {
    RawTypeReference(kind: .named, spelling: "Void", name: "Void")
  }

  /// A binding with no type annotation is recorded as unsupported rather than guessed at, so the
  /// resolver reports the missing annotation instead of inheriting a wrong type.
  var inferred: RawTypeReference {
    RawTypeReference(kind: .unsupported, spelling: "<inferred>")
  }

  private func genericType(
    in type: TypeSyntax
  ) -> (String, GenericArgumentListSyntax)? {
    if let identifier = type.as(IdentifierTypeSyntax.self),
      let arguments = identifier.genericArgumentClause?.arguments
    {
      return (identifier.name.text, arguments)
    }
    if let member = type.as(MemberTypeSyntax.self),
      let arguments = member.genericArgumentClause?.arguments
    {
      return (member.name.text, arguments)
    }
    return nil
  }

  private func typeArguments(_ arguments: GenericArgumentListSyntax) -> [TypeSyntax] {
    arguments.compactMap { argument in
      if case .type(let argumentType) = argument.argument { return argumentType }
      return nil
    }
  }
}
