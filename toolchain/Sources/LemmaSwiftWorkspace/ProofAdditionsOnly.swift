// The contract that makes regeneration safe: a human may add to a proof file but
// never edit what LemmaSwift generated. Generation enforces it before writing and
// the freshness check re-asserts it, so hand-written work can be carried forward
// across renders without anyone diffing by hand.

import Foundation

/// The outcome of one additions-only check. `issues` carries the text the caller
/// puts in front of a human; both generation and the freshness check surface it.
public struct ProofAdditionValidation: Codable, Equatable, Sendable {
  public let isValid: Bool
  public let issues: [String]

  public init(isValid: Bool, issues: [String] = []) {
    self.isValid = isValid
    self.issues = issues
  }
}

/// Validates the regeneration contract: generated lines may be retained and
/// manual lines may be inserted, but generated lines may not be removed or
/// reordered. Exact lines are intentional; changing generated text is a source
/// change and must be represented by a new generated artifact.
public enum ProofAdditionsOnly {
  public static func validate(generated: String, proof: String) -> ProofAdditionValidation {
    let generatedLines = lines(generated)
    let proofLines = lines(proof)
    var proofIndex = 0
    var missing = 0
    for generatedLine in generatedLines {
      guard let found = proofLines[proofIndex...].firstIndex(of: generatedLine) else {
        missing += 1
        continue
      }
      proofIndex = found + 1
    }
    guard missing == 0 else {
      return ProofAdditionValidation(
        isValid: false,
        issues: ["\(missing) generated line(s) were deleted or reordered"]
      )
    }
    return ProofAdditionValidation(isValid: true)
  }

  /// Carries inserted manual blocks from an old generated artifact to a new
  /// one. The old proof must first pass additions-only validation; this makes a
  /// regeneration fail closed instead of silently discarding hand-written work.
  public static func merge(oldGenerated: String, oldProof: String, newGenerated: String) throws
    -> String
  {
    let migrated = migrateLegacyFileModuleIfNeeded(
      oldGenerated: oldGenerated,
      oldProof: oldProof,
      newGenerated: newGenerated
    )
    let validation = validate(generated: migrated.generated, proof: migrated.proof)
    guard validation.isValid else {
      throw ProofGenerationError.additionsOnlyViolation(
        path: "manual proof", issues: validation.issues)
    }

    let blocks = manualBlocks(oldGenerated: migrated.generated, oldProof: migrated.proof)
    return spliced(newGenerated: newGenerated, manualBlocks: blocks)
  }

  /// Phase 3 removed the historical `module <SwiftModule>_<File> { ... }` wrapper so source
  /// artifacts can link at the Dafny project top level. This one-time structural migration
  /// unwraps the old baseline and proof together before extracting additions, preserving manual
  /// declarations at their old relative anchor without leaving them trapped in a file module.
  private static func migrateLegacyFileModuleIfNeeded(
    oldGenerated: String,
    oldProof: String,
    newGenerated: String
  ) -> (generated: String, proof: String) {
    let generatedLines = lines(oldGenerated)
    let newLines = lines(newGenerated)
    guard let opener = generatedLines.firstIndex(where: isModuleOpener),
      !newLines.contains(where: isModuleOpener),
      let closer = generatedLines.lastIndex(where: {
        $0.trimmingCharacters(in: .whitespaces) == "}"
      }),
      closer > opener
    else { return (oldGenerated, oldProof) }

    let proofLines = lines(oldProof)
    guard let proofOpener = proofLines.firstIndex(of: generatedLines[opener]),
      let proofCloser = proofLines.lastIndex(where: {
        $0.trimmingCharacters(in: .whitespaces) == "}"
      }),
      proofCloser > proofOpener
    else { return (oldGenerated, oldProof) }

    return (
      joined(unwrap(generatedLines, opener: opener, closer: closer)),
      joined(unwrap(proofLines, opener: proofOpener, closer: proofCloser))
    )
  }

  private static func isModuleOpener(_ line: String) -> Bool {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    return trimmed.hasPrefix("module ") && trimmed.hasSuffix("{")
  }

  private static func unwrap(_ source: [String], opener: Int, closer: Int) -> [String] {
    source.enumerated().compactMap { index, line in
      if index == opener || index == closer { return nil }
      guard index > opener && index < closer else { return line }
      return line.hasPrefix("  ") ? String(line.dropFirst(2)) : line
    }
  }

  private static func joined(_ source: [String]) -> String {
    source.joined(separator: "\n") + "\n"
  }

  /// The manual lines the old proof inserted, bucketed by the generated line they
  /// sit in front of. Bucket `i` holds what preceded generated line `i`; the extra
  /// bucket at the end holds everything after the last generated line.
  private static func manualBlocks(oldGenerated: String, oldProof: String) -> [[String]] {
    let oldGeneratedLines = lines(oldGenerated)
    let oldProofLines = lines(oldProof)
    var additions: [[String]] = Array(repeating: [], count: oldGeneratedLines.count + 1)
    var proofIndex = 0
    var generatedIndex = 0
    while proofIndex < oldProofLines.count {
      let isRetainedGeneratedLine =
        generatedIndex < oldGeneratedLines.count
        && oldProofLines[proofIndex] == oldGeneratedLines[generatedIndex]
      if isRetainedGeneratedLine {
        proofIndex += 1
        generatedIndex += 1
      } else {
        additions[generatedIndex].append(oldProofLines[proofIndex])
        proofIndex += 1
      }
    }
    return additions
  }

  private static func spliced(newGenerated: String, manualBlocks: [[String]]) -> String {
    var result: [String] = []
    for (index, line) in lines(newGenerated).enumerated() {
      // Additions anchored after the nearest old generated line. Prefix proof
      // additions remain at the beginning; later additions follow the same
      // generated-line ordinal where possible.
      let anchor = min(index, manualBlocks.count - 1)
      result.append(contentsOf: manualBlocks[anchor])
      result.append(line)
    }
    result.append(contentsOf: manualBlocks.last ?? [])
    return result.joined(separator: "\n") + "\n"
  }

  /// The text as lines, with the empty element a final newline would otherwise produce dropped.
  ///
  /// Keeping it made regeneration non-idempotent: that phantom line was re-emitted and a newline
  /// appended after it, so every run grew the proof by one blank line and a workspace could never
  /// be clean twice in a row.
  private static func lines(_ value: String) -> [String] {
    var normalized = value.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    if normalized.hasSuffix("\n") { normalized.removeLast() }
    return normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
  }
}

/// The manual lines a proof adds over its generated artifact. Public API for
/// callers that want to show the additions; `merge` computes the same blocks
/// internally and no code in this target constructs one.
public struct ProofAdditionDiff: Codable, Equatable, Sendable {
  public let additions: [String]

  public init(additions: [String]) { self.additions = additions }
}
