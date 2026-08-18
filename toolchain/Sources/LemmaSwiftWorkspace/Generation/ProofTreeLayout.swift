// Where a workspace's shared proof artifacts live. Generation writes the config and the
// manifest; the freshness check reads the manifest back. Both ask this type, so they can
// never disagree about where the file is.
//
// The locations are derived from the configured proof roots rather than assumed from a
// directory name: a workspace is free to keep its proofs anywhere, including inside the
// project whose sources they mirror.

import Foundation

struct ProofTreeLayout {
  let configuration: LemmaSwiftConfiguration

  private var base: URL { configuration.baseDirectory.standardizedFileURL }

  private var proofRoots: [URL] {
    configuration.modules.map { configuration.absoluteURL(for: $0.proofRoot).standardizedFileURL }
  }

  /// Dafny reads one project file per directory tree, so a single config is emitted at the
  /// shared root when there is one, and one per root otherwise.
  func configURLs(named fileName: String) -> [URL] {
    guard let shared = sharedRoot else {
      return proofRoots.map { $0.appendingPathComponent(fileName) }
    }
    return [shared.appendingPathComponent(fileName)]
  }

  /// The manifest sits beside the config, unless a caller pins it somewhere explicit.
  func manifestURL(override: String?) -> URL {
    if let override { return base.appendingPathComponent(override) }
    return (sharedRoot ?? base).appendingPathComponent("proof-manifest.json")
  }

  /// The deepest directory containing every proof root, or nil when they share nothing
  /// beyond the workspace itself and each needs its own config.
  ///
  /// A lone module uses its parent, so `example/Proofs/Core` is covered by `example/Proofs`
  /// rather than by a config buried inside the module's own proofs.
  var sharedRoot: URL? {
    let componentLists = proofRoots.map(relativeComponents)
    guard !componentLists.isEmpty, componentLists.allSatisfy({ !$0.isEmpty }) else { return nil }

    var shared = componentLists[0]
    for components in componentLists.dropFirst() {
      shared = zip(shared, components).prefix { $0 == $1 }.map(\.0)
    }
    if componentLists.count == 1 { shared.removeLast() }

    // Nothing in common beyond the workspace: a config at the base would claim every `.dfy`
    // in the repository, which is not what any one module asked for.
    guard !shared.isEmpty else { return nil }
    return shared.reduce(base) { $0.appendingPathComponent($1) }
  }

  private func relativeComponents(of url: URL) -> [String] {
    guard url.path.hasPrefix(base.path + "/") else { return [] }
    return String(url.path.dropFirst(base.path.count + 1)).split(separator: "/").map(String.init)
  }
}
