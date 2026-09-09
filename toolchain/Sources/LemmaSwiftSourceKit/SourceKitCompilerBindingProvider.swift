import LemmaSwiftCompiler
import SourceKittenFramework

public struct SourceKitCompilerBindingProvider: CompilerBindingProvider {
  public init() {}

  public func bind(
    _ bundle: RawExtractionBundle,
    sources: [CompilerBindingSource]
  ) throws -> RawExtractionBundle {
    let rawByPath = Dictionary(uniqueKeysWithValues: bundle.files.map { ($0.sourcePath, $0) })
    var entitiesByPath: [String: [SourceKitIndexEntity]] = [:]
    var typesByPath: [String: [RawCompilerType]] = [:]

    for group in Dictionary(grouping: sources, by: \.moduleName).values {
      let arguments = compilerArguments(for: group)
      for source in group {
        let response: [String: SourceKitRepresentable]
        do {
          response = try SourceKitRequestGate.send(
            .index(file: source.absolutePath, arguments: arguments))
          typesByPath[source.logicalPath] = try SourceKitTypeCollector.collect(
            file: source.absolutePath, arguments: arguments)
        } catch {
          throw SourceKitBindingError.analysisFailed(path: source.absolutePath, reason: "\(error)")
        }
        entitiesByPath[source.logicalPath] = SourceKitIndexEntityReader.entities(in: response)
      }
    }

    var targetsByUSR: [String: String] = [:]
    for source in sources {
      guard let raw = rawByPath[source.logicalPath] else {
        throw SourceKitBindingError.missingRawSource(source.logicalPath)
      }
      let declarations = entitiesByPath[source.logicalPath, default: []].filter(\.isDeclaration)
      registerDeclarations(declarations, raw: raw, targets: &targetsByUSR)
    }
    registerSynthesizedConstructors(entitiesByPath.values.flatMap { $0 }, targets: &targetsByUSR)

    let files = bundle.files.map { raw in
      let references = entitiesByPath[raw.sourcePath, default: []]
        .filter(\.isReference)
        .map {
          RawCompilerReference(
            usr: $0.usr, name: $0.name, kind: $0.kind,
            line: $0.line, column: $0.column)
        }
        .sorted(by: referencePrecedes)
      return RawSourceFile(
        generatorVersion: raw.generatorVersion,
        specificationLanguageVersion: raw.specificationLanguageVersion,
        moduleName: raw.moduleName,
        sourcePath: raw.sourcePath,
        sourceHash: raw.sourceHash,
        hasPotentialDeclarationMacros: raw.hasPotentialDeclarationMacros,
        imports: raw.imports,
        declarations: raw.declarations,
        compilerBindings: RawCompilerBindings(
          targetSymbolIDsByUSR: targetsByUSR,
          references: references,
          types: typesByPath[raw.sourcePath, default: []].sorted(by: typePrecedes)
        ),
        diagnostics: raw.diagnostics
      )
    }
    return RawExtractionBundle(files: files)
  }

  private func compilerArguments(for sources: [CompilerBindingSource]) -> [String] {
    let moduleName = sources.first?.moduleName ?? "LemmaSwiftInput"
    return ["-module-name", moduleName] + sources.map(\.absolutePath).sorted()
  }

  private func registerDeclarations(
    _ entities: [SourceKitIndexEntity],
    raw: RawSourceFile,
    targets: inout [String: String]
  ) {
    for entity in entities where !entity.isImplicit && !entity.name.isEmpty {
      let candidates = raw.declarations.filter {
        $0.name == entity.baseName && contains(entity, in: $0.span)
      }
      guard let declaration = candidates.min(by: narrowerDeclaration) else { continue }
      targets[entity.usr] = declaration.symbolID
    }
  }

  private func registerSynthesizedConstructors(
    _ entities: [SourceKitIndexEntity],
    targets: inout [String: String]
  ) {
    var changed = true
    while changed {
      changed = false
      for entity in entities
      where entity.isImplicit && entity.isConstructor && targets[entity.usr] == nil {
        guard let parent = entity.parentUSR, let target = targets[parent] else { continue }
        targets[entity.usr] = target
        changed = true
      }
    }
  }

  private func contains(_ entity: SourceKitIndexEntity, in span: SourceSpan) -> Bool {
    let point = (entity.line, entity.column)
    return point >= (span.start.line, span.start.column)
      && point <= (span.end.line, span.end.column)
  }

  private func narrowerDeclaration(_ left: RawDeclaration, _ right: RawDeclaration) -> Bool {
    let leftWidth = left.span.end.utf8Offset - left.span.start.utf8Offset
    let rightWidth = right.span.end.utf8Offset - right.span.start.utf8Offset
    return leftWidth < rightWidth
  }

  private func referencePrecedes(
    _ left: RawCompilerReference, _ right: RawCompilerReference
  ) -> Bool {
    (left.line, left.column, left.kind, left.usr)
      < (right.line, right.column, right.kind, right.usr)
  }

  private func typePrecedes(_ left: RawCompilerType, _ right: RawCompilerType) -> Bool {
    (left.utf8Offset, left.utf8Length, left.role.rawValue, left.spelling)
      < (right.utf8Offset, right.utf8Length, right.role.rawValue, right.spelling)
  }
}

public enum SourceKitBindingError: Error, CustomStringConvertible {
  case analysisFailed(path: String, reason: String)
  case missingRawSource(String)

  public var description: String {
    switch self {
    case .analysisFailed(let path, let reason):
      "SourceKit could not analyze '\(path)': \(reason)"
    case .missingRawSource(let path):
      "SourceKit binding input '\(path)' has no matching Raw source file."
    }
  }
}
