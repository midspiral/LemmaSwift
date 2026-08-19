// Phase three of generation: the only place in the target that writes. Every
// artifact is already planned by the time this runs, so a failing run leaves the
// workspace untouched. With `write` off it performs the same comparisons and
// reports what would change — that is how `genCheck` proves a tree is up to date.

import Foundation

struct PendingProofWrite: Sendable {
  let url: URL
  let data: Data
}

struct ProofWorkspaceCommitter: Sendable {
  let manifestURL: URL
  /// Already de-duplicated and path-sorted, so the committed files and the
  /// reported files can never disagree.
  let configURLs: [URL]
  let write: Bool

  /// Returns the paths whose content this commit changed, manifest before configs.
  func commit(
    plans: [PlannedProofArtifact],
    manifest: ProofManifest,
    configContent: String
  ) throws -> [String] {
    if write {
      for pending in plans.flatMap(\.pendingWrites) {
        try AtomicFileWriter.write(pending.data, to: pending.url)
      }
    }
    return try commitManifest(manifest) + commitConfigs(configContent)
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
      oldManifestData != (try? manifest.encoded()) {
      return [manifestURL.path]
    }
    // A manifest that is not there yet is a change, even though nothing differs.
    if !FileManager.default.fileExists(atPath: manifestURL.path) {
      return [manifestURL.path]
    }
    return []
  }

  private func commitConfigs(_ configContent: String) throws -> [String] {
    var changedPaths: [String] = []
    for configURL in configURLs {
      if write {
        let oldData = try? Data(contentsOf: configURL)
        if oldData != Data(configContent.utf8) { changedPaths.append(configURL.path) }
        try AtomicFileWriter.write(Data(configContent.utf8), to: configURL)
      } else if (try? Data(contentsOf: configURL)) != Data(configContent.utf8) {
        changedPaths.append(configURL.path)
      }
    }
    return changedPaths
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
      _ = try manager.replaceItemAt(destination, withItemAt: temporary, backupItemName: nil, options: [])
    } else {
      try manager.moveItem(at: temporary, to: destination)
    }
  }
}
