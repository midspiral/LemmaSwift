import Foundation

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
  public static func merge(oldGenerated: String, oldProof: String, newGenerated: String) throws -> String {
    let validation = validate(generated: oldGenerated, proof: oldProof)
    guard validation.isValid else {
      throw ProofGenerationError.additionsOnlyViolation(path: "manual proof", issues: validation.issues)
    }

    let oldGeneratedLines = lines(oldGenerated)
    let oldProofLines = lines(oldProof)
    var additions: [[String]] = Array(repeating: [], count: oldGeneratedLines.count + 1)
    var proofIndex = 0
    var generatedIndex = 0
    while proofIndex < oldProofLines.count {
      if generatedIndex < oldGeneratedLines.count && oldProofLines[proofIndex] == oldGeneratedLines[generatedIndex] {
        proofIndex += 1
        generatedIndex += 1
      } else {
        additions[generatedIndex].append(oldProofLines[proofIndex])
        proofIndex += 1
      }
    }

    let newLines = lines(newGenerated)
    var result: [String] = []
    for (index, line) in newLines.enumerated() {
      // Additions anchored after the nearest old generated line. Prefix proof
      // additions remain at the beginning; later additions follow the same
      // generated-line ordinal where possible.
      let anchor = min(index, additions.count - 1)
      result.append(contentsOf: additions[anchor])
      result.append(line)
    }
    result.append(contentsOf: additions.last ?? [])
    return result.joined(separator: "\n") + "\n"
  }

  private static func lines(_ value: String) -> [String] {
    value.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
      .split(separator: "\n", omittingEmptySubsequences: false)
      .map(String.init)
  }
}

public struct ProofAdditionDiff: Codable, Equatable, Sendable {
  public let additions: [String]

  public init(additions: [String]) { self.additions = additions }
}
