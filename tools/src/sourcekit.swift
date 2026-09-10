import Foundation
import SourceKittenFramework

struct IndexedEntity: Sendable {
  enum Role: Sendable {
    case declaration
    case reference
  }

  let role: Role
  let usr: String
  let name: String
  let kind: String
  let line: Int
  let column: Int
}

enum SourceKitBridge {
  static func entities(sourcePath: String, arguments: [String]) throws -> [IndexedEntity] {
    let response = try Request.index(file: sourcePath, arguments: arguments).send()
    guard let roots = response["key.entities"] as? [SourceKitRepresentable] else {
      return []
    }
    return roots.compactMap(dictionary).flatMap(flatten)
  }

  static func types(sourcePath: String, arguments: [String]) throws -> [CompilerTypeFact] {
    try typeResults(
      request: "source.request.expression.type",
      resultKey: "key.expression_type_list",
      sourcePath: sourcePath,
      arguments: arguments
    ).compactMap { typeFact($0, kind: .expression) }
      + typeResults(
        request: "source.request.variable.type",
        resultKey: "key.variable_type_list",
        sourcePath: sourcePath,
        arguments: arguments
      ).compactMap { typeFact($0, kind: .variable) }
  }

  private static func typeResults(
    request: String,
    resultKey: String,
    sourcePath: String,
    arguments: [String]
  ) throws -> [[String: SourceKitRepresentable]] {
    let response = try Request.customRequest(
      request: [
        "key.request": UID(request),
        "key.sourcefile": sourcePath,
        "key.compilerargs": arguments,
        "key.expectedtypes": [String](),
        "key.fully_qualified": Int64(1),
      ] as SourceKitObject
    ).send()
    return (response[resultKey] as? [SourceKitRepresentable] ?? []).compactMap(dictionary)
  }

  private static func flatten(_ item: [String: SourceKitRepresentable]) -> [IndexedEntity] {
    let current = entity(item).map { [$0] } ?? []
    let children = (item["key.entities"] as? [SourceKitRepresentable] ?? [])
      .compactMap(dictionary)
      .flatMap(flatten)
    return current + children
  }

  private static func entity(_ item: [String: SourceKitRepresentable]) -> IndexedEntity? {
    guard
      let usr = item["key.usr"] as? String,
      let kind = item["key.kind"] as? String,
      let line = item["key.line"] as? Int64,
      let column = item["key.column"] as? Int64,
      let role = role(kind)
    else { return nil }

    return IndexedEntity(
      role: role,
      usr: usr,
      name: item["key.name"] as? String ?? "",
      kind: kind,
      line: Int(line),
      column: Int(column)
    )
  }

  private static func role(_ kind: String) -> IndexedEntity.Role? {
    if kind.contains(".decl.") { return .declaration }
    if kind.contains(".ref.") { return .reference }
    return nil
  }

  private static func typeFact(
    _ item: [String: SourceKitRepresentable],
    kind: CompilerTypeFactKind
  ) -> CompilerTypeFact? {
    let prefix = kind == .expression ? "key.expression" : "key.variable"
    guard
      let offset = item["\(prefix)_offset"] as? Int64,
      let length = item["\(prefix)_length"] as? Int64,
      let type = item["\(prefix)_type"] as? String
    else { return nil }
    return CompilerTypeFact(
      kind: kind,
      offset: Int(offset),
      length: Int(length),
      type: type
    )
  }

  private static func dictionary(
    _ value: SourceKitRepresentable
  ) -> [String: SourceKitRepresentable]? {
    value as? [String: SourceKitRepresentable]
  }
}
