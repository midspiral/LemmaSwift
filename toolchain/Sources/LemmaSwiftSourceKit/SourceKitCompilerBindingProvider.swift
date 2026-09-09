import Foundation
import LemmaSwiftCompiler
import SourceKittenFramework

private let sourceKitRequestLock = NSLock()

public struct SourceKitCompilerBindingProvider: CompilerBindingProvider {
  public init() {}

  public func bind(
    _ bundle: RawExtractionBundle,
    sources: [CompilerBindingSource]
  ) throws -> RawExtractionBundle {
    var entitiesByPath: [String: [SourceKitIndexEntity]] = [:]
    var typeFactsByPath: [String: [RawCompilerTypeFact]] = [:]

    for group in Dictionary(grouping: sources, by: \.moduleName).values {
      let arguments = ["-module-name", group.first?.moduleName ?? "LemmaSwiftInput"]
        + group.map(\.absolutePath).sorted()
      for source in group {
        let response: [String: SourceKitRepresentable]
        let typeFacts: [RawCompilerTypeFact]
        do {
          sourceKitRequestLock.lock()
          defer { sourceKitRequestLock.unlock() }
          response = try Request.index(file: source.absolutePath, arguments: arguments).send()
          typeFacts = try SourceKitTypeFactReader.read(
            file: source.absolutePath, arguments: arguments)
        } catch {
          throw SourceKitBindingError.requestFailed(path: source.absolutePath, reason: "\(error)")
        }
        entitiesByPath[source.logicalPath] = SourceKitIndexEntityReader.entities(in: response)
        typeFactsByPath[source.logicalPath] = typeFacts
      }
    }

    var targetsByUSR: [String: String] = [:]
    for raw in bundle.files {
      let declarations = entitiesByPath[raw.sourcePath, default: []].filter(\.isDeclaration)
      registerDeclarations(declarations, raw: raw, targets: &targetsByUSR)
    }
    registerSynthesizedConstructors(entitiesByPath.values.flatMap { $0 }, targets: &targetsByUSR)

    let files = bundle.files.map { raw -> RawSourceFile in
      let references = entitiesByPath[raw.sourcePath, default: []]
        .filter(\.isReference)
        .map {
          RawCompilerReference(
            usr: $0.usr, targetSymbolID: targetsByUSR[$0.usr], name: $0.name, kind: $0.kind,
            line: $0.line, column: $0.column)
        }
        .sorted { ($0.line, $0.column, $0.kind, $0.usr) < ($1.line, $1.column, $1.kind, $1.usr) }
      var result = raw
      result.compilerBindings = RawCompilerBindings(
        references: references,
        typeFacts: typeFactsByPath[raw.sourcePath, default: []]
      )
      return result
    }
    return RawExtractionBundle(files: files)
  }

  private func registerDeclarations(
    _ entities: [SourceKitIndexEntity],
    raw: RawSourceFile,
    targets: inout [String: String]
  ) {
    for entity in entities where !entity.isImplicit && !entity.name.isEmpty {
      let candidates = raw.declarations.filter {
        let point = (entity.line, entity.column)
        return $0.name == entity.baseName
          && point >= ($0.span.start.line, $0.span.start.column)
          && point <= ($0.span.end.line, $0.span.end.column)
      }
      guard let declaration = candidates.min(by: {
        $0.span.end.utf8Offset - $0.span.start.utf8Offset
          < $1.span.end.utf8Offset - $1.span.start.utf8Offset
      }) else { continue }
      targets[entity.usr] = declaration.symbolID
    }
  }

  private func registerSynthesizedConstructors(
    _ entities: [SourceKitIndexEntity],
    targets: inout [String: String]
  ) {
    for entity in entities where entity.isImplicit && entity.isConstructor {
      guard let parent = entity.parentUSR, let target = targets[parent] else { continue }
      targets[entity.usr] = target
    }
  }

}

public enum SourceKitBindingError: Error, CustomStringConvertible {
  case requestFailed(path: String, reason: String)

  public var description: String {
    switch self {
    case .requestFailed(let path, let reason):
      "SourceKit could not produce bindings for '\(path)': \(reason)"
    }
  }
}

private struct SourceKitIndexEntity {
  let usr: String
  let name: String
  let kind: String
  let line: Int
  let column: Int
  let isImplicit: Bool
  let parentUSR: String?

  var isDeclaration: Bool { kind.contains(".decl.") }
  var isReference: Bool { kind.contains(".ref.") }
  var isConstructor: Bool { kind.contains(".function.constructor") }
  var baseName: String { String(name.prefix { $0 != "(" }) }
}

private enum SourceKitIndexEntityReader {
  static func entities(
    in response: [String: SourceKitRepresentable]
  ) -> [SourceKitIndexEntity] {
    guard let roots = response["key.entities"] as? [SourceKitRepresentable] else { return [] }
    return roots.compactMap { $0 as? [String: SourceKitRepresentable] }
      .flatMap { flatten($0, parentUSR: nil) }
  }

  private static func flatten(
    _ dictionary: [String: SourceKitRepresentable],
    parentUSR: String?
  ) -> [SourceKitIndexEntity] {
    let usr = dictionary["key.usr"] as? String
    let current: [SourceKitIndexEntity]
    if let usr,
      let kind = dictionary["key.kind"] as? String,
      let line = dictionary["key.line"] as? Int64,
      let column = dictionary["key.column"] as? Int64
    {
      current = [SourceKitIndexEntity(
        usr: usr, name: dictionary["key.name"] as? String ?? "", kind: kind,
        line: Int(line), column: Int(column),
        isImplicit: dictionary["key.is_implicit"] as? Bool ?? false, parentUSR: parentUSR)]
    } else { current = [] }
    let childParent = usr ?? parentUSR
    let children = (dictionary["key.entities"] as? [SourceKitRepresentable] ?? [])
      .compactMap { $0 as? [String: SourceKitRepresentable] }
      .flatMap { flatten($0, parentUSR: childParent) }
    return current + children
  }
}
