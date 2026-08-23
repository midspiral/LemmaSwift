// Phase three of generation: the only place in the target that writes. Every
// artifact is already planned by the time this runs. Planning failures write nothing; a commit
// failure may leave complete atomic artifacts behind, but the manifest is written last so they
// are necessarily reported stale. With `write` off it performs the same comparisons and reports
// what would change — that is how `genCheck` proves a tree is up to date.

import Foundation

struct PendingProofWrite: Sendable {
  let url: URL
  let data: Data
}

struct PlannedProofModuleArtifact: Sendable {
  let supportURL: URL
  let supportText: String
  let configURL: URL
  let configText: String
  let manifestModule: ProofManifestModule
  let changedPaths: [String]

  var pendingWrites: [PendingProofWrite] {
    [
      PendingProofWrite(url: supportURL, data: Data(supportText.utf8)),
      PendingProofWrite(url: configURL, data: Data(configText.utf8)),
    ]
  }
}

struct ProofWorkspaceCommitter: Sendable {
  let manifestURL: URL
  let write: Bool

  /// Returns the shared files whose content changed. Source plans and module plans have already
  /// compared their own artifacts; the manifest is committed last so a crash can only leave an
  /// observably stale manifest, never a fresh-looking record of a partial project.
  func commit(
    plans: [PlannedProofArtifact],
    modulePlans: [PlannedProofModuleArtifact],
    manifest: ProofManifest
  ) throws -> [String] {
    if write {
      for pending in plans.flatMap(\.pendingWrites) {
        try AtomicFileWriter.write(pending.data, to: pending.url)
      }
      for pending in modulePlans.flatMap(\.pendingWrites) {
        try AtomicFileWriter.write(pending.data, to: pending.url)
      }
    }
    return try commitManifest(manifest)
  }

  private func commitManifest(_ manifest: ProofManifest) throws -> [String] {
    if write {
      let oldManifestData = try? Data(contentsOf: manifestURL)
      let newManifestData = try manifest.encoded()
      var changedPaths: [String] = []
      if oldManifestData != newManifestData { changedPaths.append(manifestURL.path) }
      try AtomicFileWriter.write(newManifestData, to: manifestURL)
      return changedPaths
    }
    if let oldManifestData = try? Data(contentsOf: manifestURL),
      oldManifestData != (try? manifest.encoded())
    {
      return [manifestURL.path]
    }
    // A manifest that is not there yet is a change, even though nothing differs.
    if !FileManager.default.fileExists(atPath: manifestURL.path) {
      return [manifestURL.path]
    }
    return []
  }

}

/// Writes through a temporary sibling and swaps it in, so a crash or a concurrent
/// reader never observes a half-written proof artifact or manifest.
enum AtomicFileWriter {
  static func write(_ data: Data, to destination: URL) throws {
    let manager = FileManager.default
    try manager.createDirectory(
      at: destination.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    let temporary = destination.deletingLastPathComponent()
      .appendingPathComponent(".\(destination.lastPathComponent).tmp-\(UUID().uuidString)")
    try data.write(to: temporary, options: .atomic)
    if manager.fileExists(atPath: destination.path) {
      _ = try manager.replaceItemAt(
        destination, withItemAt: temporary, backupItemName: nil, options: [])
    } else {
      try manager.moveItem(at: temporary, to: destination)
    }
  }
}
