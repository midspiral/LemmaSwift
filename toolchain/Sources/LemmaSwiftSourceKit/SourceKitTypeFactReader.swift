// Reads the type-checker's inferred expression and variable types. These requests are stronger
// than `indexsource`: they include local bindings and specialized generic call-site types.

import LemmaSwiftCompiler
import LemmaSwiftSwiftFrontend
import SourceKittenFramework

enum SourceKitTypeFactReader {
  static func read(file: String, arguments: [String]) throws -> [RawCompilerTypeFact] {
    try request(
      "source.request.expression.type", resultKey: "key.expression_type_list",
      file: file, arguments: arguments
    )
    .compactMap { fact($0, kind: .expression) }
      + request(
        "source.request.variable.type", resultKey: "key.variable_type_list",
        file: file, arguments: arguments
      )
      .compactMap { fact($0, kind: .variable) }
  }

  private static func request(
    _ requestName: String,
    resultKey: String,
    file: String,
    arguments: [String]
  ) throws -> [[String: SourceKitRepresentable]] {
    let request: SourceKitObject = [
      "key.request": UID(requestName),
      "key.sourcefile": file,
      "key.compilerargs": arguments,
      "key.expectedtypes": [String](),
      "key.fully_qualified": Int64(1),
    ]
    let response = try Request.customRequest(request: request).send()
    return (response[resultKey] as? [SourceKitRepresentable] ?? []).compactMap {
      $0 as? [String: SourceKitRepresentable]
    }
  }

  private static func fact(
    _ result: [String: SourceKitRepresentable],
    kind: RawCompilerTypeFactKind
  ) -> RawCompilerTypeFact? {
    let prefix = kind == .expression ? "key.expression" : "key.variable"
    guard let offset = result["\(prefix)_offset"] as? Int64,
      let length = result["\(prefix)_length"] as? Int64,
      let spelling = result["\(prefix)_type"] as? String,
      let type = SwiftTypeReferenceParser.parse(spelling)
    else { return nil }
    return RawCompilerTypeFact(
      kind: kind,
      utf8Offset: Int(offset),
      utf8Length: Int(length),
      type: type
    )
  }
}
