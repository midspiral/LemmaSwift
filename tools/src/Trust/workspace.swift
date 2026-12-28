import Foundation
import CryptoKit

extension WorkspaceConfiguration {
  func sourceURLs(for module: ModuleConfiguration, compiling: Bool = false) throws -> [URL] {
    let root = absolute(module.sourceRoot).resolvingSymlinksInPath()
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
      throw TranslationError("Source root does not exist: \(root.path)")
    }
    var found = Set<URL>()
    for entry in (compiling ? module.compilationSources ?? module.sources : module.sources) ?? ["."] {
      let selected = root.appendingPathComponent(entry).standardizedFileURL.resolvingSymlinksInPath()
      guard selected.path == root.path || selected.path.hasPrefix(root.path + "/") else {
        throw TranslationError("Selected source escapes sourceRoot: \(entry)")
      }
      guard FileManager.default.fileExists(atPath: selected.path, isDirectory: &isDirectory) else {
        throw TranslationError("Selected source does not exist: \(entry)")
      }
      if !isDirectory.boolValue {
        guard selected.pathExtension == "swift" else { throw TranslationError("Selected source is not Swift: \(entry)") }
        found.insert(selected)
        continue
      }
      var enumerationError: Error?
      guard let enumerator = FileManager.default.enumerator(at: selected,
        includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
        options: [.skipsHiddenFiles, .skipsPackageDescendants],
        errorHandler: { _, error in enumerationError = error; return false }) else {
        throw TranslationError("Cannot enumerate source directory: \(selected.path)")
      }
      for case let file as URL in enumerator where file.pathExtension == "swift" {
        let resolved = file.resolvingSymlinksInPath()
        guard resolved.path.hasPrefix(root.path + "/"), try resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
          throw TranslationError("Swift source is not a regular file inside sourceRoot: \(file.path)")
        }
        found.insert(resolved)
      }
      if let enumerationError { throw enumerationError }
    }
    guard !found.isEmpty else { throw TranslationError("Configured module '\(module.name)' contains no Swift source") }
    return found.sorted { $0.path < $1.path }
  }

  func stubModuleSpecs(for module: ModuleConfiguration) throws -> [(name: String, relativePath: String, url: URL)] {
    guard let entries = module.stubModules, !entries.isEmpty else { return [] }
    let root = absolute(module.sourceRoot).resolvingSymlinksInPath()
    return try entries.map { entry in
      let parsed = try parseStubModuleSpec(entry, ownerModule: module.name)
      let url = root.appendingPathComponent(parsed.path).standardizedFileURL.resolvingSymlinksInPath()
      guard url.path.hasPrefix(root.path + "/") else {
        throw TranslationError("Stub module escapes sourceRoot: \(entry)")
      }
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
        throw TranslationError("Stub module source does not exist: \(parsed.path)")
      }
      return (parsed.name, parsed.path, url)
    }
  }

  func compilerContext(for module: ModuleConfiguration) -> SwiftCompilationContext {
    SwiftCompilationContext(arguments: module.compilerArguments ?? [], workingDirectory: base.path)
  }

  // Search paths can change which module wins an import. Track their contents,
  // not just the path spelling. Additional transitive/generated inputs belong in
  // dependencies; caches and compiler outputs are not compilation inputs.
  func dependencyURLs(for module: ModuleConfiguration, arguments: [String]) -> [URL] {
    var paths = module.dependencies ?? []
    let pathFlags: Set<String> = [
      "-I", "-F", "-Fsystem", "-import-objc-header", "-resource-dir",
      "-include", "-imacros", "-iframework", "-isystem", "-iquote", "-ivfsoverlay", "-vfsoverlay",
    ]
    var sdkPath: String?
    for index in arguments.indices {
      let argument = arguments[index]
      if argument == "-sdk", index + 1 < arguments.count,
        index == 0 || arguments[index - 1] != "-Xcc" { sdkPath = arguments[index + 1] }
      if pathFlags.contains(argument), index + 1 < arguments.count {
        let next = arguments[index + 1] == "-Xcc" ? index + 2 : index + 1
        if next < arguments.count { paths.append(arguments[next]) }
      } else if let flag = [
        "-I", "-F", "-fmodule-map-file=", "-fmodule-file=", "-resource-dir=",
        "-include=", "-imacros=", "-iframework=", "-isystem=", "-iquote=", "-ivfsoverlay=", "-vfsoverlay=",
      ].first(where: {
        argument.hasPrefix($0) && argument.count > $0.count
      }) {
        var path = String(argument.dropFirst(flag.count))
        if flag == "-fmodule-file=", let separator = path.firstIndex(of: "=") {
          path = String(path[path.index(after: separator)...])
        }
        paths.append(path)
      }
    }
    if let sdkPath {
      let sdk = absolute(sdkPath)
      for name in ["SDKSettings.json", "SDKSettings.plist"] {
        let file = sdk.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: file.path) { paths.append(file.path) }
      }
    }
    // Keep the configured alias. Re-resolve it during preflight so a retargeted
    // symlink cannot silently change the compiler's inputs after planning.
    return Set(paths.map { absolute($0) }).sorted { $0.path < $1.path }
  }
}


// Three-way regeneration: authored lines are insertions over a recorded baseline.
// A changed or ambiguous anchor is a conflict, never permission to drop a proof.
enum ProofMerge {
  static func lines(_ text: String) -> [String] {
    ProofAdditions.splitLines(text)
  }

  static func additions(generated: String, proof: String, proofName: String = "proof.dfy") throws -> [[String]] {
    try ProofAdditions.validate(generated: generated, proof: proof, proofName: proofName)
    let baseline = lines(generated)
    var blocks = Array(repeating: [String](), count: baseline.count + 1)
    var index = 0
    for line in lines(proof) {
      if index < baseline.count, line == baseline[index] { index += 1 }
      else { blocks[index].append(line) }
    }
    guard index == baseline.count else {
      throw TranslationError("Proof is not additions-only: generated lines were edited, deleted, or reordered")
    }
    return blocks
  }

  static func merge(generated old: String, proof: String, replacing new: String, proofName: String = "proof.dfy") throws -> String {
    let blocks = try additions(generated: old, proof: proof, proofName: proofName)
    if old == new { return proof }
    let oldLines = lines(old), newLines = lines(new)
    let mapping = matches(old: oldLines, new: newLines)
    var insertions = Array(repeating: [String](), count: newLines.count + 1)
    for (gap, block) in blocks.enumerated() where !block.isEmpty {
      let target: Int
      if gap == 0 { target = 0 }
      else if gap == oldLines.count { target = newLines.count }
      else if let before = mapping[gap - 1], specific(oldLines[gap - 1]),
        unique(oldLines[gap - 1], in: oldLines), unique(newLines[before], in: newLines) {
        target = before + 1
      } else if let after = mapping[gap], specific(oldLines[gap]),
        unique(oldLines[gap], in: oldLines), unique(newLines[after], in: newLines) {
        target = after
      } else if let slot = emptyBody(gap: gap, old: oldLines, new: newLines) {
        target = slot
      } else if let slot = bodylessSlotAnchor(gap: gap, old: oldLines, new: newLines) {
        target = slot
      } else {
        throw TranslationError("Proof merge conflict in '\(proofName)' near generated line \(gap + 1): manual additions need an explicit port")
      }
      insertions[target].append(contentsOf: block)
    }
    var result: [String] = []
    for gap in 0...newLines.count {
      result += insertions[gap]
      if gap < newLines.count { result.append(newLines[gap]) }
    }
    let merged = result.joined(separator: "\n") + "\n"
    try ProofAdditions.validate(generated: new, proof: merged, proofName: proofName)
    return merged
  }

  private static func matches(old: [String], new: [String]) -> [Int: Int] {
    var removed = Set<Int>(), inserted = Set<Int>()
    for change in new.difference(from: old) {
      switch change {
      case .remove(let offset, _, _): removed.insert(offset)
      case .insert(let offset, _, _): inserted.insert(offset)
      }
    }
    var result: [Int: Int] = [:]
    var before = 0, after = 0
    while before < old.count && after < new.count {
      if removed.contains(before) { before += 1 }
      else if inserted.contains(after) { after += 1 }
      else {
        if old[before] == new[after] { result[before] = after }
        before += 1
        after += 1
      }
    }
    return result
  }

  private static func specific(_ line: String) -> Bool {
    !["", "{", "}", "by method {"].contains(line.trimmingCharacters(in: .whitespaces))
  }

  private static func unique(_ line: String, in lines: [String]) -> Bool {
    lines.filter { $0 == line }.count == 1
  }

  private static func declarationKey(_ line: String) -> String? {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    let prefixes = ["function ", "lemma ", "method ", "predicate ", "least predicate ", "ghost predicate "]
    guard let prefix = prefixes.first(where: { trimmed.hasPrefix($0) }) else { return nil }
    var remainder = trimmed.dropFirst(prefix.count)
    while remainder.hasPrefix("{:") {
      guard let close = remainder.firstIndex(of: "}") else { return nil }
      remainder = remainder[remainder.index(after: close)...].drop(while: \.isWhitespace)
    }
    let name = remainder.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
    guard !name.isEmpty else { return nil }
    return prefix + String(name)
  }

  private static func emptyBody(gap: Int, old: [String], new: [String]) -> Int? {
    guard old[gap - 1].trimmingCharacters(in: .whitespaces) == "{",
      old[gap].trimmingCharacters(in: .whitespaces) == "}", gap > 1 else { return nil }
    var start = gap - 2
    while true {
      let line = old[start].trimmingCharacters(in: .whitespaces)
      if declarationKey(line) != nil { break }
      if start == 0 || line.isEmpty || line.contains("{") || line.contains("}") { return nil }
      start -= 1
    }
    let declaration = Array(old[start...gap])
    if declaration.count <= new.count {
      let positions = (0...(new.count - declaration.count)).filter {
        Array(new[$0..<($0 + declaration.count)]) == declaration
      }
      if positions.count == 1 { return positions[0] + gap - start }
    }
    // Fall back to unique declaration-name anchor when signature formatting or
    // parameter names changed across regeneration.
    guard let key = declarationKey(old[start]) else { return nil }
    let headers = new.indices.filter { declarationKey(new[$0]) == key }
    guard headers.count == 1, let header = headers.first else { return nil }
    var cursor = header + 1
    while cursor + 1 < new.count {
      let line = new[cursor].trimmingCharacters(in: .whitespaces)
      if line == "{" && new[cursor + 1].trimmingCharacters(in: .whitespaces) == "}" {
        return cursor + 1
      }
      if line.isEmpty || line.contains("{") || line.contains("}") { return nil }
      cursor += 1
    }
    return nil
  }

  // Anchor additions attached to a bodyless declaration (such as a `_pure` slot
  // with `requires` clauses whose clause text repeats on `_ensures`).
  private static func bodylessSlotAnchor(gap: Int, old: [String], new: [String]) -> Int? {
    guard gap > 0 else { return nil }
    var start = gap - 1
    while start > 0 && old[start].trimmingCharacters(in: .whitespaces).isEmpty { start -= 1 }
    while true {
      let line = old[start].trimmingCharacters(in: .whitespaces)
      if declarationKey(line) != nil { break }
      if start == 0 || line.isEmpty || line.contains("{") || line.contains("}") { return nil }
      start -= 1
    }
    guard let key = declarationKey(old[start]) else { return nil }
    let headers = new.indices.filter { declarationKey(new[$0]) == key }
    guard headers.count == 1, let header = headers.first else { return nil }
    var cursor = header + 1
    while cursor < new.count {
      let line = new[cursor].trimmingCharacters(in: .whitespaces)
      if line.isEmpty || line.contains("{") || line.contains("}") || declarationKey(line) != nil { break }
      cursor += 1
    }
    return cursor
  }
}


struct WorkspaceManifest: Codable, Equatable {
  var schemaVersion = 1
  var generator = "lemmaswift-flat-workspace-v1"
  var configurationHash: String
  var modules: [WorkspaceModuleRecord]

  func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(self) + Data("\n".utf8)
  }
}

struct WorkspaceModuleRecord: Codable, Equatable {
  let configuration: ModuleConfiguration
  let sourceHashes: [String: String]
  let generatedHashes: [String: String]
  let proofHashes: [String: String]
  let projectHash: String
  let compilation: WorkspaceCompilationRecord?
  let verified: Bool?

  init(configuration: ModuleConfiguration, sourceHashes: [String: String], generatedHashes: [String: String],
    proofHashes: [String: String], projectHash: String, compilation: WorkspaceCompilationRecord?,
    verified: Bool? = true) {
    self.configuration = configuration
    self.sourceHashes = sourceHashes
    self.generatedHashes = generatedHashes
    self.proofHashes = proofHashes
    self.projectHash = projectHash
    self.compilation = compilation
    self.verified = verified
  }
}

struct WorkspaceCompilationRecord: Codable, Equatable {
  let arguments: [String]
  let toolchain: String
  let dependencyHashes: [String: String]
}

func workspaceHash(_ data: Data) -> String {
  SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

// Include relative entry names as well as bytes so additions, removals, and
// renames in a dependency directory invalidate the recorded compilation input.
func workspaceDependencyHash(_ url: URL) throws -> String {
  let identity = url.resolvingSymlinksInPath().path
  let contents = try workspaceDependencyHash(url, ancestors: [])
  return workspaceHash(Data((identity + "\0" + contents).utf8))
}

private func workspaceDependencyHash(_ input: URL, ancestors: Set<String>) throws -> String {
  let url = input.resolvingSymlinksInPath()
  guard !ancestors.contains(url.path) else {
    throw TranslationError("Compilation dependency has a cyclic directory symlink: \(input.path)")
  }
  let ancestors = ancestors.union([url.path])
  var isDirectory: ObjCBool = false
  guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
    throw TranslationError("Compilation dependency does not exist: \(url.path)")
  }
  if !isDirectory.boolValue { return workspaceHash(try Data(contentsOf: url)) }
  var failure: Error?
  guard let enumerator = FileManager.default.enumerator(at: url,
    includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
    errorHandler: { _, error in failure = error; return false }) else {
    throw TranslationError("Cannot enumerate compilation dependency: \(url.path)")
  }
  var entries: [String: String] = [:]
  for case let file as URL in enumerator {
    let properties = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    if properties.isSymbolicLink == true {
      // Resolve a symlinked artifact rather than hashing only the link text.
      let contents = try workspaceDependencyHash(file, ancestors: ancestors)
      entries[String(file.path.dropFirst(url.path.count + 1))] = file.resolvingSymlinksInPath().path + "\0" + contents
    } else if properties.isRegularFile == true {
      entries[String(file.path.dropFirst(url.path.count + 1))] = workspaceHash(try Data(contentsOf: file))
    }
  }
  if let failure { throw failure }
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
  return workspaceHash(try encoder.encode(entries))
}

func workspaceRead(_ url: URL) throws -> Data? {
  guard FileManager.default.fileExists(atPath: url.path) else { return nil }
  return try Data(contentsOf: url)
}

struct WorkspaceWrite {
  let url: URL
  let old: Data?
  let data: Data

  var changed: Bool { old != data }
  func unchangedSincePlanning() throws -> Bool { try workspaceRead(url) == old }
}

// The manifest is the final write. A filesystem failure before it leaves the
// workspace detectably stale. Preflight prevents concurrent edits being lost.
func commitWorkspace(_ writes: [WorkspaceWrite], sourceSnapshots: [URL: Data], dependencySnapshots: [URL: String] = [:]) throws {
  try validateDependencies(dependencySnapshots)
  for (url, original) in sourceSnapshots where try Data(contentsOf: url) != original {
    throw TranslationError("Source or configuration changed during generation: \(url.path)")
  }
  for write in writes where try !write.unchangedSincePlanning() {
    throw TranslationError("Proof file changed during generation: \(write.url.path)")
  }
  for write in writes where write.changed {
    try FileManager.default.createDirectory(at: write.url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try write.data.write(to: write.url, options: .atomic)
  }
}

private func validateDependencies(_ snapshots: [URL: String]) throws {
  for (url, hash) in snapshots where try workspaceDependencyHash(url) != hash {
    throw TranslationError("Compilation dependency changed during generation: \(url.path)")
  }
}


struct WorkspaceModulePlan {
  let module: ModuleConfiguration
  let artifacts: [String: String]
  let generatedArtifacts: [String: String]
  let staleArtifacts: Set<String>
  let project: String
  let record: WorkspaceModuleRecord
  let writes: [WorkspaceWrite]
}

struct WorkspacePlan {
  let modules: [WorkspaceModulePlan]
  let writes: [WorkspaceWrite]
  let snapshots: [URL: Data]
  let dependencySnapshots: [URL: String]
  var stalePaths: [String] { writes.filter(\.changed).map { $0.url.path } }
}

func planWorkspace(_ config: WorkspaceConfiguration, selecting selected: Set<String>? = nil,
  verified: Bool = true) throws -> WorkspacePlan {
  let oldManifestData = try workspaceRead(config.manifestURL)
  let oldManifest = oldManifestData.flatMap { try? JSONDecoder().decode(WorkspaceManifest.self, from: $0) }
  var snapshots = [config.url: config.contents]
  var dependencySnapshots: [URL: String] = [:]
  var plans: [WorkspaceModulePlan] = []
  for module in config.modules where selected == nil || selected!.contains(module.name) {
    let root = config.absolute(module.sourceRoot).resolvingSymlinksInPath()
    let selected = Set(try config.sourceURLs(for: module))
    let files = try config.sourceURLs(for: module, compiling: true)
    guard selected.isSubset(of: Set(files)) else {
      throw TranslationError("Module '\(module.name)' compilationSources must include every selected source")
    }
    let context = try SwiftCompiler.resolvedContext(config.compilerContext(for: module))
    let arguments = try SwiftCompiler.resolvedContextArguments(context)
    let stubSpecs = try config.stubModuleSpecs(for: module)
    var dependencyURLList = config.dependencyURLs(for: module, arguments: arguments)
    for stub in stubSpecs where !dependencyURLList.contains(stub.url) { dependencyURLList.append(stub.url) }
    let dependencies = try Dictionary(uniqueKeysWithValues: dependencyURLList.map {
      ($0, try workspaceDependencyHash($0))
    })
    dependencySnapshots.merge(dependencies) { previous, _ in previous }
    let stubInputs = try stubSpecs.map { spec -> StubModuleInput in
      let bytes = try Data(contentsOf: spec.url)
      guard let text = String(data: bytes, encoding: .utf8) else {
        throw TranslationError("Stub module source must be UTF-8: \(spec.relativePath)")
      }
      snapshots[spec.url] = bytes
      return StubModuleInput(name: spec.name, path: spec.relativePath, source: text)
    }
    // The configuration directory is the meaning of this base, not its checkout
    // location. Keep actual compiler arguments and external input identities intact.
    var recordedArguments = arguments
    if let index = recordedArguments.lastIndex(of: "-working-directory") {
      recordedArguments[index + 1] = "."
    }
    let compilation = WorkspaceCompilationRecord(arguments: recordedArguments,
      toolchain: try SwiftCompiler.executable().path + "\n" + SwiftCompiler.version(),
      dependencyHashes: Dictionary(uniqueKeysWithValues: dependencies.map { ($0.key.path, $0.value) }))
    var hashes: [String: String] = [:]
    let inputs = try files.map { file -> TranslationInput in
      let bytes = try Data(contentsOf: file)
      guard let text = String(data: bytes, encoding: .utf8) else {
        throw TranslationError("Swift source must be UTF-8: \(file.path)")
      }
      snapshots[file] = bytes
      let relative = String(file.path.dropFirst(root.path.count + 1))
      hashes[relative] = workspaceHash(bytes)
      return TranslationInput(path: relative, source: text)
    }
    let rendered = try translateModule(sources: inputs, moduleName: module.name,
      integerModel: module.integerModel, textProfile: module.textProfile, context: context,
      verificationPaths: Set(selected.map { String($0.path.dropFirst(root.path.count + 1)) }),
      stubModules: stubInputs)
    guard rendered.keys.contains(where: { $0 != "__LemmaSwiftSupport.dfy" }) else {
      throw TranslationError("Module '\(module.name)' has no verified declarations")
    }
    plans.append(try planModule(module, rendered: rendered, hashes: hashes, config: config,
      oldManifestData: oldManifestData, compilation: compilation, verified: verified, snapshots: &snapshots))
  }
  var records = oldManifest?.modules ?? []
  let refreshed = Set(plans.map { $0.module.name })
  records.removeAll { refreshed.contains($0.configuration.name) || !config.modules.map(\.name).contains($0.configuration.name) }
  records += plans.map(\.record)
  records.sort { $0.configuration.name < $1.configuration.name }
  // Only advance the top-level configurationHash when every configured module's
  // recorded configuration matches the current lemmaswift.toml; otherwise a
  // partial-selection check would mask stale unselected modules.
  let recordByName = Dictionary(uniqueKeysWithValues: records.map { ($0.configuration.name, $0.configuration) })
  let allModulesMatchConfig = config.modules.allSatisfy { recordByName[$0.name] == $0 }
  let recordedConfigHash = allModulesMatchConfig
    ? workspaceHash(config.contents)
    : (oldManifest?.configurationHash ?? "")
  let manifest = WorkspaceManifest(configurationHash: recordedConfigHash, modules: records)
  var writes = plans.flatMap(\.writes)
  writes.append(WorkspaceWrite(url: config.manifestURL, old: oldManifestData, data: try manifest.encoded()))
  guard Set(writes.map { $0.url.resolvingSymlinksInPath().path }).count == writes.count else {
    throw TranslationError("Configured proof outputs collide")
  }
  try validateDependencies(dependencySnapshots)
  return WorkspacePlan(modules: plans, writes: writes, snapshots: snapshots, dependencySnapshots: dependencySnapshots)
}

private func planModule(_ module: ModuleConfiguration, rendered: [String: String], hashes: [String: String],
  config: WorkspaceConfiguration, oldManifestData: Data?, compilation: WorkspaceCompilationRecord,
  verified: Bool, snapshots: inout [URL: Data]) throws -> WorkspaceModulePlan {
  let root = config.absolute(module.proofRoot).resolvingSymlinksInPath()
  var writes: [WorkspaceWrite] = []
  var artifacts: [String: String] = [:]
  var generatedArtifacts: [String: String] = [:]
  var staleArtifacts = Set<String>()
  var generatedHashes: [String: String] = [:]
  var proofHashes: [String: String] = [:]
  for path in rendered.keys.sorted() {
    guard safeRelativePath(path), path.hasSuffix(".dfy") else {
      throw TranslationError("Backend produced an unsafe artifact path: \(path)")
    }
    let proofURL = root.appendingPathComponent(path)
    guard proofURL.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") else {
      throw TranslationError("Proof artifact escapes its configured root: \(path)")
    }
    let generatedURL = proofURL.appendingPathExtension("gen")
    let oldGenerated = try workspaceRead(generatedURL), oldProof = try workspaceRead(proofURL)
    let generated = rendered[path]!
    guard !generated.contains("\0") else { throw TranslationError("Backend artifact contains NUL: \(path)") }
    let proof: String
    if let oldProof {
      let previous = String(decoding: oldProof, as: UTF8.self)
      if path == "__LemmaSwiftSupport.dfy" {
        if let oldGenerated {
          let previousGenerated = String(decoding: oldGenerated, as: UTF8.self)
          guard previous == previousGenerated else {
            throw TranslationError("Generated support file __LemmaSwiftSupport.dfy cannot be modified by hand; place helper declarations in a module proof file or proofFiles")
          }
          proof = generated
        } else if previous == generated || legacyManagedHash(oldManifestData, module: module.name, key: "supportHash") == workspaceHash(oldProof) {
          proof = generated
        } else {
          throw TranslationError("Missing generated baseline for existing proof: \(generatedURL.path)")
        }
      } else if let oldGenerated {
        proof = try ProofMerge.merge(generated: String(decoding: oldGenerated, as: UTF8.self), proof: previous, replacing: generated, proofName: path)
      } else {
        throw TranslationError("Missing generated baseline for existing proof: \(generatedURL.path)")
      }
    } else { proof = generated }
    generatedHashes[path] = workspaceHash(Data(generated.utf8))
    proofHashes[path] = workspaceHash(Data(proof.utf8))
    artifacts[path] = proof
    generatedArtifacts[path] = generated
    let proofWrite = WorkspaceWrite(url: proofURL, old: oldProof, data: Data(proof.utf8))
    if proofWrite.changed { staleArtifacts.insert(path) }
    writes += [WorkspaceWrite(url: generatedURL, old: oldGenerated, data: Data(generated.utf8)), proofWrite]
  }
  for extra in module.proofFiles ?? [] {
    guard safeRelativePath(extra), extra.hasSuffix(".dfy") else {
      throw TranslationError("Module '\(module.name)' proofFiles entry must be a safe relative .dfy path: \(extra)")
    }
    guard artifacts[extra] == nil else {
      throw TranslationError("Module '\(module.name)' proofFiles collides with generated artifact: \(extra)")
    }
    let extraURL = root.appendingPathComponent(extra)
    guard extraURL.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") else {
      throw TranslationError("Module '\(module.name)' proofFiles entry escapes proofRoot: \(extra)")
    }
    guard let extraData = try workspaceRead(extraURL),
      let extraText = String(data: extraData, encoding: .utf8) else {
      throw TranslationError("Module '\(module.name)' proofFiles entry not found or not UTF-8: \(extraURL.path)")
    }
    try ProofAdditions.validate(generated: "", proof: extraText, proofName: extra)
    snapshots[extraURL] = extraData
    artifacts[extra] = extraText
    proofHashes[extra] = workspaceHash(extraData)
  }
  let project = try workspaceProject(paths: artifacts.keys.sorted())
  let projectURL = root.appendingPathComponent("dfyconfig.toml")
  writes.append(WorkspaceWrite(url: projectURL, old: try workspaceRead(projectURL), data: Data(project.utf8)))
  let record = WorkspaceModuleRecord(configuration: module, sourceHashes: hashes, generatedHashes: generatedHashes,
    proofHashes: proofHashes, projectHash: workspaceHash(Data(project.utf8)), compilation: compilation,
    verified: verified)
  return WorkspaceModulePlan(module: module, artifacts: artifacts, generatedArtifacts: generatedArtifacts,
    staleArtifacts: staleArtifacts, project: project, record: record, writes: writes)
}

private func legacyManagedHash(_ manifest: Data?, module: String, key: String) -> String? {
  guard let manifest, let object = try? JSONSerialization.jsonObject(with: manifest) as? [String: Any],
    let records = object["modules"] as? [[String: Any]] else { return nil }
  return records.first(where: { $0["moduleName"] as? String == module })?[key] as? String
}

func workspaceProject(paths: [String]) throws -> String {
  // TOML basic strings share JSON escapes except \/; TOML also forbids raw DEL.
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.withoutEscapingSlashes]
  let encoded = String(decoding: try encoder.encode(paths), as: UTF8.self)
    .replacingOccurrences(of: "\u{007f}", with: "\\u007f")
  return "# Generated by LemmaSwift; explicit module proof inputs.\nincludes = "
    + encoded + "\n\n[options]\nallow-warnings = false\nunicode-char = true\n"
}


private final class ConcurrentProofResults: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [Result<String, Error>?]

  init(count: Int) {
    self.values = Array(repeating: nil, count: count)
  }

  func set(_ index: Int, _ result: Result<String, Error>) {
    lock.lock()
    values[index] = result
    lock.unlock()
  }

  func collect() throws -> [String] {
    var out: [String] = []
    out.reserveCapacity(values.count)
    for item in values {
      switch item! {
      case .success(let transcript): out.append(transcript)
      case .failure(let error): throw error
      }
    }
    return out
  }
}

private func defaultWorkspaceVerificationJobs() -> Int {
  if let raw = ProcessInfo.processInfo.environment["LEMMASWIFT_JOBS"],
    let parsed = Int(raw), parsed > 0 {
    return parsed
  }
  return max(1, min(8, ProcessInfo.processInfo.activeProcessorCount / 2))
}

private struct StagedModuleSpec: Sendable {
  let moduleName: String
  let proofRoot: String
  let artifacts: [String: String]
  let generatedArtifacts: [String: String]
  let staleArtifacts: Set<String>
  let project: String

  init(_ plan: WorkspaceModulePlan) {
    self.moduleName = plan.module.name
    self.proofRoot = plan.module.proofRoot
    self.artifacts = plan.artifacts
    self.generatedArtifacts = plan.generatedArtifacts
    self.staleArtifacts = plan.staleArtifacts
    self.project = plan.project
  }
}

func verifyWorkspaceModules(_ modules: [WorkspaceModulePlan], timeout: Int,
  maxConcurrency: Int = defaultWorkspaceVerificationJobs()) throws -> [String] {
  if modules.count <= 1 || maxConcurrency <= 1 {
    return try modules.map { try verifyWorkspaceModule($0, timeout: timeout) }
  }
  let jobs = min(modules.count, maxConcurrency)
  let semaphore = DispatchSemaphore(value: jobs)
  let group = DispatchGroup()
  let queue = DispatchQueue(label: "lemmaswift.dafny.verify", attributes: .concurrent)
  let results = ConcurrentProofResults(count: modules.count)
  for (index, plan) in modules.enumerated() {
    let spec = StagedModuleSpec(plan)
    semaphore.wait()
    group.enter()
    queue.async {
      defer {
        semaphore.signal()
        group.leave()
      }
      do {
        results.set(index, .success(try verifyStagedModule(spec, timeout: timeout)))
      } catch {
        results.set(index, .failure(error))
      }
    }
  }
  group.wait()
  return try results.collect()
}

func verifyWorkspaceModule(_ plan: WorkspaceModulePlan, timeout: Int) throws -> String {
  try verifyStagedModule(StagedModuleSpec(plan), timeout: timeout)
}

private struct DafnyAuditFinding {
  let filePath: String
  let line: Int
  let message: String
  let rawLine: String
}

private func parseDafnyAuditReport(_ transcript: String) -> (expectedCount: Int, findings: [DafnyAuditFinding])? {
  var expectedCount: Int? = nil
  var findings: [DafnyAuditFinding] = []
  for rawLine in transcript.components(separatedBy: .newlines) {
    let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
    if trimmed.hasPrefix("Dafny auditor completed with "), trimmed.hasSuffix(" findings") {
      let middle = trimmed
        .dropFirst("Dafny auditor completed with ".count)
        .dropLast(" findings".count)
      if let count = Int(middle) { expectedCount = count }
      continue
    }
    if trimmed.hasPrefix("Dafny auditor completed with 1 finding") {
      expectedCount = 1
      continue
    }
    guard rawLine.contains(": Warning: "), rawLine.contains("Possible mitigation:") else { continue }
    guard let warnRange = rawLine.range(of: ": Warning: "),
      let openParen = rawLine[..<warnRange.lowerBound].lastIndex(of: "("),
      let closeParen = rawLine[openParen..<warnRange.lowerBound].lastIndex(of: ")") else {
      continue
    }
    let filePath = String(rawLine[..<openParen])
    let coords = rawLine[rawLine.index(after: openParen)..<closeParen]
    guard let lineStr = coords.split(separator: ",").first, let lineNum = Int(lineStr) else { continue }
    let message = String(rawLine[warnRange.upperBound...])
    findings.append(DafnyAuditFinding(filePath: filePath, line: lineNum, message: message, rawLine: rawLine))
  }
  guard let count = expectedCount, findings.count == count else { return nil }
  return (count, findings)
}

private func auditStagedModule(
  moduleName: String,
  directory: URL,
  proofRoot: String,
  artifacts: [String: String],
  generatedArtifacts: [String: String],
  staleArtifacts: Set<String>,
  project: URL
) throws {
  let auditResult = try runDafnyProcess(arguments: ["audit", project.path], directory: directory)
  guard auditResult.terminatedNormally, auditResult.exitCode == 0 else {
    let rewritten = annotateDafnyFailure(auditResult.output, stagingDirectory: directory,
      proofRoot: proofRoot, artifacts: artifacts, staleArtifacts: staleArtifacts)
    throw TranslationError("Dafny audit failed for module '\(moduleName)':\n\(rewritten)")
  }
  guard let parsed = parseDafnyAuditReport(auditResult.output) else {
    throw TranslationError("Dafny audit produced unexpected output for module '\(moduleName)':\n\(auditResult.output)")
  }
  guard !parsed.findings.isEmpty else { return }

  let rawPrefix = directory.path.hasSuffix("/") ? directory.path : directory.path + "/"
  let resolvedPath = directory.resolvingSymlinksInPath().path
  let resolvedPrefix = resolvedPath.hasSuffix("/") ? resolvedPath : resolvedPath + "/"
  let displayPrefix = proofRoot.hasSuffix("/") ? proofRoot : proofRoot + "/"

  var matchedByFile: [String: (genLines: [String], matched: [Int])] = [:]
  var unauthorized: [String] = []

  for finding in parsed.findings {
    let relPath: String
    if finding.filePath.hasPrefix(rawPrefix) {
      relPath = String(finding.filePath.dropFirst(rawPrefix.count))
    } else if finding.filePath.hasPrefix(resolvedPrefix) {
      relPath = String(finding.filePath.dropFirst(resolvedPrefix.count))
    } else {
      relPath = finding.filePath
    }

    var authorized = false
    if let generatedText = generatedArtifacts[relPath], let proofText = artifacts[relPath] {
      let mapping: (genLines: [String], matched: [Int])?
      if let cached = matchedByFile[relPath] {
        mapping = cached
      } else {
        let genLines = ProofAdditions.splitLines(generatedText)
        let proofLines = ProofAdditions.splitLines(proofText)
        if let m = ProofAdditions.matchGeneratedLines(genLines: genLines, proofLines: proofLines) {
          matchedByFile[relPath] = (genLines, m)
          mapping = (genLines, m)
        } else {
          mapping = nil
        }
      }
      if let mapping, finding.line >= 1, finding.line <= mapping.matched.count {
        let g = mapping.matched[finding.line - 1]
        if g >= 0 && g < mapping.genLines.count {
          let genLine = mapping.genLines[g]
          if finding.message.contains("Declaration has explicit `{:axiom}` attribute.") && genLine.contains("{:axiom}") {
            authorized = true
          } else if finding.message.contains("Definition has `assume {:axiom}` statement in body.") && genLine.contains("assume {:axiom}") {
            authorized = true
          }
        }
      }
    }

    if !authorized {
      let displayLine = finding.rawLine
        .replacingOccurrences(of: rawPrefix, with: displayPrefix)
        .replacingOccurrences(of: resolvedPrefix, with: displayPrefix)
      unauthorized.append(displayLine)
    }
  }

  guard unauthorized.isEmpty else {
    throw TranslationError("Dafny audit rejected module '\(moduleName)' with unauthorized trust assumption(s):\n" + unauthorized.joined(separator: "\n"))
  }
}

private func verifyStagedModule(_ spec: StagedModuleSpec, timeout: Int) throws -> String {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LemmaSwift-proof-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }
  for (path, text) in spec.artifacts {
    let destination = directory.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: destination)
  }
  let project = directory.appendingPathComponent("dfyconfig.toml")
  try Data(spec.project.utf8).write(to: project)
  let verifyResult = try runDafnyProcess(
    arguments: ["verify", "--verification-time-limit", String(timeout), project.path],
    directory: directory
  )
  guard verifyResult.terminatedNormally, verifyResult.exitCode == 0 else {
    let rewritten = annotateDafnyFailure(verifyResult.output, stagingDirectory: directory,
      proofRoot: spec.proofRoot, artifacts: spec.artifacts, staleArtifacts: spec.staleArtifacts)
    throw TranslationError("Dafny rejected module '\(spec.moduleName)':\n\(rewritten)")
  }
  try auditStagedModule(
    moduleName: spec.moduleName,
    directory: directory,
    proofRoot: spec.proofRoot,
    artifacts: spec.artifacts,
    generatedArtifacts: spec.generatedArtifacts,
    staleArtifacts: spec.staleArtifacts,
    project: project
  )
  return verifyResult.output
}

private func annotateDafnyFailure(_ transcript: String, stagingDirectory: URL,
  proofRoot: String, artifacts: [String: String], staleArtifacts: Set<String>) -> String {
  let rawPrefix = stagingDirectory.path.hasSuffix("/") ? stagingDirectory.path : stagingDirectory.path + "/"
  let resolvedPath = stagingDirectory.resolvingSymlinksInPath().path
  let resolvedPrefix = resolvedPath.hasSuffix("/") ? resolvedPath : resolvedPath + "/"
  let displayPrefix = proofRoot.hasSuffix("/") ? proofRoot : proofRoot + "/"
  var lines: [String] = []
  var referencedStale = false
  var cachedLinesByFile: [String: [String]] = [:]
  func artifactLines(_ relPath: String) -> [String]? {
    if let cached = cachedLinesByFile[relPath] { return cached }
    guard let text = artifacts[relPath] else { return nil }
    let split = text.components(separatedBy: .newlines)
    cachedLinesByFile[relPath] = split
    return split
  }
  for rawLine in transcript.components(separatedBy: .newlines) {
    let line = rawLine
      .replacingOccurrences(of: resolvedPrefix, with: displayPrefix)
      .replacingOccurrences(of: rawPrefix, with: displayPrefix)
    if let range = line.range(of: ".dfy("),
       let close = line[range.upperBound...].firstIndex(of: ")"),
       let lineNum = Int(line[range.upperBound..<close].split(separator: ",").first ?? "") {
      let filePart = String(line[..<range.upperBound].dropLast(1))
      let relPath = filePart.hasPrefix(displayPrefix) ? String(filePart.dropFirst(displayPrefix.count)) : filePart
      if let text = artifacts[relPath] {
        let isStale = staleArtifacts.contains(relPath)
        if isStale { referencedStale = true }
        let owner = enclosingSwiftFunction(in: text, atLine: lineNum)
        var tags: [String] = []
        if isStale { tags.append("staged, not written to disk") }
        if let owner { tags.append("Swift: \(owner)") }
        let suffix = tags.isEmpty ? "" : " [\(tags.joined(separator: "; "))]"
        lines.append("\(line)\(suffix)")
        if line.contains(": Error:"),
           let fileLines = artifactLines(relPath),
           lineNum >= 1 && lineNum <= fileLines.count {
          let snippet = fileLines[lineNum - 1].trimmingCharacters(in: .whitespaces)
          if !snippet.isEmpty {
            lines.append("    > \(lineNum) | \(snippet)")
          }
        }
        continue
      }
    }
    lines.append(line)
  }
  if referencedStale {
    lines.append("Note: on-disk proof files under '\(proofRoot)' were not updated because verification failed; run 'lemmaswift check --emit-only' (or 'lemmaswift regen') to write the updated .dfy files before inspecting or editing proof hints.")
  }
  return lines.joined(separator: "\n")
}

private func enclosingSwiftFunction(in dafnyText: String, atLine targetLine: Int) -> String? {
  var current: String?
  for (index, line) in dafnyText.components(separatedBy: .newlines).enumerated() {
    if index + 1 > targetLine { break }
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    if trimmed.hasPrefix("// Swift: ") {
      current = String(trimmed.dropFirst("// Swift: ".count))
    }
  }
  return current
}


struct WorkspaceOptions {
  var configuration: URL?
  var paths: [URL] = []
  var emitOnly = false
  var timeout = 120

  init(_ arguments: [String], command: String = "check") throws {
    var index = 0
    while index < arguments.count {
      let argument = arguments[index]
      if argument == "--config" || argument == "--timeout" {
        if argument == "--timeout", command != "check" {
          throw TranslationError("--timeout is only supported with 'check'")
        }
        guard index + 1 < arguments.count, !arguments[index + 1].hasPrefix("-") else {
          throw TranslationError("\(argument) requires a value")
        }
        let value = arguments[index + 1]
        if argument == "--config" {
          guard configuration == nil else { throw TranslationError("Duplicate --config") }
          configuration = URL(fileURLWithPath: value).standardizedFileURL
        } else {
          guard let seconds = Int(value), seconds > 0 else { throw TranslationError("--timeout must be positive seconds") }
          timeout = seconds
        }
        index += 2
      } else if argument == "--emit-only" {
        guard command == "check" else {
          throw TranslationError("--emit-only is only supported with 'check'")
        }
        emitOnly = true
        index += 1
      } else if argument.hasPrefix("-") {
        throw TranslationError("Unsupported workspace option '\(argument)'")
      } else {
        paths.append(URL(fileURLWithPath: argument).standardizedFileURL)
        index += 1
      }
    }
  }

  func loadedConfiguration() throws -> WorkspaceConfiguration {
    let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    guard let url = configuration ?? WorkspaceConfiguration.discover(from: cwd) else {
      throw TranslationError("Workspace command requires lemmaswift.toml or --config <path>")
    }
    return try WorkspaceConfiguration(url: url)
  }

  func selection(in config: WorkspaceConfiguration) throws -> Set<String>? {
    guard !paths.isEmpty else { return nil }
    var names = Set<String>()
    for path in paths {
      guard FileManager.default.fileExists(atPath: path.path) else {
        throw TranslationError("Selected source path does not exist: \(path.path)")
      }
      let resolved = path.resolvingSymlinksInPath().standardizedFileURL
      let matching = config.modules.filter { module in
        let root = config.absolute(module.sourceRoot).resolvingSymlinksInPath().standardizedFileURL
        return root.path == resolved.path || root.path.hasPrefix(resolved.path + "/")
      }
      if let owner = config.owner(of: path) { names.insert(owner.name) }
      names.formUnion(matching.map(\.name))
      guard config.owner(of: path) != nil || !matching.isEmpty else {
        throw TranslationError("Source path is outside configured module selections: \(path.path)")
      }
    }
    return names
  }
}

func shouldUseWorkspace(command: String, arguments: [String]) throws -> Bool {
  if ["regen", "freshness", "proof-paths"].contains(command) || arguments.contains("--config") || arguments.isEmpty { return true }
  guard !arguments.contains("--output"), let path = arguments.first, !path.hasPrefix("-") else { return false }
  let source = URL(fileURLWithPath: path).standardizedFileURL
  let directory = source.pathExtension == "swift" ? source.deletingLastPathComponent() : source
  guard let url = WorkspaceConfiguration.discover(from: directory) else { return false }
  return try WorkspaceConfiguration(url: url).owner(of: source) != nil
}


func runWorkspace(command: String, arguments: [String]) throws {
  var options = try WorkspaceOptions(arguments, command: command)
  if options.configuration == nil, let path = options.paths.first {
    let directory = path.pathExtension == "swift" ? path.deletingLastPathComponent() : path
    options.configuration = WorkspaceConfiguration.discover(from: directory)
  }
  let config = try options.loadedConfiguration()
  let selected = try options.selection(in: config)
  if command == "proof-paths" {
    var result: [[String: String]] = []
    for module in config.modules where selected == nil || selected!.contains(module.name) {
      let root = config.absolute(module.sourceRoot).resolvingSymlinksInPath()
      for file in try config.sourceURLs(for: module) {
        let relative = String(file.path.dropFirst(root.path.count + 1))
        let proof = config.absolute(module.proofRoot).appendingPathComponent(relative).deletingPathExtension().appendingPathExtension("dfy")
        result.append(["module": module.name, "source": file.path, "proof": proof.path, "generated": proof.path + ".gen"])
      }
    }
    let encoded = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
    print(String(decoding: encoded, as: UTF8.self))
    return
  }
  let willVerify = (command == "check" && !options.emitOnly) || command == "freshness"
  let plan = try planWorkspace(config, selecting: selected, verified: willVerify)
  if command == "freshness" {
    guard plan.stalePaths.isEmpty else {
      throw TranslationError("Proof workspace is stale:\n" + plan.stalePaths.joined(separator: "\n"))
    }
    print("Proof workspace is fresh (fresh Swift rendering matches recorded artifacts).")
    return
  }
  var proofs: [String] = []
  if command == "check", !options.emitOnly {
    proofs = try verifyWorkspaceModules(plan.modules, timeout: options.timeout)
  }
  try commitWorkspace(plan.writes, sourceSnapshots: plan.snapshots, dependencySnapshots: plan.dependencySnapshots)
  for module in plan.modules {
    let stubs = (module.module.stubModules ?? []).compactMap { try? parseStubModuleSpec($0, ownerModule: module.module.name).name }
    let stubSuffix = stubs.isEmpty ? "" : " (stubModules: \(stubs.joined(separator: ", ")))"
    print("\(command): \(module.module.name) [\(module.module.integerModel), \(module.module.textProfile)]\(stubSuffix)")
  }
  for proof in proofs { print(proof) }
  print("\(command): \(plan.stalePaths.count) artifact(s) updated; manifest \(config.manifestURL.path)")
}
