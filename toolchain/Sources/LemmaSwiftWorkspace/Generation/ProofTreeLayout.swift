// Where a workspace's shared proof artifacts live. Generation writes the config and the
// manifest; the freshness check reads the manifest back. Both ask this type, so they can
// never disagree about where the file is.
//
// The locations are derived from the configured proof roots rather than assumed from a
// directory name: a workspace is free to keep its proofs anywhere, including inside the
// project whose sources they mirror.

import Foundation

struct ProofTreeLayout {
  static let supportFileName = "__LemmaSwiftSupport.dfy"

  let configuration: LemmaSwiftConfiguration

  private var base: URL { configuration.baseDirectory.standardizedFileURL }

  private var proofRoots: [URL] {
    configuration.modules.map { configuration.absoluteURL(for: $0.proofRoot).standardizedFileURL }
  }

  /// Each configured Swift module is an independent Dafny program, even when proof roots share
  /// a parent or nest. Consequently its config always lives at its exact configured proof root.
  func configURLs(named fileName: String) -> [URL] {
    proofRoots.map { $0.appendingPathComponent(fileName) }
  }

  func configURL(for module: ModuleConfiguration, named fileName: String) -> URL {
    configuration.absoluteURL(for: module.proofRoot).standardizedFileURL
      .appendingPathComponent(fileName)
  }

  func supportURL(for module: ModuleConfiguration) -> URL {
    configuration.absoluteURL(for: module.proofRoot).standardizedFileURL
      .appendingPathComponent(Self.supportFileName)
  }

  /// The manifest sits beside the config, unless a caller pins it somewhere explicit.
  func manifestURL(override: String?) -> URL {
    if let override { return base.appendingPathComponent(override) }
    return (sharedRoot ?? base).appendingPathComponent("proof-manifest.json")
  }

  /// The deepest directory containing every proof root, or nil when they share nothing
  /// beyond the workspace itself and each needs its own config.
  ///
  /// A lone module keeps the shared manifest in its parent (`example/Proofs`) while its Dafny
  /// config remains at the exact module root (`example/Proofs/Core`).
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
