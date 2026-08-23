import Foundation
import LemmaSwiftCompiler

struct NormalizedDafnyComparison {
  let sha256: String
  let swiftTokenCount: Int
  let lemmaScriptTokenCount: Int
  let editDistance: Int
}

enum DafnyComparisonNormalizer {
  static func compare(
    lemmaSwift: String,
    lemmaScript: String,
    identifierMap: [IdentifierMapping],
    version: Int
  ) throws -> NormalizedDafnyComparison {
    let compared = try normalizedTokens(
      lemmaSwift: lemmaSwift,
      lemmaScript: lemmaScript,
      identifierMap: identifierMap
    )
    return comparison(
      swiftTokens: compared.swift,
      lemmaScriptTokens: compared.lemmaScript,
      version: version
    )
  }

  private static func normalizedTokens(
    lemmaSwift: String,
    lemmaScript: String,
    identifierMap: [IdentifierMapping]
  ) throws -> (swift: [String], lemmaScript: [String]) {
    let replacements = try identifierReplacements(from: identifierMap)
    let originalSwiftTokens = DafnyComparisonTokenizer.tokens(
      in: try generatedBody(lemmaSwift, removingLemmaSwiftModule: true)
    )
    let lemmaScriptTokens = DafnyComparisonTokenizer.tokens(
      in: try generatedBody(lemmaScript, removingLemmaSwiftModule: false)
    )
    try validate(replacements, in: originalSwiftTokens, and: lemmaScriptTokens)
    let swiftTokens = originalSwiftTokens.map { replacements[$0] ?? $0 }
    return (swiftTokens, lemmaScriptTokens)
  }

  private static func validate(
    _ replacements: [String: String],
    in swiftTokens: [String],
    and lemmaScriptTokens: [String]
  ) throws {
    for (swiftName, lemmaScriptName) in replacements {
      guard swiftTokens.contains(swiftName) else {
        throw DafnyComparisonNormalizationError.unusedIdentifier(swiftName)
      }
      guard lemmaScriptTokens.contains(lemmaScriptName) else {
        throw DafnyComparisonNormalizationError.missingCanonicalIdentifier(lemmaScriptName)
      }
    }
  }

  private static func comparison(
    swiftTokens: [String],
    lemmaScriptTokens: [String],
    version: Int
  ) -> NormalizedDafnyComparison {
    let fingerprint =
      "normalizer:\(version)\n"
      + "LemmaSwift:\(serialize(swiftTokens))\n"
      + "LemmaScript:\(serialize(lemmaScriptTokens))\n"

    return NormalizedDafnyComparison(
      sha256: SourceDigest.sha256(fingerprint),
      swiftTokenCount: swiftTokens.count,
      lemmaScriptTokenCount: lemmaScriptTokens.count,
      editDistance: editDistance(from: swiftTokens, to: lemmaScriptTokens)
    )
  }

  private static func generatedBody(
    _ generated: String,
    removingLemmaSwiftModule: Bool
  ) throws -> String {
    var lines = generated.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    removeLeadingHeader(from: &lines)
    while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
      lines.removeLast()
    }
    guard removingLemmaSwiftModule else { return lines.joined(separator: "\n") }
    return try removeModuleWrapper(from: lines)
  }

  private static func removeLeadingHeader(from lines: inout [String]) {
    while let first = lines.first {
      let trimmed = first.trimmingCharacters(in: .whitespaces)
      guard trimmed.isEmpty || trimmed.hasPrefix("//") else { return }
      lines.removeFirst()
    }
  }

  private static func removeModuleWrapper(from lines: [String]) throws -> String {
    guard
      let first = lines.first?.trimmingCharacters(in: .whitespaces),
      first.hasPrefix("module "),
      first.hasSuffix(" {"),
      lines.last?.trimmingCharacters(in: .whitespaces) == "}"
    else {
      throw DafnyComparisonNormalizationError.expectedLemmaSwiftModule
    }

    return try lines.dropFirst().dropLast().map { line in
      if line.isEmpty { return "" }
      guard line.hasPrefix("  ") else {
        throw DafnyComparisonNormalizationError.invalidModuleIndentation(line)
      }
      return String(line.dropFirst(2))
    }
    .joined(separator: "\n")
  }

  private static func identifierReplacements(
    from mappings: [IdentifierMapping]
  ) throws -> [String: String] {
    var replacements: [String: String] = [:]
    for mapping in mappings {
      let swiftName = leafName(mapping.swiftName)
      let lemmaScriptName = leafName(mapping.lemmaScript)
      if let existing = replacements[swiftName], existing != lemmaScriptName {
        throw DafnyComparisonNormalizationError.ambiguousIdentifier(
          swiftName,
          existing,
          lemmaScriptName
        )
      }
      replacements[swiftName] = lemmaScriptName
    }
    return replacements
  }

  private static func leafName(_ qualifiedName: String) -> String {
    String(qualifiedName.split(separator: ".").last ?? "")
  }

  private static func serialize(_ tokens: [String]) -> String {
    tokens.map { "\($0.utf8.count):\($0)" }.joined()
  }

  private static func editDistance(from left: [String], to right: [String]) -> Int {
    var previous = Array(0...right.count)
    for (leftIndex, leftToken) in left.enumerated() {
      var current = Array(repeating: 0, count: right.count + 1)
      current[0] = leftIndex + 1
      for (rightIndex, rightToken) in right.enumerated() {
        let substitution = previous[rightIndex] + (leftToken == rightToken ? 0 : 1)
        current[rightIndex + 1] = min(
          previous[rightIndex + 1] + 1,
          current[rightIndex] + 1,
          substitution
        )
      }
      previous = current
    }
    return previous[right.count]
  }
}

private enum DafnyComparisonNormalizationError: Error {
  case ambiguousIdentifier(String, String, String)
  case expectedLemmaSwiftModule
  case invalidModuleIndentation(String)
  case missingCanonicalIdentifier(String)
  case unusedIdentifier(String)
}
