import LemmaSwiftCompiler
import SwiftSyntax

struct TypeReferenceBuilder {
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

  var inferred: RawTypeReference {
    RawTypeReference(kind: .unsupported, spelling: "<inferred>")
  }
}
