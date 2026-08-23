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
    if migrated.generated == newGenerated { return migrated.proof }

    let blocks = manualBlocks(oldGenerated: migrated.generated, oldProof: migrated.proof)
    return try spliced(
      oldGenerated: migrated.generated,
      newGenerated: newGenerated,
      manualBlocks: blocks
    )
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
      let closer = generatedLines.lastIndex(of: "}"),
      closer > opener
    else { return (oldGenerated, oldProof) }

    let proofLines = lines(oldProof)
    guard let proofOpener = proofLines.firstIndex(of: generatedLines[opener]),
      let proofCloser = proofLines[(proofOpener + 1)...].firstIndex(of: "}"),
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

  private static func spliced(
    oldGenerated: String,
    newGenerated: String,
    manualBlocks: [[String]]
  ) throws -> String {
    let oldLines = lines(oldGenerated)
    let newLines = lines(newGenerated)
    let matches = unchangedLineMatches(from: oldLines, to: newLines)
    var additionsAtNewGap: [[String]] = Array(repeating: [], count: newLines.count + 1)

    for (oldGap, block) in manualBlocks.enumerated() where !block.isEmpty {
      let newGap: Int
      if oldGap == 0 {
        newGap = 0
      } else if oldGap == oldLines.count {
        // A declaration appended after all generated text stays a suffix even when the new
        // generator adds lines after the last line shared with the old artifact.
        newGap = newLines.count
      } else {
        let oldBefore = oldGap - 1
        let oldAfter = oldGap
        let newBefore = matches[oldBefore]
        let newAfter = matches[oldAfter]
        let beforeIsSpecific = !isWeakAnchor(oldLines[oldBefore])
        let afterIsSpecific = !isWeakAnchor(oldLines[oldAfter])

        if let newBefore, beforeIsSpecific {
          newGap = newBefore + 1
        } else if let newAfter, afterIsSpecific {
          newGap = newAfter
        } else if let emptyBodyGap = matchingEmptyDeclarationBodyGap(
          oldGap: oldGap,
          oldLines: oldLines,
          newLines: newLines
        ) {
          // Pure functions and companion lemmas deliberately generate an empty `{\n}` proof
          // slot. Both immediate anchors are generic braces, but the complete declaration header
          // gives the slot a stable identity. This also lets an unrelated generated header (for
          // example the source digest) change without forcing every authored logical body to be
          // ported by hand.
          newGap = emptyBodyGap
        } else {
          // Braces and blank lines occur throughout generated Dafny. Guessing from a distant or
          // structural line can move a proof call into another declaration while still satisfying
          // additions-only validation. Refuse that regeneration and require an explicit port.
          throw ProofGenerationError.additionsOnlyViolation(
            path: "manual proof",
            issues: [
              "cannot safely place the manual block near old generated line \(oldGap + 1); "
                + "both adjacent anchors changed or are structurally ambiguous"
            ]
          )
        }
      }
      additionsAtNewGap[newGap].append(contentsOf: block)
    }

    var result: [String] = []
    for newGap in 0...newLines.count {
      result.append(contentsOf: additionsAtNewGap[newGap])
      if newGap < newLines.count { result.append(newLines[newGap]) }
    }
    return result.joined(separator: "\n") + "\n"
  }

  /// Finds the same generated empty declaration body in the new artifact. The whole header and
  /// brace pair must survive as one unique contiguous slice; matching braces alone would be unsafe
  /// because a Dafny file contains many indistinguishable empty bodies.
  private static func matchingEmptyDeclarationBodyGap(
    oldGap: Int,
    oldLines: [String],
    newLines: [String]
  ) -> Int? {
    guard oldGap > 0, oldGap < oldLines.count,
      oldLines[oldGap - 1].trimmingCharacters(in: .whitespaces) == "{",
      oldLines[oldGap].trimmingCharacters(in: .whitespaces) == "}",
      let declarationStart = enclosingDeclarationStart(before: oldGap - 1, in: oldLines)
    else { return nil }

    let declaration = Array(oldLines[declarationStart...oldGap])
    guard
      declaration.dropFirst().dropLast(2).allSatisfy({ line in
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return !trimmed.contains("{") && !trimmed.contains("}")
      })
    else { return nil }

    var starts: [Int] = []
    guard declaration.count <= newLines.count else { return nil }
    for start in 0...(newLines.count - declaration.count)
    where Array(newLines[start..<(start + declaration.count)]) == declaration {
      starts.append(start)
      if starts.count > 1 { return nil }
    }
    guard let newStart = starts.first else { return nil }
    return newStart + (oldGap - declarationStart)
  }

  private static func enclosingDeclarationStart(before bodyOpener: Int, in lines: [String]) -> Int?
  {
    guard bodyOpener > 0 else { return nil }
    for index in stride(from: bodyOpener - 1, through: 0, by: -1) {
      let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
      if isDeclarationHeader(trimmed) { return index }
      if trimmed.contains("{") || trimmed.contains("}") || trimmed.isEmpty { return nil }
    }
    return nil
  }

  private static func isDeclarationHeader(_ line: String) -> Bool {
    ["function ", "lemma ", "method ", "predicate ", "least predicate ", "ghost predicate "]
      .contains { line.hasPrefix($0) }
  }

  private static func isWeakAnchor(_ line: String) -> Bool {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    return trimmed.isEmpty || trimmed == "{" || trimmed == "}" || trimmed == "by method {"
  }

  /// Maps unchanged old lines to their positions in the new generated artifact. The standard
  /// library's collection difference gives a minimal, order-preserving edit script and handles
  /// repeated Dafny braces without treating their line numbers as semantic anchors.
  private static func unchangedLineMatches(
    from oldLines: [String],
    to newLines: [String]
  ) -> [Int: Int] {
    let difference = newLines.difference(from: oldLines)
    var removed: Set<Int> = []
    var inserted: Set<Int> = []
    for change in difference {
      switch change {
      case .remove(let offset, _, _): removed.insert(offset)
      case .insert(let offset, _, _): inserted.insert(offset)
      }
    }

    var matches: [Int: Int] = [:]
    var oldIndex = 0
    var newIndex = 0
    while oldIndex < oldLines.count || newIndex < newLines.count {
      if oldIndex < oldLines.count, removed.contains(oldIndex) {
        oldIndex += 1
        continue
      }
      if newIndex < newLines.count, inserted.contains(newIndex) {
        newIndex += 1
        continue
      }
      guard oldIndex < oldLines.count, newIndex < newLines.count else { break }
      if oldLines[oldIndex] == newLines[newIndex] { matches[oldIndex] = newIndex }
      oldIndex += 1
      newIndex += 1
    }
    return matches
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
