import SourceKittenFramework

struct SourceKitIndexEntity {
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

  var baseName: String {
    String(name.prefix { $0 != "(" })
  }
}

enum SourceKitIndexEntityReader {
  static func entities(
    in response: [String: SourceKitRepresentable]
  ) -> [SourceKitIndexEntity] {
    guard let roots = response["key.entities"] as? [SourceKitRepresentable] else { return [] }
    return roots.flatMap { entity in
      guard let dictionary = entity as? [String: SourceKitRepresentable] else {
        return [SourceKitIndexEntity]()
      }
      return flatten(dictionary, parentUSR: nil)
    }
  }

  private static func flatten(
    _ dictionary: [String: SourceKitRepresentable],
    parentUSR: String?
  ) -> [SourceKitIndexEntity] {
    let usr = dictionary["key.usr"] as? String
    var result: [SourceKitIndexEntity] = []
    if let usr,
      let kind = dictionary["key.kind"] as? String,
      let line = dictionary["key.line"] as? Int64,
      let column = dictionary["key.column"] as? Int64
    {
      result.append(
        SourceKitIndexEntity(
          usr: usr,
          name: dictionary["key.name"] as? String ?? "",
          kind: kind,
          line: Int(line),
          column: Int(column),
          isImplicit: dictionary["key.is_implicit"] as? Bool ?? false,
          parentUSR: parentUSR
        )
      )
    }
    let childParent = usr ?? parentUSR
    for child in dictionary["key.entities"] as? [SourceKitRepresentable] ?? [] {
      guard let child = child as? [String: SourceKitRepresentable] else { continue }
      result += flatten(child, parentUSR: childParent)
    }
    return result
  }
}
