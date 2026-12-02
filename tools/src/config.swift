import Foundation

struct ModuleConfiguration: Codable, Equatable {
  let name: String
  let sourceRoot: String
  let proofRoot: String
  let integerModel: String
  let textProfile: String
  let sources: [String]?
  let compilationSources: [String]?
  let compilerArguments: [String]?
  let dependencies: [String]?
  let proofFiles: [String]?
}

struct WorkspaceConfiguration {
  let url: URL
  let contents: Data
  let modules: [ModuleConfiguration]
  var base: URL { url.deletingLastPathComponent() }

  init(url: URL) throws {
    self.url = url.standardizedFileURL
    contents = try Data(contentsOf: url)
    guard let text = String(data: contents, encoding: .utf8) else {
      throw TranslationError("Configuration must be UTF-8")
    }
    modules = try parseWorkspaceConfiguration(text)
    let sourceRoots = modules.map { absolute($0.sourceRoot).resolvingSymlinksInPath().path }
    let proofRoots = modules.map { absolute($0.proofRoot).resolvingSymlinksInPath().path }
    guard Set(proofRoots).count == modules.count else {
      throw TranslationError("Module proof roots must be unique")
    }
    for i in modules.indices {
      for j in (i + 1)..<modules.count where sourceRoots[i] == sourceRoots[j] {
        guard let leftSources = modules[i].sources, let rightSources = modules[j].sources else {
          throw TranslationError("Modules sharing source root '\(modules[i].sourceRoot)' must specify disjoint sources")
        }
        let leftPaths = leftSources.map { absolute(modules[i].sourceRoot).appendingPathComponent($0).standardizedFileURL.resolvingSymlinksInPath().path }
        let rightPaths = rightSources.map { absolute(modules[j].sourceRoot).appendingPathComponent($0).standardizedFileURL.resolvingSymlinksInPath().path }
        for lp in leftPaths {
          for rp in rightPaths where lp == rp || lp.hasPrefix(rp + "/") || rp.hasPrefix(lp + "/") {
            throw TranslationError("Modules sharing source root '\(modules[i].sourceRoot)' have overlapping sources")
          }
        }
      }
    }
    for proof in proofRoots {
      for (index, module) in modules.enumerated() {
        let scopes: [String]
        if let selected = module.sources {
          let compiled = module.compilationSources ?? []
          scopes = (selected + compiled).map {
            absolute(module.sourceRoot).appendingPathComponent($0).standardizedFileURL.resolvingSymlinksInPath().path
          }
        } else {
          scopes = [sourceRoots[index]]
        }
        if scopes.contains(where: { proof == $0 || proof.hasPrefix($0 + "/") || $0.hasPrefix(proof + "/") }) {
          throw TranslationError("Proof root must not overlap configured sources: \(proof)")
        }
      }
    }
  }

  func absolute(_ path: String) -> URL {
    (path.hasPrefix("/") ? URL(fileURLWithPath: path) : base.appendingPathComponent(path)).standardizedFileURL
  }

  var manifestURL: URL {
    let roots = modules.map { absolute($0.proofRoot) }
    var common = roots[0]
    if roots.count == 1 { common.deleteLastPathComponent() }
    for root in roots.dropFirst() {
      while root.path != common.path && !root.path.hasPrefix(common.path + "/") && common.path != "/" {
        common.deleteLastPathComponent()
      }
    }
    if !common.path.hasPrefix(base.path + "/") { common = base }
    return common.appendingPathComponent("proof-manifest.json")
  }

  func owner(of source: URL) -> ModuleConfiguration? {
    modules.filter { module in
      let root = absolute(module.sourceRoot).path
      let path = source.standardizedFileURL.path
      guard path == root || path.hasPrefix(root + "/") else { return false }
      return module.sources?.contains(where: {
        let selected = absolute(module.sourceRoot).appendingPathComponent($0).standardizedFileURL.path
        return path == selected || path.hasPrefix(selected + "/")
      }) ?? true
    }.max { absolute($0.sourceRoot).path.count < absolute($1.sourceRoot).path.count }
  }

  static func discover(from directory: URL) -> URL? {
    var current = directory.standardizedFileURL
    while true {
      let candidate = current.appendingPathComponent("lemmaswift.toml")
      if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
      guard current.path != "/" else { return nil }
      current.deleteLastPathComponent()
    }
  }
}

func safeRelativePath(_ path: String) -> Bool {
  !path.isEmpty && !path.hasPrefix("/") && !path.contains("\\") && !path.contains("\0")
    && !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == ".." || $0.isEmpty })
}


// Supported TOML surface: version and [[modules]], quoted values, one-line arrays.
// JSONDecoder supplies quoted-string escaping; unsupported TOML syntax fails closed.
func parseWorkspaceConfiguration(_ source: String) throws -> [ModuleConfiguration] {
  var tables: [[String: String]] = []
  var version: Int?
  let allowed = Set(["name", "sourceRoot", "proofRoot", "integerModel", "textProfile", "sources",
    "compilationSources", "compilerArguments", "dependencies", "proofFiles"])
  for (index, original) in source.components(separatedBy: .newlines).enumerated() {
    let line = configurationLine(original).trimmingCharacters(in: .whitespaces)
    if line.isEmpty { continue }
    if line == "[[modules]]" { tables.append([:]); continue }
    guard let equals = line.firstIndex(of: "=") else {
      throw TranslationError("Invalid configuration line \(index + 1)")
    }
    let key = line[..<equals].trimmingCharacters(in: .whitespaces)
    let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
    if tables.isEmpty {
      guard key == "version", version == nil, let parsed = Int(value) else {
        throw TranslationError("Unknown or duplicate top-level configuration key '\(key)'")
      }
      version = parsed
    } else {
      guard allowed.contains(key), tables[tables.count - 1][key] == nil else {
        throw TranslationError("Unknown or duplicate module configuration key '\(key)'")
      }
      tables[tables.count - 1][key] = value
    }
  }
  guard version == 1, !tables.isEmpty else {
    throw TranslationError("Configuration requires version = 1 and at least one [[modules]] table")
  }
  let modules = try tables.map { table -> ModuleConfiguration in
    func string(_ key: String, default fallback: String? = nil) throws -> String {
      guard let encoded = table[key] else {
        if let fallback { return fallback }
        throw TranslationError("Module configuration is missing '\(key)'")
      }
      guard let value = try? JSONDecoder().decode(String.self, from: Data(encoded.utf8)),
        !value.isEmpty, !value.contains("\0") else {
        throw TranslationError("Module '\(key)' must be a nonempty quoted string")
      }
      return value
    }
    let name = try string("name")
    let integer = try string("integerModel", default: "mathematical")
    let text = try string("textProfile", default: "asciiNoCR")
    guard ["mathematical", "swiftChecked"].contains(integer) else {
      throw TranslationError("Unsupported integerModel '\(integer)'")
    }
    guard ["asciiNoCR", "opaque"].contains(text) else {
      throw TranslationError("Unsupported textProfile '\(text)' (supported: asciiNoCR, opaque)")
    }
    func strings(_ key: String, insideSourceRoot: Bool = false) throws -> [String]? {
      guard let raw = table[key] else { return nil }
      guard let entries = try? JSONDecoder().decode([String].self, from: Data(raw.utf8)),
        entries.allSatisfy({ !$0.isEmpty && !$0.contains("\0") }),
        !insideSourceRoot || (!entries.isEmpty && entries.allSatisfy(safeRelativePath)) else {
        throw TranslationError("Module '\(name)' \(key) must be an array of nonempty strings"
          + (insideSourceRoot ? " with paths inside sourceRoot" : ""))
      }
      return entries
    }
    return ModuleConfiguration(name: name, sourceRoot: try string("sourceRoot"), proofRoot: try string("proofRoot"),
      integerModel: integer, textProfile: text, sources: try strings("sources", insideSourceRoot: true),
      compilationSources: try strings("compilationSources", insideSourceRoot: true),
      compilerArguments: try strings("compilerArguments"), dependencies: try strings("dependencies"),
      proofFiles: try strings("proofFiles", insideSourceRoot: true))
  }
  guard Set(modules.map(\.name)).count == modules.count else {
    throw TranslationError("Module names must be unique")
  }
  return modules
}

private func configurationLine(_ line: String) -> String {
  var quoted = false
  var escaped = false
  for index in line.indices {
    if escaped { escaped = false }
    else if line[index] == "\\" && quoted { escaped = true }
    else if line[index] == "\"" { quoted.toggle() }
    else if line[index] == "#" && !quoted { return String(line[..<index]) }
  }
  return line
}
