import Foundation
import SwiftSyntax

struct FunctionSignature {
  let raw: RawFunction
  let id: String
  let generics: [String]
  let parameters: [VerificationParameter]
  let resultType: VerificationType
}

struct TranslationResult {
  let functions: [VerificationFunction]
  let datatypes: [VerificationDatatype]
  let names: [String: String]
}

func translateSource(_ source: String, moduleName: String) throws -> TranslationResult {
  let raw = try extractModule(source: source)
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LemmaSwift-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }
  let input = directory.appendingPathComponent("Input.swift")
  try source.write(to: input, atomically: true, encoding: .utf8)
  try SwiftCompiler.typecheck(arguments: SwiftCompiler.arguments(sourcePath: input.path, moduleName: moduleName))
  let specifications = try SpecificationSource(raw: raw)
  try specifications.source.write(to: input, atomically: true, encoding: .utf8)
  let session = try CompilerSession(sourcePath: input.path, moduleName: moduleName)
  let nominals = try NominalModels(sessions: [session])
  let signatures = try raw.functions.enumerated().map {
    try signature($0.element, owner: $0.offset, specifications: specifications, session: session, nominals: nominals)
  }
  let functions = try translateFunctions(raw: raw, specifications: specifications, session: session,
    signatures: signatures, allSignatures: signatures, nominals: nominals, textProfile: "asciiNoCR")
  return TranslationResult(functions: functions, datatypes: nominals.declarations, names: nominals.names)
}

func translateFunctions(raw: RawModule, specifications: SpecificationSource, session: CompilerSession,
  signatures: [FunctionSignature], allSignatures: [FunctionSignature], nominals: NominalModels,
  textProfile: String) throws -> [VerificationFunction] {
  let ids = Set(allSignatures.map(\.id))
  let tree = try parseSwiftSyntax(specifications.source)
  let collector = FunctionSyntaxCollector()
  collector.walk(tree)
  let functionDeclarations = collector.functions
  var quantifiers: [String: GeneratedQuantifier] = [:]
  for helper in specifications.quantifierHelpers {
    let symbol = try session.symbol(at: helper.nameOffset)
    quantifiers[symbol.usr] = helper
  }
  let names = sourceFunctionNames(allSignatures)
  let result = try signatures.enumerated().map { index, function in
    let generics = Set(function.generics)
    let variables = Dictionary(uniqueKeysWithValues: function.parameters.map { ($0.id, $0.type) })
    var translator = ExpressionTranslator(session: session, generics: generics, functions: ids, variables: variables, nominals: nominals)
    translator.textProfile = textProfile
    let proof = ProofContext(source: specifications, owner: index, function: function, declarations: functionDeclarations)
    translator.proofs = proof
    translator.quantifiers = quantifiers
    translator.pureFunctions = Set(allSignatures.filter { $0.raw.contracts.contains { $0.kind == "pure" } }.map(\.id))
    translator.implicitUnwraps = Set(allSignatures.filter {
      $0.raw.syntax.signature.returnClause?.type.is(ImplicitlyUnwrappedOptionalTypeSyntax.self) == true
    }.map(\.id))
    translator.refinements = try functionRefinements(function, session: session, nominals: nominals)
    let requires = try proof.declaration("requires", translator: translator)
    let ensures = try proof.declaration("ensures", translator: translator)
    let decreases = try proof.declaration("decreases", translator: translator)
    guard let body = function.raw.syntax.body else { throw TranslationError("A verified function needs a body") }
    var result = VerificationFunction(
      id: function.id, sourceName: function.raw.syntax.name.text, generics: function.generics,
      parameters: function.parameters, resultType: function.resultType,
      requires: requires, ensures: ensures,
      body: try translator.statements(body.statements, resultType: function.resultType, implicitReturn: true))
    result.isPure = translator.pureFunctions.contains(function.id)
    result.decreases = decreases
    result.refinements = translator.refinements
    result.names = try bindingNames(function, session: session).merging(names) { _, functionName in functionName }
    return result
  }
  try session.validateSnapshot()
  return result
}

func signature(_ raw: RawFunction, owner: Int, specifications: SpecificationSource,
  session: CompilerSession, nominals: NominalModels) throws -> FunctionSignature {
  let syntax = raw.syntax
  let generics = try syntax.genericParameterClause?.parameters.map { try swiftIdentifier($0.name) } ?? []
  let scope = Set(generics)
  let function = try session.symbol(at: syntax.name.positionAfterSkippingLeadingTrivia.utf8Offset)
  let parameters = try syntax.signature.parameterClause.parameters.map { parameter in
    let name = parameter.secondName ?? parameter.firstName
    guard name.identifier != nil else { throw TranslationError("Parameters must be named") }
    let binding = try session.symbol(at: name.positionAfterSkippingLeadingTrivia.utf8Offset)
    return VerificationParameter(id: binding.usr, type: try verificationType(binding.type, generics: scope, nominals: nominals))
  }
  let collector = FunctionSyntaxCollector()
  collector.walk(try parseSwiftSyntax(specifications.source))
  guard let probe = specifications.helpers.first(where: { $0.owner == owner && $0.annotation.offset < 0 }),
    let declaration = collector.functions.first(where: { $0.name.text == probe.name }),
    let result = declaration.signature.parameterClause.parameters.last else {
    throw TranslationError("Missing compiler result-type probe")
  }
  let resultName = result.secondName ?? result.firstName
  let resultSymbol = try session.symbol(at: resultName.positionAfterSkippingLeadingTrivia.utf8Offset)
  return FunctionSignature(raw: raw, id: function.usr, generics: generics, parameters: parameters,
    resultType: try verificationType(resultSymbol.type, generics: scope, nominals: nominals))
}

// MARK: - Complete-module translation

struct TranslationInput {
  let path: String
  let source: String
}

func translateModule(sources: [TranslationInput], moduleName: String,
  integerModel: String, textProfile: String, context: SwiftCompilationContext = .init(),
  verificationPaths: Set<String>? = nil) throws -> [String: String] {
  guard let integer = VerificationIntegerModel(rawValue: integerModel) else {
    throw TranslationError("Unknown integer model: \(integerModel)")
  }
  guard textProfile == "asciiNoCR" else { throw TranslationError("Text profile migration is pending: \(textProfile)") }
  let compilerContext = try SwiftCompiler.resolvedContext(context)
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LemmaSwiftModule-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  let inputs = sources.sorted { $0.path < $1.path }
  guard Set(inputs.map(\.path)).count == inputs.count else { throw TranslationError("Duplicate module source paths") }
  let selectedPaths = verificationPaths ?? Set(inputs.map(\.path))
  guard selectedPaths.isSubset(of: Set(inputs.map(\.path))) else {
    throw TranslationError("Verification source paths must belong to the compilation source set")
  }
  // Non-selected sources provide compiler bindings and nominal declarations,
  // but their annotations are not interpreted as verification instructions.
  let raw = try inputs.map { input in
    try selectedPaths.contains(input.path) ? extractModule(source: input.source)
      : RawModule(source: input.source, functions: [])
  }
  let paths = try inputs.map { input -> String in
    guard safeRelativePath(input.path), input.path.hasSuffix(".swift") else { throw TranslationError("Unsafe module source path") }
    let file = directory.appendingPathComponent(input.path)
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try input.source.write(to: file, atomically: true, encoding: .utf8)
    return file.path
  }
  // Check the original module once, including files without selected functions.
  // Only then replace these owned temporary copies with SourceKit helper input.
  if let first = paths.first {
    try SwiftCompiler.typecheck(arguments: SwiftCompiler.arguments(sourcePath: first, moduleName: moduleName,
      sourcePaths: paths, context: compilerContext))
  }
  let specifications: [SpecificationSource?] = try inputs.indices.map { index in
    selectedPaths.contains(inputs[index].path) ? try SpecificationSource(raw: raw[index]) : nil
  }
  for index in inputs.indices {
    guard let specification = specifications[index] else { continue }
    try specification.source.write(to: URL(fileURLWithPath: paths[index]), atomically: true, encoding: .utf8)
  }
  var sessions: [Int: CompilerSession] = [:]
  var signatures: [Int: [FunctionSignature]] = [:]
  // Types may live in files without any selected functions. Collect the whole
  // compiler-checked module before mapping any function boundary.
  for index in inputs.indices {
    let session = try CompilerSession(sourcePath: paths[index], moduleName: moduleName,
      sourcePaths: paths, context: compilerContext)
    sessions[index] = session
  }
  let nominals = try NominalModels(sessions: inputs.indices.compactMap { sessions[$0] })
  for index in inputs.indices {
    guard let session = sessions[index], let specification = specifications[index] else { continue }
    signatures[index] = try raw[index].functions.enumerated().map {
      try signature($0.element, owner: $0.offset, specifications: specification, session: session, nominals: nominals)
    }
  }
  let allSignatures = inputs.indices.flatMap { signatures[$0] ?? [] }
  var functions: [Int: [VerificationFunction]] = [:]
  for index in inputs.indices {
    guard let session = sessions[index], let own = signatures[index], let specification = specifications[index] else { continue }
    functions[index] = try translateFunctions(raw: raw[index], specifications: specification,
      session: session, signatures: own, allSignatures: allSignatures, nominals: nominals,
      textProfile: textProfile)
  }
  var options = DafnyOptions()
  options.integerModel = integer
  options.textProfile = textProfile
  options.includeSupport = false
  options.functions = inputs.indices.flatMap { functions[$0] ?? [] }
  options.datatypes = nominals.declarations
  options.names = nominals.names
  let features = DafnyFeatures()
  var artifacts: [String: String] = [:]
  for index in inputs.indices {
    guard let declarations = functions[index], !declarations.isEmpty else { continue }
    let path = String(inputs[index].path.dropLast(".swift".count)) + ".dfy"
    artifacts[path] = try emitDafny(declarations, options: options, features: features)
  }
  artifacts["__LemmaSwiftSupport.dfy"] = try emitDafnySupport(options: options, features: features)
  for session in sessions.values { try session.validateSnapshot() }
  return artifacts
}

// MARK: - SourceKit specification-query helpers

struct GeneratedQuantifier {
  let kind: QuantifierKind
  let domain: VerificationType
  let nameOffset: Int
}

struct SpecificationSource {
  struct Helper {
    let annotation: SourceAnnotation
    let owner: Int
    let name: String
    let resultName: String
    let marker: String?
    let start: Int
    let edited: EditedSource
  }
  let source: String
  let helpers: [Helper]
  let quantifierHelpers: [GeneratedQuantifier]
  let annotations: SourceAnnotations
  let prefix: String

  init(raw: RawModule) throws {
    let tree = try parseSwiftSyntax(raw.source)
    annotations = try SourceAnnotations(source: raw.source, tree: tree)
    prefix = "__lemma_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    var source = raw.source
    var helpers: [Helper] = []
    var quantifierHelpers: [GeneratedQuantifier] = []
    for kind in QuantifierKind.allCases {
      for domain in QuantifierDomain.allCases {
        let name = quantifierHelperName(prefix: prefix, kind: kind, domain: domain)
        let declaration = "\nfunc \(name)(_ predicate: (Swift.Int) -> Swift.Bool) -> Swift.Bool { true }\n"
        let tree = try parseSwiftSyntax(declaration)
        guard let function = tree.statements.first?.item.as(FunctionDeclSyntax.self) else {
          throw TranslationError("Invalid generated quantifier declaration")
        }
        // Record the compiler-query position at generation, not by later name matching.
        let nameOffset = source.utf8.count + function.name.positionAfterSkippingLeadingTrivia.utf8Offset
        quantifierHelpers.append(GeneratedQuantifier(kind: kind, domain: domain.verificationType, nameOffset: nameOffset))
        source += declaration
      }
    }
    for (owner, function) in raw.functions.enumerated() {
      let sites = ProofSites(function: function.syntax, annotations: annotations)
      // A compiler-typed value probe supplies the result type without parsing
      // SourceKit's display signature or resolving a source type name ourselves.
      sites.clauses.insert((SourceAnnotation(offset: -owner - 1, kind: "ensures", text: "true"), nil), at: 0)
      for (annotation, insertion) in sites.clauses {
        let name = "\(prefix)_check_\(helpers.count)"
        let resultName = "\(name)_result"
        let marker = insertion.map { _ in "\(name)_value" }
        let expression = try parseSpecification(annotation.text, resultName: resultName, helperPrefix: prefix)
        let edited = try Self.clone(function.syntax, name: name, resultName: resultName,
          marker: marker, insertion: insertion, annotation: annotation, expression: expression)
        let ownerName = sourceOwner(function.syntax)
        let wrapper = ownerName.map { "\nextension \($0) {\n" } ?? "\n"
        let start = source.utf8.count + wrapper.utf8.count
        source += wrapper + edited.text + (ownerName == nil ? "\n" : "\n}\n")
        helpers.append(Helper(annotation: annotation, owner: owner, name: name,
          resultName: resultName, marker: marker, start: start, edited: edited))
      }
    }
    self.source = source
    self.helpers = helpers
    self.quantifierHelpers = quantifierHelpers
  }

  private static func clone(_ function: FunctionDeclSyntax, name: String, resultName: String,
    marker: String?, insertion: Int?, annotation: SourceAnnotation, expression: ExprSyntax) throws -> EditedSource {
    guard let body = function.body else { throw TranslationError("Specification helper needs a source body") }
    let start = function.positionAfterSkippingLeadingTrivia.utf8Offset
    func range(_ syntax: some SyntaxProtocol) -> Range<Int> {
      (syntax.positionAfterSkippingLeadingTrivia.utf8Offset - start)..<(syntax.endPositionBeforeTrailingTrivia.utf8Offset - start)
    }
    var edits = [SourceEdit(range: range(function.name), replacement: name)]
    let expectedType = annotation.kind == "decreases" ? "Swift.Int" : "Swift.Bool"
    if let insertion, let marker {
      let offset = insertion - start
      edits.append(SourceEdit(range: offset..<offset,
        replacement: "let \(marker): \(expectedType) = \(expression.trimmedDescription)\n"))
    } else {
      guard let result = function.signature.returnClause else { throw TranslationError("Missing result type") }
      edits.append(SourceEdit(range: range(result.type), replacement: expectedType))
      edits.append(SourceEdit(range: range(body), replacement: "{ return \(expression.trimmedDescription) }"))
      if annotation.kind == "ensures" {
        let parameters = function.signature.parameterClause
        let offset = parameters.rightParen.positionAfterSkippingLeadingTrivia.utf8Offset - start
        let separator = parameters.parameters.isEmpty ? "" : ", "
        let resultType = result.type.as(ImplicitlyUnwrappedOptionalTypeSyntax.self)
          .map { $0.wrappedType.trimmedDescription + "?" } ?? result.type.trimmedDescription
        edits.append(SourceEdit(range: offset..<offset,
          replacement: "\(separator)\(resultName): \(resultType)"))
        }
      }
    return EditedSource(original: function.trimmedDescription, edits: edits)
  }
}

final class ProofSites: SyntaxVisitor {
  let annotations: SourceAnnotations
  var clauses: [(SourceAnnotation, Int?)] = []

  init(function: FunctionDeclSyntax, annotations: SourceAnnotations) {
    self.annotations = annotations
    super.init(viewMode: .sourceAccurate)
    clauses = annotations.declaration(function).filter {
      ["requires", "ensures", "decreases"].contains($0.kind)
    }.map { ($0, nil) }
    if let body = function.body { walk(body) }
  }

  override func visit(_ node: CodeBlockItemSyntax) -> SyntaxVisitorContinueKind {
    clauses += annotations.statement(node).map { ($0, node.positionAfterSkippingLeadingTrivia.utf8Offset) }
    return .visitChildren
  }
  override func visit(_ node: WhileStmtSyntax) -> SyntaxVisitorContinueKind {
    clauses += annotations.loop(node).map { ($0, node.positionAfterSkippingLeadingTrivia.utf8Offset) }
    return .visitChildren
  }
  override func visit(_ node: ForStmtSyntax) -> SyntaxVisitorContinueKind {
    clauses += annotations.loop(node).map { ($0, node.body.leftBrace.endPosition.utf8Offset) }
    return .visitChildren
  }
}

// MARK: - Binding helper evidence back to source

struct ProofContext {
  let source: SpecificationSource
  let owner: Int
  let function: FunctionSignature
  let declarations: [FunctionDeclSyntax]

  func value(_ annotation: SourceAnnotation, translator original: ExpressionTranslator) throws -> VerificationExpression {
    guard let helper = source.helpers.first(where: { $0.owner == owner && $0.annotation.offset == annotation.offset }),
      let declaration = declarations.first(where: { $0.name.text == helper.name }) else {
      throw TranslationError("Missing compiler-checked specification helper")
    }
    var translator = original
    translator.inSpecification = true
    translator.variables = [:]
    let sourceStart = function.raw.syntax.positionAfterSkippingLeadingTrivia.utf8Offset
    let locals = LocalSyntaxCollector(function: function.raw.syntax, includeBody: helper.marker != nil)
    for identifier in locals.identifiers where identifier.identifier != nil {
      let sourceOffset = identifier.positionAfterSkippingLeadingTrivia.utf8Offset
      let binding = try original.session.symbol(at: sourceOffset)
      guard let type = original.variables[binding.usr] else { continue }
      let clonedOffset = helper.start + helper.edited.translatedOffset(sourceOffset - sourceStart)
      let cloned = try original.session.symbol(at: clonedOffset)
      translator.variables[cloned.usr] = type
      translator.aliases[cloned.usr] = binding.usr
    }
    if helper.annotation.kind == "ensures",
      let parameter = declaration.signature.parameterClause.parameters.last {
      let name = parameter.secondName ?? parameter.firstName
      let binding = try original.session.symbol(at: name.positionAfterSkippingLeadingTrivia.utf8Offset)
      translator.variables[binding.usr] = function.resultType
      translator.aliases[binding.usr] = "result"
    }
    let expression: ExprSyntax
    if let marker = helper.marker {
      let scanner = ProofExpressionFinder(name: marker)
      scanner.walk(declaration)
      guard let found = scanner.expression else { throw TranslationError("Missing body specification expression") }
      expression = found
    } else {
      guard let returned = declaration.body?.statements.first?.item.as(ReturnStmtSyntax.self),
        let value = returned.expression else { throw TranslationError("Missing declaration specification expression") }
      expression = value
    }
    let value = try translator.expression(expression, expected: annotation.kind == "decreases" ? .int : .bool)
    guard value.type == (annotation.kind == "decreases" ? .int : .bool) else {
      throw TranslationError("Wrong type for //@ \(annotation.kind)")
    }
    return value
  }

  func declaration(_ kind: String, translator: ExpressionTranslator) throws -> [VerificationExpression] {
    try source.annotations.declaration(function.raw.syntax).filter { $0.kind == kind }
      .map { try value($0, translator: translator) }
  }

  func loop(_ node: some SyntaxProtocol, kind: String, translator: ExpressionTranslator) throws -> [VerificationExpression] {
    try source.annotations.loop(node).filter { $0.kind == kind }.map { try value($0, translator: translator) }
  }
}

private final class ProofExpressionFinder: SyntaxVisitor {
  let name: String
  var expression: ExprSyntax?
  init(name: String) { self.name = name; super.init(viewMode: .sourceAccurate) }
  override func visit(_ node: PatternBindingSyntax) -> SyntaxVisitorContinueKind {
    if node.pattern.as(IdentifierPatternSyntax.self)?.identifier.text == name { expression = node.initializer?.value }
    return .visitChildren
  }
}

// MARK: - Source offsets and proof names

struct SourceEdit {
  let range: Range<Int>
  let replacement: String
}

// Byte edits use SwiftSyntax positions only; no Swift tokenization or lookup lives here.
struct EditedSource {
  let original: String
  let edits: [SourceEdit]

  var text: String {
    var bytes = Array(original.utf8)
    for edit in edits.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
      bytes.replaceSubrange(edit.range, with: edit.replacement.utf8)
    }
    return String(decoding: bytes, as: UTF8.self)
  }

  func translatedOffset(_ originalOffset: Int) -> Int {
    originalOffset + edits.filter { $0.range.upperBound <= originalOffset }
      .reduce(0) { $0 + $1.replacement.utf8.count - $1.range.count }
  }
}

func sourceFunctionNames(_ signatures: [FunctionSignature]) -> [String: String] {
  return Dictionary(uniqueKeysWithValues: signatures.map { function in
    let prefix = sourceOwner(function.raw.syntax).map { $0.replacingOccurrences(of: ".", with: "_") + "_" } ?? ""
    let base = prefix + (function.raw.syntax.name.identifier?.name ?? function.raw.syntax.name.text)
    return (function.id, base)
  })
}

func bindingNames(_ function: FunctionSignature, session: CompilerSession) throws -> [String: String] {
  var names: [String: String] = [:]
  for token in LocalSyntaxCollector(function: function.raw.syntax).identifiers {
    guard let base = token.identifier?.name else { continue }
    let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
    // These are preferences, not allocated names. Only the backend knows the
    // complete emitted scope, including escaped names and generated bindings.
    names[binding.usr] = base
  }
  return names
}

func functionRefinements(_ function: FunctionSignature, session: CompilerSession, nominals: NominalModels) throws -> [String: VerificationType] {
  let targets = LocalSyntaxCollector(function: function.raw.syntax).identifiers
  var result: [String: VerificationType] = [:]
  for clause in function.raw.contracts where clause.kind == "type" {
    let words = clause.text.split(whereSeparator: \.isWhitespace).map(String.init)
    guard words.count == 2, ["int", "nat"].contains(words[1]) else { throw TranslationError("Invalid type refinement") }
    let id: String
    if words[0] == "\\result" {
      guard function.resultType == .int else { throw TranslationError("Only Swift Int can be refined") }
      id = "result"
    } else {
      let bindings = targets.filter { $0.identifier?.name == words[0] }
      guard bindings.count == 1, let token = bindings.first else {
        throw TranslationError("Unknown or ambiguous refinement target '\(words[0])'")
      }
      let symbol = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard try verificationType(symbol.type, generics: Set(function.generics), nominals: nominals) == .int else {
        throw TranslationError("Only Swift Int can be refined")
      }
      id = symbol.usr
    }
    guard result[id] == nil else { throw TranslationError("Duplicate refinement target") }
    result[id] = words[1] == "nat" ? .natural : .int
  }
  return result
}
