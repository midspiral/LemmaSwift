import LemmaSwiftCompiler
import SourceKittenFramework

/// Reads SourceKit's bulk, post-type-checking results. It preserves the compiler's printed types
/// and source ranges without attempting to implement a second Swift type system.
enum SourceKitTypeCollector {
  static func collect(file: String, arguments: [String]) throws -> [RawCompilerType] {
    try expressionTypes(file: file, arguments: arguments)
      + variableTypes(file: file, arguments: arguments)
  }

  private static func expressionTypes(
    file: String, arguments: [String]
  ) throws -> [RawCompilerType] {
    let response = try SourceKitRequestGate.send(
      .customRequest(request: [
        "key.request": UID("source.request.expression.type"),
        "key.sourcefile": file,
        "key.compilerargs": arguments,
        "key.expectedtypes": [String](),
        "key.fully_qualified": 1,
      ]))
    return entries(response, key: "key.expression_type_list").compactMap { entry in
      guard let spelling = entry["key.expression_type"] as? String,
        let offset = entry["key.expression_offset"] as? Int64,
        let length = entry["key.expression_length"] as? Int64
      else { return nil }
      return RawCompilerType(
        role: .expression,
        spelling: spelling,
        utf8Offset: Int(offset),
        utf8Length: Int(length)
      )
    }
  }

  private static func variableTypes(
    file: String, arguments: [String]
  ) throws -> [RawCompilerType] {
    let response = try SourceKitRequestGate.send(
      .customRequest(request: [
        "key.request": UID("source.request.variable.type"),
        "key.sourcefile": file,
        "key.compilerargs": arguments,
        "key.fully_qualified": 1,
      ]))
    return entries(response, key: "key.variable_type_list").compactMap { entry in
      guard let spelling = entry["key.variable_type"] as? String,
        let offset = entry["key.variable_offset"] as? Int64,
        let length = entry["key.variable_length"] as? Int64
      else { return nil }
      return RawCompilerType(
        role: .variable,
        spelling: spelling,
        utf8Offset: Int(offset),
        utf8Length: Int(length),
        isExplicit: entry["key.variable_type_explicit"] as? Bool
      )
    }
  }

  private static func entries(
    _ response: [String: SourceKitRepresentable], key: String
  ) -> [[String: SourceKitRepresentable]] {
    (response[key] as? [SourceKitRepresentable] ?? []).compactMap {
      $0 as? [String: SourceKitRepresentable]
    }
  }
}
