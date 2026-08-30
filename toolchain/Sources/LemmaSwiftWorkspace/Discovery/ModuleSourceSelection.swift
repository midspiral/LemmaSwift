// The one answer to "which Swift files does this module read". Generation and freshness
// both enumerate through here, so the set a proof is generated from and the set staleness
// is judged against cannot drift apart. Without `sources` a module reads its whole root,
// exactly as before; with `sources` it reads what the entries name and nothing else — a
// broken or unrelated Swift file beside the selection is never opened.

import Foundation

struct ModuleSourceEnumerator: Sendable {
  let configuration: LemmaSwiftConfiguration

  /// The module's Swift files, path-sorted and de-duplicated. Selection entries are
  /// resolved against the module's `sourceRoot`; an entry may name one Swift file or a
  /// subdirectory to walk. A missing entry is a configuration error naming what was
  /// written, because the alternative — quietly proving less than the file selects —
  /// would look identical to success.
  func swiftFiles(for module: ModuleConfiguration) throws -> [URL] {
    let root = try existingSourceRoot(for: module)
    guard let entries = module.sources else {
      return try swiftFiles(under: root).sorted { $0.path < $1.path }
    }
    var files: Set<URL> = []
    for entry in entries {
      files.formUnion(try swiftFiles(selectedBy: entry, under: root, in: module))
    }
    return files.sorted { $0.path < $1.path }
  }

  private func existingSourceRoot(for module: ModuleConfiguration) throws -> URL {
    let root = configuration.absoluteURL(for: module.sourceRoot).standardizedFileURL
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory),
      isDirectory.boolValue
    else {
      throw WorkspaceError.pathDoesNotExist(root.path)
    }
    return root
  }

  private func swiftFiles(
    selectedBy entry: String,
    under root: URL,
    in module: ModuleConfiguration
  ) throws -> Set<URL> {
    let selected = root.appendingPathComponent(entry).standardizedFileURL
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: selected.path, isDirectory: &isDirectory) else {
      throw WorkspaceError.invalidConfiguration(
        "Module '\(module.name)' sources entry '\(entry)' does not exist "
          + "under sourceRoot '\(module.sourceRoot)'."
      )
    }
    if isDirectory.boolValue { return try swiftFiles(under: selected) }
    guard selected.pathExtension == "swift" else {
      throw WorkspaceError.invalidConfiguration(
        "Module '\(module.name)' sources entry '\(entry)' is not a Swift source file."
      )
    }
    return [selected]
  }

  private func swiftFiles(under directory: URL) throws -> Set<URL> {
    guard
      let enumerator = FileManager.default.enumerator(
        at: directory,
        includingPropertiesForKeys: [.isRegularFileKey],
        options: [.skipsHiddenFiles, .skipsPackageDescendants]
      )
    else {
      throw WorkspaceError.unreadableSource(directory.path)
    }
    var files: Set<URL> = []
    for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
      files.insert(fileURL.standardizedFileURL)
    }
    return files
  }
}
