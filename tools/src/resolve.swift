import Foundation

public enum CompilerBindings {
  public static func load(sourcePath: String, moduleName: String) throws -> BindingReport {
    let source = URL(fileURLWithPath: sourcePath).standardizedFileURL.path
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: source, isDirectory: &isDirectory),
      !isDirectory.boolValue else {
      throw CompilerBindingError.sourceNotFound(source)
    }

    let arguments = try SwiftCompiler.arguments(sourcePath: source, moduleName: moduleName)
    try SwiftCompiler.typecheck(arguments: arguments)
    do {
      let entities = try SourceKitBridge.entities(sourcePath: source, arguments: arguments)
      let types = try SourceKitBridge.types(sourcePath: source, arguments: arguments)
      return BindingReport(
        source: source,
        module: moduleName,
        declarations: declarations(in: entities),
        references: references(in: entities),
        types: stableTypes(types)
      )
    } catch {
      throw CompilerBindingError.sourceKit(source: source, reason: String(describing: error))
    }
  }

  private static func declarations(in entities: [IndexedEntity]) -> [CompilerDeclaration] {
    let values = entities.compactMap { entity -> CompilerDeclaration? in
      guard entity.role == .declaration else { return nil }
      return CompilerDeclaration(
        usr: entity.usr,
        name: entity.name,
        kind: entity.kind,
        line: entity.line,
        column: entity.column
      )
    }
    return Array(Set(values)).sorted(by: declarationOrder)
  }

  private static func references(in entities: [IndexedEntity]) -> [CompilerReference] {
    let values = entities.compactMap { entity -> CompilerReference? in
      guard entity.role == .reference else { return nil }
      return CompilerReference(
        targetUSR: entity.usr,
        name: entity.name,
        kind: entity.kind,
        line: entity.line,
        column: entity.column
      )
    }
    return Array(Set(values)).sorted(by: referenceOrder)
  }

  private static func stableTypes(_ values: [CompilerTypeFact]) -> [CompilerTypeFact] {
    Array(Set(values)).sorted {
      ($0.offset, $0.length, $0.kind.rawValue, $0.type)
        < ($1.offset, $1.length, $1.kind.rawValue, $1.type)
    }
  }

  private static func declarationOrder(_ lhs: CompilerDeclaration, _ rhs: CompilerDeclaration) -> Bool {
    (lhs.line, lhs.column, lhs.kind, lhs.usr, lhs.name)
      < (rhs.line, rhs.column, rhs.kind, rhs.usr, rhs.name)
  }

  private static func referenceOrder(_ lhs: CompilerReference, _ rhs: CompilerReference) -> Bool {
    (lhs.line, lhs.column, lhs.kind, lhs.targetUSR, lhs.name)
      < (rhs.line, rhs.column, rhs.kind, rhs.targetUSR, rhs.name)
  }
}

public enum CompilerBindingError: Error, CustomStringConvertible, Sendable {
  case sourceNotFound(String)
  case sourceKit(source: String, reason: String)

  public var description: String {
    switch self {
    case .sourceNotFound(let path):
      "source file not found: '\(path)'"
    case .sourceKit(let source, let reason):
      "SourceKit failed for '\(source)': \(reason)"
    }
  }
}
