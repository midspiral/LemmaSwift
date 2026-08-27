// Loading old provenance is strict when a partial run would have to carry unselected rows
// forward. A complete regeneration can replace an incompatible manifest from current sources.

import Foundation

func loadExistingProofManifest(
  from url: URL,
  isPartial: Bool,
  isRegeneration: Bool
) throws -> ProofManifest? {
  guard FileManager.default.fileExists(atPath: url.path) else { return nil }
  do {
    return try ProofManifest.load(from: url)
  } catch {
    guard !isPartial, isRegeneration else {
      throw ProofGenerationError.unsupportedConfiguration(
        "Cannot carry proof records from an unreadable or unsupported manifest at '\(url.path)'; "
          + "run a complete workspace regeneration."
      )
    }
    return nil
  }
}
