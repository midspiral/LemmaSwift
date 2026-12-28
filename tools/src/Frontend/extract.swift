import Foundation
import SwiftSyntax

private func validateDeclaration(_ function: FunctionDeclSyntax, selected: Bool,
  isExtern: Bool = false, assumeFinal: Bool = false) throws {
  guard selected else { return }
  var isIdentifierName = false
  if case .identifier = function.name.tokenKind { isIdentifierName = true }
  let isSupportedOperator: Bool
  if case .binaryOperator(let op) = function.name.tokenKind,
    ["<", "-", "+", "^"].contains(op),
    function.modifiers.contains(where: { $0.name.text == "static" }),
    function.signature.parameterClause.parameters.count == 2 {
    isSupportedOperator = true
  } else {
    isSupportedOperator = false
  }
  guard isIdentifierName || isSupportedOperator else {
    throw TranslationError("custom operator functions are unsupported")
  }
  let access = ["private", "fileprivate", "internal", "public", "package", "static", "mutating", "nonisolated", "final"]
  let allowedAttrs: Set<String> = ["discardableResult", "inlinable", "usableFromInline", "available", "Sendable", "MainActor"]
  let attrsOK = function.attributes.allSatisfy { element in
    guard let attr = element.as(AttributeSyntax.self) else { return false }
    return allowedAttrs.contains(attr.attributeName.trimmedDescription)
  }
  guard attrsOK,
    function.modifiers.allSatisfy({ access.contains($0.name.text) && $0.detail == nil })
  else {
    throw TranslationError("function attributes and non-access modifiers are unsupported")
  }
  let isStatic = function.modifiers.contains { $0.name.text == "static" }
  if assumeFinal {
    guard !isStatic,
      let cls = enclosingStatelessClass(function),
      !cls.modifiers.contains(where: { $0.name.text == "final" }),
      !function.modifiers.contains(where: { $0.name.text == "final" || $0.name.text == "private" }) else {
      throw TranslationError("//@ assume_final is only valid on a non-final, non-private instance method of a stateless non-final class")
    }
  }
  try validateFunctionOwner(function, allowStaticClass: isStatic || isStatelessClassMethod(function, isExtern: isExtern, assumeFinal: assumeFinal))
  let fnGenericNames = Set((function.genericParameterClause?.parameters ?? []).compactMap { try? swiftIdentifier($0.name) })
  guard (isExtern || function.body != nil),
    whereClauseSupportsOnlyEquatable(function.genericWhereClause, generics: fnGenericNames) else {
    throw TranslationError("verified functions need a body and support only Equatable/Hashable where requirements")
  }
  if let effects = function.signature.effectSpecifiers {
    guard effects.asyncSpecifier == nil else {
      throw TranslationError("async verified functions are unsupported")
    }
    if let throwsClause = effects.throwsClause {
      guard throwsClause.throwsSpecifier.text == "throws" else {
        throw TranslationError("rethrows verified functions are unsupported")
      }
    }
  }
  for parameter in function.genericParameterClause?.parameters ?? [] {
    let inheritedOK = parameter.inheritedType == nil
      || ["Equatable", "Swift.Equatable", "Hashable", "Swift.Hashable"].contains(parameter.inheritedType!.trimmedDescription)
    guard parameter.attributes.isEmpty, parameter.specifier == nil, inheritedOK else {
      throw TranslationError("only unconstrained or Equatable/Hashable generic parameters are supported")
    }
  }
  if !isExtern {
    for parameter in function.signature.parameterClause.parameters {
      guard parameter.attributes.isEmpty, parameter.modifiers.isEmpty,
        parameter.ellipsis == nil,
        !parameter.type.is(AttributedTypeSyntax.self)
      else {
        throw TranslationError("parameter attributes, ownership, inout, and variadics are unsupported")
      }
    }
  }
}

private final class UnsupportedSyntax: SyntaxVisitor {
  var reason: String?
  init() { super.init(viewMode: .sourceAccurate) }
  override func visit(_ node: IfConfigDeclSyntax) -> SyntaxVisitorContinueKind {
    reason = "conditional compilation is unsupported"
    return .skipChildren
  }
  override func visit(_ node: MacroExpansionExprSyntax) -> SyntaxVisitorContinueKind {
    reason = "macro expansion is unsupported"
    return .skipChildren
  }
  override func visit(_ node: MacroExpansionDeclSyntax) -> SyntaxVisitorContinueKind {
    reason = "macro expansion is unsupported"
    return .skipChildren
  }
}

func extractModule(source: String, file: String = "<input>") throws -> RawModule {
  let parsed = try parseSwiftSyntax(source)
  var functions: [RawFunction] = []
  let attachment = try SourceAnnotations(source: source, tree: parsed, file: file)
  let declarations = FunctionSyntaxCollector()
  declarations.walk(parsed)
  for function in declarations.functions {
    let annotations = attachment.declaration(function)
    let isExtern = annotations.contains { $0.kind == "extern" }
    let assumeFinal = annotations.contains { $0.kind == "assume_final" }
    let inProtocol = isInsideProtocol(function)
    let selected = annotations.contains { $0.kind == "verify" } || (isExtern && !inProtocol)
    try locating(function, file: file) {
      try validateDeclaration(function, selected: selected, isExtern: isExtern && !inProtocol, assumeFinal: assumeFinal)
      if selected {
        if !isExtern {
          let unsupported = UnsupportedSyntax()
          unsupported.walk(function)
          if let reason = unsupported.reason { throw TranslationError(reason) }
        }
        functions.append(RawFunction(syntax: function,
          contracts: annotations.map { (kind: $0.kind, text: $0.text) }))
      }
    }
  }
  var computedProperties: [RawComputedProperty] = []
  let properties = PropertySyntaxCollector()
  properties.walk(parsed)
  for property in properties.properties {
    let annotations = attachment.declaration(property)
    let isExtern = annotations.contains { $0.kind == "extern" }
    let selected = annotations.contains { $0.kind == "verify" } || (isExtern && !isInsideProtocol(property))
    guard selected else { continue }
    try locating(property, file: file) {
      let isStatic = property.modifiers.contains { $0.name.text == "static" }
      try validateFunctionOwner(property, allowStaticClass: isStatic)
      guard property.bindings.count == 1, let binding = property.bindings.first,
        let pattern = binding.pattern.as(IdentifierPatternSyntax.self) else {
        throw TranslationError("verified computed properties require a single typed getter")
      }
      let getter: CodeBlockItemListSyntax
      var getterBlock: CodeBlockSyntax? = nil
      if isExtern && binding.accessorBlock == nil && isStatic &&
        (property.bindingSpecifier.tokenKind == .keyword(.let) || property.bindingSpecifier.tokenKind == .keyword(.var)) {
        getter = CodeBlockItemListSyntax([])
      } else {
        guard binding.typeAnnotation != nil, let accessors = binding.accessorBlock else {
          throw TranslationError("verified computed properties require a single typed getter")
        }
        if let list = accessors.accessors.as(CodeBlockItemListSyntax.self) {
          getter = list
        } else if let decls = accessors.accessors.as(AccessorDeclListSyntax.self),
          decls.allSatisfy({ ["get", "set"].contains($0.accessorSpecifier.text) }),
          let getDecl = decls.first(where: { $0.accessorSpecifier.text == "get" }),
          let body = getDecl.body {
          getter = body.statements
          getterBlock = body
        } else {
          throw TranslationError("verified computed properties support only a getter (with optional unverified setter)")
        }
      }
      if !isExtern {
        let unsupported = UnsupportedSyntax()
        unsupported.walk(getter)
        if let reason = unsupported.reason { throw TranslationError(reason) }
      }
      computedProperties.append(RawComputedProperty(decl: property, binding: binding,
        name: pattern.identifier, getter: getter, getterBlock: getterBlock,
        contracts: annotations.map { (kind: $0.kind, text: $0.text) }))
    }
  }
  var initializers: [RawInitializer] = []
  let initCollector = InitializerSyntaxCollector()
  initCollector.walk(parsed)
  for initializer in initCollector.initializers {
    let annotations = attachment.declaration(initializer)
    let isExtern = annotations.contains { $0.kind == "extern" }
    let selected = annotations.contains { $0.kind == "verify" } || (isExtern && !isInsideProtocol(initializer))
    guard selected else { continue }
    try locating(initializer, file: file) {
      try validateFunctionOwner(initializer, allowStaticClass: isExtern)
      guard (isExtern || initializer.body != nil), initializer.genericParameterClause == nil,
        initializer.genericWhereClause == nil else {
        throw TranslationError("verified initializers require a body and no extra generic clauses")
      }
      if let effects = initializer.signature.effectSpecifiers {
        guard effects.asyncSpecifier == nil, effects.throwsClause == nil else {
          throw TranslationError("async and throwing verified initializers are unsupported")
        }
      }
      if !isExtern {
        for parameter in initializer.signature.parameterClause.parameters {
          guard parameter.attributes.isEmpty, parameter.modifiers.isEmpty,
            parameter.ellipsis == nil,
            !parameter.type.is(AttributedTypeSyntax.self) else {
            throw TranslationError("parameter attributes, ownership, inout, and variadics are unsupported")
          }
        }
        let unsupported = UnsupportedSyntax()
        unsupported.walk(initializer)
        if let reason = unsupported.reason { throw TranslationError(reason) }
      }
      initializers.append(RawInitializer(syntax: initializer,
        contracts: annotations.map { (kind: $0.kind, text: $0.text) }))
    }
  }
  var opaqueTypes: [RawOpaqueType] = []
  let typeCollector = OpaqueTypeSyntaxCollector()
  typeCollector.walk(parsed)
  for decl in typeCollector.declarations {
    let annotations = attachment.declaration(decl)
    guard let externAnn = annotations.first(where: { $0.kind == "extern" }),
      let capability = OpaqueCapability(annotationText: externAnn.text) else { continue }
    try locating(decl, file: file) {
      let typeName: String
      if let ext = decl.as(ExtensionDeclSyntax.self) {
        guard ext.memberBlock.members.isEmpty else {
          throw TranslationError("//@ extern opaque(...) extension must have an empty body; put //@ extern methods in a separate extension")
        }
        guard ext.genericWhereClause == nil, ext.inheritanceClause == nil else {
          throw TranslationError("//@ extern opaque(...) extension cannot have where or inheritance clauses")
        }
        guard !isInsideFunctionOrCondition(decl) else {
          throw TranslationError("//@ extern opaque(...) cannot be declared inside a function or conditional block")
        }
        typeName = ext.extendedType.trimmedDescription
      } else if let s = decl.as(StructDeclSyntax.self) {
        guard s.genericParameterClause == nil, s.genericWhereClause == nil else {
          throw TranslationError("//@ extern opaque(...) does not support generic types")
        }
        guard !isInsideFunctionOrCondition(decl) else {
          throw TranslationError("//@ extern opaque(...) cannot be declared inside a function or conditional block")
        }
        typeName = sourceOwner(decl).map { "\($0).\(s.name.text)" } ?? s.name.text
      } else if let e = decl.as(EnumDeclSyntax.self) {
        guard e.genericParameterClause == nil, e.genericWhereClause == nil else {
          throw TranslationError("//@ extern opaque(...) does not support generic types")
        }
        guard !isInsideFunctionOrCondition(decl) else {
          throw TranslationError("//@ extern opaque(...) cannot be declared inside a function or conditional block")
        }
        typeName = sourceOwner(decl).map { "\($0).\(e.name.text)" } ?? e.name.text
      } else if let c = decl.as(ClassDeclSyntax.self) {
        guard c.genericParameterClause == nil, c.genericWhereClause == nil else {
          throw TranslationError("//@ extern opaque(...) does not support generic types")
        }
        guard !isInsideFunctionOrCondition(decl) else {
          throw TranslationError("//@ extern opaque(...) cannot be declared inside a function or conditional block")
        }
        typeName = sourceOwner(decl).map { "\($0).\(c.name.text)" } ?? c.name.text
      } else {
        throw TranslationError("//@ extern opaque(...) can only annotate a struct, enum, class, or empty extension")
      }
      opaqueTypes.append(RawOpaqueType(syntax: decl, typeName: typeName, capability: capability))
    }
  }
  let selectedOffsets = Set(functions.map { $0.syntax.positionAfterSkippingLeadingTrivia.utf8Offset })
    .union(computedProperties.map { $0.decl.positionAfterSkippingLeadingTrivia.utf8Offset })
    .union(initializers.map { $0.syntax.positionAfterSkippingLeadingTrivia.utf8Offset })
  for (offset, annotations) in attachment.declarations {
    if annotations.contains(where: { $0.kind == "verify" }), !selectedOffsets.contains(offset) {
      throw TranslationError("Selected declaration is not yet supported; only functions, initializers, and computed properties can be verified",
        span: sourceSpan(at: offset, in: parsed, file: file))
    }
  }
  let unselectedCollector = UnselectedContractCollector(attachment: attachment, selectedOffsets: selectedOffsets)
  unselectedCollector.walk(parsed)
  return RawModule(source: source, functions: functions, computedProperties: computedProperties,
    initializers: initializers, opaqueTypes: opaqueTypes, unselectedContracts: unselectedCollector.items)
}

private func isComputedOnlyProperty(_ accessorBlock: AccessorBlockSyntax) -> Bool {
  if accessorBlock.accessors.is(CodeBlockItemListSyntax.self) { return true }
  if let list = accessorBlock.accessors.as(AccessorDeclListSyntax.self) {
    return !list.contains { ["willSet", "didSet"].contains($0.accessorSpecifier.text) }
  }
  return false
}

private func enclosingStatelessClass(_ function: FunctionDeclSyntax) -> ClassDeclSyntax? {
  var parent = function.parent
  var enclosingClass: ClassDeclSyntax? = nil
  while let current = parent {
    if let cls = current.as(ClassDeclSyntax.self) {
      enclosingClass = cls
      break
    }
    if current.is(StructDeclSyntax.self) || current.is(EnumDeclSyntax.self)
      || current.is(ActorDeclSyntax.self) || current.is(ProtocolDeclSyntax.self)
      || current.is(ExtensionDeclSyntax.self) {
      return nil
    }
    parent = current.parent
  }
  guard let cls = enclosingClass, cls.genericParameterClause == nil else { return nil }
  let isPrivateMethod = function.modifiers.contains { $0.name.text == "private" }
  if !isPrivateMethod {
    for member in cls.memberBlock.members {
      if let prop = member.decl.as(VariableDeclSyntax.self),
        !prop.modifiers.contains(where: { $0.name.text == "static" || $0.name.text == "class" }),
        prop.bindings.contains(where: { binding in
          guard let block = binding.accessorBlock else { return true }
          return !isComputedOnlyProperty(block)
        }) {
        return nil
      }
    }
  }
  let selfChecker = SelfReferenceChecker()
  if let body = function.body { selfChecker.walk(body) }
  return selfChecker.referencesSelf ? nil : cls
}

private func isStatelessClassMethod(_ function: FunctionDeclSyntax, isExtern: Bool = false,
  assumeFinal: Bool = false) -> Bool {
  guard let cls = enclosingStatelessClass(function) else { return false }
  if isExtern || assumeFinal { return true }
  let classIsFinal = cls.modifiers.contains { $0.name.text == "final" }
  let methodIsFinalOrPrivate = function.modifiers.contains { $0.name.text == "final" || $0.name.text == "private" }
  return classIsFinal || methodIsFinalOrPrivate
}

private final class SelfReferenceChecker: SyntaxVisitor {
  var referencesSelf = false
  init() { super.init(viewMode: .sourceAccurate) }
  override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
    if node.baseName.text == "self" { referencesSelf = true; return .skipChildren }
    return .visitChildren
  }
}

private func isInsideProtocol(_ node: some SyntaxProtocol) -> Bool {
  var parent = node.parent
  while let current = parent {
    if current.is(ProtocolDeclSyntax.self) { return true }
    parent = current.parent
  }
  return false
}

private func validateFunctionOwner(_ node: some SyntaxProtocol, allowStaticClass: Bool = false) throws {
  var parent = node.parent
  var sawClass = false
  var sawValueOwner = false
  while let node = parent {
    if node.is(StructDeclSyntax.self) || node.is(EnumDeclSyntax.self) {
      sawValueOwner = true
    }
    if node.is(ClassDeclSyntax.self) {
      if (!allowStaticClass && !sawValueOwner) || sawClass {
        throw TranslationError("Selected callable has an unsupported owner or conditional declaration")
      }
      sawClass = true
      parent = node.parent
      continue
    }
    if let ifConfig = node.as(IfConfigDeclSyntax.self) {
      let isTopLevel = ifConfig.parent?.parent?.is(CodeBlockItemListSyntax.self) == true
        && ifConfig.parent?.parent?.parent?.is(SourceFileSyntax.self) == true
      if !isTopLevel {
        throw TranslationError("Selected callable has an unsupported owner or conditional declaration")
      }
      parent = node.parent
      continue
    }
    if node.is(ActorDeclSyntax.self) || node.is(ProtocolDeclSyntax.self)
      || node.is(FunctionDeclSyntax.self) {
      throw TranslationError("Selected callable has an unsupported owner or conditional declaration")
    }
    if let ext = node.as(ExtensionDeclSyntax.self), let whereClause = ext.genericWhereClause {
      guard ext.inheritanceClause == nil && isSupportedExtensionWhereClause(whereClause) else {
        throw TranslationError("Constrained extensions are unsupported")
      }
    }
    parent = node.parent
  }
}

// This is a source owner spelling for placing compiler-checked helpers, not type lookup.
func sourceExtensionWhereClause(_ node: some SyntaxProtocol) -> String {
  var clauses: [String] = []
  var parent = node.parent
  while let current = parent {
    if let extended = current.as(ExtensionDeclSyntax.self), let wc = extended.genericWhereClause {
      clauses.insert(wc.trimmedDescription, at: 0)
    }
    parent = current.parent
  }
  return clauses.isEmpty ? "" : " " + clauses.joined(separator: " ")
}

func sourceOwner(_ node: some SyntaxProtocol) -> String? {
  var parts: [String] = []
  var parent = node.parent
  while let node = parent {
    if let type = node.as(StructDeclSyntax.self) { parts.insert(type.name.text, at: 0) }
    if let type = node.as(EnumDeclSyntax.self) { parts.insert(type.name.text, at: 0) }
    if let type = node.as(ClassDeclSyntax.self) { parts.insert(type.name.text, at: 0) }
    if let extended = node.as(ExtensionDeclSyntax.self) {
      parts.insert(extended.extendedType.trimmedDescription, at: 0)
    }
    parent = node.parent
  }
  return parts.isEmpty ? nil : parts.joined(separator: ".")
}

func propertyHelperOwner(_ node: some SyntaxProtocol, isStatic: Bool) -> (owner: String?, accessPrefix: String) {
  var parts: [(name: String, isPrivate: Bool)] = []
  var parent = node.parent
  while let current = parent {
    if let type = current.as(StructDeclSyntax.self) {
      parts.insert((type.name.text, type.modifiers.contains { $0.name.text == "private" }), at: 0)
    } else if let type = current.as(EnumDeclSyntax.self) {
      parts.insert((type.name.text, type.modifiers.contains { $0.name.text == "private" }), at: 0)
    } else if let type = current.as(ClassDeclSyntax.self) {
      parts.insert((type.name.text, type.modifiers.contains { $0.name.text == "private" }), at: 0)
    } else if let extended = current.as(ExtensionDeclSyntax.self) {
      parts.insert((extended.extendedType.trimmedDescription, false), at: 0)
    }
    parent = current.parent
  }
  if parts.isEmpty { return (nil, "") }
  if isStatic, let firstNestedPrivate = parts.indices.dropFirst().first(where: { parts[$0].isPrivate }) {
    let owner = parts[..<firstNestedPrivate].map(\.name).joined(separator: ".")
    let prefix = parts[firstNestedPrivate...].map(\.name).joined(separator: ".") + "."
    return (owner, prefix)
  }
  return (parts.map(\.name).joined(separator: "."), isStatic ? "Self." : "self.")
}

final class FunctionSyntaxCollector: SyntaxVisitor {
  var functions: [FunctionDeclSyntax] = []
  init() { super.init(viewMode: .sourceAccurate) }
  override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
    functions.append(node)
    return .visitChildren
  }
}

final class PropertySyntaxCollector: SyntaxVisitor {
  var properties: [VariableDeclSyntax] = []
  init() { super.init(viewMode: .sourceAccurate) }
  override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
    let isStoredStatic = node.modifiers.contains(where: { $0.name.text == "static" })
      && (node.bindingSpecifier.tokenKind == .keyword(.let) || node.bindingSpecifier.tokenKind == .keyword(.var))
    if node.bindings.contains(where: { $0.accessorBlock != nil }) || isStoredStatic {
      properties.append(node)
    }
    return .visitChildren
  }
}

private func isInsideFunctionOrCondition(_ node: some SyntaxProtocol) -> Bool {
  var parent = node.parent
  while let current = parent {
    if current.is(FunctionDeclSyntax.self) || current.is(ProtocolDeclSyntax.self) || current.is(IfConfigDeclSyntax.self) {
      return true
    }
    parent = current.parent
  }
  return false
}

final class OpaqueTypeSyntaxCollector: SyntaxVisitor {
  var declarations: [DeclSyntax] = []
  init() { super.init(viewMode: .sourceAccurate) }
  override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
    declarations.append(DeclSyntax(node))
    return .visitChildren
  }
  override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
    declarations.append(DeclSyntax(node))
    return .visitChildren
  }
  override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
    declarations.append(DeclSyntax(node))
    return .visitChildren
  }
  override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
    declarations.append(DeclSyntax(node))
    return .visitChildren
  }
}

final class InitializerSyntaxCollector: SyntaxVisitor {
  var initializers: [InitializerDeclSyntax] = []
  init() { super.init(viewMode: .sourceAccurate) }
  override func visit(_ node: InitializerDeclSyntax) -> SyntaxVisitorContinueKind {
    initializers.append(node)
    return .visitChildren
  }
}

final class LocalSyntaxCollector: SyntaxVisitor {
  var identifiers: [TokenSyntax] = []
  init(function: FunctionDeclSyntax, includeBody: Bool = true) {
    super.init(viewMode: .sourceAccurate)
    identifiers = function.signature.parameterClause.parameters.map { $0.secondName ?? $0.firstName }
    if includeBody, let body = function.body { walk(body) }
  }
  init(initializer: InitializerDeclSyntax, includeBody: Bool = true) {
    super.init(viewMode: .sourceAccurate)
    identifiers = initializer.signature.parameterClause.parameters.map { $0.secondName ?? $0.firstName }
    if includeBody, let body = initializer.body { walk(body) }
  }
  init(statements: CodeBlockItemListSyntax) {
    super.init(viewMode: .sourceAccurate)
    walk(statements)
  }
  override func visit(_ node: IdentifierPatternSyntax) -> SyntaxVisitorContinueKind {
    identifiers.append(node.identifier)
    return .visitChildren
  }
  override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
    identifiers.append(contentsOf: node.signature.parameterClause.parameters.map { $0.secondName ?? $0.firstName })
    return .visitChildren
  }
}
