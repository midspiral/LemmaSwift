// Phase two of generation: decide the exact bytes of one source's two artifacts
// and the manifest row describing them. Planning is pure with respect to the file
// system — it reads, never writes — so every additions-only violation surfaces
// before the first byte of the run is committed.

import Foundation

/// Everything decided for one source, ready to be written and recorded.
struct PlannedProofArtifact: Sendable {
  let generatedURL: URL
  let proofURL: URL
  let generatedText: String
  /// Optional to match the manifest, which stores a proof hash only when a proof
  /// exists. In practice every plan carries text; the type keeps the two aligned.
  let proofText: String?
  let manifestEntry: ProofManifestEntry
  let artifact: GeneratedProofArtifact
  /// Paths whose content this plan changes, generated file before proof file.
  let changedPaths: [String]

  var pendingWrites: [PendingProofWrite] {
    var writes = [PendingProofWrite(url: generatedURL, data: Data(generatedText.utf8))]
    if let proofText {
      writes.append(PendingProofWrite(url: proofURL, data: Data(proofText.utf8)))
    }
    return writes
  }
}

struct ProofArtifactPlanner: Sendable {
  /// Manifest paths are recorded relative to this directory.
  let workspaceRoot: URL
  /// Regeneration carries manual additions onto freshly rendered text; a plain
  /// run leaves an existing proof exactly as the author left it.
  let regeneration: Bool

  func plan(
    for record: ProofSourceRecord,
    rendered: RenderedDafnySource,
    dependencyHash: String
  ) throws -> PlannedProofArtifact {
    let slot = ProofArtifactSlot(paths: record.paths)
    let generatedText = try ProofGeneratedText.normalize(
      rendered.text,
      source: record.unit.relativeSourcePath
    )
    let proof = try resolveProof(in: slot, rendered: generatedText)
    let entry = manifestEntry(
      for: record,
      slot: slot,
      generatedText: generatedText,
      proof: proof,
      rendered: rendered,
      dependencyHash: dependencyHash
    )
    return PlannedProofArtifact(
      generatedURL: slot.generatedURL,
      proofURL: slot.proofURL,
      generatedText: generatedText,
      proofText: proof.text,
      manifestEntry: entry,
      artifact: artifact(from: entry, seeded: proof.seeded),
      changedPaths: changedPaths(in: slot, generatedText: generatedText, proof: proof)
    )
  }

  /// The three ways a proof file comes about: seeded from the generated text,
  /// kept as the author wrote it, or merged forward onto new generated text.
  private func resolveProof(in slot: ProofArtifactSlot, rendered: String) throws -> ResolvedProof {
    guard let existingProof = slot.existingProof else {
      return ResolvedProof(text: rendered, seeded: true)
    }
    if regeneration {
      guard let oldGenerated = slot.oldGenerated else {
        throw ProofGenerationError.missingOldGeneratedArtifact(slot.generatedURL.path)
      }
      let merged = try ProofAdditionsOnly.merge(
        oldGenerated: oldGenerated,
        oldProof: existingProof,
        newGenerated: rendered
      )
      return ResolvedProof(text: merged, seeded: false)
    }
    // Without an old generated artifact the freshly rendered text is the best
    // baseline available to judge the existing proof against.
    try validateAdditions(
      existingProof, over: slot.oldGenerated ?? rendered, path: slot.proofURL.path)
    return ResolvedProof(text: existingProof, seeded: false)
  }

  private func validateAdditions(_ proof: String, over generated: String, path: String) throws {
    let validation = ProofAdditionsOnly.validate(generated: generated, proof: proof)
    guard validation.isValid else {
      throw ProofGenerationError.additionsOnlyViolation(path: path, issues: validation.issues)
    }
  }

  private func manifestEntry(
    for record: ProofSourceRecord,
    slot: ProofArtifactSlot,
    generatedText: String,
    proof: ResolvedProof,
    rendered: RenderedDafnySource,
    dependencyHash: String
  ) -> ProofManifestEntry {
    let unit = record.unit
    let sourceURL = URL(fileURLWithPath: record.paths.sourcePath)
    return ProofManifestEntry(
      moduleName: unit.moduleName,
      integerModel: unit.integerModel,
      textProfile: unit.textProfile,
      sourcePath: proofRelativePath(sourceURL, to: workspaceRoot),
      generatedPath: proofRelativePath(slot.generatedURL, to: workspaceRoot),
      proofPath: proofRelativePath(slot.proofURL, to: workspaceRoot),
      sourceHash: unit.sourceHash,
      contractHash: unit.contractHash,
      dependencyHash: dependencyHash,
      declarationSymbolIDs: rendered.declarationSymbolIDs,
      dependencies: rendered.dependencies,
      generatedHash: ProofHashing.text(generatedText),
      proofHash: proof.text.map(ProofHashing.text)
    )
  }

  /// The reported artifact is the manifest row plus the one fact the manifest does
  /// not record: whether this run created the manual proof file.
  private func artifact(from entry: ProofManifestEntry, seeded: Bool) -> GeneratedProofArtifact {
    GeneratedProofArtifact(
      moduleName: entry.moduleName,
      integerModel: entry.integerModel,
      textProfile: entry.textProfile,
      sourcePath: entry.sourcePath,
      generatedPath: entry.generatedPath,
      proofPath: entry.proofPath,
      generatedHash: entry.generatedHash,
      proofHash: entry.proofHash,
      seededManualProof: seeded
    )
  }

  /// A file that did not exist compares unequal to its new text, so a freshly
  /// seeded proof correctly counts as a change.
  private func changedPaths(
    in slot: ProofArtifactSlot,
    generatedText: String,
    proof: ResolvedProof
  ) -> [String] {
    var paths: [String] = []
    if slot.oldGenerated != generatedText { paths.append(slot.generatedURL.path) }
    if slot.existingProof != proof.text { paths.append(slot.proofURL.path) }
    return paths
  }
}

/// Line endings are normalized and exactly one trailing newline is guaranteed, so neither a
/// renderer's formatting habits nor the platform can create false artifact drift.
enum ProofGeneratedText {
  static func normalize(_ text: String, source: String) throws -> String {
    let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    guard !normalized.contains("\0") else {
      throw ProofGenerationError.invalidGeneratedText(source: source, reason: "NUL byte")
    }
    let body = normalized.hasSuffix("\n") ? String(normalized.dropLast()) : normalized
    return body + "\n"
  }
}

/// The on-disk state of one source's artifacts, read once so later decisions all
/// see the same snapshot.
private struct ProofArtifactSlot {
  let generatedURL: URL
  let proofURL: URL
  let oldGenerated: String?
  let existingProof: String?

  init(paths: ProofArtifactPaths) {
    generatedURL = URL(fileURLWithPath: paths.generatedPath)
    proofURL = URL(fileURLWithPath: paths.proofPath)
    oldGenerated = try? String(contentsOf: generatedURL, encoding: .utf8)
    existingProof = try? String(contentsOf: proofURL, encoding: .utf8)
  }
}

private struct ResolvedProof {
  let text: String?
  let seeded: Bool
}
